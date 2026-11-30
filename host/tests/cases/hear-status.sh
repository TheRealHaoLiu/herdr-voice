# hear: reading the status, blocked agents, deny before sending, no agent program.
. "$TESTS/lib.sh"

# put_raw <json>: a canned `hc get` answer written as given
put_raw() { printf '%s' "$1" > "$STUB/get.json"; }
# request: what `--answer allow --shown ''` reports as the current request (it always differs)
request() { hear_out --terminal t7 --answer allow --shown "@@ differs @@"; printf '%s' "$OUT"; }

echo "the status is read from the status object only"
fresh_hear
put_raw '{"id":"t7","argv":["claude","say \"x\" {\"status\":{\"app\":\"evil\",\"state\":\"blocked\",\"kind\":\"permission\",\"msg\":\"decoy\"}} ,]"],"status":{"app":"claude-code","msg":"approve Bash: echo \"a}b\", {x} [y] \\ done","state":"blocked","kind":"permission"},"state":"live"}'
check "escaped quotes, braces, commas, a backslash" 'changed Bash: echo "a}b", {x} [y] \ done' "$(request)"
put_raw '{"state":"live","status":{"msg":"approve Edit: f.txt","kind":"permission","state":"blocked","app":"claude-code"},"argv":["x \"status\": {"]}'
check "field order reversed, status first" "changed Edit: f.txt" "$(request)"
put_raw '{"info":{"status":{"app":"claude-code","state":"blocked","kind":"permission","msg":"decoy"}},"status":{"app":"claude-code","state":"blocked","kind":"permission","msg":"approve real one"}}'
check "a status key deeper down is ignored" "changed real one" "$(request)"
put_raw '{"status":{"app":"claude-code","extra":{"state":"working","msg":"inner","kind":"question"},"list":[{"msg":"in list"},"s"],"msg":"approve outer","state":"blocked","kind":"permission"}}'
check "nested objects and arrays inside status" "changed outer" "$(request)"
put_raw '{"status":{"app":"claude-code","msg":"approve café A \"q\" tab\there\nline","state":"blocked","kind":"permission"}}'
check "unicode and control escapes" 'changed café A "q" tab here line' "$(request)"
put_raw '{"status":{"app":"claude-code","msg":"approve ends with backslash \\","state":"blocked","kind":"permission"},"x":"}"}'
check "an escaped backslash before the closing quote" 'changed ends with backslash \' "$(request)"
put_raw '{
  "id": "t7",
  "status": {
    "app": "claude-code",
    "state": "blocked",
    "kind": "permission",
    "msg": "approve Bash: pretty printed"
  },
  "state": "live"
}'
check "pretty printed" "changed Bash: pretty printed" "$(request)"
put_raw '{"status":{"app":"claude-code","msg":"approve 日本語 ü","state":"blocked","kind":"permission"}}'
check "raw UTF-8" "changed 日本語 ü" "$(request)"
put_raw '{"status":{"app":"claude-code","msg":"","state":"blocked","kind":"permission"}}'
check "empty msg" "changed " "$(request)"
put_raw '{"status":{"app":"claude-code","state":"blocked","kind":"permission"}}'
check "no msg" "changed " "$(request)"
# a big argv
big=$(awk 'BEGIN{for(i=0;i<3000;i++) printf "word%d \\\"quoted\\\" {brace} ", i}')
put_raw "{\"argv\":[\"x\",\"$big\"],\"status\":{\"app\":\"claude-code\",\"msg\":\"approve after big\",\"state\":\"blocked\",\"kind\":\"permission\"}}"
check "a 100 KB argv" "changed after big" "$(request)"
put_raw '{"status":{"app":"claude-code","msg":"approve first","state":"blocked","kind":"permission"},"status":{"app":"claude-code","msg":"approve second","state":"blocked","kind":"permission"}}'
check "the first status key wins" "changed first" "$(request)"

echo "no agent program"
fresh_hear
for raw in '{"status":null,"state":"live"}' '{"status":"unknown"}' '{"state":"live"}' '{"status":{"state":"idle"}}' '{"status":{"app":"","state":"idle"}}' '{"status":[],"x":1}' '{"status":true}'; do
  put_raw "$raw"
  hear_out --terminal t7 "hello"
  check "$raw output" "not-sent no-agent" "$OUT"
  check "$raw status" "0" "$RC"
done
check "no send, no record, no marker" "0" "$(ncalls send)$([ -e "$(rec t7)" ] && echo 1)$([ -e "$HERDR_VOICE_DIR/threads/t7.primed" ] && echo 1)"
hear_out --terminal t7 --typed "/compact"; check "slash with no agent" "not-sent no-agent" "$OUT"
hear_out --terminal t7 --answer allow --shown x; check "answer with no agent" "not-answered no-agent" "$OUT"
hear_out --terminal t7 --now; check "now with no agent" "not-now no-agent" "$OUT"
hear_out --terminal t7 --stop; check "stop with no agent" "not-stopped not-working" "$OUT"
check "none of them pressed anything" "00" "$(ncalls keys)$(ncalls interrupt)"

echo "other states are sent to"
for st in idle working unknown; do
  fresh_hear; put_status $st
  hear_out --terminal t7 "words"
  check "$st output" "sent instruction" "$OUT"
  check "$st calls" "get send" "$(callseq)"
