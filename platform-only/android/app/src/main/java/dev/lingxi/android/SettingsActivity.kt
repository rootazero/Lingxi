package dev.lingxi.android

import android.app.Activity
import android.content.Intent
import android.net.ConnectivityManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.WindowInsets
import android.view.inputmethod.InputMethodManager
import android.widget.CheckBox
import android.widget.LinearLayout
import android.widget.FrameLayout
import android.widget.TextView
import android.widget.Toast
import com.longbridge.nsh.NshHostReply
import com.longbridge.nsh.NshView
import java.util.concurrent.Executors

class SettingsActivity : Activity() {
    private var settingsView: NshView? = null
    private val store by lazy { LingxiResources.store(filesDir) }
    private val dictionaries by lazy { DictionaryInstall(store) }
    private val clock = Handler(Looper.getMainLooper())
    private val firstDictionary = object : Runnable {
        override fun run() {
            downloadFirstDictionary()
            clock.postDelayed(this, FIRST_DICTIONARY_INTERVAL)
        }
    }
    private val resourcesChanged: () -> Unit = {
        runOnUiThread { if (!isDestroyed) settingsView?.send("resourcesChanged", null) }
    }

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
                val patch = payload as? Map<*, *> ?: throw ResourceException("设置参数无效")
                val scheme = patch["scheme"]?.let { id ->
                    InputScheme.entries.firstOrNull { it.name == id } ?: throw ResourceException("输入方案无效")
                }
                val learning = patch["learning"]?.let { it as? Boolean ?: throw ResourceException("学习设置无效") }
                val auxiliary = patch["auxiliaryEnabled"]?.let {
                    it as? Boolean ?: throw ResourceException("辅助码设置无效")
                }
                val table = patch["auxiliaryTable"]?.let { id ->
                    (id as? String)?.let(::auxiliaryTableId)?.takeIf { it.isNotEmpty() }
                        ?: throw ResourceException("所选辅助码表无效")
                }
                // The keyboard's last complaint is about the old choice; it reports again when it reloads.
                if (auxiliary != null || table != null) store.auxiliaryProblem = null
                val saved = store.update(scheme, learning, auxiliaryEnabled = auxiliary, auxiliaryTableId = table)
                resourceJobs.forgetFailedRemovals()
                settings(saved)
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
                "download" -> if (BuildConfig.DICTIONARY_CHANNEL.isNotEmpty()) {
                    resourceJobs.installBase(channelInstall())
                    reply.resolve(null)
                } else reply.reject("尚未配置 HTTPS 词库通道")
                "confirm" -> {
                    resourceJobs.confirmRemovals(channelInstall())
                    reply.resolve(null)
                }
                "cancel" -> {
                    resourceJobs.dismiss(BASE_JOB)
                    reply.resolve(null)
                }
                else -> reply.reject("词库操作无效")
            }
        }
        view.handle("resources") { _, reply -> resourceTask(reply, ::resources) }
        view.handle("resourceCommand") { payload, reply ->
            val command = payload as? Map<*, *>
            val id = command?.get("id") as? String
            val store = store
            val installer = dictionaries
            when {
                id == null -> reply.reject("操作无效")
                command["action"] == "remove" -> {
                    resourceJobs.remove(id, store::read, installer::removeOptional)
                    reply.resolve(null)
                }
                command["action"] == "download" -> {
                    resourceJobs.submit(id, JobKind.Download) {
                        if (store.read().auxiliaryTableId == id) store.auxiliaryProblem = null
                        installer.downloadOptional(id)
                    }
                    reply.resolve(null)
                }
                else -> reply.reject("操作无效")
            }
        }
        view.handle("resourceNotice") { payload, reply ->
            resourceTask(reply) {
                dictionaries.tableNotice(payload as? String ?: throw ResourceException("操作无效"))
            }
        }
        resourceJobs.addListener(resourcesChanged)
        view.loadAssetBundle("nsh")
    }

    /**
     * A visible page without a base dictionary fetches one, unless the network is metered. It is asked again
     * every minute, so a failed download is retried and a network that comes back is used.
     */
    private fun downloadFirstDictionary() {
        val install = channelInstall()
        val installer = dictionaries
        resourceWorker.execute {
            runCatching {
                // Damaged records wait for the user, even when the dictionary file is gone as well.
                resourceJobs.autoInstallBase(BuildConfig.DICTIONARY_CHANNEL.isNotEmpty(),
                    hasDictionary() || installer.releaseRecordsDamaged(), meteredNetwork(), install)
            }.onFailure { Log.w(TAG, "Cannot start the first dictionary download", it) }
        }
    }

    /** Captures the installer only: the job may outlive this page. */
    private fun channelInstall(): (Set<String>) -> Unit {
        val installer = dictionaries
        return { confirmed -> installer.installFromChannel(BuildConfig.DICTIONARY_CHANNEL, confirmed) }
    }

    private fun hasDictionary() = store.read().dictionary?.file?.isFile == true

    /** Also true without a network. */
    private fun meteredNetwork() = getSystemService(ConnectivityManager::class.java).isActiveNetworkMetered

    private fun resourceTask(reply: NshHostReply, action: () -> Any) {
        resourceWorker.execute {
            val result = runCatching(action)
            runOnUiThread {
                // The page that asked is gone; there is nobody to answer.
                if (isDestroyed) return@runOnUiThread
                result.fold(reply::resolve) {
                    if (it !is ResourceException) Log.w(TAG, "Settings request failed", it)
                    reply.reject((it as? ResourceException)?.message ?: "操作失败，请稍后重试")
                }
            }
        }
    }

    private fun settings(snapshot: SettingsSnapshot) = mapOf(
        "scheme" to snapshot.scheme.name,
        "learning" to snapshot.learningEnabled,
        "schemes" to InputScheme.entries.map { mapOf("id" to it.name, "label" to it.label) },
    )

    private fun dictionaryStatus(): Map<String, Any?> {
        val job = resourceJobs.state(BASE_JOB)
        val canDownload = BuildConfig.DICTIONARY_CHANNEL.isNotEmpty()
        val damaged = dictionaries.releaseRecordsDamaged()
        return mapOf(
            "version" to store.read().dictionary?.takeIf { it.file.isFile }?.version,
            "canImport" to BuildConfig.DEBUG,
            "canDownload" to canDownload,
            "phase" to when (job) {
                is JobState.Waiting -> "waiting"
                is JobState.Running -> "running"
                is JobState.Failed -> "failed"
                is JobState.Confirm -> "confirm"
                null -> "idle"
            },
            "error" to ((job as? JobState.Failed)?.reason
                ?: damagedRecordsMessage(canDownload, BuildConfig.DEBUG).takeIf { job == null && damaged }),
            "dropped" to (job as? JobState.Confirm)?.dropped?.map { it.name }.orEmpty(),
            "hint" to "当前网络按流量计费或未连接，未自动下载基础词库。"
                .takeIf { job == null && canDownload && !damaged && !hasDictionary() && meteredNetwork() },
        )
    }

    private fun resources(): Map<String, Any?> {
        val settings = store.read()
        val optional = dictionaries.optionalResources()
        val rows = resourceRows(optional, settings, resourceJobs::state).map { row ->
            mapOf(
                "id" to row.id, "table" to row.table, "name" to row.name, "source" to row.source,
                "recordCount" to row.recordCount, "size" to row.size, "status" to row.status,
                "reason" to row.reason, "selected" to row.selected, "selectable" to row.selectable,
                "action" to row.action?.name,
            )
        }
        return mapOf(
            "auxiliaryEnabled" to settings.auxiliaryEnabled,
            "notice" to auxiliaryNotice(optional, settings, store.auxiliaryProblem),
            "tables" to rows.filter { it["table"] == true },
            "extensions" to rows.filter { it["table"] == false },
        )
    }

    @Deprecated("Android framework activity result callback")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != IMPORT_DICTIONARY || resultCode != RESULT_OK || !BuildConfig.DEBUG) return
        val uri = data?.data ?: return
        val installer = dictionaries
        val resolver = applicationContext.contentResolver
        resourceJobs.importBase({ resolver.openInputStream(uri) }) { installer.install(it) }
            ?.let { refusal -> Toast.makeText(this, refusal, Toast.LENGTH_LONG).show() }
    }

    /**
     * Android 8 gives the view no way to take the back key by itself, so it is handed over here; newer
     * versions never get this far when the page wants the press.
     */
    @Deprecated("Android framework back callback")
    override fun onBackPressed() {
        @Suppress("DEPRECATION")
        if (settingsView?.handleBack() != true) super.onBackPressed()
    }

    override fun onResume() {
        super.onResume()
        settingsView?.send("settingsResumed", null)
        firstDictionary.run()
    }

    override fun onPause() {
        clock.removeCallbacks(firstDictionary)
        super.onPause()
    }

    override fun onDestroy() {
        resourceJobs.removeListener(resourcesChanged)
        settingsView?.destroy()
        settingsView = null
        super.onDestroy()
    }

    companion object {
        private const val IMPORT_DICTIONARY = 1
        private const val FIRST_DICTIONARY_INTERVAL = 60_000L
        private const val TAG = "SettingsActivity"

        /** Reads and saves settings; never waits for an installation. */
        private val resourceWorker = Executors.newSingleThreadExecutor()

        private val resourceJobs = ResourceJobs(Executors.newSingleThreadExecutor(), SystemClock::elapsedRealtime) {
            Log.w(TAG, "Resource job failed", it)
        }
    }
}
