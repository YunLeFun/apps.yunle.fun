package `fun`.yunle.apps.home

import org.junit.Assert.*
import org.junit.Test

class BrowsingHistoryTest {
    @Test fun detailVisitsAreLocalBoundedAndPausable() {
        val history = (0..100).fold(BrowsingHistory()) { h, i -> h.visit(i.toString()) }.visit("10")
        assertEquals(100, history.ids.size)
        assertFalse("0" in history.ids)
        assertEquals("10", history.ids.first())
        val paused = BrowsingHistory.decode(history.copy(paused = true).encode())
        assertEquals(paused, paused.visit("new"))
        assertFalse("10" in paused.remove("10").ids)
        assertEquals(BrowsingHistory(paused = true), paused.clear())
        assertEquals(3, listOf(null, "guest", "bob").map { BrowsingHistory.key(it) }.distinct().size)
    }
}
