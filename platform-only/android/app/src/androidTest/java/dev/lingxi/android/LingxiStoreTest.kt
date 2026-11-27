package dev.lingxi.android

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest

@RunWith(AndroidJUnit4::class)
class LingxiStoreTest {
    @Test fun unknownConfigKeysRoundTrip() = inDirectory { root ->
        val config = File(root, "config.json")
        config.writeText("""{"unrelated":{"value":7}}""")
        val store = LingxiStore(root)
        assertFalse(store.read().learningEnabled)
        assertEquals(InputScheme.NineKey, store.update(InputScheme.NineKey, true).scheme)
        assertTrue(LingxiStore(root).read().learningEnabled)
        assertEquals(7, JSONObject(config.readText()).getJSONObject("unrelated").getInt("value"))
    }

    @Test fun unreadableConfigCannotPublishNewSnapshot() = inDirectory { root ->
        val config = File(root, "config.json")
        val store = LingxiStore(root)
        val previous = store.update(InputScheme.Xiaohe, false)
        config.writeText("{")
        assertTrue(runCatching { store.update(InputScheme.NineKey, true) }.isFailure)
        assertEquals(previous, store.read())
        assertEquals("{", config.readText())
    }

    @Test fun releaseIsValidatedBeforeActivationAndSurvivesReopen() = inDirectory { root ->
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val dictionaryName = InstrumentationRegistry.getArguments().getString("qaDictionary")
        val base = if (dictionaryName == null) {
            checkNotNull(LingxiResources.store(instrumentation.targetContext.filesDir).read().dictionary).file
        } else {
            require(dictionaryName.matches(Regex("[A-Za-z0-9_-]+\\.lx")))
            File(instrumentation.targetContext.filesDir, dictionaryName)
        }
        val notice = File(root, "NOTICE.txt").apply { writeText("Lingxi Android test-only fixture\n") }
        val release = "2026.11.27.1"
        val manifest = JSONObject()
            .put("schema_version", 1)
            .put("release_id", release)
            .put("capabilities", JSONObject().put("lx", 1))
            .put("default_resource_ids", JSONArray(listOf("official-base")))
            .put("resources", JSONArray(listOf(
                releaseResource(release, base, "official-base", "base", "base.lx", listOf("notice")),
                releaseResource(release, notice, "notice", "license", "NOTICE.txt", emptyList()),
            )))
            .toString().toByteArray()
        val store = LingxiStore(root)
        val installer = DictionaryInstall(store)
        val installed = installer.installRelease(manifest, release) { url, read ->
            (if (url.endsWith("/base.lx")) base else notice).inputStream().use(read)
        }
        assertEquals(installed, LingxiStore(root).read().dictionary)
        RustSession.open(installed, InputScheme.NineKey).close()

        val failure = runCatching {
            installer.installRelease(manifest, release) { url, read ->
                if (url.endsWith("/base.lx")) base.inputStream().use(read)
                else "mismatched notice".byteInputStream().use(read)
            }
        }
        assertTrue(failure.isFailure)
        assertEquals(installed, store.read().dictionary)
    }

    private fun releaseResource(
        release: String, file: File, id: String, kind: String, filename: String, dependencies: List<String>,
    ): JSONObject {
        val sha = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val size = input.read(buffer)
                if (size == -1) break
                sha.update(buffer, 0, size)
            }
        }
        return JSONObject()
            .put("id", id).put("version", release).put("kind", kind).put("filename", filename)
            .put("format_version", 1).put("byte_length", file.length()).put("license", "test-only")
            .put("sha256", sha.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) })
            .put("url", "https://example.org/$filename").put("dependencies", JSONArray(dependencies))
    }

    private fun inDirectory(action: (File) -> Unit) {
        val cache = InstrumentationRegistry.getInstrumentation().targetContext.cacheDir
        val directory = Files.createTempDirectory(cache.toPath(), "settings-").toFile()
        try {
            action(directory)
        } finally {
            directory.deleteRecursively()
        }
    }
}
