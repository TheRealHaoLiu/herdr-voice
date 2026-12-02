// The connection against a real SSH server and a real herdr-core: the test bed of ios/tools/testbed, which
// runs on this computer only, under the cache folder, apart from the account's own herdr-core. Started on
// first use; stopping is left to ios/tools/testbed/stop.sh. The cases follow the Swift tests that use the
// same bed (TransportTests and the connection part of the bed tests).
package herdrvoice.ssh

import herdrvoice.core.HerdrEvent
import herdrvoice.core.LinkError
import herdrvoice.core.MachineLink
import herdrvoice.core.RpcError
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.io.File
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.security.spec.PKCS8EncodedKeySpec
import java.math.BigInteger
import java.util.Base64
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

object Bed {
    private val facts: Map<String, String> by lazy {
        val scripts = File(System.getProperty("herdrvoice.testbed") ?: error("herdrvoice.testbed is not set"))
        val p = ProcessBuilder("/bin/sh", File(scripts, "start.sh").path).redirectErrorStream(false)
        val env = p.environment()
        val keep = mapOf("PATH" to (env["PATH"] ?: "/usr/bin:/bin"), "HOME" to System.getProperty("user.home"))
        env.clear(); env.putAll(keep)
        val run = p.start()
        val out = run.inputStream.bufferedReader().readText()
        val err = run.errorStream.bufferedReader().readText()
        check(run.waitFor() == 0) { "the test bed did not start: $err" }
        out.lines().filter { '=' in it }.associate { it.substringBefore('=') to it.substringAfter('=') }
    }
    private fun fact(k: String) = facts[k] ?: error("the test bed did not say $k")
    private fun line(k: String) = File(fact(k)).readText().trim()

    val endpoint get() = SshEndpoint(fact("HOST"), fact("PORT").toInt(), fact("USER"))
    val hostKey get() = line("HOST_KEY_PUB")
    val otherHostKey get() = line("OTHER_HOST_KEY_PUB")
    val home get() = fact("TB_HOME")
    val clientPublicLine get() = File(fact("CLIENT_KEY") + ".pub").readText().trim()

    /** The throwaway key the bed trusts, read from the file ssh-keygen wrote. Only a test reads a key from a file. */
    val key: SshKey by lazy {
        val pem = File(fact("CLIENT_KEY")).readText()
        val der = Base64.getMimeDecoder().decode(pem.lines().filter { !it.startsWith("-----") }.joinToString(""))
        val private = KeyFactory.getInstance("EC").generatePrivate(PKCS8EncodedKeySpec(der))
        val point = OpenSshKeyFormat.blob(clientPublicLine)!!.takeLast(64).toByteArray()
        val curve = AlgorithmParameters.getInstance("EC").apply { init(ECGenParameterSpec("secp256r1")) }.getParameterSpec(ECParameterSpec::class.java)
        val public = KeyFactory.getInstance("EC").generatePublic(
            ECPublicKeySpec(ECPoint(BigInteger(1, point.copyOfRange(0, 32)), BigInteger(1, point.copyOfRange(32, 64))), curve)) as ECPublicKey
        SshKey(private, public, "testbed-client")
    }
}

class BedTests {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val links = mutableListOf<MachineLink>()
    private suspend fun connect(): MachineLink = connectToMachine(Bed.endpoint, Bed.key, listOf(Bed.hostKey), scope).also { links += it }
    private fun bed(body: suspend () -> Unit) = runBlocking { withTimeout(60_000) { body() } }

    @AfterTest fun closeEverything() {
        runBlocking { for (l in links) l.close() }
        scope.cancel()
    }

    @Test fun connectsWithItsEcdsaKeyAndSaysHello() = bed {
        assertTrue(Bed.key.publicKeyLine.startsWith("ecdsa-sha2-nistp256 "))
        // The key the bed trusts is the same key: the line made here is the one ssh-keygen wrote.
        assertEquals(Bed.clientPublicLine.split(" ")[1], Bed.key.publicKeyLine.split(" ")[1])
        val link = connect()
        assertEquals(1, link.hello.generation)
        assertTrue(link.coreId.isNotEmpty())
        assertTrue("doc.set" in link.hello.methods)
        assertEquals(link.coreId, link.api.hello().core.id)
        val shown = (link.connection as SshConnection).hostKey
        assertEquals(Bed.hostKey.split(" ").take(2).joinToString(" "), shown?.line)
        assertTrue(link.connection.isActive)
        link.close()
        assertFalse(link.connection.isActive)
    }

