# hear: the message form, the record, the standing instruction.
. "$TESTS/lib.sh"

echo "a plain message carries the tag, the words and, the first time, the instruction"
fresh_hear; put_status idle
hear_out --terminal t7 --device phone-1 "run the tests"
check "status" "0" "$RC"
check "output" "sent instruction" "$OUT"
check "calls" "get send" "$(callseq)"
INSTR=$(expected_instruction "$HERDR_VOICE_DIR/say" "Oscar Kilo")
check "send args" "--json|t7|[voice] run the tests  $INSTR" "$(callargs send 1)"
check "two spaces before the instruction" "1" "$(sent_text | grep -c 'tests  (Standing instruction, given once: messages starting with \[voice\]')"
check "no stderr" "" "$ERR"
case $INSTR in *"{say}"*|*"{yes}"*) bad "placeholders left in the instruction";; *) ok;; esac
check "the old tag is nowhere" "0" "$(sent_text | grep -c 'herdr voice')"
check "it is one line" "1" "$(sent_text | wc -l | tr -d ' ')"

echo "the record line"
check "one line in the record" "1" "$(wc -l < "$(rec t7)" | tr -d ' ')"
check "who and device and words" "me${TAB}phone-1${TAB}-${TAB}run the tests" "$(cut -f3- "$(rec t7)")"
check "no tag in the record" "0" "$(grep -c 'voice' "$(rec t7)")"
hear_out --terminal t7 "second one"
check "no device is -" "-" "$(tail -n 1 "$(rec t7)" | cut -f4)"
check "seq counts up" "2" "$(tail -n 1 "$(rec t7)" | cut -f1)"

echo "the instruction is sent once"
check "second send has no instruction" "--json|t7|[voice] second one" "$(callargs send 2)"
check "second output" "sent" "$OUT"
marker="$HERDR_VOICE_DIR/threads/t7.primed"
[ -s "$marker" ] && ok || bad "marker written"
hear_out --terminal t7 "third"
check "third has none" "--json|t7|[voice] third" "$(callargs send 3)"
echo "another terminal gets its own"
hear_out --terminal t8 "hello"
case $(callarg send 4 3) in *"(Standing instruction"*) ok;; *) bad "t8 carries the instruction";; esac

echo "the instruction is sent again after the wording changes"
sed -i.bak 's/Answer them out loud\./Answer them out loud, please./' "$HERDR_VOICE_DIR/instruction"; rm -f "$HERDR_VOICE_DIR/instruction.bak"
hear_out --terminal t7 "after the change"
case $(callarg send 5 3) in *"please. Your spoken words"*) ok;; *) bad "changed wording is sent";; esac
check "output says so" "sent instruction" "$OUT"
hear_out --terminal t7 "and once only"
check "then not again" "--json|t7|[voice] and once only" "$(callargs send 6)"

echo "the instruction is sent again after the word for yes changes"
printf 'YES=Whiskey Tango\n' > "$HERDR_VOICE_DIR/config"
hear_out --terminal t7 "new yes"
case $(callarg send 7 3) in *'says "Whiskey Tango" to approve'*|*'says "Whiskey Tango"'*|*'The user says "Whiskey Tango" to approve'*) ok;; *) bad "new yes phrase in the instruction: $(callarg send 7 3 | cut -c1-80)";; esac
hear_out --terminal t7 "same yes"
check "not again" "--json|t7|[voice] same yes" "$(callargs send 8)"
echo "junk in YES is stripped"
printf 'YES=Say "Hi" now; $(rm -rf x) `id` \\ & |\n' > "$HERDR_VOICE_DIR/config"
hear_out --terminal t7 "odd yes"
y=$(callarg send 9 3 | sed -n 's/.*The user says "\([^"]*\)" to approve.*/\1/p')
check "only letters digits spaces hyphen apostrophe" "Say Hi now rm -rf x id" "$y"
printf 'YES=\n' > "$HERDR_VOICE_DIR/config"
hear_out --terminal t7 "empty yes"
case $(callarg send 10 3) in *'"Oscar Kilo"'*) ok;; *) bad "empty YES means the default";; esac
printf "YES=Oh-Kay it's me\n" > "$HERDR_VOICE_DIR/config"
hear_out --terminal t7 "hyphen"
case $(callarg send 11 3) in *"\"Oh-Kay it's me\""*) ok;; *) bad "hyphen and apostrophe kept";; esac

