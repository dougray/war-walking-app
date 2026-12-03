package com.warwalking.app.routes

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OverpassCacheTest {
    @Test fun runtimeErrorsAndEmptyRepliesAreNotCached() {
        val err = """{"version":0.6,"elements":[],"remark":"runtime error: Query timed out in \"query\" at line 1 after 26 seconds."}"""
        assertFalse(OverpassParser.cacheable(err))
        assertTrue(OverpassParser.runtimeError(err)!!.startsWith("runtime error"))
        assertFalse(OverpassParser.cacheable("""{"elements":[]}"""))
        assertNull(OverpassParser.runtimeError("""{"elements":[]}"""))
        // Partial result with a remark: not cached, but not an error either.
        val partial = """{"elements":[{"type":"way","id":1}],"remark":"runtime error: out of memory"}"""
        assertFalse(OverpassParser.cacheable(partial))
        assertNull(OverpassParser.runtimeError(partial))
        assertTrue(OverpassParser.cacheable("""{"elements":[{"type":"way","id":1}]}"""))
        assertEquals(false, OverpassParser.cacheable("not json"))
    }
}
