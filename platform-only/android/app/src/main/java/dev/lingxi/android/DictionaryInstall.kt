package dev.lingxi.android

import android.system.Os
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.InputStream
import java.net.URI
import java.security.MessageDigest
import java.util.UUID
import javax.net.ssl.HttpsURLConnection

internal class DictionaryInstall(private val store: LingxiStore) {
    @Synchronized
    fun install(source: InputStream, version: String = "本地导入"): InstalledDictionary {
        val directory = store.baseDirectory()
        check(directory.isDirectory || directory.mkdirs()) { "无法创建词库目录" }
        val staged = File.createTempFile("install-", ".tmp", directory)
        try {
            val hash = copyVerified(source, staged)
            require(RustSession.dictionaryEntryCount(staged) > 0) { "不是有效的灵犀基础词库" }
            RustSession.open(staged, InputScheme.Quanpin).close()
            val final = File(directory, "$hash.lx")
            Os.rename(staged.absolutePath, final.absolutePath)
            val dictionary = InstalledDictionary(final, version)
            store.activate(dictionary)
            return dictionary
        } finally {
            staged.delete()
        }
    }

    fun installFromChannel(channelUrl: String): InstalledDictionary {
        val channel = document(readMetadata(channelUrl))
        val withdrawn = objectsAsStrings(channel.getJSONArray("withdrawn_release_ids"))
        val release = objects(channel.getJSONArray("releases"))
            .firstOrNull {
                it.optString("series") == "lx1" && it.optJSONObject("capabilities")?.optInt("lx") == 1 &&
                    it.getString("release_id") !in withdrawn
            } ?: error("当前通道没有兼容的词库版本")
        val releaseId = release.getString("release_id")
        require(releaseId.matches(Regex("[0-9]+(?:\\.[0-9]+){2,3}"))) { "词库版本格式无效" }
        val manifestBytes = readMetadata(release.getString("manifest_url"))
        require(MessageDigest.getInstance("SHA-256").digest(manifestBytes).hex() ==
            release.getString("manifest_sha256")) { "发布清单校验失败" }
        return installRelease(manifestBytes, releaseId) { url, read -> fetch(url, read) }
    }

    @Synchronized
    internal fun installRelease(
        manifestBytes: ByteArray,
        releaseId: String,
        openResource: (String, (InputStream) -> Unit) -> Unit,
    ): InstalledDictionary {
        require(releaseId.matches(Regex("[0-9]+(?:\\.[0-9]+){2,3}"))) { "词库版本格式无效" }
        val manifest = document(manifestBytes)
        require(manifest.getString("release_id") == releaseId &&
            manifest.getJSONObject("capabilities").getInt("lx") == 1) { "词库发布与通道不符" }
        val defaults = objectsAsStrings(manifest.getJSONArray("default_resource_ids"))
        val resources = objects(manifest.getJSONArray("resources"))
        require(resources.size in 1..MAX_RELEASE_RESOURCES)
        val base = resources.singleOrNull {
            it.getString("id") in defaults && it.getString("kind") == "base" && it.getInt("format_version") == 1
        } ?: error("清单中没有唯一的默认基础词库")
        val ids = resources.map { it.getString("id") }.toSet()
        require(ids.size == resources.size && defaults.all { it in ids })
        require(resources.all { item -> objectsAsStrings(item.getJSONArray("dependencies")).all { it in ids } })
        val baseDependencies = objectsAsStrings(base.getJSONArray("dependencies"))
        val directory = store.releaseDirectory()
        check(directory.isDirectory || directory.mkdirs()) { "无法创建发布目录" }
        val suffix = UUID.randomUUID().toString().replace("-", "")
        val staged = File(directory, "install-$suffix")
        check(staged.mkdir())
        val final = File(directory, "release-$suffix")
        try {
            val paths = mutableSetOf<String>()
            var totalBytes = 0L
            val receipts = resources.map { item ->
                val id = item.getString("id")
                val kind = item.getString("kind")
                val relative = relativePath(item, releaseId)
                require(paths.add(relative)) { "词库清单包含重复路径" }
                val integrity = Integrity(item.getLong("byte_length"), item.getString("sha256"))
                require(integrity.size in 1..MAX_DICTIONARY_BYTES && integrity.sha256.matches(Regex("[0-9a-f]{64}")))
                totalBytes += integrity.size
                require(totalBytes <= MAX_DICTIONARY_BYTES) { "词库发布超出大小限制" }
                val destination = File(staged, relative)
                check(destination.parentFile!!.isDirectory || destination.parentFile!!.mkdirs())
                openResource(item.getString("url")) { source -> copyVerified(source, destination, integrity) }
                if (kind == "extension") {
                    require(RustSession.dictionaryEntryCount(destination) > 0) { "扩展词库格式无效" }
                }
                val modified = RustSession.modificationTime(destination)
                val role = when {
                    kind == "wubi86" -> 6L
                    id !in defaults && id !in baseDependencies -> 0L
                    kind == "english" -> 2L
                    kind == "emoji" -> 3L
                    else -> 0L
                }
                DistributionReceipt(id, relative, integrity.sha256, integrity.size, modified[0], modified[1], role)
            }
            syncWrite(File(staged, "manifest.json"), manifestBytes)
            syncWrite(File(staged, "receipts.json"), JSONArray(receipts.map(DistributionReceipt::json)).toString().toByteArray())
            val basePath = relativePath(base, releaseId)
            val candidate = InstalledDictionary(File(staged, basePath), releaseId, staged)
            RustSession.open(candidate, InputScheme.Quanpin).close()
            Os.rename(staged.absolutePath, final.absolutePath)
            val dictionary = InstalledDictionary(File(final, basePath), releaseId, final)
            try {
                store.activate(dictionary)
            } catch (error: Exception) {
                final.deleteRecursively()
                throw error
            }
            return dictionary
        } finally {
            staged.deleteRecursively()
        }
    }

