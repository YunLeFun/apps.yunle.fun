package `fun`.yunle.apps.support

import `fun`.yunle.apps.diagnostics.DiagnosticLogEntry
import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.util.Locale
import java.util.UUID

/** Bounded, opt-in diagnostic event snapshot attached to a private support ticket. */
internal data class FeedbackDiagnostics(
    val schema: Int = SCHEMA_VERSION,
    val version: String,
    val build: String,
    val events: List<Event>,
) {
    data class Event(
        val code: String,
        val time: Long,
        val requestId: String? = null,
        val status: Int? = null,
    ) {
        fun toJson(): JSONObject = JSONObject()
            .put("code", code)
            .put("time", time)
            .apply {
                if (requestId != null) put("requestId", requestId)
                if (status != null) put("status", status)
            }
    }

    fun toJson(): JSONObject = JSONObject()
        .put("schema", schema)
        .put("version", version)
        .put("build", build)
        .put(
            "events",
            JSONArray().apply {
                for (event in events) put(event.toJson())
            },
        )

    fun attachmentPath(ticketId: String): String {
        require(SupportUrlRules.isValidIdentifier(ticketId)) { "Invalid ticket identifier" }
        return "api/v1/tickets/$ticketId/diagnostics"
    }

    companion object {
        const val SCHEMA_VERSION = 1
        const val WINDOW_MILLIS = 900_000L
        const val DEDUP_WINDOW_MILLIS = 10_000L
        const val MAX_EVENTS = 64
        const val MAX_FAILURE_EVENTS = 4
        const val NETWORK_FAILURE_CODE = "network.request.failed"

        private val VERSION_RE = Regex("^[0-9]+(?:\\.[0-9]+){0,4}$")
        private val CODE_RE = Regex("^[a-z][a-z0-9_]*(?:\\.[a-z][a-z0-9_]*){1,5}$")

        val ALLOWED_HOST_CODES: Set<String> = setOf(
            "app.launched",
            "account.scope.activated",
            "catalog.refresh.failed",
            "home.sync.failed",
            "feedback.screenshot.detected",
            "feedback.share.storage.unavailable",
            NETWORK_FAILURE_CODE,
        )

        /** Freeze events within the trailing 15-minute window before review. */
        fun freeze(
            version: String,
            build: String,
            events: List<Event>,
            allowedCodes: Set<String> = ALLOWED_HOST_CODES,
            nowMillis: Long = System.currentTimeMillis(),
        ): FeedbackDiagnostics? {
            if (!isValidVersion(version) || !isValidVersion(build)) return null
            val windowStart = nowMillis - WINDOW_MILLIS
            val recent = mutableListOf<Event>()
            for (event in events.sortedBy { it.time }) {
                if (event.time !in windowStart..nowMillis) continue
                if (event.code !in allowedCodes) continue
                if (event.code.toByteArray(Charsets.UTF_8).size > 64 || !CODE_RE.matches(event.code)) continue
                if (event.code == NETWORK_FAILURE_CODE) {
                    val reqId = event.requestId
                    val status = event.status
                    if (!isValidUuid(reqId) || status == null || status !in 400..599) continue
                    val failureCount = recent.count { it.requestId != null }
                    if (failureCount >= MAX_FAILURE_EVENTS) {
                        val oldestIdx = recent.indexOfFirst { it.requestId != null }
                        if (oldestIdx >= 0) recent.removeAt(oldestIdx)
                    }
                } else {
                    if (event.requestId != null || event.status != null) continue
                    val last = recent.lastOrNull()
                    if (last != null && last.code == event.code && event.time - last.time < DEDUP_WINDOW_MILLIS) {
                        recent.removeAt(recent.lastIndex)
                    }
                }
                recent.add(event)
            }
            if (recent.isEmpty()) return null
            return FeedbackDiagnostics(
                schema = SCHEMA_VERSION,
                version = version,
                build = build,
                events = recent.takeLast(MAX_EVENTS),
            )
        }

        fun eventsFromLogs(entries: List<DiagnosticLogEntry>): List<Event> = entries.mapNotNull { entry ->
            if (entry.message !in ALLOWED_HOST_CODES || entry.message == NETWORK_FAILURE_CODE) return@mapNotNull null
            Event(code = entry.message, time = entry.timestamp)
        }

        internal fun isValidUuid(value: String?): Boolean {
            if (value == null || value.toByteArray(Charsets.UTF_8).size != 36) return false
            return runCatching { UUID.fromString(value).toString().equals(value, ignoreCase = true) }.getOrDefault(false)
        }

        private fun isValidVersion(value: String): Boolean =
            value.toByteArray(Charsets.UTF_8).size <= 32 && VERSION_RE.matches(value)
    }
}

/** Memory-only scoped network failure ring buffer; never persisted or cross-account shared. */
internal class FeedbackFailures(
    private val host: String,
) {
    private val lock = Any()
    private val entries = mutableListOf<Pair<String, FeedbackDiagnostics.Event>>()

    fun record(
        urlString: String?,
        statusCode: Int,
        requestId: String?,
        scope: String,
        nowMillis: Long = System.currentTimeMillis(),
    ) {
        if (scope.isEmpty() || statusCode !in 400..599 || !FeedbackDiagnostics.isValidUuid(requestId)) return
        val uri = runCatching { URI(urlString.orEmpty()) }.getOrNull() ?: return
        if (uri.scheme?.lowercase(Locale.ROOT) != "https" || !uri.host.equals(host, ignoreCase = true)) return
        val event = FeedbackDiagnostics.Event(
            code = FeedbackDiagnostics.NETWORK_FAILURE_CODE,
            time = nowMillis,
            requestId = requestId,
            status = statusCode,
        )
        synchronized(lock) {
            entries.add(scope to event)
            while (entries.size > FeedbackDiagnostics.MAX_FAILURE_EVENTS) {
                entries.removeAt(0)
            }
        }
    }

    fun events(scope: String): List<FeedbackDiagnostics.Event> {
        if (scope.isEmpty()) return emptyList()
        synchronized(lock) {
            return entries.filter { it.first == scope }.map { it.second }
        }
    }

    fun clear(scope: String? = null) {
        synchronized(lock) {
            if (scope == null) {
                entries.clear()
            } else {
                entries.removeAll { it.first == scope }
            }
        }
    }
}
