package dev.lingxi.android

import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.StaleObjectException
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class SystemImeTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val device = UiDevice.getInstance(instrumentation)
    private val resources = LingxiResources.store(instrumentation.targetContext.filesDir)

    @Before fun installQaDictionary() {
        val path = InstrumentationRegistry.getArguments().getString("qaDictionary") ?: return
        require(path.matches(Regex("[a-zA-Z0-9_-]+\\.lx")))
        File(instrumentation.targetContext.filesDir, path).inputStream().use {
            DictionaryInstall(resources).install(it, "Android QA")
        }
    }

    @Test fun commitReachesExternalEditorAndNoLearningField() {
        withEditor(InputScheme.Quanpin, learning = true) {
            val beforeLearning = learningGeneration()
            find("First editor").click()
            awaitKeyboard()
            typeNihaoAndSelect()
            assertEquals("你好", find("First editor").text)
            find("Second editor").click()
            awaitKeyboard()
            val learned = checkNotNull(learningGeneration()) { "Ordinary field did not persist learning" }
            assertTrue("Ordinary field did not add a learning generation", learned != beforeLearning)
            typeNihaoAndSelect()
            assertEquals("你好", find("First editor").text)
            assertEquals("你好", find("Second editor").text)
            find("Password editor").click()
            awaitKeyboard()
            "ni".forEach { click(it.toString()) }
            assertFalse(device.hasObject(By.descStartsWith("候选 ")))
            find("First editor").click()
            awaitKeyboard()
            assertEquals("Flagged field changed persisted learning", learned, learningGeneration())
        }
    }

    @Test fun nineKeySoftKeysPinPinyinAndCommitChinese() {
        withEditor(InputScheme.NineKey) {
            click("First editor")
            awaitKeyboard()
            click("6 MNO")
            click("确认")
            click("清空")
            assertFalse("Confirm committed a raw digit", find("First editor").text.orEmpty().contains('6'))

            click("Second editor")
            awaitKeyboard()
            click("6 MNO")
            click("4 GHI")
            click("拼音 ni")
            click("4 GHI")
            click("2 ABC")
            click("6 MNO")
            click("候选 你好")
            assertEquals("你好", find("Second editor").text)
        }
    }

    @Test fun panelSwitchLanguageSwitchAndEditorRestartPreserveText() {
        withEditor(InputScheme.Quanpin) {
            val editor = find("First editor")
            editor.click()
            awaitKeyboard()
            "ni".forEach { click(it.toString()) }
            assertEquals("ni", editor.text)
            find("123").click()
            assertEquals("ni", editor.text)
            find("ABC").click()
            find("中").click()
            assertEquals("ni", editor.text)
            find("英").click()
            "hao".forEach { click(it.toString()) }
            find("Restart first editor").click()
            awaitKeyboard()
            "ni".forEach { click(it.toString()) }
            find("确认").click()
            assertEquals("nihaoni", editor.text)
        }
    }

    private fun learningGeneration(): String? = File(resources.learningDirectory(), "learning-current")
        .takeIf(File::isFile)?.readText()

    private fun withEditor(scheme: InputScheme, learning: Boolean = false, exercise: () -> Unit) {
        dictionary()
        val previousSettings = resources.read()
        val previousIme = device.executeShellCommand("settings get secure default_input_method").trim()
        val ime = "dev.lingxi.android/.LingxiInputMethodService"
        val wasEnabled = device.executeShellCommand("ime list -s").lineSequence().any { it.trim() == ime }
        val previousShowSoftKeyboard = device.executeShellCommand("settings get secure show_ime_with_hard_keyboard").trim()
        resources.update(scheme, learning)
        try {
            device.executeShellCommand("settings put secure show_ime_with_hard_keyboard 1")
            device.executeShellCommand("ime enable $ime")
            device.executeShellCommand("ime set $ime")
            device.executeShellCommand("am start -W -S -n dev.lingxi.testeditor/.TestEditorActivity")
            exercise()
        } finally {
            resources.update(previousSettings.scheme, previousSettings.learningEnabled)
            if (previousIme.matches(Regex("[a-zA-Z0-9_.$/-]+")) && previousIme != "null") {
                device.executeShellCommand("ime set $previousIme")
            }
            if (!wasEnabled) device.executeShellCommand("ime disable $ime")
            when (previousShowSoftKeyboard) {
                "0", "1" -> device.executeShellCommand("settings put secure show_ime_with_hard_keyboard $previousShowSoftKeyboard")
                "null" -> device.executeShellCommand("settings delete secure show_ime_with_hard_keyboard")
            }
        }
    }

    @Test fun latinGesturesInExternalEditor() {
        withEditor(InputScheme.Quanpin) {
            val editor = find("First editor")
            editor.click()
            awaitKeyboard()
            click("中")
            click("A")
            fun slide(from: String, to: String) {
                val start = find(from).visibleCenter
                val end = find(to).visibleCenter
                assertTrue(device.swipe(start.x, start.y, end.x, end.y, 40))
                device.waitForIdle()
            }
            slide("⇧", "q")
            assertEquals("AQ", editor.text)
            slide("123", "u")
            assertEquals("AQ7", editor.text)
            doubleTap("空格")
            assertEquals("AQ7. ", editor.text)
            click("B")
            assertEquals("AQ7. B", editor.text)
            doubleTap("⇧")
            find("⇪")
            click("C")
            click("D")
            click("⇪")
            click("e")
            assertEquals("AQ7. BCDe", editor.text)
            val delete = find("退格").visibleCenter
            assertTrue(device.swipe(delete.x, delete.y, delete.x, delete.y, 230))
            device.waitForIdle()
            // An empty EditText exposes its hint through accessibility. Insert a sentinel
            // after release to verify both repeated deletion and cancellation.
            val remaining = editor.text.orEmpty().takeUnless { it == "First editor" }.orEmpty()
            assertTrue("Unexpected text after hold: $remaining", remaining.length < 8 && "AQ7. BCDe".startsWith(remaining))
            click(".")
            assertEquals("$remaining.", editor.text)
        }
    }

    @Test fun trackpadEditsCompositionInExternalEditor() {
        withEditor(InputScheme.Quanpin) {
            val editor = find("First editor")
            editor.click()
            awaitKeyboard()
            "nhao".forEach { click(it.toString()) }
            fun awaitText(expected: String) {
                val updated = device.wait(Until.hasObject(By.desc("First editor").text(expected)), 8_000)
                assertTrue("Expected $expected, saw ${editor.text}", updated)
            }
            awaitText("nhao")
            val point = find("空格").visibleCenter
            val step = (12 * instrumentation.targetContext.resources.displayMetrics.density).toInt()
            val path = Array(7) { point } + android.graphics.Point(point.x - step * 3 - step / 2, point.y)
            assertTrue(device.swipe(path, 20))
            click("i")
            awaitText("nihao")
            click("退格")
            awaitText("nhao")
        }
    }

    @Test fun pinUndoDoesNotDuplicateDigitsDuringDrag() {
        RustSession.open(dictionary(), InputScheme.NineKey).use { session ->
            val spelling = Spelling()
            fun send(kind: EventKind, value: Int) = checkNotNull(spelling.edit(InputEvent(kind, value), session::process))
            val frame = "643226".map { send(EventKind.Digit, it.digitToInt()) }.last()
            val index = frame.pinyinChoices.indexOf("ni")
            assertTrue(index >= 0)
            send(EventKind.SelectPinyin, index)
            val pinned = send(EventKind.Digit, 4)
            spelling.move(pinned, -1) { error("A pinned syllable cannot be replayed by backspacing") }
            assertEquals(pinned.rawInput + "5", send(EventKind.Digit, 5).rawInput)
        }
    }

    @Test fun doublePinyinEnterCommitsRaw() {
        RustSession.open(dictionary(), InputScheme.Xiaohe).use { session ->
            val input = "nihc"
            var frame: InputFrame? = null
            input.forEach { frame = session.process(InputEvent(EventKind.Char, it.code)) }
            assertEquals("nihao", checkNotNull(frame).displayPinyin)
            assertEquals(input, session.process(InputEvent(EventKind.Enter)).commit)
        }
    }

    @Test fun nineKeyCanPinPinyinAndDoesNotCommitRawDigits() {
        RustSession.open(dictionary(), InputScheme.NineKey).use { session ->
            session.process(InputEvent(EventKind.Digit, 6))
            assertEquals(null, session.process(InputEvent(EventKind.Enter)).commit)
            assertFalse("Confirm committed a raw digit", session.process(InputEvent(EventKind.Space)).commit == "6")
            session.process(InputEvent(EventKind.Reset))
            var frame = session.process(InputEvent(EventKind.Digit, 6))
            frame = session.process(InputEvent(EventKind.Digit, 4))
            val ni = frame.pinyinChoices.indexOf("ni")
            assertTrue("Expected ni in ${frame.pinyinChoices.contentToString()}", ni >= 0)
            session.process(InputEvent(EventKind.SelectPinyin, ni))
            for (key in "426") frame = session.process(InputEvent(EventKind.Digit, key.digitToInt()))
            assertTrue("Expected 你好 in ${frame.candidates.contentToString()}", "你好" in frame.candidates)
            val candidate = frame.windowStart + frame.candidates.indexOf("你好")
            assertEquals("你好", session.process(InputEvent(EventKind.Select, candidate)).commit)
        }
    }

    @Test fun failedImportPreservesWorkingDictionary() {
        val before = resources.read().dictionary
        assertNotNull(before)
        val result = runCatching { DictionaryInstall(resources).install("invalid".byteInputStream()) }
        assertTrue(result.isFailure)
        assertEquals(before, resources.read().dictionary)
        assertTrue(dictionary().isFile)
    }

    private fun dictionary(): File = checkNotNull(resources.read().dictionary?.file?.takeIf { it.isFile }) {
        "Import a real .lx dictionary in the debug settings, or set qaDictionary to an app-private test fixture"
    }

    private var bottomRowY: Int? = null

    private fun awaitKeyboard() {
        assertNotNull(device.wait(Until.findObject(By.desc("空格")), 10_000))
        assertTrue(device.wait(Until.gone(By.text("正在加载词库…")), 20_000))
        device.waitForIdle()
        bottomRowY = find("确认").visibleCenter.y
    }

    private fun typeNihaoAndSelect() {
        "nihao".forEach { click(it.toString()) }
        click("候选 你好")
    }

    private fun doubleTap(description: String) {
        val point = find(description).visibleCenter
        val now = SystemClock.uptimeMillis()
        // UiDevice.click waits for idle between taps, which can exceed the double-tap window.
        for (down in listOf(now - 160, now - 40)) {
            for (action in listOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_UP)) {
                val time = down + if (action == MotionEvent.ACTION_UP) 30 else 0
                val event = MotionEvent.obtain(down, time, action, point.x.toFloat(), point.y.toFloat(), 0)
                event.source = InputDevice.SOURCE_TOUCHSCREEN
                try { assertTrue(instrumentation.uiAutomation.injectInputEvent(event, false)) }
                finally { event.recycle() }
            }
        }
        device.waitForIdle()
    }

    private fun click(description: String) {
        repeat(3) { attempt ->
            try {
                // Candidate rows can resize the IME window after accessibility reports idle.
                // Wait for the bottom row to return to its anchored position before tapping.
                bottomRowY?.let { baseline ->
                    val deadline = SystemClock.uptimeMillis() + 5_000
                    do {
                        SystemClock.sleep(250)
                        if (find("确认").visibleCenter.y == baseline) break
                    } while (SystemClock.uptimeMillis() < deadline)
                }
                find(description).click()
                device.waitForIdle()
                return
            } catch (error: StaleObjectException) {
                if (attempt == 2) throw error
            }
        }
    }

    private fun find(description: String): UiObject2 =
        checkNotNull(device.wait(Until.findObject(By.desc(description)), 8_000)) { "Missing $description" }
}
