# Sourced by the test bed scripts. Defines where everything lives and the clean
# environment the isolated herdr-core runs in. Everything is under the cache folder.
TB="${HVTB:-$HOME/Library/Caches/herdr-voice-monorepo-build/tb}"
case "$TB" in "$HOME/Library/Caches/herdr-voice-monorepo-build/"*) ;; *) echo "testbed: refusing a test bed outside the cache folder: $TB" >&2; return 1 2>/dev/null || exit 1;; esac
TB_HOME="$TB/h"              # the HOME of the isolated core and of every ssh session
TB_SSH="$TB/ssh"
TB_PORT="${HVTB_PORT:-22832}"
TB_SESSION="hvmono3"
HC_REAL="$(command -v hc 2>/dev/null || true)"
[ -n "$HC_REAL" ] || HC_REAL="$HOME/.local/bin/hc"
# The isolated environment's PATH holds only system folders and its own `~/.local/bin`, where `hc` is linked and where
# the test bed's fake `claude` lives: the real account's `~/.local/bin` (and any real agent program in it) is not on it.
TB_PATH="/usr/bin:/bin:/usr/sbin:/sbin:$TB_HOME/.local/bin"
# Run a command in the isolated environment. env -i drops every HC_* variable of the
# calling terminal, so nothing can leak to the real account's core.
tb_env() {
  env -i PATH="$TB_PATH" HOME="$TB_HOME" USER="$(id -un)" \
    LANG=en_US.UTF-8 TERM=xterm-256color SHELL=/bin/sh \
    XDG_STATE_HOME="$TB_HOME/.s" XDG_CONFIG_HOME="$TB_HOME/.c" XDG_DATA_HOME="$TB_HOME/.d" \
    XDG_CACHE_HOME="$TB_HOME/.k" XDG_RUNTIME_DIR="$TB_HOME/.r" \
    HC_SESSION="$TB_SESSION" SSH_CONNECTION="127.0.0.1 1 127.0.0.1 $TB_PORT" "$@"
}
# True when the isolated core is running. Looks at its socket only: asking `hc` would start a core.
tb_core_up() {
  [ -S "$TB_HOME/.r/herdr-core/$TB_SESSION.sock" ] && /usr/bin/python3 -c '
import socket, sys
s = socket.socket(socket.AF_UNIX); s.settimeout(2)
try: s.connect(sys.argv[1])
except Exception: sys.exit(1)' "$TB_HOME/.r/herdr-core/$TB_SESSION.sock" 2>/dev/null
}
