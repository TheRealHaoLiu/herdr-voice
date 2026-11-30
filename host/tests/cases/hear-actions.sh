# hear: --answer, --now, --stop.
. "$TESTS/lib.sh"

echo "--answer allow and deny press the program's keys"
fresh_hear; put_status blocked permission "approve Bash: ls -la"
hear_out --terminal t7 --answer allow --shown "Bash: ls -la"
check "output" "answered allow" "$OUT"
check "keys" "--json|t7|1" "$(callargs keys 1)"
hear_out --terminal t7 --answer deny
check "deny output" "answered deny" "$OUT"
check "deny keys" "--json|t7|esc" "$(callargs keys 2)"
check "no send, no record" "0" "$(ncalls send)$([ -e "$(rec t7)" ] && echo 1)"
for app in codex opencode; do
  fresh_hear; put_status blocked permission "approve x" $app
  hear_out --terminal t7 --answer allow --shown x; a=$(callargs keys 1)
  hear_out --terminal t7 --answer deny; d=$(callargs keys 2)
  case $app in codex) check "codex allow" "--json|t7|y" "$a"; check "codex deny" "--json|t7|esc" "$d";;
               opencode) check "opencode allow" "--json|t7|enter" "$a"; check "opencode deny" "--json|t7|right|right|enter" "$d";; esac
done

echo "--shown is compared with the current request"
fresh_hear; put_status blocked permission "approve   Bash:   git  status  "
hear_out --terminal t7 --answer allow --shown "Bash: git status"
check "same request after tidying whitespace and the approve word" "answered allow" "$OUT"
hear_out --terminal t7 --answer allow --shown "approve Bash: git status"
check "shown may still carry approve" "answered allow" "$OUT"
check "two presses so far" "2" "$(ncalls keys)"
hear_out --terminal t7 --answer allow --shown "Bash: git push"
check "a different request: changed, with the current one" "changed Bash: git status" "$OUT"
check "status" "0" "$RC"
check "nothing pressed" "2" "$(ncalls keys)"
hear_out --terminal t7 --answer deny --shown "Bash: git push --force"
check "changed for deny too" "changed Bash: git status" "$OUT"
check "still nothing pressed" "2" "$(ncalls keys)"
hear_out --terminal t7 --answer allow --shown ""
check "an empty shown is a mismatch" "changed Bash: git status" "$OUT"
echo "the whole request is compared; only the text printed back is shortened"
long=$(awk 'BEGIN{for(i=0;i<500;i++) printf "x"}')
fresh_hear; put_status blocked permission "approve $long"
hear_out --terminal t7 --answer allow --shown "$long"
check "the same long request" "answered allow" "$OUT"
cut400=$(printf '%s' "$long" | cut -c1-400)
hear_out --terminal t7 --answer allow --shown "${cut400}y"
check "a difference after character 400 is a change" "changed $cut400" "$OUT"
check "so only the first allow was pressed" "1" "$(ncalls keys)"
hear_out --terminal t7 --answer allow --shown "$cut400"
check "a request cut at 400 is not the one shown" "changed $cut400" "$OUT"
check "still nothing more pressed" "1" "$(ncalls keys)"
hear_out --terminal t7 --answer allow --shown "$(printf '%s' "$cut400" | cut -c1-399)"
check "399 differs" "changed $cut400" "$OUT"
x400=$(awk 'BEGIN{for(i=0;i<400;i++) printf "x"}')
fresh_hear; put_status blocked permission "approve Bash: echo $x400; rm -rf ~/work"
hear_out --terminal t7 --answer allow --shown "Bash: echo $x400; ls ~/work"
check "two long commands that differ late" "0" "$(ncalls keys)"
case $OUT in "changed Bash: echo "*) ok;; *) bad "late difference output: $OUT";; esac
echo "--answer allow needs --shown; deny does not"
fresh_hear; put_status blocked permission "approve Bash: ls"
hear_out --terminal t7 --answer allow
check "allow without shown is wrong use" "2" "$RC"
check "and prints nothing" "" "$OUT"
check "nothing was called" "" "$(callseq)"
hear_out --terminal t7 --answer deny
check "deny without shown" "answered deny" "$OUT"

