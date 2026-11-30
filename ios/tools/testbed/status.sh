#!/bin/sh
# Print whether the test bed's sshd and core are up.
D="$(cd "$(dirname "$0")" && pwd)"
. "$D/env.sh"
if [ -f "$TB_SSH/sshd.pid" ] && kill -0 "$(cat "$TB_SSH/sshd.pid")" 2>/dev/null; then echo "sshd: up (port $TB_PORT)"; else echo "sshd: down"; fi
if tb_core_up; then tb_env "$HC_REAL" server status 2>&1 | head -c 300; echo; else echo "core: down"; fi
