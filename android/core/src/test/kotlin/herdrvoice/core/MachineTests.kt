// One machine's threads and messages, against a herdr-core played by the test. The same code is run against
// a real herdr-core and the fake agent by the tests of `:ssh`.
package herdrvoice.core

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertTrue

class InputBoxTests {
    private val rule = "─".repeat(30)

    @Test fun readsTheBoxBetweenTheLastTwoRules() {
        assertEquals(InputBox.Empty, InputBox.read("output\n$rule\n❯ \n$rule\n  ? for shortcuts"))
        assertEquals(InputBox.Text("fix the test", false), InputBox.read("$rule\nold\n$rule\n> fix the test\n$rule"))
        val own = InputBox.read("out\n$rule\n❯ [voice] first part that\n  wraps onto a second line\n$rule\nfooter")
        assertEquals(InputBox.Text("[voice] first part that wraps onto a second line", true), own)
        assertEquals("[voice] first part that wraps onto a second line", own.ownText)
        assertNull(InputBox.read("$rule\n> typed by hand\n$rule").ownText)
    }

    @Test fun aScreenWithoutABoxHasNone() {
        assertEquals(InputBox.NoBox, InputBox.read(""))
        assertEquals(InputBox.NoBox, InputBox.read("just text\n$rule\nmore"))
        assertEquals(InputBox.NoBox, InputBox.read("$rule\nDo you trust this folder?\n$rule"))
        assertEquals(InputBox.NoBox, InputBox.read("--------\n> x\n--------"))
        assertEquals(InputBox.NoBox, InputBox.read("$rule\n$rule"))
    }

