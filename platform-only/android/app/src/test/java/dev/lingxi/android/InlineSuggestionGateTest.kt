package dev.lingxi.android

import org.junit.Assert.assertTrue
import org.junit.Test

class InlineSuggestionGateTest {
    @Test fun responseWithoutRequestIsRejected() {
        val gate = InlineSuggestionGate()
        assertTrue(gate.accept(editor = 1L, connection = 1L, hasSuggestions = true) < 0)
    }

    @Test fun pairedResponseIsAccepted() {
        val gate = InlineSuggestionGate()
        gate.begin(editor = 1L, connection = 1L)
        assertTrue(gate.accept(editor = 1L, connection = 1L, hasSuggestions = true) > 0)
    }

    @Test fun emptyResponseIsRejected() {
        val gate = InlineSuggestionGate()
        gate.begin(editor = 1L, connection = 1L)
        assertTrue(gate.accept(editor = 1L, connection = 1L, hasSuggestions = false) < 0)
    }

    @Test fun anotherEditorGenerationRejectsTheOldResponse() {
        val gate = InlineSuggestionGate()
        gate.begin(editor = 1L, connection = 1L)
        assertTrue(gate.accept(editor = 2L, connection = 1L, hasSuggestions = true) < 0)
    }

    @Test fun anotherConnectionRejectsTheOldResponse() {
        val gate = InlineSuggestionGate()
        gate.begin(editor = 1L, connection = 1L)
        assertTrue(gate.accept(editor = 1L, connection = 2L, hasSuggestions = true) < 0)
    }

    @Test fun oneRequestAcceptsOneResponse() {
        val gate = InlineSuggestionGate()
        gate.begin(editor = 1L, connection = 1L)
        assertTrue(gate.accept(editor = 1L, connection = 1L, hasSuggestions = true) > 0)
        assertTrue(gate.accept(editor = 1L, connection = 1L, hasSuggestions = true) < 0)
    }

    @Test fun invalidateDropsThePendingRequest() {
        val gate = InlineSuggestionGate()
        gate.begin(editor = 1L, connection = 1L)
        gate.invalidate()
        assertTrue(gate.accept(editor = 1L, connection = 1L, hasSuggestions = true) < 0)
    }

    @Test fun aPendingInflationCannotSurviveInvalidationOrAnotherRequest() {
        for (transition in listOf<(InlineSuggestionGate) -> Unit>(
            { it.invalidate() }, { it.begin(1, 1) }, { it.accept(1, 1, false) }, { it.accept(1, 2, true) },
        )) {
            val gate = InlineSuggestionGate()
            gate.begin(1, 1)
            val accepted = gate.accept(1, 1, true)
            assertTrue(accepted > 0)
            transition(gate)
            assertTrue(gate.responseSequence() != accepted)
        }
    }

    @Test fun aNewRequestRetiresTheOldCallback() {
        val gate = InlineSuggestionGate()
        gate.begin(editor = 1L, connection = 1L)
        val first = gate.accept(editor = 1L, connection = 1L, hasSuggestions = true)
        gate.begin(editor = 1L, connection = 1L)
        val second = gate.accept(editor = 1L, connection = 1L, hasSuggestions = true)
        assertTrue(first != second)
        // 迟到的第一次回调序号已经过期。
        assertTrue(gate.responseSequence() == second)
    }
}
