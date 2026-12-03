package com.warwalking.app.network

import java.io.IOException

/** A non-2xx reply from api.wigle.net. The raw body is kept for logs, never shown. */
class WigleHttpException(val code: Int, val body: String?) : Exception("WiGLE HTTP $code")

/**
 * A 2xx upload reply that doesn't prove WiGLE took the file: `success:false`,
 * or no transaction id. [serverMessage] is WiGLE's own text (shown, trimmed).
 */
class WigleRejectedException(val serverMessage: String?) : Exception("WiGLE rejected the upload")

/** Checks an upload reply: the transaction id, or why it isn't an accepted upload. */
fun acceptedTransId(response: WigleUploadResponse): Result<String> {
    if (response.success == false) {
        return Result.failure(WigleRejectedException(response.message ?: response.warning))
    }
    val id = response.transactionId()
        ?: return Result.failure(WigleRejectedException(response.message ?: response.warning))
    return Result.success(id)
}

/** Turns a WiGLE/network failure into a sentence that says what to do next. */
fun friendlyWigleMessage(error: Throwable): String = when {
    error is WigleRejectedException ->
        "WiGLE didn't accept the file" +
            (error.serverMessage?.trim()?.takeIf { it.isNotEmpty() }?.let { ": ${it.take(200)}" } ?: ".")
    error is WigleHttpException && (error.code == 401 || error.code == 403) ->
        "WiGLE didn't accept that API Name/Token. Copy both again from wigle.net > Account > API."
    error is WigleHttpException && error.code == 429 ->
        "WiGLE is limiting requests right now. Try again in a few minutes."
    error is WigleHttpException && error.code >= 500 ->
        "WiGLE is having trouble. Try again later."
    error is WigleHttpException ->
        "WiGLE couldn't process that request (error ${error.code}). Try again later."
    error is IOException ->
        "Can't reach WiGLE. Check your connection and try again."
    else ->
        "Something went wrong talking to WiGLE. Try again later."
}
