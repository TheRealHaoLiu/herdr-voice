// What is read aloud and when. The queue's cases follow the Swift tests of SpeechQueue; the reader's follow
// what the phone app does in `speakPending` and `pump`.
package herdrvoice.core

import herdrvoice.core.SpeakingRules.Decision
import kotlinx.serialization.json.JsonObject
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class SpeechQueueTests {
    private fun item(t: String, n: Long) = SpeechQueue.Item(t, n, "$t $n")

    @Test fun linesAreReadInOrderAndAnAnnouncementGoesNext() {
        val q = SpeechQueue()
        q.add(item("a", 1), Decision.Speak)
        q.add(item("a", 2), Decision.Speak)
        q.add(item("b", 7), Decision.SpeakNext)
        q.add(item("a", 3), Decision.LeaveUnheard)
        q.add(item("a", 2), Decision.Speak)
        assertEquals(listOf(item("b", 7), item("a", 1), item("a", 2)), q.pending)
        assertEquals(item("b", 7), q.advance())
        q.add(item("b", 7), Decision.Speak)
        assertEquals(2, q.pending.size, "the line being read is not queued again")
        q.stop("a")
        assertEquals(item("b", 7), q.current)
        assertNull(q.advance())
        assertNull(q.current)
    }

    @Test fun anAnnouncementDoesNotPassEarlierLinesOfItsOwnThread() {
        val q = SpeechQueue()
        q.add(item("a", 1), Decision.Speak)
        q.add(item("a", 2), Decision.SpeakNext)
        q.add(item("a", 3), Decision.Speak)
        q.add(item("a", 4), Decision.SpeakNext)
        q.add(item("b", 7), Decision.SpeakNext)
        q.add(item("b", 9), Decision.SpeakNext)
        assertEquals(listOf(item("b", 7), item("b", 9), item("a", 1), item("a", 2), item("a", 3), item("a", 4)), q.pending)
        // b is opened while its announcements wait: its earlier lines go in front of them
        q.add(item("b", 5), Decision.Speak)
        q.add(item("b", 8), Decision.Speak)
        q.add(item("b", 10), Decision.Speak)
        assertEquals(listOf(5L, 7L, 8L, 9L, 1L, 2L, 3L, 4L, 10L), q.pending.map { it.seq })
    }

    @Test fun stoppingAThreadDropsItsLinesOnly() {
        val q = SpeechQueue()
        for (n in 1L..3L) q.add(item("a", n), Decision.Speak)
        q.add(item("b", 1), Decision.Speak)
        q.advance()
        q.stop("a")
        assertNull(q.current)
        assertEquals(listOf(item("b", 1)), q.pending)
        q.stopAll()
        assertTrue(q.pending.isEmpty())
    }
}

class ReaderTests {
    private val now = 1_790_000_000_000L
    private val nowS = now / 1000
    private fun thread(terminal: String, name: String = terminal) =
        AgentThread("core", terminal, name, "claude-code", "idle", null, null, null, null, emptyMap())
    private fun line(seq: Long, who: Who = Who.Agent, words: String = "line $seq", ago: Long = 1, from: String? = null) =
        RecordLine(seq, nowS - ago, who, if (who == Who.Me) "duo" else from, null, words)
    /** A note in which this device is there and the given threads were last spoken to from it. */
    private fun note(from: List<String> = listOf("t1", "t2"), heard: Map<String, Long> = emptyMap(), pin: Pin? = null, device: String = "duo"): JsonObject {
        var n = Note.touchDevice(Note.from(null), "duo", "Duo", now - 1000)
        n = Note.touchDevice(n, "phone", "Phone", now - 1000)
        for (t in from) n = Note.markFrom(n, t, device, now - 5000)
        for ((t, h) in heard) n = Note.markHeard(n, t, h)
        if (pin != null) n = Note.setPin(n, pin)
        return n
    }
    private fun Reader.all(): List<Utterance> = generateSequence { next() }.toList()

    @Test fun theSpeakingThreadsNewLinesAreReadInOrderAndOnlyOnce() {
        val r = Reader("duo")
        assertNull(r.open("core/t1"))
        val t1 = ThreadLines(thread("t1"), listOf(line(1), line(2)))
        val t2 = ThreadLines(thread("t2"), listOf(line(1)))
        assertEquals(emptyList(), r.consider(listOf(t1, t2), note(), now))
        assertEquals(listOf(1L, 2L), r.all().map { it.seq })
        assertEquals(emptyList(), r.consider(listOf(t1, t2), note(), now).also { assertNull(r.next()) })
        // A line that arrives later is read; what was read is not read again, even before the note says so.
        r.consider(listOf(t1.copy(lines = t1.lines + line(3)), t2), note(), now)
        val u = r.next()!!
        assertEquals(Utterance("core/t1", "core", "t1", 3, "line 3", "line 3", false, true), u)
        assertEquals(3, r.heard("core/t1"))
        assertEquals(0, r.unheardCount("core/t1"))
        assertEquals(1, r.unheardCount("core/t2"), "the other thread's line waits")
    }

    @Test fun linesBeforeThePersonsLatestMessageAreNeverRead() {
        val r = Reader("duo")
        r.open("core/t1")
        r.consider(listOf(ThreadLines(thread("t1"), listOf(line(1), line(2), line(3, Who.Me), line(4)))), note(), now)
        assertEquals(listOf(4L), r.all().map { it.seq })
    }

