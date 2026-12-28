package dev.lingxi.android

import android.os.SystemClock
import android.system.Os
import android.util.Log
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.EOFException
import java.io.File
import java.io.InputStream
import java.io.InterruptedIOException
import java.net.ProtocolException
import java.net.SocketException
import java.net.URI
import java.net.UnknownHostException
import java.security.MessageDigest
import java.util.UUID
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLException

/** A failure whose message is shown to the user as it is. */
internal open class ResourceException(message: String, cause: Throwable? = null) : IllegalStateException(message, cause)

internal data class DroppedResource(val id: String, val name: String)

/** The new release no longer publishes something the user downloaded; nothing has been changed. */
internal class DroppedResourcesException(val resources: List<DroppedResource>) :
    ResourceException("新版本不再提供：${resources.joinToString("、") { it.name }}。确认去掉后才能更新。")

internal enum class ResourceStatus(val label: String) {
    NotDownloaded("未下载"), Installed("已安装"), Damaged("已损坏"),
}

internal data class OptionalResource(
    val id: String,
    val kind: String,
    val name: String,
    val recordCount: Long?,
    val source: String?,
    val wordRule: String?,
    val downloadBytes: Long,
    val status: ResourceStatus,
    val removable: Boolean,
    val unavailableReason: String?,
)

internal typealias ResourceOpener = (String, (InputStream) -> Unit) -> Unit

/** Whether the connection failed, as opposed to e.g. the local disk while saving what it delivered. */
internal fun isNetworkFailure(error: Throwable): Boolean = generateSequence(error) { it.cause }.any {
    it is SocketException || it is InterruptedIOException || it is UnknownHostException ||
        it is SSLException || it is ProtocolException || it is EOFException
}

/** The server is briefly unavailable (HTTP 502 to 504). */
internal class ServerBusyException(status: Int, val retryAfterSeconds: Long?) :
    ResourceException("词库服务返回 HTTP $status")

/**
 * Asks again after 1, 2 and 4 seconds while the server is briefly unavailable. No try starts later than
 * 10 seconds after the first, so a slow timeout is not repeated.
 */
internal fun <T> withShortRetry(nowMillis: () -> Long, sleep: (Long) -> Unit, request: () -> T): T {
    val start = nowMillis()
    for (delay in longArrayOf(1, 2, 4)) {
        try {
            return request()
        } catch (error: Exception) {
            val asked = when {
                error is ServerBusyException -> error.retryAfterSeconds ?: 0
                isNetworkFailure(error) && error !is UnknownHostException -> 0
                else -> throw error
            }
            val wait = maxOf(delay, asked)
            if (wait > 10 || nowMillis() - start + wait * 1_000 > 10_000) throw error
            sleep(wait * 1_000)
        }
    }
    return request()
}

internal class DictionaryInstall(private val store: LingxiStore) {
    fun install(source: InputStream, version: String = "本地导入"): InstalledDictionary =
        userFacing("不是有效的灵犀基础词库") {
            synchronized(store.installLock) {
                removeUnfinished()
                val directory = store.baseDirectory()
                demand(directory.isDirectory || directory.mkdirs()) { "无法创建词库目录" }
                val staged = File.createTempFile("install-", ".tmp", directory)
                try {
                    val hash = copyVerified(source, staged)
                    demand(RustSession.dictionaryEntryCount(staged) > 0) { "不是有效的灵犀基础词库" }
                    RustSession.open(staged, InputScheme.Quanpin).close()
                    val final = File(directory, "$hash.lx")
                    Os.rename(staged.absolutePath, final.absolutePath)
                    val dictionary = InstalledDictionary(final, version)
                    adoptInstalledOptionals(currentRelease())
                    store.activate(dictionary)
                    dictionary
                } finally {
                    staged.delete()
                }
            }
        }

