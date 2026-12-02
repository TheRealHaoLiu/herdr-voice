// Who speaks, the pin, hear calls, records, the note, unheard lines and the turn's text, against the cases
// of server/tests/rules.test.ts (the Swift tests' own: LogicTests, CardLogicTests, Phase11Tests, Round2Tests,
// Phase8Tests).
package herdrvoice.core

import herdrvoice.core.SpeakingRules.Decision
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class LogicTests {
    private val now = 1_790_000_000_000L
    private fun devices(online: List<String> = emptyList(), offline: List<String> = emptyList()): Map<String, DeviceInfo> =
        online.associateWith { DeviceInfo(it, now - 5000) } + offline.associateWith { DeviceInfo(it, now - 3_600_000) }
    private fun marks(heard: Long? = null, from: String? = null) = Marks(heard, from, null)

    @Test fun pinnedDeviceSpeaksForEveryThread() {
        val pin = Pin("phone", now)
        assertEquals("phone", Rules.speakingDevice(pin, marks(from = "mac"), devices(listOf("phone", "mac")), now))
        assertEquals("phone", Rules.speakingDevice(pin, null, devices(listOf("phone")), now))
    }

    @Test fun followsTheDeviceTheThreadWasLastSpokenToFrom() {
        assertEquals("mac", Rules.speakingDevice(null, marks(from = "mac"), devices(listOf("phone", "mac")), now))
        assertEquals("mac", Rules.speakingDevice(Pin(null, now), marks(from = "mac"), devices(listOf("mac")), now))
    }

    @Test fun nobodySpeaksWithNeitherPinNorFollowerOrWhenItIsOffline() {
        assertNull(Rules.speakingDevice(null, null, devices(listOf("phone")), now))
        assertNull(Rules.speakingDevice(null, marks(heard = 3), devices(listOf("phone")), now))
        assertNull(Rules.speakingDevice(Pin("phone", now), marks(from = "mac"), devices(listOf("mac"), listOf("phone")), now))
        assertNull(Rules.speakingDevice(null, marks(from = "mac"), devices(emptyList(), listOf("mac")), now))
        assertNull(Rules.speakingDevice(null, marks(from = "ghost"), emptyMap(), now))
        assertEquals("mac", Rules.speakingDevice(null, marks(from = "mac"), devices(listOf("mac")), now))
        assertFalse(Rules.speakingDevice(null, marks(from = "mac"), devices(listOf("mac", "phone")), now) == "phone")
    }

    @Test fun newestPinWinsOnReconcile() {
        val old = Pin("mac", 100)
        val nw = Pin("phone", 200)
        val r = Rules.reconcilePins(mapOf("a" to old, "b" to nw, "c" to null))
        assertEquals(nw, r.winner)
        assertEquals(listOf("a", "c"), r.toUpdate)
        assertEquals(emptyList(), Rules.reconcilePins(mapOf("a" to nw, "b" to nw)).toUpdate)
        assertNull(Rules.reconcilePins(mapOf("a" to null, "b" to null)).winner)
        val release = Pin(null, 300)
        assertEquals(release, Rules.reconcilePins(mapOf("a" to nw, "b" to release)).winner)
        val x = Pin("a", 5)
        val y = Pin("b", 5)
        assertEquals(Rules.newestPin(listOf(x, y)), Rules.newestPin(listOf(y, x)))
    }

    @Test fun aMessageCallHasOnlyFixedTokensAsArgumentsAndTheTextsOnStandardInput() {
        val c = Hear.message("t7", "phone-1", "fix the\ntest", true, heardTail = "he said \"no\"\nthen", unheardLines = 2, image = "/tmp/x/photo.png")
        assertEquals(listOf("--stdin", "--terminal", "t7", "--device", "phone-1", "--typed", "--unheard", "2"), c.args)
        assertEquals("words\tfix the test\ninterrupted\the said \"no\" then\nimage\t/tmp/x/photo.png\n", c.input)
        val s = Hear.message("t7", "d", "go", false)
        assertEquals(listOf("--stdin", "--terminal", "t7", "--device", "d"), s.args)
        assertEquals("words\tgo\n", s.input)
        assertEquals("9999", Hear.message("t", "d", "x", false, unheardLines = 123456).args.last())
    }

    @Test fun answerNowAndStopCalls() {
        val allow = Hear.answer("t7", true, "Bash: ls")
        assertEquals(listOf("--stdin", "--terminal", "t7", "--answer", "allow"), allow.args)
        assertEquals("shown\tBash: ls\n", allow.input)
        val deny = Hear.answer("t7", false, null)
        assertEquals(listOf("--terminal", "t7", "--answer", "deny"), deny.args)
        assertNull(deny.input)
        assertEquals(listOf("--terminal", "t7", "--now"), Hear.now("t7").args)
        assertEquals(listOf("--terminal", "t7", "--stop"), Hear.stop("t7").args)
    }

    @Test fun hearsReplyIsReadByItsStatusWord() {
        val sent = Hear.parseReply("denied-sent instruction\n")!!
        assertEquals(HearReply("denied-sent", "instruction"), sent)
        assertTrue(sent.sent); assertTrue(sent.deniedFirst); assertTrue(sent.carriedInstruction)
        assertNull(sent.refusal)
        val changed = Hear.parseReply("changed Bash: rm -rf  /tmp/x\n")!!
        assertEquals("Bash: rm -rf  /tmp/x", changed.detail)
        assertNotNull(changed.refusal)
        assertEquals(HearReply("command", ""), Hear.parseReply("command"))
        assertTrue(HearReply("command", "").entered)
        assertNull(Hear.parseReply(""))
        assertEquals("The agent is working. A command can only be entered while it is not.", HearReply("not-sent", "busy").refusal)
        assertTrue(HearReply("denied-not-sent", "blocked-permission").deniedFirst)
        for (r in listOf("empty", "bad-command", "busy", "blocked-question", "blocked-auth", "blocked-permission", "blocked", "blocked-other",
            "no-agent", "no-program", "no-key", "no-slash", "not-blocked", "not-working", "still-working")) {
            val t = Hear.reason(r)
            assertFalse("($r)" in t, r)
            assertTrue(t.endsWith("."), r)
        }
    }

    @Test fun heardTail() {
        assertEquals("seven eight nine ten", Record.heardTail("one two three four five six seven eight nine ten", 4))
        assertEquals("short one", Record.heardTail("  short  one "))
        assertNull(Record.heardTail("   "))
    }

    @Test fun permissionRequestFromATerminal() {
        assertEquals("Bash: ls -la", Rules.requestShown("approve  Bash:   ls  -la"))
        assertEquals(400, Rules.requestShown("approve Bash: " + "x".repeat(600)).length)
        assertEquals("Edit: café über", Rules.requestShown("approve Edit: café\n  über"))
    }

    @Test fun parsesARecordLine() {
        assertEquals(RecordLine(41, 1_790_000_000, Who.Agent, null, null, "hello there"), Record.parseLine("41\t1790000000\tagent\t-\t-\thello there"))
        val m = Record.parseLine("42\t1790000001\tme\tphone-1\t/home/u/.local/share/herdr-voice/files/t3/42-pic.png\tlook")!!
        assertEquals(Who.Me, m.who)
        assertEquals("phone-1", m.device)
        assertEquals("/home/u/.local/share/herdr-voice/files/t3/42-pic.png", m.file)
    }

    @Test fun parsesOddCharacters() {
        val odd = "quote ' \" back\\slash \$x `y` ü 日本語 🙂 — ‘smart’ <b>&amp;</b> - "
        assertEquals(odd, Record.parseLine("1\t5\tagent\t-\t-\t$odd")?.words)
        assertEquals("-", Record.parseLine("1\t5\tagent\t-\t-\t-")?.words)
        assertEquals("a b c", Record.parseLine("1\t5\tagent\t-\t-\ta\tb\tc")?.words)
        assertEquals("win line", Record.parseLine("1\t5\tagent\t-\t-\twin line\r\n")?.words)
        assertEquals("  padded  ", Record.parseLine("1\t5\tagent\t-\t-\t  padded  ")?.words)
        assertEquals("", Record.parseLine("1\t5\tme\tdev\t-\t")?.words)
    }

    @Test fun refusesBrokenRecordLines() {
        for (bad in listOf("", "garbage", "x\t5\tagent\t-\t-\tw", "1\tx\tagent\t-\t-\tw", "1\t5\trobot\t-\t-\tw", "1\t5\tagent\t-\tw", "1\t5\tagent"))
            assertNull(Record.parseLine(bad), bad)
        assertEquals(listOf(1L, 2L), Record.parse("1\t5\tagent\t-\t-\ta\nbroken\n2\t6\tme\td\t-\tb\n\n").map { it.seq })
    }

    @Test fun everyKindParses() {
        val relayed = Record.parseLine("4\t1790000003\tagent\tt7\t-\tfrom another")!!
        assertEquals("t7", relayed.fromTerminal)
        val me = Record.parseLine("3\t1790000002\tme\tphone-1\t-\tmy words")!!
        assertNull(me.fromTerminal)
        assertFalse(me.isAgentLine)
        assertTrue(Record.parseLine("2\t1790000001\tannounce\t-\t-\tdone")!!.isAgentLine)
        assertNull(Record.parseLine("1\t1\tshout\t-\t-\tx"))
    }

    @Test fun theNoteKeepsUnknownFieldsAndNeverMovesHeardBack() {
        var n = Note.from(Json.parseToJsonElement(
            """{"v":1,"extra":{"keep":true},"threads":{"t1":{"heard":9,"future":"x","primed":"3"}},"devices":{"d":{"name":"Phone","seen":5,"os":"ios"}}}"""
        ))
        n = Note.markHeard(n, "t1", 4)
        assertEquals(9L, Note.marks(n, "t1")?.heard)
        n = Note.markHeard(n, "t1", 12)
        n = Note.markFrom(n, "t1", "d", 7)
        n = Note.touchDevice(n, "d", "Phone", 99)
        assertEquals(Marks(12, "d", 7), Note.marks(n, "t1"))
        val t1 = n["threads"]!!.jsonObject["t1"]!!.jsonObject
        assertEquals(JsonPrimitive("3"), t1["primed"])
        assertEquals(JsonPrimitive("x"), t1["future"])
        assertEquals(Json.parseToJsonElement("""{"keep":true}"""), n["extra"])
        assertEquals(JsonPrimitive("ios"), n["devices"]!!.jsonObject["d"]!!.jsonObject["os"])
        assertEquals(DeviceInfo("Phone", 99), Note.devices(n)["d"])
        n = Note.removeThread(n, "t1")
        assertNull(Note.marks(n, "t1"))
        n = Note.setPin(n, Pin("d", 3))
        assertEquals(Pin("d", 3), Note.pin(n))
        n = Note.setPin(n, Pin(null, 4))
        assertEquals(Pin(null, 4), Note.pin(n))
        val fresh = Note.from(Json.parseToJsonElement("""{"v":2}"""))
        assertEquals(JsonObject(mapOf("v" to JsonPrimitive(1L))), fresh)
        assertEquals(setOf("v"), fresh.keys)
        assertNull(Note.pin(Note.from(null)))
        // What the other clients write is read back the same: a whole number written with a fraction part.
        assertEquals(9L, Note.marks(Note.from(Json.parseToJsonElement("""{"v":1.0,"threads":{"t":{"heard":9.0}}}""")), "t")?.heard)
    }

    @Test fun terminalIdsAreSafe() {
        for (ok in listOf("t7", "t1b", "a.b-c_d")) assertTrue(Rules.isSafeTerminalId(ok), ok)
        for (bad in listOf("", ".", "..", "a/b", "../x", "t 7", "t;rm", "t\n7", "日本", "a".repeat(65))) assertFalse(Rules.isSafeTerminalId(bad), bad)
    }

    @Test fun displayNameFallbacks() {
        assertEquals("review", Rules.displayName("t1", name = "review"))
        assertEquals("proj", Rules.displayName("t1", cwd = "/home/u/proj"))
        assertEquals("Fix the build", Rules.displayName("t1", title = "Fix the build"))
        assertEquals("t1", Rules.displayName("t1", title = "claude"))
    }
}

