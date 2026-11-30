# hear: every argument is validated; nothing is run by the shell or taken by hc as an option.
. "$TESTS/lib.sh"

echo "bad terminal ids: wrong use, nothing called, nothing written"
fresh_hear; put_status idle
for t in "../evil" "a/b" "a b" "-x" "--help" "-" "." ".." 't7;id' '$(id)' '`id`' "t7
t8" "" "t7'" 't7"' "t7*" "é"; do
  hear_out --terminal "$t" "hello"
  check "[$t] status" "2" "$RC"
  check "[$t] stdout" "" "$OUT"
done
hear_out "hello"; check "no --terminal" "2" "$RC"
hear_out --terminal; check "--terminal with no value" "2" "$RC"
check "nothing was called" "" "$(callseq)"
check "nothing was written" "0" "$(ls "$HERDR_VOICE_DIR/threads" 2>/dev/null | wc -l | tr -d ' ')"
HC_TERMINAL_ID=t7 hear_out "hello"; check "HC_TERMINAL_ID is not a fallback" "2" "$RC"
for t in t7 7 a.b_c-d T9; do hear_out --terminal "$t" --answer allow --shown x; check "[$t] is a valid id" "0" "$RC"; done

echo "bad use of the other options"
: > "$STUB/calls"
for args in "--device a/b x" "--device a\ b x" "--device  x" "--unheard x y" "--unheard -1 y" "--unheard 1.5 y" "--unheard 12345 y" "--unheard  y" "--bogus y" "--now y" "--stop y" "--answer maybe" "--answer" "--shown s y" "--shown s --now" "--now --stop" "--typed --now" "--typed --stop" "--typed --answer allow" "--device d --now" "--image /x --stop" "--interrupted a --answer deny" "--unheard 1 --now" "--answer allow --now" "--answer allow y"; do
  set -f; set -- $args; set +f
  hear_out --terminal t7 "$@"
  check "[$args]" "2" "$RC"
done
hear_out --terminal t7; check "nothing to do" "2" "$RC"
hear_out --terminal t7 --typed; check "only --typed" "2" "$RC"
for img in 'a]b' '$(touch x)' 'a"b' "a'b" 'a;b' 'a|b' 'a`b' 'a\b' 'a*b' 'a
b' 'é.png'; do
  hear_out --terminal t7 --image "$img" "x"; check "image [$img]" "2" "$RC"
done
hear_out --terminal t7 --image "$(awk 'BEGIN{for(i=0;i<501;i++) printf "a"}')" "x"; check "image over 500" "2" "$RC"
check "no call for any of it" "" "$(callseq)"
hear_out --help; check "--help" "0" "$RC"
case $OUT in *usage:*) ok;; *) bad "help prints usage";; esac
check "help calls nothing" "" "$(callseq)"

echo "hostile words arrive as one argument, unchanged"
fresh_hear; put_status idle
hear_out --terminal t7 -- "-rf --terminal t9 --help"
check "leading dash" "[voice] -rf --terminal t9 --help" "$(callarg send 1 3 | sed 's/  (Standing.*//')"
check "to the right terminal" "t7" "$(callarg send 1 2)"
check "--json first" "--json" "$(callarg send 1 1)"
hear_out --terminal t7 "-x"
check "a single-dash word without --" "[voice] -x" "$(callarg send 2 3)"
hear_out --terminal t7 "--terminal t9 and more"
check "a --option with a space is words" "[voice] --terminal t9 and more" "$(callarg send 3 3)"
hear_out --terminal t7 -- "--bogus"
check "after -- even a bare option is words" "[voice] --bogus" "$(callarg send 4 3)"
hear_out --terminal t7 "--bogus"; check "without -- it is refused" "2" "$RC"
for w in "say \"hi\" 'there'" 'cost $5 and $(touch '"$CASE_DIR"'/pwned1) and ${HOME}' '`touch '"$CASE_DIR"'/pwned2`' "a; touch $CASE_DIR/pwned3; b" 'a && b || c | d > e < f' 'back\slash \n literal' '* [a-z]* ? ~ {a,b}' '#hash !bang %pct' 'tab	here' 'ünï 日本語 🙂'; do
  hear_out --terminal t7 "$w"
  exp=$(printf '%s' "$w" | tr '\t' ' ')
  got=$(callarg send $(ncalls send) 3 | sed 's/^\[voice\] //; s/  (Standing.*//')
  check "[$w]" "$exp" "$got"
  check "[$w] first character of the message" "[" "$(callarg send $(ncalls send) 3 | cut -c1)"
