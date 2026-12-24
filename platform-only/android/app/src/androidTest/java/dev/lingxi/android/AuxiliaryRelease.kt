package dev.lingxi.android

import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.InputStream
import java.security.MessageDigest

/** Made up for the tests: two characters of one syllable with different codes. */
internal const val AUXILIARY_TABLE = "中\tqv\n种\twx\n"
internal const val AUXILIARY_VERSION = "2026.12.22.1"

/** A release with one made-up auxiliary table over the app's own QA base dictionary. */
internal class AuxiliaryRelease(private val store: LingxiStore) {
    private val content = mutableMapOf<String, ByteArray>()

    /** Installs the release into [store], downloads the table and chooses it. */
    fun install(
        scheme: InputScheme = InputScheme.Quanpin, table: String = AUXILIARY_TABLE, metadataHash: String? = null,
    ): SettingsSnapshot {
        val installer = DictionaryInstall(store)
        installer.installRelease(manifest(table.toByteArray(), metadataHash), AUXILIARY_VERSION, emptySet(), ::fetch)
        // A table whose description is invalid cannot be downloaded; put it where a download would have.
        if (metadataHash == null) installer.downloadOptional("codes", ::fetch)
        else File(store.read().dictionary!!.distributionRoot, "auxiliary/official/$AUXILIARY_VERSION/codes.tsv").apply {
            parentFile!!.mkdirs()
            writeText(table)
        }
        return store.update(scheme, null, auxiliaryEnabled = true, auxiliaryTableId = "codes")
    }

    private fun fetch(url: String, read: (InputStream) -> Unit) {
        content.getValue(url.substringAfterLast('/')).inputStream().use(read)
    }

    private fun manifest(table: ByteArray, metadataHash: String?): ByteArray {
        val metadata = JSONObject()
            .put("schema_version", 1).put("id", "codes").put("display_name", "测试码表")
            .put("format", "lingxi-aux-tsv-v1").put("word_rule", "first_last")
            .put("table_sha256", metadataHash ?: sha(table))
            .put("source_kind", "bundled").put("source_name", "test source")
            .put("redistribution", "bundled_audited").put("license_evidence", "test-only")
            .put("record_counts", JSONObject().put("read", 2).put("usable", 2).put("skipped", 0))
            .toString().toByteArray()
        val resources = listOf(
            resource("official-base", "base", "base.lx", base(), "notice"),
            resource("notice", "license", "NOTICE.txt", "notice".toByteArray()),
            resource("codes", "auxiliary", "codes.tsv", table, "codes-metadata", "notice"),
            resource("codes-metadata", "metadata", "codes.json", metadata, "notice"),
        )
        return JSONObject()
            .put("schema_version", 1).put("release_id", AUXILIARY_VERSION)
            .put("capabilities", JSONObject().put("lx", 1))
            .put("default_resource_ids", JSONArray(listOf("official-base")))
            .put("resources", JSONArray(resources))
            .toString().toByteArray()
    }

    private fun resource(
        id: String, kind: String, filename: String, bytes: ByteArray, vararg dependencies: String,
    ): JSONObject {
        content[filename] = bytes
        return JSONObject()
            .put("id", id).put("version", AUXILIARY_VERSION).put("kind", kind).put("filename", filename)
            .put("format_version", 1).put("byte_length", bytes.size).put("license", "test-only")
            .put("sha256", sha(bytes)).put("url", "https://example.org/$filename")
            .put("dependencies", JSONArray(dependencies.toList()))
    }

    private fun base(): ByteArray {
        val name = InstrumentationRegistry.getArguments().getString("qaDictionary")
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val file = if (name == null) {
            checkNotNull(LingxiResources.store(context.filesDir).read().dictionary).file
        } else {
            require(name.matches(Regex("[A-Za-z0-9_-]+\\.lx")))
            File(context.filesDir, name)
        }
        return file.readBytes()
    }

    private fun sha(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes)
        .joinToString("") { "%02x".format(it.toInt() and 0xff) }
}
