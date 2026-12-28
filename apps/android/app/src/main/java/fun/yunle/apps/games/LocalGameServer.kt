package `fun`.yunle.apps.games

import `fun`.yunle.apps.cache.NativeGameOfflineStore
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.net.URI
import java.net.URLDecoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

internal sealed class LocalGameServerException(
    override val message: String,
    cause: Throwable? = null,
) : Exception(message, cause) {
    class BundleMissing : LocalGameServerException("请先下载离线游戏包，再开启断网或局域网游玩。")
    class NoLanInterface :
        LocalGameServerException("未检测到可用的局域网 IP。请连接到同一 Wi-Fi 或开启个人热点后重试。")

    class StartFailed(detail: String, cause: Throwable? = null) :
        LocalGameServerException("本地游戏服务启动失败：$detail", cause)
}

/**
 * Unified loopback offline HTTP server and LAN Party HTTP + RFC 6455 WebSocket relay.
 * Strictly serves verified static files and relays JSON frames; carries zero game rules.
 */
internal class LocalGameServer {
    sealed class Mode {
        data class Loopback(val gameId: String) : Mode()
        data class LanParty(val gameId: String) : Mode()
    }

    data class ActiveSession(
        val mode: Mode,
        val gameId: String,
        val port: Int,
        val loopbackOrigin: String,
        val lanOrigin: String?,
        val hostToken: String?,
        val controllerJoinUrl: String?,
    )

    private val lock = Any()

    @Volatile
    var session: ActiveSession? = null
        private set

    private var core: ServerCore? = null

    fun startLoopback(
        gameId: String,
        store: NativeGameOfflineStore,
        preferredPort: Int = PREFERRED_PORT,
    ): ActiveSession = synchronized(lock) {
        val current = session
        if (current != null && current.mode == Mode.Loopback(gameId)) {
            return current
        }
        stopLocked()
        if (store.metadata(gameId) == null) {
            throw LocalGameServerException.BundleMissing()
        }
        val started = startCore(
            mode = Mode.Loopback(gameId),
            bindHost = "127.0.0.1",
            preferredPort = preferredPort,
            store = store,
            lanIp = null,
            hostToken = null,
        )
        session = started
        activeLoopbackOrigin = started.loopbackOrigin
        started
    }

    fun startLanParty(
        gameId: String,
        store: NativeGameOfflineStore,
        lanIpOverride: String? = null,
        bindHostOverride: String? = null,
        preferredPort: Int = PREFERRED_PORT,
    ): ActiveSession = synchronized(lock) {
        stopLocked()
        if (store.metadata(gameId) == null) {
            throw LocalGameServerException.BundleMissing()
        }
        val lanIp = lanIpOverride ?: discoverLanIPv4()
            ?: throw LocalGameServerException.NoLanInterface()
        val hostToken = generateHexToken(32)
        val started = startCore(
            mode = Mode.LanParty(gameId),
            bindHost = bindHostOverride ?: "0.0.0.0",
            preferredPort = preferredPort,
            store = store,
            lanIp = lanIp,
            hostToken = hostToken,
        )
        session = started
        activeLoopbackOrigin = started.loopbackOrigin
        started
    }

    fun stop() = synchronized(lock) {
        stopLocked()
    }

    private fun stopLocked() {
        core?.stop()
        core = null
        session = null
        activeLoopbackOrigin = null
    }

    private fun startCore(
        mode: Mode,
        bindHost: String,
        preferredPort: Int,
        store: NativeGameOfflineStore,
        lanIp: String?,
        hostToken: String?,
    ): ActiveSession {
        val (gameId, lanEnabled) = when (mode) {
            is Mode.Loopback -> mode.gameId to false
            is Mode.LanParty -> mode.gameId to true
        }
        val instance = ServerCore(
            gameId = gameId,
            lanEnabled = lanEnabled,
            store = store,
            hostToken = hostToken,
        )
        val boundPort = try {
            instance.start(bindHost, preferredPort)
        } catch (_: Throwable) {
            try {
                instance.start(bindHost, 0)
            } catch (t: Throwable) {
                instance.stop()
                throw LocalGameServerException.StartFailed(t.message ?: "bind failed", t)
            }
        }
        core = instance
        val loopbackOrigin = "http://127.0.0.1:$boundPort"
        val lanOrigin = lanIp?.let { "http://$it:$boundPort" }
        val joinUrl = lanOrigin?.let { "$it/games/$gameId/lan-controller" }
        return ActiveSession(
            mode = mode,
            gameId = gameId,
            port = boundPort,
            loopbackOrigin = loopbackOrigin,
            lanOrigin = lanOrigin,
            hostToken = hostToken,
            controllerJoinUrl = joinUrl,
        )
    }

