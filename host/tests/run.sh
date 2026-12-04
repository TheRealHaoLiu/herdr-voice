#!/bin/sh
# Tests for host/say, host/hear and host/install. Usage: sh host/tests/run.sh
# Every case file under cases/ runs under /bin/sh and, when present, /bin/dash, each in its own
# mktemp -d directory. Nothing outside that directory is written. hear is only ever tested against
# the stub hc in this folder: the real hc is never called.
HERE=$(cd "$(dirname "$0")" && pwd -P) || exit 1
HOST=$(cd "$HERE/.." && pwd -P)

# refuse to run against, or next to, a live installation
case "${HERDR_VOICE_DIR:-}:$HERE:$HOST" in
  *"/.local/share/herdr-voice"*) echo "refusing to run: a path here is inside a live herdr-voice installation" >&2; exit 1;;
esac
for f in say hear hooks install instruction; do
  [ -f "$HOST/$f" ] || { echo "missing $HOST/$f" >&2; exit 1; }
done
unset HERDR_VOICE_DIR HC_TERMINAL_ID HERDR_VOICE_PAUSE

TMPROOT=${TMPDIR:-/tmp}
rc=0; total_pass=0; total_fail=0; total_cases=0
shells=/bin/sh
[ -x /bin/dash ] && shells="$shells /bin/dash"
for sh_bin in $shells; do
  echo "== $sh_bin"
  for c in "$HERE"/cases/*.sh; do
    CASE=$(mktemp -d "$TMPROOT/hvtest.XXXXXX") || { echo "cannot make a temp directory" >&2; exit 1; }
    case $CASE in */hvtest.*) ;; *) echo "odd temp directory $CASE" >&2; exit 1;; esac
    echo "-- $(basename "$c")"
    CASE_DIR=$CASE TESTS=$HERE HOST=$HOST SHELL_UNDER_TEST=$sh_bin "$sh_bin" "$c" || rc=1
    if [ -f "$CASE/result" ]; then
      read -r p f < "$CASE/result"
      total_pass=$((total_pass + p)); total_fail=$((total_fail + f))
    else
      echo "  FAIL: $(basename "$c") did not finish"; total_fail=$((total_fail + 1)); rc=1
    fi
    total_cases=$((total_cases + 1))
    rm -rf "${CASE:?}"
  done
done
echo
echo "$total_cases case files, $total_pass checks passed, $total_fail failed"
[ $rc = 0 ] && echo "ALL PASSED" || echo "FAILURES"
exit $rc
