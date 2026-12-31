package dev.lingxi.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ReleaseChannelTest {
    private val plain = ChannelRelease("lx1", "2026.9.14.1", mapOf("lx" to 1, "english" to 1, "emoji" to 1))
    private val tables = ChannelRelease("lx1-tables", "2026.12.22.3", mapOf(
        "lx" to 1, "english" to 1, "emoji" to 1, "auxiliary" to 1, "lexical_tables" to 1,
    ))

    private fun choose(vararg releases: ChannelRelease, withdrawn: Set<String> = emptySet()) =
        compatibleRelease(releases.toList(), withdrawn)

    @Test fun releaseWithCodeTablesIsFoundWhateverItsSeries() {
        assertEquals(tables, choose(tables))
    }

    @Test fun newestReleaseWinsByNumberNotByOrderOrText() {
        assertEquals(tables, choose(plain, tables))
        assertEquals(tables, choose(tables, plain))
    }

    /** The "ascending" list of distribution/fixtures/release-id/cases.json; org.json is a stub here. */
    @Test fun shortIdsAreNewerThanTheLongOnesTheyReplaced() {
        val ascending = listOf("2026.11.13.1", "2026.12.27.1", "2026.12.27.2", "26.12.28",
            "27.3.1", "27.3.2", "27.3.10", "27.10.1")
        for ((older, newer) in ascending.zipWithNext { a, b -> plain.copy(releaseId = a) to tables.copy(releaseId = b) }) {
            assertEquals(newer, choose(older, newer))
            assertEquals(newer, choose(newer, older))
        }
    }

    @Test fun withdrawnReleaseFallsBackToTheNextOne() {
        assertEquals(plain, choose(tables, plain, withdrawn = setOf(tables.releaseId)))
        assertNull(choose(tables, withdrawn = setOf(tables.releaseId)))
    }

    @Test fun onlyAnOfferedReleaseCanNeedANewerApp() {
        val newer = tables.copy(releaseId = "2027.1.1.1", capabilities = tables.capabilities + ("lx" to 2))
        val withdrawn = setOf(tables.releaseId)
        assertEquals("当前通道没有兼容的词库版本", noReleaseMessage(listOf(newer, tables), withdrawn))
        assertEquals("暂时没有可用的词库版本，请稍后重试", noReleaseMessage(listOf(tables), withdrawn))
        assertEquals("暂时没有可用的词库版本，请稍后重试", noReleaseMessage(emptyList(), emptySet()))
    }

    @Test fun releaseNeedingSomethingUnsupportedIsSkipped() {
        val newer = "2027.1.1.1"
        val wubi = ChannelRelease("wubi86-v1", newer, tables.capabilities + ("wubi86" to 1))
        val format = tables.copy(releaseId = newer, capabilities = tables.capabilities + ("lx" to 2))
        val unknown = tables.copy(releaseId = newer, capabilities = tables.capabilities + ("future" to 1))
        val withoutLexicon = tables.copy(releaseId = newer, capabilities = mapOf("english" to 1))
        val malformed = tables.copy(releaseId = newer, capabilities = tables.capabilities + ("emoji" to 0))
        for (skipped in listOf(wubi, format, unknown, withoutLexicon, malformed)) {
            assertEquals(tables, choose(skipped, tables))
            assertNull(choose(skipped))
        }
    }
}
