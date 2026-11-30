# hear: typed slash commands.
. "$TESTS/lib.sh"

echo "an accepted command is typed key by key, then enter"
fresh_hear; put_status idle
hear_out --terminal t7 --device d1 --typed "/compact"
check "output" "command" "$OUT"
check "status" "0" "$RC"
check "calls" "get keys keys" "$(callseq)"
check "typed keys" "--json|t7|/|c|o|m|p|a|c|t" "$(callargs keys 1)"
check "then enter" "--json|t7|enter" "$(callargs keys 2)"
check "no send, so no tag and no instruction" "0" "$(ncalls send)"
check "the record holds the command as the person's line" "me${TAB}d1${TAB}-${TAB}/compact" "$(cut -f3- "$(rec t7)")"
hear_out --terminal t7 --typed "/model opus-4.1"
check "a space is the key space" "--json|t7|/|m|o|d|e|l|space|o|p|u|s|-|4|.|1" "$(callargs keys 3)"
hear_out --terminal t7 --typed "/mcp__srv:cmd a=1,b@c+d/e_f"
check "allowed characters" "--json|t7|/|m|c|p|_|_|s|r|v|:|c|m|d|space|a|=|1|,|b|@|c|+|d|/|e|_|f" "$(callargs keys 5)"
hear_out --terminal t7 --typed "/Help"
check "capitals are typed as they are" "--json|t7|/|H|e|l|p" "$(callargs keys 7)"
hear_out --terminal t7 --typed "/ok  two  spaces"
check "two spaces are two space keys" "--json|t7|/|o|k|space|space|t|w|o|space|space|s|p|a|c|e|s" "$(callargs keys 9)"
l=$(printf '/c %s' "$(awk 'BEGIN{for(i=0;i<197;i++) printf "x"}')")
hear_out --terminal t7 --typed "$l"; check "exactly 200 characters" "command" "$OUT"
check "200 characters pressed" "202" "$(callargs keys 11 | tr '|' '\n' | wc -l | tr -d ' ')"   # --json, t7, 200 keys

echo "the standing instruction is sent again after a slash command"
fresh_hear; put_status idle
hear_out --terminal t7 "first"
case $(callarg send 1 3) in *"(Standing"*) ok;; *) bad "first has it";; esac
hear_out --terminal t7 "second"
check "second has not" "[voice] second" "$(callarg send 2 3)"
[ -e "$HERDR_VOICE_DIR/threads/t7.primed" ] && ok || bad "marker exists"
hear_out --terminal t7 --typed "/clear"
[ ! -e "$HERDR_VOICE_DIR/threads/t7.primed" ] && ok || bad "marker removed by the command"
hear_out --terminal t7 "third"
case $(callarg send 3 3) in *"(Standing"*) ok;; *) bad "third has it again";; esac
hear_out --terminal t7 "fourth"
check "and then not" "[voice] fourth" "$(callarg send 4 3)"
echo "another thread's marker stays"
hear_out --terminal t8 "x"; hear_out --terminal t8 "y"
hear_out --terminal t7 --typed "/clear"
[ -e "$HERDR_VOICE_DIR/threads/t8.primed" ] && ok || bad "t8 marker stays"

echo "refused: typed, starts with a slash, does not match"
fresh_hear; put_status idle
for w in "/" "/ps?" "/a;b" '/x $(id)' '/x `id`' "/1abc" "/-x" "/usr/bin is where it is" "/a|b" "/a > f" "/x \"q\"" "/x 'q'" "/x \\n" "/x *" "//x" "/x ~" "/a#b" "/é"; do
  hear_out --terminal t7 --typed "$w"
  check "[$w]" "not-sent bad-command" "$OUT"
  check "[$w] status" "0" "$RC"
done
l=$(printf '/c %s' "$(awk 'BEGIN{for(i=0;i<198;i++) printf "x"}')")
hear_out --terminal t7 --typed "$l"; check "201 characters" "not-sent bad-command" "$OUT"
check "nothing called" "" "$(callseq)"
check "nothing recorded" "0" "$([ -e "$(rec t7)" ] && echo 1 || echo 0)"
echo "a spoken or untyped /command is a message, never a command"
hear_out --terminal t7 "/compact"
check "output" "sent instruction" "$OUT"
check "tagged" "[voice] /compact" "$(callarg send 1 3 | sed 's/  (Standing.*//')"
check "no keys" "get send" "$(callseq)"
echo "a typed message that only mentions a slash is a message"
hear_out --terminal t7 --typed "please run /compact now"
check "output" "sent" "$OUT"
check "typed tag" "[voice; typed] please run /compact now" "$(callarg send 2 3)"

echo "busy, blocked, no agent, no slash entry"
fresh_hear; put_status working
hear_out --terminal t7 --typed "/compact"
check "working is busy" "not-sent busy" "$OUT"
check "nothing pressed" "get" "$(callseq)"
check "nothing recorded" "0" "$([ -e "$(rec t7)" ] && echo 1 || echo 0)"
fresh_hear; put_status blocked permission "approve x"
hear_out --terminal t7 --typed "/compact"
check "blocked on a permission" "not-sent blocked-permission" "$OUT"
check "nothing pressed" "get" "$(callseq)"
fresh_hear; put_status idle "" "" codex
hear_out --terminal t7 --typed "/compact"
check "a program without a slash entry" "not-sent no-slash" "$OUT"
fresh_hear; put_status idle "" "" mystery
hear_out --terminal t7 --typed "/compact"
check "no description" "not-sent no-program" "$OUT"
fresh_hear; put_status idle
printf 'slash=something\n' > "$HERDR_VOICE_DIR/programs/claude-code"
hear_out --terminal t7 --typed "/compact"
check "a slash value that is not keys" "not-sent no-slash" "$OUT"
printf '# comment\nslash=keys\n' > "$HERDR_VOICE_DIR/programs/claude-code"
hear_out --terminal t7 --typed "/compact"
check "a plain description works" "command" "$OUT"

echo "typing fails"
fresh_hear; put_status idle; echo 1 > "$STUB/keys.rc"
hear_out --terminal t7 --typed "/compact"
check "status" "3" "$RC"
check "no stdout" "" "$OUT"
check "no enter after a failed typing" "get keys" "$(callseq)"
check "nothing recorded" "0" "$([ -e "$(rec t7)" ] && echo 1 || echo 0)"
fresh_hear; put_status idle; echo 1 > "$STUB/keys.2.rc"
hear_out --terminal t7 --typed "/compact"
check "enter fails" "3" "$RC"

finish
