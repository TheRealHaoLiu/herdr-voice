// The phantom guard and the phrase for yes, against the cases of server/tests/rules.test.ts (which are the
// Swift tests' own: VoiceGuardTests, Round2Tests). A case added in one place belongs in the others.
package herdrvoice.core

import herdrvoice.core.VoiceGuard.DropReason
import herdrvoice.core.VoiceGuard.Verdict
import kotlin.math.PI
import kotlin.math.sin
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

internal val loud = FloatArray(16000) { (0.1 * sin(it * 2 * PI * 200 / 16000)).toFloat() }
internal val speech = FloatArray(16000) { (0.1 * sin(it * 0.05)).toFloat() }
internal fun send(s: String): Verdict = Verdict.Send(s)
internal fun drop(heard: String, reason: DropReason): Verdict = Verdict.Drop(heard, reason)

class VoiceGuardTests {
    private val phantoms = listOf(
        "thank you", "thanks", "thank you very much", "thank you so much", "thanks for watching",
        "yeah", "yes", "yep", "yup", "yeah yeah", "okay", "ok", "you", "bye", "bye bye",
        "mm", "mhm", "mm hmm", "uh", "um", "hmm", "oh", "so",
    )
    private fun cap(s: String) = Regex("\\b\\w").replace(s) { it.value.uppercase() }

    @Test fun everyPhantomPhraseIsDroppedInAnyCaseAndWithPunctuation() {
        for (p in phantoms) {
            assertTrue(VoiceGuard.isPhantom(p), p)
            assertTrue(VoiceGuard.isPhantom(p.uppercase()), p)
            assertTrue(VoiceGuard.isPhantom("  " + cap(p) + ".  "), p)
            assertTrue(VoiceGuard.isPhantom("$p!"), p)
            assertTrue(VoiceGuard.isPhantom("\"$p\"?"), p)
            assertEquals(drop(p, DropReason.Phantom), VoiceGuard.judge(p, loud))
        }
        assertTrue(VoiceGuard.isPhantom("Thank   you,  very   much!"))
        assertTrue(VoiceGuard.isPhantom("Mm-hmm."))
    }

    @Test fun realMessagesAreSent() {
        for (ok in listOf("no", "No.", "yes, download it", "thank you for checking, now run the tests", "okay run it")) {
            assertFalse(VoiceGuard.isPhantom(ok), ok)
            assertEquals(send(ok), VoiceGuard.judge(ok, loud))
        }
    }

    @Test fun silenceAndFaintNoiseAreDroppedSpeechIsNot() {
        assertTrue(VoiceGuard.isNearSilent(FloatArray(0)))
        assertTrue(VoiceGuard.isNearSilent(FloatArray(32000)))
        var seed = 12345
        val noise = FloatArray(32000) {
            seed = seed * 1664525 + 1013904223
            (((seed ushr 8) / 16777216.0 - 0.5) * 0.004).toFloat()
        }
        assertTrue(VoiceGuard.isNearSilent(noise))
        assertFalse(VoiceGuard.isNearSilent(loud))
        assertFalse(VoiceGuard.isNearSilent(FloatArray(loud.size) { loud[it] * 0.3f }))
        val mixed = FloatArray(32000)
        for (i in 0 until 6400) mixed[8000 + i] = loud[i]
        assertFalse(VoiceGuard.isNearSilent(mixed))
        assertEquals(drop("run the tests", DropReason.NearSilent), VoiceGuard.judge("run the tests", FloatArray(16000)))
    }

    @Test fun guardSwitchedOffSendsEverything() {
        assertEquals(send("yeah"), VoiceGuard.judge("yeah", FloatArray(0), false))
        assertEquals(send("Oscar Kilo"), VoiceGuard.judge("oscar kilo.", FloatArray(0), false))
    }

    @Test fun keywordSpellingsNormalise() {
        for (v in listOf("oscar kilo", "Oscar Kilo", "Oscar, Kilo.", "Oskar Kilo", "OSCAR KILO!", "oscar  kilo.", "Oscar-Kilo", "oscar killo"))
            assertEquals("Oscar Kilo", VoiceGuard.normaliseKeyword(v), v)
        assertEquals("ok, Oscar Kilo, go ahead", VoiceGuard.normaliseKeyword("ok, oscar kilo, go ahead"))
        assertEquals("kilo oscar", VoiceGuard.normaliseKeyword("kilo oscar"))
        assertEquals("no", VoiceGuard.normaliseKeyword("no"))
        assertEquals(send("Oscar Kilo"), VoiceGuard.judge("oscar kilo.", loud))
    }
}

class YesPhraseTests {
    private val l = FloatArray(16000) { (sin(it * 0.0785) * 0.1).toFloat() }

    @Test fun recogniserForAChosenPhrase() {
        for (v in listOf("tango yankee.", "Tango, Yankee", "TANGO  YANKEE", "Tango-Yankee!", "tango yankee"))
            assertEquals("Tango Yankee", VoiceGuard.normaliseKeyword(v, "Tango Yankee"), v)
        assertEquals("ok Tango Yankee, go", VoiceGuard.normaliseKeyword("ok tango yankee, go", "Tango Yankee"))
        assertEquals("yankee tango", VoiceGuard.normaliseKeyword("yankee tango", "Tango Yankee"))
        assertEquals("tangos yankee", VoiceGuard.normaliseKeyword("tangos yankee", "Tango Yankee"))
        assertEquals("oscar kilo", VoiceGuard.normaliseKeyword("oscar kilo", "Tango Yankee"))
        assertEquals("Oscar Kilo", VoiceGuard.normaliseKeyword("Oskar Kilo", null))
        assertEquals("TANGO yankee", VoiceGuard.normaliseKeyword("tango yankee", "TANGO yankee"))
        assertEquals("Banana", VoiceGuard.normaliseKeyword("banana.", "Banana"))
        assertEquals("Agent 7", VoiceGuard.normaliseKeyword("agent 7!", "Agent 7"))
        assertEquals(send("Tango Yankee"), VoiceGuard.judge("tango yankee.", l, true, "Tango Yankee"))
    }

