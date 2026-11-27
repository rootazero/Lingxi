package dev.lingxi.android

import org.json.JSONArray
import org.json.JSONObject
import java.io.File

internal const val MAX_RELEASE_RESOURCES = 64

internal data class DistributionReceipt(
    val id: String,
    val relativePath: String,
    val sha256: String,
    val size: Long,
    val modifiedSeconds: Long,
    val modifiedNanoseconds: Long,
    val sidecarRole: Long,
) {
    fun json() = JSONObject()
        .put("id", id)
        .put("path", relativePath)
        .put("sha256", sha256)
        .put("size", size)
        .put("modifiedSeconds", modifiedSeconds)
        .put("modifiedNanoseconds", modifiedNanoseconds)
        .put("sidecarRole", sidecarRole)

    companion object {
        fun read(root: File): List<DistributionReceipt> {
            val array = JSONArray(File(root, "receipts.json").readText())
            require(array.length() in 1..MAX_RELEASE_RESOURCES)
            return List(array.length()) { index ->
                val record = array.getJSONObject(index)
                val relative = record.getString("path")
                require(relative.split('/').all { component ->
                    component.matches(Regex("[A-Za-z0-9_.-]+")) && component != "." && component != ".."
                })
                DistributionReceipt(record.getString("id"), relative, record.getString("sha256"),
                    record.getLong("size"), record.getLong("modifiedSeconds"),
                    record.getLong("modifiedNanoseconds"), record.getLong("sidecarRole"))
            }
        }
    }
}
