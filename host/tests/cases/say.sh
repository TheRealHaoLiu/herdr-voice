# say: the record, trimming, locking, the six forms. Carried over from the first version, plus ECHO and the data directory.
. "$TESTS/lib.sh"
echo "seq counts up per thread"
fresh; export HC_TERMINAL_ID=t1
say "one"; say "two"; say "three"
check seqs "1 2 3" "$(cut -f1 "$(rec t1)" | tr '\n' ' ' | sed 's/ $//')"
check words "one two three" "$(cut -f6 "$(rec t1)" | tr '\n' ' ' | sed 's/ $//')"
check who "agent" "$(cut -f3 "$(rec t1)" | sort -u)"
check device "-" "$(cut -f4 "$(rec t1)" | sort -u)"
check file "-" "$(cut -f5 "$(rec t1)" | sort -u)"
check "six fields" "6" "$(awk -F '\t' '{print NF}' "$(rec t1)" | sort -u)"
HC_TERMINAL_ID=t2 say "other"
check "other thread starts at 1" "1" "$(cut -f1 "$(rec t2)")"
check "first thread untouched" "3" "$(wc -l < "$(rec t1)" | tr -d ' ')"
t=$(cut -f2 "$(rec t1)" | head -1); now=$(date +%s)
[ $((now - t)) -lt 5 ] && [ "$t" -le "$now" ] && ok || bad "timestamp is unix seconds ($t vs $now)"

echo "trimming to KEEP; seq never restarts"
fresh; export HC_TERMINAL_ID=t1; printf 'KEEP=3\nDAYS=0\n' > "$HERDR_VOICE_DIR/config"
for i in 1 2 3 4 5; do say "line $i"; done
check kept "3 4 5" "$(cut -f1 "$(rec t1)" | tr '\n' ' ' | sed 's/ $//')"
say "line 6"
check "seq goes on" "4 5 6" "$(cut -f1 "$(rec t1)" | tr '\n' ' ' | sed 's/ $//')"
check "newest text kept" "line 6" "$(tail -n 1 "$(rec t1)" | cut -f6)"

echo "KEEP=1 keeps only the newest"
fresh; export HC_TERMINAL_ID=t1; printf 'KEEP=1\n' > "$HERDR_VOICE_DIR/config"
say a; say b; say c
check "one line" "3" "$(cat "$(rec t1)" | cut -f1)"

echo "dropping lines older than DAYS"
fresh; export HC_TERMINAL_ID=t1; printf 'KEEP=50\nDAYS=2\n' > "$HERDR_VOICE_DIR/config"
mkdir -p "$HERDR_VOICE_DIR/threads"; now=$(date +%s)
{ printf '1\t%s\tagent\t-\t-\told\n' $((now - 3*86400)); printf '2\t%s\tme\tdev1\t-\tolder-still\n' $((now - 9*86400)); printf '3\t%s\tagent\t-\t-\trecent\n' $((now - 3600)); } > "$(rec t1)"
say "new"
check "old dropped" "3 4" "$(cut -f1 "$(rec t1)" | tr '\n' ' ' | sed 's/ $//')"
echo "all old: the record empties but seq goes on"
fresh; export HC_TERMINAL_ID=t1; printf 'DAYS=1\n' > "$HERDR_VOICE_DIR/config"; mkdir -p "$HERDR_VOICE_DIR/threads"
printf '7\t%s\tagent\t-\t-\tancient\n' $((now - 5*86400)) > "$(rec t1)"
say "fresh"
check "seq continues" "8" "$(cut -f1 "$(rec t1)")"
say "again"
check "and on" "8 9" "$(cut -f1 "$(rec t1)" | tr '\n' ' ' | sed 's/ $//')"

