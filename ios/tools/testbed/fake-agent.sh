#!/bin/sh
# A fake coding agent for the test bed. Run it in a terminal of the isolated core.
# It reports itself as claude-code (OSC 7501), reads one line at a time and answers
# through the speak command, the way an agent given the standing instruction would.
#
#   <anything>            -> says "heard: <the line after [voice...]>"
#   ... announce <words>  -> says the words with --announce
#   ... relay <id> <words>-> speaks the words into thread <id> with --to
#   ... show <file> ...   -> says with --show <file>
#   ... ask permission    -> goes blocked (permission), waits for one key:
#                            "1" allows, esc denies; then says "allowed"/"denied"
#   ... ask permission b64:<request in base64, no padding>
#                         -> the same, asking for that request instead of "approve Bash: ls"
#   ... table             -> prints a table and a code block on its screen, then says so
#   ... work slowly       -> works for about 15 s, watching its keyboard, like Claude Code with a queue:
#                            a line submitted meanwhile WAITS (queued) and is handled once, when the work ends;
#                            esc (the stop key, logged KEY:esc) ends the work and hands the waiting lines back to the
#                            INPUT BOX, not submitted (the next typed line joins them); ctrl+enter as herdr-core sends it
#                            (ESC [27;5;13~), or ctrl+x ctrl+s (the send-now keys, logged KEY:sendnow) ends the work at
#                            once and the waiting lines are handled once
#   ... quit              -> exits
# Every received line is appended to $FAKE_AGENT_LOG (default: $HOME/fake-agent.log).
#
# Behaviours for the sessions screens, chosen by $FAKE_ASK / $FAKE_STATUS / $FAKE_BYPASS, which the `claude`
# shim in the test bed's home takes from the file $HOME/.fake-agent-mode (lines such as `ask=trust`, `status=1`;
# the `ask` line is used once):
#   FAKE_ASK=trust|browser|mode|splash  before it reports anything, it draws a question with two choices and a marker on
#                                the first; up and down move the marker, Enter confirms (the first answer of
#                                "trust" exits, as "No, exit" does); then it reports idle
#   FAKE_STATUS=1                it draws a status line (a permission mode, a context figure); shift+tab cycles the
#                                mode: ask (? for shortcuts) -> accept edits -> plan -> ask; with FAKE_BYPASS=1 the
#                                cycle goes through "bypass permissions" between plan and ask
# FAKE_BOX=1 (`box=1` in the mode file) draws the screen like Claude Code's: the last output, a "Queued" line per waiting
# message, then a rule, "❯ <the input box text>", a rule and the footer; it implies the key-aware loop.
# Keys, modes and answers are appended to the log as KEY:..., MODE:..., ASK:...
SAY="${SAY_CMD:-$HOME/.local/share/herdr-voice/say}"
LOG="${FAKE_AGENT_LOG:-$HOME/fake-agent.log}"
report() { printf '\033]7501;state=%s:app=%s%s\007' "$1" "${FAKE_APP:-claude-code}" "$2"; }
b64() { printf '%s' "$1" | base64 | tr -d '\n=' ; }
# Real agents read the terminal in raw mode; a cooked terminal would cut a message at 1024 bytes.
stty -icanon -ixon min 1 time 0 2>/dev/null

