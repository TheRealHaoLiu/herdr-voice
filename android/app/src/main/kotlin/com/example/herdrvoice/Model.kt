// What the app knows and does, apart from any screen: one machine, its threads and their records, what is
// read aloud, and the talk button. It follows the phone app's model (ios/App/HerdrVoice/AppModel.swift) in
// what it does on connecting, on an event and on a message, with the rules of `:core` deciding.
//
// Everything here runs on one thread (`main` below), so nothing needs a lock; speech and the microphone
// do their work on other threads and come back.
package com.example.herdrvoice

import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import herdrvoice.core.Who
import herdrvoice.core.AgentThread
import herdrvoice.core.Banner
import herdrvoice.core.HerdrEvent
import herdrvoice.core.InstalledFile
import herdrvoice.core.LinkError
import herdrvoice.core.MachineLink
import herdrvoice.core.Note
import herdrvoice.core.PermissionRequest
import herdrvoice.core.Pin
import herdrvoice.core.PinSync
import herdrvoice.core.Reader
import herdrvoice.core.RecordLine
import herdrvoice.core.SpeakingRules
import herdrvoice.core.StopPhrase
import herdrvoice.core.ThreadLines
import herdrvoice.core.Utterance
import herdrvoice.core.VoiceGuard
import herdrvoice.core.VoiceMachine
import herdrvoice.ssh.HostKeyInfo
import herdrvoice.ssh.SshConnection
import herdrvoice.ssh.SshEndpoint
import herdrvoice.ssh.SshKey
import herdrvoice.ssh.connectToMachine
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
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import java.io.File
import java.util.UUID

/** The one machine the app knows for now. `hostKeys` are the keys the person has accepted for it. */
data class SavedMachine(val host: String, val port: Int, val user: String, val hostKeys: List<String>) {
    val endpoint: SshEndpoint get() = SshEndpoint(host, port, user)
}

enum class Phase { Idle, Recording, Transcribing, Sending }

/** What the person chose in the settings. Kept on the device. */
data class Settings(
    /** Nothing is read aloud; lines wait as unheard. */
    val muted: Boolean = false,
    /** An announcement in another thread is read aloud. */
    val announcements: Boolean = true,
    /** `Voice.SUPERTONIC` or `Voice.GOOGLE`. */
    val voice: String = Voice.SUPERTONIC,
    /** In the client mode: `Voice.SERVER`, or one of the two above. */
    val clientVoice: String = Voice.SERVER,
) {
    fun save(prefs: SharedPreferences) {
        prefs.edit().putBoolean("muted", muted).putBoolean("announcements", announcements).putString("voice", voice).putString("clientVoice", clientVoice).apply()
    }

    companion object {
        fun load(prefs: SharedPreferences) = Settings(
            prefs.getBoolean("muted", false), prefs.getBoolean("announcements", true),
            prefs.getString("voice", Voice.SUPERTONIC) ?: Voice.SUPERTONIC, prefs.getString("clientVoice", Voice.SERVER) ?: Voice.SERVER,
        )
    }
}

/** The two ways the app reaches the agents. */
object Mode {
    /** By itself: SSH to the machine, speech on this device. */
    const val STANDALONE = "standalone"
    /** Through a herdr-voice server, as its web page does: the server transcribes and can send the voice. */
    const val CLIENT = "client"
}

/** What a screen asks of the app, in either mode. */
interface AppModel {
    val ui: StateFlow<Ui>
    fun open(id: String): Job
    fun talkDown(): Job
    fun talkUp(): Job
    fun talkCancel(): Job
    fun hush(): Job
    /** Reads a line of the open thread aloud again. What is being read stops for it. */
    fun replay(seq: Long): Job
    /** Stops the line being read; the lines that wait follow. */
    fun skip(): Job
    /** The message that waits for the open thread's agent to finish its turn is taken by it at once. */
    fun sendNow(): Job
    /** Stops what the open thread's agent is doing (its turn). The voice goes on: silencing it is another thing. */
    fun stopAgent(): Job
    /** What the open thread's agent has on its screen, as text. Throws with words for the person when it cannot be had. */
    suspend fun screen(): String
    fun answer(allow: Boolean): Job
    fun dismissBanner(): Job
    fun setMuted(on: Boolean): Job
    fun setAnnouncements(on: Boolean): Job
    fun setVoice(name: String): Job
    fun setPinned(on: Boolean): Job
    /** The app is changing to the other mode: everything stops. */
    fun shutdown()
}