class CardLogicTests {
    @Test fun allowSendsTheRequestUnchangedButForControlCharacters() {
        val request = "approve  Bash: echo \"a\"\techo b\r\n 日本\u001B[0m\u007F  "
        assertEquals("shown\tapprove  Bash: echo \"a\" echo b   日本 [0m   \n", Hear.answer("t7", true, request).input)
        assertEquals("a b", Hear.shownLine("a\nb"))
        assertEquals("x  y ", Hear.shownLine("x  y "))
    }
}

class UnheardTests {
    private fun l(n: Long, who: Who = Who.Agent) = RecordLine(n, 1, who, null, null, "x")
    private val seen = (100L..139L).map { l(it, if (it >= 127 && it % 2 == 1L) Who.Me else Who.Agent) }

    @Test fun theCaseFromThePhoneHasNothingUnheard() {
        assertEquals(0, SpeakingRules.unheardLines(seen, 126).size)
        assertEquals(139L, SpeakingRules.unheardFloor(seen, 126))
    }

    @Test fun anAnswerAfterTheLatestMessageIsTheOnlyUnheardLine() {
        assertEquals(listOf(140L), SpeakingRules.unheardLines(seen + l(140), 126).map { it.seq })
    }

    @Test fun agentLinesAfterThePersonsLatestMessageAreUnheard() {
        val more = seen + l(140) + l(141) + l(142, Who.Announce)
        assertEquals(listOf(140L, 141L, 142L), SpeakingRules.unheardLines(more, 126).map { it.seq })
        assertEquals(listOf(142L), SpeakingRules.unheardLines(more, 141).map { it.seq })
    }

