// The app's SSH key, kept in the Android Keystore: made there, used there, and never handed out. What the
// rest of the app holds is the public half and a handle that can ask the keystore for a signature. The
// phone app keeps its key the same way, in the Secure Enclave (ios/Core/Sources/HerdrVoiceCore/Keys.swift).
package com.example.herdrvoice

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import herdrvoice.ssh.SshKey
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec

object DeviceKey {
    private const val STORE = "AndroidKeyStore"
    private const val ALIAS = "herdr-voice.ssh-key"

    private fun store(): KeyStore = KeyStore.getInstance(STORE).apply { load(null) }

    /** Loads the key, making it first if there is none. It needs no unlock, so the app can reconnect with the screen off. */
    fun loadOrCreate(comment: String = ""): SshKey {
        val ks = store()
        if (!ks.containsAlias(ALIAS)) {
            val g = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, STORE)
            g.initialize(
                KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN)
                    .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                    .setDigests(KeyProperties.DIGEST_SHA256)
                    .build()
            )
            g.generateKeyPair()
        }
        return SshKey(ks.getKey(ALIAS, null) as PrivateKey, ks.getCertificate(ALIAS).publicKey as ECPublicKey, comment)
    }

    /** Where the keystore keeps the key: in the secure chip, in the processor's protected area, or only in software. */
    fun whereKept(): String {
        val key = store().getKey(ALIAS, null) as? PrivateKey ?: return "no key yet"
        val info = KeyFactory.getInstance(key.algorithm, STORE).getKeySpec(key, KeyInfo::class.java)
        return when (info.securityLevel) {
            KeyProperties.SECURITY_LEVEL_STRONGBOX -> "in the secure chip (StrongBox)"
            KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT -> "in the processor's protected area (TEE)"
            KeyProperties.SECURITY_LEVEL_SOFTWARE -> "in software only"
            else -> "in the keystore (level ${info.securityLevel})"
        }
    }

    /** Deletes the key. A machine that trusted it has to be given the new one. */
    fun delete() { store().deleteEntry(ALIAS) }
}