echo "0 means no limit"
fresh; export HC_TERMINAL_ID=t1; printf 'KEEP=0\nDAYS=0\n' > "$HERDR_VOICE_DIR/config"; mkdir -p "$HERDR_VOICE_DIR/threads"
{ i=1; while [ $i -le 60 ]; do printf '%s\t%s\tagent\t-\t-\tx%s\n' $i $((now - 400*86400)) $i; i=$((i+1)); done; } > "$(rec t1)"
say "late"
check "nothing dropped" "61" "$(wc -l < "$(rec t1)" | tr -d ' ')"
check "last seq" "61" "$(tail -n 1 "$(rec t1)" | cut -f1)"

echo "defaults: 50 lines when no config"
fresh; export HC_TERMINAL_ID=t1
i=1; while [ $i -le 53 ]; do say "m$i"; i=$((i+1)); done
check "50 kept" "50" "$(wc -l < "$(rec t1)" | tr -d ' ')"
check "first kept" "4" "$(head -n 1 "$(rec t1)" | cut -f1)"

echo "config ignores junk"
fresh; export HC_TERMINAL_ID=t1; printf 'KEEP=abc\nKEEP=2 ; rm -rf x\nDAYS=\n' > "$HERDR_VOICE_DIR/config"
say a; say b; say c
check "defaults used" "3" "$(wc -l < "$(rec t1)" | tr -d ' ')"

echo "tabs and newlines flattened"
fresh; export HC_TERMINAL_ID=t1
say "a${TAB}b
c${TAB}${TAB}d"
check "one line" "1" "$(wc -l < "$(rec t1)" | tr -d ' ')"
check "six fields" "6" "$(awk -F '\t' '{print NF}' "$(rec t1)")"
check "spaces" "a b c  d" "$(cut -f6 "$(rec t1)")"
say "quote ' \" \$x \\ ü 日本"
check "odd characters kept" "quote ' \" \$x \\ ü 日本" "$(tail -n 1 "$(rec t1)" | cut -f6)"
say one two three
check "several arguments joined" "one two three" "$(tail -n 1 "$(rec t1)" | cut -f6)"
say -- "--not an option"
check "after --" "--not an option" "$(tail -n 1 "$(rec t1)" | cut -f6)"
say "- bullet"
check "leading dash with space" "- bullet" "$(tail -n 1 "$(rec t1)" | cut -f6)"

echo "--show copies the file, refuses one over 10 MB"
fresh; export HC_TERMINAL_ID=t1
printf 'PNGDATA' > "$SCRATCH/pic.png"
say --show "$SCRATCH/pic.png" "look at this"
att=$(cut -f5 "$(rec t1)")
case $att in "$HERDR_VOICE_DIR/files/t1/1-pic.png") ok;; *) bad "attachment path [$att]";; esac
check "copy content" "PNGDATA" "$(cat "$att")"
rm -f "$SCRATCH/pic.png"
check "copy survives original" "PNGDATA" "$(cat "$att")"
check "words" "look at this" "$(cut -f6 "$(rec t1)")"
dd if=/dev/zero of="$SCRATCH/big.bin" bs=1048576 count=10 2>/dev/null
say --show "$SCRATCH/big.bin" "exactly 10 MB" && ok || bad "10 MB exactly is allowed"
dd if=/dev/zero of="$SCRATCH/big.bin" bs=1 count=1 seek=10485760 2>/dev/null   # now 10 MB + 1
before=$(wc -l < "$(rec t1)" | tr -d ' ')
say --show "$SCRATCH/big.bin" "too big" 2>"$SCRATCH/err"; rc=$?
check "refused status" "3" "$rc"
case $(cat "$SCRATCH/err") in *"10 MB"*) ok;; *) bad "error mentions the limit";; esac
check "nothing written" "$before" "$(wc -l < "$(rec t1)" | tr -d ' ')"
check "no stray copy of the refused file" "2" "$(ls "$HERDR_VOICE_DIR/files/t1" | wc -l | tr -d ' ')"
say --show "$SCRATCH/nope.png" "missing" 2>/dev/null; check "missing file refused" "3" "$?"
rm -f "$SCRATCH/big.bin"
# trimmed lines take their picture with them
fresh; export HC_TERMINAL_ID=t1; printf 'KEEP=2\n' > "$HERDR_VOICE_DIR/config"; printf 'x' > "$SCRATCH/p.png"
say --show "$SCRATCH/p.png" "first"; first=$(cut -f5 "$(rec t1)")
say b; say c
[ ! -e "$first" ] && ok || bad "picture of a trimmed line is removed"

