package com.warwalking.app

import android.content.SharedPreferences
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class SecurePrefsTest {
    private val deleted = mutableListOf<String>()
    private var keyDrops = 0

    private fun open(file: String, create: () -> SharedPreferences) =
        SecurePrefs.openWith(file, create, deleteFile = { deleted += it }, dropMasterKey = { keyDrops++ })

    private fun broken(): SharedPreferences = throw SecurityException("no keystore")

    @Test fun `a healthy store is returned and any old plain file is removed`() {
        val healthy = MemoryPrefs()
        assertSame(healthy, open("healthy") { healthy })
        assertEquals(listOf("healthy_fallback"), deleted)
        assertEquals(0, keyDrops)
    }

    @Test fun `when encryption keeps failing the keys stay in memory`() {
        val prefs = open("dead", ::broken)
        assertTrue(prefs is MemoryPrefs)
        assertEquals(1, keyDrops)
        assertTrue("dead_fallback" in deleted)
    }

    @Test fun `the in-memory store is the same one for the whole process`() {
        open("again", ::broken).edit().putString("token", "abc").apply()
        assertEquals("abc", open("again", ::broken).getString("token", null))
    }

    @Test fun `memory store removes, clears and reads like SharedPreferences`() {
        val p = MemoryPrefs()
        p.edit().putString("a", "1").putLong("b", 2L).apply()
        assertEquals(2L, p.getLong("b", 0L))
        p.edit().remove("a").putString("b", null).apply()
        assertNull(p.getString("a", null))
        assertEquals(0L, p.getLong("b", 0L))
        p.edit().putString("old", "x").apply()
        // clear() applies before the puts of the same edit, whatever order they were called in.
        p.edit().putString("new", "y").clear().commit()
        assertEquals(mapOf("new" to "y"), p.all)
    }
}
