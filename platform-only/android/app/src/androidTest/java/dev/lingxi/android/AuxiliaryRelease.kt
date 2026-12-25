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

/**
 * The QA base dictionary, read once per process: the full one takes over half of the app's heap, so tests
 * must not each hold a copy.
 */
internal val qaBase: ByteArray by lazy {
    val name = InstrumentationRegistry.getArguments().getString("qaDictionary")
    val files = InstrumentationRegistry.getInstrumentation().targetContext.filesDir
    val file = if (name == null) {
        checkNotNull(LingxiResources.store(files).read().dictionary).file
    } else {
        require(name.matches(Regex("[A-Za-z0-9_-]+\\.lx")))
        File(files, name)
    }
    file.readBytes()
}

/** A release with one auxiliary table, made up unless stated, over the app's own QA base dictionary. */
internal class AuxiliaryRelease(private val store: LingxiStore) {
    private val content = mutableMapOf<String, ByteArray>()

    /** Installs the release into [store], downloads the table and chooses it. */
    fun install(
        scheme: InputScheme = InputScheme.Quanpin, table: String = AUXILIARY_TABLE, metadataHash: String? = null,
    ): SettingsSnapshot {
        val bytes = table.toByteArray()
        val installer = installBase("codes", bytes, metadata(metadataHash ?: sha(bytes)))
        // A table whose description is invalid cannot be downloaded; put it where a download would have.
        if (metadataHash == null) installer.downloadOptional("codes", ::fetch)
        else File(store.read().dictionary!!.distributionRoot, "auxiliary/official/$AUXILIARY_VERSION/codes.tsv").apply {
            parentFile!!.mkdirs()
            writeText(table)
        }
        return store.update(scheme, null, auxiliaryEnabled = true, auxiliaryTableId = "codes")
    }

    /** Installs, downloads and chooses the built stroke table [table] with its own [metadata]. */
    fun installStrokes(table: File, metadata: File): SettingsSnapshot {
        installBase("builtin-strokes", table.readBytes(), metadata.readBytes())
            .downloadOptional("builtin-strokes", ::fetch)
        return store.update(
            InputScheme.Quanpin, null, auxiliaryEnabled = true, auxiliaryTableId = "builtin-strokes",
        )
    }

    private fun installBase(id: String, table: ByteArray, metadata: ByteArray) = DictionaryInstall(store).apply {
        installRelease(manifest(id, table, metadata), AUXILIARY_VERSION, emptySet(), ::fetch)
    }

    private fun fetch(url: String, read: (InputStream) -> Unit) {
        content.getValue(url.substringAfterLast('/')).inputStream().use(read)
    }

    private fun metadata(tableHash: String): ByteArray = JSONObject()
        .put("schema_version", 1).put("id", "codes").put("display_name", "测试码表")
        .put("format", "lingxi-aux-tsv-v1").put("word_rule", "first_last")
        .put("table_sha256", tableHash)
        .put("source_kind", "bundled").put("source_name", "test source")
        .put("redistribution", "bundled_audited").put("license_evidence", "test-only")
        .put("record_counts", JSONObject().put("read", 2).put("usable", 2).put("skipped", 0))
        .toString().toByteArray()

    private fun manifest(id: String, table: ByteArray, metadata: ByteArray): ByteArray {
        val resources = listOf(
            resource("official-base", "base", "base.lx", qaBase, "notice"),
            resource("notice", "license", "NOTICE.txt", "notice".toByteArray()),
            resource(id, "auxiliary", "$id.tsv", table, "$id-metadata", "notice"),
            resource("$id-metadata", "metadata", "$id.json", metadata, "notice"),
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

    private fun sha(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes)
        .joinToString("") { "%02x".format(it.toInt() and 0xff) }
}
