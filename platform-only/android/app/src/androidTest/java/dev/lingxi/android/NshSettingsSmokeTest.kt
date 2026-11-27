package dev.lingxi.android

import android.content.Intent
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class NshSettingsSmokeTest {
    @Test
    fun settingsPageDisplaysStatusFromAndroid() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val manager = context.getSystemService(InputMethodManager::class.java)
        val enabled = manager.enabledInputMethodList.filter { it.packageName == context.packageName }
        val selected = Settings.Secure.getString(context.contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)
        val expected = when {
            enabled.any { it.id == selected } -> "灵犀是当前输入法"
            enabled.isNotEmpty() -> "灵犀已启用"
            else -> "灵犀未启用"
        }
        context.startActivity(Intent().apply {
            setClassName(context, "dev.lingxi.android.SettingsActivity")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
        })
        val device = UiDevice.getInstance(instrumentation)
        val found = device.wait({ current ->
            current.hasObject(By.desc(expected)) || current.hasObject(By.text(expected))
        }, 45_000)
        assertTrue("NSH did not display the input method status: $expected", found)

        val store = LingxiResources.store(context.filesDir)
        val previous = store.read()
        val target = if (previous.scheme == InputScheme.Xiaohe) InputScheme.Quanpin else InputScheme.Xiaohe
        try {
            val choice = checkNotNull(device.wait(Until.findObject(By.desc(target.label)), 30_000)) {
                "NSH did not expose the scheme action: ${target.label}"
            }
            choice.click()
            assertTrue("NSH did not display the settings reply", device.wait(
                Until.hasObject(By.desc("${target.label}（当前）")), 30_000,
            ))
            assertEquals(target, store.read().scheme)
        } finally {
            store.update(scheme = previous.scheme, learning = null)
        }
    }
}