/** This device as others see it: an id made once, and a name people recognise. */
fun deviceIdOf(prefs: SharedPreferences): String =
    prefs.getString("device", null) ?: ("android-" + UUID.randomUUID().toString().take(8)).also { prefs.edit().putString("device", it).apply() }

/** A thread as the list shows it. */
data class ThreadRow(
    val id: String, val terminal: String, val name: String, val state: String, val unheard: Int, val last: RecordLine?,
    val permission: PermissionRequest?,
)

/** Everything a screen shows. A new one is published whenever anything in it changes. */
data class Ui(
    val status: String = "Not set up.",
    val online: Boolean = false,
    val speech: String = "Loading speech…",
    val rows: List<ThreadRow> = emptyList(),
    val open: String? = null,
    val lines: List<RecordLine> = emptyList(),
    val phase: Phase = Phase.Idle,
    /** What was heard so far of what the person is saying. */
    val live: String = "",
    /** The thread and line being read aloud. */
    val reading: Pair<String, Long>? = null,
    /** A message of this device waits for the open thread's working agent, and the agent can be made to take it now. */
    val canSendNow: Boolean = false,
    val notice: String? = null,
    val banner: Banner? = null,
    val keyLine: String = "",
    val settings: Settings = Settings(),
    /** The reading is pinned to this device: it reads whichever device the person spoke from. */
    val pinnedHere: Boolean = false,
    val mode: String = Mode.STANDALONE,
    /** Where the open thread's replies are read aloud, in words, when that is known. */
    val where: String = "",
)

@OptIn(ExperimentalCoroutinesApi::class)
class Model(private val app: Context, private val voice: Voice) : AppModel {
    private val main = Dispatchers.Default.limitedParallelism(1)
    private val scope = CoroutineScope(SupervisorJob() + main)
    private val prefs = app.getSharedPreferences("herdr-voice", Context.MODE_PRIVATE)
    private val files: File = app.getExternalFilesDir(null) ?: app.filesDir
    private val log = File(files, "app.log")

    private val state = MutableStateFlow(Ui())
    override val ui: StateFlow<Ui> get() = state

    val deviceId: String = deviceIdOf(prefs)
    val deviceName: String = Build.MODEL ?: "Android"

    private var settings = Settings.load(prefs).also { voice.choice = it.voice }
    private val recorder = Recorder()
    private val reader = Reader(deviceId, settings.muted, settings.announcements)

    private var key: SshKey? = null
    private var machine: SavedMachine? = null
    private var runJob: Job? = null
    private var vm: VoiceMachine? = null
    private var threads: List<AgentThread> = emptyList()
    private val records = HashMap<String, List<RecordLine>>()
    private var note: JsonObject? = null
    private var open: String? = null
    private var phase = Phase.Idle
    private var playing: Utterance? = null
    private var refreshQueued = false
    /** What the person had heard of a line when they started talking over it, for the message's note. */
    private var heardTail: String? = null
    private var noticeJob: Job? = null
    private var live = ""
    private var liveJob: Job? = null

    private fun say(line: String) {
        try { log.appendText("${System.currentTimeMillis()} $line\n") } catch (_: Exception) {}
    }

    private fun plain(e: Throwable): String = e.message?.takeIf { it.isNotBlank() } ?: "Something went wrong (${e.javaClass.simpleName})."

    override fun shutdown() {
        scope.cancel()
        voice.stop()
        recorder.stop()
    }

    // Starting

    fun start() = scope.launch {
        if (runJob != null) return@launch
        try {
            val k = withContext(Dispatchers.IO) { DeviceKey.loadOrCreate("herdr-voice-android") }
            key = k
            File(files, "ssh-key.pub").writeText(k.publicKeyLine + "\n")
            state.value = state.value.copy(keyLine = k.publicKeyLine)
        } catch (e: Exception) {
            state.value = state.value.copy(status = "This device's key could not be made. ${plain(e)}")
            return@launch
        }
        machine = savedMachine()
        scope.launch {
            try {
                withContext(Dispatchers.IO) { voice.load() }
                state.value = state.value.copy(speech = "")
            } catch (e: Throwable) {
                state.value = state.value.copy(speech = "Speech is not ready: ${plain(e)}")
                say("speech failed: $e")
            }
            pump()
        }
        connect()
    }

