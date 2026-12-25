package dev.lingxi.android

import android.util.Log
import java.io.File

/** The auxiliary-code trigger; not a setting. */
internal const val AUXILIARY_TRIGGER = ';'

/** The table preselected until the user chooses one. It is never downloaded on its own. */
internal const val DEFAULT_AUXILIARY_TABLE = "builtin-strokes"

/** A verified table and the core's word rule for it. */
internal data class AuxiliaryTable(val file: File, val rule: Int)

/** A stored table ID, or empty when it is not a resource ID. */
internal fun auxiliaryTableId(value: String): String =
    if (value.matches(Regex("[A-Za-z0-9][A-Za-z0-9._-]*"))) value else ""

/** The core's LX_AUXILIARY_RULE_* value for a metadata `word_rule`. */
internal fun auxiliaryRule(wordRule: String): Int = when (wordRule) {
    "first_last" -> 1
    "stroke" -> 2
    else -> 0
}

/** The composing line: the pinyin and, inside the auxiliary segment, `;code`. The editor never gets the latter. */
internal fun InputFrame.composingEcho(): String {
    val pinyin = displayPinyin.ifEmpty { preedit }
    return if (auxiliaryActive) "$pinyin$AUXILIARY_TRIGGER$auxiliaryCode" else pinyin
}

/** Whether a typed auxiliary code has filtered out every candidate. */
internal val InputFrame.auxiliaryMatchesNothing: Boolean
    get() = auxiliaryActive && auxiliaryCode.isNotEmpty() && candidates.isEmpty()

/**
 * Commits the composition before literal text. The auxiliary segment is left first, so that a code matching
 * no candidate cannot block the commit.
 */
internal fun settleEvents(frame: InputFrame): List<InputEvent> = listOfNotNull(
    InputEvent(EventKind.Escape).takeIf { frame.auxiliaryActive }, InputEvent(EventKind.Space))

/** Runs [setUp] on a newly opened resource and closes it when anything at all is thrown. */
internal inline fun <T : AutoCloseable> T.closingOnFailure(setUp: (T) -> Unit): T {
    try {
        setUp(this)
    } catch (error: Throwable) {
        close()
        throw error
    }
    return this
}

/** The reason to show when there is no session to take the table: none with the switch off. */
internal fun auxiliaryProblemWithoutSession(settings: SettingsSnapshot, cause: String): String? = when {
    !settings.auxiliaryEnabled -> null
    settings.auxiliaryTableId.isEmpty() -> NO_TABLE_CHOSEN
    else -> cause
}

private const val NO_TABLE_CHOSEN = "尚未选择辅助码表"
private const val NO_OFFICIAL_TABLE = "当前词库不带辅助码表，请下载官方基础词库"

/**
 * A session for the keyboard's loader thread, or null without a dictionary. An auxiliary table that cannot
 * be used leaves pinyin input working and the choice stored; every call leaves
 * [LingxiStore.auxiliaryProblem] saying why the table is not in use, or null.
 */
internal fun openKeyboardSession(store: LingxiStore, settings: SettingsSnapshot): RustSession? {
    val dictionary = settings.dictionary
    if (dictionary == null) {
        store.auxiliaryProblem = auxiliaryProblemWithoutSession(settings, NO_OFFICIAL_TABLE)
        return null
    }
    return try {
        val learning = if (settings.learningEnabled) store.learningDirectory() else null
        RustSession.open(dictionary, settings.scheme, learning).closingOnFailure { session ->
            val problem = when {
                !settings.auxiliaryEnabled -> null
                settings.auxiliaryTableId.isEmpty() -> NO_TABLE_CHOSEN
                else -> try {
                    val table = DictionaryInstall(store).auxiliaryTable(dictionary, settings.auxiliaryTableId)
                    if (session.setAuxiliary(table.file, table.rule)) null else "辅助码表内容无法读取，请先关闭辅助码，删除后重新下载"
                } catch (error: ResourceException) {
                    error.message
                }
            }
            if (problem != null) Log.w("AuxiliaryCode", problem)
            store.auxiliaryProblem = problem
        }
    } catch (error: Throwable) {
        store.auxiliaryProblem = auxiliaryProblemWithoutSession(settings, "词库无法打开，辅助码暂不可用")
        throw error
    }
}