echo "the version is the cksum of the rendered text"
fresh_hear; put_status idle
hear_out --terminal t7 "hi"
want=$(printf '%s' "$(expected_instruction "$HERDR_VOICE_DIR/say" "Oscar Kilo")" | cksum | awk '{print $1 "-" $2}')
check "marker holds the version" "$want" "$(cat "$HERDR_VOICE_DIR/threads/t7.primed")"

echo "a new run of the program in the terminal (a new session) gets the instruction again"
fresh_hear; put_status idle "" "" claude-code 4100
want=$(printf '%s' "$(expected_instruction "$HERDR_VOICE_DIR/say" "Oscar Kilo")" | cksum | awk '{print $1 "-" $2}')
hear_out --terminal t7 "first run"
check "first run output" "sent instruction" "$OUT"
check "marker holds the version and the run" "$want pid=4100" "$(cat "$HERDR_VOICE_DIR/threads/t7.primed")"
hear_out --terminal t7 "same run"
check "same run: not again" "--json|t7|[voice] same run" "$(callargs send 2)"
put_status idle "" "" claude-code 5200
hear_out --terminal t7 "restarted"
check "restarted output" "sent instruction" "$OUT"
case $(callarg send 3 3) in *"(Standing instruction"*) ok;; *) bad "a new run carries the instruction";; esac
hear_out --terminal t7 "restarted again"
check "then once only" "--json|t7|[voice] restarted again" "$(callargs send 4)"
echo "a marker from before runs were told apart is replaced once"
printf '%s\n' "$want" > "$HERDR_VOICE_DIR/threads/t7.primed"
hear_out --terminal t7 "old marker"
check "old marker output" "sent instruction" "$OUT"
check "marker now holds the run" "$want pid=5200" "$(cat "$HERDR_VOICE_DIR/threads/t7.primed")"
echo "without a process id from hc the version alone decides"
put_status idle
hear_out --terminal t7 "no pid"
check "no pid: sent again once" "sent instruction" "$OUT"
hear_out --terminal t7 "no pid again"
check "no pid: then not again" "sent" "$OUT"
check "marker holds the version alone" "$want" "$(cat "$HERDR_VOICE_DIR/threads/t7.primed")"

echo "a failed send does not write the marker"
fresh_hear; put_status idle; echo 1 > "$STUB/send.rc"
hear_out --terminal t7 "will fail"
check "status 3" "3" "$RC"
check "nothing on stdout" "" "$OUT"
case $ERR in *"could not send"*) ok;; *) bad "error says it could not send [$ERR]";; esac
[ ! -e "$HERDR_VOICE_DIR/threads/t7.primed" ] && ok || bad "no marker after a failed send"
rm -f "$STUB/send.rc"
hear_out --terminal t7 "try again"
case $(callarg send 2 3) in *"(Standing instruction"*) ok;; *) bad "the retry carries the instruction";; esac
[ -s "$HERDR_VOICE_DIR/threads/t7.primed" ] && ok || bad "marker after the retry"
echo "a stale marker holding another version is replaced"
echo "999-1" > "$HERDR_VOICE_DIR/threads/t7.primed"
hear_out --terminal t7 "stale"
case $(callarg send 3 3) in *"(Standing instruction"*) ok;; *) bad "stale marker means send again";; esac
want=$(printf "%s" "$(expected_instruction "$HERDR_VOICE_DIR/say" "Oscar Kilo")" | cksum | awk '{print $1 "-" $2}')
check "marker now current" "$want" "$(cat "$HERDR_VOICE_DIR/threads/t7.primed")"
echo "a failed get sends nothing"
fresh_hear; put_status idle; echo 1 > "$STUB/get.rc"
hear_out --terminal t7 "no status"
check "status 3" "3" "$RC"
check "no send" "0" "$(ncalls send)"
check "no record" "0" "$([ -e "$(rec t7)" ] && echo 1 || echo 0)"

