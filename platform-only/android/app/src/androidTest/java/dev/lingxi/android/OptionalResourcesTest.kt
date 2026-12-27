package dev.lingxi.android

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.nio.file.Files
import java.security.MessageDigest

@RunWith(AndroidJUnit4::class)
class OptionalResourcesTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private lateinit var root: File
    private lateinit var store: LingxiStore
    private lateinit var installer: DictionaryInstall
    private val downloads = mutableListOf<String>()
    private val content = mutableMapOf<String, ByteArray>()

    @Before fun setUp() {
        root = Files.createTempDirectory(instrumentation.targetContext.cacheDir.toPath(), "optional-").toFile()
        store = LingxiStore(root)
        installer = DictionaryInstall(store)
    }

    @After fun tearDown() {
        root.deleteRecursively()
    }

    @Test fun resourceScopeMatchesSharedCases() {
        val cases = JSONArray(instrumentation.context.assets.open("resource-scope/cases.json")
            .bufferedReader().use { it.readText() })
        assertEquals(7, cases.length())
        for (index in 0 until cases.length()) {
            val case = cases.getJSONObject(index)
            val name = case.getString("name")
            val manifest = case.getJSONObject("manifest")
            val resources = manifest.getJSONArray("resources")
            val scope = ResourceScope(
                strings(manifest.getJSONArray("default_resource_ids")),
                List(resources.length()) { resources.getJSONObject(it) }.map {
                    ScopeResource(it.getString("id"), it.getString("kind"), strings(it.getJSONArray("dependencies")))
                },
            )
            assertEquals(name, strings(case.getJSONArray("required")).toSet(), scope.required)
            assertEquals(name, strings(case.getJSONArray("optional")).toSet(), scope.optional)
            assertEquals(name, strings(case.getJSONArray("expected")).toSet(),
                scope.expected(strings(case.getJSONArray("wanted"))))
        }
    }

    @Test fun channelFileOffersTheReleaseThatCarriesCodeTables() {
        val channel = JSONObject(instrumentation.context.assets.open("synthetic-v3/channel.json")
            .bufferedReader().use { it.readText() })
        val release = installer.channelRelease(channel.toString().toByteArray())
        assertEquals("lx1-tables", release.getString("series"))
        assertEquals("2026.12.22.3", release.getString("release_id"))
        assertTrue(release.getString("manifest_url").endsWith("/2026.12.22.3/manifest.json"))

        channel.put("withdrawn_release_ids", JSONArray(listOf("2026.12.22.3")))
        val refused = runCatching { installer.channelRelease(channel.toString().toByteArray()) }.exceptionOrNull()
        assertEquals("暂时没有可用的词库版本，请稍后重试", refused?.message)
    }

    @Test fun firstInstallDownloadsOnlyRequiredAndOpensWithoutOptionalExtension() {
        val installed = install(FIRST)
        assertEquals(setOf("base.lx", "NOTICE.txt", "moqi.json", "NOTICE-moqi.txt"), downloads.toSet())
        assertEquals(setOf("official-base", "notice", "moqi-metadata", "moqi-notice"), receiptIds(installed))
        assertFalse(official(installed, "extensions", "extra.lx").exists())
        assertFalse(official(installed, "auxiliary", "moqi.tsv").exists())
        RustSession.open(installed, InputScheme.Quanpin).close()
        assertEquals(listOf(ResourceStatus.NotDownloaded, ResourceStatus.NotDownloaded),
            installer.optionalResources().map { it.status })
        assertFalse(wantedFile().exists())
    }

    @Test fun downloadRecordsFileReceiptAndWantedListWithoutRefetching() {
        val installed = install(FIRST)
        val configBefore = File(root, "config.json").readBytes()
        val revision = store.read().resourceRevision
        downloads.clear()
        download("moqi")
        download("extra")
        assertEquals(listOf("moqi.tsv", "extra.lx"), downloads)
        assertTrue(official(installed, "auxiliary", "moqi.tsv").isFile)
        assertTrue(official(installed, "extensions", "extra.lx").isFile)
        assertTrue(receiptIds(installed).containsAll(listOf("moqi", "extra")))
        assertEquals(setOf("moqi", "extra"), wantedIds())
        assertTrue(store.read().resourceRevision > revision)
        assertArrayEquals(configBefore, File(root, "config.json").readBytes())
        RustSession.open(installed, InputScheme.Quanpin).close()

        downloads.clear()
        wantedFile().writeText("""{"schema_version":1,"resource_ids":[]}""")
        download("moqi")
        assertEquals(emptyList<String>(), downloads)
        assertEquals(setOf("moqi"), wantedIds())
    }

    @Test fun failedDownloadKeepsReleaseUsableAndCanBeRetried() {
        val installed = install(FIRST)
        val receipts = File(installed.distributionRoot, "receipts.json").readBytes()
        val corrupt = runCatching {
            installer.downloadOptional("moqi") { _, read -> "wrong".byteInputStream().use(read) }
        }
        assertEquals("词库校验失败", corrupt.exceptionOrNull()?.message)
        val unwritable = runCatching {
            installer.downloadOptional("moqi") { url, _ -> throw IOException("write failed: ENOSPC $url") }
        }
        assertEquals("下载失败，请稍后重试", unwritable.exceptionOrNull()?.message)
        val offline = runCatching {
            installer.downloadOptional("moqi") { url, _ -> throw UnknownHostException(url) }
        }
        val message = offline.exceptionOrNull()?.message.orEmpty()
        assertEquals("下载失败，请检查网络后重试", message)
        assertTrue(message, message.any { it in '一'..'鿿' })
        assertFalse(message, message.contains("http") || message.contains('/') || message.contains("moqi"))
        assertFalse(official(installed, "auxiliary", "moqi.tsv").exists())
        assertArrayEquals(receipts, File(installed.distributionRoot, "receipts.json").readBytes())
        assertFalse(wantedFile().exists())
        RustSession.open(installed, InputScheme.Quanpin).close()

        download("moqi")
        // Not the length of the real table: a rewrite within one file-system clock tick keeps its time.
        official(installed, "auxiliary", "moqi.tsv").writeText("damaged table")
        assertEquals(ResourceStatus.Damaged, row("moqi").status)
        downloads.clear()
        download("moqi")
        assertEquals(listOf("moqi.tsv"), downloads)
        assertEquals(ResourceStatus.Installed, row("moqi").status)
    }

    @Test fun whatAKilledDownloadLeftBehindIsRemovedByTheNextOne() {
        fun leftBehind(directory: File, name: String) = File(directory, name).apply {
            assertTrue(parentFile!!.isDirectory || parentFile!!.mkdirs())
            writeText("half")
        }
        leftBehind(store.releaseDirectory(), "install-cut/base/download-1.tmp")
        val import = leftBehind(store.baseDirectory(), "install-1.tmp")
        val installed = install(FIRST)
        assertEquals(listOf(installed.distributionRoot!!.name), store.releaseDirectory().list()!!.toList())
        assertFalse(import.exists())

        val table = leftBehind(official(installed, "auxiliary", "moqi.tsv").parentFile!!, "download-2.tmp")
        download("moqi")
        assertFalse(table.exists())
        assertEquals(ResourceStatus.Installed, row("moqi").status)
    }

    @Test fun missingWantedListIsDerivedAndWrittenBeforeTheReleaseChanges() {
        install(FIRST)
        download("moqi")
        download("extra")
        assertTrue(wantedFile().delete())
        downloads.clear()
        val updated = install(SECOND)
        assertTrue(downloads.containsAll(listOf("moqi.tsv", "extra.lx")))
        assertEquals(setOf("moqi", "extra"), wantedIds())
        assertTrue(receiptIds(updated).containsAll(listOf("moqi", "extra")))
    }

    @Test fun unknownWantedSchemaIsNeverRewritten() {
        install(FIRST)
        download("moqi")
        val bytes = """{"schema_version":2,"resource_ids":["extra"]}""".toByteArray()
        wantedFile().writeBytes(bytes)
        assertEquals(ResourceStatus.Installed, row("moqi").status)
        downloads.clear()
        val reason = "已下载内容的清单来自更新版本的应用，请先更新应用"
        assertEquals(reason, runCatching { download("extra") }.exceptionOrNull()?.message)
        assertEquals(reason, runCatching { installer.removeOptional("moqi") { emptySet() } }.exceptionOrNull()?.message)
        assertEquals(emptyList<String>(), downloads)
        assertArrayEquals(bytes, wantedFile().readBytes())
        val updated = install(SECOND)
        assertTrue("moqi" in receiptIds(updated))
        assertFalse("extra" in receiptIds(updated))
        assertArrayEquals(bytes, wantedFile().readBytes())
    }

    @Test fun removalRefusesTablesInUseAndKeepsSharedDependencies() {
        val installed = install(FIRST)
        download("moqi")
        download("extra")
        val refused = runCatching { installer.removeOptional("moqi") { setOf("moqi") } }
        assertTrue(refused.exceptionOrNull()?.message.orEmpty().contains("停用"))
        assertTrue(official(installed, "auxiliary", "moqi.tsv").isFile)

        installer.removeOptional("moqi") { emptySet() }
        assertFalse(official(installed, "auxiliary", "moqi.tsv").exists())
        assertFalse("moqi" in receiptIds(installed))
        assertTrue(receiptIds(installed).containsAll(listOf("moqi-metadata", "moqi-notice", "notice")))
        assertEquals(setOf("extra"), wantedIds())

        assertTrue(official(installed, "extensions", "extra.lx").delete())
        assertEquals(ResourceStatus.Damaged, row("extra").status)
        assertTrue(row("extra").removable)
        installer.removeOptional("extra") { emptySet() }
        assertEquals(emptySet<String>(), wantedIds())
        assertFalse(row("extra").removable)
        RustSession.open(installed, InputScheme.Quanpin).close()
    }

    @Test fun updateThatDropsWantedResourceNeedsConfirmation() {
        val installed = install(FIRST)
        download("moqi")
        download("extra")
        val wanted = wantedFile().readBytes()
        downloads.clear()

        val refused = runCatching { install(WITHOUT_OPTIONALS) }.exceptionOrNull()
        assertTrue(refused is DroppedResourcesException)
        refused as DroppedResourcesException
        assertEquals(setOf("moqi", "extra"), refused.resources.map { it.id }.toSet())
        assertEquals("墨奇辅助码", refused.resources.single { it.id == "moqi" }.name)
        assertTrue(refused.message.orEmpty().contains("墨奇辅助码"))
        assertTrue(runCatching { install(WITHOUT_OPTIONALS, setOf("moqi")) }.exceptionOrNull()
            is DroppedResourcesException)
        assertEquals(emptyList<String>(), downloads)
        assertEquals(installed, store.read().dictionary)
        assertArrayEquals(wanted, wantedFile().readBytes())

        val updated = install(WITHOUT_OPTIONALS, setOf("moqi", "extra"))
        assertEquals(WITHOUT_OPTIONALS.id, updated.version)
    }

    @Test fun legacyAssetsTableIsRecognizedInPlace() {
        val installed = install(FIRST)
        download("moqi")
        val release = checkNotNull(installed.distributionRoot)
        val current = official(installed, "auxiliary", "moqi.tsv")
        val legacy = official(installed, "assets", "moqi.tsv")
        assertTrue(legacy.parentFile!!.mkdirs() || legacy.parentFile!!.isDirectory)
        assertTrue(current.renameTo(legacy))
        val receipts = File(release, "receipts.json")
        receipts.writeText(receipts.readText().replace(
            "auxiliary\\/official", "assets\\/official").replace("auxiliary/official", "assets/official"))
        assertEquals(ResourceStatus.Installed, row("moqi").status)
        downloads.clear()
        download("moqi")
        assertEquals(emptyList<String>(), downloads)
        assertTrue(legacy.isFile)
        assertFalse(current.exists())
        installer.removeOptional("moqi") { emptySet() }
        assertFalse(legacy.exists())
    }

    @Test fun rowsDescribeTablesAndRejectBadMetadata() {
        install(FIRST)
        val moqi = row("moqi")
        assertEquals("auxiliary", moqi.kind)
        assertEquals("墨奇辅助码", moqi.name)
        assertEquals(1L, moqi.recordCount)
        assertEquals("test source", moqi.source)
        assertEquals("first_last", moqi.wordRule)
        assertEquals(content.getValue("moqi.tsv").size.toLong(), moqi.downloadBytes)
        assertFalse(moqi.removable)
        assertEquals(null, moqi.unavailableReason)

        install(BAD_METADATA)
        val bad = row("moqi")
        assertTrue(bad.unavailableReason.orEmpty().isNotEmpty())
        assertEquals(null, row("extra").unavailableReason)
        downloads.clear()
        assertTrue(runCatching { download("moqi") }.isFailure)
        assertEquals(emptyList<String>(), downloads)
        download("extra")
    }

    @Test fun wubiTableNeverAffectsTheKeyboard() {
        val installed = install(WITH_WUBI)
        download("wubi")
        assertEquals(0L, receipt(installed, "wubi").sidecarRole)
        // An earlier build recorded the table as a sidecar.
        editReceipt(installed, "wubi") { it.put("sidecarRole", 6) }
        val receiptsFile = File(installed.distributionRoot, "receipts.json")
        val legacy = receiptsFile.readBytes()
        val table = official(installed, "wubi86", "wubi.lx")

        assertTrue(table.setLastModified(table.lastModified() - 60_000))
        RustSession.open(installed, InputScheme.Quanpin).close()
        table.writeText("damaged")
        RustSession.open(installed, InputScheme.Quanpin).close()
        assertTrue(table.delete())
        RustSession.open(installed, InputScheme.Quanpin).close()
        assertArrayEquals(legacy, receiptsFile.readBytes())
    }

    @Test fun coreReceivesTheExcludedExtensions() {
        val installed = install(FOUR_EXTENSIONS)
        val excluded = listOf("extra", "extra2", "extra3", "extra4")
            .map { it to official(installed, "extensions", "$it.lx").absolutePath }
        NativeIme.destroy(openExcluding(installed, excluded))

        val (id, path) = excluded.first()
        listOf(
            excluded.drop(1) + (id to "$path.other"),
            excluded + ("unknown" to path),
        ).forEach {
            assertTrue(runCatching { openExcluding(installed, it) }.exceptionOrNull() is NativeImeException)
        }
        val tooMany = runCatching { openExcluding(installed, List(65) { id to path }) }.exceptionOrNull()
        assertTrue(tooMany is NativeImeException)
        assertTrue(tooMany?.message.orEmpty().contains("Invalid excluded extensions"))
    }

    @Test fun staleReceiptShowsDamagedAndIsRewrittenWithoutDownloading() {
        val installed = install(FIRST)
        download("moqi")
        download("extra")
        val stale = listOf<Pair<String, Any>>("size" to 1, "sha256" to "0".repeat(64), "modifiedSeconds" to 1)
        for ((field, value) in stale) {
            editReceipt(installed, "extra") { it.put(field, value) }
            assertEquals(field, ResourceStatus.Damaged, row("extra").status)
            RustSession.open(installed, InputScheme.Quanpin).close()
            downloads.clear()
            download("extra")
            assertEquals(field, emptyList<String>(), downloads)
            assertEquals(field, ResourceStatus.Installed, row("extra").status)
        }

        editReceipt(installed, "moqi") { it.put("modifiedSeconds", 1) }
        assertTrue(wantedFile().delete())
        install(SECOND)
        assertEquals(setOf("moqi", "extra"), wantedIds())
    }

    @Test fun unreadableReceiptsKeepOptionalResourcesAcrossAnUpdate() {
        val installed = install(FIRST)
        download("moqi")
        download("extra")
        assertTrue(wantedFile().delete())
        val receiptsFile = File(installed.distributionRoot, "receipts.json")
        receiptsFile.writeText("{broken")

        assertEquals(ResourceStatus.Damaged, row("moqi").status)
        assertTrue(runCatching { download("moqi") }.isFailure)
        assertTrue(runCatching { installer.removeOptional("moqi") { emptySet() } }.isFailure)
        assertEquals("{broken", receiptsFile.readText())
        val refused = runCatching { install(WITHOUT_OPTIONALS) }.exceptionOrNull()
        assertTrue(refused is DroppedResourcesException)

        downloads.clear()
        val updated = install(SECOND)
        assertTrue(downloads.containsAll(listOf("moqi.tsv", "extra.lx")))
        assertEquals(setOf("moqi", "extra"), wantedIds())
        RustSession.open(updated, InputScheme.Quanpin).close()
    }

    @Test fun settingsCannotChangeWhileARemovalIsUnderWay() {
        install(FIRST)
        download("moqi")
        val update = Thread { store.update(null, null, auxiliaryEnabled = true, auxiliaryTableId = "moqi") }
        var updateWaited = false
        var readWaited = true
        installer.removeOptional("moqi") {
            val inUse = store.read().resourcesInUse()
            update.start()
            update.join(500)
            updateWaited = update.isAlive
            val read = Thread { store.read() }.apply { start() }
            read.join(1_000)
            readWaited = read.isAlive
            inUse
        }
        update.join(5_000)

        assertTrue("A change got in between the check and the removal", updateWaited)
        assertFalse("Reading must not wait for the removal", readWaited)
        assertTrue(store.read().auxiliaryEnabled)
    }

    @Test fun installingTheBaseDictionaryForgetsWhatTheKeyboardReported() {
        store.auxiliaryProblem = "辅助码表内容无法读取"
        install(FIRST)
        assertEquals(null, store.auxiliaryProblem)
    }

    @Test fun unreadableManifestOrReceiptsCountAsDamagedRecords() {
        assertFalse(installer.releaseRecordsDamaged())
        for (name in listOf("manifest.json", "receipts.json")) {
            val installed = install(FIRST)
            assertFalse(installer.releaseRecordsDamaged())
            File(installed.distributionRoot, name).writeText("{broken")
            assertTrue(name, installer.releaseRecordsDamaged())
        }
    }

    @Test fun damagedRecordsAskForTheBaseDictionaryAgainAndRecover() {
        val installed = install(FIRST)
        download("moqi")
        File(installed.distributionRoot, "receipts.json").writeText("{broken")
        val expected = "词库记录已损坏，请重新下载基础词库"

        for (id in listOf("moqi", "extra")) {
            assertEquals(expected, row(id).unavailableReason)
            assertFalse(row(id).removable)
            assertEquals(expected, runCatching { download(id) }.exceptionOrNull()?.message)
        }
        assertEquals(expected,
            runCatching { installer.removeOptional("moqi") { emptySet() } }.exceptionOrNull()?.message)

        install(FIRST)
        assertEquals(null, row("moqi").unavailableReason)
        assertEquals(ResourceStatus.Installed, row("moqi").status)
        assertTrue(row("moqi").removable)
        download("extra")
        assertEquals(ResourceStatus.Installed, row("extra").status)
    }

    @Test fun tableNoticeReadsTheVerifiedInstalledFilesOnly() {
        fun failure(id: String) = runCatching { installer.tableNotice(id) }.exceptionOrNull()?.message
        assertEquals("请先下载基础词库", failure("moqi"))
        val installed = install(FIRST)
        downloads.clear()

        // Readable before the table itself is downloaded.
        assertEquals("来源：test source\n授权依据：test-only\n\nmoqi", installer.tableNotice("moqi"))
        assertEquals("当前词库版本不提供该内容", failure("absent"))
        official(installed, "assets", "NOTICE-moqi.txt").writeText("oops")
        assertEquals("许可证文件缺失或已损坏，请重新下载基础词库", failure("moqi"))
        assertTrue(official(installed, "assets", "NOTICE-moqi.txt").delete())
        assertEquals("许可证文件缺失或已损坏，请重新下载基础词库", failure("moqi"))
        assertEquals(emptyList<String>(), downloads)
    }

    @Test fun halfFinishedDownloadsAreCompletedWithoutRefetching() {
        val installed = install(FIRST)
        val receiptsFile = File(installed.distributionRoot, "receipts.json")
        val before = receiptsFile.readBytes()
        download("extra")

        // The file is written, the receipts and the wanted list are not.
        receiptsFile.writeBytes(before)
        assertTrue(wantedFile().delete())
        RustSession.open(installed, InputScheme.Quanpin).close()
        assertEquals(ResourceStatus.Damaged, row("extra").status)
        downloads.clear()
        download("extra")
        assertEquals(emptyList<String>(), downloads)
        assertEquals(ResourceStatus.Installed, row("extra").status)
        assertEquals(setOf("extra"), wantedIds())

        // The receipts are written, the wanted list is not.
        wantedFile().writeText("""{"schema_version":1,"resource_ids":[]}""")
        RustSession.open(installed, InputScheme.Quanpin).close()
        download("extra")
        assertEquals(emptyList<String>(), downloads)
        assertEquals(setOf("extra"), wantedIds())
    }

    @Test fun corruptWantedListFallsBackToInstalledResources() {
        install(FIRST)
        download("moqi")
        wantedFile().writeText("{not json")
        assertEquals(ResourceStatus.Installed, row("moqi").status)
        download("extra")
        assertEquals(setOf("moqi", "extra"), wantedIds())
    }

    @Test fun sharedOptionalDependencyStaysUntilItsLastUserIsRemoved() {
        val installed = install(SHARED_DEPENDENCY)
        download("moqi")
        download("extra")
        val shared = official(installed, "extensions", "shared.lx")

        installer.removeOptional("moqi") { emptySet() }
        assertTrue(shared.isFile)
        assertTrue("shared" in receiptIds(installed))
        installer.removeOptional("extra") { emptySet() }
        assertFalse(shared.exists())
        assertFalse("shared" in receiptIds(installed))
        RustSession.open(installed, InputScheme.Quanpin).close()
    }

    @Test fun offlineUpdateIsReportedAsANetworkProblem() {
        val installed = install(FIRST)
        fun update(failure: (String) -> Exception) = runCatching {
            installer.installRelease(manifest(SECOND), SECOND.id, emptySet()) { url, _ -> throw failure(url) }
        }.exceptionOrNull()?.message
        assertEquals("下载失败，请检查网络后重试", update { SocketTimeoutException(it) })
        assertEquals("词库安装失败，请稍后重试", update { IOException("write failed: ENOSPC $it") })
        assertEquals(installed, store.read().dictionary)
    }

    private data class Release(
        val id: String,
        val optionals: Boolean = true,
        val badMetadata: Boolean = false,
        val wubi: Boolean = false,
        val sharedDependency: Boolean = false,
        val moreExtensions: Boolean = false,
    )

    private fun install(release: Release, confirmed: Set<String> = emptySet()): InstalledDictionary =
        installer.installRelease(manifest(release), release.id, confirmed, ::open)

    private fun download(id: String) = installer.downloadOptional(id, ::open)

    private fun open(url: String, read: (InputStream) -> Unit) {
        val name = url.substringAfterLast('/')
        downloads.add(name)
        content.getValue(name).inputStream().use(read)
    }

    private fun manifest(release: Release): ByteArray {
        val dictionary = qaBase
        val table = "中\tab\n".toByteArray()
        val metadata = JSONObject()
            .put("schema_version", 1).put("id", "moqi").put("display_name", "墨奇辅助码")
            .put("format", "lingxi-aux-tsv-v1").put("word_rule", "first_last")
            .put("table_sha256", if (release.badMetadata) "0".repeat(64) else sha(table))
            .put("source_kind", "bundled").put("source_name", "test source")
            .put("redistribution", "bundled_audited").put("license_evidence", "test-only")
            .put("record_counts", JSONObject().put("read", 1).put("usable", 1).put("skipped", 0))
            .toString().toByteArray()
        val resources = mutableListOf(
            resource(release, "official-base", "base", "base.lx", dictionary, "notice"),
            resource(release, "notice", "license", "NOTICE.txt", "notice".toByteArray()),
        )
        if (release.optionals) {
            val shared = if (release.sharedDependency) arrayOf("shared") else emptyArray()
            resources += resource(release, "extra", "extension", "extra.lx", dictionary, "notice", *shared)
            resources += resource(release, "moqi", "auxiliary", "moqi.tsv", table,
                "moqi-metadata", "moqi-notice", *shared)
            resources += resource(release, "moqi-metadata", "metadata", "moqi.json", metadata, "moqi-notice")
            resources += resource(release, "moqi-notice", "license", "NOTICE-moqi.txt", "moqi".toByteArray())
        }
        if (release.sharedDependency) {
            resources += resource(release, "shared", "extension", "shared.lx", dictionary, "notice")
        }
        if (release.moreExtensions) {
            for (id in listOf("extra2", "extra3", "extra4")) {
                resources += resource(release, id, "extension", "$id.lx", dictionary, "notice")
            }
        }
        val capabilities = JSONObject().put("lx", 1)
        if (release.wubi) {
            resources += resource(release, "wubi", "wubi86", "wubi.lx", "wubi table".toByteArray(), "notice")
            capabilities.put("wubi86", 1)
        }
        return JSONObject()
            .put("schema_version", 1).put("release_id", release.id)
            .put("capabilities", capabilities)
            .put("default_resource_ids", JSONArray(listOf("official-base")))
            .put("resources", JSONArray(resources))
            .toString().toByteArray()
    }

    private fun resource(
        release: Release, id: String, kind: String, filename: String, bytes: ByteArray, vararg dependencies: String,
    ): JSONObject {
        content[filename] = bytes
        return JSONObject()
            .put("id", id).put("version", release.id).put("kind", kind).put("filename", filename)
            .put("format_version", 1).put("byte_length", bytes.size).put("license", "test-only")
            .put("sha256", sha(bytes)).put("url", "https://example.org/$filename")
            .put("dependencies", JSONArray(dependencies.toList()))
    }

    private fun sha(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes)
        .joinToString("") { "%02x".format(it.toInt() and 0xff) }

    private fun strings(array: JSONArray) = List(array.length(), array::getString)

    private fun row(id: String) = installer.optionalResources().single { it.id == id }

    private fun official(dictionary: InstalledDictionary, category: String, filename: String) =
        File(dictionary.distributionRoot, "$category/official/${dictionary.version}/$filename")

    private fun receiptIds(dictionary: InstalledDictionary) =
        DistributionReceipt.read(checkNotNull(dictionary.distributionRoot)).map { it.id }.toSet()

    private fun receipt(dictionary: InstalledDictionary, id: String) =
        DistributionReceipt.read(checkNotNull(dictionary.distributionRoot)).single { it.id == id }

    private fun editReceipt(dictionary: InstalledDictionary, id: String, edit: (JSONObject) -> Unit) {
        val file = File(dictionary.distributionRoot, "receipts.json")
        val records = JSONArray(file.readText())
        edit(List(records.length(), records::getJSONObject).single { it.getString("id") == id })
        file.writeText(records.toString())
    }

    /** Calls the core the way [RustSession.open] does, but with the given excluded extensions. */
    private fun openExcluding(dictionary: InstalledDictionary, excluded: List<Pair<String, String>>): Long {
        val releaseRoot = checkNotNull(dictionary.distributionRoot)
        val receipts = DistributionReceipt.read(releaseRoot)
        fun utf8(value: String) = value.toByteArray(Charsets.UTF_8)
        return NativeIme.createDistribution(
            utf8(dictionary.file.absolutePath), utf8(releaseRoot.absolutePath),
            File(releaseRoot, "manifest.json").readBytes(), utf8(dictionary.version),
            InputScheme.Quanpin.abiValue, null,
            receipts.flatMap { listOf(utf8(it.id), utf8(it.relativePath), utf8(it.sha256), byteArrayOf()) }
                .toTypedArray(),
            receipts.flatMap { listOf(it.size, it.modifiedSeconds, it.modifiedNanoseconds, it.sidecarRole) }
                .toLongArray(),
            excluded.flatMap { listOf(utf8(it.first), utf8(it.second)) }.toTypedArray(),
        )
    }

    private fun wantedFile() = File(root, "dict/optional-resources.json")

    private fun wantedIds() = strings(JSONObject(wantedFile().readText()).getJSONArray("resource_ids")).toSet()

    private companion object {
        val FIRST = Release("2026.12.22.1")
        val SECOND = Release("2026.12.23.1")
        val WITHOUT_OPTIONALS = Release("2026.12.24.1", optionals = false)
        val BAD_METADATA = Release("2026.12.25.1", badMetadata = true)
        val WITH_WUBI = Release("2026.12.26.1", wubi = true)
        val SHARED_DEPENDENCY = Release("2026.12.27.1", sharedDependency = true)
        val FOUR_EXTENSIONS = Release("2026.12.28.1", moreExtensions = true)
    }
}