    fun installFromChannel(channelUrl: String, confirmedRemovals: Set<String> = emptySet()): InstalledDictionary =
        userFacing("下载词库失败，请检查网络后重试") {
            val release = channelRelease(readMetadata(channelUrl))
            val releaseId = release.getString("release_id")
            val manifestBytes = readMetadata(release.getString("manifest_url"))
            demand(MessageDigest.getInstance("SHA-256").digest(manifestBytes).hex() ==
                release.getString("manifest_sha256")) { "发布清单校验失败" }
            installRelease(manifestBytes, releaseId, confirmedRemovals) { url, read -> fetch(url, read) }
        }

    /** The channel entry to install. */
    internal fun channelRelease(channelBytes: ByteArray): JSONObject {
        val channel = document(channelBytes)
        val published = objects(channel.getJSONArray("releases")).associateBy { entry ->
            val capabilities = entry.getJSONObject("capabilities")
            ChannelRelease(entry.getString("series"), entry.getString("release_id"),
                capabilities.keys().asSequence().associateWith { capabilities.optInt(it) })
        }
        val releases = published.keys.toList()
        val withdrawn = objectsAsStrings(channel.getJSONArray("withdrawn_release_ids"))
        val chosen = compatibleRelease(releases, withdrawn)
            ?: throw ResourceException(noReleaseMessage(releases, withdrawn))
        return published.getValue(chosen)
    }

    /** Downloads the required resources and the wanted optional ones into a new release directory. */
    internal fun installRelease(
        manifestBytes: ByteArray,
        releaseId: String,
        confirmedRemovals: Set<String> = emptySet(),
        openResource: ResourceOpener,
    ): InstalledDictionary = userFacing("词库安装失败，请稍后重试") {
        synchronized(store.installLock) {
            removeUnfinished()
            val manifest = ReleaseManifest.parse(manifestBytes, releaseId)
            val current = currentRelease()
            val wanted = wanted(current)
            if (current != null) requireConfirmed(current, manifest, wanted, confirmedRemovals)
            val expected = manifest.scope.expected(wanted)
            val directory = store.releaseDirectory()
            demand(directory.isDirectory || directory.mkdirs()) { "无法创建发布目录" }
            val suffix = UUID.randomUUID().toString().replace("-", "")
            val staged = File(directory, "install-$suffix")
            check(staged.mkdir())
            val final = File(directory, "release-$suffix")
            try {
                var totalBytes = 0L
                val receipts = manifest.resources.filter { it.id in expected }.map { resource ->
                    demand(resource.size <= MAX_DICTIONARY_BYTES - totalBytes) { "词库发布超出大小限制" }
                    totalBytes += resource.size
                    val relative = manifest.officialPath(resource)
                    val destination = File(staged, relative)
                    downloadResource(resource, destination, openResource)
                    receipt(manifest, resource, relative, destination)
                }
                atomicWrite(File(staged, "manifest.json"), manifestBytes)
                DistributionReceipt.write(staged, receipts)
                val basePath = manifest.officialPath(manifest.base)
                RustSession.open(InstalledDictionary(File(staged, basePath), releaseId, staged), InputScheme.Quanpin)
                    .close()
                Os.rename(staged.absolutePath, final.absolutePath)
                val dictionary = InstalledDictionary(File(final, basePath), releaseId, final)
                try {
                    adoptInstalledOptionals(current)
                    store.activate(dictionary)
                } catch (error: Exception) {
                    final.deleteRecursively()
                    throw error
                }
                dictionary
            } finally {
                staged.deleteRecursively()
            }
        }
    }

    /**
     * Whether the installed release's manifest or receipts cannot be read. Reads those two records and not the
     * dictionary; takes no [LingxiStore.installLock], like [optionalResources].
     */
    fun releaseRecordsDamaged(): Boolean {
        val dictionary = store.read().dictionary ?: return false
        return dictionary.distributionRoot != null && releaseOf(dictionary)?.receipts.isNullOrEmpty()
    }