echo "--me with --terminal and --device"
fresh; unset HC_TERMINAL_ID
say --me --terminal t9 --device phone-1 "my own words"
check "line" "1	me	phone-1	-	my own words" "$(cut -f1,3- "$(rec t9)")"
say --me --terminal t9 --device phone-2 "second"
check "second seq" "2" "$(tail -n 1 "$(rec t9)" | cut -f1)"
check "device recorded" "phone-2" "$(tail -n 1 "$(rec t9)" | cut -f4)"
export HC_TERMINAL_ID=t3; say --me --terminal t9 --device d "wins over env"
check "--terminal beats env" "3" "$(wc -l < "$(rec t9)" | tr -d ' ')"
[ ! -e "$(rec t3)" ] && ok || bad "env thread untouched"
unset HC_TERMINAL_ID
say --me --terminal t9 "no device"; check "no device is -" "-" "$(tail -n 1 "$(rec t9)" | cut -f4)"
say --device d "agent with device" --terminal t9 2>/dev/null; [ $? != 0 ] && ok || bad "agent cannot claim a device"

echo "errors"
fresh; unset HC_TERMINAL_ID
err=$(say "hello" 2>&1); rc=$?
check "no terminal id status" "2" "$rc"
case $err in *"no terminal id"*) ok;; *) bad "no terminal id message [$err]";; esac
[ ! -e "$HERDR_VOICE_DIR/threads" ] || [ -z "$(ls "$HERDR_VOICE_DIR/threads")" ] && ok || bad "nothing written without terminal id"
say --terminal "../evil" "x" 2>/dev/null; check "path in terminal id refused" "2" "$?"
say --terminal "a/b" "x" 2>/dev/null; check "slash in terminal id refused" "2" "$?"
export HC_TERMINAL_ID=t1
say 2>/dev/null; check "no words" "2" "$?"
say "" 2>/dev/null; check "empty words" "2" "$?"
say --bogus "x" 2>/dev/null; check "unknown option" "2" "$?"
[ ! -e "$(rec t1)" ] && ok || bad "nothing written on errors"
check "no lock left" "0" "$(ls "$HERDR_VOICE_DIR/threads" 2>/dev/null | grep -c lock)"

echo "private permissions"
fresh; export HC_TERMINAL_ID=t1; say "x"
check "record mode" "600" "$(/usr/bin/stat -f %Lp "$(rec t1)" 2>/dev/null || stat -c %a "$(rec t1)")"
check "dir mode" "700" "$(/usr/bin/stat -f %Lp "$HERDR_VOICE_DIR/threads" 2>/dev/null || stat -c %a "$HERDR_VOICE_DIR/threads")"

echo "20 writers at once"
fresh; export HC_TERMINAL_ID=t1; printf 'KEEP=0\nDAYS=0\n' > "$HERDR_VOICE_DIR/config"
i=1; while [ $i -le 20 ]; do ( say "writer $i" ) & i=$((i+1)); done; wait
check "20 lines" "20" "$(wc -l < "$(rec t1)" | tr -d ' ')"
check "distinct consecutive seqs" "$(seq 1 20 | tr '\n' ' ')" "$(cut -f1 "$(rec t1)" | sort -n | tr '\n' ' ')"
check "seq is also ascending in the file" "$(seq 1 20 | tr '\n' ' ')" "$(cut -f1 "$(rec t1)" | tr '\n' ' ')"
check "intact: six fields everywhere" "6" "$(awk -F '\t' '{print NF}' "$(rec t1)" | sort -u)"
check "every writer present" "20" "$(cut -f6 "$(rec t1)" | sort -u | wc -l | tr -d ' ')"
check "no lock or temp left" "0" "$(ls "$HERDR_VOICE_DIR/threads" | grep -c -E 'lock|tmp')"
echo "20 writers with trimming on"
fresh; export HC_TERMINAL_ID=t1; printf 'KEEP=5\nDAYS=0\n' > "$HERDR_VOICE_DIR/config"
i=1; while [ $i -le 20 ]; do ( say "writer $i" ) & i=$((i+1)); done; wait
check "5 newest kept" "16 17 18 19 20" "$(cut -f1 "$(rec t1)" | tr '\n' ' ' | sed 's/ $//')"

