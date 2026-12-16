package dev.lingxi.android

import android.app.Activity
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.WindowInsets
import android.view.inputmethod.InputMethodManager
import android.widget.CheckBox
import android.widget.LinearLayout
import android.widget.FrameLayout
import android.widget.TextView
import com.longbridge.nsh.NshHostReply
import com.longbridge.nsh.NshView
import java.util.concurrent.Executors

class SettingsActivity : Activity() {
    private var settingsView: NshView? = null
    private val store by lazy { LingxiResources.store(filesDir) }
    private val dictionaries by lazy { DictionaryInstall(store) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = FrameLayout(this)
        root.setOnApplyWindowInsetsListener { view, insets ->
            @Suppress("DEPRECATION")
            view.setPadding(insets.systemWindowInsetLeft, insets.systemWindowInsetTop,
                insets.systemWindowInsetRight, insets.systemWindowInsetBottom)
            @Suppress("DEPRECATION")
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) WindowInsets.CONSUMED
            else insets.consumeSystemWindowInsets()
        }
        setContentView(root)
        val manager = getSystemService(InputMethodManager::class.java)
        val view = NshView(this)
        settingsView = view
        val column = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        root.addView(column, FrameLayout.LayoutParams(-1, -1))
        column.addView(view, LinearLayout.LayoutParams(-1, 0, 1f))
        val toggles = LinearLayout(this)
        column.addView(toggles)
        fun option(label: String, read: (SettingsSnapshot) -> Boolean, write: (Boolean) -> Unit) {
            val box = CheckBox(this).apply { text = label; isEnabled = false }
            toggles.addView(box, LinearLayout.LayoutParams(0, -2, 1f))
            resourceWorker.execute {
                val value = runCatching { read(store.read()) }.getOrNull() ?: return@execute
                runOnUiThread {
                    box.isChecked = value
                    box.isEnabled = true
                    box.setOnClickListener {
                        val checked = box.isChecked
                        resourceWorker.execute {
                            runCatching { write(checked) }.onFailure {
                                runOnUiThread { box.isChecked = !checked }
                            }
                        }
                    }
                }
            }
        }
        option("双击空格输入句号", { it.doubleSpace }) { store.update(null, null, doubleSpace = it) }
        option("英文句首自动大写", { it.autoCap }) { store.update(null, null, autoCap = it) }
        view.setErrorListener {
            root.removeAllViews()
            root.addView(TextView(this).apply {
                text = "无法加载灵犀设置"
            })
        }
        view.handle("imeStatus") { _, reply ->
            val enabled = manager.enabledInputMethodList.filter { it.packageName == packageName }
            val selected = Settings.Secure.getString(contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)
            reply.resolve(mapOf("enabled" to enabled.isNotEmpty(), "selected" to enabled.any { it.id == selected }))
        }
        view.handle("openImeSettings") { _, reply ->
            startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS))
            reply.resolve(null)
        }
        view.handle("showImePicker") { _, reply ->
            manager.showInputMethodPicker()
            reply.resolve(null)
        }
        view.handle("settings") { _, reply -> resourceTask(reply) { settings(store.read()) } }
        view.handle("applySettings") { payload, reply ->
            resourceTask(reply) {
                val patch = payload as? Map<*, *> ?: error("设置参数无效")
                val scheme = patch["scheme"]?.let { id ->
                    InputScheme.entries.firstOrNull { it.name == id } ?: error("输入方案无效")
                }
                val learning = patch["learning"]?.let { it as? Boolean ?: error("学习设置无效") }
                settings(store.update(scheme, learning))
            }
        }
        view.handle("dictionaryStatus") { _, reply -> resourceTask(reply, ::dictionaryStatus) }
        view.handle("dictionaryCommand") { payload, reply ->
            when (payload) {
                "import" -> if (BuildConfig.DEBUG) {
                    val picker = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("*/*")
                    @Suppress("DEPRECATION")
                    startActivityForResult(picker, IMPORT_DICTIONARY)
                    reply.resolve(null)
                } else reply.reject("本地词库导入仅支持调试构建")
                "download" -> resourceTask(reply) {
                    check(BuildConfig.DICTIONARY_CHANNEL.isNotEmpty()) { "尚未配置 HTTPS 词库通道" }
                    dictionaries.installFromChannel(BuildConfig.DICTIONARY_CHANNEL)
                    dictionaryStatus()
                }
                else -> reply.reject("词库操作无效")
            }
        }
        view.loadAssetBundle("nsh")
    }

    private fun resourceTask(reply: NshHostReply, action: () -> Any) {
        resourceWorker.execute {
            val result = runCatching(action)
            runOnUiThread {
                if (isDestroyed) reply.reject("设置页面已关闭")
                else result.fold(reply::resolve) { reply.reject(it.message ?: "操作失败") }
            }
        }
    }

    private fun settings(snapshot: SettingsSnapshot) = mapOf(
        "scheme" to snapshot.scheme.name,
        "learning" to snapshot.learningEnabled,
        "schemes" to InputScheme.entries.map { mapOf("id" to it.name, "label" to it.label) },
    )

    private fun dictionaryStatus(): Map<String, Any?> = mapOf(
        "version" to store.read().dictionary?.takeIf { it.file.isFile }?.version,
        "canImport" to BuildConfig.DEBUG,
        "canDownload" to BuildConfig.DICTIONARY_CHANNEL.isNotEmpty(),
    )

    @Deprecated("Android framework activity result callback")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != IMPORT_DICTIONARY || resultCode != RESULT_OK || !BuildConfig.DEBUG) return
        val uri = data?.data ?: return
        settingsView?.send("dictionaryImportStarted", null)
        resourceWorker.execute {
            val result = runCatching {
                val input = contentResolver.openInputStream(uri) ?: error("无法读取词库文件")
                input.use { dictionaries.install(it) }
            }
            runOnUiThread {
                settingsView?.send("dictionaryImportFinished", result.exceptionOrNull()?.message)
            }
        }
    }

    override fun onResume() {
        super.onResume()
        settingsView?.send("settingsResumed", null)
    }

    override fun onDestroy() {
        settingsView?.destroy()
        settingsView = null
        super.onDestroy()
    }

    companion object {
        private const val IMPORT_DICTIONARY = 1
        private val resourceWorker = Executors.newSingleThreadExecutor()
    }
}
