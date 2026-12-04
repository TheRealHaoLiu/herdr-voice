// The app in its client mode: it reaches the agents through a herdr-voice server (server/ in this
// repository), the way the server's web page and the handheld client do. The server reaches the machines,
// keeps the rules, transcribes what is said and can send the voice of each line; this device is the
// microphone, the speaker and the screen. Which lines this device reads aloud is the server's decision
// (`play` on its stream), so there is no reading rule here.
//
// Like `Model`, everything runs on one thread; the calls to the server block and are made off it.
package com.example.herdrvoice

import kotlin.concurrent.thread
import android.content.Context
import android.os.Build
import herdrvoice.client.Ask
import herdrvoice.client.Paired
import herdrvoice.client.Pairing
import herdrvoice.client.ServerApi
import herdrvoice.client.ServerError
import herdrvoice.client.Session
import herdrvoice.client.Speaker
import herdrvoice.client.StreamItem
import herdrvoice.client.Wav
import herdrvoice.core.Banner
import herdrvoice.core.PermissionRequest
import herdrvoice.core.RecordLine
import herdrvoice.core.Who
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.net.URI
import java.util.Base64
import java.util.TreeMap

@OptIn(ExperimentalCoroutinesApi::class)
class ClientModel(private val app: Context, private val voice: Voice) : AppModel {
    private val main = Dispatchers.Default.limitedParallelism(1)
    private val scope = CoroutineScope(SupervisorJob() + main)
    private val prefs = app.getSharedPreferences("herdr-voice", Context.MODE_PRIVATE)
    /** The server's address, its access key and its certificate authority: in the app's own storage, which other apps cannot read. */
    private val kept = app.getSharedPreferences("herdr-voice-server", Context.MODE_PRIVATE)
    private val files: File = app.getExternalFilesDir(null) ?: app.filesDir
    private val log = File(files, "app.log")

    private val state = MutableStateFlow(Ui(mode = Mode.CLIENT, status = "Not paired with a server yet.", speech = ""))
    override val ui: StateFlow<Ui> get() = state

    private val deviceId = deviceIdOf(prefs)
    private val deviceName = Build.MODEL ?: "Android"
    private var settings = Settings.load(prefs)
    private val recorder = Recorder()

    private var api: ServerApi? = null
    private var runJob: Job? = null
    private var online = false
    private var status = "Not paired with a server yet."
    private var sessions: List<Session> = emptyList()
    private var pinnedHere = false
    private var open: String? = null
    /** The open thread's lines, by their number in the record. */
    private val lines = TreeMap<Long, RecordLine>()
    private var ask: Ask? = null
    private var speaker: Speaker? = null
    /** Lines the server handed over to be read aloud, in its order. */
    private val waiting = ArrayDeque<StreamItem>()
    private var playing: StreamItem? = null
    /** A line the person asked to hear again: it is read next. */
    private var again: StreamItem? = null
    /** The server's voice of the lines it sent lately, to play one again; the oldest go when they add up to much. */
    private val voices = LinkedHashMap<Pair<String, Long>, String>()
    private var phase = Phase.Idle
    private var live = ""
    private var liveJob: Job? = null
    private var heardTail: String? = null
    private var notice: String? = null
    private var noticeJob: Job? = null
    private var banner: Banner? = null

    private fun say(line: String) {
        try { log.appendText("${System.currentTimeMillis()} $line\n") } catch (_: Exception) {}
    }

    private suspend fun <T> io(call: () -> T): T = withContext(Dispatchers.IO) { call() }

    /** The server's voice is asked for only when it is the chosen one: making it is work for the server's machine. */
    private val wantsServerVoice: Boolean get() = settings.clientVoice == Voice.SERVER

    override fun shutdown() {
        scope.cancel()
        voice.stop()
        recorder.stop()
        // The server is told that this device no longer listens there; else it would take the next lines for it.
        api?.let { thread(isDaemon = true, name = "herdr-voice-leave") { it.leave() } }
    }

    // Starting and pairing