echo "a dead lock holder is taken over"
fresh; export HC_TERMINAL_ID=t1
mkdir -p "$HERDR_VOICE_DIR/threads/t1.lock"; echo 99999999 > "$HERDR_VOICE_DIR/threads/t1.lock/pid"
say "after crash"; check "written" "after crash" "$(cut -f6 "$(rec t1)")"

echo "--announce writes the kind announce"
fresh; export HC_TERMINAL_ID=t1
say --announce "I am done"
check "kind" "announce" "$(cut -f3 "$(rec t1)")"
check "words" "I am done" "$(cut -f6 "$(rec t1)")"
check "from is -" "-" "$(cut -f4 "$(rec t1)")"
say "plain after"
check "plain stays agent" "agent" "$(tail -n 1 "$(rec t1)" | cut -f3)"
check "seq goes on" "2" "$(tail -n 1 "$(rec t1)" | cut -f1)"

echo "--to writes into another thread with the caller's id in from"
fresh; export HC_TERMINAL_ID=t1
say --to t2 "hello from t1"
[ ! -e "$(rec t1)" ] && ok || bad "caller's own thread untouched"
check "line" "1	agent	t1	-	hello from t1" "$(cut -f1,3- "$(rec t2)")"
say --to t2 --announce "loud"
check "announce into another thread" "2	announce	t1" "$(tail -n 1 "$(rec t2)" | cut -f1,3,4)"
HC_TERMINAL_ID=t7 say --to t2 "from t7"
check "other caller" "t7" "$(tail -n 1 "$(rec t2)" | cut -f4)"
unset HC_TERMINAL_ID
err=$(say --to t2 "no id of my own" 2>&1); rc=$?
check "no caller id status" "2" "$rc"
case $err in *"terminal id"*) ok;; *) bad "no caller id message [$err]";; esac
check "nothing written without caller id" "3" "$(wc -l < "$(rec t2)" | tr -d ' ')"
export HC_TERMINAL_ID=t1
say --to "../evil" "x" 2>/dev/null; check "path as target refused" "2" "$?"
say --to "a/b" "x" 2>/dev/null; check "slash in target refused" "2" "$?"
say --to "" "x" 2>/dev/null; check "empty target refused" "2" "$?"
err=$(say --to 'a b' "x" 2>&1); case $err in *"bad terminal id"*) ok;; *) bad "bad target message [$err]";; esac
check "still 3 lines" "3" "$(wc -l < "$(rec t2)" | tr -d ' ')"
say --to t2 --me "x" 2>/dev/null; check "--to and --me refused" "2" "$?"
check "no lock left" "0" "$(ls "$HERDR_VOICE_DIR/threads" | grep -c lock)"