    /**
     * Every optional resource of the installed release, in manifest order. Takes no [LingxiStore.installLock],
     * so that the settings page can list them while a download runs; every record it reads is replaced in one step.
     */
    fun optionalResources(): List<OptionalResource> = userFacing("无法读取可下载内容") {
        val release = currentRelease() ?: return@userFacing emptyList()
        val manifest = release.manifest
        val scope = manifest.scope
        val wanted = wanted(release)
        val recordsDamaged = release.receipts.isEmpty()
        var auxiliaryPosition = 0
        manifest.resources.filter { it.id in scope.optional }.map { resource ->
            val auxiliary = resource.kind == "auxiliary"
            if (auxiliary) auxiliaryPosition += 1
            val metadata = if (auxiliary) release.auxiliaryMetadata(resource) else null
            val own = scope.closure(listOf(resource.id)) - scope.required
            val status = when {
                release.installed(resource.id) -> ResourceStatus.Installed
                resource.id in wanted || release.file(resource).exists() -> ResourceStatus.Damaged
                else -> ResourceStatus.NotDownloaded
            }
            OptionalResource(
                id = resource.id,
                kind = resource.kind,
                name = metadata?.name
                    ?: if (auxiliary) "未知辅助码表 $auxiliaryPosition" else resource.filename.substringBeforeLast('.'),
                recordCount = metadata?.recordCount,
                source = metadata?.source,
                wordRule = metadata?.wordRule,
                downloadBytes = manifest.resources.filter { it.id in own }.sumOf { it.size },
                status = status,
                removable = !recordsDamaged && (resource.id in wanted ||
                    release.unused(resource.id, wanted).any { release.file(it).exists() }),
                unavailableReason = when {
                    recordsDamaged -> RECORDS_DAMAGED
                    auxiliary && metadata == null -> INVALID_METADATA
                    else -> null
                },
            )
        }
    }

    /**
     * Where table [id] comes from and its license texts, read from the installed release and verified
     * against it. Never goes to the network.
     */
    fun tableNotice(id: String): String = userFacing("无法读取许可证和出处") {
        val release = currentRelease() ?: throw ResourceException(NO_DICTIONARY)
        val table = release.optionalResource(id)
        val parts = release.manifest.scope.closure(listOf(id))
        val documents = release.manifest.resources
            .filter { it.id in parts && (it.kind == "metadata" || it.kind == "license") }
        for (document in documents) {
            val file = release.file(document)
            demand(file.isFile && file.length() == document.size && sha256(file) == document.sha256) {
                "许可证文件缺失或已损坏，请重新下载基础词库"
            }
        }
        val metadata = release.auxiliaryMetadata(table)
            ?: throw ResourceException("码表信息缺失或与词库版本不符，无法查看出处")
        val licenses = documents.filter { it.kind == "license" }.map { release.file(it).readText().trim() }
        (listOf("来源：${metadata.source}\n授权依据：${metadata.license}") + licenses).joinToString("\n\n")
    }

    /**
     * The table [id] of [dictionary]'s release, verified, with its word rule. Takes no [LingxiStore.installLock]:
     * a download holds it for as long as it runs, and the keyboard must not wait for that.
     */
    fun auxiliaryTable(dictionary: InstalledDictionary, id: String): AuxiliaryTable = userFacing("无法读取辅助码表") {
        val release = releaseOf(dictionary) ?: throw ResourceException("当前词库不带辅助码表，请下载官方基础词库")
        val table = release.manifest.resource(id)?.takeIf { it.kind == "auxiliary" }
            ?: throw ResourceException("当前词库版本不提供所选辅助码表")
        val file = release.file(table)
        demand(file.isFile) { "所选辅助码表尚未下载" }
        demand(file.length() == table.size && sha256(file) == table.sha256) { "所选辅助码表已损坏，请重新下载" }
        val metadata = release.auxiliaryMetadata(table)
            ?: throw ResourceException("辅助码表信息缺失或与词库版本不符")
        AuxiliaryTable(file, auxiliaryRule(metadata.wordRule))
    }

