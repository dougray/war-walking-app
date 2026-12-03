package com.warwalking.app.network

import com.google.gson.annotations.SerializedName

data class WigleProfileResponse(
    val success: Boolean = true,
    val userid: String? = null,
    val email: String? = null
)

data class WigleUserStatsResponse(
    val success: Boolean = true,
    @SerializedName("imageBadgeUrl") val imageBadgeUrl: String? = null,
    val rank: Int = 0,
    @SerializedName("monthRank") val monthRank: Int = 0,
    val user: String? = null,
    val statistics: WigleUserStandings? = null
)

data class WigleUserStandings(
    val rank: Int = 0,
    @SerializedName("monthRank") val monthRank: Int = 0,
    @SerializedName("userName") val userName: String? = null,
    @SerializedName("discoveredWiFiGPS") val discoveredWiFiGPS: Int = 0,
    @SerializedName("discoveredWiFi") val discoveredWiFi: Int = 0,
    @SerializedName("discoveredCellGPS") val discoveredCellGPS: Int = 0,
    @SerializedName("discoveredCell") val discoveredCell: Int = 0,
    @SerializedName("discoveredBtGPS") val discoveredBtGPS: Int = 0,
    @SerializedName("discoveredBt") val discoveredBt: Int = 0,
    @SerializedName("eventMonthCount") val eventMonthCount: Int = 0,
    @SerializedName("eventPrevMonthCount") val eventPrevMonthCount: Int = 0,
    @SerializedName("totalWiFiLocations") val totalWiFiLocations: Long = 0
)

/**
 * POST /api/v2/file/upload. WiGLE's reply (its Android app's `UploadReseponse`):
 * `{success, warning, observer, results: {timeTaken, filesize, filename,
 * transids: [{file, size, transId}]}}`; failures may carry `message`.
 * `success` is nullable: a 2xx without it is not proof of acceptance.
 */
data class WigleUploadResponse(
    val success: Boolean? = null,
    val transid: String? = null,
    val message: String? = null,
    val warning: String? = null,
    val results: WigleUploadResults? = null,
) {
    /** The transaction id WiGLE gave this file, wherever the reply put it. */
    fun transactionId(): String? =
        transid?.takeIf { it.isNotBlank() }
            ?: results?.transids?.firstNotNullOfOrNull { it.transId?.takeIf(String::isNotBlank) }
}

data class WigleUploadResults(
    val filename: String? = null,
    val transids: List<WigleUploadTransaction>? = null,
)

data class WigleUploadTransaction(
    val file: String? = null,
    val transId: String? = null,
)

/** GET /api/v2/file/transactions (TranslogResponse in WiGLE's published swagger). */
data class WigleTransactionsResponse(
    val success: Boolean = true,
    val results: List<WigleTransLog>? = null,
) {
    /** The transid of an earlier upload of [fileName], if WiGLE has one. */
    fun transidForFile(fileName: String): String? =
        results?.firstOrNull { it.fileName == fileName && !it.transid.isNullOrBlank() }?.transid
}

data class WigleTransLog(
    val transid: String? = null,
    /** The uploaded file's name (used to spot an upload that went through despite a failed reply). */
    val fileName: String? = null,
    val status: String? = null,
    val percentDone: Int? = null,
    val discoveredGps: Int? = null,
    val btDiscoveredGps: Int? = null,
)

/** GET /api/v2/network/search (NetSearchResponse). Only the fields route planning uses. */
data class WigleSearchResponse(
    val success: Boolean = true,
    val totalResults: Int = 0,
    val results: List<WigleSearchNetwork>? = null,
)

data class WigleSearchNetwork(
    val lastupdt: String? = null,
    val lasttime: String? = null,
)