echo "KEEP=none: --heard removes what was heard"
fresh; export HC_TERMINAL_ID=t1; printf 'KEEP=none\nDAYS=0\n' > "$HERDR_VOICE_DIR/config"
printf 'x' > "$SCRATCH/h.png"
say "one"; say --show "$SCRATCH/h.png" "two"; say --announce "three"; say --me --terminal t1 --device d "four"; say "five"
two=$(sed -n 2p "$(rec t1)" | cut -f5)
[ -f "$two" ] && ok || bad "attached file exists before"
check "none keeps every line" "5" "$(wc -l < "$(rec t1)" | tr -d ' ')"
say --heard 3 --terminal t1; check "heard status" "0" "$?"
check "later lines kept" "4 5" "$(cut -f1 "$(rec t1)" | tr '\n' ' ' | sed 's/ $//')"
[ ! -e "$two" ] && ok || bad "attached file removed with its line"
say --heard 3 --terminal t1; check "again changes nothing" "4 5" "$(cut -f1 "$(rec t1)" | tr '\n' ' ' | sed 's/ $//')"
say --heard 5 --terminal t1
check "record empty" "0" "$(wc -c < "$(rec t1)" | tr -d ' ')"
say "six"
check "seq goes on after emptying" "6" "$(cut -f1 "$(rec t1)")"
say --heard 99 --terminal t1
say "seven"
check "seq goes on after heard past the end" "7" "$(tail -n 1 "$(rec t1)" | cut -f1)"
unset HC_TERMINAL_ID
say --heard 1 --terminal t-none 2>/dev/null; check "heard on a missing record is fine" "0" "$?"
say --heard abc --terminal t1 2>/dev/null; check "bad seq refused" "2" "$?"
say --heard 3 2>/dev/null; check "heard needs a terminal" "2" "$?"
say --heard 3 --terminal t1 "words" 2>/dev/null; check "heard takes no words" "2" "$?"
echo "KEEP=none: DAYS still applies and no count limit"
fresh; export HC_TERMINAL_ID=t1; printf 'KEEP=none\nDAYS=2\n' > "$HERDR_VOICE_DIR/config"; mkdir -p "$HERDR_VOICE_DIR/threads"
{ i=1; while [ $i -le 70 ]; do printf '%s\t%s\tagent\t-\t-\tx%s\n' $i $((now - 3600)) $i; i=$((i+1)); done; printf '71\t%s\tagent\t-\t-\told\n' $((now - 5*86400)); } > "$(rec t1)"
say "late"
check "70 recent kept, old dropped, new added" "71" "$(wc -l < "$(rec t1)" | tr -d ' ')"
check "last seq" "72" "$(tail -n 1 "$(rec t1)" | cut -f1)"

echo "numeric KEEP: --heard removes nothing"
fresh; export HC_TERMINAL_ID=t1; printf 'KEEP=10\nDAYS=0\n' > "$HERDR_VOICE_DIR/config"
say a; say b; say c
say --heard 3 --terminal t1; check "status" "0" "$?"
check "all still there" "1 2 3" "$(cut -f1 "$(rec t1)" | tr '\n' ' ' | sed 's/ $//')"
fresh; export HC_TERMINAL_ID=t1
say a; say b; say --heard 2 --terminal t1
check "no config: nothing removed" "2" "$(wc -l < "$(rec t1)" | tr -d ' ')"
fresh; export HC_TERMINAL_ID=t1; printf 'KEEP=0\n' > "$HERDR_VOICE_DIR/config"
say a; say --heard 1 --terminal t1
check "KEEP=0 (no limit) removes nothing" "1" "$(wc -l < "$(rec t1)" | tr -d ' ')"

echo "a record written by the first version is read, appended to and trimmed"
fresh; export HC_TERMINAL_ID=t1; printf 'KEEP=4\nDAYS=0\n' > "$HERDR_VOICE_DIR/config"; mkdir -p "$HERDR_VOICE_DIR/threads"
{ printf '1\t%s\tagent\t-\t-\tfirst agent line\n' $((now - 90)); printf '2\t%s\tme\tphone-1\t-\tmy words\n' $((now - 80));
  printf '3\t%s\tagent\t-\t-\tsecond agent line\n' $((now - 70)); } > "$(rec t1)"
say --announce "new kind"
check "appended after old lines" "1 2 3 4" "$(cut -f1 "$(rec t1)" | tr '\n' ' ' | sed 's/ $//')"
check "old lines intact" "me	phone-1	-	my words" "$(sed -n 2p "$(rec t1)" | cut -f3-6)"
say "fifth"
check "trimmed to KEEP, oldest first" "2 3 4 5" "$(cut -f1 "$(rec t1)" | tr '\n' ' ' | sed 's/ $//')"
check "six fields" "6" "$(awk -F '\t' '{print NF}' "$(rec t1)" | sort -u)"