    /**
     * Fetches what is missing or damaged, then records it: files, receipts, wanted list, in that order,
     * so that an interrupted download is completed by downloading again.
     */
    fun downloadOptional(id: String, openResource: ResourceOpener = { url, read -> fetch(url, read) }) =
        userFacing("下载失败，请稍后重试") {
            synchronized(store.installLock) {
                removeUnfinished()
                val release = changeableRelease()
                val manifest = release.manifest
                val resource = release.optionalResource(id)
                requireWritableWanted()
                val wanted = wanted(release)
                if (resource.kind == "auxiliary" && release.auxiliaryMetadata(resource) == null) {
                    throw ResourceException(INVALID_METADATA)
                }
                val parts = manifest.scope.closure(listOf(id))
                val receipts = LinkedHashMap(release.receipts)
                var changed = false
                try {
                    for (part in manifest.resources.filter { it.id in parts }) {
                        val file = release.file(part)
                        if (!release.intact(part)) {
                            downloadResource(part, file, openResource)
                            changed = true
                        }
                        val relative = file.relativeTo(release.root).invariantSeparatorsPath
                        val record = receipt(manifest, part, relative, file)
                        if (receipts.put(part.id, record) != record) changed = true
                    }
                    if (changed) DistributionReceipt.write(release.root, receipts.values)
                    saveWanted(wanted + id)
                } finally {
                    if (changed) store.resourcesChanged()
                }
            }
        }

    /**
     * Undoes a download in the opposite order. [inUse] gives the IDs the keyboard is configured to use; no
     * setting can change between asking and the end of the removal.
     */
    fun removeOptional(id: String, inUse: () -> Set<String>) = userFacing("删除失败，请稍后重试") {
        synchronized(store.installLock) {
            synchronized(store) {
                if (id in inUse()) throw ResourceException("正在使用中，请先停用或切换后再删除")
                val release = changeableRelease()
                release.optionalResource(id)
                requireWritableWanted()
                val wanted = wanted(release)
                val unused = release.unused(id, wanted)
                val files = unused.map(release::file).filter { it.exists() }
                if (files.isEmpty() && id !in wanted) return@synchronized
                saveWanted(wanted - id)
                try {
                    val removed = unused.map { it.id }.toSet()
                    DistributionReceipt.write(release.root, release.receipts.values.filter { it.id !in removed })
                    for (file in files) check(file.delete() || !file.exists()) { "Cannot delete $file" }
                } catch (error: Exception) {
                    // Leaves it listed and recorded so that the removal can be repeated.
                    saveWanted(wanted)
                    DistributionReceipt.write(release.root, release.receipts.values)
                    throw error
                } finally {
                    store.resourcesChanged()
                }
            }
        }
    }

    private class AuxiliaryMetadata(
        val name: String, val recordCount: Long, val source: String, val wordRule: String, val license: String,
    )

