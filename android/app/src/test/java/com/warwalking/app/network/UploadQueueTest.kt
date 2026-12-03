package com.warwalking.app.network

import com.warwalking.app.data.WalkSessionEntity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class UploadQueueTest {
    private fun w(id: Long, csv: String? = null, err: String? = null, trans: String? = null, newToWigle: Int? = null, aps: Int = 10, start: Long = id) =
        WalkSessionEntity(id = id, startTime = start, endTime = start + 1, stepsCounted = 0, apDiscovered = aps,
            csvPath = csv, syncError = err, wigleTransId = trans, newToWigle = newToWigle)

    @Test fun stateRules() {
        assertEquals(UploadState.PROCESSED, UploadQueue.state(w(1, trans = "t", newToWigle = 3), false, true))
        assertEquals(UploadState.UPLOADED, UploadQueue.state(w(1, trans = "t"), true, true))
        assertEquals(UploadState.UPLOADING, UploadQueue.state(w(1, csv = "f"), true, true))
        assertEquals(UploadState.FAILED, UploadQueue.state(w(1, csv = "f", err = "x"), false, false))
        assertEquals(UploadState.NEEDS_KEY, UploadQueue.state(w(1, csv = "f"), false, false))
        assertEquals(UploadState.WAITING, UploadQueue.state(w(1, csv = "f"), false, true))
        assertEquals(UploadState.NOTHING, UploadQueue.state(w(1, aps = 0), false, true))
        assertEquals(UploadState.NOT_KEPT, UploadQueue.state(w(1), false, true))
    }

    @Test fun summaryCountsAndUploadableOrder() {
        val sessions = listOf(
            w(1, csv = "a", err = "x", start = 300), w(2, csv = "b", start = 100), w(3, csv = "c", start = 200),
            w(4, trans = "t"), w(5, aps = 0),
        )
        val sum = UploadQueue.summary(sessions, setOf(3L), hasKey = true)
        assertEquals(1, sum.failed)
        assertEquals(1, sum.waiting)
        assertEquals(1, sum.uploading)
        assertEquals(2, sum.pending)
        assertEquals(listOf(2L, 1L), UploadQueue.uploadable(sessions, setOf(3L)).map { it.id })
        assertEquals(2, UploadQueue.summary(sessions, emptySet(), hasKey = false).needsKey)
        assertTrue(UploadQueue.summary(listOf(w(4, trans = "t")), emptySet(), true).isEmpty)
    }

    @Test fun trackerPreventsDoubleUploads() {
        assertTrue(UploadTracker.begin(99))
        assertEquals(false, UploadTracker.begin(99))
        UploadTracker.end(99)
        assertTrue(UploadTracker.begin(99))
        UploadTracker.end(99)
    }
}
