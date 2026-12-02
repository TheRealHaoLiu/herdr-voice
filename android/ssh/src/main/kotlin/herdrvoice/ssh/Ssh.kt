// One SSH connection to one machine, which runs commands there. Follows ios/Core/Sources/HerdrVoiceCore/SSH.swift
// in what it promises: the machine's host key must be one of the pinned keys, the app signs in with its own
// key and nothing else, and a failure is told apart (wrong host key, key refused, could not connect).
package herdrvoice.ssh

import com.jcraft.jsch.ChannelExec
import com.jcraft.jsch.HostKey
import com.jcraft.jsch.HostKeyRepository
import com.jcraft.jsch.Identity
import com.jcraft.jsch.JSch
import com.jcraft.jsch.JSchException
import com.jcraft.jsch.Session
import com.jcraft.jsch.UserInfo
import herdrvoice.core.LinkError
import herdrvoice.core.MachineLink
import herdrvoice.core.RemoteConnection
import herdrvoice.core.RemoteProcess
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.Base64
import kotlin.concurrent.thread

data class SshEndpoint(val host: String, val port: Int = 22, val user: String)

/** A host key as shown to the person and stored as a pin. */
data class HostKeyInfo(
    /** `ssh-ed25519 AAAA…` */
    val line: String,
    /** `SHA256:…` */
    val fingerprint: String,
) {
    val algorithm: String get() = line.substringBefore(' ')

    companion object {
        fun of(blob: ByteArray): HostKeyInfo =
            HostKeyInfo((OpenSshKeyFormat.type(blob) ?: "unknown") + " " + Base64.getEncoder().encodeToString(blob), OpenSshKeyFormat.fingerprint(blob))
    }
}

/** The app's key, as the library asks for one. The library gets signatures, never the key. */
private class KeyIdentity(private val key: SshKey) : Identity {
    override fun setPassphrase(passphrase: ByteArray?): Boolean = true
    override fun getPublicKeyBlob(): ByteArray = key.blob
    override fun getSignature(data: ByteArray): ByteArray = key.sign(data)
    override fun getAlgName(): String = OpenSshKeyFormat.P256
    override fun getName(): String = key.fingerprint
    override fun isEncrypted(): Boolean = false
    override fun clear() {}
}

/**
 * The only host keys the library may accept: the pinned ones. It never adds one. With no pins it accepts
 * nothing, which is how a machine's key is looked at before the person trusts it.
 */
private class Pins(lines: List<String>) : HostKeyRepository {
    private val blobs: List<ByteArray> = lines.mapNotNull { OpenSshKeyFormat.blob(it) }
    /** The key the machine showed, whether or not it was accepted. */
    @Volatile var presented: ByteArray? = null
    @Volatile var accepted = false

    override fun check(host: String?, key: ByteArray): Int {
        presented = key
        accepted = blobs.any { it.contentEquals(key) }
        return when {
            accepted -> HostKeyRepository.OK
            blobs.isEmpty() -> HostKeyRepository.NOT_INCLUDED
            else -> HostKeyRepository.CHANGED
        }
    }
    override fun add(hostkey: HostKey?, ui: UserInfo?) {}
    override fun remove(host: String?, type: String?) {}
    override fun remove(host: String?, type: String?, key: ByteArray?) {}
    override fun getKnownHostsRepositoryID(): String = "pinned keys"
    override fun getHostKey(): Array<HostKey> = keys("")
    /** Asked before the key exchange, so that the machine is asked for a key of a kind that is pinned. */
    override fun getHostKey(host: String?, type: String?): Array<HostKey> = keys(host ?: "").filter { type == null || it.type == type }.toTypedArray()
    private fun keys(host: String): Array<HostKey> = blobs.mapNotNull { try { HostKey(host, it) } catch (e: JSchException) { null } }.toTypedArray()
}

/** A command running on the machine, on its own channel of the connection. */
private class ExecProcess(private val channel: ChannelExec, stdout: InputStream, stderr: InputStream, private val stdin: OutputStream) : RemoteProcess {
    private val out = Channel<String>(Channel.UNLIMITED)
    override val lines: ReceiveChannel<String> get() = out
    private val err = ByteArrayOutputStream()

    private val errReader = thread(isDaemon = true, name = "herdr-voice-ssh-stderr") {
        try {
            val buf = ByteArray(4096)
            while (true) {
                val n = stderr.read(buf)
                if (n < 0) break
                synchronized(err) { if (err.size() < 65536) err.write(buf, 0, n) }
            }
        } catch (e: IOException) {}
    }

    init {
        thread(isDaemon = true, name = "herdr-voice-ssh-stdout") {
            val line = ByteArrayOutputStream()
            fun give() {
                var bytes = line.toByteArray()
                if (bytes.isNotEmpty() && bytes.last() == '\r'.code.toByte()) bytes = bytes.copyOf(bytes.size - 1)
                out.trySend(String(bytes, Charsets.UTF_8))
                line.reset()
            }
            try {
                val buf = ByteArray(8192)
                while (true) {
                    val n = stdout.read(buf)
                    if (n < 0) break
                    for (i in 0 until n) if (buf[i] == '\n'.code.toByte()) give() else line.write(buf[i].toInt())
                }
            } catch (e: IOException) {}
            if (line.size() > 0) give()
            // The command's exit status and the last of its errors arrive a moment after its output ends:
            // whoever sees the lines end can then ask why.
            var waited = 0
            while (!channel.isClosed && channel.isConnected && waited < 1000) { Thread.sleep(10); waited += 10 }
            errReader.join(200)
            out.close()
        }
    }

