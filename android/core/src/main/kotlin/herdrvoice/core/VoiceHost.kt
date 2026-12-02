// The files under `~/.local/share/herdr-voice/` on one machine, reached through herdr-core's own calls
// (`machine.exec`, `file.write`, `file.read`). Follows ios/Core/Sources/HerdrVoiceCore/VoiceHost.swift.
// A program is always run by its arguments, never through a shell line built from text; a terminal id is
// checked before it reaches a path.
package herdrvoice.core

sealed class VoiceHostError(message: String) : Exception(message) {
    class BadTerminalId(val id: String) : VoiceHostError("That is not a session this app can use ($id).")
    class BadPath(val path: String) : VoiceHostError("The app will not touch a path outside its own folder ($path).")
    class Remote(val said: String) : VoiceHostError(sentence("The machine reported: $said"))
}

/** How long a thread's lines are kept on the machine (the `config` file that `say` reads). */
data class Retention(
    /** Messages kept per thread; 0 is no limit; `NONE` keeps a line only until it is heard. */
    val keep: Int = 50,
    /** Days kept; 0 is no limit. */
    val days: Int = 7,
) {
    val keepsNone: Boolean get() = keep < 0
    val configText: String get() = "KEEP=${if (keepsNone) "none" else keep.toString()}\nDAYS=${maxOf(0, days)}\n"

    companion object { const val NONE = -1 }
}

/** One file the app puts in its folder on a machine: the path inside the folder, the bytes, the mode. */
class InstalledFile(val path: String, val data: ByteArray, val mode: String)

class VoiceHost(val api: HerdrApi) {
    @Volatile private var resolvedDir: String? = null

    private fun safe(terminal: String): String =
        if (Rules.isSafeTerminalId(terminal)) terminal else throw VoiceHostError.BadTerminalId(terminal)

    /** `~/.local/share/herdr-voice` as an absolute path on that machine. */
    suspend fun dataDir(): String {
        resolvedDir?.let { return it }
        val r = api.exec(line = "printf %s \"\$HOME/.local/share/herdr-voice\"")
        val p = trimSpaces(r.text)
        if (!r.ok || !p.startsWith("/")) throw VoiceHostError.Remote("could not find the home folder")
        resolvedDir = p
        return p
    }
    suspend fun sayPath(): String = dataDir() + "/say"
    suspend fun hearPath(): String = dataDir() + "/hear"

    /** What `config` holds: the retention and the phrase for yes (`YES`, which `hear` puts in the standing instruction). */
    fun configText(retention: Retention, yes: String?): String =
        retention.configText + "YES=" + VoiceGuard.resolvePhrase(yes).split(Regex("\\R")).joinToString(" ") + "\n"

    /**
     * Puts the app's files and `config` in place, making the folders (700) when missing. Only writes what
     * differs, and sets every file's mode. `files` are `say`, `hear`, `instruction` and `programs/…` as the
     * app ships them (the modes are those `host/install` gives). Returns true when anything was written.
     */
    suspend fun install(files: List<InstalledFile>, retention: Retention = Retention(), yes: String? = null, keepConfig: Boolean = false): Boolean {
        val dir = dataDir()
        val mk = api.exec(argv = listOf("sh", "-c",
            "mkdir -p -m 700 \"\$1\" \"\$1/threads\" \"\$1/programs\" && chmod 700 \"\$1\" \"\$1/threads\" \"\$1/programs\"", "sh", dir))
        if (!mk.ok) throw VoiceHostError.Remote(mk.errorText)
        var changed = false
        for (f in files) {
            if (api.fileRead("$dir/${f.path}") == String(f.data, Charsets.UTF_8)) continue
            api.fileWrite("$dir/${f.path}", f.data)
            changed = true
        }
        // `keepConfig`: a `config` that is there is another device's choice and is left as it is.
        val config = configText(retention, yes)
        val there = api.fileRead("$dir/config")
        if (there != config && !(keepConfig && there != null)) {
            api.fileWrite("$dir/config", config.toByteArray(Charsets.UTF_8))
            changed = true
        }
        // One call sets every mode: pairs of mode and path.
        val modes = (files.map { it.mode to it.path } + ("600" to "config")).flatMap { listOf(it.first, "$dir/${it.second}") }
        val chmod = api.exec(argv = listOf("sh", "-c", "while [ \$# -ge 2 ]; do chmod \"\$1\" \"\$2\" || exit 1; shift 2; done", "sh") + modes)
        if (!chmod.ok) throw VoiceHostError.Remote(chmod.errorText)
        return changed
    }

