// One machine's threads and messages against the test bed: a real herdr-core, the host's own `say` and `hear`,
// and the bed's fake agent, which answers through the speak command as a real agent would. The cases follow
// the Swift tests that use the same bed (BedTests).
package herdrvoice.ssh

import herdrvoice.core.InstalledFile
import herdrvoice.core.MachineLink
import herdrvoice.core.Note
import herdrvoice.core.Pin
import herdrvoice.core.PinSync
import herdrvoice.core.Retention
import herdrvoice.core.SpeakingRules
import herdrvoice.core.VoiceHostError
import herdrvoice.core.VoiceMachine
import herdrvoice.core.Who
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.io.File
import java.util.UUID
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.test.fail

class MachineBedTests {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val links = mutableListOf<MachineLink>()
    private val agents = mutableListOf<Pair<MachineLink, String>>()
    private val repo = File(System.getProperty("herdrvoice.repo") ?: error("herdrvoice.repo is not set"))
    private fun bed(body: suspend () -> Unit) = runBlocking { withTimeout(120_000) { body() } }
    private fun tag() = UUID.randomUUID().toString().take(6)

    /** What the app installs on a machine, from the one copy of each file in the repository. */
    private fun files(): List<InstalledFile> =
        listOf(InstalledFile("say", File(repo, "host/say").readBytes(), "700"), InstalledFile("hear", File(repo, "host/hear").readBytes(), "700"),
            InstalledFile("instruction", File(repo, "host/instruction").readBytes(), "600")) +
            File(repo, "programs").listFiles()!!.filter { it.isFile && it.name != "README.md" && !it.name.startsWith(".") }.sortedBy { it.name }
                .map { InstalledFile("programs/${it.name}", it.readBytes(), "600") }

    /** Connects and makes sure the app's files are installed on the test machine. */
    private suspend fun ready(): Pair<MachineLink, VoiceMachine> {
        val link = connectToMachine(Bed.endpoint, Bed.key, listOf(Bed.hostKey), scope).also { links += it }
        val vm = VoiceMachine(link, "test-duo", "Test Duo")
        vm.host.install(files())
        return link to vm
    }

