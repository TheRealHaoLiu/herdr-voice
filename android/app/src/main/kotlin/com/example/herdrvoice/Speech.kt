// Speech on the device, through sherpa-onnx: Parakeet for speech to text (the model the phone app and
// the Mac helper use), and several voices to compare for text to speech. Models are read from files, not
// from the app's own package, so they can be changed without a new build.
package com.example.herdrvoice

import android.annotation.SuppressLint
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.os.SystemClock
import com.k2fsa.sherpa.onnx.FeatureConfig
import com.k2fsa.sherpa.onnx.GenerationConfig
import com.k2fsa.sherpa.onnx.OfflineModelConfig
import com.k2fsa.sherpa.onnx.OfflineRecognizer
import com.k2fsa.sherpa.onnx.OfflineRecognizerConfig
import com.k2fsa.sherpa.onnx.OfflineTransducerModelConfig
import com.k2fsa.sherpa.onnx.OfflineTts
import com.k2fsa.sherpa.onnx.OfflineTtsConfig
import com.k2fsa.sherpa.onnx.OfflineTtsKittenModelConfig
import com.k2fsa.sherpa.onnx.OfflineTtsKokoroModelConfig
import com.k2fsa.sherpa.onnx.OfflineTtsModelConfig
import com.k2fsa.sherpa.onnx.OfflineTtsSupertonicModelConfig
import com.k2fsa.sherpa.onnx.OfflineTtsVitsModelConfig
import java.io.File
import java.io.FileNotFoundException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.concurrent.thread

object Speech {
    const val PARAKEET = "sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8"
    const val PIPER = "vits-piper-en_US-lessac-medium"
    const val KOKORO = "kokoro-en-v0_19"
    /** How English words are pronounced, for most voices. sherpa-onnx 2 no longer reads a voice's espeak-ng-data. */
    const val LEXICON = "lexicon-en-us.txt"

    /** The files each model needs, so a missing one is reported in words and not by a crash in native code. */
    fun missing(dir: File, vararg names: String): String? =
        names.firstOrNull { !File(dir, it).exists() }?.let { File(dir, it).path }

    fun recognizer(dir: File, threads: Int): OfflineRecognizer {
        val transducer = OfflineTransducerModelConfig()
        transducer.encoder = File(dir, "encoder.int8.onnx").path
        transducer.decoder = File(dir, "decoder.int8.onnx").path
        transducer.joiner = File(dir, "joiner.int8.onnx").path
        val model = OfflineModelConfig()
        model.transducer = transducer
        model.tokens = File(dir, "tokens.txt").path
        model.modelType = "nemo_transducer"
        model.numThreads = threads
        model.provider = "cpu"
        val feat = FeatureConfig()
        feat.sampleRate = 16000
        feat.featureDim = 80
        val config = OfflineRecognizerConfig()
        config.featConfig = feat
        config.modelConfig = model
        return OfflineRecognizer(config = config)
    }

    fun transcribe(r: OfflineRecognizer, samples: FloatArray, rate: Int): String {
        val stream = r.createStream()
        try {
            stream.acceptWaveform(samples, rate)
            r.decode(stream)
            return r.getResult(stream).text.trim()
        } finally {
            stream.release()
        }
    }

    /** The voices the trial can compare, each in its own folder under the models folder. */
    val VOICES = listOf("piper", "kokoro", "kokoro-int8", "kitten-mini", "kitten-nano", "supertonic")