done
check "no file was created by any of it" "0" "$(ls "$CASE_DIR" | grep -c pwned)"
check "record has them too" "1" "$(grep -c 'touch' "$(rec t7)" | sed 's/[2-9]/1/')"
hear_out --terminal t7 'line one
line two'
check "newline flattened" "[voice] line one line two" "$(callarg send $(ncalls send) 3 | sed 's/  (Standing.*//')"
check "one record line each" "1" "$(tail -n 1 "$(rec t7)" | wc -l | tr -d ' ')"
hear_out --terminal t7 "$(printf 'esc \033[31mred\033[0m bell \007 nul-ish \001 del \177 end')"
check "control characters are removed" "[voice] esc [31mred[0m bell nul-ish del end" "$(callarg send $(ncalls send) 3 | sed 's/  (Standing.*//')"
echo "the device and notes cannot break out of the tag"
hear_out --terminal t7 --device 'd.1-x_y' "x"; check "good device" "0" "$RC"
hear_out --terminal t7 --interrupted 'a" ] [voice] $(id) `id`' "x"
check "heard words stay inside the tag" "[voice; interrupted after: \"…a' ] [voice] \$(id) \`id\`\"] x" "$(callarg send $(ncalls send) 3)"

echo "long words are cut to 4000 characters"
x4000=$(awk 'BEGIN{for(i=0;i<4000;i++) printf "x"}')
hear_out --terminal t7 "${x4000}yyyy"
check "5 thousand and some" "[voice] $x4000" "$(callarg send $(ncalls send) 3 | sed 's/  (Standing.*//')"
check "record also cut" "$x4000" "$(tail -n 1 "$(rec t7)" | cut -f6)"
hear_out --terminal t7 "$x4000"
check "exactly 4000 stays" "[voice] $x4000" "$(callarg send $(ncalls send) 3)"
hear_out --terminal t7 --typed "${x4000}z"
check "typed too" "[voice; typed] $x4000" "$(callarg send $(ncalls send) 3)"
w=$(awk 'BEGIN{for(i=0;i<1500;i++) printf "ab "}')
hear_out --terminal t7 "$w"
check "words are still words after the cut" "0" "$(callarg send $(ncalls send) 3 | sed 's/^\[voice\] //' | awk '{ if (length($0) > 4000) print 1 }' | wc -l | tr -d ' ')"
big=$(awk 'BEGIN{for(i=0;i<200000;i++) printf "w "}')
hear_out --terminal t7 "$big"
check "a huge input still works" "0" "$RC"