    @Test fun withNoMessageOfThePersonTheMarkAloneDecides() {
        val ls = (1L..6L).map { l(it) }
        assertEquals(listOf(5L, 6L), SpeakingRules.unheardLines(ls, 4).map { it.seq })
        assertEquals(6, SpeakingRules.unheardLines(ls, null).size)
        assertEquals(0L, SpeakingRules.unheardFloor(ls, null))
    }

    @Test fun anAnnouncementFollowsTheSameRule() {
        val ls = listOf(l(1, Who.Announce), l(2, Who.Me), l(3, Who.Announce))
        assertEquals(listOf(3L), SpeakingRules.unheardLines(ls, 0).map { it.seq })
        assertEquals(listOf(1L), SpeakingRules.unheardLines(listOf(l(1, Who.Announce)), 0).map { it.seq })
    }

    @Test fun sendingMarksTheLastLineBeforeTheMessageOnceAndNeverBackwards() {
        val ls = listOf(l(4), l(5), l(6), l(7, Who.Me))
        assertEquals(6L, SpeakingRules.markOnSending(ls, 7, 4))
        assertNull(SpeakingRules.markOnSending(ls, 7, 6))
        assertNull(SpeakingRules.markOnSending(ls, 7, 9))
        assertNull(SpeakingRules.markOnSending(listOf(l(7, Who.Me)), 7, 0))
    }