    /** Loads a voice. Throws FileNotFoundException naming the first file that is not there. */
    fun voice(name: String, models: File, threads: Int): OfflineTts {
        fun need(dir: File, vararg names: String) {
            missing(dir, *names)?.let { throw FileNotFoundException(it) }
        }
        val lexicon = File(models, LEXICON)
        val model = OfflineTtsModelConfig()
        when (name) {
            "piper" -> {
                val dir = File(models, PIPER)
                need(dir, "en_US-lessac-medium.onnx", "tokens.txt"); need(models, LEXICON)
                val c = OfflineTtsVitsModelConfig()
                c.model = File(dir, "en_US-lessac-medium.onnx").path
                c.tokens = File(dir, "tokens.txt").path
                c.lexicon = lexicon.path
                model.vits = c
            }
            "kokoro", "kokoro-int8" -> {
                val dir = File(models, if (name == "kokoro") KOKORO else "kokoro-int8-en-v0_19")
                val file = if (name == "kokoro") "model.onnx" else "model.int8.onnx"
                need(dir, file, "voices.bin", "tokens.txt"); need(models, LEXICON)
                val c = OfflineTtsKokoroModelConfig()
                c.model = File(dir, file).path
                c.voices = File(dir, "voices.bin").path
                c.tokens = File(dir, "tokens.txt").path
                c.lexicon = lexicon.path
                model.kokoro = c
            }
            "kitten-mini", "kitten-nano" -> {
                val dir = File(models, if (name == "kitten-mini") "kitten-mini-en-v0_8" else "kitten-nano-en-v0_8-fp32")
                val file = if (name == "kitten-mini") "model.onnx" else "model.fp32.onnx"
                need(dir, file, "voices.bin", "tokens.txt"); need(models, LEXICON)
                val c = OfflineTtsKittenModelConfig()
                c.model = File(dir, file).path
                c.voices = File(dir, "voices.bin").path
                c.tokens = File(dir, "tokens.txt").path
                c.lexicon = lexicon.path
                model.kitten = c
            }
            "supertonic" -> {
                val dir = File(models, "sherpa-onnx-supertonic-3-tts-int8-2026-05-11")
                need(dir, "duration_predictor.int8.onnx", "text_encoder.int8.onnx", "vector_estimator.int8.onnx",
                    "vocoder.int8.onnx", "tts.json", "unicode_indexer.bin", "voice.bin")
                val c = OfflineTtsSupertonicModelConfig()
                c.durationPredictor = File(dir, "duration_predictor.int8.onnx").path
                c.textEncoder = File(dir, "text_encoder.int8.onnx").path
                c.vectorEstimator = File(dir, "vector_estimator.int8.onnx").path
                c.vocoder = File(dir, "vocoder.int8.onnx").path
                c.ttsJson = File(dir, "tts.json").path
                c.unicodeIndexer = File(dir, "unicode_indexer.bin").path
                c.voiceStyle = File(dir, "voice.bin").path
                model.supertonic = c
            }
            else -> throw FileNotFoundException("a voice called $name")
        }
        model.numThreads = threads
        model.provider = "cpu"
        val config = OfflineTtsConfig()
        config.model = model
        return OfflineTts(config = config)
    }

    /** How one line is to be spoken by a voice: which speaker, and for Supertonic which language. */
    fun generation(name: String, speaker: Int, steps: Int = 5): GenerationConfig {
        val g = GenerationConfig()
        g.sid = speaker
        g.speed = 1.0f
        g.numSteps = steps // only Supertonic uses it: fewer steps are faster and rougher
        if (name == "supertonic") g.extra = mapOf("lang" to "en")
        return g
    }

    /** A line cut into sentences, so a voice that hands over a whole line at once can start with the first. */
    fun sentences(text: String): List<String> =
        Regex("(?<=[.!?])\\s+").split(text.trim()).filter { it.isNotBlank() }

    /** Peak and average level of a clip, both 0…1. */
    fun level(samples: FloatArray): Pair<Float, Float> {
        if (samples.isEmpty()) return 0f to 0f
        var peak = 0f
        var sum = 0.0
        for (s in samples) {
            val a = if (s < 0) -s else s
            if (a > peak) peak = a
            sum += (s * s).toDouble()
        }
        return peak to Math.sqrt(sum / samples.size).toFloat()
    }
}

/** A 16-bit PCM WAV file as samples between -1 and 1, first channel only. */
object Wav {
    class Clip(val samples: FloatArray, val rate: Int)