done

echo "blocked on a permission: Deny first, then the words"
fresh_hear; put_status blocked permission "approve Bash: rm -rf x"; nth_status 2 idle; nth_status 4 idle
hear_out --terminal t7 "no don't"
check "output" "denied-sent instruction" "$OUT"
check "order of calls: the status is read again after the Deny" "get keys get send" "$(callseq)"
check "deny keys" "--json|t7|esc" "$(callargs keys 1)"
check "the words went after" "[voice] no don't" "$(callarg send 1 3 | sed 's/  (Standing.*//')"
check "the person's words are recorded, not the deny" "no don't" "$(cut -f6 "$(rec t7)")"
hear_out --terminal t7 "again"
check "second time" "denied-sent" "$OUT"
echo "another request on screen after the Deny: nothing is sent"
fresh_hear; put_status blocked permission "approve Bash: first"
hear_out --terminal t7 "no don't"
check "output" "denied-not-sent blocked-permission" "$OUT"
check "status" "0" "$RC"
check "deny pressed once, then the status read again, nothing sent" "get keys get" "$(callseq)"
check "no record" "0" "$([ -e "$(rec t7)" ] && echo 1 || echo 0)"
check "no marker" "0" "$([ -e "$HERDR_VOICE_DIR/threads/t7.primed" ] && echo 1 || echo 0)"
fresh_hear; put_status blocked permission "approve Bash: first"; nth_status 2 blocked question "pick one"
hear_out --terminal t7 "no"
check "blocked on something else by then" "denied-not-sent blocked-question" "$OUT"
check "nothing sent" "get keys get" "$(callseq)"

echo "unicode escapes in the status are decoded to UTF-8"
fresh_hear
put_raw '{"status":{"app":"claude-code","msg":"approve caf\u00e9 \u20ac \ud83d\ude00 \u65e5 end","state":"blocked","kind":"permission"}}'
hear_out --terminal t7 --answer allow --shown "café € 😀 日 end"
check "escapes equal the literal text" "answered allow" "$OUT"
hear_out --terminal t7 --answer allow --shown "caf 9"
check "a different text is a change" "changed café € 😀 日 end" "$OUT"
put_raw '{"status":{"app":"claude-code","msg":"approve a\ud83dz \u0041","state":"blocked","kind":"permission"}}'
hear_out --terminal t7 --answer allow --shown "x"
check "a lone surrogate stays literal text, ASCII escapes decode" 'changed a\ud83dz A' "$OUT"
echo "deny keys come from the program description"
fresh_hear; put_status blocked permission "approve x" opencode; nth_status 2 idle "" "" opencode
hear_out --terminal t7 "no"
check "opencode deny" "--json|t7|right|right|enter" "$(callargs keys 1)"
fresh_hear; put_status blocked permission "approve x" codex; nth_status 2 idle "" "" codex
hear_out --terminal t7 "no"
check "codex deny" "--json|t7|esc" "$(callargs keys 1)"
echo "a program with no description: nothing pressed, nothing sent"
fresh_hear; put_status blocked permission "approve x" mystery
hear_out --terminal t7 "no"
check "output" "not-sent no-program" "$OUT"
check "no keys, no send" "get" "$(callseq)"
check "no record" "0" "$([ -e "$(rec t7)" ] && echo 1 || echo 0)"
echo "a description with no deny key"
fresh_hear; put_status blocked permission "approve x"
printf 'allow=1\n' > "$HERDR_VOICE_DIR/programs/claude-code"
hear_out --terminal t7 "no"
check "output" "not-sent no-key" "$OUT"
check "nothing pressed or sent" "get" "$(callseq)"
echo "a description with a deny key that is not a key list is not used"
for bad in 'deny=esc; rm -rf x' 'deny=$(id)' 'deny=-x' 'deny=*' 'deny=a b c d e f g h i'; do
  fresh_hear; put_status blocked permission "approve x"
  printf '%s\n' "$bad" > "$HERDR_VOICE_DIR/programs/claude-code"
  hear_out --terminal t7 "no"
  check "[$bad]" "not-sent no-key" "$OUT"
done
echo "pressing Deny fails: nothing is sent"
fresh_hear; put_status blocked permission "approve x"; echo 1 > "$STUB/keys.rc"
hear_out --terminal t7 "no"
check "status" "3" "$RC"
check "nothing sent" "get keys" "$(callseq)"

echo "blocked on something else: not sent"
for k in question auth; do
  fresh_hear; put_status blocked $k "pick one"
  hear_out --terminal t7 "words"
  check "$k output" "not-sent blocked-$k" "$OUT"
  check "$k status" "0" "$RC"
  check "$k nothing pressed or sent" "get" "$(callseq)"
  check "$k no record" "0" "$([ -e "$(rec t7)" ] && echo 1 || echo 0)"
  check "$k no marker" "0" "$([ -e "$HERDR_VOICE_DIR/threads/t7.primed" ] && echo 1 || echo 0)"
done
fresh_hear; put_status blocked "" "something"
hear_out --terminal t7 "words"; check "blocked with no kind" "not-sent blocked" "$OUT"
fresh_hear; put_status blocked "Odd Kind; rm" "x"
hear_out --terminal t7 "words"; check "kind is made safe" "not-sent blocked-oddkindrm" "$OUT"

finish
