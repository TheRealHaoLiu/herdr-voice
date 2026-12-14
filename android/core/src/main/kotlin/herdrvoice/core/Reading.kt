// What is read aloud, and when: the queue of lines waiting to be read, and the rules that put lines in it.
// Follows `SpeechQueue` in ios/Core/Sources/HerdrVoiceCore/SpeakingRules.swift and `speakPending` and `pump`
// in ios/App/HerdrVoice/AppModel.swift. No sound here: the app plays what `next` hands it.
package herdrvoice.core

import kotlinx.serialization.json.JsonObject

/** Lines waiting to be read, in order. A line is never in it twice, and a thread's lines never change places. */
class SpeechQueue {
    data class Item(val thread: String, val seq: Long, val text: String)

    var current: Item? = null
        private set
    private val waiting = ArrayList<Item>()
    val pending: List<Item> get() = waiting

    fun add(item: Item, decision: SpeakingRules.Decision) {
        if ((waiting + listOfNotNull(current)).any { it.thread == item.thread && it.seq == item.seq }) return
        when (decision) {
            // behind the waiting ones, but in front of a later line of its own thread that already waits
            SpeakingRules.Decision.Speak -> {
                val later = waiting.indexOfFirst { it.thread == item.thread && it.seq > item.seq }
                waiting.add(if (later < 0) waiting.size else later, item)
            }
            // in front of the waiting ones, but never in front of an earlier line of its own thread
            SpeakingRules.Decision.SpeakNext ->
                waiting.add(waiting.indexOfLast { it.thread == item.thread && it.seq < item.seq } + 1, item)
            SpeakingRules.Decision.LeaveUnheard -> {}
        }
    }

    fun advance(): Item? {
        current = if (waiting.isEmpty()) null else waiting.removeAt(0)
        return current
    }

    fun stop(thread: String) {
        if (current?.thread == thread) current = null
        waiting.removeAll { it.thread == thread }
    }

    fun stopAll() { current = null; waiting.clear() }
}

/** One thread as the reader sees it: the session and the lines of its record that the app holds. */
data class ThreadLines(val thread: AgentThread, val lines: List<RecordLine>)

/** A line about to be read. */
data class Utterance(
    val threadId: String, val coreId: String, val terminal: String, val seq: Long,
    /** The line's own words. */
    val words: String,
    /** What is said: the words, with the session's name or "From …" in front when the rules ask for it. */
    val text: String,
    val announcement: Boolean,
    /** Whether the line counts as heard once it starts playing. */
    val marksHeard: Boolean,
)

/** An announcement to show on screen: it opens its thread. */
data class Banner(val threadId: String, val seq: Long, val name: String, val text: String)

/**
 * The rules for who speaks and for announcements, applied to what is in the records. The speaking thread's
 * new lines are read in order; an announcement in any thread is read next, with its session's name first.
 * Whether this device is the one that speaks is `Rules.speakingDevice`. Not safe for use from two threads
 * at once: the app calls it from one place.
 */
class Reader(val deviceId: String, muted: Boolean = false, announcements: Boolean = true) {
    var state = SpeakingRules.State(null, muted, announcements)
        private set
    val queue = SpeechQueue()

    private val queuedUpTo = HashMap<String, Long>()
    private val announcedUpTo = HashMap<String, Long>()
    private val shownBanners = HashSet<Pair<String, Long>>()
    private val heardHere = HashMap<String, Long>()
    private val seen = HashMap<String, ThreadLines>()
    private val noted = HashMap<String, Long>()
    private val meta = HashMap<Pair<String, Long>, Utterance>()

    val speakingThread: String? get() = state.speakingThread

    /**
     * The person opens a thread: it becomes the speaking thread. Returns the thread that was speaking before,
     * if it was another one: its voice must stop at once, and what waited of it is dropped.
     */
    fun open(threadId: String): String? {
        val before = state.speakingThread
        state = state.copy(speakingThread = threadId)
        if (before != threadId) queuedUpTo.remove(threadId)   // a thread that was already speaking keeps what it queued
        if (before == null || before == threadId) return null
        queue.stop(before)
        queuedUpTo.remove(before)
        return before
    }

    /** Nothing speaks any more (the person silenced the reading for good, or the thread is gone). */
    fun close(threadId: String) {
        if (state.speakingThread != threadId) return
        state = state.copy(speakingThread = null)
        queue.stop(threadId)
        queuedUpTo.remove(threadId)
    }

    /** Mute: lines wait as unheard. Unmuting reads the speaking thread's waiting lines at the next `consider`. */
    fun setMuted(on: Boolean) {
        state = state.copy(muted = on)
        if (on) { queue.stopAll(); queuedUpTo.clear() }
    }

    fun setAnnouncements(on: Boolean) { state = state.copy(announcements = on) }

