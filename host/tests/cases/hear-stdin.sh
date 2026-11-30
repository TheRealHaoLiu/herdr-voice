# hear --stdin: the free texts come from standard input, one "<name><TAB><value>" line each.
. "$TESTS/lib.sh"

# hear_in <input> <args...>: hear with the input on standard input
hear_in() {
  _in=$1; shift
  OUT=$(printf '%s' "$_in" | "$SHELL_UNDER_TEST" "$HEAR" "$@" 2>"$CASE_DIR/stderr"); RC=$?; ERR=$(cat "$CASE_DIR/stderr")
}
sent_plain() { callarg send $(ncalls send) 3 | sed 's/  (Standing.*//'; }

echo "words from standard input"
fresh_hear; put_status idle
hear_in "words${TAB}hello there" --stdin --terminal t7
check "output" "sent instruction" "$OUT"
check "status" "0" "$RC"
check "the message" "[voice] hello there" "$(sent_plain)"
check "the record" "hello there" "$(cut -f6 "$(rec t7)")"
hear_in "words${TAB}no final newline
" --stdin --terminal t7
check "a final newline is fine" "[voice] no final newline" "$(sent_plain)"

echo "quotes, dollars, backticks and non-ASCII arrive unchanged"
w='it'"'"'s "quoted" $(id) `id` ; rm -rf x caf'"$(printf '\303\251')"' 日本'
hear_in "words${TAB}$w" --stdin --terminal t7
check "hostile text" "[voice] $w" "$(sent_plain)"
check "nothing was run" "0" "$(ls "$CASE_DIR" | grep -c uid)"

echo "a tab inside the value is kept until the cleaning turns it into a space"
hear_in "words${TAB}a${TAB}b" --stdin --terminal t7
check "tab in value" "[voice] a b" "$(sent_plain)"

echo "all four fields, with the fixed tokens as arguments"
hear_in "words${TAB}hi
interrupted${TAB}the last bit
image${TAB}/tmp/a b.png
" --stdin --terminal t7 --device d.1 --typed --unheard 2
check "tag" "[voice; typed; interrupted after: \"…the last bit\"; 2 spoken lines not heard] [image: /tmp/a b.png] hi" "$(sent_plain)"
check "device in the record" "d.1" "$(tail -n 1 "$(rec t7)" | cut -f4)"

echo "validation and cleaning apply to the values"
hear_in "words${TAB}hi
image${TAB}/tmp/a;b.png" --stdin --terminal t7
check "bad image path" "2" "$RC"
hear_in "words${TAB}$(printf 'esc \033[31mred\007 end')" --stdin --terminal t7
check "control characters dropped" "[voice] esc [31mred end" "$(sent_plain)"
hear_in "words${TAB}   " --stdin --terminal t7
check "nothing to say" "2" "$RC"
hear_in "words${TAB}uh um" --stdin --terminal t7
check "tidied to nothing" "not-sent empty" "$OUT"
x4100=$(awk 'BEGIN{for(i=0;i<4100;i++) printf "x"}')
hear_in "words${TAB}$x4100" --stdin --terminal t7
check "long words are cut" "[voice] $(printf '%s' "$x4100" | cut -c1-4000)" "$(sent_plain)"
hear_in "interrupted${TAB}$x4100
words${TAB}z" --stdin --terminal t7
case $(sent_plain) in "[voice; interrupted after: \"…xxx"*"\"] z") ok;; *) bad "interrupted from stdin";; esac

echo "--shown from standard input"
fresh_hear; put_status blocked permission "approve Bash: ls -la"
hear_in "shown${TAB}Bash: ls -la" --stdin --terminal t7 --answer allow
check "allow with the same request" "answered allow" "$OUT"
hear_in "shown${TAB}Bash: rm -rf x" --stdin --terminal t7 --answer allow
check "a different request" "changed Bash: ls -la" "$OUT"
check "pressed once only" "1" "$(ncalls keys)"
hear_in "" --terminal t7 --answer allow
check "allow without shown (no --stdin)" "2" "$RC"
hear_in "words${TAB}x" --stdin --terminal t7 --answer allow
check "unknown for this mode: words with an answer" "2" "$RC"

echo "wrong use"
fresh_hear; put_status idle
for in in "" "
" "no tab here" "words${TAB}a
no tab" "color${TAB}red" "words${TAB}a
words${TAB}b" "words${TAB}a
interrupted${TAB}x
interrupted${TAB}y" "Words${TAB}a" " words${TAB}a" "words${TAB}a

"; do
  hear_in "$in" --stdin --terminal t7
  check "[$(printf '%s' "$in" | tr '\n\t' '/>')] exit 2" "2" "$RC"
  check "[$(printf '%s' "$in" | tr '\n\t' '/>')] no stdout" "" "$OUT"
done
check "nothing was sent or read" "00" "$(ncalls send)$(ncalls get)"
echo "the same field both ways"
hear_in "words${TAB}b" --stdin --terminal t7 "a"; check "words twice" "2" "$RC"
hear_in "interrupted${TAB}b
words${TAB}c" --stdin --terminal t7 --interrupted "a"; check "interrupted twice" "2" "$RC"
hear_in "image${TAB}/tmp/b.png
words${TAB}c" --stdin --terminal t7 --image /tmp/a.png; check "image twice" "2" "$RC"
fresh_hear; put_status blocked permission "approve x"
hear_in "shown${TAB}x" --stdin --terminal t7 --answer allow --shown x; check "shown twice" "2" "$RC"
check "nothing was pressed" "0" "$(ncalls keys)"
echo "arguments work as before"
fresh_hear; put_status idle
hear_out --terminal t7 "plain words"
check "argument words" "[voice] plain words" "$(sent_plain)"
echo "the usage names --stdin"
case $("$SHELL_UNDER_TEST" "$HEAR" --help) in *--stdin*) ok;; *) bad "help names --stdin";; esac

finish