echo "every tag and note combination, instruction already given"
fresh_hear; put_status idle
hear_out --terminal t7 "prime"
i=0
for typed in 0 1; do
 for intr in "" "the tests are"; do
  for unh in "" 0 1 3; do
   for img in "" "/tmp/pic 1.png"; do
    i=$((i+1))
    set -- --terminal t7
    exp="[voice"
    [ $typed = 1 ] && { set -- "$@" --typed; exp="$exp; typed"; }
    [ -n "$intr" ] && { set -- "$@" --interrupted "$intr"; exp="$exp; interrupted after: \"…$intr\""; }
    if [ -n "$unh" ]; then
      set -- "$@" --unheard "$unh"
      case $unh in 0) ;; 1) exp="$exp; 1 spoken line not heard";; *) exp="$exp; $unh spoken lines not heard";; esac
    fi
    exp="$exp]"
    [ -n "$img" ] && { set -- "$@" --image "$img"; exp="$exp [image: $img]"; }
    exp="$exp go on"
    set -- "$@" "go on"
    hear_out "$@"
    check "combo $i" "$exp" "$(callarg send $((i+1)) 3)"
    check "combo $i output" "sent" "$OUT"
   done
  done
 done
done
check "every combination ran" "32" "$i"
echo "notes: quotes in the heard words, runs of spaces and newlines"
hear_out --terminal t7 --interrupted 'he said "stop"   now
ok' "x"
check "double quotes become single, spaces squeezed" "[voice; interrupted after: \"…he said 'stop' now ok\"] x" "$(callarg send 34 3)"
hear_out --terminal t7 --interrupted "   " "empty heard words add no note"
check "blank interrupted adds no note" "[voice] empty heard words add no note" "$(callarg send 35 3)"
echo "typed words are recorded without a tag"
check "typed in the record" "typed words here" "$(hear_out --terminal t7 --typed "typed words here" >/dev/null; tail -n 1 "$(rec t7)" | cut -f6)"
check "typed tag" "[voice; typed] typed words here" "$(callarg send 36 3)"
echo "a message that could not be sent is not recorded, so trying again does not record it twice"
fresh_hear; put_status idle; echo 1 > "$STUB/send.rc"
hear_out --terminal t7 "not recorded when it fails"
check "the send failed" "3" "$RC"
check "nothing in the record" "" "$(cut -f6 "$(rec t7)" 2>/dev/null)"
rm -f "$STUB/send.rc"
hear_out --terminal t7 "not recorded when it fails"
check "recorded once after the retry" "not recorded when it fails" "$(cut -f6 "$(rec t7)")"
echo "a phrase for yes may hold letters outside ASCII"
fresh_hear; put_status idle
printf 'YES=Caf\303\251 Noir\n' > "$HERDR_VOICE_DIR/config"
hear_out --terminal t7 "hi"
case $(callarg send 1 3) in *"\"$(printf 'Caf\303\251 Noir')\""*) ok;; *) bad "non-ASCII phrase for yes is kept whole";; esac
echo "a message under HOME shows the say path with a tilde"
fresh_hear home; put_status idle
hear_out --terminal t7 "hi"
want=$(expected_instruction "~/h$N/say" "Oscar Kilo")
check "tilde path" "--json|t7|[voice] hi  $want" "$(callargs send 1)"
echo "words after the options may be several arguments"
fresh_hear; put_status idle
hear_out --terminal t7 one two three
check "joined" "[voice] one two three" "$(callarg send 1 3 | sed "s/  (Standing.*//")"
hear_out --terminal t7 --image "/p/a.png" -- "words"
check "-- ends the options" "[voice] [image: /p/a.png] words" "$(callarg send 2 3)"

finish