    private inner class InstalledRelease(
        val root: File,
        val manifest: ReleaseManifest,
        val receipts: Map<String, DistributionReceipt>,
    ) {
        /** Older installs recorded auxiliary tables under assets/; they stay where their receipt says. */
        fun file(resource: ReleaseResource) =
            File(root, receipts[resource.id]?.relativePath ?: manifest.officialPath(resource))

        fun intact(resource: ReleaseResource): Boolean {
            val file = file(resource)
            if (!file.isFile || file.length() != resource.size) return false
            val receipt = receipts[resource.id]
            if (receipt != null && receipt.sha256 == resource.sha256) {
                val modified = RustSession.modificationTime(file)
                if (modified[0] == receipt.modifiedSeconds && modified[1] == receipt.modifiedNanoseconds) return true
            }
            return sha256(file) == resource.sha256
        }

        /** Whether the receipt still describes the file, without which the core rejects it. */
        private fun recorded(resource: ReleaseResource): Boolean {
            val receipt = receipts[resource.id] ?: return false
            if (receipt.sha256 != resource.sha256 || receipt.size != resource.size) return false
            val modified = RustSession.modificationTime(file(resource))
            return modified[0] == receipt.modifiedSeconds && modified[1] == receipt.modifiedNanoseconds
        }

        /** What [id] needs beyond the required resources, itself included. */
        private fun own(id: String): List<ReleaseResource> {
            val own = manifest.scope.closure(listOf(id)) - manifest.scope.required
            return manifest.resources.filter { it.id in own }
        }

        /** The content is there, whatever the receipts say: enough to know that the user has it. */
        fun downloaded(id: String): Boolean = own(id).all(::intact)

        fun installed(id: String): Boolean = own(id).all { intact(it) && recorded(it) }

        fun optionalResource(id: String): ReleaseResource =
            manifest.resource(id)?.takeIf { id in manifest.scope.optional }
                ?: throw ResourceException("当前词库版本不提供该内容")

        /** What only [id] still needs, given everything else that is wanted. */
        fun unused(id: String, wanted: Set<String>): List<ReleaseResource> {
            val unused = manifest.scope.closure(listOf(id)) - manifest.scope.expected(wanted - id)
            return manifest.resources.filter { it.id in unused }
        }

        /** Null when the table has no audited description matching this release. */
        fun auxiliaryMetadata(table: ReleaseResource): AuxiliaryMetadata? {
            val json = manifest.resources
                .filter { it.id in table.dependencies && it.kind == "metadata" }
                .mapNotNull { runCatching { JSONObject(file(it).readText()) }.getOrNull() }
                .firstOrNull { it.optString("id") == table.id } ?: return null
            val name = json.optString("display_name")
            val source = json.optString("source_name")
            val wordRule = json.optString("word_rule")
            val records = json.optJSONObject("record_counts")?.optLong("usable", -1) ?: -1
            val license = json.optString("license_evidence")
            val valid = json.optInt("schema_version") == 1 && json.optString("format") == "lingxi-aux-tsv-v1" &&
                json.optString("table_sha256") == table.sha256 && json.optString("source_kind") == "bundled" &&
                json.optString("redistribution") == "bundled_audited" &&
                license.isNotBlank() && wordRule in setOf("first_last", "stroke") &&
                name.isNotBlank() && source.isNotBlank() && records >= 0
            return if (valid) AuxiliaryMetadata(name, records, source, wordRule, license) else null
        }
    }

    /**
     * Null before the first release, and when its manifest cannot be read so that an update can replace it.
     * Unreadable receipts count as none, so that an update still keeps what the files show was downloaded.
     */
    private fun currentRelease(): InstalledRelease? = store.read().dictionary?.let(::releaseOf)

    private fun releaseOf(dictionary: InstalledDictionary): InstalledRelease? {
        val root = dictionary.distributionRoot ?: return null
        val manifest = try {
            ReleaseManifest.parse(File(root, "manifest.json").readBytes(), dictionary.version)
        } catch (error: Exception) {
            Log.w(TAG, "Unreadable installed release", error)
            return null
        }
        val receipts = try {
            DistributionReceipt.read(root).associateBy { it.id }
        } catch (error: Exception) {
            Log.w(TAG, "Unreadable receipts", error)
            emptyMap()
        }
        return InstalledRelease(root, manifest, receipts)
    }

    /** For changes to the release itself, which would replace unreadable receipts with partial ones. */
    private fun changeableRelease(): InstalledRelease {
        val release = currentRelease() ?: throw ResourceException(NO_DICTIONARY)
        if (release.receipts.isEmpty()) throw ResourceException(RECORDS_DAMAGED)
        return release
    }

    private sealed interface WantedList {
        class Recorded(val ids: Set<String>) : WantedList
        object Absent : WantedList
        object UnknownSchema : WantedList
    }

