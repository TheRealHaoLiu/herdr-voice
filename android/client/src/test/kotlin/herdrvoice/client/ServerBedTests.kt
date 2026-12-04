// The calls to a herdr-voice server, against a real one: the server of this repository, started beside the
// test bed of ios/tools/testbed (tools/testbed-server.sh), with the bed's fake agents behind it. Nothing here
// touches the real server or the real account's herdr-core.
package herdrvoice.client

import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import java.io.File
import java.util.Base64
import kotlin.concurrent.thread
import kotlin.math.sin
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

object ServerBed {
    private fun run(vararg command: String): Map<String, String> {
        val p = ProcessBuilder(*command)
        val env = p.environment()
        val keep = mapOf("PATH" to (env["PATH"] ?: "/usr/bin:/bin"), "HOME" to System.getProperty("user.home"))
        env.clear(); env.putAll(keep)
        val r = p.start()
        val out = r.inputStream.bufferedReader().readText()
        val err = r.errorStream.bufferedReader().readText()
        check(r.waitFor() == 0) { "${command.last()} failed: $err" }
        return out.lines().filter { '=' in it }.associate { it.substringBefore('=') to it.substringAfter('=') }
    }

    private val facts: Map<String, String> by lazy {
        val bed = File(System.getProperty("herdrvoice.testbed") ?: error("herdrvoice.testbed is not set"))
        run("/bin/sh", File(bed, "start.sh").path)
        run("/bin/sh", File(bed, "seed.sh").path)
        run("/bin/sh", System.getProperty("herdrvoice.bedserver") ?: error("herdrvoice.bedserver is not set"), "start")
    }
    val server: String get() = "https://127.0.0.1:${facts.getValue("PORT")}"
    private val state: File get() = File(facts.getValue("STATE"))
    /** What a paired device holds, read from the test server's own files (a throwaway key in the cache folder). */
    val paired: Paired get() = Paired(server, File(state, "psk").readText().trim(), File(state, "tls/ca.crt").readText())

    fun api(device: String = "test-${System.nanoTime() % 1_000_000}") = ServerApi(paired, device, "Test $device")

    /** A pairing link, asked for the way the person's computer asks: from the server's machine, with the key. */
    fun pairingLink(): String =
        json.parseToJsonElement(api().call("POST", "/api/pair-code", ByteArray(0))).jsonObject.getValue("url").jsonPrimitive.content

    /**
     * Plays the person at the server's computer: waits for the first pairing request and answers it. Returns what it
     * saw (the device name), once the answer is given.
     */
    fun answerNextPairing(allow: Boolean): java.util.concurrent.Future<String> =
        java.util.concurrent.Executors.newSingleThreadExecutor().submit<String> {
            val me = api()
            val end = System.currentTimeMillis() + 20_000
            while (System.currentTimeMillis() < end) {
                val list = json.parseToJsonElement(me.call("GET", "/api/pair-requests")).jsonObject.getValue("requests") as kotlinx.serialization.json.JsonArray
                val first = list.firstOrNull()?.jsonObject
                if (first != null) {
                    val body = buildJsonObject { put("request", first.getValue("id").jsonPrimitive.content); put("allow", allow) }.toString().toByteArray()
                    me.call("POST", "/api/pair-requests/answer", body, "application/json")
                    return@submit first.getValue("name").jsonPrimitive.content
                }
                Thread.sleep(100)
            }
            error("no pairing request came")
        }
}

private fun eventually(what: String, seconds: Int = 20, check: () -> Boolean) {
    val end = System.currentTimeMillis() + seconds * 1000
    while (System.currentTimeMillis() < end) { if (check()) return; Thread.sleep(200) }
    error("never happened: $what")
}

/** Reads the device's stream until an item passes, and returns it. Without the server's voice, so nothing waits on a speech worker. */
private fun ServerApi.awaitItem(from: Long, audio: Boolean = false, seconds: Int = 25, want: (StreamItem) -> Boolean): StreamItem {
    var after = from
    val end = System.currentTimeMillis() + seconds * 1000
    val seen = ArrayList<String>()
    while (System.currentTimeMillis() < end) {
        val r = stream(after, waitSeconds = 3, audio = audio)
        r.items.firstOrNull(want)?.let { return it }
        seen += r.items.map { "${it.kind} ${it.address} ${it.text}" }
        after = r.last
    }
    error("the stream never carried it; it carried: $seen")
}