# --- keys as hex tokens: a state machine over " xx" tokens (ESC [ Z = shift+tab, ESC [ A / B = up / down)
nextkey() {   # sets $K to: enter, up, down, shifttab, other or eof; remembers a partial sequence in $KESC
  while [ -z "${KQ:-}" ]; do
    KQ=$(dd bs=4096 count=1 2>/dev/null | od -An -tx1 -v | tr '\n' ' ')
    case $KQ in *[0-9a-f]*) ;; *) K=eof; KQ=""; return;; esac
  done
  set -- $KQ; t=$1; shift; KQ="$*"
  if [ "${KESC:-0}" = 1 ]; then
    if [ "$t" = 5b ]; then KESC=2; K=partial; return; fi
    KESC=0
  elif [ "${KESC:-0}" = 2 ]; then
    KESC=0
    case $t in 5a) K=shifttab;; 41) K=up;; 42) K=down;; *) K=other;; esac; return
  fi
  case $t in 1b) KESC=1; K=partial;; 0d|0a) K=enter;; *) K=other; KCH=$t;; esac
}
draw_question() {   # $1 kind, $2 selected (1 or 2)
  case $1 in
    trust)   q="Do you trust the files in this folder?"; d="Quick safety check: the agent will be able to read files here."; a="No, exit"; b="Yes, I trust this folder";;
    browser) q="Do you want to use your browser?"; d="The agent can drive a browser tab for you."; a="No, keep browser tools off"; b="Yes, use my browser";;
    mode)    q="Choose the default permission mode"; d="You can change it later."; a="Ask before each change"; b="Accept edits automatically";;
  esac
  if [ "$1" = splash ]; then
    printf '\033[2J\033[H'
    printf '%s\n' "" " Welcome. This program needs a moment to prepare its workspace." " The license text is shown at the machine; press Enter there when it has been read." ""
    return
  fi
  m1=" "; m2=" "; [ "$2" = 1 ] && m1="❯" || m2="❯"
  printf '\033[2J\033[H'
  printf '%s\n' "" " $d" "" " $q" "" " $m1 1. $a" " $m2 2. $b" "" " Enter to confirm · Esc to cancel"
}
ask_stage() {
  sel=1; draw_question "$1" 1
  while :; do
    nextkey
    case $K in
      down) [ $sel = 1 ] && { sel=2; draw_question "$1" 2; };;
      up) [ $sel = 2 ] && { sel=1; draw_question "$1" 1; };;
      enter) printf 'ASK:%s:%s\n' "$1" "$sel" >> "$LOG"; printf '\033[2J\033[H'
             if [ "$1" = trust ] && [ $sel = 1 ]; then printf 'Exiting.\n'; exit 0; fi
             return;;
      eof) exit 0;;
    esac
  done
}
mode=ask; ctx=12
footer() {
  case $mode in
    ask) m='  ? for shortcuts';;
    accept) m='  ⏵⏵ accept edits on (shift+tab to cycle)';;
    plan) m='  ⏸ plan mode on (shift+tab to cycle)';;
    bypass) m='  ⏵⏵ bypass permissions on (shift+tab to cycle)';;
  esac
  printf '%s\n' '────────────────────────────────────────' "$m" "  [Sample Model] [ctx: ${ctx}%]"
}
cycle() {
  case $mode in
    ask) mode=accept;; accept) mode=plan;;
    plan) if [ -n "${FAKE_BYPASS:-}" ]; then mode=bypass; else mode=ask; fi;;
    *) mode=ask;;
  esac
  printf 'MODE:%s\n' "$mode" >> "$LOG"; footer
}

cur=""; TX=""; QSHOW=""
decode() { printf '%s' "$1" | xxd -r -p; }
draw() {   # the whole screen, only in box mode
  [ -n "${FAKE_BOX:-}" ] || return 0
  printf '\033[2J\033[H'
  [ -n "$TX" ] && printf '%s\n\n' "$TX"
  oldifs=$IFS; IFS='|'
  for qh in $QSHOW; do printf '  Queued · ctrl+enter to send now  %s\n' "$(decode "$qh")"; done
  IFS=$oldifs
  r='────────────────────────────────────────'
  printf '%s\n❯ %s\n%s\n  ? for shortcuts\n' "$r" "$(decode "$cur")" "$r"
}

[ -n "${FAKE_ASK:-}${FAKE_STATUS:-}${FAKE_BOX:-}" ] && stty -echo 2>/dev/null
if [ -n "${FAKE_ASK:-}" ]; then ask_stage "$FAKE_ASK"; printf 'Ready.\n'; fi
report idle ""
[ -n "${FAKE_STATUS:-}" ] && footer
draw