    private fun wantedList(): WantedList {
        val file = store.wantedFile()
        if (!file.exists()) return WantedList.Absent
        return try {
            val json = JSONObject(file.readText())
            when {
                json.has("schema_version") && json.get("schema_version") != 1 -> WantedList.UnknownSchema
                !json.has("schema_version") -> WantedList.Absent
                else -> WantedList.Recorded(objectsAsStrings(json.getJSONArray("resource_ids")))
            }
        } catch (error: JSONException) {
            Log.w(TAG, "Unreadable optional resource list", error)
            WantedList.Absent
        }
    }

    private fun downloadedOptionals(release: InstalledRelease) =
        release.manifest.scope.optional.filter(release::downloaded).toSet()

    /** Without a usable list, the optional resources the installed release has intact. */
    private fun wanted(release: InstalledRelease?): Set<String> {
        val list = wantedList()
        return if (list is WantedList.Recorded) list.ids else release?.let(::downloadedOptionals).orEmpty()
    }

    private fun requireWritableWanted() {
        if (wantedList() is WantedList.UnknownSchema) {
            throw ResourceException("已下载内容的清单来自更新版本的应用，请先更新应用")
        }
    }

    private fun saveWanted(ids: Set<String>) {
        val file = store.wantedFile()
        demand(file.parentFile!!.isDirectory || file.parentFile!!.mkdirs()) { "无法创建词库目录" }
        val json = JSONObject().put("schema_version", 1).put("resource_ids", JSONArray(ids.sorted()))
        atomicWrite(file, json.toString().toByteArray())
    }

    /** Keeps what an older install already had before the active release stops being the evidence of it. */
    private fun adoptInstalledOptionals(outgoing: InstalledRelease?) {
        if (outgoing != null && wantedList() is WantedList.Absent) saveWanted(downloadedOptionals(outgoing))
    }

    private fun requireConfirmed(
        current: InstalledRelease, next: ReleaseManifest, wanted: Set<String>, confirmed: Set<String>,
    ) {
        val dropped = current.manifest.resources.filter { it.id in wanted && next.resource(it.id) == null }
        if (dropped.all { it.id in confirmed }) return
        throw DroppedResourcesException(dropped.map { resource ->
            val name = if (resource.kind == "auxiliary") {
                current.auxiliaryMetadata(resource)?.name ?: "未知辅助码表"
            } else {
                resource.filename.substringBeforeLast('.')
            }
            DroppedResource(resource.id, name)
        })
    }

    /**
     * Drops the staged files of an operation that was killed. Only with [LingxiStore.installLock] held: no
     * other operation is writing then, so every staged file is a leftover.
     */
    private fun removeUnfinished() {
        for (directory in listOf(store.baseDirectory(), store.releaseDirectory())) {
            directory.listFiles().orEmpty().filter { it.name.startsWith("install-") }.forEach(File::deleteRecursively)
        }
        val installed = currentRelease()?.root ?: return
        installed.walk().filter { it.isFile && it.name.startsWith("download-") && it.name.endsWith(".tmp") }
            .toList().forEach(File::delete)
    }

    private fun downloadResource(resource: ReleaseResource, destination: File, openResource: ResourceOpener) {
        val directory = destination.parentFile!!
        demand(directory.isDirectory || directory.mkdirs()) { "无法创建词库目录" }
        val staged = File.createTempFile("download-", ".tmp", directory)
        try {
            openResource(resource.url) { source ->
                copyVerified(source, staged, Integrity(resource.size, resource.sha256))
            }
            if (resource.kind == "extension") {
                demand(RustSession.dictionaryEntryCount(staged) > 0) { "扩展词库格式无效" }
            }
            Os.rename(staged.absolutePath, destination.absolutePath)
        } finally {
            staged.delete()
        }
    }

    private fun receipt(
        manifest: ReleaseManifest, resource: ReleaseResource, relative: String, file: File,
    ): DistributionReceipt {
        val modified = RustSession.modificationTime(file)
        return DistributionReceipt(resource.id, relative, resource.sha256, resource.size, modified[0], modified[1],
            manifest.sidecarRole(resource))
    }

