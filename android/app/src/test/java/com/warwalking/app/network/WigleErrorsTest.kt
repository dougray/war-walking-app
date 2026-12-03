package com.warwalking.app.network

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test
import java.net.UnknownHostException

class WigleErrorsTest {
    @Test
    fun `401 and 403 point at the API name and token`() {
        val expected = "WiGLE didn't accept that API Name/Token. Copy both again from wigle.net > Account > API."
        assertEquals(expected, friendlyWigleMessage(WigleHttpException(401, """{"success":false}""")))
        assertEquals(expected, friendlyWigleMessage(WigleHttpException(403, null)))
    }

    @Test
    fun `offline maps to a connection message`() {
        assertEquals(
            "Can't reach WiGLE. Check your connection and try again.",
            friendlyWigleMessage(UnknownHostException("Unable to resolve host \"api.wigle.net\""))
        )
    }

    @Test
    fun `server errors say try later`() {
        assertEquals("WiGLE is having trouble. Try again later.", friendlyWigleMessage(WigleHttpException(503, "down")))
    }

    @Test
    fun `raw response bodies never reach the user`() {
        val message = friendlyWigleMessage(WigleHttpException(400, """{"message":"secret internals"}"""))
        assertFalse(message.contains("secret internals"))
    }
}
