package dev.lingxi.android

import android.os.SystemClock
import java.io.File

internal enum class InputScheme(val abiValue: Int, val label: String, val semicolonIsPinyin: Boolean = false) {
    Quanpin(0, "全拼 26 键"), Xiaohe(1, "小鹤双拼"), Ziranma(2, "自然码双拼"),
    Microsoft(3, "微软双拼", true), Sogou(4, "搜狗双拼", true), Abc(5, "智能 ABC 双拼"),
    Jiajia(6, "拼音加加双拼"), Ziguang(7, "紫光双拼", true), NineKey(8, "全拼九宫格"),
}

internal enum class EventKind(val abiValue: Int) {
    Char(1), Backspace(2), Space(3), Enter(4), Select(5), Page(7), Escape(8), Reset(9), Digit(10), SelectPinyin(11),
}

internal data class InputEvent(val kind: EventKind, val argument: Int = 0)

internal data class InputFrame(
    val sessionId: Long,
    val generation: Long,
    val preedit: String,
    val rawInput: String,
    val displayPinyin: String,
    val commit: String?,
    val candidates: Array<String>,
    val pinyinChoices: Array<String>,
    val windowStart: Int,
    val hasMore: Boolean,
    val active: Boolean,
    val auxiliaryActive: Boolean = false,
    val auxiliaryAvailable: Boolean = false,
    val auxiliaryCode: String = "",
    /** Whether the core takes `;` now, as the auxiliary trigger or as a double pinyin key. */
    val acceptsTrigger: Boolean = false,
    val selectionToken: Long = 0,
)

internal data class CandidateToken(
    val editorGeneration: Long,
    val sessionId: Long,
    val generation: Long,
    val index: Int,
    val pinyin: Boolean,
) {
    fun matches(currentEditor: Long, frame: InputFrame): Boolean {
        if (editorGeneration != currentEditor || sessionId != frame.sessionId || generation != frame.generation) {
            return false
        }
        return if (pinyin) index in frame.pinyinChoices.indices
            else index - frame.windowStart in frame.candidates.indices
    }
}

internal class RustSession private constructor(private var handle: Long) : AutoCloseable {
    fun process(event: InputEvent): InputFrame =
        NativeIme.process(handle, event.kind.abiValue, event.argument, SystemClock.uptimeMillis())

    /** Null unloads the table and turns the trigger off. False when the core refuses; the old table stays. */
    fun setAuxiliary(table: File?, rule: Int): Boolean = NativeIme.setAuxiliary(
        handle, table != null, AUXILIARY_TRIGGER.code, table?.absolutePath?.utf8(), rule) == 0

    fun setLearning(enabled: Boolean) = NativeIme.setLearning(handle, enabled)

    fun finishSelection(token: Long, accepted: Boolean): Boolean = NativeIme.finishSelection(handle, token, accepted)

    fun persist() = NativeIme.persist(handle)

    override fun close() {
        if (handle != 0L) {
            NativeIme.destroy(handle)
            handle = 0L
        }
    }

    companion object {
        fun dictionaryEntryCount(dictionary: File): Int =
            NativeIme.dictionaryEntryCount(dictionary.absolutePath.toByteArray(Charsets.UTF_8))

        fun modificationTime(file: File): LongArray = NativeIme.modificationTime(file.absolutePath.utf8())

        fun open(dictionary: File, scheme: InputScheme, learnDir: File? = null): RustSession =
            RustSession(NativeIme.create(dictionary.absolutePath.utf8(), scheme.abiValue, learnDir?.absolutePath?.utf8()))

        fun open(dictionary: InstalledDictionary, scheme: InputScheme, learnDir: File? = null): RustSession {
            val root = dictionary.distributionRoot ?: return open(dictionary.file, scheme, learnDir)
            val receipts = DistributionReceipt.read(root)
            val paths = receipts.flatMap { receipt ->
                listOf(receipt.id.utf8(), receipt.relativePath.utf8(), receipt.sha256.utf8(),
                    if (receipt.sidecarRole == 0L) byteArrayOf() else File(root, receipt.relativePath).absolutePath.utf8())
            }.toTypedArray()
            val manifestBytes = File(root, "manifest.json").readBytes()
            val manifest = ReleaseManifest.parse(manifestBytes, dictionary.version)
            val recorded = receipts.map { it.id }.toSet()
            fun official(id: String) = File(root, manifest.officialPath(checkNotNull(manifest.resource(id))))
            val excluded = manifest.scope.excludedExtensions(recorded) { official(it).isFile }
                .flatMap { listOf(it.utf8(), official(it).absolutePath.utf8()) }
                .toTypedArray()
            val metadata = receipts.flatMap { listOf(it.size, it.modifiedSeconds, it.modifiedNanoseconds, it.sidecarRole) }
            return RustSession(NativeIme.createDistribution(
                dictionary.file.absolutePath.utf8(), root.absolutePath.utf8(),
                manifestBytes, dictionary.version.utf8(),
                scheme.abiValue, learnDir?.absolutePath?.utf8(), paths, metadata.toLongArray(), excluded,
            ))
        }

        private fun String.utf8() = toByteArray(Charsets.UTF_8)
    }
}

internal class NativeImeException(message: String) : IllegalStateException(message)

internal object NativeIme {
    init { System.loadLibrary("lingxi_android") }

    external fun create(path: ByteArray, scheme: Int, learnDir: ByteArray?): Long
    external fun createDistribution(
        base: ByteArray, root: ByteArray, manifest: ByteArray, releaseId: ByteArray, scheme: Int, learnDir: ByteArray?,
        fields: Array<ByteArray>, metadata: LongArray, excludedExtensions: Array<ByteArray>,
    ): Long
    external fun modificationTime(path: ByteArray): LongArray
    external fun dictionaryEntryCount(path: ByteArray): Int
    external fun setAuxiliary(handle: Long, enabled: Boolean, trigger: Int, tablePath: ByteArray?, rule: Int): Int
    external fun setLearning(handle: Long, enabled: Boolean)
    external fun finishSelection(handle: Long, token: Long, accepted: Boolean): Boolean
    external fun persist(handle: Long)
    external fun process(handle: Long, kind: Int, argument: Int, uptime: Long): InputFrame
    external fun destroy(handle: Long)
}