    private data class Integrity(val size: Long, val sha256: String)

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
                demand(size <= limit) { "词库大小与清单不符" }
                digest.update(buffer, 0, count)
                output.write(buffer, 0, count)
            }
            output.fd.sync()
        }
        val hash = digest.digest().hex()
        demand(size > 0 && (integrity == null || (size == integrity.size && hash == integrity.sha256))) {
            "词库校验失败"
        }
        return hash
    }

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val count = input.read(buffer)
                if (count == -1) break
                digest.update(buffer, 0, count)
            }
        }
        return digest.digest().hex()
    }

    private fun readMetadata(url: String): ByteArray = fetch(url) { stream ->
        val bytes = ByteArray(256 * 1024 + 1)
        var length = 0
        while (length < bytes.size) {
            val count = stream.read(bytes, length, bytes.size - length)
            if (count == -1) break
            length += count
        }
        demand(length < bytes.size) { "词库清单超出大小限制" }
        bytes.copyOf(length)
    }

    private fun document(bytes: ByteArray): JSONObject = JSONObject(bytes.toString(Charsets.UTF_8)).also {
        demand(it.getInt("schema_version") == 1) { "词库清单版本不受支持" }
    }

    private fun objects(array: JSONArray) = List(array.length(), array::getJSONObject)
    private fun objectsAsStrings(array: JSONArray) = List(array.length(), array::getString).toSet()

    private fun <T> fetch(url: String, read: (InputStream) -> T): T {
        var target = URI(url)
        repeat(5) {
            demand(target.scheme.equals("https", true) && target.host != null && target.userInfo == null) {
                "词库通道需要 HTTPS"
            }
            val connection = withShortRetry(SystemClock::elapsedRealtime, Thread::sleep) { connect(target) }
            try {
                when (val status = connection.responseCode) {
                    200 -> return connection.inputStream.use(read)
                    301, 302, 303, 307, 308 -> target = target.resolve(
                        connection.getHeaderField("Location") ?: throw ResourceException("词库重定向缺少地址"),
                    )
                    else -> throw ResourceException("词库服务返回 HTTP $status")
                }
            } finally {
                connection.disconnect()
            }
        }
        throw ResourceException("词库重定向次数过多")
    }

    /** A connection whose response has started. */
    private fun connect(target: URI): HttpsURLConnection {
        val connection = target.toURL().openConnection() as HttpsURLConnection
        connection.connectTimeout = 15_000
        connection.readTimeout = 30_000
        connection.instanceFollowRedirects = false
        try {
            val status = connection.responseCode
            if (status in 502..504) {
                throw ServerBusyException(status, connection.getHeaderField("Retry-After")?.trim()?.toLongOrNull())
            }
            return connection
        } catch (error: Exception) {
            connection.disconnect()
            throw error
        }
    }

    private fun ByteArray.hex() = joinToString("") { "%02x".format(it.toInt() and 0xff) }

    private inline fun demand(condition: Boolean, message: () -> String) {
        if (!condition) throw ResourceException(message())
    }

    /**
     * Keeps paths, URLs, IDs and exception names out of what the user reads; the log has them.
     * A failed connection is reported as such, whatever [message] says.
     */
    private inline fun <T> userFacing(message: String, action: () -> T): T = try {
        action()
    } catch (error: ResourceException) {
        throw error
    } catch (error: Exception) {
        val shown = if (isNetworkFailure(error)) NETWORK_FAILED else message
        Log.w(TAG, shown, error)
        throw ResourceException(shown, error)
    }

    companion object {
        private const val MAX_DICTIONARY_BYTES = 512L * 1024 * 1024
        private const val TAG = "DictionaryInstall"
        private const val NO_DICTIONARY = "请先下载基础词库"
        private const val NETWORK_FAILED = "下载失败，请检查网络后重试"
        private const val INVALID_METADATA = "码表信息缺失或与词库版本不符，暂时不能下载"
    }
}
