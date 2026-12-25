package dev.lingxi.android

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** Auxiliary codes against the real core. The table and its codes are made up unless a test says otherwise. */
@RunWith(AndroidJUnit4::class)
class AuxiliaryCodeTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private lateinit var root: File
    private lateinit var store: LingxiStore
    private val sessions = mutableListOf<RustSession>()

    @Before fun setUp() {
        root = Files.createTempDirectory(instrumentation.targetContext.cacheDir.toPath(), "auxiliary-").toFile()
        store = LingxiStore(root)
    }

    @After fun tearDown() {
        sessions.forEach(RustSession::close)
        root.deleteRecursively()
    }

    @Test fun codeFiltersCandidatesAndBackspaceRemovesItBeforeThePinyin() {
        val session = open(install())
        assertFalse(type(session, "zh").acceptsTrigger)
        val pinyin = type(session, "ong")
        assertTrue(pinyin.acceptsTrigger)
        assertTrue(pinyin.auxiliaryAvailable)
        assertFalse(pinyin.auxiliaryActive)
        assertTrue(pinyin.candidates.toList().containsAll(listOf("中", "种")))

        val entered = type(session, ";")
        assertTrue(entered.auxiliaryActive)
        assertEquals("", entered.auxiliaryCode)
        assertArrayEquals(pinyin.candidates, entered.candidates)

        val filtered = type(session, "q")
        assertEquals("q", filtered.auxiliaryCode)
        assertEquals("zhong", filtered.rawInput)
        assertEquals("zhong;q", filtered.composingEcho())
        assertArrayEquals(arrayOf("中"), filtered.candidates)

        val repeated = type(session, ";")
        assertEquals("q", repeated.auxiliaryCode)

        val empty = session.process(InputEvent(EventKind.Backspace))
        assertTrue(empty.auxiliaryActive)
        assertEquals("zhong;", empty.composingEcho())
        val left = session.process(InputEvent(EventKind.Backspace))
        assertFalse(left.auxiliaryActive)
        assertEquals("zhong", left.rawInput)
        assertArrayEquals(pinyin.candidates, left.candidates)
    }

    @Test fun selectingAFilteredCandidateCommitsOnlyItsText() {
        val session = open(install())
        type(session, "zhong;w")
        val committed = session.process(InputEvent(EventKind.Space))
        assertEquals("种", committed.commit)
        assertFalse(committed.active)
        assertFalse(committed.auxiliaryActive)
        assertEquals("", committed.auxiliaryCode)
    }

    /**
     * Runs only with `-e qaStrokes aux-strokes.tsv`, a built table in the app's files directory with
     * aux-strokes-metadata.json beside it, and needs a real base dictionary in `qaDictionary`.
     */
    @Test fun theBuiltStrokeTableTellsHomophonesApart() {
        val name = InstrumentationRegistry.getArguments().getString("qaStrokes")
        assumeTrue("qaStrokes is not set", name != null)
        val table = File(instrumentation.targetContext.filesDir, name!!)
        val session = open(AuxiliaryRelease(store).installStrokes(table, table.resolveSibling("aux-strokes-metadata.json")))
        assertNull(store.auxiliaryProblem)
        val firstPage = type(session, "shi").candidates.toList()
        assertTrue("$firstPage", "是" in firstPage)
        for ((code, wanted, other) in listOf(Triple("szhhn", "是", "事"), Triple("hszhs", "事", "是"))) {
            session.process(InputEvent(EventKind.Reset))
            val filtered = type(session, "shi;$code")
            assertEquals(wanted, filtered.candidates.first())
            assertFalse(filtered.candidates.contains(other))
            assertEquals(wanted, session.process(InputEvent(EventKind.Space)).commit)
        }
    }

    @Test fun aCodeWithoutCandidatesNeverBlocksOrReachesTheText() {
        val session = open(install())
        val none = type(session, "zhong;yy")
        assertArrayEquals(emptyArray<String>(), none.candidates)
        val ignored = session.process(InputEvent(EventKind.Space))
        assertNull(ignored.commit)
        assertEquals("yy", ignored.auxiliaryCode)

        // Confirm, the language key and voice send Enter.
        val entered = session.process(InputEvent(EventKind.Enter))
        assertEquals("zhong", entered.commit)
        assertFalse(entered.active)

        // Punctuation settles first.
        var frame = type(session, "zhong")
        val first = frame.candidates.first()
        frame = type(session, ";yy")
        val frames = settleEvents(frame).map(session::process)
        assertEquals(first, frames.last().commit)
        assertFalse(frames.last().active)

        // Clearing and losing focus reset the session.
        type(session, "zhong;q")
        val reset = session.process(InputEvent(EventKind.Reset))
        assertFalse(reset.active)
        assertFalse(reset.auxiliaryActive)
        assertFalse(type(session, "zhong").auxiliaryActive)
    }

    @Test fun triggerAtACursorInsideThePinyinKeepsTheSyllables() {
        val session = open(install())
        val spelling = Spelling()
        var frame = "nihao".map { spelling.edit(InputEvent(EventKind.Char, it.code), session::process)!! }.last()
        spelling.move(frame, -3) { true }
        frame = spelling.edit(InputEvent(EventKind.Char, ';'.code), session::process)!!
        assertEquals("nihao", frame.rawInput)
        assertTrue(frame.auxiliaryActive)
        assertEquals("", frame.auxiliaryCode)
    }

    @Test fun doublePinyinSemicolonComesBeforeTheTrigger() {
        val session = open(install(InputScheme.Microsoft))
        val first = type(session, "m")
        assertTrue(first.acceptsTrigger)
        val syllable = type(session, ";")
        assertEquals("m;", syllable.rawInput)
        assertEquals("ming", syllable.displayPinyin)
        assertFalse(syllable.auxiliaryActive)
        assertTrue(syllable.acceptsTrigger)
        assertTrue(type(session, ";").auxiliaryActive)
    }

    @Test fun nineKeyNeverTakesTheTrigger() {
        val session = open(install(InputScheme.NineKey))
        val frame = session.process(InputEvent(EventKind.Digit, 6))
        assertTrue(frame.active)
        assertTrue(frame.auxiliaryAvailable)
        assertFalse(frame.acceptsTrigger)
    }

    @Test fun turningTheTableOffUnloadsIt() {
        val session = open(install())
        assertTrue(session.setAuxiliary(null, 0))
        val frame = type(session, "zhong")
        assertFalse(frame.auxiliaryAvailable)
        assertFalse(frame.acceptsTrigger)
        assertFalse(type(session, ";").auxiliaryActive)

        session.process(InputEvent(EventKind.Reset))
        store.update(null, null, auxiliaryTableId = "absent")
        open(store.read())
        assertEquals("当前词库版本不提供所选辅助码表", store.auxiliaryProblem)
        store.update(null, null, auxiliaryEnabled = false)
        assertPinyinOnly(open(store.read()), problem = null)
    }

    @Test fun aTableThatCannotBeUsedLeavesPinyinWorkingAndKeepsTheChoice() {
        val settings = install()
        val table = File(settings.dictionary!!.distributionRoot, "auxiliary/official/$AUXILIARY_VERSION/codes.tsv")
        val original = table.readBytes()

        table.writeBytes(ByteArray(original.size) { 'x'.code.toByte() })
        assertPinyinOnly(open(settings), "所选辅助码表已损坏，请重新下载")

        assertTrue(table.delete())
        assertPinyinOnly(open(settings), "所选辅助码表尚未下载")

        store.update(null, null, auxiliaryTableId = "absent")
        assertPinyinOnly(open(store.read()), "当前词库版本不提供所选辅助码表")

        store.update(null, null, auxiliaryTableId = "")
        assertPinyinOnly(open(store.read()), "尚未选择辅助码表")
    }

    @Test fun badMetadataAndRejectedContentLeavePinyinWorking() {
        assertPinyinOnly(open(install(metadataHash = "0".repeat(64))), "辅助码表信息缺失或与词库版本不符")
        root.deleteRecursively()
        store = LingxiStore(root)
        assertPinyinOnly(open(install(table = "not a table\n")), "辅助码表内容无法读取，请先关闭辅助码，删除后重新下载")
    }

    @Test fun anImportedDictionaryHasNoTable() {
        val settings = install()
        val imported = DictionaryInstall(store).install(settings.dictionary!!.file.inputStream())
        assertPinyinOnly(
            open(settings.copy(dictionary = imported)), "当前词库不带辅助码表，请下载官方基础词库")
    }

    @Test fun theReasonIsReplacedWhenNoSessionCanTakeATable() {
        val settings = install()
        assertNull(openKeyboardSession(store, settings.copy(dictionary = null)))
        assertEquals("当前词库不带辅助码表，请下载官方基础词库", store.auxiliaryProblem)
        assertNull(openKeyboardSession(store, settings.copy(dictionary = null, auxiliaryEnabled = false)))
        assertNull(store.auxiliaryProblem)

        val broken = File(root, "broken.lx").apply { writeText("not a dictionary") }
        val unreadable = settings.copy(dictionary = InstalledDictionary(broken, "1"))
        assertTrue(runCatching { openKeyboardSession(store, unreadable) }.isFailure)
        assertEquals("词库无法打开，辅助码暂不可用", store.auxiliaryProblem)
        assertTrue(runCatching { openKeyboardSession(store, unreadable.copy(auxiliaryEnabled = false)) }.isFailure)
        assertNull(store.auxiliaryProblem)
    }

    @Test fun loadingDoesNotWaitForTheInstallLock() {
        val settings = install()
        val held = CountDownLatch(1)
        val release = CountDownLatch(1)
        val holder = thread { synchronized(store.installLock) { held.countDown(); release.await() } }
        val loader = Executors.newSingleThreadExecutor()
        try {
            assertTrue(held.await(5, TimeUnit.SECONDS))
            val session = loader.submit<RustSession> { open(settings) }.get(30, TimeUnit.SECONDS)
            assertNull(store.auxiliaryProblem)
            assertTrue(type(session, "zhong").acceptsTrigger)
        } finally {
            release.countDown()
            holder.join()
            loader.shutdown()
        }
    }

    @Test fun settingsDefaultOffAndAnInvalidTableIdChangesNothingElse() {
        val config = File(root, "config.json")
        config.writeText("""{"inputMethod":"quanpin","androidDoubleSpace":false}""")
        val old = LingxiStore(root).read()
        assertFalse(old.auxiliaryEnabled)
        assertEquals("strokes are preselected, not downloaded", "builtin-strokes", old.auxiliaryTableId)
        assertFalse(LingxiStore(root).wantedFile().exists())
        assertFalse(old.doubleSpace)

        config.writeText("""{"androidAuxiliaryEnabled":true,"androidAuxiliaryTable":"../codes",""" +
            """"androidDoubleSpace":false}""")
        val invalid = LingxiStore(root).read()
        assertTrue(invalid.auxiliaryEnabled)
        assertEquals("", invalid.auxiliaryTableId)
        assertFalse(invalid.doubleSpace)

        LingxiStore(root).update(null, null, auxiliaryEnabled = false, auxiliaryTableId = "codes")
        val saved = LingxiStore(root).read()
        assertFalse(saved.auxiliaryEnabled)
        assertEquals("codes", saved.auxiliaryTableId)
        assertFalse(saved.doubleSpace)
    }

    private fun assertPinyinOnly(session: RustSession, problem: String?) {
        assertEquals(problem, store.auxiliaryProblem)
        val frame = type(session, "zhong")
        assertTrue(frame.candidates.contains("中"))
        assertFalse(frame.auxiliaryAvailable)
        assertFalse(frame.acceptsTrigger)
    }

    private fun type(session: RustSession, keys: String): InputFrame =
        keys.map { session.process(InputEvent(EventKind.Char, it.code)) }.last()

    private fun open(settings: SettingsSnapshot): RustSession {
        val session = checkNotNull(openKeyboardSession(store, settings))
        sessions.add(session)
        return session
    }

    private fun install(
        scheme: InputScheme = InputScheme.Quanpin, table: String = AUXILIARY_TABLE, metadataHash: String? = null,
    ) = AuxiliaryRelease(store).install(scheme, table, metadataHash)
}