    fun start() = scope.launch {
        voice.choice = if (wantsServerVoice) Voice.SUPERTONIC else settings.clientVoice
        // The models, when they are on this device, show the words while the person talks and read a line the
        // server sent without a voice. Without them the mode still works.
        if (voice.present) scope.launch {
            try { withContext(Dispatchers.IO) { voice.load() } } catch (e: Throwable) { say("speech not loaded: $e") }
            pump()
        }
        val server = kept.getString("server", null)
        val key = kept.getString("key", null)
        val ca = kept.getString("ca", null)
        if (server != null && key != null && ca != null) connect(Paired(server, key, ca)) else publish()
    }

    /** Whether a server is paired, and its address for showing. */
    fun pairedServer(): String? = kept.getString("server", null)

    /**
     * Trades a pairing link's one-time code for the server's key and connects. Returns null when it worked,
     * else what went wrong in words for the screen (a refusal or an expiry on the computer included).
     * `onWaiting` is called when the server has asked the person on its computer and the answer is awaited.
     */
    suspend fun pair(link: String, onWaiting: () -> Unit = {}): String? = withContext(main) {
        try {
            val p = io { Pairing.pair(link, onWaiting = { scope.launch { onWaiting() } }) }
            kept.edit().putString("server", p.server).putString("key", p.key).putString("ca", p.caPem).apply()
            say("paired with ${p.server}")
            connect(p)
            null
        } catch (e: ServerError) {
            say("pairing failed: ${e.message}")
            e.message
        }
    }

    private fun connect(p: Paired) {
        runJob?.cancel()
        // A server that is being replaced by another is told; the same server keeps this device as it is.
        api?.takeIf { it.server != p.server.trimEnd('/') }?.let { thread(isDaemon = true, name = "herdr-voice-leave") { it.leave() } }
        val made = try { ServerApi(p, deviceId, deviceName) } catch (e: ServerError) { status = e.message ?: "The server's certificate could not be read."; publish(); return }
        api = made
        runJob = scope.launch { run(made) }
    }

