package com.warwalking.app.share

import com.warwalking.app.ui.introPages
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class IntroTest {
    @Test fun threePagesWithPlainPromises() {
        assertEquals(3, introPages.size)
        val all = introPages.joinToString(" ") { it.title }.lowercase()
        assertTrue("listens only" in all)
        assertTrue("stays on your phone" in all)
    }
}
