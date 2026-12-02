// Calls to herdr-core, against a command that is played by the test: no machine and no SSH.
package herdrvoice.core

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.take
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** A command on a machine, played by the test: `answer` gives the lines it prints for each request it reads. */
internal class FakeProcess(private val answer: FakeProcess.(JsonObject) -> List<String> = { emptyList() }) : RemoteProcess {
    val out = Channel<String>(Channel.UNLIMITED)
    override val lines get() = out
    val written = mutableListOf<JsonObject>()
    var failWrites = false
    var closed = false
    override var stderrText = ""
    override var exitStatus: Int? = null

    override suspend fun write(text: String) {
        if (failWrites) throw java.io.IOException("broken pipe")
        assertTrue(text.endsWith("\n") && text.count { it == '\n' } == 1, "one request is one line")
        val request = Json.parseToJsonElement(text).jsonObject
        written += request
        for (line in answer(request)) out.trySend(line)
    }
    override suspend fun close() { closed = true; out.close() }

    fun result(request: JsonObject, json: String) = """{"jsonrpc":"2.0","id":${request["id"]},"result":$json}"""
    fun error(request: JsonObject, kind: String, message: String) =
        """{"jsonrpc":"2.0","id":${request["id"]},"error":{"code":-32000,"message":${JsonPrimitive(message)},"data":{"kind":"$kind"}}}"""
}

internal class FakeConnection(private val make: (Int) -> FakeProcess) : RemoteConnection {
    val commands = mutableListOf<String>()
    val processes = mutableListOf<FakeProcess>()
    var closed = false
    override suspend fun exec(command: String): RemoteProcess { commands += command; return make(processes.size).also { processes += it } }
    override suspend fun close() { closed = true }
    override val isActive get() = !closed
}

private const val HELLO = """{"generation":1,"version":"0.9.2","core":{"id":"core-1","name":"studio"},"methods":["doc.set","terminal.list"],"features":["events"],"new_field":1}"""

@OptIn(ExperimentalCoroutinesApi::class)
class RpcTests {
    private fun TestScope.client(p: FakeProcess) = JsonRpcClient(p, backgroundScope).also { it.start() }

    @Test fun aCallIsOneLineAndReturnsItsResult() = runTest {
        val p = FakeProcess { listOf(result(it, """{"ok":true}""")) }
        val c = client(p)
        assertEquals(Json.parseToJsonElement("""{"ok":true}"""), c.call("terminal.get", mapOf("terminal" to JsonPrimitive("t7"))))
        assertEquals(Json.parseToJsonElement("""{"jsonrpc":"2.0","id":1,"method":"terminal.get","params":{"terminal":"t7"}}"""), p.written.single())
        c.call("hello")
        assertEquals(JsonPrimitive(2), p.written[1]["id"])
        assertEquals(JsonObject(emptyMap()), p.written[1]["params"])
    }

    @Test fun overlappingCallsAreMatchedByIdWhateverTheOrderOfTheReplies() = runTest {
        val p = FakeProcess()
        val c = client(p)
        val a = async { c.call("a") }
        val b = async { c.call("b") }
        runCurrent()
        assertEquals(listOf("a", "b"), p.written.map { it["method"].string })
        p.out.send(p.result(p.written[1], "\"for b\""))
        p.out.send("not json at all")
        p.out.send("""{"jsonrpc":"2.0","id":99,"result":"for nobody"}""")
        p.out.send(p.result(p.written[0], "\"for a\""))
        assertEquals("for a", a.await().string)
        assertEquals("for b", b.await().string)
    }

    @Test fun anErrorCarriesItsKindAndReadsAsASentence() = runTest {
        val c = client(FakeProcess { listOf(if (it["method"].string == "bare") """{"id":${it["id"]},"error":{}}""" else error(it, "conflict", "the note changed")) })
        val e = assertFailsWith<RpcError> { c.call("doc.set") }
        assertEquals("conflict", e.kind)
        assertEquals(-32000, e.code)
        assertEquals("herdr-core said: the note changed.", e.message)
        val bare = assertFailsWith<RpcError> { c.call("bare") }
        assertEquals("error", bare.kind)
        assertEquals("herdr-core said: error.", bare.message)
        assertEquals("herdr-core could not do that.", RpcError(0, "x", "  ").message)
    }

