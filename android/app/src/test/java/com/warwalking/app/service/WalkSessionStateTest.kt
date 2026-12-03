package com.warwalking.app.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WalkSessionStateTest {
    @Test
    fun `a result is shown once then consumed`() {
        WalkSessionState.publishResult("Walk saved.")
        val result = WalkSessionState.result.value!!
        assertEquals("Walk saved.", result.message)
        WalkSessionState.consumeResult(result.id)
        assertNull(WalkSessionState.result.value)
    }

    @Test
    fun `consuming a stale id keeps a newer result`() {
        WalkSessionState.publishResult("first")
        val first = WalkSessionState.result.value!!
        Thread.sleep(1)
        WalkSessionState.publishResult("second")
        WalkSessionState.consumeResult(first.id)
        assertEquals("second", WalkSessionState.result.value?.message)
        WalkSessionState.consumeResult(WalkSessionState.result.value!!.id)
    }

    @Test
    fun `walk status survives independently of any screen`() {
        WalkSessionState.update { WalkStatus(phase = WalkPhase.WALKING, apCount = 7, liveSteps = 120) }
        // A recreated Activity simply re-reads the same process-level state.
        val reread = WalkSessionState.status.value
        assertEquals(WalkPhase.WALKING, reread.phase)
        assertEquals(7, reread.apCount)
        WalkSessionState.update { WalkStatus() }
    }
}
