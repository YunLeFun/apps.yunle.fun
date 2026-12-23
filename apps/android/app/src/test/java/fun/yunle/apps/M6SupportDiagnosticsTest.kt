package `fun`.yunle.apps

import `fun`.yunle.apps.account.AccountStore
import `fun`.yunle.apps.account.AuthorizedAccount
import `fun`.yunle.apps.diagnostics.DiagnosticClientContext
import `fun`.yunle.apps.diagnostics.DiagnosticError
import `fun`.yunle.apps.diagnostics.DiagnosticException
import `fun`.yunle.apps.diagnostics.DiagnosticLogEntry
import `fun`.yunle.apps.diagnostics.DiagnosticLogLevel
import `fun`.yunle.apps.diagnostics.DiagnosticLogStore
import `fun`.yunle.apps.diagnostics.DiagnosticService
import `fun`.yunle.apps.diagnostics.DiagnosticText
import `fun`.yunle.apps.diagnostics.DiagnosticUploadPayload
import `fun`.yunle.apps.diagnostics.DiagnosticUploadRules
import `fun`.yunle.apps.support.DiagnosticAttachmentState
import `fun`.yunle.apps.support.FeedbackDiagnostics
import `fun`.yunle.apps.support.FeedbackFailures
import `fun`.yunle.apps.support.FeedbackScreenshot
import `fun`.yunle.apps.support.HelpCatalog
import `fun`.yunle.apps.support.SharedFeedbackHistoryStore
import `fun`.yunle.apps.support.SharedFeedbackRecord
import `fun`.yunle.apps.support.SupportCenterController
import `fun`.yunle.apps.support.SupportCenterError
import `fun`.yunle.apps.support.SupportCenterException
import `fun`.yunle.apps.support.SupportCenterService
import `fun`.yunle.apps.support.SupportDestination
import `fun`.yunle.apps.support.SupportFeedbackReceipt
import `fun`.yunle.apps.support.SupportFeedbackSubmission
import `fun`.yunle.apps.support.SupportTicketClient
import `fun`.yunle.apps.support.SupportTicketError
import `fun`.yunle.apps.support.SupportTicketException
import `fun`.yunle.apps.support.SupportUrlRules
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.BufferedInputStream
import java.io.Closeable
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.nio.file.Files
import java.util.UUID
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors

class M6SupportDiagnosticsTest {
    private data class HttpReq(
        val method: String,
        val path: String,
        val headers: Map<String, String>,
        val body: String,
    )

    private data class HttpRes(
        val status: Int = 200,
        val contentType: String = "application/json; charset=utf-8",
        val extraHeaders: List<Pair<String, String>> = emptyList(),
        val bodyBytes: ByteArray = "{}".toByteArray(Charsets.UTF_8),
    )

    private class LocalStubHttp(
        private val handler: (HttpReq) -> HttpRes,
    ) : Closeable {
        private val server = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
        private val pool = Executors.newCachedThreadPool()
        val requests = ConcurrentLinkedQueue<HttpReq>()
        val origin: String get() = "http://127.0.0.1:${server.localPort}"

        init {
            pool.execute {
                while (!server.isClosed) {
                    val socket = runCatching { server.accept() }.getOrNull() ?: break
                    pool.execute {
                        socket.use { s ->
                            val input = BufferedInputStream(s.getInputStream())
                            val buf = ArrayList<Byte>()
                            while (true) {
                                val b = input.read()
                                if (b == -1) return@use
                                buf.add(b.toByte())
                                val n = buf.size
                                if (n >= 4 &&
                                    buf[n - 4] == '\r'.code.toByte() &&
                                    buf[n - 3] == '\n'.code.toByte() &&
                                    buf[n - 2] == '\r'.code.toByte() &&
                                    buf[n - 1] == '\n'.code.toByte()
                                ) {
                                    break
                                }
                            }
                            val rawHeader = buf.toByteArray().toString(Charsets.UTF_8)
                            val lines = rawHeader.split("\r\n").filter { it.isNotEmpty() }
                            if (lines.isEmpty()) return@use
                            val parts = lines.first().split(' ')
                            val method = parts.getOrElse(0) { "GET" }
                            val path = parts.getOrElse(1) { "/" }
                            val headers = linkedMapOf<String, String>()
                            for (line in lines.drop(1)) {
                                val colon = line.indexOf(':')
                                if (colon > 0) {
                                    headers[line.substring(0, colon).trim().lowercase()] =
                                        line.substring(colon + 1).trim()
                                }
                            }
                            val contentLength = headers["content-length"]?.toIntOrNull() ?: 0
                            val bodyBytes = ByteArray(contentLength)
                            var offset = 0
                            while (offset < contentLength) {
                                val r = input.read(bodyBytes, offset, contentLength - offset)
                                if (r <= 0) break
                                offset += r
                            }
                            val recorded = HttpReq(
                                method = method,
                                path = path,
                                headers = headers,
                                body = bodyBytes.toString(Charsets.UTF_8),
                            )
                            requests.add(recorded)
                            val res = handler(recorded)
                            val out = s.getOutputStream()
                            val headerBuilder = StringBuilder()
                                .append("HTTP/1.1 ").append(res.status).append(" OK\r\n")
                                .append("Content-Type: ").append(res.contentType).append("\r\n")
                                .append("Content-Length: ").append(res.bodyBytes.size).append("\r\n")
                            for ((k, v) in res.extraHeaders) {
                                headerBuilder.append(k).append(": ").append(v).append("\r\n")
                            }
                            headerBuilder.append("Connection: close\r\n\r\n")
                            out.write(headerBuilder.toString().toByteArray(Charsets.UTF_8))
                            out.write(res.bodyBytes)
                            out.flush()
                        }
                    }
                }
            }
        }

        override fun close() {
            runCatching { server.close() }
            pool.shutdownNow()
        }
    }

