package `fun`.yunle.apps

import `fun`.yunle.apps.cache.NativeGameOfflineStore
import `fun`.yunle.apps.cache.NativeGameResourceCacheError
import `fun`.yunle.apps.cache.NativeGameResourceCacheException
import `fun`.yunle.apps.cache.NativeGameResourceCacheStore
import `fun`.yunle.apps.cache.NativeGameResourceManifest
import `fun`.yunle.apps.games.LocalGameServer
import `fun`.yunle.apps.games.sha256Hex
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URL
import java.nio.file.Files
import java.security.SecureRandom
import java.util.Base64
import java.util.concurrent.Executors

class LocalGameServerAndOfflineStoreTest {
    private val gameId = "chaos-athletics"
    private val entryScriptPath = "/_nuxt/entry.abc123.js"
    private val entryStylePath = "/_nuxt/entry.def456.css"
    private val entryScriptBytes = "console.log('chaos-offline');".toByteArray(Charsets.UTF_8)
    private val entryStyleBytes = "body{margin:0;}".toByteArray(Charsets.UTF_8)

    private fun buildManifest(
        origin: String = "https://play.yunle.fun",
        overrideEntrySha: String? = null,
    ): NativeGameResourceManifest {
        val jsSha = overrideEntrySha ?: sha256Hex(entryScriptBytes)
        val cssSha = sha256Hex(entryStyleBytes)
        val total = entryScriptBytes.size + entryStyleBytes.size
        return NativeGameResourceManifest(
            schemaVersion = 1,
            gameId = gameId,
            version = sha256Hex("v1-$jsSha-$cssSha".toByteArray(Charsets.UTF_8)),
            generatedAt = "2026-12-20T00:00:00Z",
            totalBytes = total,
            resources = listOf(
                NativeGameResourceManifest.Resource(
                    url = "$origin$entryScriptPath",
                    sha256 = jsSha,
                    byteCount = entryScriptBytes.size,
                    contentType = "application/javascript",
                    required = true,
                ),
                NativeGameResourceManifest.Resource(
                    url = "$origin$entryStylePath",
                    sha256 = cssSha,
                    byteCount = entryStyleBytes.size,
                    contentType = "text/css",
                    required = true,
                ),
            ),
            offlineShell = NativeGameResourceManifest.OfflineShell(
                entryScript = entryScriptPath,
                entryStyles = listOf(entryStylePath),
            ),
        )
    }

