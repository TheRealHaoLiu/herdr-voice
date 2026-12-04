# install: copies the commands and programs; leaves config, threads and files alone.
. "$TESTS/lib.sh"
mode() { /usr/bin/stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1"; }
INSTALL="$HOST/install"
run_install() { "$SHELL_UNDER_TEST" "$INSTALL" "$@"; }

echo "a target is required"
run_install 2>/dev/null; check "no argument" "2" "$?"
run_install "" 2>/dev/null; check "empty argument" "2" "$?"
run_install a b 2>/dev/null; check "two arguments" "2" "$?"

echo "a target path with a space or an odd character is refused"
for odd in "$CASE_DIR/a b" "$CASE_DIR/q'x" "$CASE_DIR/\$x" "$CASE_DIR/a;b" "$CASE_DIR/caf$(printf '\303\251')" "$CASE_DIR/a*" "$CASE_DIR/a
b"; do
  run_install "$odd" >/dev/null 2>"$CASE_DIR/err"; check "[$odd] status" "2" "$?"
  case $(cat "$CASE_DIR/err") in *"letters, digits"*) ok;; *) bad "[$odd] says why";; esac
  [ -e "$odd" ] && bad "[$odd] was created" || ok
done
ls "$CASE_DIR" | grep -q '^a b$' && bad "nothing is made for a refused target" || ok
OKT="$CASE_DIR/ok.dir_1-x+y/~z"
run_install "$OKT" >/dev/null; check "letters digits . _ - + ~ / are fine" "0" "$?"

echo "installing into a new directory"
T="$CASE_DIR/new_dir/inner"
run_install "$T" >/dev/null; check "status" "0" "$?"
for f in say hear hooks instruction programs/claude-code programs/codex programs/opencode; do
  [ -f "$T/$f" ] && ok || bad "$f exists"
done
check "say is the source" "" "$(cmp "$HOST/say" "$T/say" 2>&1)"
check "hear is the source" "" "$(cmp "$HOST/hear" "$T/hear" 2>&1)"
check "instruction is the source" "" "$(cmp "$HOST/instruction" "$T/instruction" 2>&1)"
for p in claude-code codex opencode; do check "$p is the source" "" "$(cmp "$HOST/../programs/$p" "$T/programs/$p" 2>&1)"; done
[ ! -e "$T/programs/README.md" ] && ok || bad "the programs README is not installed"
check "target mode" "700" "$(mode "$T")"
check "say mode" "700" "$(mode "$T/say")"
check "hear mode" "700" "$(mode "$T/hear")"
check "hooks mode" "700" "$(mode "$T/hooks")"
check "hooks is the source" "" "$(cmp "$HOST/hooks" "$T/hooks" 2>&1)"
check "programs dir mode" "700" "$(mode "$T/programs")"
check "no leftovers" "0" "$(find "$T" -name '*.new.*' | wc -l | tr -d ' ')"
[ ! -e "$T/config" ] && [ ! -e "$T/threads" ] && [ ! -e "$T/files" ] && ok || bad "config, threads and files are not created"

echo "running it twice leaves what is there"
mkdir -p "$T/threads" "$T/files/t1"
printf 'KEEP=7\nYES=Zulu\n' > "$T/config"; printf 'line\n' > "$T/threads/t1.tsv"; printf 'pic' > "$T/files/t1/1-x.png"; printf '1-2\n' > "$T/threads/t1.primed"
printf 'extra' > "$T/programs/mine"
run_install "$T" >/dev/null; check "second status" "0" "$?"
check "config kept" "KEEP=7${TAB}YES=Zulu" "$(tr '\n' "$TAB" < "$T/config" | sed "s/${TAB}\$//")"
check "record kept" "line" "$(cat "$T/threads/t1.tsv")"
check "file kept" "pic" "$(cat "$T/files/t1/1-x.png")"
check "marker kept" "1-2" "$(cat "$T/threads/t1.primed")"
check "another program description kept" "extra" "$(cat "$T/programs/mine")"
check "say still the source" "" "$(cmp "$HOST/say" "$T/say" 2>&1)"
echo "an edited installed copy is replaced"
printf '#!/bin/sh\nexit 9\n' > "$T/say"; chmod 755 "$T/say"; printf 'allow=9\n' > "$T/programs/codex"
run_install "$T" >/dev/null
check "say restored" "" "$(cmp "$HOST/say" "$T/say" 2>&1)"
check "mode restored" "700" "$(mode "$T/say")"
check "codex restored" "" "$(cmp "$HOST/../programs/codex" "$T/programs/codex" 2>&1)"
echo "an existing wide-open directory is closed"
W="$CASE_DIR/wide"; mkdir -p "$W"; chmod 755 "$W"
run_install "$W" >/dev/null; check "mode" "700" "$(mode "$W")"

echo "an installed copy is self-contained"
unset HERDR_VOICE_DIR
HC_TERMINAL_ID=t3 "$SHELL_UNDER_TEST" "$T/say" "from the installed say"
check "say writes next to itself" "from the installed say" "$(cut -f6 "$T/threads/t3.tsv")"
STUB="$CASE_DIR/s1"; mkdir -p "$STUB"; : > "$STUB/calls"; export HC_STUB_DIR="$STUB"
put_status idle
"$SHELL_UNDER_TEST" "$T/hear" --terminal t3 "from the installed hear" >"$CASE_DIR/out"
check "hear output" "sent instruction" "$(cat "$CASE_DIR/out")"
check "hear records next to itself" "from the installed hear" "$(tail -n 1 "$T/threads/t3.tsv" | cut -f6)"
check "hear marks next to itself" "1" "$([ -s "$T/threads/t3.primed" ] && echo 1)"
# hear names say by its real path, so a temporary folder reached through a link still matches
TP=$(cd "$T" && pwd -P)
case $(callarg send 1 3) in *"$TP/say \"<spoken words>\""*) ok;; *) bad "the instruction names the installed say [$(callarg send 1 3 | cut -c300-420)]";; esac
check "nothing under HOME" "0" "$(find "$HOME" -type f | wc -l | tr -d ' ')"
(cd "$T" && "$SHELL_UNDER_TEST" hear --terminal t3 "run from its folder" >/dev/null) && check "run from inside its folder" "run from its folder" "$(tail -n 1 "$T/threads/t3.tsv" | cut -f6)"

finish