    @Test fun countsTheMessagesJoinedIntoOne() {
        assertEquals(0, InputBox.messageCount("typed by hand [voice] x"))
        assertEquals(1, InputBox.messageCount("[voice] one, and a mention of [voice] with a space before"))
        assertEquals(2, InputBox.messageCount("[voice] one[voice; typed] two"))
        assertEquals(3, InputBox.messageCount("[voice] a[voice] b[voice; interrupted after: \"x\"] c"))
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class MachineTests {
    private fun b64(s: String) = Base64.getEncoder().encodeToString(s.toByteArray())
    private fun TestScope.machine(p: FakeProcess) = VoiceMachine(HerdrApi(JsonRpcClient(p, backgroundScope).also { it.start() }), "core-1", "duo-1", "Duo")
    private val JsonObject.argv get() = this["params"]["argv"]?.jsonArray?.map { it.string!! } ?: emptyList()

    @Test fun aNoteChangeIsTriedAgainWhenAnotherDeviceWroteFirst() = runTest {
        var version = 4L
        var sets = 0
        val p = FakeProcess {
            when (it["method"].string) {
                "doc.get" -> listOf(result(it, """{"value":{"v":1,"threads":{"t1":{"heard":2}}},"version":$version}"""))
                "doc.set" -> { sets++; if (sets < 3) { version++; listOf(error(it, "conflict", "the note changed")) } else listOf(result(it, """{"version":${version + 1}}""")) }
                else -> listOf(error(it, "unknown", "no"))
            }
        }
        val store = machine(p).notes
        val written = store.update { Note.markHeard(it, "t1", 9) }
        assertEquals(9L, Note.marks(written, "t1")?.heard)
        assertEquals(3, sets)
        assertEquals(listOf(4L, 5L, 6L), p.written.filter { it["method"].string == "doc.set" }.map { it["params"]["version"].long })
        // A change that changes nothing writes nothing.
        store.update { Note.markHeard(it, "t1", 1) }
        assertEquals(3, sets)
        // Another kind of error is passed on at once.
        val denied = NoteStore(HerdrApi(JsonRpcClient(FakeProcess {
            listOf(if (it["method"].string == "doc.get") result(it, """{"value":null,"version":0}""") else error(it, "denied", "no"))
        }, backgroundScope).also { it.start() }))
        assertEquals("denied", assertFailsWith<RpcError> { denied.update { Note.setPin(it, Pin("d", 1)) } }.kind)
    }

    /** A machine whose `hear` prints `out`, writes `err` and exits with `code`. */
    private fun hearing(code: Int, out: String, err: String = "", timedOut: Boolean = false) = FakeProcess {
        val argv = it["params"]["argv"]?.jsonArray?.map { a -> a.string!! }
        listOf(when {
            it["params"]["line"].string != null -> result(it, """{"code":0,"stdout":"${Base64.getEncoder().encodeToString("/home/u/.local/share/herdr-voice".toByteArray())}"}""")
            argv?.first()?.endsWith("/hear") == true ->
                result(it, """{"code":$code,"stdout":"${Base64.getEncoder().encodeToString(out.toByteArray())}","stderr":"${Base64.getEncoder().encodeToString(err.toByteArray())}","timed_out":$timedOut}""")
            else -> error(it, "unknown", "no")
        })
    }

    @Test fun hearIsRunByItsArgumentsWithTheWordsOnStandardInput() = runTest {
        val p = hearing(0, "sent instruction\n")
        val reply = machine(p).hear(Hear.message("t7", "duo-1", "it's \"quoted\"; rm -rf \$HOME", typed = false))
        assertEquals(HearReply("sent", "instruction"), reply)
        val call = p.written.last()
        assertEquals(listOf("/home/u/.local/share/herdr-voice/hear", "--stdin", "--terminal", "t7", "--device", "duo-1"), call.argv)
        assertEquals("words\tit's \"quoted\"; rm -rf \$HOME\n", String(Base64.getDecoder().decode(call["params"]["input"].string)))
        assertNull(call["params"]["line"])
        assertEquals(90L, call["params"]["timeout"].long)
    }

    @Test fun whatHearCouldNotDoIsAnErrorInItsOwnWords() = runTest {
        assertEquals(HearReply("not-stopped", "not-working"), machine(hearing(3, "not-stopped not-working\n")).stop("t7"))
        assertEquals("The machine reported: no such terminal t7.",
            assertFailsWith<VoiceHostError.Remote> { machine(hearing(3, "", "hear: no such terminal t7\n")).sendNow("t7") }.message)
        assertEquals("The machine reported: hear ended with status 2.",
            assertFailsWith<VoiceHostError.Remote> { machine(hearing(2, "")).sendNow("t7") }.message)
        assertEquals("The machine reported: the machine took too long to deliver it.",
            assertFailsWith<VoiceHostError.Remote> { machine(hearing(0, "", timedOut = true)).sendNow("t7") }.message)
        // A reply with a failing exit that is not the one allowed case is still an error.
        assertFailsWith<VoiceHostError.Remote> { machine(hearing(3, "sent\n", "hear: odd\n")).sendNow("t7") }
    }

    @Test fun aTerminalIdThatIsNotOneNeverReachesTheMachine() = runTest {
        val p = hearing(0, "sent\n")
        val m = machine(p)
        for (bad in listOf("../etc", "t 7", "", "t7;ls")) {
            assertFailsWith<VoiceHostError.BadTerminalId> { m.deliver(bad, "x", typed = true) }
            assertFailsWith<VoiceHostError.BadTerminalId> { m.readRecord(bad) }
            assertFailsWith<VoiceHostError.BadTerminalId> { m.stop(bad) }
            assertFailsWith<VoiceHostError.BadTerminalId> { m.answerPermission(bad, allow = true, shown = "Bash: ls") }
            assertFailsWith<VoiceHostError.BadTerminalId> { m.host.deleteRecord(bad) }
        }
        assertFailsWith<VoiceHostError.BadPath> { m.host.fetchFile("/home/u/.local/share/herdr-voice/files/t1/../../config") }
        assertFailsWith<VoiceHostError.BadPath> { m.host.fetchFile("files/t1/x") }
        assertTrue(p.written.isEmpty())
        assertFailsWith<VoiceHostError.BadPath> { m.host.fetchFile("/etc/passwd") }
    }

    @Test fun threadsAreTheAgentsOfThisMachineWithWhatTheyAsk() = runTest {
        val p = FakeProcess {
            listOf(result(it, """{"terminals":[
                {"address":"t1","state":"live","cwd":"/w/api","status":{"state":"blocked","app":"claude-code","kind":"permission","msg":"approve  Bash:   ls -la"},"turn":2,"labels":{"s":"1"}},
                {"address":"t2","state":"live","name":"docs","status":{"state":"working","app":"codex"}},
                {"address":"t3","state":"live"},
                {"address":"studio/t9","state":"live","status":{"state":"idle"}},
                {"address":"t4","state":"finished","status":{"state":"done"}}]}""".replace("\n", " ")))
        }
        val threads = machine(p).threads()
        assertEquals(listOf("core-1/t1", "core-1/t2"), threads.map { it.id })
        assertEquals(PermissionRequest("t1", "claude-code", "Bash: ls -la", "approve  Bash:   ls -la"), threads[0].permission)
        assertEquals("api", threads[0].name)
        assertEquals(mapOf("s" to "1"), threads[0].labels)
        assertEquals("docs", threads[1].name)
        assertEquals("working", threads[1].state)
        assertNull(threads[1].permission)
    }

    @Test fun theConfigFileNamesTheRetentionAndThePhraseForYes() = runTest {
        val host = machine(FakeProcess()).host
        assertEquals("KEEP=50\nDAYS=7\nYES=Oscar Kilo\n", host.configText(Retention(), null))
        assertEquals("KEEP=none\nDAYS=0\nYES=Victor Delta\n", host.configText(Retention(keep = Retention.NONE, days = -3), " Victor\nDelta "))
        assertEquals("KEEP=0\nDAYS=30\nYES=Oscar Kilo\n", host.configText(Retention(0, 30), "  "))
    }
}
