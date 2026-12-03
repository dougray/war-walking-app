package com.warwalking.app.map

import org.junit.Assert.assertEquals
import org.junit.Test

class CoordFormatTest {
    @Test fun dmmMatchesSpecExample() {
        // 30°16.742' N, 97°44.318' W
        val lat = 30 + 16.742 / 60
        val lon = -(97 + 44.318 / 60)
        assertEquals("N 30°16.742' W097°44.318'", CoordFormat.dmm(lat, lon))
    }

    @Test fun dmmPadsAndHandlesSouthEast() {
        assertEquals("S 05°03.000' E002°00.600'", CoordFormat.dmm(-(5 + 3.0 / 60), 2.01))
    }

    @Test fun dmmCarriesRoundedMinutesIntoDegrees() {
        // 59.99996' rounds to 60.000' -> next degree.
        assertEquals("N 11°00.000' E000°00.000'", CoordFormat.dmm(10 + 59.99996 / 60, 0.0))
    }

    @Test fun decimalFiveDecimals() {
        assertEquals("30.27903, -97.73863", CoordFormat.decimal(30.279033, -97.738633))
        assertEquals(CoordFormat.decimal(1.0, 2.0), CoordFormat.format(1.0, 2.0, CoordStyle.DECIMAL))
    }

    @Test fun accuracyCompassSpeed() {
        assertEquals("± 4 m", CoordFormat.accuracy(4.4))
        assertEquals("± 13 ft", CoordFormat.accuracy(4.0, miles = true))
        assertEquals("± ?", CoordFormat.accuracy(null))
        assertEquals("N", CoordFormat.compass(359.0))
        assertEquals("NE", CoordFormat.compass(40.0))
        assertEquals("W", CoordFormat.compass(-90.0))
        assertEquals("5.0 km/h", CoordFormat.speed(1.3889, miles = false))
        assertEquals("3.1 mph", CoordFormat.speed(1.3889, miles = true))
    }
}