    override suspend fun write(text: String) = withContext(Dispatchers.IO) {
        try {
            synchronized(stdin) { stdin.write(text.toByteArray(Charsets.UTF_8)); stdin.flush() }
        } catch (e: IOException) {
            throw LinkError.Closed()
        }
    }

    override suspend fun close() = withContext(Dispatchers.IO) { channel.disconnect() }
    override val stderrText: String get() = synchronized(err) { String(err.toByteArray(), Charsets.UTF_8) }
    override val exitStatus: Int? get() = channel.exitStatus.takeIf { it >= 0 }
}

class SshConnection private constructor(private val session: Session, val hostKey: HostKeyInfo?) : RemoteConnection {
    /** Runs a command and returns it still running. */
    override suspend fun exec(command: String): RemoteProcess = withContext(Dispatchers.IO) {
        if (!session.isConnected) throw LinkError.Closed()
        val channel = try { session.openChannel("exec") as ChannelExec } catch (e: JSchException) { throw LinkError.ChannelFailed(plain(e)) }
        try {
            channel.setCommand(command)
            val stdout = channel.inputStream
            val stderr = channel.errStream
            val stdin = channel.outputStream
            channel.connect(CHANNEL_TIMEOUT_MS)
            ExecProcess(channel, stdout, stderr, stdin)
        } catch (e: Exception) {
            channel.disconnect()
            throw if (session.isConnected) LinkError.ChannelFailed(plain(e)) else LinkError.Closed()
        }
    }

    override suspend fun close() = withContext(Dispatchers.IO) { session.disconnect() }
    override val isActive: Boolean get() = session.isConnected

    companion object {
        private const val CHANNEL_TIMEOUT_MS = 15_000

        /** Connects, checks the host key against the pins (OpenSSH public key lines), and signs in with the key. */
        suspend fun connect(endpoint: SshEndpoint, key: SshKey, hostKeys: List<String>, timeoutMs: Int = 15_000): SshConnection {
            val pins = Pins(hostKeys)
            val session = open(endpoint, key, pins, timeoutMs)
            return SshConnection(session, pins.presented?.let { HostKeyInfo.of(it) })
        }

        /** Connects only far enough to read the machine's host key, which it returns without trusting it. */
        suspend fun probeHostKey(endpoint: SshEndpoint, timeoutMs: Int = 15_000): HostKeyInfo {
            val pins = Pins(emptyList())
            try {
                open(endpoint, SshKey.inMemory(), pins, timeoutMs).disconnect()
            } catch (e: LinkError.HostKeyMismatch) {
                return HostKeyInfo(e.line, e.fingerprint)
            }
            throw LinkError.ConnectFailed("the machine gave no host key")
        }

        private suspend fun open(endpoint: SshEndpoint, key: SshKey, pins: Pins, timeoutMs: Int): Session = withContext(Dispatchers.IO) {
            val jsch = JSch()
            jsch.hostKeyRepository = pins
            jsch.addIdentity(KeyIdentity(key), null)
            val session = try { jsch.getSession(endpoint.user, endpoint.host, endpoint.port) } catch (e: JSchException) { throw LinkError.ConnectFailed(plain(e)) }
            session.setConfig("StrictHostKeyChecking", "yes")
            session.setConfig("PreferredAuthentications", "publickey")
            try {
                session.connect(timeoutMs)
                session
            } catch (e: Exception) {
                session.disconnect()
                val shown = pins.presented
                throw when {
                    shown != null && !pins.accepted -> HostKeyInfo.of(shown).let { LinkError.HostKeyMismatch(it.fingerprint, it.line) }
                    // The host key was accepted, so what failed came after it: signing in.
                    shown != null && e is JSchException && (e.message ?: "").startsWith("Auth ") -> LinkError.AuthenticationFailed()
                    e is JSchException && "timeout" in (e.message ?: "") -> LinkError.TimedOut("connecting")
                    else -> LinkError.ConnectFailed(plain(e))
                }
            }
        }

        /** What went wrong, without a Java type name in front. */
        private fun plain(e: Exception): String {
            var cause: Throwable = e
            while (cause.cause != null && cause.cause !== cause) cause = cause.cause!!
            val m = (cause.message ?: e.message ?: "").substringAfter("Exception: ").trim()
            return m.ifEmpty { "the machine did not answer" }
        }
    }
}

/** Connects to a machine and says hello to its herdr-core. */
suspend fun connectToMachine(
    endpoint: SshEndpoint, key: SshKey, hostKeys: List<String>, scope: CoroutineScope,
    hcCommand: String = MachineLink.DEFAULT_HC_COMMAND, timeoutMs: Int = 15_000,
): MachineLink = MachineLink.open(SshConnection.connect(endpoint, key, hostKeys, timeoutMs), scope, hcCommand, timeoutMs.toLong())