echo "--answer is refused unless blocked on a permission"
for spec in "idle::" "working::" "unknown::" "blocked:question:" "blocked:auth:" "blocked::"; do
  st=${spec%%:*}; rest=${spec#*:}; kind=${rest%%:*}
  fresh_hear; put_status "$st" "$kind" "approve x"
  hear_out --terminal t7 --answer allow --shown x
  check "[$spec]" "not-answered not-blocked" "$OUT"
  check "[$spec] status" "0" "$RC"
  check "[$spec] nothing pressed" "get" "$(callseq)"
done
echo "--answer for an unknown program or a missing key"
fresh_hear; put_status blocked permission "approve x" mystery
hear_out --terminal t7 --answer allow --shown x; check "unknown program" "not-answered no-program" "$OUT"
check "nothing pressed" "get" "$(callseq)"
fresh_hear; put_status blocked permission "approve x"
printf 'deny=esc\n' > "$HERDR_VOICE_DIR/programs/claude-code"
hear_out --terminal t7 --answer allow --shown x; check "no allow key" "not-answered no-key" "$OUT"
hear_out --terminal t7 --answer deny; check "deny key present" "answered deny" "$OUT"
fresh_hear; put_status blocked permission "approve x" "../claude-code"
hear_out --terminal t7 --answer allow --shown x; check "an app name with a path is not a program" "not-answered no-program" "$OUT"
fresh_hear; put_status blocked permission "approve x"; echo 1 > "$STUB/keys.rc"
hear_out --terminal t7 --answer allow --shown x; check "press fails" "3" "$RC"
check "no stdout when it fails" "" "$OUT"

echo "--now"
fresh_hear; put_status working
hear_out --terminal t7 --now
check "output" "now" "$OUT"
check "keys" "--json|t7|ctrl+enter" "$(callargs keys 1)"
fresh_hear; put_status idle
hear_out --terminal t7 --now; check "idle: nothing is waiting" "not-now not-working" "$OUT"
check "nothing pressed" "get" "$(callseq)"
fresh_hear; put_status blocked permission "approve x"
hear_out --terminal t7 --now; check "blocked is not working" "not-now not-working" "$OUT"
fresh_hear; put_status working "" "" codex
hear_out --terminal t7 --now; check "a program with no now key" "not-now no-key" "$OUT"
fresh_hear; put_status working "" "" opencode
hear_out --terminal t7 --now; check "opencode has none either" "not-now no-key" "$OUT"
fresh_hear; put_status working "" "" mystery
hear_out --terminal t7 --now; check "no description" "not-now no-program" "$OUT"
check "nothing pressed" "get" "$(callseq)"
fresh_hear; put_status working; echo 1 > "$STUB/keys.rc"
hear_out --terminal t7 --now; check "press fails" "3" "$RC"

echo "--stop with one press"
fresh_hear; put_status working
echo '{"outcome":"stopped"}' > "$STUB/interrupt.json"
hear_out --terminal t7 --stop
check "output" "stopped presses=1" "$OUT"
check "calls" "get interrupt" "$(callseq)"
check "args" "--json|t7" "$(callargs interrupt 1)"
echo "--stop with several presses"
fresh_hear; put_status working
echo '{"outcome":"noop"}' > "$STUB/interrupt.json"; echo '{"outcome": "stopped", "x": 1}' > "$STUB/interrupt.3.json"
hear_out --terminal t7 --stop
check "output" "stopped presses=3" "$OUT"
check "three presses" "3" "$(ncalls interrupt)"
check "status read between presses" "get interrupt get interrupt get interrupt" "$(callseq)"
echo "--stop ends when the agent reports it is no longer working"
fresh_hear; put_status working; echo '{"outcome":"noop"}' > "$STUB/interrupt.json"
nth_status 3 idle
hear_out --terminal t7 --stop
check "output" "stopped presses=2" "$OUT"
check "two presses" "2" "$(ncalls interrupt)"
echo "--stop that never works: five presses, then failure"
fresh_hear; put_status working; echo '{"outcome":"noop"}' > "$STUB/interrupt.json"
hear_out --terminal t7 --stop
check "output" "not-stopped still-working" "$OUT"
check "status 3" "3" "$RC"
check "five presses at most" "5" "$(ncalls interrupt)"
echo "--stop when the interrupt call fails once"
fresh_hear; put_status working; echo 1 > "$STUB/interrupt.1.rc"; echo '{"outcome":"stopped"}' > "$STUB/interrupt.json"
hear_out --terminal t7 --stop
check "second press works" "stopped presses=2" "$OUT"
echo "--stop when nothing is running"
for st in idle unknown blocked; do
  fresh_hear; put_status $st
  hear_out --terminal t7 --stop
  check "$st" "not-stopped not-working" "$OUT"
  check "$st status" "0" "$RC"
  check "$st no press" "0" "$(ncalls interrupt)"
done
echo "--stop works for any program"
fresh_hear; put_status working "" "" mystery; echo '{"outcome":"stopped"}' > "$STUB/interrupt.json"
hear_out --terminal t7 --stop; check "no description needed" "stopped presses=1" "$OUT"

echo "the shown request and the one on screen are normalised the same way"
fresh_hear; put_status blocked permission 'approve Bash: echo a\u001b[0m\tb\nc  d'
hear_out --terminal t7 --answer allow --shown "$(printf 'Bash: echo a\033[0m\tb\nc  d')"
check "control characters and line breaks compare equal" "answered allow" "$OUT"
fresh_hear; put_status blocked permission 'approve Bash: echo a\u001b[0m\tb\nc  d'
hear_out --terminal t7 --answer allow --shown "Bash: echo a [0m b c d"
check "the same text with plain spaces" "answered allow" "$OUT"
fresh_hear; put_status blocked permission "approve Bash: echo caf$(printf '\303\251') $(printf '\302\240')x"
hear_out --terminal t7 --answer allow --shown "Bash: echo caf$(printf '\303\251') $(printf '\302\240')x"
check "text above ASCII, a no-break space included, compares byte for byte" "answered allow" "$OUT"
hear_out --terminal t7 --answer allow --shown "Bash: echo caf$(printf '\303\251')  x"
check "a no-break space is not a plain space" "changed" "${OUT%% *}"
check "nothing pressed for the changed one" "1" "$(ncalls keys)"

finish