    @Test fun emptyAndBlankMeanTheDefault() {
        for (p in listOf("", "   ", "\n\t", "!!!", "oscar kilo", "OSCAR, KILO.")) assertEquals("Oscar Kilo", VoiceGuard.resolvePhrase(p), p)
        assertEquals("Oscar Kilo", VoiceGuard.resolvePhrase(null))
        assertEquals("Oscar Kilo", VoiceGuard.normaliseKeyword("oscar kilo.", "   "))
    }

    @Test fun phraseIsTrimmedCappedAndSafe() {
        assertEquals("Tango Yankee", VoiceGuard.resolvePhrase("  Tango   Yankee \n"))
        assertEquals("say 'go' now", VoiceGuard.resolvePhrase("say \"go\" now"))
        val r = VoiceGuard.resolvePhrase("alpha ".repeat(20))
        assertTrue(r.length <= 40)
        assertEquals("alpha ".repeat(6) + "alph", r)
    }

    @Test fun noticeNamesThePhrase() {
        assertEquals("I heard “Yeah”. Not sent. The word for yes is “Oscar Kilo”.", VoiceGuard.droppedNotice("Yeah.", DropReason.Phantom))
        val n = VoiceGuard.droppedNotice("Yeah.", DropReason.Phantom, "Tango Yankee")
        assertTrue("“Tango Yankee”" in n)
        assertFalse("Oscar" in n)
        assertTrue(VoiceGuard.droppedNotice("", DropReason.NearSilent, "Tango Yankee").startsWith("I heard nothing clear."))
    }
}

class Round2GuardTests {
    @Test fun misspeltPhraseAsAWholeMessageIsRecognised() {
        for (v in listOf("Oscar Keelow", "oskar kelow", "Oscar Kilow.", "Oscar Quilo", "Oskar Keelo", "oscar kilo", "Oscar, Kilo."))
            assertEquals("Oscar Kilo", VoiceGuard.normaliseKeyword(v), v)
    }

    @Test fun otherThingsAreNotTakenForIt() {
        for (v in listOf("Oscar", "Kilo", "okay", "yeah", "Oscar Wilde", "Oscar is here", "Oscar Kilo Charlie", "kilo oscar", "Oscar Kyle is here"))
            assertNotEquals("Oscar Kilo", VoiceGuard.normaliseKeyword(v), v)
        assertEquals("Oscar", VoiceGuard.normaliseKeyword("Oscar"))
        assertEquals("Oscar Wilde", VoiceGuard.normaliseKeyword("Oscar Wilde"))
    }

    @Test fun insideALongerMessageOnlyTheKnownSpellingsAreRecognised() {
        assertEquals("run it, Oscar Keelow", VoiceGuard.normaliseKeyword("run it, Oscar Keelow"))
        assertEquals("run it, Oscar Kilo", VoiceGuard.normaliseKeyword("run it, Oscar Kilo"))
        assertEquals("run it, Oscar Kilo", VoiceGuard.normaliseKeyword("run it, oscar, kilo"))
    }

    @Test fun aChosenPhraseIsMatchedBySoundToo() {
        for (v in listOf("tango yankey", "Tengo Yankee", "Tango Yankee.", "tango yanky"))
            assertEquals("Tango Yankee", VoiceGuard.normaliseKeyword(v, "Tango Yankee"), v)
        assertEquals("tango", VoiceGuard.normaliseKeyword("tango", "Tango Yankee"))
        assertEquals("yankee", VoiceGuard.normaliseKeyword("yankee", "Tango Yankee"))
        assertEquals("tango foxtrot", VoiceGuard.normaliseKeyword("tango foxtrot", "Tango Yankee"))
        assertEquals("us", VoiceGuard.normaliseKeyword("us", "yes"))
        assertEquals("yes", VoiceGuard.normaliseKeyword("Yes.", "yes"))
    }

    @Test fun judgeUsesIt() {
        val l = FloatArray(16000) { (sin(it * 0.0785) * 0.1).toFloat() }
        assertEquals(send("Oscar Kilo"), VoiceGuard.judge("oscar keelow", l))
    }

    @Test fun theGuardLeavesTidyingToTheMachine() {
        assertEquals(send("um so uh run the the tests"), VoiceGuard.judge("um so uh run the the tests", loud))
        assertEquals(send("Oscar Kilo"), VoiceGuard.judge("um oscar keelow", loud))
        assertEquals(drop("thank you", DropReason.Phantom), VoiceGuard.judge("uh, thank you", loud))
        assertEquals("run it, now.", VoiceGuard.withoutSounds("Um, run it, uhm, now. Erm"))
        assertEquals("I like the umbrella", VoiceGuard.withoutSounds("I like the umbrella"))
        assertEquals("I heard nothing clear. Not sent. The word for yes is “Oscar Kilo”.", VoiceGuard.droppedNotice("", DropReason.NearSilent))
    }

    // Found on the device this app was first tried on: a 0.1 s tap on the talk button came back as "Mm.".
    @Test fun aTapOnTheTalkButtonIsNotSent() {
        assertEquals(drop("Mm.", DropReason.Phantom), VoiceGuard.judge("Mm.", loud))
        assertEquals(drop("Mm-hmm.", DropReason.Phantom), VoiceGuard.judge("Mm-hmm.", loud))
        assertEquals(drop("Yeah.", DropReason.Phantom), VoiceGuard.judge("Yeah.", loud))
    }
}
