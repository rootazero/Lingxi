package dev.lingxi.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.FileNotFoundException
import java.util.concurrent.Executor

class ResourceSettingsTest {
    /** Runs the jobs one by one, when the test says so. */
    private class ManualExecutor : Executor {
        val pending = ArrayDeque<Runnable>()
        override fun execute(command: Runnable) { pending.addLast(command) }
        fun runNext() = pending.removeFirst().run()
    }

    private val worker = ManualExecutor()
    private val unexpected = mutableListOf<Throwable>()
    private var minutes = 0L
    private val jobs = ResourceJobs(worker, { minutes * 60_000 }) { unexpected += it }

    private fun table(
        id: String = "moqi", status: ResourceStatus = ResourceStatus.Installed,
        removable: Boolean = status != ResourceStatus.NotDownloaded, unavailableReason: String? = null,
        kind: String = "auxiliary", name: String = "墨奇",
    ) = OptionalResource(id, kind, name, 46_102, "test source", "first_last", 1_572_864, status, removable,
        unavailableReason)

    private fun settings(enabled: Boolean = false, id: String = "") = SettingsSnapshot(
        InputScheme.Quanpin, false, null, auxiliaryEnabled = enabled, auxiliaryTableId = id)

    private fun row(resource: OptionalResource, settings: SettingsSnapshot = settings()) =
        resourceRows(listOf(resource), settings, jobs::state).single()

    private fun shown(row: ResourceRow) = listOf(row.status, row.selected, row.selectable, row.action)

    @Test fun rowsShowEachStateWithAtMostOneAction() {
        assertEquals(listOf("未下载", false, false, RowAction.Download),
            shown(row(table(status = ResourceStatus.NotDownloaded))))
        assertEquals(listOf("可用", false, true, RowAction.Delete), shown(row(table())))
        assertEquals(listOf("使用中", true, true, null), shown(row(table(), settings(true, "moqi"))))
        // Chosen with the switch off is not in use and may be removed.
        assertEquals(listOf("可用", true, true, RowAction.Delete), shown(row(table(), settings(false, "moqi"))))
        assertEquals(listOf("已损坏", true, false, RowAction.Download),
            shown(row(table(status = ResourceStatus.Damaged), settings(true, "moqi"))))

        val invalid = row(table(status = ResourceStatus.NotDownloaded, unavailableReason = "码表信息缺失"))
        assertEquals(listOf("未下载", false, false, null), shown(invalid))
        assertEquals("码表信息缺失", invalid.reason)
        assertEquals(listOf("可用", false, false, RowAction.Delete),
            shown(row(table(unavailableReason = "码表信息缺失"))))
        assertEquals(listOf("已损坏", false, false, null), shown(row(table(status = ResourceStatus.Damaged,
            removable = false, unavailableReason = "词库记录已损坏，请重新下载基础词库"))))
    }

    @Test fun rowsCarryReadableDetailsAndSkipWubi() {
        val rows = resourceRows(listOf(table(), table("wubi", kind = "wubi86"),
            table("domain", kind = "extension", name = "domain")), settings(true, "domain"), jobs::state)
        assertEquals(listOf("moqi", "domain"), rows.map { it.id })
        assertEquals(listOf(true, false), rows.map { it.table })
        assertEquals("1.5 MB", rows[0].size)
        assertEquals(46_102L, rows[0].recordCount)
        assertEquals("test source", rows[0].source)
        // An extension has no radio button and is never the chosen table.
        assertEquals(listOf("可用", false, false, RowAction.Delete), shown(rows[1]))
        assertEquals("512 B", readableSize(512))
        assertEquals("2 KB", readableSize(2048))
    }

