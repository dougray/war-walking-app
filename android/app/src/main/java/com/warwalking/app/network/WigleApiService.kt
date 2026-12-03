package com.warwalking.app.network

import okhttp3.MultipartBody
import retrofit2.Response
import retrofit2.http.GET
import retrofit2.http.Header
import retrofit2.http.Multipart
import retrofit2.http.POST
import retrofit2.http.Part
import retrofit2.http.Query

/** Direct client for api.wigle.net - no backend in between. Every call takes
 *  its own Basic Auth header since credentials are per-user, not global. */
interface WigleApiService {

    @GET("api/v2/profile/user")
    suspend fun getProfile(@Header("Authorization") auth: String): Response<WigleProfileResponse>

    @GET("api/v2/stats/user")
    suspend fun getUserStats(@Header("Authorization") auth: String): Response<WigleUserStatsResponse>

    @Multipart
    @POST("api/v2/file/upload")
    suspend fun uploadFile(
        @Header("Authorization") auth: String,
        @Part file: MultipartBody.Part
    ): Response<WigleUploadResponse>

    @GET("api/v2/file/transactions")
    suspend fun getTransactions(
        @Header("Authorization") auth: String,
        @Query("pagestart") pageStart: Int = 0,
        @Query("pageend") pageEnd: Int = 100,
    ): Response<WigleTransactionsResponse>

    /** Free-tier search; daily limits apply (HTTP 429 when used up). */
    @GET("api/v2/network/search")
    suspend fun searchNetworks(
        @Header("Authorization") auth: String,
        @Query("latrange1") latRange1: Double,
        @Query("latrange2") latRange2: Double,
        @Query("longrange1") lonRange1: Double,
        @Query("longrange2") lonRange2: Double,
        @Query("resultsPerPage") resultsPerPage: Int = 100,
    ): Response<WigleSearchResponse>
}