    @Test fun unheardCountIsTheLinesAboveTheMarkStillInTheRecord() {
        assertEquals(0, SpeakingRules.unheardLines(listOf(l(3), l(4), l(5)), 5).size)
        assertEquals(2, SpeakingRules.unheardLines(listOf(l(3), l(4), l(5)), 3).size)
        assertEquals(3, SpeakingRules.unheardLines(listOf(l(3), l(4), l(5)), null).size)
        assertEquals(1, SpeakingRules.unheardLines(listOf(l(3), l(4, Who.Me), l(5, Who.Announce)), 3).size)
        assertEquals(0, SpeakingRules.unheardLines(listOf(l(9)), 20).size)
        assertEquals(0, SpeakingRules.unheardLines(emptyList(), 4).size)
    }
}

class SpeakingRulesTests {
    @Test fun anAnnouncementIsSpokenInAnyThreadWithTheNameFirstARelayedLineSaysFrom() {
        val s = SpeakingRules.State("t1", muted = false, announcements = true)
        assertEquals(Decision.SpeakNext, SpeakingRules.decide("t2", true, s))
        assertEquals(Decision.LeaveUnheard, SpeakingRules.decide("t2", false, s))
        assertEquals(Decision.Speak, SpeakingRules.decide("t1", false, s))
        assertEquals(Decision.LeaveUnheard, SpeakingRules.decide("t1", false, s.copy(muted = true)))
        assertEquals(Decision.LeaveUnheard, SpeakingRules.decide("t2", true, s.copy(announcements = false)))
        assertEquals("build. done", SpeakingRules.spokenText("done", true, null, Decision.SpeakNext, "build", null))
        assertEquals("From review. hi", SpeakingRules.spokenText("hi", false, "t9", Decision.Speak, "x", "review"))
        assertEquals("From another session. hi", SpeakingRules.spokenText("hi", false, "t9", Decision.Speak, "x", null))
    }
}

class TurnTextTests {
    private val box = "─".repeat(40)

    @Test fun theTurnsTextIsWhatFollowsTheLastMessageLine() {
        val screen = listOf("old stuff", "> [voice] first question", "", "old answer", "> [voice; typed] show me the table",
            "  that wraps onto a second line", "", "Results", "", "| a | b |", "|---|---|", "| 1 | 2 |", "", "```", "code", "```").joinToString("\n")
        assertEquals("Results\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```\ncode\n```", TurnText.of(screen))
    }

    @Test fun theInputBoxAtTheBottomAndTheSpeakCommandAreLeftOut() {
        val screen = listOf("> [voice] go", "", "⏺ Bash(~/.local/share/herdr-voice/say \"done\")", "Built 3 targets", box, "> type here", box).joinToString("\n")
        assertEquals("Built 3 targets", TurnText.of(screen))
    }

    @Test fun withNoMessageLineItIsTheEndOfTheScreenAndNothingGivesNull() {
        assertEquals("line one\nline two", TurnText.of("line one\nline two\n"))
        assertNull(TurnText.of("> [voice] hi\n\n"))
        assertNull(TurnText.of(""))
        val long = (1..100).joinToString("\n") { "row $it" }
        val t = TurnText.of(long)!!
        assertEquals(TurnText.MAX_LINES, t.split("\n").size)
        assertTrue(t.endsWith("row 100"))
    }
}