    @Test fun secondDownloadWaitsAndNoRowIsSubmittedTwice() {
        val ran = mutableListOf<String>()
        var changes = 0
        jobs.addListener { changes += 1 }
        assertTrue(jobs.submit("moqi", JobKind.Download) { ran += "moqi" })
        assertFalse(jobs.submit("moqi", JobKind.Download) { ran += "again" })
        assertTrue(jobs.submit("wanxiang", JobKind.Download) { ran += "wanxiang" })
        assertEquals(2, worker.pending.size)
        val missing = table("wanxiang", ResourceStatus.NotDownloaded)
        assertEquals(listOf("等待中", false, false, null), shown(row(missing)))

        var running: List<Any?> = emptyList()
        jobs.submit("probe", JobKind.Download) { running = shown(row(table("probe", ResourceStatus.NotDownloaded))) }
        repeat(3) { worker.runNext() }
        assertEquals(listOf("moqi", "wanxiang"), ran)
        assertEquals(listOf("下载中", false, false, null), running)
        assertNull(jobs.state("moqi"))
        assertEquals(9, changes)
    }

    @Test fun failedDownloadKeepsItsReasonUntilRetried() {
        jobs.submit("moqi", JobKind.Download) { throw ResourceException("下载失败，请检查网络后重试") }
        worker.runNext()
        val failed = row(table(status = ResourceStatus.NotDownloaded))
        assertEquals(listOf("下载失败", false, false, RowAction.Retry), shown(failed))
        assertEquals("下载失败，请检查网络后重试", failed.reason)
        assertTrue(jobs.submit("moqi", JobKind.Download) {})
        worker.runNext()
        assertNull(jobs.state("moqi"))
    }

    @Test fun unexpectedFailureShowsNoExceptionText() {
        jobs.submit("moqi", JobKind.Remove) { throw IllegalStateException("Cannot delete /data/moqi.tsv") }
        worker.runNext()
        val failed = row(table())
        assertEquals("删除失败，请稍后重试", failed.reason)
        assertEquals(listOf("可用", false, true, RowAction.Delete), shown(failed))
    }

    @Test fun whyATableIsUnavailableComesBeforeAnOlderFailure() {
        jobs.submit("moqi", JobKind.Remove) { throw ResourceException("正在使用中，请先停用或切换后再删除") }
        worker.runNext()
        assertEquals("词库记录已损坏", row(table(unavailableReason = "词库记录已损坏")).reason)
    }

    @Test fun changedSettingsForgetFailedRemovalsOnly() {
        jobs.submit("moqi", JobKind.Remove) { throw ResourceException("正在使用中，请先停用或切换后再删除") }
        jobs.submit("extra", JobKind.Download) { throw ResourceException("下载失败，请检查网络后重试") }
        worker.runNext()
        worker.runNext()
        jobs.forgetFailedRemovals()
        assertNull(jobs.state("moqi"))
        assertEquals(JobState.Failed(JobKind.Download, "下载失败，请检查网络后重试"), jobs.state("extra"))
    }

    @Test fun onlyUnexpectedFailuresReachTheCallback() {
        val exception = IllegalStateException("Cannot delete /data/moqi.tsv")
        val error = AssertionError("broken")
        jobs.submit("a", JobKind.Remove) { throw exception }
        jobs.submit("b", JobKind.Download) { throw error }
        jobs.submit("c", JobKind.Download) { throw ResourceException("下载失败，请检查网络后重试") }
        jobs.submit("d", JobKind.Download) { throw DroppedResourcesException(listOf(DroppedResource("a", "甲"))) }
        jobs.submit("e", JobKind.Download) {}
        repeat(5) { worker.runNext() }
        assertEquals(listOf(exception, error), unexpected)
        assertEquals(JobState.Failed(JobKind.Download, "下载失败，请稍后重试"), jobs.state("b"))
    }

    @Test fun importReadsThePickedFileWhenItRuns() {
        val read = mutableListOf<Int>()
        assertNull(jobs.importBase({ ByteArrayInputStream(byteArrayOf(7)) }) { read += it.read() })
        assertEquals(emptyList<Int>(), read)
        worker.runNext()
        assertEquals(listOf(7), read)
        assertNull(jobs.state(BASE_JOB))
    }

    @Test fun importIsRefusedWhileAnotherDictionaryJobIsPending() {
        var opened = 0
        assertTrue(jobs.installBase {})
        assertEquals("正在处理其他词库任务，本次导入未执行",
            jobs.importBase({ opened += 1; null }) { })
        worker.runNext()
        assertEquals(0, opened)
        assertTrue(worker.pending.isEmpty())
    }