class ServerBedTests {
    private fun session(api: ServerApi, name: String): Session =
        api.sessions().sessions.firstOrNull { it.name == name } ?: error("no session called $name")

    @Test fun aPairingLinkIsTradedForTheKeyOnce() {
        val link = ServerBed.pairingLink()
        assertTrue(Pairing.isLink(link), link)
        val person = ServerBed.answerNextPairing(allow = true)
        var waited = false
        val got = Pairing.pair(link) { waited = true }
        assertTrue(waited, "the screen is told it waits")
        assertEquals("Android phone", person.get())
        assertEquals(ServerBed.server, got.server)
        assertTrue(got.key.isNotEmpty() && got.key != ServerBed.paired.key, "the device gets a key of its own, not the shared one")
        assertEquals(ServerBed.paired.caPem.trim(), got.caPem.trim())
        // What pairing gave is enough to call the server.
        assertTrue(ServerApi(got, "paired-device", "Paired").sessions().sessions.isNotEmpty())
        val again = assertFailsWith<ServerError.Said> { Pairing.pair(link) }
        assertEquals("That code has expired or was used. Show a new one.", again.message)
        assertFailsWith<ServerError.Said> { Pairing.pair("https://example.invalid/") }
    }

    @Test fun aPairingTheMacRefusesIsToldInWords() {
        val person = ServerBed.answerNextPairing(allow = false)
        val e = assertFailsWith<ServerError.Said> { Pairing.pair(ServerBed.pairingLink(), deviceName = "Handheld") }
        assertEquals("The pairing was refused on the Mac.", e.message)
        assertEquals("Handheld", person.get())
    }

    @Test fun aPairingRequestThatIsGoneIsToldAsExpired() {
        val e = assertFailsWith<ServerError.Said> {
            ServerBed.api().call("POST", "/api/pair/wait", """{"request":"no-such-request"}""".toByteArray(), "application/json")
        }
        assertEquals("That pairing request has expired. Scan a new code.", e.message)
    }

    @Test fun aWrongKeyAndAnotherAuthorityAreToldApart() {
        val p = ServerBed.paired
        val bad = assertFailsWith<ServerError.BadKey> { ServerApi(Paired(p.server, "not-the-key", p.caPem), "x", "X").sessions() }
        assertEquals("This device is not paired with this Mac (or was removed). Pair it again.", bad.message)
        // An authority that did not sign the server's certificate: any other certificate will do.
        val other = OTHER_CA
        assertFailsWith<ServerError.Certificate> { ServerApi(Paired(p.server, p.key, other), "x", "X").sessions() }
        assertFailsWith<ServerError.Unreachable> { ServerApi(Paired("https://127.0.0.1:9", p.key, p.caPem), "x", "X").sessions() }
    }

    @Test fun sessionsAreListedAndAThreadsRecordIsRead() {
        val api = ServerBed.api()
        val list = api.sessions()
        assertTrue(list.sessions.map { it.name }.containsAll(listOf("api-refactor", "docs-review", "release-notes")), list.sessions.toString())
        assertEquals(api.deviceId, list.device)
        val s = session(api, "docs-review")
        assertEquals("docs-review", s.displayName)
        assertEquals("claude-code", s.app)
        val h = api.history(s.address)
        assertTrue(h.items.any { it.who == "agent" && it.text.startsWith("I read all twelve pages.") }, h.items.toString())
        assertFailsWith<ServerError.Said> { api.history("nosuchmachine/t1") }
    }

    @Test fun aTypedMessageIsAnsweredOnTheStreamAndReadHere() {
        val api = ServerBed.api()
        val s = session(api, "api-refactor")
        api.history(s.address)
        val from = api.stream(-1, waitSeconds = 0, audio = false).last
        val words = "typed by the test ${System.nanoTime() % 100000}"
        val sent = api.say(s.address, words, spoken = false)
        assertNull(sent.error)
        assertEquals(words, sent.heard)
        val item = api.awaitItem(from) { it.address == s.address && it.who == "agent" && words in it.text }
        assertEquals("progress", item.kind)
        assertTrue(item.play, "this device talked to the thread last, so it reads the reply")
        assertTrue(words in item.say)
        assertNull(item.audio, "no voice was asked for")
        // The person's own line is in the record, marked as from this device.
        val mine = api.history(s.address).items.last { it.who == "me" }
        assertEquals(words, mine.text)
        assertEquals(api.deviceId, mine.device)
        assertTrue(api.history(s.address).speaker.mine)
    }