    private class ServerCore(
        private val gameId: String,
        private val lanEnabled: Boolean,
        private val store: NativeGameOfflineStore,
        private val hostToken: String?,
    ) {
        private val running = AtomicBoolean(false)
        private val executor: ExecutorService = Executors.newCachedThreadPool { runnable ->
            Thread(runnable, "yunle-local-game-server").apply { isDaemon = true }
        }
        private var serverSocket: ServerSocket? = null
        private val wsLock = Any()
        private val hostSocket = AtomicReference<WsConnection?>(null)
        private val clientSockets = ConcurrentHashMap<String, WsConnection>()
        private val allSockets = ConcurrentHashMap.newKeySet<Socket>()

        fun start(bindHost: String, port: Int): Int {
            val socket = ServerSocket()
            socket.reuseAddress = true
            socket.bind(InetSocketAddress(InetAddress.getByName(bindHost), port), 50)
            serverSocket = socket
            running.set(true)
            executor.execute { acceptLoop(socket) }
            return socket.localPort
        }

        fun stop() {
            running.set(false)
            runCatching { serverSocket?.close() }
            serverSocket = null
            hostSocket.getAndSet(null)?.close()
            // Concurrent removal can invalidate Kotlin toList()'s size == 1 fast path.
            // ArrayList copies through the concurrent collection's toArray() instead.
            val clients = ArrayList(clientSockets.values)
            clientSockets.clear()
            clients.forEach { it.close() }
            val sockets = ArrayList(allSockets)
            allSockets.clear()
            sockets.forEach { runCatching { it.close() } }
            executor.shutdownNow()
        }

        private fun acceptLoop(server: ServerSocket) {
            while (running.get() && !server.isClosed) {
                val socket = runCatching { server.accept() }.getOrNull() ?: break
                allSockets.add(socket)
                executor.execute { handleSocket(socket) }
            }
        }

        private fun handleSocket(socket: Socket) {
            var keepOpenForWs = false
            try {
                socket.tcpNoDelay = true
                socket.soTimeout = 15_000
                val input = BufferedInputStream(socket.getInputStream())
                val output = socket.getOutputStream()
                val headerBytes = readHeaderBlock(input) ?: return
                val headerText = headerBytes.toString(Charsets.UTF_8)
                val lines = headerText.split("\r\n")
                if (lines.isEmpty()) {
                    sendHttp(output, "400 Bad Request", "text/plain; charset=utf-8", ByteArray(0))
                    return
                }
                val requestTokens = lines.first().split(' ')
                if (requestTokens.size < 2) {
                    sendHttp(output, "400 Bad Request", "text/plain; charset=utf-8", ByteArray(0))
                    return
                }
                val method = requestTokens[0].uppercase(Locale.ROOT)
                val target = requestTokens[1]
                val headers = linkedMapOf<String, String>()
                for (line in lines.drop(1)) {
                    val colon = line.indexOf(':')
                    if (colon <= 0) continue
                    headers[line.substring(0, colon).trim().lowercase(Locale.ROOT)] =
                        line.substring(colon + 1).trim()
                }
                val uri = runCatching { URI(if (target.startsWith("/")) "http://local$target" else target) }.getOrNull()
                if (uri == null) {
                    sendHttp(output, "400 Bad Request", "text/plain; charset=utf-8", ByteArray(0))
                    return
                }
                val path = uri.rawPath.orEmpty().ifEmpty { "/" }
                val queryParams = parseQuery(uri.rawQuery)

                val isUpgrade = headers["upgrade"]?.equals("websocket", ignoreCase = true) == true
                if (lanEnabled && path == "/ws" && isUpgrade && method == "GET") {
                    keepOpenForWs = handleWebSocketUpgrade(socket, input, output, queryParams, headers)
                    return
                }

                if (method != "GET" && method != "HEAD") {
                    sendHttp(
                        output,
                        "405 Method Not Allowed",
                        "text/plain; charset=utf-8",
                        "Method Not Allowed".toByteArray(Charsets.UTF_8),
                    )
                    return
                }
                val headOnly = method == "HEAD"

                if (isAllowedSpaRoute(path)) {
                    val html = store.shellHtml(gameId)
                    if (html != null) {
                        sendHttp(
                            output,
                            "200 OK",
                            "text/html; charset=utf-8",
                            html,
                            extraHeaders = mapOf("Cache-Control" to "no-store"),
                            headOnly = headOnly,
                        )
                    } else {
                        sendHttp(
                            output,
                            "404 Not Found",
                            "text/plain; charset=utf-8",
                            "Not Found".toByteArray(Charsets.UTF_8),
                            headOnly = headOnly,
                        )
                    }
                    return
                }

                if (!NativeGameOfflineStore.isSafeRequestPath(path) ||
                    (!path.startsWith("/_nuxt/") && !path.startsWith("/games/$gameId/"))
                ) {
                    sendHttp(
                        output,
                        "404 Not Found",
                        "text/plain; charset=utf-8",
                        "Not Found".toByteArray(Charsets.UTF_8),
                        headOnly = headOnly,
                    )
                    return
                }

                val asset = store.file(path, gameId)
                if (asset != null) {
                    sendHttp(
                        output,
                        "200 OK",
                        asset.contentType,
                        asset.data,
                        extraHeaders = mapOf(
                            "Cache-Control" to "public, max-age=31536000, immutable",
                            "Access-Control-Allow-Origin" to "*",
                        ),
                        headOnly = headOnly,
                    )
                } else {
                    sendHttp(
                        output,
                        "404 Not Found",
                        "text/plain; charset=utf-8",
                        "Not Found".toByteArray(Charsets.UTF_8),
                        headOnly = headOnly,
                    )
                }
            } catch (_: Throwable) {
                // Connection dropped or malformed request; close quietly.
            } finally {
                if (!keepOpenForWs) {
                    allSockets.remove(socket)
                    runCatching { socket.close() }
                }
            }
        }

        private fun handleWebSocketUpgrade(
            socket: Socket,
            input: InputStream,
            output: OutputStream,
            queryParams: Map<String, String>,
            headers: Map<String, String>,
        ): Boolean {
            val key = headers["sec-websocket-key"]?.takeIf { it.isNotBlank() }
            if (key == null) {
                sendHttp(
                    output,
                    "400 Bad Request",
                    "text/plain; charset=utf-8",
                    "Missing Sec-WebSocket-Key".toByteArray(Charsets.UTF_8),
                )
                return false
            }
            val role = queryParams["role"] ?: "client"
            val acceptKey = webSocketAccept(key)
            val isHost = when (role) {
                "host" -> {
                    val token = queryParams["token"].orEmpty()
                    val expected = hostToken
                    if (!socket.inetAddress.isLoopbackAddress ||
                        expected == null ||
                        !constantTimeEquals(token, expected)
                    ) {
                        sendHttp(
                            output,
                            "403 Forbidden",
                            "text/plain; charset=utf-8",
                            "Forbidden".toByteArray(Charsets.UTF_8),
                        )
                        return false
                    }
                    true
                }
                "client" -> {
                    if (clientSockets.size >= MAX_CLIENTS) {
                        sendHttp(
                            output,
                            "503 Service Unavailable",
                            "text/plain; charset=utf-8",
                            "Room Full".toByteArray(Charsets.UTF_8),
                        )
                        return false
                    }
                    false
                }
                else -> {
                    sendHttp(
                        output,
                        "400 Bad Request",
                        "text/plain; charset=utf-8",
                        "Invalid role".toByteArray(Charsets.UTF_8),
                    )
                    return false
                }
            }

            socket.soTimeout = 0
            val response = buildString {
                append("HTTP/1.1 101 Switching Protocols\r\n")
                append("Upgrade: websocket\r\n")
                append("Connection: Upgrade\r\n")
                append("Sec-WebSocket-Accept: ").append(acceptKey).append("\r\n\r\n")
            }
            output.write(response.toByteArray(Charsets.UTF_8))
            output.flush()

            val peerId = if (isHost) null else "p_${UUID.randomUUID().toString().replace("-", "").take(12).lowercase(Locale.ROOT)}"
            val wsConn = WsConnection(socket, input, output, peerId, isHost)
            val previousHost: WsConnection?
            val openPeerIds: List<String>
            synchronized(wsLock) {
                if (isHost) {
                    previousHost = hostSocket.getAndSet(wsConn)
                    openPeerIds = clientSockets.keys.sorted()
                } else {
                    previousHost = null
                    openPeerIds = if (peerId != null) {
                        clientSockets[peerId] = wsConn
                        listOf(peerId)
                    } else {
                        emptyList()
                    }
                }
            }
            previousHost?.close()
            for (openId in openPeerIds) {
                val msg = JSONObject().put("kind", "peer-open").put("peerId", openId)
                if (isHost) {
                    wsConn.sendText(msg.toString())
                } else {
                    notifyHost(msg)
                }
            }

            executor.execute {
                try {
                    runWebSocketLoop(wsConn)
                } finally {
                    if (isHost) {
                        hostSocket.compareAndSet(wsConn, null)
                    } else if (peerId != null && clientSockets.remove(peerId, wsConn)) {
                        notifyHost(JSONObject().put("kind", "peer-close").put("peerId", peerId))
                    }
                    wsConn.close()
                    allSockets.remove(socket)
                }
            }
            return true
        }

        private fun runWebSocketLoop(conn: WsConnection) {
            var fragmentedOpcode = -1
            val fragmentedBuffer = ByteArrayOutputStream()
            while (running.get() && !conn.isClosed) {
                val frame = readWebSocketFrame(conn.input) ?: break
                when (frame.opcode) {
                    0x08 -> { // Close
                        conn.sendFrame(0x08, ByteArray(0))
                        break
                    }
                    0x09 -> { // Ping
                        conn.sendFrame(0x0A, frame.payload)
                    }
                    0x0A -> Unit // Pong
                    0x01 -> { // Text
                        if (frame.fin) {
                            handleWebSocketText(conn, frame.payload.toString(Charsets.UTF_8))
                        } else {
                            fragmentedOpcode = 0x01
                            fragmentedBuffer.reset()
                            fragmentedBuffer.write(frame.payload)
                        }
                    }
                    0x00 -> { // Continuation
                        if (fragmentedOpcode == -1) continue
                        if (fragmentedBuffer.size() + frame.payload.size > MAX_FRAME_PAYLOAD_BYTES) break
                        fragmentedBuffer.write(frame.payload)
                        if (frame.fin) {
                            val assembled = fragmentedBuffer.toByteArray()
                            val activeOpcode = fragmentedOpcode
                            fragmentedOpcode = -1
                            fragmentedBuffer.reset()
                            if (activeOpcode == 0x01) {
                                handleWebSocketText(conn, assembled.toString(Charsets.UTF_8))
                            }
                        }
                    }
                }
            }
        }

        private fun handleWebSocketText(conn: WsConnection, text: String) {
            val obj = runCatching { JSONObject(text) }.getOrNull() ?: return
            if (conn.isHost) {
                val kind = obj.optString("kind", "")
                val payload = obj.opt("payload") ?: return
                val payloadText = when (payload) {
                    is JSONObject -> payload.toString()
                    else -> return
                }
                if (kind == "send") {
                    val targetPeerId = obj.optString("peerId", "")
                    if (targetPeerId.isNotEmpty()) {
                        clientSockets[targetPeerId]?.sendText(payloadText)
                    }
                } else if (kind == "broadcast") {
                    for (client in clientSockets.values) {
                        client.sendText(payloadText)
                    }
                }
            } else {
                val peerId = conn.peerId ?: return
                if (text.toByteArray(Charsets.UTF_8).size > MAX_CLIENT_MESSAGE_BYTES) return
                notifyHost(
                    JSONObject()
                        .put("kind", "peer-message")
                        .put("peerId", peerId)
                        .put("payload", obj),
                )
            }
        }

        private fun notifyHost(json: JSONObject) {
            hostSocket.get()?.sendText(json.toString())
        }

        private fun isAllowedSpaRoute(rawPath: String): Boolean {
            val path = if (rawPath.length > 1 && rawPath.endsWith('/')) rawPath.dropLast(1) else rawPath
            val baseRoutes = setOf(
                "/games/$gameId",
                "/games/$gameId/local",
                "/games/$gameId/party",
                "/games/$gameId/computer",
                "/games/$gameId/tutorial",
                "/games/$gameId/pve",
            )
            if (path in baseRoutes) return true
            if (path == "/games/chaos-athletics/lan" || path == "/games/chaos-athletics/lan-controller") {
                return lanEnabled && gameId == "chaos-athletics"
            }
            return false
        }

        private class WsFrame(val fin: Boolean, val opcode: Int, val payload: ByteArray)

        private class WsConnection(
            val socket: Socket,
            val input: InputStream,
            private val output: OutputStream,
            val peerId: String?,
            val isHost: Boolean,
        ) {
            private val writeLock = Any()
            private val closedFlag = AtomicBoolean(false)
            val isClosed: Boolean get() = closedFlag.get() || socket.isClosed

            fun sendText(text: String) {
                sendFrame(0x01, text.toByteArray(Charsets.UTF_8))
            }

            fun sendFrame(opcode: Int, payload: ByteArray) {
                if (closedFlag.get()) return
                val header = ByteArrayOutputStream(10)
                header.write(0x80 or (opcode and 0x0F))
                when {
                    payload.size < 126 -> header.write(payload.size)
                    payload.size <= 0xFFFF -> {
                        header.write(126)
                        header.write((payload.size shr 8) and 0xFF)
                        header.write(payload.size and 0xFF)
                    }
                    else -> {
                        header.write(127)
                        val len = payload.size.toLong()
                        for (shift in 56 downTo 0 step 8) {
                            header.write(((len ushr shift) and 0xFFL).toInt())
                        }
                    }
                }
                synchronized(writeLock) {
                    runCatching {
                        output.write(header.toByteArray())
                        output.write(payload)
                        output.flush()
                    }.onFailure {
                        close()
                    }
                }
            }

            fun close() {
                if (closedFlag.compareAndSet(false, true)) {
                    runCatching { socket.close() }
                }
            }
        }

        private fun readHeaderBlock(input: InputStream): ByteArray? {
            val out = ByteArrayOutputStream()
            while (out.size() <= MAX_HEADER_BYTES) {
                val b = input.read()
                if (b == -1) return null
                out.write(b)
                val bytes = out.toByteArray()
                val n = bytes.size
                if (n >= 4 &&
                    bytes[n - 4] == '\r'.code.toByte() &&
                    bytes[n - 3] == '\n'.code.toByte() &&
                    bytes[n - 2] == '\r'.code.toByte() &&
                    bytes[n - 1] == '\n'.code.toByte()
                ) {
                    return bytes.copyOf(n - 4)
                }
            }
            return null
        }

        private fun readWebSocketFrame(input: InputStream): WsFrame? = try {
            val b0 = readByte(input)
            val b1 = readByte(input)
            val fin = (b0 and 0x80) != 0
            val opcode = b0 and 0x0F
            val masked = (b1 and 0x80) != 0
            var length = (b1 and 0x7F).toLong()
            if (length == 126L) {
                val h = readByte(input)
                val l = readByte(input)
                length = ((h shl 8) or l).toLong()
            } else if (length == 127L) {
                length = 0L
                repeat(8) {
                    length = (length shl 8) or readByte(input).toLong()
                }
            }
            if (length < 0L || length > MAX_FRAME_PAYLOAD_BYTES.toLong()) return null
            val mask = if (masked) readFully(input, 4) else null
            val payload = readFully(input, length.toInt())
            if (mask != null) {
                for (i in payload.indices) {
                    payload[i] = (payload[i].toInt() xor mask[i % 4].toInt()).toByte()
                }
            }
            WsFrame(fin = fin, opcode = opcode, payload = payload)
        } catch (_: IOException) {
            null
        }

        private fun readByte(input: InputStream): Int {
            val v = input.read()
            if (v == -1) throw EOFException()
            return v
        }

        private fun readFully(input: InputStream, count: Int): ByteArray {
            val buf = ByteArray(count)
            var offset = 0
            while (offset < count) {
                val read = input.read(buf, offset, count - offset)
                if (read <= 0) throw EOFException()
                offset += read
            }
            return buf
        }

        private fun sendHttp(
            output: OutputStream,
            status: String,
            contentType: String,
            body: ByteArray,
            extraHeaders: Map<String, String> = emptyMap(),
            headOnly: Boolean = false,
        ) {
            val header = buildString {
                append("HTTP/1.1 ").append(status).append("\r\n")
                append("Content-Type: ").append(contentType).append("\r\n")
                append("Content-Length: ").append(body.size).append("\r\n")
                for ((k, v) in extraHeaders) {
                    append(k).append(": ").append(v).append("\r\n")
                }
                append("Connection: close\r\n\r\n")
            }
            output.write(header.toByteArray(Charsets.UTF_8))
            if (!headOnly && body.isNotEmpty()) {
                output.write(body)
            }
            output.flush()
        }

        private fun parseQuery(rawQuery: String?): Map<String, String> {
            if (rawQuery.isNullOrEmpty()) return emptyMap()
            val result = linkedMapOf<String, String>()
            for (entry in rawQuery.split('&')) {
                if (entry.isEmpty()) continue
                val idx = entry.indexOf('=')
                val key = runCatching {
                    URLDecoder.decode(if (idx >= 0) entry.substring(0, idx) else entry, Charsets.UTF_8.name())
                }.getOrNull() ?: continue
                val value = if (idx >= 0) {
                    runCatching {
                        URLDecoder.decode(entry.substring(idx + 1), Charsets.UTF_8.name())
                    }.getOrNull() ?: continue
                } else {
                    ""
                }
                result[key] = value
            }
            return result
        }

        companion object {
            private const val MAX_CLIENTS = 24
            private const val MAX_HEADER_BYTES = 16_384
            private const val MAX_FRAME_PAYLOAD_BYTES = 65_536
            private const val MAX_CLIENT_MESSAGE_BYTES = 16_384
            private const val WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

            private fun webSocketAccept(key: String): String {
                val input = (key.trim() + WS_GUID).toByteArray(Charsets.UTF_8)
                val digest = MessageDigest.getInstance("SHA-1").digest(input)
                return Base64.getEncoder().encodeToString(digest)
            }

            private fun constantTimeEquals(a: String, b: String): Boolean {
                val lhs = a.toByteArray(Charsets.UTF_8)
                val rhs = b.toByteArray(Charsets.UTF_8)
                if (lhs.size != rhs.size) return false
                var diff = 0
                for (i in lhs.indices) {
                    diff = diff or (lhs[i].toInt() xor rhs[i].toInt())
                }
                return diff == 0
            }
        }
    }

