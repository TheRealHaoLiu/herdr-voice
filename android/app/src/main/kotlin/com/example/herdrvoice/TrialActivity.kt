// The speech trial: how fast and how good speech to text and text to speech are on this device.
// It is not the app. It has one screen with a log, and can be driven from a computer:
//
//   adb shell am start -n <app id>/com.example.herdrvoice.TrialActivity --es run bench [--ei threads 4]
//   … --es run voices [--es voices kokoro,kitten-mini] [--ei threads 6]     times voices, plays nothing
//   … --es run speak --es voice <a voice>|system [--ei sid 0] [--es text "…"] [--ez whole true]
//   … --es run sysvoices                       lists the system engine's English voices that are on the device
//   … --es run speak --es voice system --es sysvoice <one of those>
//   … --es run listen --ei seconds 6 [--ez echo true]
//   … --es run key                             makes the app's SSH key and writes its public line to ssh-key.pub
//   … --es run ssh --es host H --ei port P --es user U [--es hostkey "ssh-ed25519 AAAA…"]
//                                              shows the machine's host key; with one to trust, connects to herdr-core
//
// Every line of the log also goes to logcat (tag HVTrial) and to results.txt beside the models.
package com.example.herdrvoice

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Typeface
import android.os.Build
import android.os.Bundle
import android.os.Debug
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Log
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.WindowManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import com.k2fsa.sherpa.onnx.OfflineRecognizer
import herdrvoice.core.StopPhrase
import herdrvoice.ssh.SshConnection
import herdrvoice.ssh.SshEndpoint
import herdrvoice.ssh.SshKey
import herdrvoice.ssh.connectToMachine
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import herdrvoice.core.VoiceGuard
import com.k2fsa.sherpa.onnx.OfflineTts
import java.io.File
import java.io.FileNotFoundException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class TrialActivity : Activity() {
    private lateinit var logView: TextView
    private lateinit var scroll: ScrollView
    private lateinit var voiceButton: Button
    private lateinit var models: File
    private lateinit var results: File
    private val ui = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val recorder = Recorder()

    private var threads = 4
    private var recognizer: OfflineRecognizer? = null
    private var recognizerThreads = 0
    private val voices = HashMap<String, OfflineTts>()
    private var voice = "piper"
    private var speaker = 0
    private var whole = false
    private var steps = 5
    private var systemVoiceName: String? = null
    private var systemVoice: TextToSpeech? = null
    private var systemVoiceReady = false

    override fun onCreate(saved: Bundle?) {
        super.onCreate(saved)
        // Shown over the lock screen and with the screen on, as a call is: an app behind the lock screen
        // or with the screen off runs on the slowest cores only, which makes every timing here about
        // seven times worse.
        setShowWhenLocked(true)
        setTurnScreenOn(true)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val base = getExternalFilesDir(null) ?: filesDir
        models = File(base, "models").apply { mkdirs() }
        results = File(base, "results.txt")

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            fitsSystemWindows = true
            setPadding(24, 24, 24, 24)
        }
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        fun button(label: String, onClick: () -> Unit): Button = Button(this).apply {
            text = label
            isAllCaps = false
            setOnClickListener { onClick() }
            row.addView(this, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        }
        button("Benchmark") { work { bench() } }
        voiceButton = button("Voice: $voice") {
            val all = Speech.VOICES + "system"
            setVoice(all[(all.indexOf(voice) + 1) % all.size])
        }
        button("Speak sample") { work { speak(SAMPLE) } }
        button("Hold to talk (or R1)") {}.setOnTouchListener { v, e ->
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> { v.isPressed = true; startTalk(); true }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> { v.isPressed = false; endTalk(true); true }
                else -> false
            }
        }
        root.addView(row)
        logView = TextView(this).apply {
            typeface = Typeface.MONOSPACE
            textSize = 14f
            setTextIsSelectable(true)
        }
        scroll = ScrollView(this).apply { addView(logView) }
        root.addView(scroll, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
        setContentView(root)

        out("Models are read from $models")
        // An engine installed from the store is not used by default (only one that came with the system is),
        // so it is named here: the one chosen in Settings if any, else the first one installed.
        val engines = packageManager.queryIntentServices(Intent(TextToSpeech.Engine.INTENT_ACTION_TTS_SERVICE), 0)
            .map { it.serviceInfo.packageName }
        val chosen = Settings.Secure.getString(contentResolver, "tts_default_synth")
        val engine = if (chosen != null && chosen in engines) chosen else engines.firstOrNull()
        if (engine == null) {
            out("System text to speech: no engine installed")
        } else {
            systemVoice = TextToSpeech(this, { status ->
                ui.post {
                    systemVoiceReady = status == TextToSpeech.SUCCESS
                    out("System text to speech: $engine, ${if (systemVoiceReady) "ready" else "not ready"} (installed: ${engines.joinToString()})")
                    if (systemVoiceReady) try {
                        val english = systemVoice?.voices?.filter { it.locale.language == "en" } ?: emptyList()
                        val here = english.filter { !it.isNetworkConnectionRequired && "notInstalled" !in it.features }
                        out("System voices: ${english.size} English, ${here.size} of them on the device; in use: ${systemVoice?.voice?.name}")
                    } catch (e: Exception) {
                        out("System voices: $e")
                    }
                }
            }, engine)
        }
        handle(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent)
    }

    override fun onDestroy() {
        recorder.stop()
        systemVoice?.shutdown()
        worker.shutdownNow()
        super.onDestroy()
    }

    private fun handle(i: Intent?) {
        val what = i?.getStringExtra("run") ?: return
        threads = i.getIntExtra("threads", threads)
        // A queued "speak" sets its own voice, speaker and steps when its turn comes; changing them here
        // would change the line that is being spoken now.
        if (what != "speak") {
            speaker = i.getIntExtra("sid", speaker)
            steps = i.getIntExtra("steps", steps)
            i.getStringExtra("voice")?.let { setVoice(it) }
        }
        when (what) {
            "bench" -> work { bench() }
            "key" -> work { key() }
            "ssh" -> {
                val host = i.getStringExtra("host") ?: "127.0.0.1"
                val port = i.getIntExtra("port", 22)
                val user = i.getStringExtra("user") ?: ""
                val pin = i.getStringExtra("hostkey")
                work { ssh(SshEndpoint(host, port, user), pin) }
            }
            "sysvoices" -> work {
                val tts = systemVoice
                if (tts == null || !systemVoiceReady) out("System text to speech is not ready")
                else {
                    val here = (tts.voices ?: emptySet()).filter { it.locale.language == "en" && !it.isNetworkConnectionRequired && "notInstalled" !in it.features }
                    out("== ${here.size} English system voices on the device ==")
                    for (v in here.sortedBy { it.name }) out("sysvoice ${v.name} ${v.locale.toLanguageTag()} quality ${v.quality}")
                    out("== done ==")
                }
            }
            "voices" -> {
                val names = i.getStringExtra("voices")?.split(",") ?: Speech.VOICES
                work {
                    val outDir = File(models.parentFile, "out").apply { mkdirs() }
                    out("== voices, $threads threads ==")
                    for (name in names) { timeVoice(name, outDir); forget(name) }
                    out("== done ==")
                }
            }
            "speak" -> {
                // The voice and speaker are read when the line's turn comes, so several can be queued.
                val text = i.getStringExtra("text") ?: SAMPLE
                val name = i.getStringExtra("voice") ?: voice
                val sid = i.getIntExtra("sid", 0)
                val st = i.getIntExtra("steps", 5)
                val all = i.getBooleanExtra("whole", false)
                val sys = i.getStringExtra("sysvoice")
                work {
                    ui.post { voiceButton.text = "Voice: $name" }
                    voice = name; speaker = sid; steps = st; whole = all; systemVoiceName = sys
                    speak(text)
                    whole = false
                }
            }
            "listen" -> {
                val echo = i.getBooleanExtra("echo", false)
                if (startTalk()) ui.postDelayed({ endTalk(echo) }, i.getIntExtra("seconds", 6) * 1000L)
            }
            else -> out("Unknown run: $what")
        }
    }

    // The right shoulder button is the talk key. Other controller buttons are only named in the log,
    // to learn what this device sends.
    override fun dispatchKeyEvent(e: KeyEvent): Boolean {
        if (e.keyCode == KeyEvent.KEYCODE_BUTTON_R1) {
            if (e.action == KeyEvent.ACTION_DOWN && e.repeatCount == 0) startTalk()
            else if (e.action == KeyEvent.ACTION_UP) endTalk(true)
            return true
        }
        if (e.action == KeyEvent.ACTION_DOWN && e.repeatCount == 0 && e.source and InputDevice.SOURCE_GAMEPAD == InputDevice.SOURCE_GAMEPAD) {
            out("Button: ${KeyEvent.keyCodeToString(e.keyCode)}")
        }
        return super.dispatchKeyEvent(e)
    }

    private fun setVoice(name: String) {
        voice = name
        voiceButton.text = "Voice: $name"
    }

    private fun startTalk(): Boolean {
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 1)
            return false
        }
        if (recorder.recording) return false
        if (!recorder.start()) {
            out("The microphone did not start")
            return false
        }
        out("Listening…")
        return true
    }

    private fun endTalk(echo: Boolean) {
        val clip = recorder.stop() ?: return
        work { heard(clip, echo) }
    }

    private fun heard(clip: FloatArray, echo: Boolean) {
        val (peak, level) = Speech.level(clip)
        val r = recognizer() ?: return
        val t = now()
        val text = Speech.transcribe(r, clip, 16000)
        val ms = now() - t
        out("Heard %.1f s (peak %.2f, level %.3f), transcribed in %d ms: \"%s\"".format(clip.size / 16000.0, peak, level, ms, text))
        // What the app would do with it, by the rules every client shares (the phantom guard, the phrase for
        // yes, the phrase that stops the agent). Only what would be sent is read back.
        when (val o = StopPhrase.outcomeOf(text, clip, true, null, StopPhrase.stopInUse(null, null))) {
            is StopPhrase.Outcome.Dropped -> out("    not sent: " + VoiceGuard.droppedNotice(o.heard, o.reason))
            is StopPhrase.Outcome.StopAgent -> out("    would stop the agent, and send nothing")
            is StopPhrase.Outcome.Send -> {
                if (o.text != text) out("    would send: \"${o.text}\"")
                if (echo) speak(o.text)
            }
        }
    }

    private fun recognizer(): OfflineRecognizer? {
        recognizer?.let {
            if (recognizerThreads == threads) return it
            it.release()
            recognizer = null
        }
        val dir = File(models, Speech.PARAKEET)
        Speech.missing(dir, "encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt")?.let {
            out("Speech to text: no file $it")
            return null
        }
        val t = now()
        val r = Speech.recognizer(dir, threads)
        out("Parakeet loaded in ${now() - t} ms ($threads threads)")
        recognizer = r
        recognizerThreads = threads
        return r
    }

    private fun voice(name: String): OfflineTts? {
        voices["$name/$threads"]?.let { return it }
        val t = now()
        val tts = try {
            Speech.voice(name, models, threads)
        } catch (e: FileNotFoundException) {
            out("Voice $name: no ${e.message}")
            return null
        }
        out("Voice $name loaded in ${now() - t} ms ($threads threads, ${tts.numSpeakers()} speakers, ${tts.sampleRate()} Hz)")
        voices["$name/$threads"] = tts
        return tts
    }

    private fun forget(name: String) {
        voices.remove("$name/$threads")?.release()
    }

    /** Times a voice on the short and the long line without playing them, and keeps the sound as WAV files. */
    private fun timeVoice(name: String, outDir: File): List<File> {
        val tts = voice(name) ?: return emptyList()
        val made = ArrayList<File>()
        for ((label, text) in listOf("short" to SHORT, "long" to SAMPLE)) {
            var best = Long.MAX_VALUE
            var first = -1L
            var secs = 0.0
            val file = File(outDir, "$name-$label.wav")
            repeat(2) {
                val t = now()
                var f = -1L
                val audio = tts.generateWithConfigAndCallback(text, Speech.generation(name, speaker, steps), pieces { if (f < 0) f = now() - t })
                val ms = now() - t
                if (ms < best) { best = ms; first = f }
                secs = audio.samples.size.toDouble() / audio.sampleRate
                audio.save(file.path)
            }
            out("TTS $name $label: %.1f s of speech made in %d ms, first piece after %d ms (%.1f times faster than real time)".format(secs, best, first, secs * 1000 / best))
            made.add(file)
        }
        // How soon the line could start if the app cut it into sentences itself.
        val opening = Speech.sentences(SAMPLE).first()
        var best = Long.MAX_VALUE
        var secs = 0.0
        repeat(2) {
            val t = now()
            val audio = tts.generateWithConfigAndCallback(opening, Speech.generation(name, speaker, steps), pieces {})
            best = minOf(best, now() - t)
            secs = audio.samples.size.toDouble() / audio.sampleRate
        }
        out("TTS $name first sentence alone ($steps steps): %.1f s of speech made in %d ms".format(secs, best))
        return made
    }

    private fun speak(text: String) {
        if (voice == "system") {
            speakSystem(text)
            return
        }
        val tts = voice(voice) ?: return
        if (whole) {
            // To judge a voice by ear: the whole line is made first, then played without gaps.
            val t = now()
            val audio = tts.generateWithConfigAndCallback(text, Speech.generation(voice, speaker, steps), pieces {})
            val made = now() - t
            val all = Player(audio.sampleRate)
            all.write(audio.samples)
            all.finish()
            out("$voice (speaker $speaker): %.1f s of speech, made in $made ms, then played".format(audio.samples.size.toDouble() / audio.sampleRate))
            return
        }
        if (voice.startsWith("kitten") || voice == "supertonic") {
            // These hand over a whole line at once, so the line is cut into sentences here and each is
            // played as soon as it is made.
            val player = Player(tts.sampleRate())
            val t = now()
            var first = -1L
            var samples = 0
            for (sentence in Speech.sentences(text)) {
                val audio = tts.generateWithConfigAndCallback(sentence, Speech.generation(voice, speaker, steps), pieces {})
                if (first < 0) first = now() - t
                player.write(audio.samples)
                samples += audio.samples.size
            }
            val made = now() - t
            player.finish()
            out("$voice (speaker $speaker, $steps steps): first sound after $first ms; %.1f s of speech, made in $made ms while playing".format(samples.toDouble() / tts.sampleRate()))
            return
        }
        val player = Player(tts.sampleRate())
        val t = now()
        var first = -1L
        val audio = tts.generateWithConfigAndCallback(text, Speech.generation(voice, speaker, steps), pieces { piece ->
            if (first < 0) first = now() - t
            player.write(piece)
        })
        val made = now() - t
        player.finish()
        out("$voice (speaker $speaker): first sound after $first ms; %.1f s of speech, made in $made ms while playing".format(audio.samples.size.toDouble() / audio.sampleRate))
    }

    /** The device's own text to speech (whichever engine is installed), timed the same way and waited for. */
    private fun speakSystem(text: String) {
        val tts = systemVoice
        if (tts == null || !systemVoiceReady) { out("System text to speech is not ready: no engine installed?"); return }
        val done = CountDownLatch(1)
        val t = now()
        var first = -1L
        var playing = -1L
        tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(id: String?) { playing = now() - t }
            override fun onAudioAvailable(id: String?, audio: ByteArray?) { if (first < 0) first = now() - t }
            override fun onDone(id: String?) { done.countDown() }
            @Deprecated("the engine may still call it")
            override fun onError(id: String?) { done.countDown() }
            override fun onError(id: String?, code: Int) { out("system: error $code"); done.countDown() }
        })
        systemVoiceName?.let { want ->
            val v = tts.voices?.firstOrNull { it.name == want }
            if (v == null) out("system: no voice called $want") else tts.voice = v
        }
        tts.speak(text, TextToSpeech.QUEUE_FLUSH, null, "trial")
        done.await(60, TimeUnit.SECONDS)
        val v = tts.voice
        out("system (voice ${v?.name}, quality ${v?.quality}, needs network ${v?.isNetworkConnectionRequired}): first sound made after $first ms, playing after $playing ms, finished after ${now() - t} ms")
    }

    private fun bench() {
        out("== ${Build.MANUFACTURER} ${Build.MODEL}, Android ${Build.VERSION.RELEASE}, $threads threads ==")
        val outDir = File(models.parentFile, "out").apply { mkdirs() }
        val made = ArrayList<File>()

        for (name in listOf("piper", "kokoro")) made.addAll(timeVoice(name, outDir))
        out("Native memory after the voices: ${Debug.getNativeHeapAllocatedSize() / 1048576} MB")

        val r = recognizer()
        if (r != null) {
            val given = File(models, "${Speech.PARAKEET}/test_wavs").listFiles { f -> f.name.endsWith(".wav") }?.sortedBy { it.name } ?: emptyList()
            for (w in given + made) {
                val clip = Wav.read(w)
                if (clip == null) { out("STT ${w.name}: not a 16-bit WAV"); continue }
                val secs = clip.samples.size.toDouble() / clip.rate
                val times = LongArray(3)
                var text = ""
                for (i in times.indices) {
                    val t = now()
                    text = Speech.transcribe(r, clip.samples, clip.rate)
                    times[i] = now() - t
                }
                out("STT ${w.name}: %.1f s of speech in %d, %d, %d ms (%.0f times faster than real time)".format(secs, times[0], times[1], times[2], secs * 1000 / times.min()))
                out("    \"$text\"")
            }
            out("Native memory with Parakeet too: ${Debug.getNativeHeapAllocatedSize() / 1048576} MB")
        }
        out("== done ==")
    }

    // The library finds the callback's method by its exact signature, invoke(float[]): Integer. A Kotlin
    // lambda no longer has one (it is compiled without a class of its own), so this is a real class.
    private fun pieces(each: (FloatArray) -> Unit): (FloatArray) -> Int = object : (FloatArray) -> Int {
        override fun invoke(samples: FloatArray): Int {
            each(samples)
            return 1
        }
    }

    /** Makes (or loads) the app's key and writes its public line beside the results, for a machine to trust. */
    private fun key(): SshKey {
        val t = now()
        val key = DeviceKey.loadOrCreate("herdr-voice-android")
        out("The app's key: ${key.fingerprint}, kept ${DeviceKey.whereKept()} (ready in ${now() - t} ms)")
        File(results.parentFile, "ssh-key.pub").writeText(key.publicKeyLine + "\n")
        return key
    }

    /** The connection, start to finish: the machine's host key, signing in with the app's key, herdr-core. */
    private fun ssh(endpoint: SshEndpoint, pin: String?) = runBlocking {
        val key = key()
        var t = now()
        val shown = SshConnection.probeHostKey(endpoint)
        out("${endpoint.host}:${endpoint.port} shows ${shown.algorithm} ${shown.fingerprint} (${now() - t} ms)")
        if (pin == null) { out("No host key was given to trust (--es hostkey), so nothing more is tried."); return@runBlocking }
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            t = now()
            val link = connectToMachine(endpoint, key, listOf(pin), scope)
            out("Connected and said hello in ${now() - t} ms: herdr-core ${link.hello.version} on ${link.hello.core.name}")
            t = now()
            val home = link.api.exec(line = "printf %s \"\$HOME\"")
            out("A command there took ${now() - t} ms (its home folder ends in …${home.text.takeLast(12)})")
            t = now()
            val (terminals, _) = link.subscribe()
            out("Following events after ${now() - t} ms; ${terminals.size} terminals, ${terminals.count { it.isAgent }} of them agents")
            link.close()
            out("== done ==")
        } finally {
            scope.cancel()
        }
    }

    private fun work(job: () -> Unit) {
        worker.execute {
            try {
                job()
            } catch (e: Throwable) {
                out("Failed: $e")
                Log.e(TAG, "failed", e)
            }
        }
    }

    private fun out(line: String) {
        Log.i(TAG, line)
        try { results.appendText(line + "\n") } catch (_: Exception) {}
        ui.post {
            logView.append(line + "\n")
            scroll.post { scroll.fullScroll(ScrollView.FOCUS_DOWN) }
        }
    }

    private fun now() = SystemClock.elapsedRealtime()

    companion object {
        const val TAG = "HVTrial"
        const val SHORT = "On it."
        const val SAMPLE = "The tests pass now. The fix was a missing check in the session list, and I put the change on screen for you to look at."
    }
}