    private data class Integrity(val size: Long, val sha256: String)

    private fun relativePath(resource: JSONObject, release: String): String {
        val filename = resource.getString("filename")
        require(filename.matches(Regex("[A-Za-z0-9_.-]+")) && filename !in setOf(".", "..", "manifest.json"))
        val category = when (resource.getString("kind")) {
            "base" -> "base"
            "extension" -> "extensions"
            "wubi86" -> "wubi86"
            else -> "assets"
        }
        return "$category/official/$release/$filename"
    }

    private fun copyVerified(source: InputStream, destination: File, integrity: Integrity? = null): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val limit = integrity?.size ?: MAX_DICTIONARY_BYTES
        var size = 0L
        destination.outputStream().use { output ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val count = source.read(buffer)
                if (count == -1) break
                size += count
                require(size <= limit) { "词库大小与清单不符" }
                digest.update(buffer, 0, count)
                output.write(buffer, 0, count)
            }
            output.fd.sync()
        }
        val hash = digest.digest().hex()
        require(size > 0 && (integrity == null || (size == integrity.size && hash == integrity.sha256))) {
            "词库校验失败"
        }
        return hash
    }

    private fun syncWrite(file: File, bytes: ByteArray) = file.outputStream().use {
        it.write(bytes)
        it.fd.sync()
    }

    private fun readMetadata(url: String): ByteArray = fetch(url) { stream ->
        val bytes = ByteArray(256 * 1024 + 1)
        var length = 0
        while (length < bytes.size) {
            val count = stream.read(bytes, length, bytes.size - length)
            if (count == -1) break
            length += count
        }
        require(length < bytes.size) { "词库清单超出大小限制" }
        bytes.copyOf(length)
    }

    private fun document(bytes: ByteArray): JSONObject = JSONObject(bytes.toString(Charsets.UTF_8)).also {
        require(it.getInt("schema_version") == 1) { "词库清单版本不受支持" }
    }

    private fun objects(array: JSONArray) = List(array.length(), array::getJSONObject)
    private fun objectsAsStrings(array: JSONArray) = List(array.length(), array::getString).toSet()

    private fun <T> fetch(url: String, read: (InputStream) -> T): T {
        var target = URI(url)
        repeat(5) {
            require(target.scheme.equals("https", true) && target.host != null && target.userInfo == null) {
                "词库通道需要 HTTPS"
            }
            val connection = target.toURL().openConnection() as HttpsURLConnection
            connection.connectTimeout = 15_000
            connection.readTimeout = 30_000
            connection.instanceFollowRedirects = false
            try {
                when (connection.responseCode) {
                    200 -> return connection.inputStream.use(read)
                    301, 302, 303, 307, 308 -> target = target.resolve(
                        connection.getHeaderField("Location") ?: error("词库重定向缺少地址"),
                    )
                    else -> error("词库服务返回 HTTP ${connection.responseCode}")
                }
            } finally {
                connection.disconnect()
            }
        }
        error("词库重定向次数过多")
    }

    private fun ByteArray.hex() = joinToString("") { "%02x".format(it.toInt() and 0xff) }

    companion object {
        private const val MAX_DICTIONARY_BYTES = 512L * 1024 * 1024
    }
}
