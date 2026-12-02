// The app's own speech: transcribing what was said (Parakeet) and reading a line aloud (Supertonic, speaker
// ten). Both run on the device through sherpa-onnx; nothing spoken or read leaves it.
package com.example.herdrvoice

import com.k2fsa.sherpa.onnx.OfflineRecognizer
import com.k2fsa.sherpa.onnx.OfflineTts
import herdrvoice.core.Record
import java.io.File

class Voice(private val models: File, private val threads: Int = 4) {
    @Volatile private var recognizer: OfflineRecognizer? = null
    @Volatile private var tts: OfflineTts? = null
    @Volatile private var reading: Reading? = null

    val ready: Boolean get() = recognizer != null && tts != null

    /** Loads both models (about five seconds). Throws with the missing file's name when a model is not on the device. */
    fun load() {
        if (recognizer == null) recognizer = Speech.recognizer(File(models, Speech.PARAKEET), threads)
        if (tts == null) tts = Speech.voice(VOICE, models, threads)
    }

    /** What was said, or an empty text when nothing was. */
    fun transcribe(samples: FloatArray): String {
        val r = recognizer ?: throw IllegalStateException("Speech to text is not loaded yet.")
        return synchronized(r) { Speech.transcribe(r, samples, 16000) }
    }

    /** What came of reading a line: whether it was read to the end, and when not, the last words that were heard. */
    class Outcome(val finished: Boolean, val heardTail: String?)

    private class Reading { @Volatile var stopped = false; @Volatile var player: Player? = null; @Volatile var cut = -1L }

    /**
     * Reads a line aloud and returns when it is over or was stopped. The line is made a sentence at a time
     * and each sentence is handed to the player as soon as it is made, so the first is heard after about a
     * second however long the line is. One line at a time: the caller waits for one to end before the next.
     */
    fun read(text: String): Outcome {
        val t = tts ?: throw IllegalStateException("The voice is not loaded yet.")
        val mine = Reading()
        reading = mine
        val player = Player(t.sampleRate(), bufferSeconds = 20)
        mine.player = player
        // Where each sentence ends, in samples handed to the player.
        val ends = ArrayList<Pair<Long, String>>()
        try {
            for (sentence in Speech.sentences(text)) {
                if (mine.stopped) break
                val audio = t.generateWithConfigAndCallback(sentence, Speech.generation(VOICE, SPEAKER, STEPS), each)
                if (mine.stopped) break
                player.write(audio.samples)
                ends.add(player.written to sentence)
            }
            // The position can stop a little short of the end, so the wait has an end of its own.
            val giveUp = System.nanoTime() + ((player.written - player.played) * 1000 / t.sampleRate() + 2000) * 1_000_000
            while (!mine.stopped && player.played < player.written && System.nanoTime() < giveUp) Thread.sleep(20)
            if (!mine.stopped) {
                player.finish()
                return Outcome(true, null)
            }
            val played = if (mine.cut >= 0) mine.cut else player.played
            player.abort()
            return Outcome(false, heard(ends, played))
        } finally {
            if (reading === mine) reading = null
        }
    }

    /** The words that were played, to their last few: whole sentences, and of the one that was cut its share by time. */
    private fun heard(ends: List<Pair<Long, String>>, played: Long): String? {
        val sb = StringBuilder()
        var start = 0L
        for ((end, sentence) in ends) {
            if (played >= end) sb.append(sentence).append(' ')
            else if (played > start) {
                val words = sentence.split(' ').filter { it.isNotEmpty() }
                val share = ((played - start).toDouble() / (end - start) * words.size).toInt()
                sb.append(words.take(share).joinToString(" "))
            }
            start = end
        }
        return Record.heardTail(sb.toString())
    }

    /** Stops the line being read, at once. `read` returns with what was heard of it. */
    fun stop() {
        val r = reading ?: return
        // The sound is cut here and now; the thread that reads the line lets go of the player.
        r.player?.let { r.cut = it.played; it.pause() }
        r.stopped = true
    }

    val isReading: Boolean get() = reading != null

    companion object {
        /** Chosen by ear on the first device: Supertonic 3, the tenth of its speakers. */
        const val VOICE = "supertonic"
        const val SPEAKER = 9
        const val STEPS = 5

        // The library looks this method up by its exact signature, which a Kotlin lambda does not have.
        private val each: (FloatArray) -> Int = object : (FloatArray) -> Int {
            override fun invoke(samples: FloatArray): Int = 1
        }
    }
}
