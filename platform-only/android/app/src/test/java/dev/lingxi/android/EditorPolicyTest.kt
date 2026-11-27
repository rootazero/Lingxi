package dev.lingxi.android

import android.text.InputType
import android.view.inputmethod.EditorInfo
import org.junit.Assert.assertEquals
import org.junit.Test

class EditorPolicyTest {
    @Test fun ordinaryTextCanCompose() {
        assertEquals(EditorPolicy(true, true), EditorPolicy.from(InputType.TYPE_CLASS_TEXT, 0, true, true))
        assertEquals(EditorPolicy(true, false), EditorPolicy.from(InputType.TYPE_CLASS_TEXT, 0, true, false))
    }

    @Test fun noPersonalizedLearningKeepsComposition() {
        assertEquals(EditorPolicy(true, false), EditorPolicy.from(
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE,
            EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING, true, true,
        ))
    }

    @Test fun passwordAndUnknownTypesPassThrough() {
        for (type in listOf(
            InputType.TYPE_NULL,
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD,
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD,
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD,
            InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD,
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS,
        )) {
            assertEquals(EditorPolicy(false, false), EditorPolicy.from(type, 0, true, true))
        }
        assertEquals(EditorPolicy(false, false), EditorPolicy.from(InputType.TYPE_CLASS_TEXT, 0, false, true))
    }
}