echo "--help lists every form"
fresh; out=$(say --help 2>&1); rc=$?
check "help status" "0" "$rc"
for form in '--show' '--announce' '--to' '--me' '--heard' '--terminal' '--device'; do
  case $out in *"$form"*) ok;; *) bad "help lists $form";; esac
done
[ ! -e "$HERDR_VOICE_DIR/threads" ] || [ -z "$(ls "$HERDR_VOICE_DIR/threads" 2>/dev/null)" ] && ok || bad "help writes nothing"

echo "Chinese passes through unharmed"
fresh; export HC_TERMINAL_ID=t1
MIXED='The boss is called 七杀, you meet him in 第三章。（全角）'
say "$MIXED"
check "mixed line is read back character for character" "$MIXED" "$(cut -f6 "$(rec t1)")"
say "只有中文"
check "a Chinese-only line" "只有中文" "$(cut -f6 "$(rec t1)" | sed -n 2p)"
say --announce "公告 now"
check "an announcement with Chinese" "公告 now" "$(cut -f6 "$(rec t1)" | sed -n 3p)"
check "its kind is kept" "announce" "$(cut -f3 "$(rec t1)" | sed -n 3p)"


echo "ECHO=1 prints the words back; the default prints nothing"
fresh; export HC_TERMINAL_ID=t1
check "default prints nothing" "" "$(say "quiet words")"
printf 'ECHO=0\n' > "$HERDR_VOICE_DIR/config"
check "ECHO=0 prints nothing" "" "$(say "still quiet")"
printf 'ECHO=1\n' > "$HERDR_VOICE_DIR/config"
check "plain" "hello there" "$(say "hello there")"
check "several arguments" "one two" "$(say one two)"
printf 'x' > "$SCRATCH/e.png"
check "--show" "see this" "$(say --show "$SCRATCH/e.png" "see this")"
check "--announce" "all done" "$(say --announce "all done")"
check "--to" "over there" "$(say --to t2 "over there")"
check "--to --announce" "loud over there" "$(say --to t2 --announce "loud over there")"
check "--me prints nothing" "" "$(say --me --terminal t1 --device d "my words")"
check "--heard prints nothing" "" "$(say --heard 1 --terminal t1)"
check "echo with tabs flattened" "a b" "$(say "a${TAB}b")"
check "the record is the same with ECHO" "hello there" "$(sed -n 3p "$(rec t1)" | cut -f6)"
printf 'ECHO=1\nKEEP=1\n' > "$HERDR_VOICE_DIR/config"
say "trimmed" >/dev/null; check "ECHO next to KEEP" "1" "$(wc -l < "$(rec t1)" | tr -d ' ')"
printf 'ECHO=yes\n' > "$HERDR_VOICE_DIR/config"
check "junk ECHO is off" "" "$(say "junk")"
say "" 2>/dev/null >"$SCRATCH/o"; check "an error prints nothing on stdout" "0" "$(wc -c < "$SCRATCH/o" | tr -d ' ')"

echo "the data directory defaults to the folder say lives in"
N=$((N+1)); D="$CASE_DIR/own$N"; mkdir -p "$D"; cp "$SAY" "$D/say"; chmod 700 "$D/say"
unset HERDR_VOICE_DIR
HC_TERMINAL_ID=t4 "$SHELL_UNDER_TEST" "$D/say" "next to me"
[ -s "$D/threads/t4.tsv" ] && ok || bad "record next to the script"
check "words" "next to me" "$(cut -f6 "$D/threads/t4.tsv")"
printf 'KEEP=1\n' > "$D/config"
HC_TERMINAL_ID=t4 "$D/say" "second"
check "config next to the script is read" "1" "$(wc -l < "$D/threads/t4.tsv" | tr -d ' ')"
check "nothing under HOME" "0" "$(find "$HOME" -type f | wc -l | tr -d ' ')"
(cd "$D" && HC_TERMINAL_ID=t4 "$SHELL_UNDER_TEST" say "from inside" ) && check "run from its own folder" "3" "$(tail -n 1 "$D/threads/t4.tsv" | cut -f1)"
(cd "$HOME" && HC_TERMINAL_ID=t4 "$SHELL_UNDER_TEST" "../own$N/say" "by a relative path") && check "run by a relative path" "4" "$(tail -n 1 "$D/threads/t4.tsv" | cut -f1)"
N2=$N; N=$((N+1)); D2="$CASE_DIR/own$N"; mkdir -p "$D2"; cp "$SAY" "$D2/say"
HERDR_VOICE_DIR="$D" HC_TERMINAL_ID=t4 "$SHELL_UNDER_TEST" "$D2/say" "env wins"
[ ! -e "$D2/threads" ] && ok || bad "HERDR_VOICE_DIR wins over the script folder"
check "env dir used" "env wins" "$(tail -n 1 "$D/threads/t4.tsv" | cut -f6)"

