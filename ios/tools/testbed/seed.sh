#!/bin/sh
# Put things in the test bed's isolated core for looking at the app: three fake agents, some spoken lines
# already in their threads, and a `herdr-app` note that groups them into spaces and tabs.
# Usage: sh seed.sh   (the test bed must be running: sh start.sh)
set -eu
D="$(cd "$(dirname "$0")" && pwd)"
. "$D/env.sh"
tb_core_up || { echo "seed: the test bed is not running" >&2; exit 1; }
SAY="$D/../../../host/say"
VOICE_DIR="$TB_HOME/.local/share/herdr-voice"
mkdir -p "$VOICE_DIR/threads"
start() { tb_env "$HC_REAL" run --bg --no-parent --name "$1" --cwd "$TB_HOME" env "FAKE_AGENT_LOG=$TB/log/$1.log" "$D/fake-agent.sh" >/dev/null; }
addr() {
  tb_env "$HC_REAL" ls --json | /usr/bin/python3 -c '
import json, sys
for t in json.load(sys.stdin)["terminals"]:
    if t.get("name") == sys.argv[1]: print(t["address"])' "$1"
}
say_as() { t=$1; shift; HERDR_VOICE_DIR="$VOICE_DIR" HC_TERMINAL_ID="$t" /bin/sh "$SAY" "$@"; }

for n in api-refactor docs-review release-notes; do
  [ -n "$(addr "$n")" ] || start "$n"
done
sleep 2
A="$(addr api-refactor)"; B="$(addr docs-review)"; C="$(addr release-notes)"
say_as "$A" --me --terminal "$A" --device test "How far along is the migration?"
say_as "$A" "Two of the five services are moved. The third is running its tests now."
say_as "$B" "I read all twelve pages. Three of them still describe the old login flow."
say_as "$C" --me --terminal "$C" --device test "Draft the notes for the next release."
say_as "$C" "Done. The draft is in the notes file; it mentions the new voice thread view."

# Herdr's own note: which space and tab each terminal sits in
NOTE='{"spaces":[
 {"id":"s1","name":"Services","folder":"/srv","tabs":[{"id":"tb1","name":"Migration","root":{"type":"row","children":[{"type":"block","content":{"terminal":"'"$A"'"}}]}}]},
 {"id":"s2","name":"Writing","folder":"/srv","tabs":[
   {"id":"tb2","name":"Docs","root":{"type":"row","children":[{"type":"block","content":{"terminal":"'"$B"'"}}]}},
   {"id":"tb3","name":"","root":{"type":"row","children":[{"type":"block","content":{"terminal":"'"$C"'"}}]}}]}]}'
CUR="$(printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"hello","params":{"generation":1}}' '{"jsonrpc":"2.0","id":2,"method":"doc.get","params":{"name":"herdr-app"}}' | (cat; sleep 1) | tb_env "$HC_REAL" connect | /usr/bin/python3 -c '
import json, sys
for l in sys.stdin:
    d = json.loads(l)
    if d.get("id") == 2: print(d["result"].get("version", 0))')"
REQ="$(/usr/bin/python3 -c '
import json, sys
print(json.dumps({"jsonrpc":"2.0","id":3,"method":"doc.set","params":{"name":"herdr-app","value":json.loads(sys.argv[1]),"version":int(sys.argv[2])}}))' "$NOTE" "$CUR")"
printf '%s\n%s\n' '{"jsonrpc":"2.0","id":1,"method":"hello","params":{"generation":1}}' "$REQ" | (cat; sleep 1) | tb_env "$HC_REAL" connect >/dev/null
echo "seeded: api-refactor=$A docs-review=$B release-notes=$C"
