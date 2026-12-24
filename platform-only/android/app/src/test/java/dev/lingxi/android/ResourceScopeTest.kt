package dev.lingxi.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.EOFException
import java.io.FileNotFoundException
import java.io.IOException
import java.net.ConnectException
import java.net.ProtocolException
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import javax.net.ssl.SSLHandshakeException

/** Hand-written copies of distribution/fixtures/resource-scope/cases.json; org.json is a stub here. */
class ResourceScopeTest {
    private fun resource(id: String, kind: String, vararg dependencies: String) =
        ScopeResource(id, kind, dependencies.toList())

    private val officialBase = listOf(
        resource("official-base", "base", "base-license"),
        resource("official-domain", "extension", "base-license"),
        resource("base-license", "license"),
    )
    private val wanxiang = listOf(
        resource("wanxiang", "auxiliary", "wanxiang-metadata", "wanxiang-license"),
        resource("wanxiang-metadata", "metadata", "wanxiang-license"),
        resource("wanxiang-license", "license"),
    )
    private val officialDefaults = listOf("official-base", "official-domain")
    private val officialRequired =
        setOf("base-license", "official-base", "official-domain", "wanxiang-license", "wanxiang-metadata")

    private fun verify(
        defaults: List<String>, resources: List<ScopeResource>, wanted: List<String>,
        required: Set<String>, optional: Set<String>, expected: Set<String>,
    ) {
        val scope = ResourceScope(defaults, resources)
        assertEquals("required", required, scope.required)
        assertEquals("optional", optional, scope.optional)
        assertEquals("expected", expected, scope.expected(wanted))
    }

    @Test fun excludedExtensionsAreThoseNotRecordedOrWithoutFile() {
        val scope = ResourceScope(
            listOf("official-base"),
            listOf(
                resource("official-base", "base", "base-license"),
                resource("base-license", "license"),
                resource("absent", "extension"),
                resource("installed", "extension"),
                resource("lost", "extension"),
                resource("unrecorded", "extension"),
                resource("moqi", "auxiliary"),
                resource("wubi", "wubi86"),
            ),
        )
        assertEquals(
            listOf("absent", "lost", "unrecorded"),
            scope.excludedExtensions(setOf("official-base", "installed", "lost"),
                setOf("installed", "unrecorded")::contains),
        )
    }

    @Test fun onlyConnectionFailuresCountAsNetworkProblems() {
        listOf(
            ConnectException(), SocketTimeoutException(), UnknownHostException(), SSLHandshakeException("handshake"),
            SocketException("Connection reset"), ProtocolException("unexpected end of stream"),
            IOException("unexpected end of stream", EOFException()),
        ).forEach { assertTrue(it.toString(), isNetworkFailure(it)) }
        listOf(
            IOException("write failed: ENOSPC"), FileNotFoundException("open failed: EACCES"), IllegalStateException(),
        ).forEach { assertFalse(it.toString(), isNetworkFailure(it)) }
    }

    @Test fun noWanted() = verify(
        officialDefaults, officialBase + wanxiang, emptyList(),
        officialRequired, setOf("wanxiang"), officialRequired,
    )

    @Test fun oneTable() = verify(
        officialDefaults, officialBase + wanxiang, listOf("wanxiang"),
        officialRequired, setOf("wanxiang"), officialRequired + "wanxiang",
    )

    @Test fun optionalDependency() = verify(
        officialDefaults,
        officialBase + resource("extra-domain", "extension", "base-license") +
            resource("wanxiang", "auxiliary", "wanxiang-metadata", "wanxiang-license", "extra-domain") +
            wanxiang.drop(1),
        listOf("wanxiang"),
        officialRequired, setOf("extra-domain", "wanxiang"), officialRequired + "wanxiang" + "extra-domain",
    )

    @Test fun unknownWantedIsIgnored() = verify(
        officialDefaults, officialBase + wanxiang, listOf("not-in-manifest"),
        officialRequired, setOf("wanxiang"), officialRequired,
    )

    @Test fun legacyDefaultAuxiliaryIsRequired() {
        val all = setOf("base-license", "builtin-strokes", "builtin-strokes-license",
            "builtin-strokes-metadata", "official-base")
        verify(
            listOf("official-base", "builtin-strokes"),
            listOf(
                resource("official-base", "base", "base-license"),
                resource("base-license", "license"),
                resource("builtin-strokes", "auxiliary", "builtin-strokes-metadata", "builtin-strokes-license"),
                resource("builtin-strokes-metadata", "metadata", "builtin-strokes-license"),
                resource("builtin-strokes-license", "license"),
            ),
            emptyList(), all, emptySet(), all,
        )
    }

    @Test fun wubiIsOptional() = verify(
        listOf("official-base"),
        listOf(
            resource("official-base", "base", "base-license"),
            resource("base-license", "license"),
            resource("official-wubi86", "wubi86", "base-license"),
        ),
        emptyList(),
        setOf("base-license", "official-base"), setOf("official-wubi86"), setOf("base-license", "official-base"),
    )

    @Test fun undownloadedSidecarsStayOptional() {
        val required = setOf("base-license", "moqi-license", "moqi-metadata", "official-base")
        verify(
            listOf("official-base"),
            listOf(
                resource("official-base", "base", "base-license"),
                resource("base-license", "license"),
                resource("moqi", "auxiliary", "moqi-metadata", "moqi-license"),
                resource("moqi-metadata", "metadata", "moqi-license"),
                resource("moqi-license", "license"),
            ),
            emptyList(), required, setOf("moqi"), required,
        )
    }
}