    /** The machine the app was last told to use, for a form to start from. */
    fun savedMachine(): SavedMachine? = prefs.getString("host", null)?.let { h ->
        SavedMachine(h, prefs.getInt("port", 22), prefs.getString("user", "") ?: "", (prefs.getString("hostkeys", "") ?: "").split('\n').filter { it.isNotBlank() })
    }

    /** Asks a machine for its host key without trusting it, for the person to compare. */
    suspend fun lookAt(endpoint: SshEndpoint): HostKeyInfo = SshConnection.probeHostKey(endpoint, 8_000)

    /** Sets the machine the app talks to (one for now) and connects to it. */
    fun setMachine(m: SavedMachine) = scope.launch {
        prefs.edit().putString("host", m.host).putInt("port", m.port).putString("user", m.user).putString("hostkeys", m.hostKeys.joinToString("\n")).apply()
        machine = m
        connect()
    }

    private fun connect() {
        runJob?.cancel()
        val m = machine
        val k = key
        if (m == null || k == null) { state.value = state.value.copy(status = "No machine is set up yet.", online = false); return }
        runJob = scope.launch { run(m, k) }
    }

    /** The files the app puts on a machine, from the copies packed into the app. */
    private fun hostFiles(): List<InstalledFile> {
        fun asset(path: String) = app.assets.open("host/$path").use { it.readBytes() }
        return listOf(InstalledFile("say", asset("say"), "700"), InstalledFile("hear", asset("hear"), "700"), InstalledFile("instruction", asset("instruction"), "600")) +
            (app.assets.list("host/programs") ?: emptyArray()).sorted().map { InstalledFile("programs/$it", asset("programs/$it"), "600") }
    }

    private suspend fun run(m: SavedMachine, k: SshKey) {
        var backoff = 2_000L
        while (scope.isActive) {
            publish(status = "Connecting to ${m.host}…", online = false)
            var link: MachineLink? = null
            try {
                link = connectToMachine(m.endpoint, k, m.hostKeys, scope, timeoutMs = 8_000)
                val machine = VoiceMachine(link, deviceId, deviceName)
                // Another device's settings on the machine (how long lines are kept, the phrase for yes) are left as they are.
                machine.prepare(hostFiles(), keepConfig = true)
                val (_, events) = link.subscribe()
                vm = machine
                refreshNote(); refreshThreads(); refreshRecords(all = true)
                publish(status = "Connected to ${link.hello.core.name}.", online = true)
                say("connected to ${m.host}")
                backoff = 2_000
                speakPending()
                val poller = scope.launch { poll() }
                try { events.collect { handle(it) } } finally { poller.cancel() }
                publish(status = "The connection to the machine was lost. Reconnecting…", online = false)
            } catch (e: CancellationException) {
                throw e
            } catch (e: LinkError.HostKeyMismatch) {
                publish(status = "The machine's host key is not the one this app trusts (it shows ${e.fingerprint}). Not connecting.", online = false)
                return
            } catch (e: LinkError.AuthenticationFailed) {
                publish(status = "The machine refused this device's key. Add the key to the machine's authorized_keys.", online = false)
                return
            } catch (e: Exception) {
                say("connection failed: $e")
                publish(status = plain(e) + " Trying again…", online = false)
            } finally {
                vm = null
                val l = link
                if (l != null) withContext(kotlinx.coroutines.NonCancellable) { try { l.close() } catch (_: Exception) {} }
            }
            delay(backoff)
            backoff = minOf(backoff * 2, 30_000)
        }
    }