echo "the header and help do not name the old design file"
case $(head -n 3 "$SAY") in *CONTRACT.md*) ok;; *) bad "header points at CONTRACT.md";; esac
case $(cat "$SAY") in *DESIGN.md*) bad "no DESIGN.md left";; *) ok;; esac

echo "control characters are dropped, printable text and UTF-8 are kept"
fresh; export HC_TERMINAL_ID=t1
say "$(printf 'a\033[31mred\033[0m \007bell \001x \177del caf\303\251 \342\202\254 tab\there')"
check "escape sequences and other controls are gone" "a[31mred[0m bell x del café € tab here" "$(cut -f6 "$(rec t1)")"
check "the record is one line" "1" "$(wc -l < "$(rec t1)" | tr -d ' ')"
LC_ALL=C say "$(printf 'z\033]0;title\007y')"
check "also in the C locale" "z]0;titley" "$(tail -n 1 "$(rec t1)" | cut -f6)"

echo "a lock left without a pid is broken"
T0=$(date +%s)
fresh; export HC_TERMINAL_ID=t1
mkdir -p "$HERDR_VOICE_DIR/threads/t1.lock"
say "after an empty lock" || bad "say failed on an empty lock directory"
check "written" "after an empty lock" "$(cut -f6 "$(rec t1)")"
[ $(( $(date +%s) - T0 )) -le 10 ] && ok || bad "took more than 10 seconds"
check "no lock left" "0" "$(ls "$HERDR_VOICE_DIR/threads" | grep -c lock)"
: > "$HERDR_VOICE_DIR/threads/t1.lock"
say "empty lock file" && check "empty lock file" "empty lock file" "$(tail -n 1 "$(rec t1)" | cut -f6)" || bad "empty lock file"
check "no lock or helper file left" "0" "$(ls "$HERDR_VOICE_DIR/threads" | grep -c -E 'lock|\.t\.|brk')"

echo "a lock left by a dead process is broken"
fresh; export HC_TERMINAL_ID=t1; mkdir -p "$HERDR_VOICE_DIR/threads"
echo 99999999 > "$HERDR_VOICE_DIR/threads/t1.lock"
say "dead holder, lock file" && check "lock file" "dead holder, lock file" "$(cut -f6 "$(rec t1)")" || bad "lock file"
mkdir -p "$HERDR_VOICE_DIR/threads/t1.lock"; echo 99999999 > "$HERDR_VOICE_DIR/threads/t1.lock/pid"
say "dead holder, lock dir" && check "lock dir" "dead holder, lock dir" "$(tail -n 1 "$(rec t1)" | cut -f6)" || bad "lock dir"
check "no lock or helper file left" "0" "$(ls "$HERDR_VOICE_DIR/threads" | grep -c -E 'lock|\.t\.|brk')"
echo 99999999 > "$HERDR_VOICE_DIR/threads/t1.lock.brk.99999999"
echo 99999999 > "$HERDR_VOICE_DIR/threads/t1.lock"
say "dead holder and a dead breaker" && check "a claim left by a dead breaker does not block" "dead holder and a dead breaker" "$(tail -n 1 "$(rec t1)" | cut -f6)" || bad "dead breaker"

