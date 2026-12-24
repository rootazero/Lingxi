package dev.lingxi.android

import android.system.Os
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

internal const val MAX_RELEASE_RESOURCES = 64

/** Sidecar role that earlier builds recorded for the Wubi table. */
private const val WUBI86_SIDECAR_ROLE = 6L

/** Replaces the file in one step, so readers see either the old content or the new. */
internal fun atomicWrite(file: File, bytes: ByteArray) {
    val staged = File.createTempFile("write-", ".tmp", file.parentFile)
    try {
        staged.outputStream().use { output ->
            output.write(bytes)
            output.fd.sync()
        }
        Os.rename(staged.absolutePath, file.absolutePath)
    } finally {
        staged.delete()
    }
}

internal data class ReleaseResource(
    val id: String,
    val kind: String,
    val filename: String,
    val formatVersion: Int,
    val size: Long,
    val sha256: String,
    val url: String,
    val dependencies: Set<String>,
)

internal class ReleaseManifest private constructor(
    val releaseId: String,
    private val defaults: Set<String>,
    val resources: List<ReleaseResource>,
) {
    private val byId = resources.associateBy { it.id }
    val scope = ResourceScope(defaults, resources.map { ScopeResource(it.id, it.kind, it.dependencies) })
    val base = resources.singleOrNull { it.id in defaults && it.kind == "base" && it.formatVersion == 1 }
        ?: error("清单中没有唯一的默认基础词库")

    fun resource(id: String) = byId[id]

    /** Where a newly downloaded resource goes, relative to the release directory. */
    fun officialPath(resource: ReleaseResource): String {
        val category = when (resource.kind) {
            "base" -> "base"
            "extension" -> "extensions"
            "wubi86" -> "wubi86"
            "auxiliary" -> "auxiliary"
            else -> "assets"
        }
        return "$category/official/$releaseId/${resource.filename}"
    }

    /** Android has no Wubi scheme, so the core is never given its table: a bad one must not stop the keyboard. */
    fun sidecarRole(resource: ReleaseResource): Long = when {
        resource.id !in defaults && resource.id !in base.dependencies -> 0L
        resource.kind == "english" -> 2L
        resource.kind == "emoji" -> 3L
        else -> 0L
    }

    companion object {
        fun parse(bytes: ByteArray, releaseId: String): ReleaseManifest {
            require(releaseId.matches(Regex("[0-9]+(?:\\.[0-9]+){2,3}"))) { "词库版本格式无效" }
            val manifest = JSONObject(bytes.toString(Charsets.UTF_8))
            require(manifest.getInt("schema_version") == 1) { "词库清单版本不受支持" }
            require(manifest.getString("release_id") == releaseId &&
                manifest.getJSONObject("capabilities").getInt("lx") == 1) { "词库发布与通道不符" }
            val defaults = strings(manifest.getJSONArray("default_resource_ids"))
            val array = manifest.getJSONArray("resources")
            require(array.length() in 1..MAX_RELEASE_RESOURCES)
            val resources = List(array.length()) { index ->
                val item = array.getJSONObject(index)
                val resource = ReleaseResource(
                    item.getString("id"), item.getString("kind"), item.getString("filename"),
                    item.optInt("format_version"), item.getLong("byte_length"), item.getString("sha256"),
                    item.getString("url"), strings(item.getJSONArray("dependencies")),
                )
                require(resource.filename.matches(Regex("[A-Za-z0-9_.-]+")) &&
                    resource.filename !in setOf(".", "..", "manifest.json"))
                require(resource.size > 0 && resource.sha256.matches(Regex("[0-9a-f]{64}")))
                resource
            }
            val ids = resources.map { it.id }.toSet()
            require(ids.size == resources.size && defaults.all { it in ids })
            require(resources.all { resource -> resource.dependencies.all { it in ids } })
            val parsed = ReleaseManifest(releaseId, defaults, resources)
            require(resources.map(parsed::officialPath).toSet().size == resources.size) { "词库清单包含重复路径" }
            return parsed
        }

        private fun strings(array: JSONArray) = List(array.length(), array::getString).toSet()
    }
}

internal data class DistributionReceipt(
    val id: String,
    val relativePath: String,
    val sha256: String,
    val size: Long,
    val modifiedSeconds: Long,
    val modifiedNanoseconds: Long,
    val sidecarRole: Long,
) {
    fun json() = JSONObject()
        .put("id", id)
        .put("path", relativePath)
        .put("sha256", sha256)
        .put("size", size)
        .put("modifiedSeconds", modifiedSeconds)
        .put("modifiedNanoseconds", modifiedNanoseconds)
        .put("sidecarRole", sidecarRole)

    companion object {
        fun write(root: File, receipts: Collection<DistributionReceipt>) = atomicWrite(
            File(root, "receipts.json"), JSONArray(receipts.map(DistributionReceipt::json)).toString().toByteArray())

        fun read(root: File): List<DistributionReceipt> {
            val array = JSONArray(File(root, "receipts.json").readText())
            require(array.length() in 1..MAX_RELEASE_RESOURCES)
            return List(array.length()) { index ->
                val record = array.getJSONObject(index)
                val relative = record.getString("path")
                require(relative.split('/').all { component ->
                    component.matches(Regex("[A-Za-z0-9_.-]+")) && component != "." && component != ".."
                })
                val role = record.getLong("sidecarRole")
                DistributionReceipt(record.getString("id"), relative, record.getString("sha256"),
                    record.getLong("size"), record.getLong("modifiedSeconds"),
                    record.getLong("modifiedNanoseconds"), if (role == WUBI86_SIDECAR_ROLE) 0L else role)
            }
        }
    }
}