    private fun handle(e: HerdrEvent) {
        when (e) {
            is HerdrEvent.Turn, is HerdrEvent.Status, is HerdrEvent.TerminalEvent -> scheduleRefresh()
            is HerdrEvent.Doc -> if (e.name == Note.NAME) scope.launch { refreshNote(); speakPending() }
            HerdrEvent.Missed -> scope.launch { refreshThreads(); refreshRecords(all = true); refreshNote(); speakPending() }
            HerdrEvent.Heartbeat -> {}
        }
    }

    private fun scheduleRefresh() {
        if (refreshQueued) return
        refreshQueued = true
        scope.launch {
            delay(250)
            refreshQueued = false
            refreshThreads()
            refreshRecords(all = true)   // an announcement can come in any thread
        }
    }

    private suspend fun poll() {
        var tick = 0
        while (true) {
            delay(1_500)
            tick++
            val machine = vm ?: return
            if (tick % 40 == 0) try { machine.heartbeat() } catch (e: CancellationException) { throw e } catch (_: Exception) {}
            refreshRecords(all = tick % 4 == 0)
            if (tick % 4 == 0) { refreshNote(); speakPending() }
        }
    }

    // Refreshing

    private suspend fun <T> quietly(what: suspend () -> T): T? =
        try { what() } catch (e: CancellationException) { throw e } catch (e: Exception) { null }

    private suspend fun refreshNote() {
        val machine = vm ?: return
        val n = quietly { machine.notes.read().first } ?: return
        if (n != note) { note = n; publish() }
    }

    private suspend fun refreshThreads() {
        val machine = vm ?: return
        val ts = quietly { machine.threads() } ?: return
        if (ts == threads) return
        for (gone in threads.map { it.id } - ts.map { it.id }.toSet()) { reader.forget(gone); records.remove(gone); if (open == gone) open = null }
        threads = ts
        publish()
    }

    /** Reads the records of the machine's threads: the open one always, the rest when `all`. */
    private suspend fun refreshRecords(all: Boolean) {
        val machine = vm ?: return
        var changed = false
        for (t in threads) {
            if (!all && t.id != open && t.id != reader.speakingThread) continue
            val fresh = quietly { machine.readRecord(t.terminal) } ?: continue
            if (records[t.id] == fresh) continue
            records[t.id] = fresh
            changed = true
        }
        if (changed) speakPending()
    }

    // Reading aloud

    private fun speakPending() {
        val n = note ?: return publish()
        val banners = reader.consider(threads.map { ThreadLines(it, records[it.id] ?: emptyList()) }, n, System.currentTimeMillis(), open)
        publish(banner = banners.lastOrNull() ?: state.value.banner)
        pump()
    }

    /** Starts the next waiting line when nothing is being read and the person is not talking. */
    private fun pump() {
        if (phase != Phase.Idle || playing != null || !voice.ready) return
        val u = again?.also { again = null } ?: reader.next() ?: return publish()
        playing = u
        publish()
        say("read ${u.terminal} line ${u.seq}${if (u.announcement) " (announcement)" else ""}")
        // A line counts as heard when it starts playing.
        if (u.marksHeard) scope.launch { val machine = vm; if (machine != null) quietly { machine.markHeard(u.terminal, u.seq) } }
        scope.launch {
            val outcome = try {
                withContext(Dispatchers.IO) { voice.read(u.text) }
            } catch (e: Throwable) {
                say("reading failed: $e")
                notice("The line could not be read aloud. ${plain(e)}")
                Voice.Outcome(true, null)
            }
            // Cut off because the person began to talk: the message that follows says how far they heard.
            if (!outcome.finished && phase != Phase.Idle) heardTail = outcome.heardTail
            playing = null
            publish()
            pump()
        }
    }

    /** Stops the voice and drops what was waiting. The lines that never started stay unheard. */
    override fun hush() = scope.launch {
        again = null
        reader.hush()
        voice.stop()
    }

    override fun skip() = scope.launch { voice.stop() }

    /** The threads in which a message of this device waits for the agent's turn to end. */
    private val waitingNow = HashSet<String>()

