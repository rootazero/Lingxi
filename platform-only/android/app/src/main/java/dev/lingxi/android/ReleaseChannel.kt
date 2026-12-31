package dev.lingxi.android

/** One published version in the channel. Plain Kotlin so that host unit tests can run the choice. */
internal data class ChannelRelease(val series: String, val releaseId: String, val capabilities: Map<String, Int>)

/** The same set as the Apple and Windows clients. Android has no Wubi scheme, so it skips those releases. */
private val SUPPORTED_CAPABILITIES = mapOf("lx" to 1, "english" to 1, "emoji" to 1, "auxiliary" to 1, "lexical_tables" to 1)

/** The newest release this client can read, whatever its series is called. */
internal fun compatibleRelease(releases: List<ChannelRelease>, withdrawn: Set<String>): ChannelRelease? =
    releases.filter { release ->
        release.releaseId !in withdrawn && "lx" in release.capabilities &&
            release.capabilities.all { (name, version) -> version in 1..(SUPPORTED_CAPABILITIES[name] ?: 0) }
    }.maxWithOrNull { left, right -> compareReleaseIds(left.releaseId, right.releaseId) }

/** Why [compatibleRelease] found nothing. Only a release that is still offered can need a newer app. */
internal fun noReleaseMessage(releases: List<ChannelRelease>, withdrawn: Set<String>): String =
    if (releases.any { it.releaseId !in withdrawn }) "当前通道没有兼容的词库版本"
    else "暂时没有可用的词库版本，请稍后重试"

private fun compareReleaseIds(left: String, right: String): Int =
    releaseOrder(left).zip(releaseOrder(right)) { a, b -> a.compareTo(b) }.firstOrNull { it != 0 } ?: 0

/**
 * `26.12.28` and the older `2026.12.27.1` as year, month, day and number, so that the first is newer.
 */
private fun releaseOrder(id: String): List<Long> {
    val parts = id.split('.').map { it.toLongOrNull() ?: 0 }
    return listOf(parts[0] % 100) + parts.drop(1) + if (parts.size == 3) listOf(1L) else emptyList()
}
