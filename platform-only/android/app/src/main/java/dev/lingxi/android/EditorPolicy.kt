package dev.lingxi.android

import android.text.InputType
import android.view.inputmethod.EditorInfo

/**
 * 当前字段的许可。
 *
 * 预览（按键气泡）和内联建议只看字段本身的隐私信号，
 * 不能拿用户的学习开关代替字段隐私判断，也不改已有的输入、学习和语音许可。
 */
internal data class EditorPolicy(
    val canCompose: Boolean,
    val canLearn: Boolean,
    val canDictate: Boolean,
    /** 是否可以显示按键气泡。 */
    val canPreview: Boolean,
    /** 是否可以显示系统内联建议。 */
    val canInlineSuggest: Boolean,
) {
    companion object {
        fun from(inputType: Int, imeOptions: Int, connected: Boolean, learningEnabled: Boolean): EditorPolicy {
            val variation = inputType and InputType.TYPE_MASK_VARIATION
            val plainText = inputType and (InputType.TYPE_MASK_CLASS or InputType.TYPE_MASK_VARIATION) ==
                (InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_NORMAL)
            val canCompose = connected && plainText
            val canLearn = canCompose && learningEnabled &&
                imeOptions and EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING == 0
            val canDictate = connected && inputType and InputType.TYPE_MASK_CLASS == InputType.TYPE_CLASS_TEXT &&
                variation != InputType.TYPE_TEXT_VARIATION_PASSWORD &&
                variation != InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD &&
                variation != InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD
            // 字段隐私由字段类型决定：密码类、禁止个性化学习和状态未知的字段都算隐私。
            val privateField = variation == InputType.TYPE_TEXT_VARIATION_PASSWORD ||
                variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
                variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD ||
                (inputType and InputType.TYPE_MASK_CLASS == InputType.TYPE_CLASS_NUMBER &&
                    variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD) ||
                imeOptions and EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0
            val canPreview = connected && plainText && !privateField
            return EditorPolicy(canCompose, canLearn, canDictate, canPreview, canPreview)
        }
    }
}
