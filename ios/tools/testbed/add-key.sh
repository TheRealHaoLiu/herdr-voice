#!/bin/sh
# Let an app under test sign in to the test bed: add a PUBLIC key line (from a file) to the test bed's own
# authorized_keys. Never touches ~/.ssh. Usage: sh add-key.sh <file holding one public key line>
set -eu
D="$(cd "$(dirname "$0")" && pwd)"
. "$D/env.sh"
[ $# -eq 1 ] && [ -f "$1" ] || { echo "usage: add-key.sh <public key file>" >&2; exit 2; }
line="$(head -n 1 "$1")"
case "$line" in "ecdsa-sha2-nistp256 "*|"ssh-ed25519 "*) ;; *) echo "add-key: not a public key line" >&2; exit 2;; esac
mkdir -p "$TB_SSH"; touch "$TB_SSH/extra_authorized_keys"
grep -qxF "$line" "$TB_SSH/extra_authorized_keys" || printf '%s\n' "$line" >> "$TB_SSH/extra_authorized_keys"
touch "$TB_SSH/authorized_keys"
grep -qxF "$line" "$TB_SSH/authorized_keys" || printf '%s\n' "$line" >> "$TB_SSH/authorized_keys"
chmod 600 "$TB_SSH/authorized_keys"
echo "added"
