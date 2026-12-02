// The app's SSH key and OpenSSH's formats for it. Follows ios/Core/Sources/HerdrVoiceCore/Keys.swift: the
// key is ECDSA P-256, and nothing here can print or export its private half.
package herdrvoice.ssh

import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.Base64

/** OpenSSH's wire format for ECDSA P-256 public keys, signatures and fingerprints. */
object OpenSshKeyFormat {
    const val P256 = "ecdsa-sha2-nistp256"

    /** A byte string as SSH writes one: its length in four bytes, then the bytes. */
    fun string(bytes: ByteArray): ByteArray {
        val n = bytes.size
        return byteArrayOf((n ushr 24).toByte(), (n ushr 16).toByte(), (n ushr 8).toByte(), n.toByte()) + bytes
    }
    fun string(text: String): ByteArray = string(text.toByteArray(Charsets.US_ASCII))

    /** A coordinate as exactly 32 bytes. */
    private fun fixed(n: java.math.BigInteger): ByteArray {
        val b = n.toByteArray()
        return when {
            b.size == 32 -> b
            b.size > 32 -> b.copyOfRange(b.size - 32, b.size)
            else -> ByteArray(32 - b.size) + b
        }
    }

    /** The key blob of a P-256 public key: what a server keeps and what a fingerprint is taken of. */
    fun blob(key: ECPublicKey): ByteArray {
        require(key.params.curve.field.fieldSize == 256) { "not a P-256 key" }
        val point = byteArrayOf(4) + fixed(key.w.affineX) + fixed(key.w.affineY)
        return string(P256) + string("nistp256") + string(point)
    }

    /** `ecdsa-sha2-nistp256 <base64 blob>`, the line for `authorized_keys`. */
    fun line(key: ECPublicKey): String = "$P256 " + Base64.getEncoder().encodeToString(blob(key))

    /** The base64 blob of an `authorized_keys` style line, decoded. */
    fun blob(line: String): ByteArray? {
        val parts = line.trim().split(Regex("\\s+"))
        if (parts.size < 2) return null
        return try { Base64.getDecoder().decode(parts[1]) } catch (e: IllegalArgumentException) { null }
    }

    /** `SHA256:<unpadded base64>` of a key blob, the form `ssh-keygen -l` prints. */
    fun fingerprint(blob: ByteArray): String =
        "SHA256:" + Base64.getEncoder().withoutPadding().encodeToString(MessageDigest.getInstance("SHA-256").digest(blob))
    fun fingerprint(line: String): String? = blob(line)?.let { fingerprint(it) }

    /** The key type a blob names in its first field (`ssh-ed25519`, …). */
    fun type(blob: ByteArray): String? {
        if (blob.size < 4) return null
        val n = ((blob[0].toInt() and 0xff) shl 24) or ((blob[1].toInt() and 0xff) shl 16) or ((blob[2].toInt() and 0xff) shl 8) or (blob[3].toInt() and 0xff)
        if (n <= 0 || n > 64 || blob.size < 4 + n) return null
        return String(blob, 4, n, Charsets.US_ASCII)
    }

    /**
     * An ECDSA signature as Java makes it (ASN.1: a sequence of the two numbers r and s) turned into SSH's
     * signature for this key type. Each number is already written the way SSH wants one: shortest form,
     * with a zero byte in front when its top bit is set.
     */
    fun signature(der: ByteArray): ByteArray {
        var i = 0
        fun byte(): Int { require(i < der.size) { "short signature" }; return der[i++].toInt() and 0xff }
        fun length(): Int {
            val first = byte()
            if (first < 0x80) return first
            require(first == 0x81) { "unexpected signature length" }
            return byte()
        }
        fun number(): ByteArray {
            require(byte() == 0x02) { "not a number" }
            val n = length()
            require(n > 0 && i + n <= der.size) { "short signature" }
            return der.copyOfRange(i, i + n).also { i += n }
        }
        require(byte() == 0x30) { "not a signature" }
        require(length() == der.size - i) { "signature of the wrong length" }
        val r = number()
        val s = number()
        require(i == der.size) { "signature with something after it" }
        return string(P256) + string(string(r) + string(s))
    }
}

/**
 * The key the app signs in with: the public half to show, and a way to sign. There is deliberately no way
 * to read the private half; where the platform has a keystore the private half is only a handle into it.
 */
class SshKey(private val privateKey: PrivateKey, publicKey: ECPublicKey, val comment: String = "") {
    internal val blob: ByteArray = OpenSshKeyFormat.blob(publicKey)
    /** `ecdsa-sha2-nistp256 AAAA… comment`, the line for `authorized_keys`. */
    val publicKeyLine: String = OpenSshKeyFormat.line(publicKey).let { if (comment.isEmpty()) it else "$it $comment" }
    /** `SHA256:…`, as `ssh-keygen -l` shows it. */
    val fingerprint: String = OpenSshKeyFormat.fingerprint(blob)

    constructor(pair: KeyPair, comment: String = "") : this(pair.private, pair.public as ECPublicKey, comment)

    /** SSH's signature over `data`. The signing is the platform's: for a keystore key it happens inside the keystore. */
    internal fun sign(data: ByteArray): ByteArray {
        val s = Signature.getInstance("SHA256withECDSA")
        s.initSign(privateKey)
        s.update(data)
        return OpenSshKeyFormat.signature(s.sign())
    }

    override fun toString(): String = "SshKey($fingerprint)"

    companion object {
        /** A key that exists only in memory. For tests, and for looking at a machine's host key before trusting it. */
        fun inMemory(comment: String = "memory"): SshKey {
            val g = KeyPairGenerator.getInstance("EC")
            g.initialize(ECGenParameterSpec("secp256r1"))
            return SshKey(g.generateKeyPair(), comment)
        }
    }
}