    /** Stops what waits (the voice itself is the app's to stop). The lines stay unheard unless they were started. */
    fun hush() { queue.stopAll() }

    /** The heard mark of a thread as this device knows it: the note's, or its own newer one not yet written. */
    fun heard(threadId: String): Long = maxOf(noted[threadId] ?: 0, heardHere[threadId] ?: 0)

    /**
     * Looks at one machine's threads and queues what should be read. `note` is that machine's shared note.
     * Returns the announcements to show on screen. Call it whenever records, the note or the speaking thread
     * change, then take lines with `next`.
     */
    fun consider(threads: List<ThreadLines>, note: JsonObject, nowMs: Long, openThread: String? = state.speakingThread): List<Banner> {
        val banners = ArrayList<Banner>()
        val nowSeconds = nowMs / 1000
        val pin = Note.pin(note)
        val devices = Note.devices(note)
        for (t in threads) {
            val id = t.thread.id
            val marks = Note.marks(note, t.thread.terminal)
            noted[id] = marks?.heard ?: 0
            if (id !in seen) {
                // First sight of this thread's record: what is in it already is not news, so an old
                // announcement is never read out as if it had just come.
                announcedUpTo[id] = maxOf(announcedUpTo[id] ?: 0, t.lines.lastOrNull { nowSeconds - it.at > 20 }?.seq ?: 0)
            }
            seen[id] = t
            val isSpeaking = id == state.speakingThread
            val floor = if (isSpeaking) maxOf(heard(id), queuedUpTo[id] ?: 0) else maxOf(heard(id), announcedUpTo[id] ?: 0)
            // The person's own latest message ends what came before it: those lines are never unheard.
            val speaksHere = Rules.speakingDevice(pin, marks, devices, nowMs) == deviceId
            for (l in SpeakingRules.unheardLines(t.lines, floor)) {
                val announce = l.who == Who.Announce
                if (!isSpeaking && !announce) continue
                // An old announcement (the app was away) is not news.
                if (!isSpeaking && nowSeconds - l.at > 120) { announcedUpTo[id] = l.seq; continue }
                val decision = SpeakingRules.decide(id, announce, state)
                if (announce && state.announcements && id != openThread && nowSeconds - l.at <= 120 && shownBanners.add(id to l.seq)) {
                    banners.add(Banner(id, l.seq, t.thread.name, l.words))
                }
                if (decision == SpeakingRules.Decision.LeaveUnheard) {
                    if (isSpeaking) break               // muted: leave the rest, read them on unmute
                    announcedUpTo[id] = l.seq           // seen; it waits as unheard
                    continue
                }
                if (!isSpeaking) announcedUpTo[id] = l.seq
                if (!speaksHere) { if (isSpeaking) break else continue }
                val fromName = l.fromTerminal?.let { from -> threads.firstOrNull { it.thread.terminal == from }?.thread?.name }
                val text = SpeakingRules.spokenText(l.words, announce, l.fromTerminal, decision, t.thread.name, fromName)
                meta[id to l.seq] = Utterance(id, t.thread.coreId, t.thread.terminal, l.seq, l.words, text, announce, marksHeard = true)
                queue.add(SpeechQueue.Item(id, l.seq, text), decision)
                if (isSpeaking) queuedUpTo[id] = l.seq
            }
        }
        return banners
    }

    /**
     * The next line to read, or null when nothing waits. A line counts as heard when it starts playing; an
     * announcement in another thread is marked only when no earlier line of that thread is still unheard,
     * because the mark is one number and would hide those lines. The caller writes the mark to the machine.
     */
    fun next(): Utterance? {
        while (true) {
            val item = queue.advance() ?: return null
            val u = meta.remove(item.thread to item.seq) ?: continue
            val waitingHere = queue.pending.filter { it.thread == item.thread }.map { it.seq }.toSet()
            val earlier = seen[item.thread]?.let { t -> SpeakingRules.unheardLines(t.lines, heard(item.thread)).any { it.seq < item.seq && it.seq !in waitingHere } } ?: false
            if (!earlier) heardHere[item.thread] = maxOf(heardHere[item.thread] ?: 0, item.seq)
            return u.copy(marksHeard = !earlier)
        }
    }

    /** How many agent lines of a thread are still unheard, by what this device has seen. */
    fun unheardCount(threadId: String): Int = seen[threadId]?.let { SpeakingRules.unheardLines(it.lines, heard(threadId)).size } ?: 0

    /** A thread is gone: forget it. */
    fun forget(threadId: String) {
        close(threadId)
        for (m in listOf(queuedUpTo, announcedUpTo, heardHere, noted)) m.remove(threadId)
        seen.remove(threadId)
        queue.stop(threadId)
    }
}