    @Test fun whatHerdrCoreSendsUnaskedArrivesAsNotifications() = runTest {
        val p = FakeProcess()
        val c = client(p)
        p.out.send("""{"jsonrpc":"2.0","method":"event","params":{"type":"heartbeat"}}""")
        assertEquals(RpcNotification("event", Json.parseToJsonElement("""{"type":"heartbeat"}""")), c.notifications.receive())
    }

    @Test fun whenTheChannelEndsWaitingCallsFailAndLaterOnesAreRefused() = runTest {
        val p = FakeProcess()
        val c = client(p)
        val waiting = async { runCatching { c.call("terminal.list") } }
        runCurrent()
        p.out.close()
        assertTrue(waiting.await().exceptionOrNull() is LinkError.Closed)
        assertFailsWith<LinkError.Closed> { c.call("hello") }
        assertTrue(c.notifications.receiveCatching().isClosed)
    }

    @Test fun aCallThatGetsNoAnswerTimesOut() = runTest {
        val c = client(FakeProcess())
        val e = assertFailsWith<LinkError.TimedOut> { c.call("terminal.send", timeoutMs = 5_000) }
        assertEquals("Timed out: terminal.send took too long.", e.message)
        assertEquals(5_000, testScheduler.currentTime)
    }

    @Test fun aRequestThatCannotBeWrittenFailsTheCall() = runTest {
        val c = client(FakeProcess().also { it.failWrites = true })
        assertFailsWith<LinkError.Closed> { c.call("hello") }
    }

    @Test fun closingClosesTheCommand() = runTest {
        val p = FakeProcess()
        val c = client(p)
        c.close()
        assertTrue(p.closed)
        assertFailsWith<LinkError.Closed> { c.call("hello") }
    }
}

class HerdrEventTests {
    private fun event(json: String) = HerdrEvent.from(RpcNotification("event", Json.parseToJsonElement(json)))

    @Test fun eachKindOfEvent() {
        assertEquals(HerdrEvent.Doc("herdr-voice", 12), event("""{"type":"doc","data":{"name":"herdr-voice","version":12}}"""))
        assertEquals(HerdrEvent.Status("t7", TerminalStatus("blocked", app = "claude-code", kind = "permission", msg = "approve Bash: ls")),
            event("""{"type":"status","terminal":"t7","data":{"status":{"state":"blocked","app":"claude-code","kind":"permission","msg":"approve Bash: ls","later":true}}}"""))
        assertEquals(HerdrEvent.Status("t7", null), event("""{"type":"status","terminal":"t7","data":{"status":null}}"""))
        assertEquals(HerdrEvent.Turn("t7", "done", 4), event("""{"type":"turn","terminal":"t7","data":{"state":"done","turn":4}}"""))
        assertEquals(HerdrEvent.Missed, event("""{"type":"missed"}"""))
        assertEquals(HerdrEvent.Heartbeat, event("""{"type":"heartbeat"}"""))
        assertEquals(HerdrEvent.TerminalEvent("t9", "created", Json.parseToJsonElement("""{"x":1}""")), event("""{"type":"created","terminal":"t9","data":{"x":1}}"""))
    }

