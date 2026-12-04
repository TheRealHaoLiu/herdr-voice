# hooks: finding a terminal's program and configuration folder, and checking, fixing and removing the hook.
. "$TESTS/lib.sh"

HOOKS() { OUT=$("$SHELL_UNDER_TEST" "$HERDR_VOICE_DIR/hooks" "$@" 2>"$CASE_DIR/stderr"); RC=$?; ERR=$(cat "$CASE_DIR/stderr"); }
# app_status <app> [pid]: a canned `hc get` for t7 with that program in front
app_status() {
  _f=; [ -z "${2:-}" ] || _f=",\"foreground\":{\"argv\":[\"x\"],\"cwd\":\"/x\",\"name\":\"x\",\"pid\":$2}"
  printf '%s' "{\"address\":\"t7\",\"argv\":[\"/bin/zsh\"]$_f,\"status\":{\"app\":\"$1\",\"state\":\"idle\"},\"state\":\"live\"}" > "$STUB/get.json"
}
# a process whose environment names a configuration folder, as an agent's would. On Linux hooks reads it from /proc.
# macOS's ps shows no environment for Apple's own programs (sleep among them), so there a stand-in ps answers for
# these processes as the real one does for an agent's: the command, then the environment, space-separated.
PIDS=; export PS_ENV_DIR="$CASE_DIR/psenv"; mkdir -p "$PS_ENV_DIR"
cat > "$BIN/ps" <<'PSEOF'
#!/bin/sh
for a; do last=$a; done
cat "$PS_ENV_DIR/$last" 2>/dev/null
PSEOF
chmod 755 "$BIN/ps"
agent() { env "$@" sleep 60 & PIDS="$PIDS $!"; LAST=$!; echo "sleep 60 OTHER=1 $*" > "$PS_ENV_DIR/$LAST"; sleep 0.2; }
trap 'for p in $PIDS; do kill "$p" 2>/dev/null; done' EXIT
mode() { stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1"; }
pyget() { python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print($2)" "$1"; }

fresh_hear home
CMD="[ -x ~/h$N/say ] && ~/h$N/say --forgot >/dev/null 2>&1; exit 0"
W="$HOME/claude-work"; mkdir -p "$W"
cat > "$W/settings.json" <<EOF
{
  "model": "opus",
  "hooks": {
    "PreToolUse": [ { "matcher": "Bash", "hooks": [ { "type": "command", "command": "guard.sh" } ] } ],
    "SessionStart": [ { "matcher": "startup", "hooks": [ { "type": "command", "command": "herdr-state.sh" } ] } ],
    "PostCompact": [ { "matcher": "manual|auto", "hooks": [ { "type": "command", "command": "[ -x ~/.local/share/herdr-voice/say ] && ~/.local/share/herdr-voice/say --forgot >/dev/null 2>&1; exit 0" } ] } ]
  }
}
EOF
chmod 644 "$W/settings.json"
ORIG=$(cat "$W/settings.json")

echo "the terminal's program, and its folder from the process's environment"
agent CLAUDE_CONFIG_DIR="$W"; app_status claude-code "$LAST"
HOOKS --terminal t7
check "status" "0" "$RC"
check "an older voice hook" "old claude-code $W/settings.json env" "$OUT"
check "check changes nothing" "$ORIG" "$(cat "$W/settings.json")"
check "it asked herdr-core about t7" "--json|t7" "$(callargs get 1)"

echo "--diff shows the change and makes none"
HOOKS --terminal t7 --diff
check "status" "0" "$RC"
case $OUT in *'+    "SessionStart"'*|*'"^(startup|clear|compact)$"'*) ok;; *) bad "the diff adds the hook [$OUT]";; esac
case $OUT in *'-    "PostCompact"'*) ok;; *) bad "the diff takes out the old one";; esac
check "diff changes nothing" "$ORIG" "$(cat "$W/settings.json")"

echo "--fix puts it in place, keeps the rest, and keeps a copy"
HOOKS --terminal t7 --fix
check "status" "0" "$RC"
set -- $OUT
check "word" "fixed" "$1"; check "program" "claude-code" "$2"; check "file" "$W/settings.json" "$3"
case $4 in "$W/settings.json.bak-herdr-voice-"*) ok;; *) bad "backup name [$4]";; esac
check "the copy is the old file" "$ORIG" "$(cat "$4" 2>/dev/null)"
check "mode kept" "644" "$(mode "$W/settings.json")"
check "other settings kept" "opus" "$(pyget "$W/settings.json" 'd["model"]')"
check "PreToolUse kept" "guard.sh" "$(pyget "$W/settings.json" 'd["hooks"]["PreToolUse"][0]["hooks"][0]["command"]')"
check "the other SessionStart group kept, first" "herdr-state.sh" "$(pyget "$W/settings.json" 'd["hooks"]["SessionStart"][0]["hooks"][0]["command"]')"
check "the voice group" "^(startup|clear|compact)$|command|$CMD" "$(pyget "$W/settings.json" '"|".join([d["hooks"]["SessionStart"][1]["matcher"], d["hooks"]["SessionStart"][1]["hooks"][0]["type"], d["hooks"]["SessionStart"][1]["hooks"][0]["command"]])')"
check "PostCompact gone" "False" "$(pyget "$W/settings.json" '"PostCompact" in d["hooks"]')"
check "one voice hook in the file" "1" "$(grep -c 'say --forgot' "$W/settings.json")"
HOOKS --terminal t7
check "now ok" "ok claude-code $W/settings.json env" "$OUT"
HOOKS --terminal t7 --fix
check "fixing again changes nothing" "unchanged claude-code $W/settings.json" "$OUT"
HOOKS --terminal t7 --diff
check "and shows no diff" "" "$OUT"
check "one copy only" "1" "$(ls "$W" | grep -c 'bak-herdr-voice')"

