import Foundation

/// Steps that hand the phone's public key to other machines through the first machine's link
///. Each step is a plain `sh` script run with `machine.exec`
/// (`on: <machine>`), so the scripts can be tested against a scratch home folder.
public enum KeyHandoff {
    /// What the app learns about a machine before adding anything.
    public struct Discovery: Sendable, Equatable {
        public var account: String
        public var host: String
        public var addresses: [String]
        public var hostKeys: [HostKeyInfo]
    }

    /// Prints `account=`, `host=`, `addr=` (one per line) and `hostkey=` (the public host keys).
    /// Reads nothing private: only `*.pub` files and addresses.
    public static let discoverScript = #"""
    printf 'account=%s\n' "$(id -un)"
    printf 'host=%s\n' "$(hostname 2>/dev/null)"
    { ifconfig 2>/dev/null | awk '/inet /{print $2}'; hostname -I 2>/dev/null | tr ' ' '\n'; } | awk 'NF && $1 !~ /^127\./ && $1 !~ /^169\.254\./' | sort -u | sed 's/^/addr=/'
    for f in /etc/ssh/ssh_host_*_key.pub; do [ -r "$f" ] && printf 'hostkey=%s\n' "$(cut -d ' ' -f 1,2 "$f")"; done
    exit 0
    """#

    public static func parseDiscovery(_ output: String) -> Discovery {
        var d = Discovery(account: "", host: "", addresses: [], hostKeys: [])
        for l in output.split(separator: "\n") {
            guard let i = l.firstIndex(of: "=") else { continue }
            let k = l[..<i], v = String(l[l.index(after: i)...])
            switch k {
            case "account": d.account = v
            case "host": d.host = v
            case "addr": d.addresses.append(v)
            case "hostkey": d.hostKeys.append(HostKeyInfo(line: v))
            default: break
            }
        }
        return d
    }

    /// Adds the key line (`$1`) to `~/.ssh/authorized_keys`. Idempotent. Creates `~/.ssh` (700) and the
    /// file (600) when missing. Before changing an existing file it keeps a copy as it was
    /// (`authorized_keys.herdr-voice-backup`, mode 600). Prints `added` or `present`; exits 1 on a key
    /// line that is not an ECDSA P-256 key.
    public static let addKeyScript = #"""
    umask 077
    key="$1"
    case "$key" in
      *'
    '*|'') echo "bad key" >&2; exit 1;;
      "ecdsa-sha2-nistp256 "*) ;;
      *) echo "bad key" >&2; exit 1;;
    esac
    blob=$(printf '%s' "$key" | cut -d ' ' -f 2)
    case "$blob" in ''|*[!A-Za-z0-9+/=]*) echo "bad key" >&2; exit 1;; esac
    [ -d "$HOME/.ssh" ] || { mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"; } || exit 1
    f="$HOME/.ssh/authorized_keys"
    if [ -f "$f" ] && awk -v b="$blob" '$1 == "ecdsa-sha2-nistp256" && $2 == b { found = 1 } END { exit !found }' "$f"; then
      echo present; exit 0
    fi
    if [ -f "$f" ]; then
      cp -p "$f" "$f.herdr-voice-backup" && chmod 600 "$f.herdr-voice-backup" || exit 1
      if [ -s "$f" ] && [ "$(tail -c 1 "$f" | wc -l | tr -d ' ')" = 0 ]; then printf '\n' >> "$f"; fi
    else
      : > "$f" && chmod 600 "$f" || exit 1
    fi
    printf '%s\n' "$key" >> "$f" || exit 1
    echo added
    """#

    /// Removes the key line (a lost phone's key) from `~/.ssh/authorized_keys`, keeping a backup.
    public static let removeKeyScript = #"""
    umask 077
    blob=$(printf '%s' "$1" | cut -d ' ' -f 2)
    case "$blob" in ''|*[!A-Za-z0-9+/=]*) echo "bad key" >&2; exit 1;; esac
    f="$HOME/.ssh/authorized_keys"
    [ -f "$f" ] || { echo absent; exit 0; }
    awk -v b="$blob" '$1 == "ecdsa-sha2-nistp256" && $2 == b { found = 1 } END { exit !found }' "$f" || { echo absent; exit 0; }
    cp -p "$f" "$f.herdr-voice-backup" && chmod 600 "$f.herdr-voice-backup" || exit 1
    awk -v b="$blob" '!($1 == "ecdsa-sha2-nistp256" && $2 == b)' "$f" > "$f.herdr-voice-new" && cat "$f.herdr-voice-new" > "$f" && rm -f "$f.herdr-voice-new" || exit 1
    echo removed
    """#

    public enum Outcome: String, Sendable { case added, present, removed, absent }

    /// The other machines the first machine's herdr-core knows.
    public static func candidates(via api: HerdrAPI) async throws -> [MachineView] { try await api.machines() }

    /// Reads account, host name, addresses and host keys of machine `name`, through the first machine.
    public static func discover(via api: HerdrAPI, machine name: String) async throws -> Discovery {
        let r = try await api.exec(argv: ["sh", "-c", discoverScript], on: name)
        guard r.ok else { throw VoiceHostError.remote(r.errorText) }
        return parseDiscovery(r.text)
    }

    /// Adds the key on machine `name`. Call only after the person has confirmed this machine and account.
    public static func addKey(_ publicKeyLine: String, via api: HerdrAPI, machine name: String) async throws -> Outcome {
        let r = try await api.exec(argv: ["sh", "-c", addKeyScript, "sh", publicKeyLine], on: name)
        guard r.ok, let o = Outcome(rawValue: r.text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw VoiceHostError.remote(r.errorText.isEmpty ? "the key was not added" : r.errorText)
        }
        return o
    }
    public static func removeKey(_ publicKeyLine: String, via api: HerdrAPI, machine name: String) async throws -> Outcome {
        let r = try await api.exec(argv: ["sh", "-c", removeKeyScript, "sh", publicKeyLine], on: name)
        guard r.ok, let o = Outcome(rawValue: r.text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw VoiceHostError.remote(r.errorText.isEmpty ? "the key was not removed" : r.errorText)
        }
        return o
    }
}