    @Test fun importThatCannotOpenTheFileSaysSo() {
        val failed = JobState.Failed(JobKind.Download, "无法读取词库文件")
        assertNull(jobs.importBase({ null }) { })
        worker.runNext()
        assertEquals(failed, jobs.state(BASE_JOB))
        assertNull(jobs.importBase({ throw FileNotFoundException("gone") }) { })
        worker.runNext()
        assertEquals(failed, jobs.state(BASE_JOB))
        assertNull(jobs.importBase({ throw SecurityException("revoked") }) { })
        worker.runNext()
        assertEquals(failed, jobs.state(BASE_JOB))
        // The page only names the file; the causes go to the log.
        assertEquals(listOf("gone", "revoked"), unexpected.map { it.message })
    }

    @Test fun damagedRecordsTextNamesOnlyButtonsThatExist() {
        assertEquals("词库记录已损坏，请重新下载基础词库",
            damagedRecordsMessage(canDownload = true, canImport = false))
        assertEquals("词库记录已损坏，请重新下载基础词库",
            damagedRecordsMessage(canDownload = true, canImport = true))
        assertEquals("词库记录已损坏，请导入 .lx 词库", damagedRecordsMessage(canDownload = false, canImport = true))
        assertEquals("词库记录已损坏，当前版本无法重新下载",
            damagedRecordsMessage(canDownload = false, canImport = false))
    }

    @Test fun removalReadsWhatIsInUseWhenItRuns() {
        var current = settings(false, "moqi")
        val seen = mutableListOf<Pair<String, Set<String>>>()
        jobs.remove("moqi", { current }) { id, inUse ->
            seen += id to inUse()
            // The removal asks only once it holds its locks, so it must see what is saved by then.
            current = settings(true, "other")
            seen += id to inUse()
        }
        current = settings(true, "moqi")
        worker.runNext()
        assertEquals(listOf("moqi" to setOf("moqi"), "moqi" to setOf("other")), seen)
        assertEquals(emptySet<String>(), settings(false, "moqi").resourcesInUse())
        assertEquals(emptySet<String>(), settings(true, "").resourcesInUse())
    }

    @Test fun droppedDownloadsAreConfirmedAgainWhenTheListGrows() {
        val first = DroppedResource("a", "甲")
        val second = DroppedResource("b", "乙")
        val confirmations = mutableListOf<Set<String>>()
        var published = listOf(first)
        val install = { confirmed: Set<String> ->
            confirmations += confirmed
            if (published.any { it.id !in confirmed }) throw DroppedResourcesException(published)
        }
        assertTrue(jobs.installBase(install))
        worker.runNext()
        assertEquals(JobState.Confirm(listOf(first)), jobs.state(BASE_JOB))

        published = listOf(first, second)
        assertTrue(jobs.confirmRemovals(install))
        worker.runNext()
        assertEquals(JobState.Confirm(listOf(first, second)), jobs.state(BASE_JOB))

        assertTrue(jobs.confirmRemovals(install))
        worker.runNext()
        assertNull(jobs.state(BASE_JOB))
        assertEquals(listOf(emptySet(), setOf("a"), setOf("a", "b")), confirmations)
    }

    @Test fun cancellingAConfirmationRunsNothing() {
        jobs.installBase { throw DroppedResourcesException(listOf(DroppedResource("a", "甲"))) }
        worker.runNext()
        jobs.dismiss(BASE_JOB)
        assertNull(jobs.state(BASE_JOB))
        assertFalse(jobs.confirmRemovals { error("must not run") })
        assertTrue(worker.pending.isEmpty())
    }