    private suspend fun eventually(what: String, timeoutMs: Long = 15_000, cond: suspend () -> Boolean) {
        val end = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < end) {
            if (cond()) return
            delay(100)
        }
        fail("timed out waiting for: $what")
    }

    /** Starts the fake agent in a terminal of the isolated core. */
    private suspend fun startAgent(link: MachineLink, label: String): String {
        val env = mapOf("FAKE_AGENT_LOG" to "${Bed.home}/fa-$label-${tag()}.log", "HOME" to Bed.home, "PATH" to "/usr/bin:/bin:/usr/sbin:/sbin", "TERM" to "xterm-256color")
        val r = link.api.rpc.call("terminal.run", mapOf(
            "argv" to JsonArray(listOf(JsonPrimitive(File(System.getProperty("herdrvoice.testbed"), "fake-agent.sh").path))),
            "name" to JsonPrimitive("fa-$label-${tag()}"), "env" to JsonObject(env.mapValues { JsonPrimitive(it.value) }), "no_parent" to JsonPrimitive(true),
        ))
        val id = r.jsonObject["address"]!!.jsonPrimitive.content
        agents += link to id
        eventually("agent $id reports idle") { link.api.terminal(id).status?.state == "idle" }
        return id
    }

    @AfterTest fun closeEverything() {
        runBlocking {
            for ((link, id) in agents) { runCatching { link.api.kill(id) }; runCatching { link.api.remove(id) } }
            for (l in links) l.close()
        }
        scope.cancel()
    }

    @Test fun theAppsFilesAreInstalledAndASecondInstallWritesNothing() = bed {
        val (link, vm) = ready()
        assertEquals("${Bed.home}/.local/share/herdr-voice", vm.host.dataDir())
        val differing = files().filter { link.api.fileRead(vm.host.dataDir() + "/" + it.path) != String(it.data, Charsets.UTF_8) }.map { f ->
            val there = link.api.fileRead(vm.host.dataDir() + "/" + f.path)
            "${f.path}: ${there?.length} characters there, ${String(f.data, Charsets.UTF_8).length} here, config ${link.api.fileRead(vm.host.dataDir() + "/config")}"
        }
        assertEquals(emptyList(), differing)
        assertFalse(vm.host.install(files()), "nothing differs the second time")
        assertEquals(Retention(), vm.host.readConfig())
        val modes = link.api.exec(argv = listOf("sh", "-c", "cd \"\$1\" && stat -f '%Lp %N' say hear instruction config programs/claude-code", "sh", vm.host.dataDir()))
        assertEquals("700 say\n700 hear\n600 instruction\n600 config\n600 programs/claude-code\n", modes.text)
        assertTrue(vm.host.install(files(), Retention(keep = 20, days = 3), yes = "Victor Delta"), "a new setting is written")
        assertEquals(Retention(20, 3), vm.host.readConfig())
        assertEquals("KEEP=20\nDAYS=3\nYES=Victor Delta\n", link.api.fileRead(vm.host.dataDir() + "/config"))
        vm.host.install(files())
    }

    @Test fun readsARecordFromAGivenLine() = bed {
        val (link, vm) = ready()
        val say = vm.host.sayPath()
        val tid = "trec" + tag()
        for (w in listOf("one", "two", "three", "four")) assertTrue(link.api.exec(argv = listOf(say, "--terminal", tid, w)).ok)
        link.api.exec(argv = listOf(say, "--me", "--terminal", tid, "--device", "phone-9", "mine\tcrooked"))
        val all = vm.readRecord(tid)
        assertEquals(listOf(1L, 2L, 3L, 4L, 5L), all.map { it.seq })
        assertEquals(listOf("one", "two", "three", "four", "mine crooked"), all.map { it.words })
        assertEquals(Who.Me, all.last().who)
        assertEquals("phone-9", all.last().device)
        assertEquals(listOf("three", "four", "mine crooked"), vm.readRecord(tid, after = 2).map { it.words })
        assertEquals(emptyList(), vm.readRecord(tid, after = 5))
        assertEquals(emptyList(), vm.readRecord("tnever-written"))
        assertFailsWith<VoiceHostError.BadTerminalId> { vm.readRecord("../etc") }
        assertTrue(tid in vm.host.recordThreads())
        vm.notes.update { Note.markFrom(Note.markHeard(it, tid, 2), tid, "test-duo", 1) }
        assertNotNull(Note.marks(vm.notes.read().first, tid))
        vm.deleteThread(tid)
        assertEquals(emptyList(), vm.readRecord(tid))
        assertFalse(tid in vm.host.recordThreads())
        assertNull(Note.marks(vm.notes.read().first, tid), "its marks go with it")
    }

    @Test fun aSpokenMessageReachesTheAgentAndItsAnswerIsInTheRecord() = bed {
        val (link, vm) = ready()
        val id = startAgent(link, "talk")
        val thread = vm.threads().first { it.terminal == id }
        assertEquals("claude-code", thread.app)
        assertEquals("idle", thread.state)

        val sent = vm.deliver(id, "hello there from the duo", typed = false)
        assertTrue(sent.reply.sent, "hear said: ${sent.reply}")
        assertTrue(sent.reply.carriedInstruction, "a thread's first message carries the standing instruction")
        assertEquals("idle", sent.status)
        eventually("the agent's answer") { vm.readRecord(id).any { it.who == Who.Agent && "hello there from the duo" in it.words } }

        val record = vm.readRecord(id)
        val mine = record.first { it.who == Who.Me }
        assertEquals("test-duo", mine.device)
        assertEquals("hello there from the duo", mine.words)
        val marks = Note.marks(vm.notes.read().first, id)
        assertEquals("test-duo", marks?.from, "the thread follows the device that spoke to it last")
        // The answer came after the person's message, so it is the one line not yet heard.
        assertEquals(1, SpeakingRules.unheardLines(record, marks?.heard).size)
        val answer = record.last { it.who == Who.Agent }
        vm.markHeard(id, answer.seq)
        assertEquals(answer.seq, Note.marks(vm.notes.read().first, id)?.heard)
        assertEquals(0, SpeakingRules.unheardLines(vm.readRecord(id), answer.seq).size)

        // A second message, typed this time, has no instruction in front and is marked as typed.
        val second = vm.deliver(id, "and again", typed = true)
        assertTrue(second.reply.sent)
        assertFalse(second.reply.carriedInstruction)
        eventually("the second answer") { vm.readRecord(id, after = answer.seq).any { it.who == Who.Agent && "and again" in it.words } }
        val log = link.api.exec(argv = listOf("sh", "-c", "cat \"\$1\"/fa-talk-*.log", "sh", Bed.home)).text
        assertTrue("[voice; typed] and again" in log, log)
    }

    @Test fun aPermissionRequestIsShownAndAnswered() = bed {
        val (link, vm) = ready()
        val id = startAgent(link, "ask")
        vm.deliver(id, "ask permission", typed = true)
        eventually("the request") { vm.threads().firstOrNull { it.terminal == id }?.permission != null }
        val request = vm.threads().first { it.terminal == id }.permission!!
        assertEquals("Bash: ls", request.what)
        assertEquals("blocked", vm.threads().first { it.terminal == id }.state)
        // Allowing a request other than the one on screen presses nothing.
        val changed = vm.answerPermission(id, allow = true, shown = "approve Bash: rm -rf /")
        assertEquals("changed", changed.status)
        assertNotNull(changed.refusal)
        assertNotNull(vm.threads().first { it.terminal == id }.permission, "still waiting")
        val allowed = vm.answerPermission(id, allow = true, shown = request.request)
        assertNull(allowed.refusal, "hear said: $allowed")
        eventually("the agent goes on") { vm.readRecord(id).any { it.who == Who.Agent && it.words == "allowed" } }
    }

    @Test fun stoppingAnAgentThatIsNotWorkingSaysSo() = bed {
        val (link, vm) = ready()
        val id = startAgent(link, "stop")
        val reply = vm.stop(id)
        assertEquals("not-stopped", reply.status)
        assertNotNull(reply.refusal)
    }

    @Test fun thePinIsKeptInTheNote() = bed {
        val (_, vm) = ready()
        val at = System.currentTimeMillis()
        vm.setPin(Pin("test-duo", at))
        assertEquals(Pin("test-duo", at), vm.pin())
        assertEquals(Pin("test-duo", at), PinSync.reconcile(listOf(vm)))
        vm.heartbeat(at)
        assertEquals("Test Duo", Note.devices(vm.notes.read().first)["test-duo"]?.name)
        PinSync.set(Pin(null, at + 1), listOf(vm))
        assertEquals(Pin(null, at + 1), vm.pin())
    }
}