echo "cuts count UTF-8 characters, in any locale, and never end inside one"
# valid <text>: true when iconv passes every byte of it (its output is compared, not its status)
valid() { [ "$(printf '%s' "$1" | iconv -f UTF-8 -t UTF-8 2>/dev/null | wc -c | tr -d ' ')" = "$(printf '%s' "$1" | wc -c | tr -d ' ')" ]; }
valid "$(printf 'a\200')" && bad "the validity check accepts bad UTF-8" || ok
euro=$(printf '\342\202\254')
e4100=$(awk -v e="$euro" 'BEGIN{for(i=0;i<4100;i++) printf "%s", e}')
e1600=$(awk -v e="$euro" 'BEGIN{for(i=0;i<1600;i++) printf "%s", e}')
e4000=$(awk -v e="$euro" 'BEGIN{for(i=0;i<4000;i++) printf "%s", e}')
fresh_hear; put_status idle
for loc in unset C UTF-8; do
  case $loc in
    unset) hear_out_loc() { env -u LANG -u LC_ALL "$SHELL_UNDER_TEST" "$HEAR" "$@" 2>/dev/null; };;
    C)     hear_out_loc() { LANG=C LC_ALL=C "$SHELL_UNDER_TEST" "$HEAR" "$@" 2>/dev/null; };;
    UTF-8) hear_out_loc() { LC_ALL=en_US.UTF-8 "$SHELL_UNDER_TEST" "$HEAR" "$@" 2>/dev/null; };;
  esac
  : > "$STUB/calls"; rm -f "$(rec t7)"
  hear_out_loc --terminal t7 "$e4100" >/dev/null
  sent=$(callarg send 1 3 | sed 's/  (Standing.*//')
  check "[$loc] 4100 characters are cut to exactly 4000" "[voice] $e4000" "$sent"
  check "[$loc] the record has the same 4000" "$e4000" "$(tail -n 1 "$(rec t7)" | cut -f6)"
  : > "$STUB/calls"; rm -f "$(rec t7)"
  hear_out_loc --terminal t7 "$e1600" >/dev/null
  sent=$(callarg send 1 3 | sed 's/  (Standing.*//')
  check "[$loc] 1600 characters are not cut" "[voice] $e1600" "$sent"
  valid "$sent" && ok || bad "[$loc] a message of 1600 characters is valid UTF-8"
  valid "$(tail -n 1 "$(rec t7)" | cut -f6)" && ok || bad "[$loc] its record is valid UTF-8"
  e320=$(awk -v e="$euro" 'BEGIN{for(i=0;i<320;i++) printf "%s", e}')
  e300=$(awk -v e="$euro" 'BEGIN{for(i=0;i<300;i++) printf "%s", e}')
  : > "$STUB/calls"
  hear_out_loc --terminal t7 --interrupted "$e320" "x" >/dev/null
  check "[$loc] --interrupted is cut to 300 characters" "[voice; interrupted after: \"…$e300\"] x" "$(callarg send 1 3 | sed 's/  (Standing.*//')"
done
echo "text that is already invalid UTF-8 is cut without a crash"
bad8=$(printf 'ab\200\200\200\200%.0s' $(seq 1 1200))
: > "$STUB/calls"
LC_ALL=C "$SHELL_UNDER_TEST" "$HEAR" --terminal t7 "$bad8" >/dev/null 2>&1; check "invalid input status" "0" "$?"
check "and it was sent" "1" "$(ncalls send)"
echo "a long request is printed back cut to 400 characters"
e500=$(awk -v e="$euro" 'BEGIN{for(i=0;i<500;i++) printf "%s", e}')
e400=$(awk -v e="$euro" 'BEGIN{for(i=0;i<400;i++) printf "%s", e}')
fresh_hear; put_status blocked permission "approve $e500"
hear_out --terminal t7 --answer allow --shown "z"
check "changed text is 400 whole characters" "changed $e400" "$OUT"

echo "the caller's own terminal id never reaches hc (hc would mark the message with a sender)"
fresh_hear; put_status idle
HC_TERMINAL_ID=t9; export HC_TERMINAL_ID
hear_out --terminal t7 "hello"
unset HC_TERMINAL_ID
check "sent" "sent instruction" "$OUT"
check "hc was called" "get send" "$(callseq)"
check "hc saw no caller id" "-" "$(sort -u "$STUB/sender" | tr '\n' ' ' | sed 's/ $//')"
check "the record is the thread's, not the caller's" "1" "$(ls "$HERDR_VOICE_DIR/threads" | grep -c '^t7\.tsv$')"

finish