    fun read(file: File): Clip? {
        val bytes = file.readBytes()
        val b = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        if (bytes.size < 12) return null
        var pos = 12
        var rate = 0
        var channels = 1
        var bits = 0
        var format = 0
        while (pos + 8 <= bytes.size) {
            val id = String(bytes, pos, 4, Charsets.US_ASCII)
            val size = b.getInt(pos + 4)
            val body = pos + 8
            if (id == "fmt " && body + 16 <= bytes.size) {
                format = b.getShort(body).toInt()
                channels = b.getShort(body + 2).toInt()
                rate = b.getInt(body + 4)
                bits = b.getShort(body + 14).toInt()
            } else if (id == "data") {
                if (format != 1 || bits != 16 || rate <= 0 || channels < 1) return null
                val n = minOf(size, bytes.size - body) / 2 / channels
                val out = FloatArray(n)
                for (i in 0 until n) out[i] = b.getShort(body + i * 2 * channels) / 32768f
                return Clip(out, rate)
            }
            if (size < 0) return null
            pos = body + size + (size and 1)
        }
        return null
    }
}

/** The microphone at 16 kHz mono, from start() until stop(). */
class Recorder {
    private var record: AudioRecord? = null
    private var reader: Thread? = null
    @Volatile private var on = false
    private val chunks = ArrayList<ShortArray>()

    val recording: Boolean get() = on

    /** What has been recorded so far, while the recording goes on. */
    fun soFar(): FloatArray = synchronized(chunks) {
        val out = FloatArray(chunks.sumOf { it.size })
        var i = 0
        for (c in chunks) for (s in c) out[i++] = s / 32768f
        out
    }

    @SuppressLint("MissingPermission")
    fun start(): Boolean {
        if (on) return false
        val min = AudioRecord.getMinBufferSize(16000, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val r = AudioRecord(
            MediaRecorder.AudioSource.VOICE_RECOGNITION, 16000,
            AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, maxOf(min, 32000)
        )
        if (r.state != AudioRecord.STATE_INITIALIZED) {
            r.release()
            return false
        }
        synchronized(chunks) { chunks.clear() }
        on = true
        record = r
        r.startRecording()
        reader = thread(name = "microphone") {
            val buf = ShortArray(1600)
            while (on) {
                val n = r.read(buf, 0, buf.size)
                if (n > 0) synchronized(chunks) { chunks.add(buf.copyOf(n)) } else if (n < 0) break
            }
        }
        return true
    }

    fun stop(): FloatArray? {
        if (!on) return null
        on = false
        reader?.join(1000)
        reader = null
        record?.let {
            try { it.stop() } catch (_: IllegalStateException) {}
            it.release()
        }
        record = null
        synchronized(chunks) {
            val out = FloatArray(chunks.sumOf { it.size })
            var i = 0
            for (c in chunks) for (s in c) out[i++] = s / 32768f
            chunks.clear()
            return out
        }
    }
}

/** Plays speech as it is made: write() each piece, then finish() waits for the last of it to be heard. */
class Player(private val rate: Int, bufferSeconds: Int = 1) {
    private val track: AudioTrack
    /** Samples handed over so far. */
    var written = 0L
        private set
    /** Samples that have been played. */
    val played: Long get() = try { track.playbackHeadPosition.toLong() and 0xffffffffL } catch (_: IllegalStateException) { written }

    init {
        val min = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_FLOAT)
        track = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
                    .setSampleRate(rate)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build()
            )
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setBufferSizeInBytes(maxOf(min, rate * 4 * bufferSeconds))
            .build()
        // Start with the first piece; by default a track waits until its whole buffer is full.
        track.setStartThresholdInFrames(maxOf(1, rate / 50))
        track.play()
    }

    fun write(samples: FloatArray) {
        if (samples.isEmpty()) return
        track.write(samples, 0, samples.size, AudioTrack.WRITE_BLOCKING)
        written += samples.size
    }

    /** Silences it at once; a write that is waiting returns. `abort` still has to follow. */
    fun pause() { try { track.pause() } catch (_: IllegalStateException) {} }

    /** Stops the sound at once and throws away what was not played. A write that is waiting returns. */
    fun abort() {
        try { track.pause(); track.flush(); track.stop() } catch (_: IllegalStateException) {}
        track.release()
    }

    fun finish() {
        val giveUp = SystemClock.elapsedRealtime() + written * 1000 / rate + 2000
        while (track.playbackHeadPosition < written && SystemClock.elapsedRealtime() < giveUp) Thread.sleep(20)
        try { track.stop() } catch (_: IllegalStateException) {}
        track.release()
    }
}
