# hear: tidying of spoken words (two rules, both only delete), typed words untouched, nothing left.
. "$TESTS/lib.sh"
fresh_hear; put_status idle
hear_out --terminal t7 "prime"          # the instruction is given; later messages are bare
I=1
# tidy <words...>: what the agent receives after the tag
tidy() {
  hear_out --terminal t7 "$@"
  I=$(ncalls send)
  callarg send $I 3 | sed 's/^\[voice[^]]*\] //'
}
# recorded: the words as the record has them
recorded() { tail -n 1 "$(rec t7)" | cut -f6; }

echo "rule one: the sounds um, uh, er, erm are dropped"
check "um uh" "so run the tests" "$(tidy "um so uh run the tests")"
check "capital kept as spoken, not moved" "so run it" "$(tidy "Um so run it")"
check "comma goes with the filler" "so" "$(tidy "Um, so")"
check "in the middle" "I think, we should go" "$(tidy "I think, uh, we should go")"
check "elongated um uh" "go" "$(tidy "ummm uhhh go")"
check "er and erm" "go now" "$(tidy "er go erm now")"
check "any case" "go" "$(tidy "UM Uh ER go")"
check "at the end" "go on" "$(tidy "go on um")"
check "filler with a full stop" "go on" "$(tidy "go on uh.")"
check "words that only contain a filler stay" "umbrella error hummus erase" "$(tidy "umbrella error hummus erase")"
check "hyphenated stays" "uh-huh sure" "$(tidy "uh-huh sure")"
check "mm hmm ah are not on the list" "mm hmm ah" "$(tidy "mm hmm ah")"
check "like and you know stay" "like you know like" "$(tidy "like you know like")"
check "apostrophe words stay" "er's um's" "$(tidy "er's um's")"
check "Chinese passes" "你好 世界" "$(tidy "um 你好 uh 世界")"
check "the record holds the tidied words" "你好 世界" "$(recorded)"
check "quoted filler" "go" "$(tidy "\"um\" go")"

echo "rule two: a word or short phrase said twice in a row is kept once"
check "word" "the cat" "$(tidy "the the cat")"
check "later copy kept, with its punctuation" "right. Next" "$(tidy "Right, right. Next")"
check "case ignored, later copy kept" "the Cat" "$(tidy "The the Cat")"
check "phrase" "go to the store now" "$(tidy "go to the store the store now")"
check "six words" "a b c d e f" "$(tidy "a b c d e f a b c d e f")"
check "seven words are too long" "a b c d e f g a b c d e f g" "$(tidy "a b c d e f g a b c d e f g")"
check "three in a row" "ha" "$(tidy "ha ha ha")"
check "not in a row stays" "the cat and the dog" "$(tidy "the cat and the dog")"
check "numbers stay" "four four three" "$(tidy "four four three")"
check "digits stay" "44 44" "$(tidy "44 44")"
check "oh stays" "oh oh no" "$(tidy "oh oh no")"
check "no no becomes no" "no" "$(tidy "no no")"
check "filler between copies" "the cat" "$(tidy "the um the cat")"
check "a filler removal makes copies meet" "so we go" "$(tidy "so uh so we go")"

echo "both rules only delete"
for s in "um I I think the the plan is is fine uh" "Well, well, that that is it. It is it is."; do
  out=$(tidy "$s")
  keep=1
  for w in $out; do case " $s " in *" $w "*) ;; *) keep=0;; esac; done
  check "every output word was spoken: $s" "1" "$keep"
  [ ${#out} -le ${#s} ] && ok || bad "never longer"
done
check "nothing is capitalised or punctuated" "i think it is fine" "$(tidy "um i i think it is is fine")"
check "no new punctuation" "yes no" "$(tidy "yes um no")"

echo "typed words are never tidied"
check "typed untouched" "um the the cat uh" "$(tidy --typed "um the the cat uh")"
check "typed tag" "[voice; typed] um the the cat uh" "$(callarg send $(ncalls send) 3)"
check "typed record untouched" "um the the cat uh" "$(recorded)"

echo "nothing left: nothing is sent, nothing recorded"
n=$(wc -l < "$(rec t7)" | tr -d ' '); sends=$(ncalls send); gets=$(ncalls get)
for s in "um" "um uh" "Um, uh. er?" "erm" "." "..." ", ,"; do
  hear_out --terminal t7 "$s"
  check "[$s] status" "0" "$RC"
  check "[$s] output" "not-sent empty" "$OUT"
done
check "no send" "$sends" "$(ncalls send)"
check "no status read either" "$gets" "$(ncalls get)"
check "no record line" "$n" "$(wc -l < "$(rec t7)" | tr -d ' ')"
hear_out --terminal t7 --typed "um"
check "typed um alone is sent" "sent" "$OUT"
hear_out --terminal t7 ""; check "empty words are wrong use" "2" "$RC"
hear_out --terminal t7 "   "; check "blank words are wrong use" "2" "$RC"
hear_out --terminal t7 "$(printf '\t\n ')"; check "whitespace words are wrong use" "2" "$RC"

echo "whitespace in words"
check "tabs and newlines become spaces" "one two three" "$(tidy "one${TAB}two
three")"
check "trimmed" "padded" "$(tidy "   padded   ")"
check "typed whitespace flattened too" "a  b" "$(tidy --typed "a${TAB}${TAB}b")"

finish
