package dev.lingxi.android

import android.text.InputType
import android.view.inputmethod.EditorInfo

internal data class EditorPolicy(val canCompose: Boolean, val canLearn: Boolean) {
    companion object {
        fun from(inputType: Int, imeOptions: Int, connected: Boolean, learningEnabled: Boolean): EditorPolicy {
            val plainText = inputType and (InputType.TYPE_MASK_CLASS or InputType.TYPE_MASK_VARIATION) ==
                (InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_NORMAL)
            val canCompose = connected && plainText
            val canLearn = canCompose && learningEnabled &&
                imeOptions and EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING == 0
            return EditorPolicy(canCompose, canLearn)
        }
    }
}