    private suspend fun run(api: ServerApi) {
        val host = try { URI(api.server).host } catch (e: Exception) { api.server }
        var backoff = 2_000L
        while (true) {
            online = false
            try {
                status = "Connecting to the voice server at $host…"; publish()
                refreshSessions(api)
                var after = io { api.stream(-1, 0, settings.announcements, wantsServerVoice, settings.muted) }.last
                var epoch = 0L
                online = true
                status = "Connected to the voice server at $host."
                say("connected to the server at $host")
                backoff = 2_000
                open?.let { reopen(api, it) }
                publish()
                val poller = scope.launch {
                    while (true) {
                        delay(3_000)
                        try { refreshSessions(api); publish() } catch (e: ServerError) {}
                    }
                }
                try {
                    var failures = 0
                    while (true) {
                        val r = try {
                            io { api.stream(after, 25, settings.announcements, wantsServerVoice, settings.muted) }
                        } catch (e: ServerError.Unreachable) {
                            if (++failures >= 3) throw e
                            delay(1_000)
                            continue
                        }
                        failures = 0
                        if (epoch != 0L && r.epoch != epoch) {
                            // The server was restarted: its numbering began again, and it has forgotten which thread is open here.
                            say("the server restarted")
                            epoch = r.epoch
                            after = io { api.stream(-1, 0, settings.announcements, wantsServerVoice, settings.muted) }.last
                            open?.let { reopen(api, it) }
                            continue
                        }
                        epoch = r.epoch
                        for (item in r.items) take(item)
                        after = r.last
                        if (r.items.isNotEmpty()) { publish(); pump() }
                    }
                } finally {
                    poller.cancel()
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: ServerError.BadKey) {
                online = false; status = e.message!!; publish(); return
            } catch (e: ServerError.Certificate) {
                online = false; status = e.message!!; publish(); return
            } catch (e: ServerError) {
                say("server: ${e.message}")
                online = false; status = "${e.message} Trying again…"; publish()
            }
            delay(backoff)
            backoff = minOf(backoff * 2, 30_000)
        }
    }

    private suspend fun refreshSessions(api: ServerApi) {
        val list = io { api.sessions() }
        sessions = list.sessions
        pinnedHere = list.pin.mine
        val id = open ?: return
        val mine = sessions.firstOrNull { it.address == id }
        if (mine?.status == "blocked") {
            if (ask == null) ask = try { io { api.screen(id) }.ask } catch (e: ServerError) { null }
        } else ask = null
    }

    private fun who(name: String) = when (name) { "me" -> Who.Me; "announce" -> Who.Announce; else -> Who.Agent }

    /** One thing from the stream: shown when it belongs to the open thread, and queued when this device is to read it. */
    private fun take(item: StreamItem) {
        if (item.address == open) lines[item.seq] = RecordLine(item.seq, item.at / 1000, who(item.who), item.deviceName, null, item.text)
        if (item.kind == "announcement" && item.address != open) {
            banner = Banner(item.address, item.seq, item.from, item.text)
        }
        item.audio?.let { a ->
            voices[item.address to item.seq] = a
            while (voices.size > 1 && voices.values.sumOf { it.length.toLong() } > 16_000_000) voices.remove(voices.keys.first())
        }
        // Muted, the line is only shown. The server is told of the mute and sends such a line with `play` false; a
        // server from before it knew of mute sends it to be read and counts it as heard.
        if (item.play && !settings.muted) waiting.addLast(item)
        if (item.play) say("to read: ${item.address} line ${item.seq}${if (item.audio != null) " (with the server's voice)" else ""}")
    }

    // Reading aloud

    private fun pump() {
        if (phase != Phase.Idle || playing != null) return
        val item = again?.also { again = null } ?: waiting.removeFirstOrNull() ?: return
        playing = item
        publish()
        scope.launch {
            val outcome = try {
                withContext(Dispatchers.IO) {
                    val clip = item.audio?.let { a -> try { Wav.decode(Base64.getDecoder().decode(a)) } catch (e: IllegalArgumentException) { null } }
                    when {
                        clip != null && clip.channels == 1 -> voice.play(clip.samples, clip.rate, item.say)
                        voice.canRead -> voice.read(item.say)
                        // Nothing here can voice it: the line is shown and that is all.
                        else -> Voice.Outcome(true, null)
                    }
                }
            } catch (e: Throwable) {
                say("reading failed: $e")
                Voice.Outcome(true, null)
            }
            if (!outcome.finished && phase != Phase.Idle) heardTail = outcome.heardTail
            playing = null
            publish()
            pump()
        }
    }

    override fun hush() = scope.launch {
        again = null
        waiting.clear()
        voice.stop()
    }

    override fun skip() = scope.launch { voice.stop() }

    /** The threads in which a message of this device waits for the agent's turn to end. */
    private val waitingNow = HashSet<String>()

    override fun stopAgent() = scope.launch {
        val id = open ?: return@launch
        val a = api ?: return@launch tell("Not connected to the server, so nothing was stopped.")
        try {
            // A stop that worked shows by itself: the thread is no longer working, and the button goes.
            val r = io { a.stop(id) }
            if (!r.stopped) tell(r.error ?: "The agent did not stop.")
        } catch (e: ServerError) {
            tell(e.message ?: "The server did not answer.")
        }
        publish()
    }

    override fun sendNow() = scope.launch {
        val id = open ?: return@launch
        val a = api ?: return@launch tell("Not connected to the server.")
        try {
            val r = io { a.now(id) }
            if (!r.sent) tell(r.error ?: "The agent did not take it.")
            waitingNow -= id
        } catch (e: ServerError) {
            tell(e.message ?: "The server did not answer.")
        }
        publish()
    }

    /** What the server gives of the agent's screen: what it wrote since the last message, without its input box. */
    override suspend fun screen(): String = withContext(main) {
        val id = open ?: throw IllegalStateException("Choose a thread first.")
        val a = api ?: throw IllegalStateException("Not paired with a server.")
        try { io { a.screen(id) }.screen.trimEnd() } catch (e: ServerError) { throw IllegalStateException(e.message ?: "The server did not answer.") }
    }

    /** With the server's voice when this device still has it for that line, else with the device's own. */
    override fun replay(seq: Long) = scope.launch {
        val id = open ?: return@launch
        val line = lines[seq] ?: return@launch
        if (phase != Phase.Idle) return@launch
        val kept = voices[id to seq]
        if (kept == null && !voice.canRead) return@launch tell("This device no longer has that line's voice, and has none of its own loaded.")
        again = StreamItem(id = -1, kind = "progress", address = id, seq = seq, text = line.words, play = true, say = line.words, audio = kept)
        if (playing != null) voice.stop() else pump()
    }

    // Settings

    private fun keep(now: Settings) { settings = now; now.save(prefs) }

    /**
     * Mute: the voice stops and the server is told at once, so that the lines that come next stay unheard (a
     * call that takes nothing off the stream). Unmuted, the open thread is opened again, which reads what waited.
     */
    override fun setMuted(on: Boolean) = scope.launch {
        keep(settings.copy(muted = on))
        if (on) { waiting.clear(); voice.stop() }
        publish()
        val a = api ?: return@launch
        try {
            io { a.stream(-1, 0, settings.announcements, wantsServerVoice, on) }
            if (!on) open?.let { reopen(a, it) }
        } catch (e: ServerError) {}
        publish()
    }

    /** Takes effect with the next look at the stream, which tells the server. */
    override fun setAnnouncements(on: Boolean) = scope.launch { keep(settings.copy(announcements = on)); publish() }

    override fun setVoice(name: String) = scope.launch {
        keep(settings.copy(clientVoice = name))
        voice.choice = if (name == Voice.SERVER) Voice.SUPERTONIC else name
        publish()
    }

    override fun setPinned(on: Boolean) = scope.launch {
        val a = api ?: return@launch tell("Not paired with a server.")
        try { pinnedHere = io { a.pin(on) }.mine } catch (e: ServerError) { tell(e.message ?: "The pin was not changed.") }
        open?.let { id -> try { speaker = io { a.history(id) }.speaker } catch (e: ServerError) {} }
        publish()
    }

    // Threads

    override fun open(id: String) = scope.launch {
        val old = open
        open = id
        if (old != id) {
            lines.clear(); ask = null; speaker = null
            // The old thread's voice stops; an announcement that waits is still read.
            waiting.removeAll { it.address == old && it.kind == "progress" }
            if (playing?.let { it.address == old && it.kind == "progress" } == true) voice.stop()
        }
        if (banner?.threadId == id) banner = null
        publish()
        val a = api ?: return@launch
        try { reopen(a, id) } catch (e: ServerError) { tell(e.message ?: "The thread could not be opened.") }
        publish()
        pump()
    }

    /** Tells the server this thread is the open one and takes its record. What this device is to read now comes on the stream. */
    private suspend fun reopen(api: ServerApi, id: String) {
        val h = io { api.history(id) }
        if (open != id) return
        for (i in h.items) lines[i.seq] = RecordLine(i.seq, i.at / 1000, who(i.who), i.deviceName, null, i.text)
        speaker = h.speaker
        refreshSessions(api)
    }

    override fun dismissBanner() = scope.launch { banner = null; publish() }

    // Talking

    override fun talkDown() = scope.launch {
        if (phase != Phase.Idle) return@launch
        if (open == null) return@launch tell("Open a thread first: that is who you talk to.")
        if (api == null || !online) return@launch tell("Not connected to the server.")
        heardTail = null
        phase = Phase.Recording
        if (playing != null) voice.stop()
        live = ""
        if (!recorder.start()) {
            phase = Phase.Idle
            tell("The microphone could not be opened.")
        } else if (voice.canTranscribe) {
            liveJob = scope.launch { showWordsWhileTalking() }
        }
        publish()
    }

    /** The words so far, made on this device when its models are loaded. Only for showing: what is sent is what the server hears. */
    private suspend fun showWordsWhileTalking() {
        while (phase == Phase.Recording) {
            val seconds = recorder.soFar().size / 16000.0
            delay((maxOf(0.7, seconds / 5) * 1000).toLong())
            if (phase != Phase.Recording) return
            val clip = recorder.soFar()
            if (clip.size <= 8000) continue
            val words = try {
                withContext(Dispatchers.IO) { voice.transcribe(clip) }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                continue
            }
            if (phase == Phase.Recording) { live = words; publish() }
        }
    }

    /** The clip goes to the server, which turns it into words and judges them; the words then go to the open thread. */
    override fun talkUp() = scope.launch {
        if (phase != Phase.Recording) return@launch
        liveJob?.cancel()
        val samples = recorder.stop() ?: FloatArray(0)
        val id = open
        val a = api
        phase = Phase.Transcribing
        publish()
        try {
            if (id == null || a == null) return@launch tell("Not connected, so nothing was sent.")
            val heard = io { a.hear(Wav.encode(samples), id) }
            say("heard ${samples.size / 16000.0} s")
            if (heard.error != null || heard.heard.isBlank()) return@launch tell(heard.error ?: "I didn't catch anything.")
            live = heard.heard
            phase = Phase.Sending
            publish()
            // Sending drops what still waited of this thread; the line that was cut off is told by its last words.
            waiting.removeAll { it.address == id }
            val r = io { a.say(id, heard.heard, spoken = true, interrupted = heardTail) }
            if (r.steered) waitingNow += id
            (r.error ?: r.note)?.let { tell(it) }
            if (r.ask != null) ask = r.ask
            try { reopen(a, id) } catch (e: ServerError) {}
        } catch (e: CancellationException) {
            throw e
        } catch (e: ServerError) {
            say("talk failed: ${e.message}")
            tell(e.message ?: "That was not sent.")
        } finally {
            heardTail = null
            live = ""
            phase = Phase.Idle
            publish()
            pump()
        }
    }

    override fun talkCancel() = scope.launch {
        if (phase != Phase.Recording) return@launch
        liveJob?.cancel()
        recorder.stop()
        live = ""
        phase = Phase.Idle
        publish()
        pump()
    }

    /** Answers the open thread's permission request, naming the request the person was shown. */
    override fun answer(allow: Boolean) = scope.launch {
        val id = open ?: return@launch
        val asked = ask ?: return@launch
        val a = api ?: return@launch tell("Not connected to the server.")
        try {
            val r = io { a.answer(id, allow, asked.what) }
            r.error?.let { tell(it) }
            ask = if (r.answered) null else r.ask ?: ask
            refreshSessions(a)
        } catch (e: ServerError) {
            tell(e.message ?: "That was not answered.")
        }
        publish()
    }

    // The screen

    private fun tell(text: String) {
        say("notice: $text")
        notice = text
        publish()
        noticeJob?.cancel()
        noticeJob = scope.launch { delay(12_000); notice = null; publish() }
    }

    private fun publish() {
        val id = open
        val asked = ask
        val rows = sessions.map { s ->
            val request = if (s.address == id && asked != null && asked.permission && asked.can) PermissionRequest(s.address, s.app, asked.shown, asked.what) else null
            val name = if (s.machine.isEmpty() || s.machine == "This machine") s.displayName else "${s.displayName} (${s.machine})"
            ThreadRow(s.address, s.address, name, s.status ?: "", s.unheard, null, request)
        }
        waitingNow.retainAll { w -> sessions.any { it.address == w && it.status == "working" && it.can_now } }
        val sp = speaker
        val where = when {
            id == null || sp == null -> ""
            sp.mine -> if (sp.pinned) "Replies are read here (pinned)" else "Replies are read here"
            sp.name != null -> "Replies are read on ${sp.name}" + if (sp.pinned) " (pinned)" else ""
            else -> "Replies are read on the device you next talk from"
        }
        state.value = Ui(
            status = status, online = online, speech = "", rows = rows, open = id, lines = lines.values.toList(), phase = phase, live = live,
            reading = playing?.let { it.address to it.seq }, canSendNow = id in waitingNow, notice = notice, banner = banner, keyLine = "",
            settings = settings, pinnedHere = pinnedHere, mode = Mode.CLIENT, where = where,
        )
    }
}
