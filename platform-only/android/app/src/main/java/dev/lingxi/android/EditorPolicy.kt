package dev.lingxi.android

import android.text.InputType
import android.view.inputmethod.EditorInfo

internal data class EditorPolicy(val canCompose: Boolean, val canLearn: Boolean, val canDictate: Boolean) {
    companion object {
        fun from(inputType: Int, imeOptions: Int, connected: Boolean, learningEnabled: Boolean): EditorPolicy {
            val plainText = inputType and (InputType.TYPE_MASK_CLASS or InputType.TYPE_MASK_VARIATION) ==
                (InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_NORMAL)
            val canCompose = connected && plainText
            val canLearn = canCompose && learningEnabled &&
                imeOptions and EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING == 0
            val variation = inputType and InputType.TYPE_MASK_VARIATION
            // Speech never targets password fields, matching the macOS secure-input rule.
            val canDictate = connected && inputType and InputType.TYPE_MASK_CLASS == InputType.TYPE_CLASS_TEXT &&
                variation != InputType.TYPE_TEXT_VARIATION_PASSWORD &&
                variation != InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD &&
                variation != InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD
            return EditorPolicy(canCompose, canLearn, canDictate)
        }
    }
}