echo "--remove takes it out and leaves the rest"
HOOKS --terminal t7 --remove
case $OUT in "removed claude-code $W/settings.json $W/settings.json.bak-herdr-voice-"*) ok;; *) bad "removed [$OUT]";; esac
check "no voice hook" "0" "$(grep -c 'say --forgot' "$W/settings.json")"
check "the other SessionStart group stays" "herdr-state.sh" "$(pyget "$W/settings.json" 'd["hooks"]["SessionStart"][0]["hooks"][0]["command"]')"
HOOKS --terminal t7
check "then missing" "missing claude-code $W/settings.json env" "$OUT"
HOOKS --terminal t7 --remove
check "removing again changes nothing" "unchanged claude-code $W/settings.json" "$OUT"

echo "a process without the variable: the program's default folder"
agent FOO=1; app_status claude-code "$LAST"
HOOKS --terminal t7
check "no folder: nothing to do there" "no-config claude-code $HOME/.claude default" "$OUT"
mkdir -p "$HOME/.claude"
HOOKS --terminal t7
check "a folder without settings.json" "missing claude-code $HOME/.claude/settings.json default" "$OUT"
HOOKS --terminal t7 --fix
check "a new file, no copy" "fixed claude-code $HOME/.claude/settings.json -" "$OUT"
check "new file mode" "600" "$(mode "$HOME/.claude/settings.json")"
check "it holds the hook" "$CMD" "$(pyget "$HOME/.claude/settings.json" 'd["hooks"]["SessionStart"][0]["hooks"][0]["command"]')"
app_status claude-code
HOOKS --terminal t7
check "no process id: the default too" "ok claude-code $HOME/.claude/settings.json default" "$OUT"

echo "codex: its own file and variable"
C="$HOME/codex-home"; mkdir -p "$C"
agent CODEX_HOME="$C"; app_status codex "$LAST"
HOOKS --terminal t7
check "codex missing" "missing codex $C/hooks.json env" "$OUT"
HOOKS --terminal t7 --fix
check "codex fixed" "fixed codex $C/hooks.json -" "$OUT"
check "codex hook" "^(startup|clear|compact)$" "$(pyget "$C/hooks.json" 'd["hooks"]["SessionStart"][0]["matcher"]')"
HOOKS --terminal t7
check "codex ok" "ok codex $C/hooks.json env" "$OUT"

echo "programs without a hook, and terminals without a program"
app_status opencode 1
HOOKS --terminal t7
check "opencode" "no-hooks opencode" "$OUT"
app_status nosuchprogram 1
HOOKS --terminal t7
check "unknown program" "no-hooks nosuchprogram" "$OUT"
printf '%s' '{"address":"t7","status":null,"state":"live"}' > "$STUB/get.json"
HOOKS --terminal t7
check "no program" "no-agent" "$OUT"
app_status '../evil' 1
HOOKS --terminal t7
check "an odd program name is no program" "no-agent" "$OUT"

echo "a folder given by hand"
G="$HOME/given"; mkdir -p "$G"
HOOKS --program claude-code --config "$G"
check "given" "missing claude-code $G/settings.json given" "$OUT"
HOOKS --program claude-code --config "~/given"
check "~ is the home folder" "missing claude-code $G/settings.json given" "$OUT"
HOOKS --program claude-code --config "relative/dir"
check "a relative folder is wrong use" "2" "$RC"

echo "a file that is not JSON is not touched"
printf '{ not json' > "$G/settings.json"
HOOKS --program claude-code --config "$G" --fix
check "status 3" "3" "$RC"
case $ERR in *"not JSON"*) ok;; *) bad "says so [$ERR]";; esac
check "untouched" "{ not json" "$(cat "$G/settings.json")"
printf '[1,2]' > "$G/settings.json"
HOOKS --program claude-code --config "$G" --check
check "not an object: status 3" "3" "$RC"

echo "wrong use"
HOOKS
check "nothing given" "2" "$RC"
HOOKS --terminal t7 --program codex
check "terminal and program" "2" "$RC"
HOOKS --program codex
check "program without folder" "2" "$RC"
HOOKS --terminal 'a b'
check "odd terminal id" "2" "$RC"
echo 1 > "$STUB/get.rc"
HOOKS --terminal t7
check "herdr-core does not answer: 3" "3" "$RC"
rm -f "$STUB/get.rc"

echo "a data folder outside the home folder names say by its full path"
fresh_hear
mkdir -p "$HOME/abs"
HOOKS --program claude-code --config "$HOME/abs" --fix
check "full path" "[ -x $HERDR_VOICE_DIR/say ] && $HERDR_VOICE_DIR/say --forgot >/dev/null 2>&1; exit 0" "$(pyget "$HOME/abs/settings.json" 'd["hooks"]["SessionStart"][0]["hooks"][0]["command"]')"

finish