    @Test fun firstInstallStartsOnceAndStaysFailed() {
        var runs = 0
        val install = { _: Set<String> -> runs += 1; throw ResourceException("下载词库失败") }
        assertEquals(AutoDownload.Start, jobs.autoInstallBase(true, false, false, install))
        worker.runNext()
        assertEquals(AutoDownload.No, jobs.autoInstallBase(true, false, false, install))
        assertTrue(worker.pending.isEmpty())
        assertEquals(1, runs)
        assertEquals(JobState.Failed(JobKind.Download, "下载词库失败"), jobs.state(BASE_JOB))
    }

    @Test fun aFailedFirstInstallIsRetriedLaterAndLater() {
        val fail = { _: Set<String> -> throw ResourceException("下载词库失败") }
        fun tryInstall(metered: Boolean = false) = jobs.autoInstallBase(true, false, metered, fail)
        assertEquals(AutoDownload.Start, tryInstall())
        worker.runNext()
        for (wait in listOf(5L, 30L, 120L, 1_440L, 1_440L)) {
            minutes += wait - 1
            assertEquals(AutoDownload.No, tryInstall())
            minutes += 1
            // The network may have changed since the first attempt.
            assertEquals(AutoDownload.AskFirst, tryInstall(metered = true))
            assertEquals(AutoDownload.Start, tryInstall())
            assertEquals(AutoDownload.No, tryInstall())
            worker.runNext()
        }
        assertTrue(worker.pending.isEmpty())
    }

    @Test fun aFailureTheUserCausedAlsoPostponesTheRetryAndASuccessResetsIt() {
        val fail = { _: Set<String> -> throw ResourceException("下载词库失败") }
        jobs.installBase(fail)
        worker.runNext()
        minutes = 4
        assertEquals(AutoDownload.No, jobs.autoInstallBase(true, false, false, fail))
        jobs.installBase {}
        worker.runNext()
        assertNull(jobs.state(BASE_JOB))
        // The dictionary was lost afterwards: the waits start over.
        assertEquals(AutoDownload.Start, jobs.autoInstallBase(true, false, false, fail))
        worker.runNext()
        minutes += 5
        assertEquals(AutoDownload.Start, jobs.autoInstallBase(true, false, false, fail))
    }

    @Test fun firstInstallAsksOnAMeteredNetwork() {
        assertEquals(AutoDownload.AskFirst, jobs.autoInstallBase(true, false, true) {})
        assertTrue(worker.pending.isEmpty())
        assertNull(jobs.state(BASE_JOB))
    }

    @Test fun firstInstallLeavesAnExistingDictionaryOrMissingChannelAlone() {
        assertEquals(AutoDownload.No, jobs.autoInstallBase(true, true, false) {})
        assertEquals(AutoDownload.No, jobs.autoInstallBase(false, false, false) {})
        assertTrue(worker.pending.isEmpty())
    }

    @Test fun noticeExplainsWhyTheChosenTableIsNotInUse() {
        val tables = listOf(table())
        assertNull(auxiliaryNotice(tables, settings(false), "x"))
        assertEquals("当前词库不带辅助码表，请下载官方基础词库", auxiliaryNotice(emptyList(), settings(true), null))
        assertEquals("尚未选择辅助码表，请在下面的列表中下载并选择", auxiliaryNotice(tables, settings(true), null))
        assertEquals("当前词库版本不提供所选辅助码表，请在下面的列表中另选",
            auxiliaryNotice(tables, settings(true, "gone"), null))
        assertEquals("所选辅助码表尚未下载，请在下面的列表中下载", auxiliaryNotice(
            listOf(table(status = ResourceStatus.NotDownloaded)), settings(true, "moqi"), "旧原因"))
        assertEquals("所选辅助码表已损坏，请在下面的列表中重新下载", auxiliaryNotice(
            listOf(table(status = ResourceStatus.Damaged)), settings(true, "moqi"), null))
        assertEquals("码表信息缺失",
            auxiliaryNotice(listOf(table(unavailableReason = "码表信息缺失")), settings(true, "moqi"), null))
        assertNull(auxiliaryNotice(tables, settings(true, "moqi"), null))
        assertEquals("键盘上次加载时：辅助码表内容无法读取",
            auxiliaryNotice(tables, settings(true, "moqi"), "辅助码表内容无法读取"))
    }
}
