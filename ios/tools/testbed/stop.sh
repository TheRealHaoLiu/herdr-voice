#!/bin/sh
# Stop the isolated herdr-core and the loopback sshd. Only the test bed's own; the
# the real account's core is never addressed (every hc call runs in the scrubbed test environment).
set -u
D="$(cd "$(dirname "$0")" && pwd)"
. "$D/env.sh"
if [ -f "$TB_SSH/sshd.pid" ]; then
  pid=$(cat "$TB_SSH/sshd.pid")
  # only kill it if it really is our sshd
  case "$(ps -p "$pid" -o command= 2>/dev/null)" in *"$TB_SSH/sshd_config"*) kill "$pid" 2>/dev/null;; esac
  rm -f "$TB_SSH/sshd.pid"
fi
if tb_core_up; then
  tb_env "$HC_REAL" server stop >/dev/null 2>&1
fi
echo "testbed stopped"
