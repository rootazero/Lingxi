package dev.lingxi.testeditor

import android.app.Activity
import android.os.Bundle
import android.text.InputType
import android.view.View
import android.view.WindowInsets
import android.view.autofill.AutofillValue
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView

/** Independent Android editor package for the debug IME acceptance flow. */
class TestEditorActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val rows = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            isFocusableInTouchMode = true
            setOnApplyWindowInsetsListener { view, insets ->
                @Suppress("DEPRECATION")
                view.setPadding(16, insets.systemWindowInsetTop + 8, 16, insets.systemWindowInsetBottom)
                WindowInsets.CONSUMED
            }
        }
        fun field(label: String, type: Int, flags: Int = 0): EditText {
            val caption = TextView(this).apply { text = label }
            val editor = object : EditText(this) {
                private var fills = 0

                override fun autofill(value: AutofillValue) {
                    super.autofill(value)
                    caption.contentDescription = "$label autofill calls ${++fills}"
                }
            }.apply {
                id = View.generateViewId()
                hint = label
                contentDescription = label
                inputType = type
                when (type) {
                    InputType.TYPE_CLASS_TEXT -> setAutofillHints(View.AUTOFILL_HINT_USERNAME)
                    InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD ->
                        setAutofillHints(View.AUTOFILL_HINT_PASSWORD)
                }
                imeOptions = EditorInfo.IME_ACTION_DONE or flags
                setSingleLine(true)
            }
            rows.addView(caption.apply { labelFor = editor.id })
            rows.addView(editor)
            return editor
        }
        val first = field("First editor", InputType.TYPE_CLASS_TEXT)
        rows.addView(Button(this).apply {
            text = "Restart first editor"
            contentDescription = text
            isFocusable = false
            setOnClickListener { getSystemService(InputMethodManager::class.java).restartInput(first) }
        })
        field("Second editor", InputType.TYPE_CLASS_TEXT, EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING)
        field("Password editor", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD)
        field("Numeric editor", InputType.TYPE_CLASS_NUMBER)
        setContentView(rows)
        rows.requestFocus()
    }
}