    @Test fun anAnnouncementInAnotherThreadIsReadNextWithItsNameAndShown() {
        val r = Reader("duo")
        r.open("core/t1")
        val t1 = ThreadLines(thread("t1"), listOf(line(1), line(2)))
        val t2 = ThreadLines(thread("t2", "build"), listOf(line(5, Who.Announce, "the build is done")))
        val banners = r.consider(listOf(t1, t2), note(), now)
        assertEquals(listOf(Banner("core/t2", 5, "build", "the build is done")), banners)
        val read = r.all()
        assertEquals(listOf("build. the build is done", "line 1", "line 2"), read.map { it.text })
        assertTrue(read[0].announcement && read[0].marksHeard)
        assertEquals(emptyList(), r.consider(listOf(t1, t2), note(), now), "shown once")
        assertNull(r.next())
    }

    @Test fun anAnnouncementDoesNotHideEarlierLinesOfItsThread() {
        val r = Reader("duo")
        r.open("core/t1")
        val t2 = ThreadLines(thread("t2"), listOf(line(3), line(4, Who.Announce, "done")))
        r.consider(listOf(ThreadLines(thread("t1"), emptyList()), t2), note(), now)
        val u = r.next()!!
        assertEquals(4, u.seq)
        assertFalse(u.marksHeard, "line 3 of that thread is still unheard")
        assertEquals(0, r.heard("core/t2"))
        assertEquals(2, r.unheardCount("core/t2"))
        assertNull(r.next(), "the announcement has finished")
        // Opening that thread reads both: the announcement was not marked, so it comes again, and as on the
        // phone an announcement goes first.
        r.open("core/t2")
        r.consider(listOf(t2), note(), now)
        assertEquals(listOf(4L, 3L), r.all().map { it.seq })
        assertEquals(0, r.unheardCount("core/t2"))
    }

    @Test fun anOldAnnouncementIsNotNews() {
        val r = Reader("duo")
        r.open("core/t1")
        val old = ThreadLines(thread("t2"), listOf(line(1, Who.Announce, "long ago", ago = 300), line(2, Who.Announce, "at first sight", ago = 30)))
        assertEquals(emptyList(), r.consider(listOf(old), note(), now))
        assertNull(r.next())
        // One that comes after the thread was first seen is read.
        val banners = r.consider(listOf(old.copy(lines = old.lines + line(3, Who.Announce, "fresh"))), note(), now)
        assertEquals(listOf(3L), banners.map { it.seq })
        assertEquals(listOf("t2. fresh"), r.all().map { it.text })
    }

    @Test fun onlyTheDeviceThatSpeaksForTheThreadReads() {
        val t1 = ThreadLines(thread("t1"), listOf(line(1)))
        // The thread was last spoken to from the phone.
        val elsewhere = Reader("duo").also { it.open("core/t1") }
        elsewhere.consider(listOf(t1), note(device = "phone"), now)
        assertNull(elsewhere.next())
        // Nobody spoke to it yet and nothing is pinned.
        val nobody = Reader("duo").also { it.open("core/t1") }
        nobody.consider(listOf(t1), note(from = emptyList()), now)
        assertNull(nobody.next())
        // Pinned to this device, it reads whoever spoke last.
        val pinned = Reader("duo").also { it.open("core/t1") }
        pinned.consider(listOf(t1), note(device = "phone", pin = Pin("duo", now)), now)
        assertEquals(listOf(1L), pinned.all().map { it.seq })
        // Once the thread follows this device, the line that waited is read.
        elsewhere.consider(listOf(t1), note(), now)
        assertEquals(listOf(1L), elsewhere.all().map { it.seq })
    }

    @Test fun mutedNothingIsReadAndUnmutingReadsWhatWaited() {
        val r = Reader("duo", muted = true)
        r.open("core/t1")
        val t1 = ThreadLines(thread("t1"), listOf(line(1), line(2)))
        val t2 = ThreadLines(thread("t2"), listOf(line(1, Who.Announce, "done")))
        assertEquals(1, r.consider(listOf(t1, t2), note(), now).size, "an announcement is still shown")
        assertNull(r.next())
        r.setMuted(false)
        r.consider(listOf(t1, t2), note(), now)
        assertEquals(listOf(1L, 2L), r.all().map { it.seq }, "the announcement was seen while muted and waits as unheard")
    }

    @Test fun openingAnotherThreadDropsWhatWaitedOfTheOldOne() {
        val r = Reader("duo")
        r.open("core/t1")
        val t1 = ThreadLines(thread("t1"), listOf(line(1), line(2), line(3)))
        val t2 = ThreadLines(thread("t2"), listOf(line(8)))
        r.consider(listOf(t1, t2), note(), now)
        assertEquals(1, r.next()?.seq)
        assertEquals("core/t1", r.open("core/t2"))
        assertNull(r.open("core/t2"))
        r.consider(listOf(t1, t2), note(), now)
        assertEquals(listOf("core/t2" to 8L), r.all().map { it.threadId to it.seq })
        assertEquals(2, r.unheardCount("core/t1"), "lines 2 and 3 were never started")
        // Back to the first thread: they are read now.
        r.open("core/t1")
        r.consider(listOf(t1, t2), note(), now)
        assertEquals(listOf(2L, 3L), r.all().map { it.seq })
    }

    @Test fun theNotesMarkFromAnotherDeviceCounts() {
        val r = Reader("duo")
        r.open("core/t1")
        r.consider(listOf(ThreadLines(thread("t1"), listOf(line(1), line(2), line(3)))), note(heard = mapOf("t1" to 2)), now)
        assertEquals(listOf(3L), r.all().map { it.seq })
    }

    @Test fun aRelayedLineSaysWhoItIsFrom() {
        val r = Reader("duo")
        r.open("core/t1")
        r.consider(listOf(ThreadLines(thread("t1"), listOf(line(1, from = "t2"), line(2, from = "t9"))), ThreadLines(thread("t2", "review"), emptyList())), note(), now)
        assertEquals(listOf("From review. line 1", "From another session. line 2"), r.all().map { it.text })
    }
}