    @Test
    fun reportsDestinationSkipsSupportCenterRequests() = runBlocking {
        assertEquals("我的举报", SupportDestination.REPORTS.title)
        LocalStubHttp { HttpRes(status = 500) }.use { server ->
            val controller = SupportCenterController(
                accounts = AccountStore(),
                service = SupportCenterService(origin = server.origin),
                scope = this,
            )

            controller.load(SupportDestination.REPORTS)

            assertTrue(server.requests.isEmpty())
            assertFalse(controller.isLoading.value)
            assertFalse(controller.hasLoaded.value)
            assertFalse(controller.needsConsent.value)
            assertNull(controller.error.value)
        }
    }

    @Test
    fun supportCenterGuestSignedInBoardAndValidation() = runBlocking {
        val identity = AuthorizedAccount(
            userID = "user_m6",
            accessToken = "tok_m6_secret",
        )
        var exchangeUserId = "user_m6"
        val fakeJpeg = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte(), 0x01, 0x02)

        LocalStubHttp { req ->
            when {
                req.method == "POST" && req.path == "/api/v1/feedback/guest" -> HttpRes(
                    extraHeaders = listOf(
                        "Set-Cookie" to "__Host-ylf-support-guest=guest_cookie_1; Path=/; HttpOnly; SameSite=Lax",
                    ),
                    bodyBytes = JSONObject()
                        .put("kind", "guest")
                        .put("csrfToken", "csrf_guest_1")
                        .toString()
                        .toByteArray(Charsets.UTF_8),
                )
                req.method == "POST" && req.path == "/api/v1/session/exchange" -> {
                    val sent = JSONObject(req.body)
                    assertEquals("tok_m6_secret", sent.getString("accessToken"))
                    HttpRes(
                        extraHeaders = listOf(
                            "Set-Cookie" to "__Host-ylf-support-session=sess_cookie_9; Path=/; HttpOnly; SameSite=Lax",
                        ),
                        bodyBytes = JSONObject()
                            .put("ok", true)
                            .put("user", JSONObject().put("userId", exchangeUserId))
                            .put("csrfToken", "csrf_user_9")
                            .toString()
                            .toByteArray(Charsets.UTF_8),
                    )
                }
                req.method == "POST" && req.path == "/api/v1/private-feedback" -> {
                    assertEquals("csrf_guest_1", req.headers["x-csrf-token"])
                    assertEquals("__Host-ylf-support-guest=guest_cookie_1", req.headers["cookie"])
                    assertNotNull(req.headers["idempotency-key"])
                    val sent = JSONObject(req.body)
                    assertEquals("www", sent.getString("productId"))
                    assertEquals("apps-android-share", sent.getJSONObject("context").getString("source"))
                    assertEquals(1, sent.getJSONArray("screenshots").length())
                    HttpRes(
                        bodyBytes = JSONObject()
                            .put(
                                "receipt",
                                JSONObject()
                                    .put("id", "fb_101")
                                    .put("productId", "www")
                                    .put("ticketId", "tk_101")
                                    .put("ticketUrl", "http://127.0.0.1/tickets/tk_101#access=secret123"),
                            )
                            .toString()
                            .toByteArray(Charsets.UTF_8),
                    )
                }
                req.method == "GET" && req.path.startsWith("/api/v1/feedback") -> HttpRes(
                    bodyBytes = JSONObject()
                        .put(
                            "items",
                            JSONArray().put(
                                JSONObject()
                                    .put("id", "board_1")
                                    .put("productId", "cook")
                                    .put("title", "支持深色模式")
                                    .put("publicContent", "希望新增深色模式切换")
                                    .put("publicStatus", "planned")
                                    .put("voteCount", 42)
                                    .put("officialResponse", "即将上线"),
                            ),
                        )
                        .put("nextCursor", "cur_2")
                        .toString()
                        .toByteArray(Charsets.UTF_8),
                )
                req.method == "GET" && req.path.startsWith("/api/internal/v1/dashboard") -> {
                    assertEquals("__Host-ylf-support-session=sess_cookie_9", req.headers["cookie"])
                    HttpRes(
                        bodyBytes = JSONObject()
                            .put("productId", "www")
                            .put("productIds", JSONArray().put("www").put("cook"))
                            .put("feedback", JSONObject().put("items", JSONArray()).put("nextCursor", JSONObject.NULL))
                            .put(
                                "privateFeedback",
                                JSONObject()
                                    .put(
                                        "items",
                                        JSONArray().put(
                                            JSONObject()
                                                .put("id", "priv_1")
                                                .put("productId", "www")
                                                .put("description", "登录页面提示")
                                                .put("status", "reviewing")
                                                .put("category", "problem")
                                                .put("createdAt", "2026-11-21T10:00:00Z")
                                                .put("ticketId", "tk_101")
                                                .put(
                                                    "context",
                                                    JSONObject()
                                                        .put("source", "apps-android-share")
                                                        .put("version", "1.2.0"),
                                                ),
                                        ),
                                    )
                                    .put("nextCursor", JSONObject.NULL),
                            )
                            .toString()
                            .toByteArray(Charsets.UTF_8),
                    )
                }
                req.method == "DELETE" && req.path == "/api/v1/session" -> HttpRes(
                    bodyBytes = """{"ok":true}""".toByteArray(Charsets.UTF_8),
                )
                else -> HttpRes(status = 404)
            }
        }.use { server ->
            val service = SupportCenterService(
                origin = server.origin,
            )

            // 1. Guest session & submission with screenshot
            val guest = service.connect(identity = null)
            assertNull(guest.userID)
            val shot = FeedbackScreenshot(data = fakeJpeg, width = 100, height = 100)
            val receipt = service.submit(
                product = "www",
                category = "problem",
                description = "反馈测试内容超过五个字符",
                screenshots = listOf(shot),
                key = UUID.randomUUID().toString(),
                access = guest,
                context = SupportFeedbackSubmission.Context(source = "apps-android-share", version = "1.0"),
            )
            assertEquals("fb_101", receipt.id)
            assertEquals("tk_101", receipt.ticketId)

            // 2. Board pagination
            val boardPage = service.board()
            assertEquals(1, boardPage.items.size)
            assertEquals("已计划", boardPage.items.first().statusTitle)
            assertEquals("cur_2", boardPage.nextCursor)

            // 3. Direct session exchange UID verification & dashboard + disconnect
            exchangeUserId = "other_user"
            try {
                service.connect(identity = identity, consent = true)
                fail("Expected mismatched UID rejection")
            } catch (e: SupportCenterException) {
                assertEquals(SupportCenterError.INVALID_RESPONSE, e.error)
            }
            exchangeUserId = "user_m6"
            val userAccess = service.connect(identity = identity, consent = true)
            assertEquals("user_m6", userAccess.userID)
            val dashboard = service.dashboard(product = "www", access = userAccess)
            assertEquals(1, dashboard.privateFeedback.items.size)
            val priv = dashboard.privateFeedback.items.first()
            assertEquals("Android 系统分享 · 1.2.0", priv.sourceSummary)
            assertEquals("处理中", priv.statusTitle)
            service.disconnect(userAccess)
            assertTrue(server.requests.any { it.method == "DELETE" && it.path == "/api/v1/session" })

            // 4. Input validation
            try {
                service.submit(
                    product = "www",
                    category = "problem",
                    description = "短",
                    key = UUID.randomUUID().toString(),
                    access = guest,
                )
                fail("Expected invalid input")
            } catch (e: SupportCenterException) {
                assertEquals(SupportCenterError.INVALID_INPUT, e.error)
            }
        }
    }

    @Test
    fun supportTicketClientGuestTokenAndScreenshotValidation() = runBlocking {
        val jpegBytes = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte(), 0x11, 0x22, 0x33)
        var returnBadImage = false

        LocalStubHttp { req ->
            when {
                req.method == "POST" && req.path == "/api/v1/tickets/tk_101/access" -> {
                    assertEquals("secret123", JSONObject(req.body).getString("token"))
                    HttpRes(
                        extraHeaders = listOf(
                            "Set-Cookie" to "__Host-ylf-ticket-tk_101=tk_cookie_ok; Path=/; HttpOnly",
                        ),
                        bodyBytes = """{"ticketCsrf":"tk_csrf_1"}""".toByteArray(Charsets.UTF_8),
                    )
                }
                req.method == "GET" && req.path == "/api/v1/tickets/tk_101" -> {
                    assertEquals("__Host-ylf-ticket-tk_101=tk_cookie_ok", req.headers["cookie"])
                    HttpRes(
                        bodyBytes = JSONObject()
                            .put(
                                "ticket",
                                JSONObject()
                                    .put("id", "tk_101")
                                    .put("number", "10042")
                                    .put("title", "截图工单标题")
                                    .put("productId", "www")
                                    .put("status", "in_progress")
                                    .put("createdAt", "2026-11-21T10:00:00Z")
                                    .put("updatedAt", "2026-11-21T10:05:00Z"),
                            )
                            .put(
                                "messages",
                                JSONArray().put(
                                    JSONObject()
                                        .put("id", "msg_1")
                                        .put("content", "收到您的截图，正在核实")
                                        .put("createdAt", "2026-11-21T10:05:00Z")
                                        .put("author", "team"),
                                ),
                            )
                            .toString()
                            .toByteArray(Charsets.UTF_8),
                    )
                }
                req.method == "GET" && req.path == "/api/v1/tickets/tk_101/screenshots" -> HttpRes(
                    bodyBytes = JSONObject()
                        .put(
                            "items",
                            JSONArray().put(
                                JSONObject()
                                    .put("id", "shot_1")
                                    .put("mimeType", "image/jpeg")
                                    .put("width", 1080)
                                    .put("height", 1920)
                                    .put("sizeBytes", jpegBytes.size),
                            ),
                        )
                        .toString()
                        .toByteArray(Charsets.UTF_8),
                )
                req.method == "GET" && req.path == "/api/v1/tickets/tk_101/screenshots/shot_1" -> HttpRes(
                    contentType = "image/jpeg",
                    bodyBytes = if (returnBadImage) byteArrayOf(1, 2, 3, 4, 5, 6, 7) else jpegBytes,
                )
                else -> HttpRes(status = 404)
            }
        }.use { server ->
            val client = SupportTicketClient(origin = server.origin)
            val receipt = SupportFeedbackReceipt(
                id = "fb_101",
                productId = "www",
                ticketId = "tk_101",
                ticketUrl = "${server.origin}/tickets/tk_101#access=secret123",
            )
            assertNotNull(SupportUrlRules.ticketUrl(receipt, origin = server.origin, requiringGuestAccess = true))

            val snapshot = client.load(receipt)
            assertEquals("10042", snapshot.detail.ticket.number)
            assertEquals("处理中", snapshot.detail.ticket.statusTitle)
            assertEquals(1, snapshot.detail.messages.size)
            assertEquals(1, snapshot.screenshots.size)

            val downloaded = client.screenshotBytes(snapshot.screenshots.first(), snapshot)
            assertTrue(downloaded.contentEquals(jpegBytes))

            returnBadImage = true
            try {
                client.screenshotBytes(snapshot.screenshots.first(), snapshot)
                fail("Expected invalid JPEG magic rejection")
            } catch (e: SupportTicketException) {
                assertEquals(SupportTicketError.INVALID_RESPONSE, e.error)
            }

            // Missing fragment access token without cookies fails as EXPIRED
            try {
                client.load(receipt.copy(ticketUrl = "${server.origin}/tickets/tk_101"))
                fail("Expected EXPIRED when no access token")
            } catch (e: SupportTicketException) {
                assertEquals(SupportTicketError.EXPIRED, e.error)
            }
        }
    }

    @Test
    fun sharedFeedbackHistoryAdoptionCapAndAccountReset() {
        val tempDir = Files.createTempDirectory("yunle-share-hist").toFile()
        try {
            val file = File(tempDir, "history.json")
            val store = SharedFeedbackHistoryStore(file)

            // Pre-activation guest share can be adopted once on login
            val initialRec = SharedFeedbackRecord(
                receipt = SupportFeedbackReceipt(
                    id = "fb_0",
                    productId = "www",
                    ticketId = "tk_0",
                    ticketUrl = "https://support.yunle.fun/tickets/tk_0#access=t0",
                ),
                createdAtMillis = 1000L,
            )
            assertTrue(store.save(initialRec))
            store.activate("uid_A")
            assertEquals(1, store.records.value.size)

            // Cap at MAXIMUM_RECORDS = 20
            for (i in 1..25) {
                store.save(
                    SharedFeedbackRecord(
                        receipt = SupportFeedbackReceipt(
                            id = "fb_$i",
                            productId = "cook",
                            ticketId = "tk_$i",
                            ticketUrl = "https://support.yunle.fun/tickets/tk_$i#access=t$i",
                        ),
                        createdAtMillis = 1000L + i,
                    ),
                )
            }
            assertEquals(SharedFeedbackHistoryStore.MAXIMUM_RECORDS, store.records.value.size)
            assertEquals("fb_25", store.records.value.first().id)

            // Switching to another account clears records
            store.activate("uid_B")
            assertTrue(store.records.value.isEmpty())
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun diagnosticRedactionScopeRotationAndUploadValidation() = runBlocking {
        // Redaction tests
        val rawText = "Authorization: Bearer abc.def.ghi token=supersecret eyJhbGciOiJIUzI1NiJ9.payload123.sig123456 user@example.com 13812345678\u0007"
        val redacted = DiagnosticText.redact(rawText)
        assertFalse(redacted.contains("abc.def.ghi"))
        assertFalse(redacted.contains("supersecret"))
        assertFalse(redacted.contains("payload123"))
        assertFalse(redacted.contains("user@example.com"))
        assertFalse(redacted.contains("13812345678"))
        assertTrue(redacted.contains("[REDACTED]"))
        assertTrue(redacted.contains("[email]"))
        assertTrue(redacted.contains("[phone]"))

        // Scope generation A -> B -> A rotation & 500-entry cap
        val tempDir = Files.createTempDirectory("yunle-diag-test").toFile()
        var currentTime = 1_700_000_000_000L
        try {
            val logs = DiagnosticLogStore(File(tempDir, "logs")) { currentTime }
            logs.activateAccount("user_A")
            val genA1 = logs.scopeGeneration
            logs.record(DiagnosticLogLevel.INFO, "step 1 Bearer secret123")
            assertEquals(1, logs.entries.value.size)
            assertFalse(logs.entries.value.first().message.contains("secret123"))

            logs.activateAccount("user_B")
            val genB = logs.scopeGeneration
            assertNotEquals(genA1, genB)
            assertTrue(logs.entries.value.isEmpty())

            logs.activateAccount("user_A")
            val genA2 = logs.scopeGeneration
            assertNotEquals(genA1, genA2)
            assertEquals(1, logs.entries.value.size)

            // Upload service & receipt validation
            val client = DiagnosticClientContext(
                appVersion = "1.0.0",
                buildNumber = "10",
                platform = "android",
                route = "/me/diagnostics",
                timezone = "Asia/Shanghai",
                userAgent = "YunleFun-Android/1.0.0",
            )
            var badCode = false
            LocalStubHttp { req ->
                assertEquals("POST", req.method)
                assertEquals("/v1/diagnostics/logs", req.path)
                assertEquals("Bearer tok_diag", req.headers["authorization"])
                val body = JSONObject(req.body)
                assertEquals(1, body.getJSONArray("logs").length())
                HttpRes(
                    bodyBytes = JSONObject()
                        .put("code", 0)
                        .put(
                            "data",
                            JSONObject()
                                .put("uploadId", "up_123")
                                .put("supportCode", if (badCode) "bad" else "ABCD1234EFGH")
                                .put("logCount", 1)
                                .put("expiresAt", currentTime + DiagnosticUploadRules.RETENTION_MS),
                        )
                        .toString()
                        .toByteArray(Charsets.UTF_8),
                )
            }.use { server ->
                val diagService = DiagnosticService(
                    endpoint = "${server.origin}/v1/diagnostics/logs",
                    nowMillis = { currentTime },
                )
                val receipt = diagService.upload(
                    payload = DiagnosticUploadPayload(
                        startTime = currentTime - 60_000L,
                        endTime = currentTime,
                        issueDescription = "上传排查",
                        logs = logs.entries.value,
                        client = client,
                    ),
                    identity = AuthorizedAccount(
                        userID = "user_A",
                        accessToken = "tok_diag",
                    ),
                )
                assertEquals("ABCD1234EFGH", receipt.supportCode)
                assertEquals(1, receipt.logCount)

                // Invalid support code rejected
                badCode = true
                try {
                    diagService.upload(
                        payload = DiagnosticUploadPayload(
                            startTime = currentTime - 60_000L,
                            endTime = currentTime,
                            issueDescription = "校验失败用例",
                            logs = logs.entries.value,
                            client = client,
                        ),
                        identity = AuthorizedAccount(
                            userID = "user_A",
                            accessToken = "tok_diag",
                        ),
                    )
                    fail("Expected invalid supportCode rejection")
                } catch (e: DiagnosticException) {
                    assertEquals(DiagnosticError.INVALID_RESPONSE, e.error)
                }

                // >24h window rejected before network call
                try {
                    DiagnosticUploadRules.normalize(
                        DiagnosticUploadPayload(
                            startTime = currentTime - 90_000_000L,
                            endTime = currentTime,
                            issueDescription = "超出时间范围",
                            logs = listOf(DiagnosticLogEntry(DiagnosticLogLevel.INFO, "ok", currentTime)),
                            client = client,
                        ),
                        nowMillis = currentTime,
                    )
                    fail("Expected >24h INVALID_RANGE")
                } catch (e: DiagnosticException) {
                    assertEquals(DiagnosticError.INVALID_RANGE, e.error)
                }
            }
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun feedbackDiagnosticsFreezeAndFailuresScopeIsolation() {
        val now = 1_700_000_000_000L
        val req1 = "11111111-1111-4111-8111-111111111111"
        val req2 = "22222222-2222-4222-8222-222222222222"
        val req3 = "33333333-3333-4333-8333-333333333333"
        val req4 = "44444444-4444-4444-8444-444444444444"
        val req5 = "55555555-5555-4555-8555-555555555555"

        val events = listOf(
            // Outside 15-minute window
            FeedbackDiagnostics.Event("app.launched", now - 900_001L),
            // Unknown code rejected
            FeedbackDiagnostics.Event("secret.token.leaked", now - 5_000L),
            // Duplicate within 10s deduped (latest kept)
            FeedbackDiagnostics.Event("app.launched", now - 30_000L),
            FeedbackDiagnostics.Event("app.launched", now - 25_000L),
            // Unexpected requestId on non-network code rejected
            FeedbackDiagnostics.Event("home.sync.failed", now - 20_000L, requestId = req1, status = 500),
            // 5 valid network failures -> FIFO capped at 4 (req2..req5 kept)
            FeedbackDiagnostics.Event(FeedbackDiagnostics.NETWORK_FAILURE_CODE, now - 15_000L, req1, 500),
            FeedbackDiagnostics.Event(FeedbackDiagnostics.NETWORK_FAILURE_CODE, now - 14_000L, req2, 502),
            FeedbackDiagnostics.Event(FeedbackDiagnostics.NETWORK_FAILURE_CODE, now - 13_000L, req3, 404),
            FeedbackDiagnostics.Event(FeedbackDiagnostics.NETWORK_FAILURE_CODE, now - 12_000L, req4, 429),
            FeedbackDiagnostics.Event(FeedbackDiagnostics.NETWORK_FAILURE_CODE, now - 11_000L, req5, 503),
            // Invalid UUID and non-4xx/5xx rejected
            FeedbackDiagnostics.Event(FeedbackDiagnostics.NETWORK_FAILURE_CODE, now - 10_000L, "not-a-uuid", 500),
            FeedbackDiagnostics.Event(FeedbackDiagnostics.NETWORK_FAILURE_CODE, now - 9_000L, req1, 200),
        )

        val frozen = FeedbackDiagnostics.freeze(
            version = "1.2.3",
            build = "42",
            events = events,
            nowMillis = now,
        )
        assertNotNull(frozen)
        val json = frozen!!.toJson()
        assertEquals(1, json.getInt("schema"))
        assertEquals("1.2.3", json.getString("version"))
        assertEquals("42", json.getString("build"))
        assertEquals(5, frozen.events.size)
        assertEquals("app.launched", frozen.events.first().code)
        assertEquals(now - 25_000L, frozen.events.first().time)
        assertEquals(listOf(req2, req3, req4, req5), frozen.events.drop(1).map { it.requestId })
        assertEquals("api/v1/tickets/tk_101/diagnostics", frozen.attachmentPath("tk_101"))

        assertNull(FeedbackDiagnostics.freeze(version = "bad-ver", build = "1", events = events, nowMillis = now))

        // FeedbackFailures enforces https + host match + scope isolation
        val failures = FeedbackFailures("api.yunle.fun")
        failures.record("http://api.yunle.fun/v1/a", 500, req1, scope = "u1", nowMillis = now)
        failures.record("https://evil.example/v1/a", 500, req1, scope = "u1", nowMillis = now)
        failures.record("https://api.yunle.fun/v1/a", 500, req1, scope = "u1", nowMillis = now)
        failures.record("https://api.yunle.fun/v1/b", 502, req2, scope = "u2", nowMillis = now)
        assertEquals(listOf(req1), failures.events("u1").map { it.requestId })
        assertEquals(listOf(req2), failures.events("u2").map { it.requestId })
        failures.clear("u1")
        assertTrue(failures.events("u1").isEmpty())
        assertEquals(listOf(req2), failures.events("u2").map { it.requestId })
    }

    @Test
    fun supportBoardProductTicketsDiagnosticsRetryAndAccountTicketCookie() = runBlocking {
        var diagShouldFail = true
        val diagPathCalls = ConcurrentLinkedQueue<String>()
        var lastBoardPath = ""

        LocalStubHttp { req ->
            when {
                req.method == "POST" && req.path == "/api/v1/feedback/guest" -> HttpRes(
                    extraHeaders = listOf(
                        "Set-Cookie" to "__Host-ylf-support-guest=guest_cookie_diag; Path=/; HttpOnly",
                    ),
                    bodyBytes = """{"kind":"guest","csrfToken":"csrf_g"}""".toByteArray(Charsets.UTF_8),
                )
                req.method == "POST" && req.path == "/api/v1/private-feedback" -> HttpRes(
                    bodyBytes = JSONObject()
                        .put(
                            "receipt",
                            JSONObject()
                                .put("id", "fb_d1")
                                .put("productId", "cook")
                                .put("ticketId", "tk_d1")
                                .put("ticketUrl", "http://127.0.0.1/tickets/tk_d1#access=tok"),
                        )
                        .toString()
                        .toByteArray(Charsets.UTF_8),
                )
                req.method == "POST" && req.path == "/api/v1/tickets/tk_d1/diagnostics" -> {
                    diagPathCalls.add(req.path)
                    if (diagShouldFail) {
                        HttpRes(status = 503)
                    } else {
                        val payload = JSONObject(req.body)
                        assertEquals(1, payload.getInt("schema"))
                        assertEquals(1, payload.getJSONArray("events").length())
                        HttpRes(bodyBytes = """{"ok":true}""".toByteArray(Charsets.UTF_8))
                    }
                }
                req.method == "GET" && req.path.startsWith("/api/v1/feedback") -> {
                    lastBoardPath = req.path
                    HttpRes(bodyBytes = """{"items":[],"nextCursor":null}""".toByteArray(Charsets.UTF_8))
                }
                req.method == "GET" && req.path == "/api/v1/tickets" -> {
                    assertEquals("__Host-ylf-support-session=sess_ok", req.headers["cookie"])
                    HttpRes(
                        bodyBytes = JSONObject()
                            .put(
                                "items",
                                JSONArray().put(
                                    JSONObject()
                                        .put("id", "tk_acc_1")
                                        .put("number", "10088")
                                        .put("title", "账号工单")
                                        .put("productId", "cook")
                                        .put("status", "open")
                                        .put("createdAt", "2026-12-20T10:00:00Z")
                                        .put("updatedAt", "2026-12-20T11:00:00Z"),
                                ),
                            )
                            .put("nextCursor", JSONObject.NULL)
                            .toString()
                            .toByteArray(Charsets.UTF_8),
                    )
                }
                req.method == "GET" && req.path == "/api/v1/tickets/tk_acc_1" -> HttpRes(
                    bodyBytes = JSONObject()
                        .put(
                            "ticket",
                            JSONObject()
                                .put("id", "tk_acc_1")
                                .put("number", "10088")
                                .put("title", "账号工单")
                                .put("productId", "cook")
                                .put("status", "open")
                                .put("createdAt", "2026-12-20T10:00:00Z")
                                .put("updatedAt", "2026-12-20T11:00:00Z"),
                        )
                        .put("messages", JSONArray())
                        .toString()
                        .toByteArray(Charsets.UTF_8),
                )
                req.method == "GET" && req.path == "/api/v1/tickets/tk_acc_1/screenshots" -> HttpRes(
                    bodyBytes = """{"items":[]}""".toByteArray(Charsets.UTF_8),
                )
                else -> HttpRes(status = 404)
            }
        }.use { server ->
            val service = SupportCenterService(origin = server.origin)
            service.board(product = "cook")
            assertEquals("/api/v1/feedback?product=cook", lastBoardPath)

            // Guest tickets load sets null without error
            val controller = SupportCenterController(
                accounts = AccountStore(),
                service = service,
                scope = this,
            )
            controller.load(SupportDestination.TICKETS)
            assertNull(controller.tickets.value)
            assertNull(controller.error.value)
            assertTrue(controller.hasLoaded.value)

            // Submit with diagnostics fails attachment -> retry succeeds -> identityChanged clears
            controller.load(SupportDestination.COMPOSE)
            val frozen = FeedbackDiagnostics.freeze(
                version = "1.0.0",
                build = "1",
                events = listOf(FeedbackDiagnostics.Event("app.launched", System.currentTimeMillis() - 1_000L)),
            )!!
            controller.submit(
                product = "cook",
                category = "problem",
                description = "反馈需要附带诊断日志排查",
                diagnostics = frozen,
            )
            assertEquals("fb_d1", controller.receipt.value?.id)
            assertEquals(DiagnosticAttachmentState.FAILED, controller.diagnosticAttachmentState.value)
            assertTrue(controller.canRetryDiagnosticAttachment.value)

            diagShouldFail = false
            controller.retryDiagnosticAttachment()
            assertEquals(DiagnosticAttachmentState.ATTACHED, controller.diagnosticAttachmentState.value)
            assertFalse(controller.canRetryDiagnosticAttachment.value)
            assertEquals(2, diagPathCalls.size)

            controller.identityChanged()
            assertEquals(DiagnosticAttachmentState.NONE, controller.diagnosticAttachmentState.value)
            assertFalse(controller.canRetryDiagnosticAttachment.value)
            assertNull(controller.tickets.value)

            // Account ticket listing & openAccountTicket cookie checks
            val accountAccess = `fun`.yunle.apps.support.SupportAccess(
                userID = "user_1",
                csrfToken = "csrf_1",
                cookies = listOf(
                    `fun`.yunle.apps.support.SupportHttpCookie(
                        name = SupportCenterService.SESSION_COOKIE_NAME,
                        value = "sess_ok",
                        isSecure = true,
                        isHttpOnly = true,
                    ),
                ),
            )
            val page = service.tickets(access = accountAccess)
            assertEquals(1, page.items.size)
            assertEquals("tk_acc_1", page.items.first().id)

            val ticketClient = SupportTicketClient(origin = server.origin)
            val opened = ticketClient.openAccountTicket("tk_acc_1", accountAccess.cookies)
            assertEquals("tk_acc_1", opened.detail.ticket.id)

            try {
                ticketClient.openAccountTicket("tk_acc_1", accountAccess.cookies + accountAccess.cookies)
                fail("Expected EXPIRED when multiple session cookies provided")
            } catch (e: SupportTicketException) {
                assertEquals(SupportTicketError.EXPIRED, e.error)
            }
            try {
                ticketClient.openAccountTicket("tk_acc_1", emptyList())
                fail("Expected EXPIRED when no session cookie provided")
            } catch (e: SupportTicketException) {
                assertEquals(SupportTicketError.EXPIRED, e.error)
            }
        }
    }

    @Test
    fun helpCatalogFiltersAcrossGuidesTopicsAndFaqs() {
        val full = HelpCatalog.filter("")
        assertEquals(4, full.visualGuides.size)
        assertEquals(7, full.guideTopics.size)
        assertEquals(7, full.faqs.size)
        assertFalse(full.isEmpty)

        val multiToken = HelpCatalog.filter("深色 夜空")
        assertTrue(multiToken.faqs.any { it.id == "appearance" })
        assertTrue(multiToken.guideTopics.any { it.id == "settings" })

        val none = HelpCatalog.filter("完全不存在的关键词xyz999")
        assertTrue(none.isEmpty)
    }
}
