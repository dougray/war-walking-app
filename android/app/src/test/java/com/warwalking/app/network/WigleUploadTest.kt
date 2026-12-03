package com.warwalking.app.network

import com.google.gson.Gson
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WigleUploadTest {
    private fun parse(json: String) = Gson().fromJson(json, WigleUploadResponse::class.java)

    @Test fun acceptedWithTransIdInResults() {
        // The shape WiGLE's own Android app parses (UploadReseponse).
        val r = parse("""{"success":true,"warning":null,"observer":"me","results":{"timeTaken":"1","filesize":10,"filename":"warwalk_1.csv","transids":[{"file":"warwalk_1.csv","size":10,"transId":"20261110-00042"}]}}""")
        assertEquals("20261110-00042", acceptedTransId(r).getOrNull())
    }

    @Test fun acceptedWithTopLevelTransId() {
        assertEquals("20261110-00001", acceptedTransId(parse("""{"success":true,"transid":"20261110-00001"}""")).getOrNull())
    }

    @Test fun successFalseIsAFailureWithItsMessage() {
        val r = acceptedTransId(parse("""{"success":false,"message":"File format not recognized"}"""))
        val e = r.exceptionOrNull()
        assertTrue(e is WigleRejectedException)
        val msg = friendlyWigleMessage(e!!)
        assertTrue(msg, msg.contains("File format not recognized"))
        assertTrue(msg.startsWith("WiGLE didn't accept the file"))
    }

    @Test fun noTransIdIsAFailure() {
        assertTrue(acceptedTransId(parse("""{"success":true}""")).exceptionOrNull() is WigleRejectedException)
        assertTrue(acceptedTransId(parse("""{}""")).exceptionOrNull() is WigleRejectedException)
        assertEquals("WiGLE didn't accept the file.", friendlyWigleMessage(WigleRejectedException(null)))
    }

    @Test fun earlierUploadFoundByFileName() {
        val log = Gson().fromJson(
            """{"success":true,"results":[{"transid":"20261110-00007","fileName":"warwalk_99.csv","status":"D"},{"transid":"20261110-00008","fileName":"other.csv"}]}""",
            WigleTransactionsResponse::class.java,
        )
        assertEquals("20261110-00007", log.transidForFile("warwalk_99.csv"))
        assertNull(log.transidForFile("warwalk_100.csv"))
    }
}
