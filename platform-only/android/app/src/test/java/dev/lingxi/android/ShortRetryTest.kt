package dev.lingxi.android

import java.net.ConnectException
import java.net.UnknownHostException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class ShortRetryTest {
    private var now = 0L
    private val waits = mutableListOf<Long>()
    private var tries = 0

    /** Fails with [errors] in turn, each after [millis], then answers. */
    private fun ask(vararg errors: Exception, millis: Long = 0): String =
        withShortRetry({ now }, { waits += it; now += it }) {
            now += millis
            errors.getOrNull(tries++)?.let { throw it }
            "answer"
        }

    private fun busy(retryAfter: Long? = null) = ServerBusyException(503, retryAfter)

    @Test fun briefFailuresAreRetried() {
        assertEquals("answer", ask(busy(0), ConnectException(), busy()))
        assertEquals(listOf(1_000L, 2_000L, 4_000L), waits)
    }

    @Test fun theFourthFailureIsReported() {
        val error = assertThrows(ServerBusyException::class.java) { ask(busy(), busy(), busy(), busy()) }
        assertEquals("词库服务返回 HTTP 503", error.message)
        assertEquals(4, tries)
    }

    @Test fun aLongerWaitAskedByTheServerIsKept() {
        assertEquals("answer", ask(busy(5)))
        assertEquals(listOf(5_000L), waits)
    }

    @Test fun failuresThatWillNotPassInSecondsAreReportedAtOnce() {
        for (error in listOf(busy(3_600), UnknownHostException(), ResourceException("词库服务返回 HTTP 429"))) {
            tries = 0
            assertThrows(error.javaClass) { ask(error) }
            assertEquals(1, tries)
        }
        tries = 0
        assertThrows(ConnectException::class.java) { ask(ConnectException(), millis = 15_000) }
        assertEquals(1, tries)
        assertEquals(emptyList<Long>(), waits)
    }
}