    companion object {
        val shared = LocalGameServer()
        const val PREFERRED_PORT = 18148

        @Volatile
        var activeLoopbackOrigin: String? = null
            internal set

        fun discoverLanIPv4(): String? {
            val candidates = mutableListOf<Pair<Int, String>>()
            val interfaces = runCatching { NetworkInterface.getNetworkInterfaces() }.getOrNull() ?: return null
            while (interfaces.hasMoreElements()) {
                val iface = interfaces.nextElement()
                val up = runCatching { iface.isUp && !iface.isLoopback }.getOrDefault(false)
                if (!up) continue
                val name = iface.name.orEmpty().lowercase(Locale.ROOT)
                val priority = when {
                    name.startsWith("wlan") -> 0
                    name.startsWith("ap") || name.startsWith("swlan") -> 1
                    name.startsWith("eth") -> 2
                    else -> 3
                }
                val addrs = iface.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (addr is Inet4Address && !addr.isLoopbackAddress) {
                        val ip = addr.hostAddress ?: continue
                        if (isPrivateIPv4(ip)) {
                            candidates.add(priority to ip)
                        }
                    }
                }
            }
            return candidates.minByOrNull { it.first }?.second
        }

        internal fun isPrivateIPv4(ip: String): Boolean {
            val parts = ip.split('.').mapNotNull { it.toIntOrNull() }
            if (parts.size != 4) return false
            return parts[0] == 10 ||
                (parts[0] == 172 && parts[1] in 16..31) ||
                (parts[0] == 192 && parts[1] == 168)
        }

        private fun generateHexToken(byteCount: Int): String {
            val bytes = ByteArray(byteCount)
            SecureRandom().nextBytes(bytes)
            return bytes.joinToString("") { "%02x".format(it) }
        }
    }
}