handle() {
  line=$1
  printf '%s\n' "$line" >> "$LOG"
  report working ""
  sleep 0.3
  body=${line%%  \(Standing instruction*}     # the person's words, without the standing instruction
  printf '> %s\n\n' "$body"                  # something on the terminal screen to read back
  case $body in
    *"ask permission"*)
      case $body in
        *"ask permission b64:"*) m=${body#*ask permission b64:}; m=${m%% *};;   # the request, base64 without padding
        *) m=$(b64 'approve Bash: ls');;
      esac
      report blocked ":kind=permission:msg=$m"
      key=$(dd bs=1 count=1 2>/dev/null | od -An -c | tr -d ' ')
      report working ""
      case $key in 1) "$SAY" "allowed";; *) "$SAY" "denied";; esac
      printf '%s\n' "KEY:$key" >> "$LOG";;
    *"show "*)
      f=${body#*show }; f=${f%% *}
      "$SAY" --show "$f" "here is the file";;
    *"announce "*)
      "$SAY" --announce "${body#*announce }";;
    *"relay "*)
      rest=${body#*relay }; to=${rest%% *}; "$SAY" --to "$to" "${rest#* }";;
    *table*)
      printf '%s\n' 'Results of the run' '' '| service | tests | status |' '|---------|-------|--------|' \
        '| api     | 120   | passed |' '| docs    | 14    | passed |' '| worker  | 33    | failed |' '' \
        'The failing case:' '' '```swift' 'func total(_ xs: [Int]) -> Int {' '    return xs.reduce(0, +)' '}' '```'
      "$SAY" "I put a table and some code on the screen.";;
    *"work slowly"*)
      printf 'working for a while (esc stops it)...\n'
      stty min 0 time 1 2>/dev/null
      end=$(( $(date +%s) + ${SLOW_SECS:-15} )); q=""; ended=""; prev=""
      while [ "$(date +%s)" -lt "$end" ] && [ -z "$ended" ]; do
        # bytes as " xx xx": a read returns what is there, or nothing after 0.1 s
        h=$(dd bs=4096 count=1 2>/dev/null | od -An -tx1 -v | tr '\n' ' ')
        # ctrl+enter arrives as ESC [27;5;13~
        case $(printf '%s' "$h" | tr -s ' ') in *"1b 5b 32 37 3b 35 3b 31 33 7e"*) ended=sendnow; h="";; esac
        for t in $h; do
          case $t in
            1b) ended=esc; break;;
            18) prev=18;;
            13) if [ "$prev" = 18 ]; then ended=sendnow; break; fi; cur="$cur 13"; prev="";;
            0d|0a) prev=""; if [ -n "$cur" ]; then q="$q${q:+|}$cur"; cur=""; fi;;
            *) prev=""; cur="$cur $t";;
          esac
        done
        if [ -n "$h" ]; then QSHOW=$q; draw; fi
      done
      if [ "$ended" = esc ]; then
        while :; do     # keys typed just before the stop key may still be arriving
          h=$(dd bs=4096 count=1 2>/dev/null | od -An -tx1 -v | tr '\n' ' ')
          case $h in *[0-9a-f]*) for t in $h; do case $t in 0d|0a) ;; *) cur="$cur $t";; esac; done;; *) break;; esac
        done
      fi
      stty -icanon -ixon min 1 time 0 2>/dev/null
      case $ended in
        esc) printf '%s\n' "KEY:esc" >> "$LOG"; printf 'stopped by esc\n'; "$SAY" "Stopped."
             # the stop key hands the waiting lines back to the input box; nothing is submitted
             back=$(printf '%s' "$q" | sed 's/|/ 20 /g'); cur="$back$cur"; q="";;
        sendnow) printf '%s\n' "KEY:sendnow" >> "$LOG"; printf 'taking the waiting message now\n'; "$SAY" "Moving on.";;
        *) "$SAY" "Finished the long job.";;
      esac
      QSHOW=""; report idle ""
      # the waiting lines are taken now, once each, in order
      oldifs=$IFS; IFS='|'; for qh in $q; do IFS=$oldifs; [ -n "$qh" ] && handle "$(decode "$qh")"; IFS='|'; done; IFS=$oldifs
      TX="> $body"; draw
      return;;
    *quit*) "$SAY" "bye"; report idle ""; exit 0;;
    *) said=$(printf '%s' "$body" | sed 's/^\[voice[^]]*\] //'); "$SAY" "heard: $said";;
  esac
  report idle ""
}

if [ -n "${FAKE_STATUS:-}" ] || [ -n "${FAKE_ASK:-}" ] || [ -n "${FAKE_BOX:-}" ]; then
  # key-aware loop: shift+tab cycles the mode; a line is handled at Enter
  while :; do
    nextkey
    case $K in
      shifttab) [ -n "${FAKE_STATUS:-}" ] && cycle;;
      enter) if [ -n "$cur" ]; then
               text=$(decode "$cur"); cur=""; draw
               ctx=$((ctx + 3)); handle "$text"; TX="> ${text%%  \(Standing instruction*}"; draw; [ -n "${FAKE_STATUS:-}" ] && footer
             fi;;
      other) cur="$cur $KCH"; { [ -n "${KQ:-}" ] || draw; };;
      eof) exit 0;;
    esac
  done
fi
while IFS= read -r line; do line="$(decode "$cur")$line"; cur=""; handle "$line"; done