    // That a line said after a device has left stays unheard is the server's own test ("a device that leaves").
    @Test fun leavingTellsTheServerAndEndsACallThatWaits() {
        val api = ServerBed.api()
        val at = api.stream(-1, 0).last
        val waited = java.util.concurrent.atomic.AtomicLong(-1)
        val began = System.nanoTime()
        val waiting = thread { try { api.stream(at, 25) } catch (e: ServerError) {}; waited.set((System.nanoTime() - began) / 1_000_000) }
        Thread.sleep(300)
        assertTrue(api.leave(), "the server knows the call")
        waiting.join(8_000)
        assertTrue(waited.get() in 0..5_000, "the waiting call ended after ${waited.get()} ms")
        assertFailsWith<ServerError.Unreachable> { api.sessions() }
        assertTrue(!api.leave(), "a second leaving does nothing")
    }

    @Test fun aPermissionRequestIsShownAndAnswered() {
        val api = ServerBed.api()
        val s = session(api, "release-notes")
        api.history(s.address)
        val from = api.stream(-1, waitSeconds = 0, audio = false).last
        assertNull(api.say(s.address, "ask permission", spoken = false).error)
        var screen = api.screen(s.address)
        eventually("the agent asks") { screen = api.screen(s.address); screen.blocked }
        val ask = assertNotNull(screen.ask)
        assertTrue(ask.permission && ask.can, ask.toString())
        assertTrue("Bash: ls" in ask.shown, ask.shown)
        assertEquals("blocked", session(api, "release-notes").status)
        // An Allow that names another request presses nothing.
        val wrong = api.answer(s.address, true, "approve Bash: rm -rf /")
        assertTrue(!wrong.answered && wrong.changed, wrong.toString())
        val right = api.answer(s.address, true, ask.what)
        assertTrue(right.answered, right.toString())
        api.awaitItem(from) { it.address == s.address && it.text == "allowed" }
    }

    @Test fun stoppingAnIdleAgentSaysSoAndThePinIsSetAndReleased() {
        val api = ServerBed.api()
        val s = session(api, "docs-review")
        val stop = api.stop(s.address)
        assertTrue(!stop.stopped && !stop.error.isNullOrBlank(), stop.toString())
        assertTrue(api.pin(true).mine)
        assertTrue(api.sessions().pin.mine)
        assertTrue(!api.pin(false).mine)
        assertNull(api.sessions().pin.device)
    }

    @Test fun speechIsDoneByTheServersWorker() {
        val api = ServerBed.api()
        val s = session(api, "docs-review")
        api.history(s.address)
        // A stand-in for the speech worker on the server's machine: it hears the same words in every clip and
        // answers a request for a voice with a short tone.
        val tone = Wav.encode(FloatArray(2205) { (0.3 * sin(it * 0.2)).toFloat() }, 22050)
        val working = java.util.concurrent.atomic.AtomicBoolean(true)
        val worker = thread(isDaemon = true) {
            val w = ServerBed.api("speech-worker")
            while (working.get()) {
                val job = try { json.parseToJsonElement(w.call("GET", "/api/speech/next?wait=1")).jsonObject["job"] as? kotlinx.serialization.json.JsonObject } catch (e: ServerError) { null } ?: continue
                val id = job.getValue("id").jsonPrimitive.content
                val done = buildJsonObject {
                    put("id", id)
                    if (job.getValue("kind").jsonPrimitive.content == "stt") put("text", "testing one two three") else put("audio", Base64.getEncoder().encodeToString(tone))
                }
                w.call("POST", "/api/speech/done", done.toString().toByteArray(), "application/json")
            }
        }
        try {
            val talk = Wav.encode(FloatArray(16000) { (0.4 * sin(it * 0.05)).toFloat() })
            // The server knows of the worker from its first request for work, a moment after it starts.
            var heard = api.hear(talk, s.address)
            eventually("the worker is known to the server", 10) { heard.error == null || run { heard = api.hear(talk, s.address); false } }
            assertEquals(Heard(heard = "testing one two three"), heard)
            val quiet = api.hear(Wav.encode(FloatArray(16000)), s.address)
            assertEquals("nearSilent", quiet.dropped)
            assertTrue(!quiet.error.isNullOrBlank())
            // The words as heard are sent as spoken, and the reply comes with the server's voice.
            val from = api.stream(-1, waitSeconds = 0).last
            assertNull(api.say(s.address, "testing one two three", spoken = true).error)
            val item = api.awaitItem(from, audio = true) { it.address == s.address && it.who == "agent" && "testing one two three" in it.text }
            assertTrue(item.play)
            val voice = assertNotNull(Wav.decode(Base64.getDecoder().decode(assertNotNull(item.audio))))
            assertEquals(22050, voice.rate)
            assertEquals(2205, voice.samples.size)
        } finally {
            working.set(false)
            worker.join(3000)
        }
    }

