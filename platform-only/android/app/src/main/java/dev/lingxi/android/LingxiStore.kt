package dev.lingxi.android

import android.system.Os
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import java.util.concurrent.CopyOnWriteArraySet

internal data class InstalledDictionary(val file: File, val version: String, val distributionRoot: File? = null)
internal data class SettingsSnapshot(
    val scheme: InputScheme,
    val learningEnabled: Boolean,
    val dictionary: InstalledDictionary?,
    val doubleSpace: Boolean = true,
    val autoCap: Boolean = true,
)

internal class LingxiStore(private val root: File) {
    private val config = File(root, "config.json")
    private val listeners = CopyOnWriteArraySet<() -> Unit>()
    @Volatile private var cached: SettingsSnapshot? = null

    fun addListener(listener: () -> Unit) { listeners.add(listener) }
    fun removeListener(listener: () -> Unit) { listeners.remove(listener) }

    fun read(): SettingsSnapshot = cached ?: synchronized(this) {
        cached ?: snapshot(readConfig()).also { cached = it }
    }

    @Synchronized
    fun update(scheme: InputScheme?, learning: Boolean?, doubleSpace: Boolean? = null, autoCap: Boolean? = null): SettingsSnapshot = change { json ->
        if (scheme != null) {
            json.put("inputMethod", if (scheme.abiValue in 1..7) "shuangpin" else "quanpin")
            json.put("keyboardLayout", if (scheme == InputScheme.NineKey) "nineKey" else "qwerty26")
            if (scheme.abiValue in 1..7) json.put("shuangpinScheme", scheme.name.lowercase())
        }
        if (doubleSpace != null) json.put("androidDoubleSpace", doubleSpace)
        if (autoCap != null) json.put("androidAutoCap", autoCap)
        if (learning != null) json.put("androidLearningEnabled", learning)
    }

    @Synchronized
    fun activate(dictionary: InstalledDictionary): SettingsSnapshot = change { json ->
        json.put("androidBaseDictionary", JSONObject()
            .put("file", dictionary.distributionRoot?.let { dictionary.file.relativeTo(it).invariantSeparatorsPath }
                ?: dictionary.file.name)
            .put("distributionRoot", dictionary.distributionRoot?.name)
            .put("version", dictionary.version))
    }

    internal fun baseDirectory(): File = File(root, "dict/base")
    internal fun releaseDirectory(): File = File(root, "dict/releases")
    internal fun learningDirectory(): File = File(root, "learning")

    private fun readConfig(): JSONObject = try {
        JSONObject(config.readText(Charsets.UTF_8))
    } catch (error: FileNotFoundException) {
        if (config.exists()) throw error
        JSONObject()
    }

    private fun change(transform: (JSONObject) -> Unit): SettingsSnapshot {
        val json = readConfig()
        transform(json)
        val result = snapshot(json)
        val staged = File.createTempFile("config-", ".tmp", root)
        try {
            staged.outputStream().use { output ->
                output.write(json.toString(2).toByteArray(Charsets.UTF_8))
                output.fd.sync()
            }
            Os.rename(staged.absolutePath, config.absolutePath)
        } finally {
            staged.delete()
        }
        cached = result
        listeners.forEach { it() }
        return result
    }

    private fun snapshot(json: JSONObject): SettingsSnapshot {
        val scheme = when {
            json.optString("inputMethod") == "shuangpin" -> InputScheme.entries
                .firstOrNull { it.abiValue in 1..7 && it.name.equals(json.optString("shuangpinScheme"), true) }
                ?: InputScheme.Xiaohe
            json.optString("keyboardLayout") == "nineKey" -> InputScheme.NineKey
            else -> InputScheme.Quanpin
        }
        val record = json.optJSONObject("androidBaseDictionary")
        val fileName = record?.optString("file").orEmpty()
        val releaseFolder = record?.optString("distributionRoot").orEmpty()
        val version = record?.optString("version").orEmpty()
        val dictionary = when {
            releaseFolder.matches(Regex("release-[0-9a-f]{32}")) &&
                version.matches(Regex("[0-9]+(?:\\.[0-9]+){2,3}")) &&
                fileName.matches(Regex("base/official/${Regex.escape(version)}/[A-Za-z0-9_.-]+\\.lx")) -> {
                val release = File(releaseDirectory(), releaseFolder)
                InstalledDictionary(File(release, fileName), version, release)
            }
            fileName.matches(Regex("[0-9a-f]{64}\\.lx")) -> InstalledDictionary(File(baseDirectory(), fileName), version)
            else -> null
        }
        return SettingsSnapshot(scheme, json.optBoolean("androidLearningEnabled", false), dictionary,
            json.optBoolean("androidDoubleSpace", true), json.optBoolean("androidAutoCap", true))
    }
}

internal object LingxiResources {
    private var instance: LingxiStore? = null

    @Synchronized
    fun store(filesDir: File): LingxiStore = instance ?: LingxiStore(filesDir).also { instance = it }
}
