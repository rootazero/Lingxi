package dev.lingxi.android

import java.io.InputStream
import java.util.Locale
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.Executor

/*
 * What the settings page shows and may do about downloadable resources. Plain Kotlin without org.json or
 * Android so that host unit tests can run it.
 */

/** The job key of the base dictionary; a colon cannot appear in a resource ID. */
internal const val BASE_JOB = ":base"

internal const val RECORDS_DAMAGED = "词库记录已损坏，请重新下载基础词库"
private const val PICKED_FILE_UNREADABLE = "无法读取词库文件"

internal enum class JobKind { Download, Remove }

internal sealed interface JobState {
    data class Waiting(val kind: JobKind) : JobState
    data class Running(val kind: JobKind) : JobState
    data class Failed(val kind: JobKind, val reason: String) : JobState

    /** The new release drops these downloads; nothing changes unless the user confirms. */
    data class Confirm(val dropped: List<DroppedResource>) : JobState
}

internal enum class AutoDownload { Start, AskFirst, No }

/** Minutes to wait after each failure in a row, as on the other platforms; the last one repeats. */
private val RETRY_MINUTES = longArrayOf(5, 30, 120, 1_440)

/**
 * Installs and removals, one at a time on [worker]. One instance serves the process, so what is running
 * outlives the page that asked for it. [nowMillis] only moves forward. [onUnexpected] hears the failures whose
 * cause the page does not show.
 */
internal class ResourceJobs(
    private val worker: Executor, private val nowMillis: () -> Long, private val onUnexpected: (Throwable) -> Unit,
) {
    private val states = mutableMapOf<String, JobState>()
    // Both guarded by [states].
    private var baseFailures = 0
    private var baseRetryAt = 0L
    private val listeners = CopyOnWriteArraySet<() -> Unit>()

    fun addListener(listener: () -> Unit) { listeners.add(listener) }
    fun removeListener(listener: () -> Unit) { listeners.remove(listener) }

    fun state(key: String): JobState? = synchronized(states) { states[key] }

    /** False when [key] is already waiting or running. */
    fun submit(key: String, kind: JobKind, action: () -> Unit): Boolean {
        synchronized(states) {
            val current = states[key]
            if (current is JobState.Waiting || current is JobState.Running) return false
            states[key] = JobState.Waiting(kind)
        }
        changed()
        worker.execute {
            set(key, JobState.Running(kind))
            val error = runCatching(action).exceptionOrNull()
            if (error != null && error !is ResourceException) onUnexpected(error)
            synchronized(states) {
                when {
                    error == null -> {
                        states.remove(key)
                        // A new base release makes what failed against the old one meaningless.
                        if (key == BASE_JOB) {
                            states.values.removeAll { it is JobState.Failed }
                            baseFailures = 0
                        }
                    }
                    error is DroppedResourcesException -> states[key] = JobState.Confirm(error.resources)
                    else -> {
                        states[key] = JobState.Failed(kind, (error as? ResourceException)?.message
                            ?: if (kind == JobKind.Remove) "删除失败，请稍后重试" else "下载失败，请稍后重试")
                        if (key == BASE_JOB) {
                            val wait = RETRY_MINUTES[baseFailures.coerceAtMost(RETRY_MINUTES.lastIndex)]
                            baseRetryAt = nowMillis() + wait * 60_000
                            baseFailures += 1
                        }
                    }
                }
            }
            changed()
        }
        return true
    }

    /** Installs the base dictionary; [install] receives the downloads the user agreed to lose. */
    fun installBase(install: (Set<String>) -> Unit): Boolean =
        submit(BASE_JOB, JobKind.Download) { install(emptySet()) }

    /** Queues an import of the file [open] returns. Returns why nothing was queued, or null. */
    fun importBase(open: () -> InputStream?, install: (InputStream) -> Unit): String? {
        val queued = installBase {
            val input = try {
                open()
            } catch (error: Exception) {
                onUnexpected(error)
                null
            }
            (input ?: throw ResourceException(PICKED_FILE_UNREADABLE)).use(install)
        }
        return if (queued) null else "正在处理其他词库任务，本次导入未执行"
    }

    /** Agrees to lose exactly the downloads that were listed; a longer list asks again. */
    fun confirmRemovals(install: (Set<String>) -> Unit): Boolean {
        val listed = (state(BASE_JOB) as? JobState.Confirm ?: return false).dropped.map { it.id }.toSet()
        return submit(BASE_JOB, JobKind.Download) { install(listed) }
    }

    /** Cancels a pending confirmation. */
    fun dismiss(key: String) {
        synchronized(states) { if (states[key] is JobState.Confirm) states.remove(key) }
        changed()
    }

    private fun baseInstallDue(): Boolean = synchronized(states) {
        when (states[BASE_JOB]) {
            null -> true
            is JobState.Failed -> nowMillis() >= baseRetryAt
            else -> false
        }
    }

    /** Fetches the first base dictionary without being asked. After a failure it waits before it starts again. */
    fun autoInstallBase(
        channelConfigured: Boolean, hasDictionary: Boolean, metered: Boolean, install: (Set<String>) -> Unit,
    ): AutoDownload = when {
        !channelConfigured || hasDictionary || !baseInstallDue() -> AutoDownload.No
        metered -> AutoDownload.AskFirst
        installBase(install) -> AutoDownload.Start
        else -> AutoDownload.No
    }

    /** [remove] asks what is in use once it holds its locks, not when the removal was asked for. */
    fun remove(id: String, settings: () -> SettingsSnapshot, remove: (String, () -> Set<String>) -> Unit): Boolean =
        submit(id, JobKind.Remove) { remove(id) { settings().resourcesInUse() } }

    /** A refused removal was about the settings of that moment. */
    fun forgetFailedRemovals() {
        synchronized(states) { states.values.removeAll { it is JobState.Failed && it.kind == JobKind.Remove } }
        changed()
    }

    private fun set(key: String, state: JobState) {
        synchronized(states) { states[key] = state }
        changed()
    }

    private fun changed() = listeners.forEach { it() }
}

