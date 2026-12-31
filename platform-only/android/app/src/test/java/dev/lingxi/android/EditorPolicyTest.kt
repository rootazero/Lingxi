package dev.lingxi.android

import android.text.InputType
import android.view.inputmethod.EditorInfo
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class EditorPolicyTest {
    @Test fun ordinaryTextCanCompose() {
        assertEquals(EditorPolicy(true, true, true, true, true),
            EditorPolicy.from(InputType.TYPE_CLASS_TEXT, 0, true, true))
        assertEquals(EditorPolicy(true, false, true, true, true),
            EditorPolicy.from(InputType.TYPE_CLASS_TEXT, 0, true, false))
    }

    @Test fun noPersonalizedLearningKeepsComposition() {
        assertEquals(EditorPolicy(true, false, true, false, false), EditorPolicy.from(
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
        )) {
            assertEquals(EditorPolicy(false, false, false, false, false),
                EditorPolicy.from(type, 0, true, true))
        }
        assertEquals(EditorPolicy(false, false, false, false, false),
            EditorPolicy.from(InputType.TYPE_CLASS_TEXT, 0, false, true))
    }

    @Test fun nonComposingTextFieldsStillAcceptDictation() {
        for (variation in listOf(
            InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS,
            InputType.TYPE_TEXT_VARIATION_URI,
            InputType.TYPE_TEXT_VARIATION_SHORT_MESSAGE,
        )) {
            assertEquals(EditorPolicy(false, false, true, false, false),
                EditorPolicy.from(InputType.TYPE_CLASS_TEXT or variation, 0, true, true))
        }
        assertEquals(EditorPolicy(false, false, false, false, false),
            EditorPolicy.from(InputType.TYPE_CLASS_PHONE, 0, true, true))
    }

    @Test fun previewAndInlineNeedAPlainTextField() {
        val policy = EditorPolicy.from(InputType.TYPE_CLASS_TEXT, 0, true, true)
        assertTrue(policy.canPreview)
        assertTrue(policy.canInlineSuggest)
    }

    @Test fun learningSwitchDoesNotStandInForFieldPrivacy() {
        // 用户关闭学习不是字段隐私：普通文本仍然可以预览按键气泡。
        val policy = EditorPolicy.from(InputType.TYPE_CLASS_TEXT, 0, true, false)
        assertTrue(policy.canPreview)
        assertTrue(policy.canInlineSuggest)
    }

    @Test fun privacySignalsBlockPreviewAndInline() {
        for (type in listOf(
            InputType.TYPE_NULL,
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD,
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD,
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD,
            InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD,
        )) {
            val policy = EditorPolicy.from(type, 0, true, true)
            assertFalse(policy.canPreview)
            assertFalse(policy.canInlineSuggest)
        }
        val flagged = EditorPolicy.from(InputType.TYPE_CLASS_TEXT,
            EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING, true, true)
        assertFalse(flagged.canPreview)
        assertFalse(flagged.canInlineSuggest)
        val unknown = EditorPolicy.from(InputType.TYPE_CLASS_TEXT, 0, false, true)
        assertFalse(unknown.canPreview)
        assertFalse(unknown.canInlineSuggest)
    }

    @Test fun privacyNeverChangesExistingPermissions() {
        // 隐私判定只影响气泡和内联建议，不改已有的输入、学习和语音许可。
        val policy = EditorPolicy.from(
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD, 0, true, true)
        assertFalse(policy.canCompose)
        assertFalse(policy.canLearn)
        assertFalse(policy.canDictate)
        assertFalse(policy.canPreview)
        assertFalse(policy.canInlineSuggest)
    }
}
