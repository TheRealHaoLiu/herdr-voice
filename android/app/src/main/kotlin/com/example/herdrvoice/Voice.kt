// The app's own speech: transcribing what was said (Parakeet) and reading a line aloud (Supertonic, speaker
// ten). Both run on the device through sherpa-onnx; nothing spoken or read leaves it.
package com.example.herdrvoice

import android.content.Context
import android.media.AudioAttributes
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import com.k2fsa.sherpa.onnx.OfflineRecognizer
import com.k2fsa.sherpa.onnx.OfflineTts
import herdrvoice.core.Record
import java.io.File
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class Voice(private val context: Context, private val models: File, private val threads: Int = 4) {
    @Volatile private var recognizer: OfflineRecognizer? = null
    @Volatile private var tts: OfflineTts? = null
    @Volatile private var reading: Reading? = null
    @Volatile private var system: TextToSpeech? = null
    @Volatile private var systemReady = false

    /** Which voice reads: `SUPERTONIC` (made by this app) or `GOOGLE` (Google's engine on the device). */
    @Volatile var choice: String = SUPERTONIC
        set(value) { field = value; if (value == GOOGLE) startSystem() }

    // Which speaker of each voice reads is the device's own choice, the same in both modes of the app.
    private val kept = context.getSharedPreferences("herdr-voice-voices", Context.MODE_PRIVATE)

    /** Which of Supertonic's speakers reads, counted from 0. They are all in the one model: nothing is fetched for another. */
    @Volatile var speaker: Int = kept.getInt("speaker", SPEAKER)
        set(value) { field = value; kept.edit().putInt("speaker", value).apply() }

    /** How many speakers Supertonic has. */
    val speakers: Int get() = try { tts?.numSpeakers()?.takeIf { it > 0 } } catch (e: Throwable) { null } ?: 10

    /** The name of the voice of Google's engine that reads, or null for the one the engine itself would use for US English. */
    @Volatile var systemVoice: String? = kept.getString("systemVoice", null)
        set(value) {
            field = value
            kept.edit().putString("systemVoice", value).apply()
            if (systemReady) system?.let { useSystemVoice(it) }
        }

    /** One voice of Google's engine: its name there, and words for a list. */
    class SystemVoice(val name: String, val shown: String)

    /**
     * The English voices of Google's engine that are on this device, for choosing one. Starts the engine when it
     * is not running and waits a few seconds for it; an empty list when it is not on the device. Not for the main thread.
     */
    fun systemVoices(): List<SystemVoice> {
        startSystem()
        val giveUp = System.nanoTime() + 5_000_000_000
        while (!systemReady && System.nanoTime() < giveUp) Thread.sleep(50)
        val all = try { system?.voices } catch (e: Exception) { null } ?: return emptyList()
        return all.filter { it.locale.language == "en" && !it.isNetworkConnectionRequired && TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in (it.features ?: emptySet()) }
            .sortedWith(compareBy({ it.locale.country != "US" }, { it.locale.country }, { it.name }))
            // A name there is like "en-us-x-tpf-local": the letters in the middle are all that tells two apart.
            .map { SystemVoice(it.name, "${it.locale.getDisplayCountry(Locale.US).ifEmpty { "English" }}: ${it.name.substringAfter("-x-", it.name).removeSuffix("-local")}") }
    }

    private fun useSystemVoice(engine: TextToSpeech) {
        val wanted = systemVoice
        val found = if (wanted == null) null else try { engine.voices?.firstOrNull { it.name == wanted } } catch (e: Exception) { null }
        if (found != null) engine.voice = found else engine.language = Locale.US
    }

    /** Starts Google's engine if it is on the device. It is named, because Android may hold another engine as its default. */
    private fun startSystem() {
        if (system != null) return
        system = TextToSpeech(context, { status ->
            val ok = status == TextToSpeech.SUCCESS
            if (ok) system?.let {
                useSystemVoice(it)
                it.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            }
            systemReady = ok
        }, GOOGLE_ENGINE)
    }

    /**
     * Reads a few words in one of the two voices, to hear it before choosing it: whatever is being read stops.
     * Returns false when that voice is not there (Google's engine is not on the device, or the models are not
     * loaded yet). Not for the main thread.
     */
    fun sample(which: String, text: String = SAMPLE): Boolean {
        stop()
        if (which == GOOGLE) {
            startSystem()
            val giveUp = System.nanoTime() + 5_000_000_000
            while (!systemReady && System.nanoTime() < giveUp) Thread.sleep(50)
            val g = system
            if (!systemReady || g == null) return false
            readWithSystem(g, text)
            return true
        }
        if (tts == null) return false
        readWithOwn(text)
        return true
    }

    val ready: Boolean get() = recognizer != null && tts != null
    /** Speech to text is loaded. */
    val canTranscribe: Boolean get() = recognizer != null
    /** A line can be read aloud in the chosen voice, or in the app's own when the chosen one is not there. */
    val canRead: Boolean get() = tts != null || (choice == GOOGLE && systemReady)

    /** The models are on this device (whether or not they are loaded yet). */
    val present: Boolean get() = File(models, Speech.PARAKEET).isDirectory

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

    private class Reading { @Volatile var stopped = false; @Volatile var player: Player? = null; @Volatile var cut = -1L; @Volatile var system: TextToSpeech? = null }

    /**
     * Reads a line aloud in the chosen voice and returns when it is over or was stopped. Google's voice is used
     * when it is chosen and ready; otherwise the app's own.
     */
    fun read(text: String): Outcome {
        val g = system
        return if (choice == GOOGLE && g != null && systemReady) readWithSystem(g, text) else readWithOwn(text)
    }

    /**
     * Plays a voice that was made elsewhere (the server's) and returns when it is over or was stopped.
     * `text` is what the sound says, to work out how far the person heard when it is cut.
     */
    fun play(samples: FloatArray, rate: Int, text: String): Outcome {
        val mine = Reading()
        reading = mine
        val player = Player(rate, bufferSeconds = samples.size / rate + 2)
        mine.player = player
        try {
            player.write(samples)
            val giveUp = System.nanoTime() + (samples.size * 1000L / rate + 2000) * 1_000_000
            while (!mine.stopped && player.played < player.written && System.nanoTime() < giveUp) Thread.sleep(20)
            if (!mine.stopped) {
                player.finish()
                return Outcome(true, null)
            }
            val played = if (mine.cut >= 0) mine.cut else player.played
            player.abort()
            return Outcome(false, heard(listOf(samples.size.toLong() to text), played))
        } finally {
            if (reading === mine) reading = null
        }
    }

    /** Google's engine reads the line, a sentence at a time so that it is known how far the person heard. */
    private fun readWithSystem(g: TextToSpeech, text: String): Outcome {
        val mine = Reading()
        mine.system = g
        reading = mine
        val sentences = Speech.sentences(text)
        val done = CountDownLatch(1)
        // The sentence being read and how far into it the engine has got, in characters.
        var at = 0
        var upTo = 0
        try {
            g.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(id: String?) { at = id?.toIntOrNull() ?: at; upTo = 0 }
                override fun onRangeStart(id: String?, start: Int, end: Int, frame: Int) { at = id?.toIntOrNull() ?: at; upTo = end }
                override fun onDone(id: String?) { if (id?.toIntOrNull() == sentences.size - 1) done.countDown() else { at = (id?.toIntOrNull() ?: at) + 1; upTo = 0 } }
                @Deprecated("the engine may still call it")
                override fun onError(id: String?) { done.countDown() }
                override fun onError(id: String?, code: Int) { done.countDown() }
                override fun onStop(id: String?, interrupted: Boolean) { done.countDown() }
            })
            if (sentences.isEmpty()) return Outcome(true, null)
            for ((i, sentence) in sentences.withIndex()) g.speak(sentence, if (i == 0) TextToSpeech.QUEUE_FLUSH else TextToSpeech.QUEUE_ADD, null, i.toString())
            done.await(text.length / 5L + 30, TimeUnit.SECONDS)
            if (!mine.stopped) return Outcome(true, null)
            val heard = sentences.take(at).joinToString(" ") + " " + sentences.getOrElse(at) { "" }.take(upTo)
            return Outcome(false, Record.heardTail(heard))
        } finally {
            if (reading === mine) reading = null
        }
    }

    /**
     * Reads a line aloud and returns when it is over or was stopped. The line is made a sentence at a time
     * and each sentence is handed to the player as soon as it is made, so the first is heard after about a
     * second however long the line is. One line at a time: the caller waits for one to end before the next.
     */
    private fun readWithOwn(text: String): Outcome {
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
                val audio = t.generateWithConfigAndCallback(sentence, Speech.generation(VOICE, speaker, STEPS), each)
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
        r.system?.stop()
    }

    val isReading: Boolean get() = reading != null

    companion object {
        /** Chosen by ear on the first device: Supertonic 3, the tenth of its speakers. */
        const val VOICE = "supertonic"
        const val SUPERTONIC = "supertonic"
        const val GOOGLE = "google"
        /** In the client mode: the voice the server sends with each line. */
        const val SERVER = "server"
        const val GOOGLE_ENGINE = "com.google.android.tts"
        const val SPEAKER = 9
        const val STEPS = 5
        const val SAMPLE = "This is how I sound when I read your agents' replies."

        // The library looks this method up by its exact signature, which a Kotlin lambda does not have.
        private val each: (FloatArray) -> Int = object : (FloatArray) -> Int {
            override fun invoke(samples: FloatArray): Int = 1
        }
    }
}
