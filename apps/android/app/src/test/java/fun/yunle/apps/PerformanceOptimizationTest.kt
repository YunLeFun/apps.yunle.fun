package `fun`.yunle.apps

import `fun`.yunle.apps.catalog.DeveloperProfileService
import `fun`.yunle.apps.diagnostics.DiagnosticLogLevel
import `fun`.yunle.apps.diagnostics.DiagnosticLogStore
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.BufferedInputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.nio.file.Files
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

class PerformanceOptimizationTest {
    @Test
    fun developerProfileServiceCachesWithinTtlAndRefetchesAfterExpiry() = runBlocking {
        val hitCount = AtomicInteger(0)
        val server = ServerSocket(0, 10, InetAddress.getByName("127.0.0.1"))
        val pool = Executors.newCachedThreadPool()
        val origin = "http://127.0.0.1:${server.localPort}"
        pool.execute {
            while (!server.isClosed) {
                val sock = runCatching { server.accept() }.getOrNull() ?: break
                pool.execute {
                    sock.use { s ->
                        val input = BufferedInputStream(s.getInputStream())
                        val line = StringBuilder()
                        while (true) {
                            val b = input.read()
                            if (b == -1 || b == '\n'.code) break
                            line.append(b.toChar())
                        }
                        hitCount.incrementAndGet()
                        val body = JSONObject()
                            .put("ownerLogin", "yunyoujun")
                            .put("items", JSONArray())
                            .toString()
                            .toByteArray(Charsets.UTF_8)
                        val header = "HTTP/1.1 200 OK\r\n" +
                            "Content-Type: application/json; charset=utf-8\r\n" +
                            "Content-Length: ${body.size}\r\n" +
                            "Connection: close\r\n\r\n"
                        s.getOutputStream().write(header.toByteArray(Charsets.UTF_8))
                        s.getOutputStream().write(body)
                        s.getOutputStream().flush()
                    }
                }
            }
        }
        try {
            var clock = 1_000_000L
            val service = DeveloperProfileService(origin = origin, nowMillis = { clock })

            val first = service.cachedProfile("yunyoujun")
            assertEquals("yunyoujun", first.ownerLogin)
            assertEquals(1, hitCount.get())

            // Within 60s TTL -> cache hit, no network call
            clock += 30_000L
            val second = service.cachedProfile("yunyoujun")
            assertEquals("yunyoujun", second.ownerLogin)
            assertEquals(1, hitCount.get())

            // Past 60s TTL -> re-fetch
            clock += 31_000L
            val third = service.cachedProfile("yunyoujun")
            assertEquals("yunyoujun", third.ownerLogin)
            assertEquals(2, hitCount.get())

            // Uncached profile() always hits network for launch authorization safety
            service.profile("yunyoujun")
            assertEquals(3, hitCount.get())
        } finally {
            runCatching { server.close() }
            pool.shutdownNow()
        }
    }

    @Test
    fun diagnosticLogStoreCoalescedWritesFlushSafelyAcrossAccountSwitch() {
        val dir = Files.createTempDirectory("yunle-diag-perf").toFile()
        val now = 1_700_000_000_000L
        try {
            val store = DiagnosticLogStore(dir) { now }
            store.activateAccount("user_A")
            repeat(5) { idx ->
                store.record(DiagnosticLogLevel.INFO, "event-$idx")
            }
            assertEquals(5, store.entries.value.size)

            // Switching accounts flushes outgoing scope before reading incoming scope
            store.activateAccount("user_B")
            assertTrue(store.entries.value.isEmpty())
            store.record(DiagnosticLogLevel.WARN, "b-only")
            assertEquals(1, store.entries.value.size)

            // Switching back to A restores all 5 A entries without B leakage
            store.activateAccount("user_A")
            assertEquals(5, store.entries.value.size)
            assertTrue(store.entries.value.none { it.message == "b-only" })

            // Fresh instance reads flushed state from disk
            store.flush()
            val reloaded = DiagnosticLogStore(dir) { now }
            reloaded.activateAccount("user_B")
            assertEquals(1, reloaded.entries.value.size)
            assertEquals("b-only", reloaded.entries.value.first().message)
        } finally {
            dir.deleteRecursively()
        }
    }
}
