package `fun`.yunle.apps.cache

import `fun`.yunle.apps.games.NativeGame
import `fun`.yunle.apps.games.sha256Hex
import `fun`.yunle.apps.games.writeAtomicUtf8
import `fun`.yunle.apps.readString
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.URI
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.Locale
import java.util.UUID

/**
 * Verified public static game bundles persisted under noBackupFilesDir so offline
 * cold-starts and LAN party hosting never depend on WebView HTTP cache eviction.
 */
internal class NativeGameOfflineStore(
    private val rootDirectory: File,
) {
    data class FileRecord(
        val path: String,
        val sha256: String,
        val byteCount: Int,
        val contentType: String,
    ) {
        fun toJson(): JSONObject = JSONObject()
            .put("path", path)
            .put("sha256", sha256)
            .put("byteCount", byteCount)
            .put("contentType", contentType)

        companion object {
            fun fromJson(json: JSONObject): FileRecord? {
                val path = json.readString("path") ?: return null
                val sha256 = json.readString("sha256") ?: return null
                val byteCount = json.optInt("byteCount", -1)
                val contentType = json.readString("contentType") ?: return null
                if (!isSafeRequestPath(path) ||
                    !NativeGameResourcePolicy.isDigest(sha256) ||
                    byteCount <= 0
                ) {
                    return null
                }
                return FileRecord(path = path, sha256 = sha256, byteCount = byteCount, contentType = contentType)
            }
        }
    }

    data class OfflineBundleMetadata(
        val schemaVersion: Int,
        val gameId: String,
        val version: String,
        val generatedAt: String,
        val totalBytes: Int,
        val offlineShell: NativeGameResourceManifest.OfflineShell,
        val files: List<FileRecord>,
    ) {
        fun toJson(): JSONObject = JSONObject()
            .put("schemaVersion", schemaVersion)
            .put("gameID", gameId)
            .put("version", version)
            .put("generatedAt", generatedAt)
            .put("totalBytes", totalBytes)
            .put("offlineShell", offlineShell.toJson())
            .put("files", JSONArray().apply { files.forEach { put(it.toJson()) } })

        companion object {
            fun fromJson(json: JSONObject): OfflineBundleMetadata? {
                val schemaVersion = json.optInt("schemaVersion", -1)
                val gameId = json.readString("gameID") ?: json.readString("gameId") ?: return null
                val version = json.readString("version") ?: return null
                val generatedAt = json.readString("generatedAt") ?: return null
                val totalBytes = json.optInt("totalBytes", -1)
                val shellObj = json.optJSONObject("offlineShell") ?: return null
                val offlineShell = NativeGameResourceManifest.OfflineShell.fromJson(shellObj) ?: return null
                val filesArr = json.optJSONArray("files") ?: return null
                if (schemaVersion != 1 ||
                    !NativeGame.validIdentifier(gameId) ||
                    !NativeGameResourcePolicy.isDigest(version) ||
                    totalBytes <= 0 ||
                    filesArr.length() > 512
                ) {
                    return null
                }
                val files = (0 until filesArr.length()).mapNotNull { i ->
                    filesArr.optJSONObject(i)?.let(FileRecord::fromJson)
                }
                if (files.size != filesArr.length()) return null
                return OfflineBundleMetadata(
                    schemaVersion = schemaVersion,
                    gameId = gameId,
                    version = version,
                    generatedAt = generatedAt,
                    totalBytes = totalBytes,
                    offlineShell = offlineShell,
                    files = files,
                )
            }
        }
    }

    data class AssetPayload(
        val data: ByteArray,
        val contentType: String,
    )

    private data class CachedBundle(
        val metadata: OfflineBundleMetadata,
        val filesByPath: Map<String, FileRecord>,
        val directory: File,
    )

    private val lock = Any()
    private val cache = mutableMapOf<String, CachedBundle>()

    fun save(
        manifest: NativeGameResourceManifest,
        files: Map<String, ByteArray>,
        allowLocalHttp: Boolean = false,
    ) {
        manifest.validate(manifest.gameId, allowLocalHttp = allowLocalHttp)
        val offlineShell = manifest.offlineShell
            ?: throw NativeGameResourceCacheException(NativeGameResourceCacheError.INVALID_MANIFEST)

        val stagingRoot = File(rootDirectory, ".staging-${UUID.randomUUID()}")
        val targetDir = File(rootDirectory, manifest.gameId)
        if (!stagingRoot.mkdirs()) {
            throw NativeGameResourceCacheException(NativeGameResourceCacheError.DOWNLOAD_FAILED)
        }
        try {
            val records = mutableListOf<FileRecord>()
            var totalBytes = 0
            for (resource in manifest.resources) {
                val uri = runCatching { URI(resource.url) }.getOrNull() ?: continue
                val host = uri.host?.lowercase(Locale.ROOT) ?: continue
                val isPrimaryHost = host == "play.yunle.fun" || (allowLocalHttp && host == "127.0.0.1")
                if (!isPrimaryHost) continue
                val path = validatedRelativeAssetPath(resource.url, manifest.gameId)
                val data = files[path]
                    ?: throw NativeGameResourceCacheException(NativeGameResourceCacheError.INTEGRITY)
                if (data.size != resource.byteCount || sha256Hex(data) != resource.sha256) {
                    throw NativeGameResourceCacheException(NativeGameResourceCacheError.INTEGRITY)
                }
                val destination = File(stagingRoot, path.removePrefix("/"))
                destination.parentFile?.mkdirs()
                destination.writeBytes(data)
                records.add(
                    FileRecord(
                        path = path,
                        sha256 = resource.sha256,
                        byteCount = data.size,
                        contentType = resource.contentType,
                    ),
                )
                totalBytes += data.size
            }

            val recordPaths = records.mapTo(mutableSetOf()) { it.path }
            if (offlineShell.entryScript !in recordPaths ||
                !offlineShell.entryStyles.all { it in recordPaths }
            ) {
                throw NativeGameResourceCacheException(NativeGameResourceCacheError.INVALID_MANIFEST)
            }

            val metadata = OfflineBundleMetadata(
                schemaVersion = 1,
                gameId = manifest.gameId,
                version = manifest.version,
                generatedAt = manifest.generatedAt,
                totalBytes = totalBytes,
                offlineShell = offlineShell,
                files = records,
            )
            writeAtomicUtf8(File(stagingRoot, METADATA_FILE), metadata.toJson().toString())

            synchronized(lock) {
                rootDirectory.mkdirs()
                if (targetDir.exists()) targetDir.deleteRecursively()
                Files.move(stagingRoot.toPath(), targetDir.toPath(), StandardCopyOption.REPLACE_EXISTING)
                cache[manifest.gameId] = CachedBundle(
                    metadata = metadata,
                    filesByPath = records.associateBy { it.path },
                    directory = targetDir,
                )
            }
        } finally {
            if (stagingRoot.exists()) stagingRoot.deleteRecursively()
        }
    }

    fun metadata(gameId: String): OfflineBundleMetadata? {
        if (!NativeGame.validIdentifier(gameId)) return null
        return synchronized(lock) { loadBundleLocked(gameId)?.metadata }
    }

    fun readyGameIds(): Set<String> = synchronized(lock) {
        if (!rootDirectory.isDirectory) return emptySet()
        val children = rootDirectory.listFiles() ?: return emptySet()
        buildSet {
            for (child in children) {
                if (!child.isDirectory || child.name.startsWith('.')) continue
                val gameId = child.name
                if (NativeGame.validIdentifier(gameId) && loadBundleLocked(gameId) != null) {
                    add(gameId)
                }
            }
        }
    }

    fun file(path: String, gameId: String): AssetPayload? {
        if (!isSafeRequestPath(path) || !NativeGame.validIdentifier(gameId)) return null
        val (target, record) = synchronized(lock) {
            val bundle = loadBundleLocked(gameId) ?: return null
            val rec = bundle.filesByPath[path] ?: return null
            File(bundle.directory, rec.path.removePrefix("/")) to rec
        }
        val bytes = runCatching { target.readBytes() }.getOrNull() ?: return null
        if (bytes.size != record.byteCount) return null
        return AssetPayload(data = bytes, contentType = record.contentType)
    }

    fun shellHtml(gameId: String): ByteArray? {
        val bundle = synchronized(lock) { loadBundleLocked(gameId) } ?: return null
        val shell = bundle.metadata.offlineShell
        val entryScript = escapeHtmlAttribute(shell.entryScript) ?: return null
        val styleLinks = buildString {
            for (style in shell.entryStyles) {
                val escaped = escapeHtmlAttribute(style) ?: continue
                append("""<link rel="stylesheet" href="$escaped" crossorigin>""")
            }
        }
        val importMap = """{"imports":{"#entry":"$entryScript"}}"""
        val html =
            """<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover"><title>云乐坊间</title><script type="importmap">$importMap</script><script>try{var t=localStorage.getItem("ylf-play-theme"),d=t?t==="dark":matchMedia("(prefers-color-scheme:dark)").matches;document.documentElement.classList.toggle("dark",d);document.documentElement.style.colorScheme=d?"dark":"light"}catch{}</script>$styleLinks<script type="module" src="$entryScript" crossorigin></script><meta name="theme-color" content="#2563eb"><meta name="color-scheme" content="light dark"></head><body><div id="__nuxt"></div><div id="teleports"></div><script>window.__NUXT__={};window.__NUXT__.config={public:{apiBaseUrl:"https://api.play.yunle.fun",workshopStorageClientId:"play-workshop-storage",authClientId:"play-web",authOrigin:"https://auth.yunle.fun",authRedirectUri:"https://play.yunle.fun/auth/callback",authResource:"https://api.yunle.fun",multiplayerEnabled:false,paperStarOnlineEnabled:false,trustSafetyReportUrl:""},app:{baseURL:"/",buildId:"offline-local",buildAssetsDir:"/_nuxt/",cdnURL:""}}</script><script type="application/json" data-nuxt-data="nuxt-app" data-ssr="false" id="__NUXT_DATA__">[{"prerenderedAt":1,"serverRendered":2},0,false]</script></body></html>"""
        return html.toByteArray(Charsets.UTF_8)
    }

    fun remove(gameId: String) {
        if (!NativeGame.validIdentifier(gameId)) return
        synchronized(lock) {
            cache.remove(gameId)
            File(rootDirectory, gameId).deleteRecursively()
        }
    }

    fun removeAll() {
        synchronized(lock) {
            cache.clear()
            rootDirectory.deleteRecursively()
        }
    }

    private fun loadBundleLocked(gameId: String): CachedBundle? {
        val existing = cache[gameId]
        if (existing != null && File(existing.directory, METADATA_FILE).isFile) {
            return existing
        }
        val targetDir = File(rootDirectory, gameId)
        val metadataFile = File(targetDir, METADATA_FILE)
        if (!metadataFile.isFile) return null
        val metadata = runCatching {
            OfflineBundleMetadata.fromJson(JSONObject(metadataFile.readText(Charsets.UTF_8)))
        }.getOrNull() ?: return null
        if (metadata.gameId != gameId) return null

        val filesByPath = linkedMapOf<String, FileRecord>()
        for (record in metadata.files) {
            if (!isSafeRequestPath(record.path) || filesByPath.containsKey(record.path)) return null
            val assetFile = File(targetDir, record.path.removePrefix("/"))
            if (!assetFile.isFile) return null
            filesByPath[record.path] = record
        }
        if (metadata.offlineShell.entryScript !in filesByPath ||
            !metadata.offlineShell.entryStyles.all { it in filesByPath }
        ) {
            return null
        }
        return CachedBundle(metadata = metadata, filesByPath = filesByPath, directory = targetDir).also {
            cache[gameId] = it
        }
    }

    companion object {
        private const val METADATA_FILE = "bundle-v1.json"
        private val SAFE_PATH_RE = Regex("^/(?:[A-Za-z0-9_-]+/)*[A-Za-z0-9_-][A-Za-z0-9_.-]*$")

        fun isSafeRequestPath(path: String): Boolean {
            if (!path.startsWith("/") || path.contains('%') || path.contains('\\')) return false
            if (!SAFE_PATH_RE.matches(path)) return false
            return path.split('/').none { it == "." || it == ".." }
        }

        fun validatedRelativeAssetPath(urlString: String, gameId: String): String {
            val path = runCatching { URI(urlString).rawPath }.getOrNull()
                ?: throw NativeGameResourceCacheException(NativeGameResourceCacheError.INVALID_RESOURCE)
            if (!isSafeRequestPath(path) ||
                (!path.startsWith("/_nuxt/") && !path.startsWith("/games/$gameId/"))
            ) {
                throw NativeGameResourceCacheException(NativeGameResourceCacheError.INVALID_RESOURCE)
            }
            return path
        }

        private fun escapeHtmlAttribute(value: String): String? {
            if (!isSafeRequestPath(value) ||
                !value.startsWith("/_nuxt/") ||
                value.contains('"') ||
                value.contains('<') ||
                value.contains('>')
            ) {
                return null
            }
            return value
        }
    }
}
