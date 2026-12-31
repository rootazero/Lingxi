package dev.lingxi.android

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ResultReceiver
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.inspector.WindowInspector
import android.widget.TextView
import android.widget.inline.InlineContentView
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.filters.SdkSuppress
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
@SdkSuppress(minSdkVersion = 30)
class SystemInlineAutofillTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val device = UiDevice.getInstance(instrumentation)
    private val ime = "dev.lingxi.android/.LingxiInputMethodService"
    private val provider = "${instrumentation.context.packageName}/${SyntheticAutofillService::class.java.name}"
    private val editor = SyntheticAutofillService.EDITOR

    @Test fun inlineSuggestionIsRemovedForPrivateEditorsAndFillsOnce() {
        installQaDictionaryIfProvided()
        withTestServices {
            // The first field must work without warming up the Chinese engine on another editor.
            for (field in listOf("Second editor", "Password editor")) {
                openEditorWithSuggestion(reloadDuringRequest = field == "Second editor")
                assertTrue(device.hasObject(By.desc("中")))
                assertTrue(!device.hasObject(By.text("正在加载词库…")))
                focus(field)
                await("Inline suggestion still visible in $field") { suggestionBounds() == null }
                observe { check(suggestionBounds() == null) { "Late inline suggestion in $field" } }
                assertTrue(device.hasObject(By.desc(field).focused(true)))
                assertTrue(device.hasObject(By.desc("空格")))
                assertTrue(!device.hasObject(By.descContains("autofill calls")))
            }

            val chip = openEditorWithSuggestion()
            assertTrue(device.click(chip.centerX(), chip.centerY()))
            val filled = By.desc("First editor").text(SyntheticAutofillService.VALUE)
            val once = By.desc("First editor autofill calls 1")
            await("System did not fill the first editor exactly once") {
                device.hasObject(filled) && device.hasObject(once)
            }
            observe {
                assertTrue(device.hasObject(once))
                assertTrue(device.hasObject(filled))
            }
        }
    }

    @Test fun filteringToEmptyAndBackRestoresSuggestionUntilCompositionStarts() {
        installQaDictionaryIfProvided()
        withTestServices {
            openEditorWithSuggestion()
            fun tap(key: String) = checkNotNull(device.wait(Until.findObject(By.desc(key)), 5_000)) { key }.click()
            tap("123")
            tap("1")
            await("Nonmatching input did not clear the suggestion") {
                device.hasObject(By.desc("First editor").text("1")) && suggestionBounds() == null
            }
            tap("退格")
            await("Clearing the filter did not restore the suggestion") { suggestionBounds() != null }
            tap("ABC")
            // This prefix still matches the dataset, so only composition should suppress it.
            tap("l")
            assertTrue(device.wait(Until.hasObject(By.desc("First editor").text("l")), 5_000))
            await("Composition did not clear the suggestion") { suggestionBounds() == null }
            observe { check(suggestionBounds() == null) { "Suggestion visible during composition" } }
        }
    }

    private fun openEditorWithSuggestion(reloadDuringRequest: Boolean = false): Rect {
        // Start a new Autofill session so each transition begins with a real, visible suggestion.
        // Hold the real response in the separate test service until the IME is ready.
        val context = instrumentation.targetContext
        val pending = CompletableFuture<ResultReceiver>()
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra<ResultReceiver>(SyntheticAutofillService.RELEASE)?.let(pending::complete)
            }
        }
        val filter = IntentFilter(SyntheticAutofillService.FILL_READY)
        if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(receiver, filter, Context.RECEIVER_EXPORTED)
        else context.registerReceiver(receiver, filter)
        try {
            shell("am start -W -S -n $editor/.TestEditorActivity")
            focus("First editor")
            val release = pending.get(5, TimeUnit.SECONDS)
            if (reloadDuringRequest) reloadAndObserveLoading()
            await("Dictionary not ready for inline response") {
                var ready = false
                instrumentation.runOnMainSync {
                    ready = keyboardContainsLabel("") && !keyboardContainsLabel("正在加载词库…") &&
                        !keyboardContainsLabel("打开设置安装基础词库")
                }
                ready
            }
            check(suggestionBounds() == null) { "Autofill response arrived before release" }
            release.send(1, null)
        } finally {
            context.unregisterReceiver(receiver)
        }
        await("No system InlineContentView attached to Lingxi's keyboard") { suggestionBounds() != null }
        device.waitForIdle()
        return checkNotNull(suggestionBounds())
    }

    private fun keyboardContainsLabel(label: String): Boolean {
        fun visit(view: View, keyboard: Boolean): Boolean {
            if (keyboard && view is TextView && view.text.toString() == label) return true
            return view is ViewGroup && (0 until view.childCount).any {
                visit(view.getChildAt(it), keyboard || view is KeyboardView)
            }
        }
        return WindowInspector.getGlobalWindowViews().any { visit(it, false) }
    }

    private fun reloadAndObserveLoading() {
        val observed = CompletableFuture<Boolean>()
        instrumentation.runOnMainSync {
            // Queue the check immediately after settingsChanged, before its load can post completion.
            LingxiResources.store(instrumentation.targetContext.filesDir).resourcesChanged()
            Handler(Looper.getMainLooper()).post { observed.complete(keyboardContainsLabel("正在加载词库…")) }
        }
        check(observed.get(5, TimeUnit.SECONDS)) { "Reload was not observed" }
    }

    private fun focus(label: String) {
        checkNotNull(device.wait(Until.findObject(By.desc(label)), 10_000)) { label }.click()
        assertTrue(device.wait(Until.hasObject(By.desc(label).focused(true)), 10_000))
        assertTrue(device.wait(Until.hasObject(By.desc("空格")), 10_000))
    }

    // Remote content can be absent from the accessibility tree. Inspect only the host's
    // on-screen bounds, and send an actual touch through Android, never performClick().
    private fun suggestionBounds(): Rect? {
        var result: Rect? = null
        fun visit(view: View, inKeyboard: Boolean) {
            if (!view.isShown || result != null) return
            if (inKeyboard && view is InlineContentView && view.width > 0 && view.height > 0) {
                val position = IntArray(2)
                view.getLocationOnScreen(position)
                result = Rect(position[0], position[1], position[0] + view.width, position[1] + view.height)
            } else if (view is ViewGroup) {
                for (index in 0 until view.childCount) visit(view.getChildAt(index), inKeyboard || view is KeyboardView)
            }
        }
        instrumentation.runOnMainSync {
            WindowInspector.getGlobalWindowViews().forEach { visit(it, false) }
        }
        return result
    }

    private fun await(message: String, condition: () -> Boolean) {
        val deadline = SystemClock.uptimeMillis() + 10_000
        while (!condition()) {
            check(SystemClock.uptimeMillis() < deadline) { message }
            SystemClock.sleep(50)
        }
    }

    private fun observe(assertion: () -> Unit) {
        val deadline = SystemClock.uptimeMillis() + 1_000
        do {
            SystemClock.sleep(50)
            assertion()
        } while (SystemClock.uptimeMillis() < deadline)
    }

    private fun shell(command: String) = device.executeShellCommand(command).trim()
    private fun setting(key: String) = shell("settings get secure $key")

    private fun withSetting(key: String, value: String, exercise: () -> Unit) {
        val previous = setting(key)
        // UiAutomation passes tokens directly, including any shell quote characters.
        val token = Regex("[a-zA-Z0-9_.$/]+")
        require(previous.matches(token) && value.matches(token))
        try {
            shell("settings put secure $key $value")
            check(setting(key) == value) { "Could not select $key" }
            exercise()
        } finally {
            if (previous == "null") shell("settings delete secure $key")
            else shell("settings put secure $key $previous")
            check(setting(key) == previous) { "Could not restore $key" }
        }
    }

    private fun withTestServices(exercise: () -> Unit) {
        val previousIme = setting("default_input_method")
        require(previousIme.matches(Regex("[a-zA-Z0-9_.$]+/[a-zA-Z0-9_.$]+")))
        val enabled = ime in shell("ime list -s").lines()
        withSetting("autofill_service", provider) {
            withSetting("show_ime_with_hard_keyboard", "1") {
                try {
                    if (!enabled) shell("ime enable $ime")
                    shell("ime set $ime")
                    await("Could not select Lingxi") { setting("default_input_method") == ime }
                    exercise()
                } finally {
                    try {
                        shell("am force-stop $editor")
                    } finally {
                        try {
                            shell("ime set $previousIme")
                        } finally {
                            if (!enabled) shell("ime disable $ime")
                        }
                    }
                    await("Could not restore original IME") { setting("default_input_method") == previousIme }
                    check((ime in shell("ime list -s").lines()) == enabled)
                }
            }
        }
    }
}