    @Test fun whatIsNotAnEventIsLeftOut() {
        assertNull(event("""{"type":"status","data":{}}"""))
        assertNull(event("""{"type":"doc","data":{}}"""))
        assertNull(event("""{"type":"created"}"""))
        assertNull(event("""{}"""))
        assertNull(HerdrEvent.from(RpcNotification("log", Json.parseToJsonElement("""{"type":"heartbeat"}"""))))
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class HerdrApiTests {
    private fun TestScope.api(p: FakeProcess) = HerdrApi(JsonRpcClient(p, backgroundScope).also { it.start() })
    private fun b64(s: String) = Base64.getEncoder().encodeToString(s.toByteArray())

    @Test fun terminalsAreReadWithTheFieldsTheAppUses() = runTest {
        val p = FakeProcess {
            listOf(result(it, """{"terminals":[
                {"address":"t7","name":null,"state":"live","cwd":"/home/u/proj","title":"claude","status":{"state":"working","app":"claude-code"},
                 "status_ms":1790000000000,"turn":3,"created_ms":1789999999000,"labels":{"a":"b"},"argv":["claude"],"reported":true,
                 "foreground":{"name":"node","argv":["node","x"]},"something_new":{"deep":[1,2]}},
                {"address":"studio/t2","state":"live","status":{"state":"idle"}},
                {"address":"t8","state":"finished","exit_code":1,"reason":"exited"}]}""".replace("\n", " ")))
        }
        val api = api(p)
        val (a, far, done) = api.terminals(all = true)
        assertEquals(Json.parseToJsonElement("""{"all":true}"""), p.written.single()["params"])
        assertEquals(1_790_000_000_000, a.statusMs)
        assertEquals(1_789_999_999_000, a.createdMs)
        assertEquals("claude-code", a.app)
        assertEquals(listOf("node", "x"), a.foreground?.argv)
        assertTrue(a.isAgent)
        assertEquals("proj", a.displayName)
        assertFalse(far.isOnThisMachine)
        assertFalse(far.isAgent)
        assertFalse(done.isLive)
        assertEquals(1, done.exitCode)
        api.terminals()
        assertEquals(JsonObject(emptyMap()), p.written[1]["params"])
    }

    @Test fun anAnswerOfTheWrongShapeIsRefusedNotGuessedAt() = runTest {
        val api = api(FakeProcess { listOf(result(it, """{"terminals":[{"state":"live"}]}""")) })
        val e = assertFailsWith<LinkError.BadReply> { api.terminals() }
        assertEquals("herdr-core gave an answer to terminal.list that this app does not understand.", e.message)
    }

    @Test fun sendAndRunSayOnlyWhatIsAsked() = runTest {
        val p = FakeProcess { listOf(result(it, if (it["method"].string == "terminal.run") """{"address":"t9","state":"live"}""" else """{"turn":5,"started":true}""")) }
        val api = api(p)
        assertEquals(SendResult(5, true), api.send("t7", "hello"))
        assertEquals(Json.parseToJsonElement("""{"terminal":"t7","text":"hello"}"""), p.written[0]["params"])
        api.send("t7", "x", wait = true, force = true)
        assertEquals(Json.parseToJsonElement("""{"terminal":"t7","text":"x","wait":true,"force":true}"""), p.written[1]["params"])
        assertEquals("t9", api.run(listOf("claude", "--x"), cwd = "/w", name = null, labels = mapOf("k" to "v"), keep = true).address)
        assertEquals(Json.parseToJsonElement("""{"argv":["claude","--x"],"no_parent":true,"outlive_parent":true,"no_notify":true,"cwd":"/w","labels":{"k":"v"},"keep":true}"""),
            p.written[2]["params"])
    }

    @Test fun aCommandOnTheMachineComesBackAsBytes() = runTest {
        val p = FakeProcess { listOf(result(it, """{"code":0,"stdout":"${b64("/home/u\n")}","stderr":"","timed_out":false}""")) }
        val api = api(p)
        val r = api.exec(argv = listOf("sh", "-c", "pwd"), input = "in".toByteArray(), on = "studio")
        assertTrue(r.ok)
        assertEquals("/home/u\n", r.text)
        assertEquals("", r.errorText)
        assertFalse(r.truncated)
        // The time allowed is a whole number of seconds, written as one.
        assertEquals(Json.parseToJsonElement("""{"timeout":60,"argv":["sh","-c","pwd"],"input":"${b64("in")}","on":"studio"}"""), p.written.single()["params"])
        assertTrue(p.written.single().toString().contains("\"timeout\":60,"))
    }

    @Test fun aCommandThatFailedOrRanOutOfTimeIsNotOk() = runTest {
        val api = api(FakeProcess { listOf(result(it, if (it["params"]["line"].string == "slow") """{"code":0,"timed_out":true}""" else """{"code":2,"stderr":"${b64("no")}"}""")) })
        assertFalse(api.exec(line = "slow").ok)
        val failed = api.exec(line = "false")
        assertFalse(failed.ok)
        assertEquals("no", failed.errorText)
    }

    @Test fun aFileThatIsNotThereReadsAsNothing() = runTest {
        val api = api(FakeProcess {
            listOf(when (it["params"]["path"].string) {
                "/a" -> result(it, """{"text":"hello"}""")
                "/gone" -> error(it, "not_found", "no such file")
                else -> error(it, "denied", "not allowed")
            })
        })
        assertEquals("hello", api.fileRead("/a"))
        assertNull(api.fileRead("/gone"))
        assertEquals("denied", assertFailsWith<RpcError> { api.fileRead("/etc/x") }.kind)
    }

    @Test fun aNoteIsReadWithItsVersionAndWrittenAgainstIt() = runTest {
        val p = FakeProcess { listOf(result(it, if (it["method"].string == "doc.get") """{"value":{"v":1},"version":7}""" else """{"version":8}""")) }
        val api = api(p)
        val doc = api.docGet(Note.NAME)
        assertEquals(DocValue(Json.parseToJsonElement("""{"v":1}"""), 7), doc)
        assertEquals(8, api.docSet(Note.NAME, Note.setPin(Note.from(doc.value), Pin("duo", 5)), doc.version))
        assertEquals(Json.parseToJsonElement("""{"name":"herdr-voice","value":{"v":1,"pin":{"device":"duo","at":5}},"version":7}"""), p.written[1]["params"])
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class MachineLinkTests {
    private fun answering() = FakeProcess {
        when (it["method"].string) {
            "hello" -> listOf(result(it, HELLO))
            "events.subscribe" -> listOf(result(it, """{"terminals":[{"address":"t1","state":"live"}]}"""),
                """{"jsonrpc":"2.0","method":"event","params":{"type":"turn","terminal":"t1","data":{"state":"done","turn":2}}}""",
                """{"jsonrpc":"2.0","method":"other","params":{}}""",
                """{"jsonrpc":"2.0","method":"event","params":{"type":"doc","data":{"name":"herdr-voice","version":3}}}""")
            else -> listOf(error(it, "unknown", "no such method"))
        }
    }

    @Test fun saysHelloThenFollowsEventsOnASecondChannel() = runTest {
        val conn = FakeConnection { answering() }
        val link = MachineLink.open(conn, backgroundScope)
        assertEquals("core-1", link.coreId)
        assertEquals(1, link.hello.generation)
        assertTrue("doc.set" in link.hello.methods)
        assertEquals(listOf(MachineLink.DEFAULT_HC_COMMAND), conn.commands)
        assertEquals("""sh -c 'PATH="${'$'}PATH:${'$'}HOME/.local/bin"; exec hc connect'""", MachineLink.DEFAULT_HC_COMMAND)
        val (terminals, events) = link.subscribe()
        assertEquals(listOf("t1"), terminals.map { it.address })
        assertEquals(2, conn.processes.size)
        assertEquals(listOf("hello", "events.subscribe"), conn.processes[1].written.map { it["method"].string })
        assertEquals(listOf(HerdrEvent.Turn("t1", "done", 2), HerdrEvent.Doc("herdr-voice", 3)), events.take(2).toList())
        link.close()
        assertTrue(conn.closed)
        assertTrue(conn.processes.all { it.closed })
    }

    @Test fun aMachineWithoutHerdrCoreIsSaidSo() = runTest {
        val conn = FakeConnection {
            FakeProcess { stderrText = "sh: 1: exec: hc: not found\n"; exitStatus = 127; out.close(); emptyList() }
        }
        val e = assertFailsWith<LinkError.HerdrNotFound> { MachineLink.open(conn, backgroundScope) }
        assertEquals("The program hc of herdr-core was not found on that machine. sh: 1: exec: hc: not found.", e.message)
        assertTrue(conn.closed)
    }

    @Test fun anotherFailureToSayHelloIsPassedOnAndTheConnectionClosed() = runTest {
        val conn = FakeConnection { FakeProcess() }
        assertFailsWith<LinkError.TimedOut> { MachineLink.open(conn, backgroundScope, timeoutMs = 2_000) }
        assertTrue(conn.closed)
        assertTrue(conn.processes.single().closed)
    }
}
