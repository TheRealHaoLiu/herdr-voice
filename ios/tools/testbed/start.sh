#!/bin/sh
# Start the isolated herdr-core and the loopback sshd. Idempotent.
# Prints connection facts to stdout as KEY=VALUE lines. Never touches ~/.ssh or the real account's core.
set -eu
D="$(cd "$(dirname "$0")" && pwd)"
. "$D/env.sh"
mkdir -p "$TB_HOME/.local/bin" "$TB_SSH"
ln -sf "$(readlink "$HC_REAL" 2>/dev/null || echo "$HC_REAL")" "$TB_HOME/.local/bin/hc"
mkdir -p "$TB_HOME" "$TB_SSH" "$TB_HOME/.s" "$TB_HOME/.c" "$TB_HOME/.d" "$TB_HOME/.k" "$TB_HOME/.r" "$TB/log"
chmod 700 "$TB" "$TB_HOME" "$TB_SSH" "$TB_HOME/.r"

# 1. isolated core
tb_env "$HC_REAL" server start >"$TB/log/core-start.log" 2>&1 || { cat "$TB/log/core-start.log" >&2; echo "testbed: core did not start" >&2; exit 1; }
[ -n "${HC_TERMINAL_ID:-}" ] && : # the caller's HC_* variables are dropped by tb_env

# 1b. a program called `claude` that is the fake agent, where the app looks for agent programs (~/.local/bin).
# Its behaviour comes from $HOME/.fake-agent-mode (see fake-agent.sh); an `ask=` line is used once.
mkdir -p "$TB_HOME/.local/bin"
cat >"$TB_HOME/.local/bin/claude" <<SHIM
#!/bin/sh
MODE="\$HOME/.fake-agent-mode"
if [ -f "\$MODE" ]; then
  a=\$(sed -n 's/^ask=//p' "\$MODE" | head -1); s=\$(sed -n 's/^status=//p' "\$MODE" | head -1); b=\$(sed -n 's/^bypass=//p' "\$MODE" | head -1); x=\$(sed -n 's/^box=//p' "\$MODE" | head -1)
  [ -n "\$a" ] && FAKE_ASK=\$a && export FAKE_ASK && sed -i '' '/^ask=/d' "\$MODE" 2>/dev/null
  [ -n "\$s" ] && FAKE_STATUS=\$s && export FAKE_STATUS
  [ -n "\$b" ] && FAKE_BYPASS=\$b && export FAKE_BYPASS
  [ -n "\$x" ] && FAKE_BOX=\$x && export FAKE_BOX
fi
FAKE_AGENT_LOG="\$HOME/fake-agent-\${HC_TERMINAL_ID:-x}.log"; export FAKE_AGENT_LOG
exec /bin/sh "$D/fake-agent.sh"
SHIM
chmod 755 "$TB_HOME/.local/bin/claude"

# 2. keys: host key, test client key (throwaway, generated here)
[ -f "$TB_SSH/host_key" ] || ssh-keygen -q -t ed25519 -N '' -C testbed-host -f "$TB_SSH/host_key"
[ -f "$TB_SSH/client_key" ] || ssh-keygen -q -t ecdsa -b 256 -m PKCS8 -N "" -C testbed-client -f "$TB_SSH/client_key"
[ -f "$TB_SSH/other_host_key" ] || ssh-keygen -q -t ed25519 -N '' -C testbed-other -f "$TB_SSH/other_host_key"
cp "$TB_SSH/client_key.pub" "$TB_SSH/authorized_keys"; chmod 600 "$TB_SSH/authorized_keys"
# extra public keys (an app under test, added with add-key.sh) survive a restart
[ -f "$TB_SSH/extra_authorized_keys" ] && cat "$TB_SSH/extra_authorized_keys" >> "$TB_SSH/authorized_keys"

# 3. the forced command: run what the client asked, in the isolated environment
cat >"$TB_SSH/session.sh" <<WRAP
#!/bin/sh
exec env -i PATH="$TB_PATH" HOME="$TB_HOME" USER="$(id -un)" LANG=en_US.UTF-8 SHELL=/bin/sh \\
  XDG_STATE_HOME="$TB_HOME/.s" XDG_CONFIG_HOME="$TB_HOME/.c" XDG_DATA_HOME="$TB_HOME/.d" XDG_CACHE_HOME="$TB_HOME/.k" XDG_RUNTIME_DIR="$TB_HOME/.r" \\
  HC_SESSION="$TB_SESSION" SSH_CONNECTION="127.0.0.1 1 127.0.0.1 $TB_PORT" /bin/sh -c "\${SSH_ORIGINAL_COMMAND:-exec /bin/sh}"
WRAP
chmod 755 "$TB_SSH/session.sh"

cat >"$TB_SSH/sshd_config" <<CFG
Port $TB_PORT
ListenAddress 127.0.0.1
HostKey $TB_SSH/host_key
PidFile $TB_SSH/sshd.pid
AuthorizedKeysFile $TB_SSH/authorized_keys
StrictModes no
UsePAM no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
PubkeyAcceptedAlgorithms ecdsa-sha2-nistp256,ssh-ed25519
AllowUsers $(id -un)
ForceCommand $TB_SSH/session.sh
PermitUserEnvironment no
PrintMotd no
LogLevel ERROR
CFG

# 4. sshd (on loopback only), as the current user
if [ -f "$TB_SSH/sshd.pid" ] && kill -0 "$(cat "$TB_SSH/sshd.pid")" 2>/dev/null; then :; else
  rm -f "$TB_SSH/sshd.pid"
  /usr/sbin/sshd -f "$TB_SSH/sshd_config" -E "$TB/log/sshd.log"
  i=0; while [ ! -f "$TB_SSH/sshd.pid" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
fi
echo "TB=$TB"
echo "HOST=127.0.0.1"
echo "PORT=$TB_PORT"
echo "USER=$(id -un)"
echo "CLIENT_KEY=$TB_SSH/client_key"
echo "HOST_KEY_PUB=$TB_SSH/host_key.pub"
echo "OTHER_HOST_KEY_PUB=$TB_SSH/other_host_key.pub"
echo "TB_HOME=$TB_HOME"