    suspend fun readConfig(): Retention? {
        val t = api.fileRead(dataDir() + "/config") ?: return null
        var r = Retention()
        for (l in t.split('\n')) {
            if (l == "KEEP=none") r = r.copy(keep = Retention.NONE)
            else if (l.startsWith("KEEP=")) l.substring(5).toIntOrNull()?.takeIf { it >= 0 }?.let { r = r.copy(keep = it) }
            if (l.startsWith("DAYS=")) l.substring(5).toIntOrNull()?.let { r = r.copy(days = it) }
        }
        return r
    }

    /** The lines of a thread's record with `seq` above `after`. */
    suspend fun readRecord(terminal: String, after: Long = 0): List<RecordLine> {
        safe(terminal)
        val path = dataDir() + "/threads/$terminal.tsv"
        val r = api.exec(argv = listOf("sh", "-c", "[ -f \"\$1\" ] && awk -F '\\t' -v a=\"\$2\" '\$1 + 0 > a + 0' \"\$1\"; exit 0", "sh", path, after.toString()))
        if (!r.ok) throw VoiceHostError.Remote(r.errorText)
        return Record.parse(r.text)
    }

    /**
     * Tells the machine lines up to `seq` were heard; when lines are kept only until heard it removes them
     * and their files, otherwise it does nothing.
     */
    suspend fun markHeardOnMachine(terminal: String, seq: Long) {
        safe(terminal)
        val r = api.exec(argv = listOf(sayPath(), "--heard", maxOf(0, seq).toString(), "--terminal", terminal))
        if (!r.ok) throw VoiceHostError.Remote(r.errorText)
    }

    /** The terminal ids that have a record. */
    suspend fun recordThreads(): List<String> {
        val r = api.exec(argv = listOf("sh", "-c", "cd \"\$1\" 2>/dev/null && ls -1 | sed -n 's/\\.tsv\$//p'; exit 0", "sh", dataDir() + "/threads"))
        if (!r.ok) throw VoiceHostError.Remote(r.errorText)
        return r.text.split('\n').filter { Rules.isSafeTerminalId(it) }
    }

    /** Removes a thread's record, its counter, its attached files and the machine's mark of the standing instruction. */
    suspend fun deleteRecord(terminal: String) {
        safe(terminal)
        val r = api.exec(argv = listOf("sh", "-c",
            "rm -f -- \"\$1/threads/\$2.tsv\" \"\$1/threads/\$2.seq\" \"\$1/threads/\$2.primed\" \"\$1/threads/\$2.lock/pid\"; " +
                "rmdir \"\$1/threads/\$2.lock\" 2>/dev/null; rm -rf -- \"\$1/files/\$2\"; exit 0",
            "sh", dataDir(), terminal))
        if (!r.ok) throw VoiceHostError.Remote(r.errorText)
    }

    /** Removes the records of terminals herdr-core no longer knows. Returns their ids. */
    suspend fun sweep(knownTerminals: Set<String>): List<String> {
        val removed = mutableListOf<String>()
        for (id in recordThreads()) if (id !in knownTerminals) { deleteRecord(id); removed += id }
        return removed
    }

    /** The bytes of a file attached with `--show`, read in pieces (herdr-core returns at most 8 MB a call). */
    suspend fun fetchFile(path: String): ByteArray {
        if ("/../" in path || !path.startsWith("/")) throw VoiceHostError.BadPath(path)
        val dir = dataDir()
        if (!path.startsWith("$dir/files/")) throw VoiceHostError.BadPath(path)
        val sizeOut = api.exec(argv = listOf("sh", "-c", "wc -c < \"\$1\"", "sh", path))
        val size = trimSpaces(sizeOut.text).toIntOrNull()?.takeIf { sizeOut.ok } ?: throw VoiceHostError.Remote("cannot read $path")
        val out = java.io.ByteArrayOutputStream(size)
        val mb = 4
        var skip = 0
        while (out.size() < size) {
            val r = api.exec(argv = listOf("dd", "if=$path", "bs=1048576", "skip=$skip", "count=$mb"), timeoutSeconds = 120)
            if (r.code != 0 || r.stdout.isEmpty()) throw VoiceHostError.Remote("short read of $path")
            out.write(r.stdout)
            skip += mb
        }
        return out.toByteArray()
    }
}