echo "a lock held by a live process is waited for"
fresh; export HC_TERMINAL_ID=t1; mkdir -p "$HERDR_VOICE_DIR/threads"
sleep 3 & holder=$!
echo $holder > "$HERDR_VOICE_DIR/threads/t1.lock"
T0=$(date +%s)
( say "waited" ) & sp=$!
sleep 1
check "nothing written while the holder lives" "0" "$([ -s "$(rec t1)" ] && echo 1 || echo 0)"
wait $sp; check "say succeeded after the holder was gone" "0" "$?"
check "written" "waited" "$(cut -f6 "$(rec t1)")"
[ $(( $(date +%s) - T0 )) -ge 2 ] && ok || bad "say did not wait for the holder"
wait $holder 2>/dev/null
mkdir -p "$HERDR_VOICE_DIR/threads/t1.lock"; sleep 2 & holder=$!; echo $holder > "$HERDR_VOICE_DIR/threads/t1.lock/pid"
( say "waited for a directory lock" ) & sp=$!
sleep 1
check "a live directory holder is respected" "1" "$(wc -l < "$(rec t1)" | tr -d ' ')"
wait $sp; check "then it goes" "waited for a directory lock" "$(tail -n 1 "$(rec t1)" | cut -f6)"
wait $holder 2>/dev/null

echo "thirty calls at once on one thread: every line, distinct increasing seq"
fresh; export HC_TERMINAL_ID=t1; mkdir -p "$HERDR_VOICE_DIR/threads"; printf 'KEEP=0\nDAYS=0\n' > "$HERDR_VOICE_DIR/config"
RCS="$CASE_DIR/rcs$N"; mkdir -p "$RCS"
i=1; while [ $i -le 36 ]; do ( say "burst $i"; echo $? > "$RCS/$i" ) & i=$((i+1)); done; wait
check "every call succeeded" "0" "$(cat "$RCS"/* | grep -vc '^0$')"
check "36 lines" "36" "$(wc -l < "$(rec t1)" | tr -d ' ')"
check "seq is 1..36 in order" "$(seq 1 36 | tr '\n' ' ')" "$(cut -f1 "$(rec t1)" | tr '\n' ' ')"
check "every words once" "36" "$(cut -f6 "$(rec t1)" | sort -u | wc -l | tr -d ' ')"
check "no lock or helper file left" "0" "$(ls "$HERDR_VOICE_DIR/threads" | grep -c -E 'lock|\.t\.|brk|tmp')"
echo "many calls at once against a dead lock: one breaks it, none is lost"
fresh; export HC_TERMINAL_ID=t1; mkdir -p "$HERDR_VOICE_DIR/threads"; printf 'KEEP=0\nDAYS=0\n' > "$HERDR_VOICE_DIR/config"
RCS="$CASE_DIR/rcs$N"; mkdir -p "$RCS"
echo 99999999 > "$HERDR_VOICE_DIR/threads/t1.lock"
i=1; while [ $i -le 16 ]; do ( say "dead $i"; echo $? > "$RCS/$i" ) & i=$((i+1)); done; wait
check "every call succeeded" "0" "$(cat "$RCS"/* | grep -vc '^0$')"
check "16 lines" "16" "$(wc -l < "$(rec t1)" | tr -d ' ')"
check "seq 1..16" "$(seq 1 16 | tr '\n' ' ')" "$(cut -f1 "$(rec t1)" | tr '\n' ' ')"
mkdir -p "$HERDR_VOICE_DIR/threads/t1.lock"
rm -f "$RCS"/*; i=1; while [ $i -le 8 ]; do ( say "blank $i"; echo $? > "$RCS/$i" ) & i=$((i+1)); done; wait
check "against an empty lock directory too" "24" "$(wc -l < "$(rec t1)" | tr -d ' ')"
check "seq 1..24" "$(seq 1 24 | tr '\n' ' ')" "$(cut -f1 "$(rec t1)" | tr '\n' ' ')"

finish