    @Test fun aHostKeyThatIsNotPinnedIsRefusedBeforeSigningIn() = bed {
        val e = assertFailsWith<LinkError.HostKeyMismatch> { connectToMachine(Bed.endpoint, Bed.key, listOf(Bed.otherHostKey), scope) }
        assertEquals(OpenSshKeyFormat.fingerprint(Bed.hostKey), e.fingerprint)
        assertEquals(Bed.hostKey.split(" ").take(2).joinToString(" "), e.line)
        assertFailsWith<LinkError.HostKeyMismatch> { connectToMachine(Bed.endpoint, Bed.key, emptyList(), scope) }
        // One right pin among others is enough.
        connectToMachine(Bed.endpoint, Bed.key, listOf(Bed.otherHostKey, Bed.hostKey), scope).also { links += it }
    }

    @Test fun aMachinesHostKeyCanBeLookedAtWithoutTrustingIt() = bed {
        val info = SshConnection.probeHostKey(Bed.endpoint)
        assertEquals(Bed.hostKey.split(" ").take(2).joinToString(" "), info.line)
        assertEquals("ssh-ed25519", info.algorithm)
        assertEquals(OpenSshKeyFormat.fingerprint(Bed.hostKey), info.fingerprint)
    }

    @Test fun aKeyTheMachineDoesNotKnowIsRefused() = bed {
        assertFailsWith<LinkError.AuthenticationFailed> { connectToMachine(Bed.endpoint, SshKey.inMemory(), listOf(Bed.hostKey), scope) }
    }

    @Test fun aMachineThatIsNotThereIsSaidSo() = bed {
        val e = assertFailsWith<LinkError.ConnectFailed> { connectToMachine(Bed.endpoint.copy(port = 1), Bed.key, listOf(Bed.hostKey), scope, timeoutMs = 3_000) }
        assertTrue(e.message!!.startsWith("Could not connect: "), e.message)
        assertFalse("Exception" in e.message!!, e.message)
    }

    @Test fun aMachineWithoutHerdrCoreIsSaidSo() = bed {
        val e = assertFailsWith<LinkError.HerdrNotFound> { connectToMachine(Bed.endpoint, Bed.key, listOf(Bed.hostKey), scope, hcCommand = "exec no-such-program-here connect") }
        assertTrue("not found" in e.message!!, e.message)
    }

    @Test fun commandsAndFilesOnTheMachine() = bed {
        val api = connect().api
        val home = api.exec(line = "printf %s \"\$HOME\"")
        assertTrue(home.ok)
        assertEquals(Bed.home, home.text)
        val echo = api.exec(argv = listOf("sh", "-c", "cat; printf '%s' \"\$1\" >&2; exit 3", "sh", "it's \"quoted\" \$HOME"), input = "über 日本\n".toByteArray())
        assertEquals(3, echo.code)
        assertFalse(echo.ok)
        assertEquals("über 日本\n", echo.text)
        assertEquals("it's \"quoted\" \$HOME", echo.errorText)
        val path = api.fileWrite("${Bed.home}/android-test/a file.txt", "line one\nline two\n".toByteArray())
        assertEquals("line one\nline two\n", api.fileRead(path))
        assertNull(api.fileRead("${Bed.home}/android-test/not there"))
        assertTrue(api.exec(argv = listOf("rm", "-r", "${Bed.home}/android-test")).ok)
        // Many calls at once on the one channel come back each to its own caller.
        val answers = (1..20).map { n -> scope.async { api.exec(argv = listOf("printf", "n%s", n.toString())).text } }.map { it.await() }
        assertEquals((1..20).map { "n$it" }, answers)
    }

    @Test fun terminalsANoteAndItsEvent() = bed {
        val link = connect()
        val name = "android-test-" + System.nanoTime()
        val (terminals, events) = link.subscribe()
        assertEquals(terminals.map { it.address }.sorted(), link.api.terminals(all = true).map { it.address }.sorted())
        val before = link.api.docGet(name)
        val value = JsonObject(mapOf("v" to JsonPrimitive(1), "words" to JsonPrimitive("quote ' \" \\ 日本 🙂")))
        val version = link.api.docSet(name, value, before.version)
        assertTrue(version > before.version)
        assertEquals(value, link.api.docGet(name).value)
        // Writing against the version that is no longer the current one is refused, by its kind.
        assertEquals("conflict", assertFailsWith<RpcError> { link.api.docSet(name, value, before.version) }.kind)
        val seen = withTimeout(10_000) { events.first { it is HerdrEvent.Doc && it.name == name } }
        assertEquals(HerdrEvent.Doc(name, version), seen)
        assertNotNull(link.api.machines())
    }
}
