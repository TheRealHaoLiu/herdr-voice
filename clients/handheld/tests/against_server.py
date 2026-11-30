"""Drives the app's server calls (hvc/api.py) for the server's own tests (server/tests/handheld.test.ts), which run the real
server against stand-ins. One JSON request per line on standard input, one JSON answer per line on standard output:

    {"op": "pair", "url": "<pairing link>", "client": "<device id>"}   -> {"server": ...}
    {"op": "call", "fn": "<Api method>", "args": [...]}                -> {"result": ...} or {"error": "...", "network": bool}

Needs XDG_CONFIG_HOME pointing at a scratch folder (the server's certificate authority is stored there by pairing).
"""
import base64, json, os, sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from hvc import api, store  # noqa: E402

a = None
for line in sys.stdin:
    req = json.loads(line)
    try:
        if req["op"] == "pair":
            server, key = api.pair(req["url"])
            c = store.config(); c["server"] = server; store.save_config(c)
            a = api.Api(server, key, req.get("client", "handheld"))
            out = {"server": server}
        else:
            args = [base64.b64decode(x["b64"]) if isinstance(x, dict) and "b64" in x else x for x in req.get("args", [])]
            out = {"result": getattr(a, req["fn"])(*args)}
    except api.ApiError as e:
        out = {"error": str(e), "network": isinstance(e, api.NetworkError)}
    sys.stdout.write(json.dumps(out) + "\n"); sys.stdout.flush()