    @Test fun aClipSurvivesBeingWrittenAndRead() {
        val samples = FloatArray(100) { it / 200f - 0.25f }
        val back = assertNotNull(Wav.decode(Wav.encode(samples, 16000)))
        assertEquals(16000, back.rate)
        assertEquals(1, back.channels)
        assertEquals(100, back.samples.size)
        assertTrue(samples.indices.all { kotlin.math.abs(samples[it] - back.samples[it]) < 0.001f })
        assertNull(Wav.decode("not a wav file at all, only some text that is long enough".toByteArray()))
    }
}

/** A certificate made for this test and for nothing else (its key was thrown away): an authority the server's certificate is not from. */
private const val OTHER_CA = """-----BEGIN CERTIFICATE-----
MIICujCCAaICCQDo31uNYCIp3TANBgkqhkiG9w0BAQsFADAfMR0wGwYDVQQDDBRz
b21lIG90aGVyIGF1dGhvcml0eTAeFw0yNjEyMDIyMzUyNDZaFw0zNjExMjkyMzUy
NDZaMB8xHTAbBgNVBAMMFHNvbWUgb3RoZXIgYXV0aG9yaXR5MIIBIjANBgkqhkiG
9w0BAQEFAAOCAQ8AMIIBCgKCAQEA8Zf+q0z+EPFnldAuWEIqV4/aoHgkvoGPj5FG
BDUuCRhNus1Jx4mlQQ3492j6PbD7Uasc4BMOmqZtXRwj7gjl3HjDF+EmQchWzU+5
IgEwjpYv+2H3jug1n6gw0ZJjdgQJ43r/MrtNuPU1TQN2v8uVzFZ/q29CS7iSHMPD
m2bkxiJWkbIcejtNB6qrliAfDwU5jFWRcSHQqKW73N6im2YEN6q+V141lhbi+rAF
DvEyAF5CDa0XWuIEiGRtJDxlRZyvBO3tM9kjuWdd7DiNkbgHNNxZnFV+q+h5xf3p
OCsxz+NbiAdXpjM2kqdyJ8NzTiJZkLQ/LjqU4gFWeiM5+xMJQQIDAQABMA0GCSqG
SIb3DQEBCwUAA4IBAQBZrUounMWT8MExfl/Oq5vss0xOtp0uai4CzK5g8R1JLtsm
iGH5o2QvofpT22rP/kDsLIzaAom4yUZM499bxuzb9Al4mu4DWKeNAObz95kpi+lN
nFEV7N0S9fZgMFYyHqptxPMyMCjF8qtKcHmf2a3zGC+s/0cuvRqvjJ8vR2QJpkg8
Oib9ZwfFSXG8uZmDQNWIKsxNaYSgja38X0knGkC7lGjMvhEBvunX/JGTCZ50nrTF
bw14hir7K9We10xK1auE7xGz4klfRNgtBi96xszHt9Y2RPNwR3fYdbTOIC/+bAyX
i7ezCbKoE39JrajrZXCoxTZJjMZh/BZtIdUDQIBP
-----END CERTIFICATE-----
"""