internal fun SettingsSnapshot.resourcesInUse(): Set<String> =
    if (auxiliaryEnabled && auxiliaryTableId.isNotEmpty()) setOf(auxiliaryTableId) else emptySet()

internal enum class RowAction { Download, Retry, Delete }

internal data class ResourceRow(
    val id: String,
    /** An auxiliary table, which can be chosen; otherwise another optional resource. */
    val table: Boolean,
    val name: String,
    val source: String?,
    val recordCount: Long?,
    val size: String,
    val status: String,
    val reason: String?,
    val selected: Boolean,
    val selectable: Boolean,
    val action: RowAction?,
)

internal fun readableSize(bytes: Long): String = when {
    bytes < 1024 -> "$bytes B"
    bytes < 1024 * 1024 -> "${(bytes + 512) / 1024} KB"
    else -> String.format(Locale.ROOT, "%.1f MB", bytes / (1024.0 * 1024.0))
}

/** What the page says about unreadable records; it must not send the user to a button that is not there. */
internal fun damagedRecordsMessage(canDownload: Boolean, canImport: Boolean): String = when {
    canDownload -> RECORDS_DAMAGED
    canImport -> "词库记录已损坏，请导入 .lx 词库"
    else -> "词库记录已损坏，当前版本无法重新下载"
}

internal fun resourceRows(
    resources: List<OptionalResource>, settings: SettingsSnapshot, job: (String) -> JobState?,
): List<ResourceRow> = resources.filter { it.kind != "wubi86" }.map { resource ->
    val table = resource.kind == "auxiliary"
    val state = job(resource.id)
    val busy = state is JobState.Waiting || state is JobState.Running
    val failed = state as? JobState.Failed
    val installed = resource.status == ResourceStatus.Installed
    val downloadFailed = failed?.kind == JobKind.Download && !installed
    val inUse = table && resource.id in settings.resourcesInUse()
    val usable = resource.unavailableReason == null
    ResourceRow(
        id = resource.id,
        table = table,
        name = resource.name,
        source = resource.source,
        recordCount = resource.recordCount,
        size = readableSize(resource.downloadBytes),
        status = when {
            state is JobState.Waiting -> "等待中"
            state is JobState.Running -> if (state.kind == JobKind.Remove) "删除中" else "下载中"
            downloadFailed -> "下载失败"
            installed -> if (inUse) "使用中" else "可用"
            resource.status == ResourceStatus.Damaged -> "已损坏"
            else -> "未下载"
        },
        reason = if (busy) null else resource.unavailableReason ?: failed?.reason,
        selected = table && settings.auxiliaryTableId == resource.id,
        selectable = table && installed && usable && !busy,
        action = when {
            busy -> null
            // What cannot be downloaded or used can at most be removed.
            installed || !usable -> RowAction.Delete.takeIf { resource.removable && !inUse }
            downloadFailed -> RowAction.Retry
            else -> RowAction.Download
        },
    )
}

/** Why the switched-on auxiliary code is not working, or null. [lastLoadProblem] is what the keyboard saw. */
internal fun auxiliaryNotice(
    resources: List<OptionalResource>, settings: SettingsSnapshot, lastLoadProblem: String?,
): String? {
    if (!settings.auxiliaryEnabled) return null
    val tables = resources.filter { it.kind == "auxiliary" }
    if (tables.isEmpty()) return "当前词库不带辅助码表，请下载官方基础词库"
    if (settings.auxiliaryTableId.isEmpty()) return "尚未选择辅助码表，请在下面的列表中下载并选择"
    val table = tables.firstOrNull { it.id == settings.auxiliaryTableId }
        ?: return "当前词库版本不提供所选辅助码表，请在下面的列表中另选"
    return table.unavailableReason ?: when (table.status) {
        ResourceStatus.NotDownloaded -> "所选辅助码表尚未下载，请在下面的列表中下载"
        ResourceStatus.Damaged -> "所选辅助码表已损坏，请在下面的列表中重新下载"
        ResourceStatus.Installed -> lastLoadProblem?.let { "键盘上次加载时：$it" }
    }
}
