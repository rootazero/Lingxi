package dev.lingxi.android

import android.text.Selection
import android.text.SpannableStringBuilder
import android.view.View
import android.view.inputmethod.BaseInputConnection
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class InputConnectionAdapterTest {
    @Test fun commitReplacesOwnedComposition() = onMain {
        val editor = editor("前")
        val adapter = AndroidInputConnectionAdapter(editor, 1, 1)
        assertTrue(adapter.compose("ni"))
        assertEquals("前ni", editor.editable.toString())
        assertTrue(adapter.commit("你"))
        assertEquals("前你", editor.editable.toString())
    }

    @Test fun compositionInvalidatesOnExternalSelectionChange() = onMain {
        val editor = editor("前")
        val adapter = AndroidInputConnectionAdapter(editor, 1, 1)
        assertTrue(adapter.compose("ni"))
        assertFalse(adapter.updateSelection(0, 0, 1, 3))
    }

    @Test fun deletingSupplementaryCharacterPreservesSurrogatePairs() = onMain {
        val editor = editor("前😀")
        val adapter = AndroidInputConnectionAdapter(editor, 3, 3)
        assertTrue(adapter.deleteBackward())
        assertEquals("前", editor.editable.toString())
    }

    private fun onMain(block: () -> Unit) {
        InstrumentationRegistry.getInstrumentation().runOnMainSync(block)
    }

    private fun editor(value: String): BaseInputConnection {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        return object : BaseInputConnection(View(context), true) {
            val buffer = SpannableStringBuilder(value).apply { Selection.setSelection(this, length) }
            override fun getEditable() = buffer
        }
    }
}
