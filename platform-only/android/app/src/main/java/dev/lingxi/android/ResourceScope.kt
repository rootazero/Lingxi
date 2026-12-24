package dev.lingxi.android

/*
 * Which resources of a release must be installed, with the same meaning as the Windows and Apple clients.
 * Plain Kotlin without org.json or Android so that host unit tests can run it.
 */

internal data class ScopeResource(val id: String, val kind: String, val dependencies: Collection<String>)

internal class ResourceScope(defaultIds: Collection<String>, private val resources: List<ScopeResource>) {
    private val byId = resources.associateBy { it.id }

    /** Default resources with their dependencies, plus every metadata and license file. */
    val required: Set<String> =
        closure(defaultIds + resources.filter { it.kind == "metadata" || it.kind == "license" }.map { it.id })

    val optional: Set<String> =
        resources.filter { it.kind in OPTIONAL_KINDS && it.id !in required }.map { it.id }.toSet()

    /** The IDs plus everything they depend on. IDs absent from this release are ignored. */
    fun closure(ids: Iterable<String>): Set<String> {
        val found = mutableSetOf<String>()
        val pending = ids.toMutableList()
        while (pending.isNotEmpty()) {
            val resource = byId[pending.removeAt(pending.lastIndex)] ?: continue
            if (found.add(resource.id)) pending.addAll(resource.dependencies)
        }
        return found
    }

    fun expected(wanted: Iterable<String>): Set<String> = required + closure(wanted)

    /** Published extensions the core has to be told are not installed: those without a receipt or a file. */
    fun excludedExtensions(recorded: Set<String>, hasFile: (String) -> Boolean): List<String> =
        resources.filter { it.kind == "extension" && (it.id !in recorded || !hasFile(it.id)) }.map { it.id }

    private companion object {
        val OPTIONAL_KINDS = setOf("extension", "auxiliary", "wubi86")
    }
}
