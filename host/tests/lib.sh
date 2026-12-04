# Shared helpers for the case files. Sourced by each case file under the shell being tested.
# Needs CASE_DIR (a fresh temp directory), TESTS, HOST and SHELL_UNDER_TEST from run.sh.
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); }
bad()  { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }
check() { # check <name> <expected> <actual>
  if [ "$2" = "$3" ]; then ok; else bad "$1: expected [$2] got [$3]"; fi
}
finish() {
  echo "  $SHELL_UNDER_TEST: $PASS checks passed, $FAIL failed"
  echo "$PASS $FAIL" > "$CASE_DIR/result"
  [ $FAIL = 0 ]
}
case $CASE_DIR in */hvtest.*) ;; *) echo "bad CASE_DIR" >&2; exit 1;; esac
export HOME="$CASE_DIR/home"; mkdir -p "$HOME"
SCRATCH=$CASE_DIR
BIN="$CASE_DIR/bin"; mkdir -p "$BIN"
cp "$TESTS/hc-stub" "$BIN/hc"; chmod 755 "$BIN/hc"
PATH="$BIN:${HV_TOOLS:-/usr/bin:/bin:/usr/sbin:/sbin}"; export PATH
unset HC_TERMINAL_ID HERDR_VOICE_DIR
export HERDR_VOICE_PAUSE=0
TAB=$(printf '\t')
SAY="$HOST/say"
N=0

# fresh: a new data directory for a case (not installed, only say is used from the source)
fresh() {
  N=$((N+1)); export HERDR_VOICE_DIR="$CASE_DIR/d$N"; mkdir -p "$HERDR_VOICE_DIR"
  unset HC_TERMINAL_ID
  guard
}
guard() {
  case $HERDR_VOICE_DIR in "$CASE_DIR"/*) ;; *) echo "data dir outside the case directory: $HERDR_VOICE_DIR" >&2; exit 1;; esac
  case $HERDR_VOICE_DIR in *"/.local/share/herdr-voice"*) echo "live installation path" >&2; exit 1;; esac
}
say() { "$SHELL_UNDER_TEST" "$SAY" "$@"; }
rec() { echo "$HERDR_VOICE_DIR/threads/$1.tsv"; }

# fresh_hear: a data directory with everything installed in it, and an empty stub directory
fresh_hear() {
  N=$((N+1)); export HERDR_VOICE_DIR="$CASE_DIR/h$N"; [ "${1:-}" != home ] || export HERDR_VOICE_DIR="$HOME/h$N"
  guard
  "$SHELL_UNDER_TEST" "$HOST/install" "$HERDR_VOICE_DIR" >/dev/null || { echo "install failed" >&2; exit 1; }
  STUB="$CASE_DIR/s$N"; mkdir -p "$STUB"; : > "$STUB/calls"; export HC_STUB_DIR="$STUB"
  HEAR="$HERDR_VOICE_DIR/hear"
}
hear() { "$SHELL_UNDER_TEST" "$HEAR" "$@"; }
# hear_out <args...>: stdout of hear into $OUT, its status into $RC
hear_out() { OUT=$("$SHELL_UNDER_TEST" "$HEAR" "$@" 2>"$CASE_DIR/stderr"); RC=$?; ERR=$(cat "$CASE_DIR/stderr"); }

# put_status <state> [kind] [msg-json-escaped] [app]: a canned `hc get` answer, with ugly fields around
put_status() {
  _st=$1; _kind=$2; _msg=${3:-}; _app=${4:-claude-code}
  _k=; [ -z "$_kind" ] || _k=",\"kind\":\"$_kind\""
  # a fifth argument is the process id of the program in front (hc's "foreground"); none by default
  _f=; [ -z "${5:-}" ] || _f=",\"foreground\":{\"argv\":[\"claude\",\"{\\\"pid\\\":1}\"],\"cwd\":\"/x\",\"name\":\"2.1\",\"pid\":$5}"
  printf '%s' "{\"id\":\"t7\",\"argv\":[\"claude\",\"say \\\"hi\\\" {\\\"status\\\":{\\\"app\\\":\\\"evil\\\",\\\"state\\\":\\\"idle\\\"}}\"]$_f,\"status\":{\"state\":\"$_st\"$_k,\"msg\":\"$_msg\",\"app\":\"$_app\"},\"state\":\"live\",\"cwd\":\"/x\"}" > "$STUB/get.json"
}
# nth_status <n> <state> ...: the same, for the n-th call only
nth_status() { n=$1; shift; cp "$STUB/get.json" "$STUB/get.keep"; put_status "$@"; mv "$STUB/get.json" "$STUB/get.$n.json"; mv "$STUB/get.keep" "$STUB/get.json"; }

# calls: how many times a subcommand was called, and its arguments
ncalls() { grep -c "^@@ $1\$" "$STUB/calls"; }
# callarg <sub> <n> <i>: the i-th argument (1 is the first after the subcommand) of the n-th call of <sub>
callarg() {
  awk -v sub_="$1" -v want="$2" -v idx="$3" '
    /^@@ / { cur = substr($0, 4); if (cur == sub_) c++; ai = 0; next }
    /^==$/ { next }
    /^> / { if (cur == sub_ && c == want) { ai++; if (ai == idx) { print substr($0, 3); exit } } }
  ' "$STUB/calls"
}
# callargs <sub> <n>: all arguments of that call on one line, joined with a bar
callargs() {
  awk -v sub_="$1" -v want="$2" '
    /^@@ / { cur = substr($0, 4); if (cur == sub_) c++; next }
    /^==$/ { next }
    /^> / { if (cur == sub_ && c == want) s = s (s == "" ? "" : "|") substr($0, 3) }
    END { print s }
  ' "$STUB/calls"
}
# the sequence of subcommands called, space separated
callseq() { sed -n 's/^@@ //p' "$STUB/calls" | tr '\n' ' ' | sed 's/ $//'; }
# the text of the (first) send call
sent_text() { callarg send 1 3; }
# expected_instruction <say path as shown> <yes>: the instruction file with its two placeholders filled
expected_instruction() {
  sed -n 1p "$HERDR_VOICE_DIR/instruction" | sed -e "s|{say}|$1|g" -e "s|{yes}|$2|g"
}
