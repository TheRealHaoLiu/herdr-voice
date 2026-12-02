// The phrase that stops the agent, against the cases of server/tests/rules.test.ts (the Swift tests'
// own: Phase17Tests, Phase18Tests).
package herdrvoice.core

import herdrvoice.core.StopPhrase.Conflict
import herdrvoice.core.StopPhrase.Outcome
import herdrvoice.core.VoiceGuard.DropReason
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class StopPhraseTests {
    private fun outcome(t: String, samples: FloatArray = speech, stop: String? = "Sierra Tango") =
        StopPhrase.outcomeOf(t, samples, true, null, stop)

    @Test fun theDefaultAndTheCleaning() {
        assertEquals("Sierra Tango", StopPhrase.DEFAULT_STOP)
        assertEquals("Sierra Tango", StopPhrase.resolveStop(null))
        assertEquals("Sierra Tango", StopPhrase.resolveStop("  "))
        assertEquals("Sierra Tango", StopPhrase.resolveStop("sierra,  tango"))
        assertEquals("Quebec Zulu", StopPhrase.resolveStop("Quebec Zulu"))
    }

    @Test fun theTwoPhrasesMayNotBeTheSameOrShareAWord() {
        assertNull(StopPhrase.stopConflict(null, null))
        assertEquals(Conflict.Same, StopPhrase.stopConflict("Sierra Tango", null))
        assertEquals(Conflict.SharedWord("tango"), StopPhrase.stopConflict("tango yankee", null))
        assertEquals(Conflict.SharedWord("sierra"), StopPhrase.stopConflict("Sierra Whiskey", null))
        assertEquals(Conflict.SharedWord("kilo"), StopPhrase.stopConflict(null, "Kilo Papa"))
        assertEquals(Conflict.Same, StopPhrase.stopConflict(null, "oscar kilo"))
        assertNotNull(StopPhrase.stopConflict("Serra Foxtrot", null))
        assertNull(StopPhrase.stopConflict("Victor Delta", "Quebec Zulu"))
    }

    @Test fun aConflictMakesTheStopPhraseInactiveNotSilentlyActive() {
        assertEquals("Sierra Tango", StopPhrase.stopInUse(null, null))
        assertNull(StopPhrase.stopInUse(null, "Tango Yankee"))
    }

    @Test fun theWholeMessageAsHeardOrBySoundIsThePhrase() {
        for (ok in listOf("Sierra Tango", "sierra tango.", "Sierra, Tango!", "SIERRA  TANGO", "Serra Tango", "Sierra Tengo", "Cierra Tango"))
            assertTrue(StopPhrase.stopMatches(ok, "Sierra Tango"), ok)
    }

    @Test fun nearMissesStopNothing() {
        for (no in listOf("Sierra", "Tango", "Sierra Tango Foxtrot", "stop sierra tango", "Sierra Leone", "Tierra Tango",
            "the Sierra Tango project", "Sierra and Tango", "Oscar Kilo", "stop", "", "   ", "Sierra Tango Sierra Tango"))
            assertFalse(StopPhrase.stopMatches(no, "Sierra Tango"), no)
    }

    @Test fun aPhraseTheOwnerChoseIsMatchedTheSameWay() {
        assertTrue(StopPhrase.stopMatches("quebec zulu", "Quebec Zulu"))
        assertFalse(StopPhrase.stopMatches("Sierra Tango", "Quebec Zulu"))
    }

    @Test fun aWholeMessageThatIsThePhraseStopsTheAgentAndSendsNoText() {
        assertEquals(Outcome.StopAgent, outcome("Sierra Tango."))
        assertEquals(Outcome.StopAgent, outcome("um serra tango"))
    }

    @Test fun insideALongerMessageTheWordsAreOrdinaryAndTheMessageIsSent() {
        for (said in listOf("please Sierra Tango the build", "Sierra", "Sierra Tango Foxtrot")) assertEquals(Outcome.Send(said), outcome(said))
    }

    @Test fun aNearSilentOrPhantomMessageIsDroppedBeforeAnyStop() {
        assertEquals(Outcome.Dropped("Sierra Tango", DropReason.NearSilent), outcome("Sierra Tango", FloatArray(16000)))
        assertEquals(Outcome.Dropped("thank you", DropReason.Phantom), outcome("thank you"))
    }

    @Test fun noStopPhraseInUseMeansNoStop() {
        assertEquals(Outcome.Send("Sierra Tango"), outcome("Sierra Tango", speech, null))
    }

    @Test fun thePhraseForYesStillWorksAndIsNotAStop() {
        assertEquals(Outcome.Send("Oscar Kilo"), outcome("oscar keelow"))
    }

    @Test fun nearMissesNowStop() {
        for (ok in listOf("Sierra Tangle", "Sierra Tangos", "sierra, tangle.", "Sierra Tangoh", "Serra Tangle", "Sierra Tanga", "Sierra Tingo", "Sierra Tango"))
            assertTrue(StopPhrase.stopMatches(ok, "Sierra Tango"), ok)
    }

    @Test fun messagesThatMustNotStop() {
        for (no in listOf("Sierra", "Tango", "Tangle", "Sierra Tango Foxtrot", "stop sierra tango", "Sierra Leone", "Tierra Tango",
            "the Sierra Tango project", "Sierra and Tango", "stop", "", "   ", "Sierra Tango Sierra Tango", "Sierra Tangled Up", "go home",
            "thank you", "run it", "okay sure", "Oscar Kilo", "oskar keelow", "Oscar Kilo.", "yes please", "no thanks", "Sierra Tangerine"))
            assertFalse(StopPhrase.stopMatches(no, "Sierra Tango", null), no)
    }

    @Test fun aMessageThatIsTheYesPhraseIsAYesAndNeverAStop() {
        assertFalse(StopPhrase.stopMatches("Sierra Tangle", "Sierra Tango", "Sierra Tangle"))
        assertFalse(StopPhrase.stopMatches("sierra tangle.", "Sierra Tango", "Sierra Tangle"))
        assertFalse(StopPhrase.stopMatches("Sierra Tangel", "Sierra Tango", "Sierra Tangle"))
        assertFalse(StopPhrase.stopMatches("Oscar Keelow", "Sierra Tango", null))
        assertTrue(StopPhrase.stopMatches("Sierra Tango", "Sierra Tango", "Oscar Kilo"))
    }

    @Test fun theLooserRuleNeverTakesAWordOfThePhraseForYes() {
        assertFalse(StopPhrase.wordMatches("tangle", "tango", listOf("tangle")))
        assertFalse(StopPhrase.wordMatches("tangel", "tango", listOf("tangle")))
        assertTrue(StopPhrase.wordMatches("tangle", "tango", listOf("kilo")))
    }

    @Test fun theWordRuleItself() {
        assertTrue(StopPhrase.wordMatches("serra", "sierra", emptyList()))
        assertFalse(StopPhrase.wordMatches("tierra", "sierra", emptyList()))
        assertFalse(StopPhrase.wordMatches("star", "sierra", emptyList()))
        assertTrue(StopPhrase.wordMatches("tangle", "tango", emptyList()))
        assertTrue(StopPhrase.wordMatches("tangos", "tango", emptyList()))
        assertTrue(StopPhrase.wordMatches("tano", "tango", emptyList()))
        assertTrue(StopPhrase.wordMatches("mango", "tango", emptyList()))
        assertFalse(StopPhrase.wordMatches("tangled", "tango", emptyList()))
        assertFalse(StopPhrase.wordMatches("tinsel", "tango", emptyList()))
        assertTrue(StopPhrase.oneApart("tngl", "tng"))
        assertTrue(StopPhrase.oneApart("tng", "tngl"))
        assertTrue(StopPhrase.oneApart("tng", "ng"))
        assertTrue(StopPhrase.oneApart("tng", "tmg"))
        assertFalse(StopPhrase.oneApart("tng", "tng"))
        assertFalse(StopPhrase.oneApart("tng", "tlgs"))
        assertFalse(StopPhrase.oneApart("", "tng"))
        assertTrue(StopPhrase.oneApart("", "t"))
    }

    @Test fun theTwoPhrasesMayNotMeetByTheLooserRuleEither() {
        assertNull(StopPhrase.stopConflict(null, null))
        assertEquals(Conflict.SharedWord("tango"), StopPhrase.stopConflict("Victor Tangle", null))
        assertEquals(Conflict.SharedWord("tango"), StopPhrase.stopConflict("Victor Tangos", null))
        assertNull(StopPhrase.stopConflict("Victor Delta", "Quebec Zulu"))
        assertNull(StopPhrase.stopInUse(null, "Victor Tangle"))
        assertEquals(Conflict.SharedWord("tango"), StopPhrase.stopConflict("tango yankee", null))
        assertEquals(Conflict.SharedWord("kilo"), StopPhrase.stopConflict(null, "Kilo Papa"))
    }

    @Test fun theLooserRuleIsOnlyForTheStopPhraseNotTheYes() {
        assertFalse(VoiceGuard.soundsLikePhrase("Oscar Kilos", "Oscar Kilo"))
        assertEquals("Oscar Kilos", VoiceGuard.normaliseKeyword("Oscar Kilos"))
        assertEquals("Oscar Kilo", VoiceGuard.normaliseKeyword("Oscar Keelow"))
    }

    @Test fun theWholePathStopsOnANearMissAndNeverOnAYes() {
        assertEquals(Outcome.StopAgent, outcome("Sierra Tangle."))
        assertEquals(Outcome.Send("Oscar Kilo"), outcome("oscar keelow"))
        assertNotEquals(Outcome.StopAgent, outcome("Sierra Tangle please"))
    }

    // What this device's own transcription made of the phrase for yes on its first day ("Oscar Keelo").
    @Test fun thePhraseForYesAsTheDeviceHeardIt() {
        assertEquals(Outcome.Send("Oscar Kilo"), outcome("Oscar Keelo."))
    }
}
