// OpenSSH's formats, checked without any machine.
package herdrvoice.ssh

import java.security.Signature
import java.security.KeyPairGenerator
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertTrue

class KeyFormatTests {
    private fun hex(s: String) = s.replace(" ", "").chunked(2).map { it.toInt(16).toByte() }.toByteArray()

    @Test fun aSignatureIsRewrittenTheWaySshWantsIt() {
        // r has its top bit set (so a zero byte in front), s is short.
        val der = hex("30 0a 02 03 00 ff 01 02 03 7f 00 01")
        val want = OpenSshKeyFormat.string("ecdsa-sha2-nistp256") + OpenSshKeyFormat.string(hex("00 00 00 03 00 ff 01 00 00 00 03 7f 00 01"))
        assertContentEquals(want, OpenSshKeyFormat.signature(der))
        for (bad in listOf("", "31 00", "30 03 02 01", "30 06 02 01 01 02 01 01 00", "30 05 02 01 01 03 01", "30 07 02 01 01 02 01 01 00"))
            assertFailsWith<IllegalArgumentException>(bad) { OpenSshKeyFormat.signature(hex(bad)) }
    }

    @Test fun aKeysLineBlobAndFingerprintAgree() {
        val key = SshKey.inMemory("duo")
        assertTrue(key.publicKeyLine.startsWith("ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABB"))
        assertTrue(key.publicKeyLine.endsWith(" duo"))
        val blob = OpenSshKeyFormat.blob(key.publicKeyLine)!!
        assertEquals(104, blob.size)
        assertEquals("ecdsa-sha2-nistp256", OpenSshKeyFormat.type(blob))
        assertEquals(key.fingerprint, OpenSshKeyFormat.fingerprint(key.publicKeyLine))
        assertTrue(Regex("SHA256:[A-Za-z0-9+/]{43}").matches(key.fingerprint))
        assertEquals("SshKey(${key.fingerprint})", key.toString())
        assertNull(OpenSshKeyFormat.blob("justoneword"))
        assertNull(OpenSshKeyFormat.blob("ssh-ed25519 not*base64"))
        assertNull(OpenSshKeyFormat.type(byteArrayOf(0, 0)))
    }

    @Test fun everySignatureOfARealKeyConverts() {
        val g = KeyPairGenerator.getInstance("EC")
        g.initialize(ECGenParameterSpec("secp256r1"))
        val pair = g.generateKeyPair()
        assertEquals(104, OpenSshKeyFormat.blob(pair.public as ECPublicKey).size)
        repeat(200) { i ->
            val s = Signature.getInstance("SHA256withECDSA")
            s.initSign(pair.private)
            s.update(byteArrayOf(i.toByte()))
            val out = OpenSshKeyFormat.signature(s.sign())
            assertTrue(out.size in 23 + 4 + 2 * 5..23 + 4 + 2 * 37, "size ${out.size}")
        }
    }
}