    @Test
    fun offlineStoreSavesValidatesRendersShellAndRemoves() {
        val root = Files.createTempDirectory("yunle-offline-store").toFile()
        try {
            val store = NativeGameOfflineStore(root)
            val manifest = buildManifest()

            // Path safety checks
            assertTrue(NativeGameOfflineStore.isSafeRequestPath("/_nuxt/entry.abc123.js"))
            assertTrue(NativeGameOfflineStore.isSafeRequestPath("/games/chaos-athletics/board.png"))
            assertFalse(NativeGameOfflineStore.isSafeRequestPath("/_nuxt/../secret.js"))
            assertFalse(NativeGameOfflineStore.isSafeRequestPath("/_nuxt/%2e%2e/secret.js"))
            assertFalse(NativeGameOfflineStore.isSafeRequestPath("relative/path.js"))

            // SHA-256 mismatch rejected
            try {
                store.save(
                    manifest,
                    mapOf(
                        entryScriptPath to "tampered!".toByteArray(Charsets.UTF_8),
                        entryStylePath to entryStyleBytes,
                    ),
                )
                fail("Expected integrity failure")
            } catch (e: NativeGameResourceCacheException) {
                assertEquals(NativeGameResourceCacheError.INTEGRITY, e.error)
            }
            assertTrue(store.readyGameIds().isEmpty())

            // Valid save
            store.save(
                manifest,
                mapOf(
                    entryScriptPath to entryScriptBytes,
                    entryStylePath to entryStyleBytes,
                ),
            )
            assertEquals(setOf(gameId), store.readyGameIds())
            assertEquals(manifest.version, store.metadata(gameId)?.version)

            val scriptAsset = store.file(entryScriptPath, gameId)
            assertNotNull(scriptAsset)
            assertTrue(scriptAsset!!.data.contentEquals(entryScriptBytes))
            assertEquals("application/javascript", scriptAsset.contentType)
            assertNull(store.file("/_nuxt/../secret.js", gameId))

            val shellHtml = store.shellHtml(gameId)?.toString(Charsets.UTF_8)
            assertNotNull(shellHtml)
            assertTrue(shellHtml!!.contains("""<script type="importmap">{"imports":{"#entry":"$entryScriptPath"}}</script>"""))
            assertTrue(shellHtml.contains("""href="$entryStylePath""""))
            assertTrue(shellHtml.contains("""src="$entryScriptPath""""))

            store.remove(gameId)
            assertTrue(store.readyGameIds().isEmpty())
            assertNull(store.metadata(gameId))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun resourceCacheDownloadsOfflineShellAndClearsBundle() = runBlocking {
        val tempDir = Files.createTempDirectory("yunle-cache-offline").toFile()
        val server = ServerSocket(0, 10, InetAddress.getByName("127.0.0.1"))
        val pool = Executors.newCachedThreadPool()
        val origin = "http://127.0.0.1:${server.localPort}"
        val manifest = buildManifest(origin = origin)
        val manifestJson = JSONObject()
            .put("schemaVersion", 1)
            .put("gameId", manifest.gameId)
            .put("version", manifest.version)
            .put("generatedAt", manifest.generatedAt)
            .put("totalBytes", manifest.totalBytes)
            .put(
                "offlineShell",
                JSONObject()
                    .put("entryScript", entryScriptPath)
                    .put("entryStyles", JSONArray().put(entryStylePath)),
            )
            .put(
                "resources",
                JSONArray().apply {
                    manifest.resources.forEach { res ->
                        put(
                            JSONObject()
                                .put("url", res.url)
                                .put("sha256", res.sha256)
                                .put("byteCount", res.byteCount)
                                .put("contentType", res.contentType)
                                .put("required", true),
                        )
                    }
                },
            )
            .toString()
            .toByteArray(Charsets.UTF_8)

        pool.execute {
            while (!server.isClosed) {
                val sock = runCatching { server.accept() }.getOrNull() ?: break
                pool.execute {
                    sock.use { s ->
                        val input = BufferedInputStream(s.getInputStream())
                        val line = readHttpLine(input) ?: return@use
                        val path = line.split(' ').getOrNull(1).orEmpty()
                        while (!readHttpLine(input).isNullOrEmpty()) {
                            // consume headers
                        }
                        val (contentType, body) = when (path) {
                            "/native/resources/$gameId-v1.json" -> "application/json" to manifestJson
                            entryScriptPath -> "application/javascript" to entryScriptBytes
                            entryStylePath -> "text/css" to entryStyleBytes
                            else -> "text/plain" to ByteArray(0)
                        }
                        val status = if (body.isEmpty()) "404 Not Found" else "200 OK"
                        val out = s.getOutputStream()
                        val header = "HTTP/1.1 $status\r\n" +
                            "Content-Type: $contentType\r\n" +
                            "Cache-Control: public, max-age=31536000, immutable\r\n" +
                            "Content-Length: ${body.size}\r\n" +
                            "Connection: close\r\n\r\n"
                        out.write(header.toByteArray(Charsets.UTF_8))
                        out.write(body)
                        out.flush()
                    }
                }
            }
        }
        try {
            val cacheStore = NativeGameResourceCacheStore(
                rootDir = tempDir,
                allowLocalHttpForTesting = true,
                scope = this,
            )
            val entry = cacheStore.downloadBlocking(
                manifestUrl = "$origin/native/resources/$gameId-v1.json",
                gameId = gameId,
                profileKey = "guest",
            )
            assertEquals(gameId, entry.gameId)
            assertTrue(cacheStore.hasOfflineBundle(gameId))
            assertEquals(manifest.version, cacheStore.offlineBundleVersion(gameId))
            assertNotNull(cacheStore.offlineStore.shellHtml(gameId))

            cacheStore.clear(gameId = gameId, profileKey = "guest")
            val deadline = System.currentTimeMillis() + 3_000L
            while (cacheStore.hasOfflineBundle(gameId) && System.currentTimeMillis() < deadline) {
                delay(20)
            }
            assertFalse(cacheStore.hasOfflineBundle(gameId))
        } finally {
            runCatching { server.close() }
            pool.shutdownNow()
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun localGameServerServesSpaAssetsAndRelaysWebSocketFrames() {
        val root = Files.createTempDirectory("yunle-local-server").toFile()
        val server = LocalGameServer()
        try {
            val store = NativeGameOfflineStore(root)
            val manifest = buildManifest()
            store.save(
                manifest,
                mapOf(
                    entryScriptPath to entryScriptBytes,
                    entryStylePath to entryStyleBytes,
                ),
            )

            // Policy blocks loopback HTTP when no local server is active
            assertFalse(HostNavigationPolicy.isSupportedUrl("http://127.0.0.1:18148/games/$gameId/lan", false))

            val session = server.startLanParty(
                gameId = gameId,
                store = store,
                lanIpOverride = "192.168.1.42",
                bindHostOverride = "127.0.0.1",
                preferredPort = 0,
            )
            assertEquals("http://192.168.1.42:${session.port}/games/$gameId/lan-controller", session.controllerJoinUrl)
            assertNotNull(session.hostToken)

            // Policy permits only the exact active loopback origin
            assertTrue(HostNavigationPolicy.isSupportedUrl("${session.loopbackOrigin}/games/$gameId/lan", false))
            assertFalse(HostNavigationPolicy.isSupportedUrl("http://127.0.0.1:${session.port + 1}/games/$gameId/lan", false))
            assertFalse(HostNavigationPolicy.isSupportedUrl("http://192.168.1.42:${session.port}/games/$gameId/lan", false))

            // 1. SPA HTML route (no-store)
            val spaConn = URL("${session.loopbackOrigin}/games/$gameId/lan").openConnection() as HttpURLConnection
            assertEquals(200, spaConn.responseCode)
            assertEquals("no-store", spaConn.getHeaderField("Cache-Control"))
            val html = spaConn.inputStream.bufferedReader().readText()
            assertTrue(html.contains(entryScriptPath))
            spaConn.disconnect()

            // 2. Static asset route (immutable)
            val assetConn = URL("${session.loopbackOrigin}$entryScriptPath").openConnection() as HttpURLConnection
            assertEquals(200, assetConn.responseCode)
            assertTrue(assetConn.getHeaderField("Cache-Control").orEmpty().contains("immutable"))
            assertEquals("*", assetConn.getHeaderField("Access-Control-Allow-Origin"))
            assertTrue(assetConn.inputStream.readBytes().contentEquals(entryScriptBytes))
            assetConn.disconnect()

            // 3. Unknown and traversal paths -> 404
            val badConn = URL("${session.loopbackOrigin}/games/$gameId/../secret").openConnection() as HttpURLConnection
            assertEquals(404, badConn.responseCode)
            badConn.disconnect()

            // 4. WebSocket host auth rejects wrong token with 403
            val badStatus = tryWsHandshake("127.0.0.1", session.port, "/ws?role=host&token=wrong")
            assertTrue("Expected 403, got $badStatus", badStatus.startsWith("HTTP/1.1 403"))

            // 5. WebSocket relay between host and client
            Socket("127.0.0.1", session.port).use { hostSock ->
                Socket("127.0.0.1", session.port).use { clientSock ->
                    hostSock.soTimeout = 3_000
                    clientSock.soTimeout = 3_000
                    val hostIn = BufferedInputStream(hostSock.getInputStream())
                    val hostOut = hostSock.getOutputStream()
                    val clientIn = BufferedInputStream(clientSock.getInputStream())
                    val clientOut = clientSock.getOutputStream()

                    val hostStatus = performWsUpgrade(hostIn, hostOut, "/ws?role=host&token=${session.hostToken}")
                    assertTrue(hostStatus.startsWith("HTTP/1.1 101"))

                    val clientStatus = performWsUpgrade(clientIn, clientOut, "/ws?role=client")
                    assertTrue(clientStatus.startsWith("HTTP/1.1 101"))

                    // Host receives peer-open
                    val openMsg = JSONObject(readWsText(hostIn))
                    assertEquals("peer-open", openMsg.getString("kind"))
                    val peerId = openMsg.getString("peerId")
                    assertTrue(peerId.startsWith("p_"))

                    // Client sends message -> host receives peer-message
                    sendMaskedWsText(clientOut, """{"type":"input","button":"jump"}""")
                    val peerMsg = JSONObject(readWsText(hostIn))
                    assertEquals("peer-message", peerMsg.getString("kind"))
                    assertEquals(peerId, peerMsg.getString("peerId"))
                    assertEquals("jump", peerMsg.getJSONObject("payload").getString("button"))

                    // Host sends targeted send -> client receives payload
                    sendMaskedWsText(
                        hostOut,
                        JSONObject()
                            .put("kind", "send")
                            .put("peerId", peerId)
                            .put("payload", JSONObject().put("state", "ready"))
                            .toString(),
                    )
                    val directMsg = JSONObject(readWsText(clientIn))
                    assertEquals("ready", directMsg.getString("state"))

                    // Host broadcasts -> client receives payload
                    sendMaskedWsText(
                        hostOut,
                        JSONObject()
                            .put("kind", "broadcast")
                            .put("payload", JSONObject().put("round", 2))
                            .toString(),
                    )
                    val broadcastMsg = JSONObject(readWsText(clientIn))
                    assertEquals(2, broadcastMsg.getInt("round"))

                    // Client closes -> host receives peer-close
                    clientSock.close()
                    val closeMsg = JSONObject(readWsText(hostIn))
                    assertEquals("peer-close", closeMsg.getString("kind"))
                    assertEquals(peerId, closeMsg.getString("peerId"))
                }
            }
        } finally {
            server.stop()
            assertNull(LocalGameServer.activeLoopbackOrigin)
            root.deleteRecursively()
        }
    }

    private fun tryWsHandshake(host: String, port: Int, path: String): String = Socket(host, port).use { sock ->
        sock.soTimeout = 3_000
        performWsUpgrade(BufferedInputStream(sock.getInputStream()), sock.getOutputStream(), path)
    }

    private fun performWsUpgrade(input: InputStream, output: OutputStream, path: String): String {
        val nonce = ByteArray(16).also { SecureRandom().nextBytes(it) }
        val key = Base64.getEncoder().encodeToString(nonce)
        val req = "GET $path HTTP/1.1\r\n" +
            "Host: 127.0.0.1\r\n" +
            "Upgrade: websocket\r\n" +
            "Connection: Upgrade\r\n" +
            "Sec-WebSocket-Key: $key\r\n" +
            "Sec-WebSocket-Version: 13\r\n\r\n"
        output.write(req.toByteArray(Charsets.UTF_8))
        output.flush()
        val statusLine = readHttpLine(input).orEmpty()
        while (!readHttpLine(input).isNullOrEmpty()) {
            // drain headers
        }
        return statusLine
    }

    private fun sendMaskedWsText(output: OutputStream, text: String) {
        val payload = text.toByteArray(Charsets.UTF_8)
        val mask = byteArrayOf(0x11, 0x22, 0x33, 0x44)
        val out = ByteArrayOutputStream()
        out.write(0x81) // FIN + Text
        when {
            payload.size < 126 -> out.write(0x80 or payload.size)
            payload.size <= 0xFFFF -> {
                out.write(0x80 or 126)
                out.write((payload.size shr 8) and 0xFF)
                out.write(payload.size and 0xFF)
            }
            else -> throw IllegalArgumentException("Payload too large for test helper")
        }
        out.write(mask)
        for (i in payload.indices) {
            out.write(payload[i].toInt() xor mask[i % 4].toInt())
        }
        output.write(out.toByteArray())
        output.flush()
    }

    private fun readWsText(input: InputStream): String {
        val b0 = input.read()
        val b1 = input.read()
        if (b0 == -1 || b1 == -1) throw EOFException("Unexpected EOF reading WS frame")
        var len = (b1 and 0x7F)
        if (len == 126) {
            len = (input.read() shl 8) or input.read()
        }
        val buf = ByteArray(len)
        var offset = 0
        while (offset < len) {
            val r = input.read(buf, offset, len - offset)
            if (r <= 0) throw EOFException("Truncated WS payload")
            offset += r
        }
        return buf.toString(Charsets.UTF_8)
    }

    private fun readHttpLine(input: InputStream): String? {
        val out = ByteArrayOutputStream()
        var prev = -1
        while (true) {
            val b = input.read()
            if (b == -1) return if (out.size() == 0) null else out.toString("UTF-8")
            if (b == '\n'.code) {
                val bytes = out.toByteArray()
                val end = if (prev == '\r'.code && bytes.isNotEmpty()) bytes.size - 1 else bytes.size
                return String(bytes, 0, end, Charsets.UTF_8)
            }
            out.write(b)
            prev = b
        }
    }
}
