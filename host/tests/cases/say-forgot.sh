# say --forgot: a hook of the agent's program says the program lost the standing instruction.
. "$TESTS/lib.sh"
marker() { echo "$HERDR_VOICE_DIR/threads/$1.primed"; }
say_out() { OUT=$("$SHELL_UNDER_TEST" "$HERDR_VOICE_DIR/say" "$@" 2>"$CASE_DIR/stderr"); RC=$?; ERR=$(cat "$CASE_DIR/stderr"); }

echo "the next message carries the instruction again, and only the next"
fresh_hear; put_status idle
hear_out --terminal t7 "first"
case $(callarg send 1 3) in *"(Standing instruction"*) ok;; *) bad "the first message carries the instruction";; esac
hear_out --terminal t7 "second"
case $(callarg send 2 3) in *"(Standing instruction"*) bad "the second message carries it again";; *) ok;; esac
lines=$(wc -l < "$(rec t7)" | tr -d ' '); sends=$(ncalls send)
HC_TERMINAL_ID=t7 say_out --forgot
check "status 0" "0" "$RC"
check "nothing on stdout" "" "$OUT"
check "nothing on stderr" "" "$ERR"
[ ! -e "$(marker t7)" ] && ok || bad "the mark is removed"
check "nothing written to the record" "$lines" "$(wc -l < "$(rec t7)" | tr -d ' ')"
check "nothing sent" "$sends" "$(ncalls send)"
hear_out --terminal t7 "third"
check "sent with the instruction" "sent instruction" "$OUT"
case $(callarg send 3 3) in "[voice] third  (Standing instruction"*) ok;; *) bad "the message after --forgot carries the instruction";; esac
hear_out --terminal t7 "fourth"
check "sent without it" "sent" "$OUT"

echo "only the caller's own thread"
fresh_hear; put_status idle
hear_out --terminal t7 "a"; hear_out --terminal t8 "b"
HC_TERMINAL_ID=t7 say_out --forgot
[ ! -e "$(marker t7)" ] && ok || bad "t7 mark removed"
[ -s "$(marker t8)" ] && ok || bad "t8 mark stays"
echo "--terminal names the thread"
say_out --forgot --terminal t8
check "status 0" "0" "$RC"
[ ! -e "$(marker t8)" ] && ok || bad "t8 mark removed with --terminal"

echo "harmless when there is nothing to forget"
fresh_hear
HC_TERMINAL_ID=t9 say_out --forgot
check "no mark: status 0" "0$OUT$ERR" "$RC"
HC_TERMINAL_ID=t9 say_out --forgot
check "twice: status 0" "0$OUT$ERR" "$RC"
[ ! -e "$(rec t9)" ] && ok || bad "no record is made"
echo "outside an hc terminal it does nothing"
unset HC_TERMINAL_ID
say_out --forgot
check "no terminal id: status 0, silent" "0" "$RC$OUT$ERR"

echo "wrong use"
fresh_hear; put_status idle; hear_out --terminal t7 "a"
HC_TERMINAL_ID=t7 say_out --forgot "words"
check "with words: status 2" "2" "$RC"
HC_TERMINAL_ID=t7 say_out --forgot --announce
check "with --announce: status 2" "2" "$RC"
HC_TERMINAL_ID=t7 say_out --forgot --me
check "with --me: status 2" "2" "$RC"
HC_TERMINAL_ID=t7 say_out --forgot --heard 3
check "with --heard: status 2" "2" "$RC"
[ -s "$(marker t7)" ] && ok || bad "a refused call leaves the mark"
say_out --forgot --terminal "../x"
check "bad terminal id: status 2" "2" "$RC"
HC_TERMINAL_ID="../../etc" say_out --forgot
check "bad id from the environment: status 2" "2" "$RC"
finish
