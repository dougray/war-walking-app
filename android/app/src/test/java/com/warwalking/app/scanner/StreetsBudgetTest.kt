package com.warwalking.app.scanner

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class StreetsBudgetTest {
    /** 250 + 250 six-point lines at full precision: well over 64 KB unbudgeted. */
    private fun lines(offset: Double) = (0 until 250).map { i ->
        (0 until 6).map { j -> (30.123456789 + offset + i * 0.000731 + j * 0.0001234567) to (-97.987654321 - i * 0.000613 - j * 0.0001111) }
    }

    @Test fun fitsInOneLineOf32KbDroppingTheFarthest() {
        val scanned = lines(0.0)
        val fresh = lines(0.5)
        val cmd = StreetsBudget.fit(scanned, fresh)
        val size = cmd.toJson().toByteArray().size + 1
        assertTrue("size $size", size <= StreetsBudget.MAX_BYTES)
        assertTrue(cmd.scanned.isNotEmpty() && cmd.fresh.isNotEmpty())
        // Nearest first: what is kept is a prefix.
        assertEquals(scanned.take(cmd.scanned.size), cmd.scanned)
        assertEquals(fresh.take(cmd.fresh.size), cmd.fresh)
        // Coordinates go out rounded to 5 decimals.
        assertTrue(cmd.toJson().contains("30.12346"))
    }

    @Test fun smallSetsAreUntouched() {
        val cmd = StreetsBudget.fit(lines(0.0).take(3), lines(0.1).take(2))
        assertEquals(3, cmd.scanned.size)
        assertEquals(2, cmd.fresh.size)
    }
}