    override fun stopAgent() = scope.launch {
        val thread = threads.firstOrNull { it.id == open } ?: return@launch
        val machine = vm ?: return@launch notice("Not connected to the machine, so nothing was stopped.")
        try {
            // A stop that worked shows by itself: the thread is no longer working, and the button goes.
            machine.stop(thread.terminal).refusal?.let { notice(it) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            notice(plain(e))
        }
    }

    override fun sendNow() = scope.launch {
        val id = open ?: return@launch
        val thread = threads.firstOrNull { it.id == id } ?: return@launch
        val machine = vm ?: return@launch notice("Not connected to the machine.")
        try {
            val r = machine.sendNow(thread.terminal)
            r.refusal?.let { notice(it) }
            waitingNow -= id
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            notice(plain(e))
        }
        publish()
    }

    /** The terminal's screen as herdr-core gives it, its last lines. */
    override suspend fun screen(): String = withContext(main) {
        val id = open ?: throw IllegalStateException("Choose a thread first.")
        val thread = threads.firstOrNull { it.id == id } ?: throw IllegalStateException("That thread is no longer there.")
        val machine = vm ?: throw IllegalStateException("Not connected to the machine.")
        try { machine.screen(thread.terminal).trimEnd() } catch (e: Exception) { throw IllegalStateException(plain(e)) }
    }

    /** A line the person asked to hear again: it is read next, and marks nothing. */
    private var again: Utterance? = null

    override fun replay(seq: Long) = scope.launch {
        val id = open ?: return@launch
        val thread = threads.firstOrNull { it.id == id } ?: return@launch
        val line = records[id]?.firstOrNull { it.seq == seq } ?: return@launch
        if (phase != Phase.Idle) return@launch
        if (!voice.ready) return@launch notice("The voice is not loaded yet.")
        again = Utterance(id, thread.coreId, thread.terminal, seq, line.words, line.words, line.who == Who.Announce, marksHeard = false)
        // The line being read stops, and the reading goes on with this one.
        if (playing != null) voice.stop() else pump()
    }

    // Settings

    private fun keep(now: Settings) {
        settings = now
        now.save(prefs)
    }

    /** Mute: the voice stops and lines wait as unheard; unmuting reads the open thread's waiting lines. */
    override fun setMuted(on: Boolean) = scope.launch {
        keep(settings.copy(muted = on))
        reader.setMuted(on)
        if (on) voice.stop()
        speakPending()
    }

    override fun setAnnouncements(on: Boolean) = scope.launch {
        keep(settings.copy(announcements = on))
        reader.setAnnouncements(on)
        publish()
    }

    override fun setVoice(name: String) = scope.launch {
        keep(settings.copy(voice = name))
        voice.choice = name
        publish()
    }

    /** Pins the reading to this device, or lets it go again (it then follows the device the person spoke from). */
    override fun setPinned(on: Boolean) = scope.launch {
        val machine = vm ?: return@launch notice("Not connected, so the pin was not changed.")
        try {
            // Letting go is a pin with no device and the time of now, so that it wins over an older pin elsewhere.
            PinSync.set(Pin(if (on) deviceId else null, System.currentTimeMillis()), listOf(machine))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            notice(plain(e))
        }
        refreshNote()
        speakPending()
    }

    // Threads

    /** The person opens a thread: it becomes the one that is read aloud and the one the talk button speaks to. */
    override fun open(id: String) = scope.launch {
        open = id
        val old = reader.open(id)
        if (old != null && playing?.threadId == old) voice.stop()
        publish(banner = state.value.banner?.takeIf { it.threadId != id })
        refreshRecords(all = false)
        refreshNote()
        speakPending()
    }

    override fun dismissBanner() = scope.launch { publish(banner = null, clearBanner = true) }

    // Talking

    /** The talk button goes down: whatever is being read stops, and the microphone opens. */
    override fun talkDown() = scope.launch {
        if (phase != Phase.Idle) return@launch
        if (open == null) return@launch notice("Open a thread first: that is who you talk to.")
        if (!voice.ready) return@launch notice("Speech is still loading.")
        heardTail = null
        phase = Phase.Recording
        if (playing != null) voice.stop()
        reader.hush()
        live = ""
        if (!recorder.start()) {
            phase = Phase.Idle
            notice("The microphone could not be opened.")
        } else {
            liveJob = scope.launch { showWordsWhileTalking() }
        }
        publish()
    }

    /**
     * While the person talks, what they have said so far is transcribed again and again and shown, as the
     * phone app does: about every second at first, less often as the recording grows.
     */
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

    /** The talk button comes up: what was said is transcribed, judged by the rules and sent to the open thread. */
    override fun talkUp() = scope.launch {
        if (phase != Phase.Recording) return@launch
        liveJob?.cancel()
        val samples = recorder.stop() ?: FloatArray(0)
        val id = open
        val thread = threads.firstOrNull { it.id == id }
        val machine = vm
        phase = Phase.Transcribing
        publish()
        try {
            val text = withContext(Dispatchers.IO) { voice.transcribe(samples) }
            say("heard ${samples.size / 16000.0} s")
            live = text
            when (val o = StopPhrase.outcomeOf(text, samples, true, null, StopPhrase.stopInUse(null, null))) {
                is StopPhrase.Outcome.Dropped -> notice(VoiceGuard.droppedNotice(o.heard, o.reason))
                is StopPhrase.Outcome.StopAgent -> {
                    if (thread == null || machine == null) notice("Not connected, so nothing was stopped.")
                    else machine.stop(thread.terminal).refusal?.let { notice(it) }
                }
                is StopPhrase.Outcome.Send -> {
                    if (thread == null || machine == null) { notice("Not connected, so this was not sent: \"${o.text}\""); return@launch }
                    phase = Phase.Sending
                    publish()
                    // Lines that were never played are told to the agent; the one that was cut off is told by its last words.
                    val unheard = reader.unheardCount(thread.id)
                    val busy = thread.state == "working"
                    val sent = machine.deliver(thread.terminal, o.text, typed = false, heardTail = heardTail, unheardLines = unheard)
                    sent.reply.refusal?.let { notice(it) }
                    // Sent to an agent in the middle of a turn, the message waits for the turn to end.
                    if (busy && sent.reply.sent) waitingNow += thread.id
                    refreshNote()
                    refreshRecords(all = false)
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            say("talk failed: $e")
            notice(plain(e))
        } finally {
            heardTail = null
            live = ""
            phase = Phase.Idle
            publish()
            speakPending()
        }
    }

    /** Throws away what is being recorded. */
    override fun talkCancel() = scope.launch {
        if (phase != Phase.Recording) return@launch
        liveJob?.cancel()
        recorder.stop()
        live = ""
        phase = Phase.Idle
        publish()
        speakPending()
    }

    /** Answers the open thread's permission request, naming the request the person was shown. */
    override fun answer(allow: Boolean) = scope.launch {
        val thread = threads.firstOrNull { it.id == open } ?: return@launch
        val request = thread.permission ?: return@launch
        val machine = vm ?: return@launch notice("Not connected.")
        try {
            machine.answerPermission(thread.terminal, allow, request.request).refusal?.let { notice(it) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            notice(plain(e))
        }
        scheduleRefresh()
    }

    // The screen

    private fun notice(text: String) {
        say("notice: $text")
        state.value = state.value.copy(notice = text)
        noticeJob?.cancel()
        noticeJob = scope.launch { delay(12_000); state.value = state.value.copy(notice = null) }
    }

    private fun publish(status: String? = null, online: Boolean? = null, banner: Banner? = state.value.banner, clearBanner: Boolean = false) {
        val heardOf = { t: AgentThread -> reader.heard(t.id) }
        val rows = threads.map { t ->
            val lines = records[t.id] ?: emptyList()
            ThreadRow(t.id, t.terminal, t.name, t.state, SpeakingRules.unheardLines(lines, heardOf(t)).size, lines.lastOrNull(), t.permission)
        }.sortedByDescending { it.last?.at ?: 0 }
        waitingNow.retainAll { id -> threads.any { it.id == id && it.state == "working" } }
        val now = state.value
        state.value = now.copy(
            canSendNow = open in waitingNow,
            status = status ?: now.status, online = online ?: now.online, rows = rows, open = open,
            settings = settings, pinnedHere = note?.let { Note.pin(it)?.device == deviceId } ?: false,
            lines = open?.let { records[it] } ?: emptyList(), phase = phase, live = live, reading = playing?.let { it.threadId to it.seq },
            banner = if (clearBanner) null else banner,
        )
    }
}
