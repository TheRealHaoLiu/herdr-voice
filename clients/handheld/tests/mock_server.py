"""A stand-in for the herdr-voice server (server/ in this repository), for testing the app with no server or host involved.

Usage: mock_server.py <state-dir> [port]     (HTTPS on 127.0.0.1:<port>, CA certificate on <port>+1)
Prints the pairing link to use. Speaks the same JSON the real server does for the calls the app makes: replies come back on
the device's stream (/api/announcements), and a collect only says whether the agent is still working or what it asks.
"""
import base64, datetime, http.server, io, ipaddress, json, math, os, ssl, struct, sys, threading, time, urllib.parse, wave

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID

STATE, PORT = sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 47999
KEY, CODE = "mock-access-key-0123456789", "mockcode123"
os.makedirs(STATE, exist_ok=True)


def make_certs():
    now = datetime.datetime.now(datetime.timezone.utc)
    def cert(subject, issuer, pub, signer, ca):
        b = (x509.CertificateBuilder().subject_name(subject).issuer_name(issuer).public_key(pub)
             .serial_number(x509.random_serial_number()).not_valid_before(now - datetime.timedelta(days=1))
             .not_valid_after(now + datetime.timedelta(days=30))
             .add_extension(x509.BasicConstraints(ca=ca, path_length=None), critical=True))
        if not ca:
            b = b.add_extension(x509.SubjectAlternativeName([x509.IPAddress(ipaddress.ip_address("127.0.0.1"))]), critical=False)
        return b.sign(signer, hashes.SHA256())
    name = lambda cn: x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, cn)])
    cak, leafk = ec.generate_private_key(ec.SECP256R1()), ec.generate_private_key(ec.SECP256R1())
    ca = cert(name("mock CA"), name("mock CA"), cak.public_key(), cak, True)
    leaf = cert(name("127.0.0.1"), name("mock CA"), leafk.public_key(), cak, False)
    pem = serialization.Encoding.PEM
    open(f"{STATE}/ca.crt", "wb").write(ca.public_bytes(pem))
    open(f"{STATE}/leaf.crt", "wb").write(leaf.public_bytes(pem))
    open(f"{STATE}/leaf.key", "wb").write(leafk.private_bytes(pem, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))


def beep(secs=0.5, hz=660):
    out = io.BytesIO()
    with wave.open(out, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(24000)
        w.writeframes(b"".join(struct.pack("<h", int(9000 * math.sin(2 * math.pi * hz * i / 24000))) for i in range(int(24000 * secs))))
    return base64.b64encode(out.getvalue()).decode()


SESSIONS = [
    {"address": "t1", "machine": "This machine", "name": "notes", "title": None, "status": "idle", "folder": "notes", "active_ms": 3},
    {"address": "box-a/t2", "machine": "box-a", "name": None, "title": "patch pass", "status": "working", "folder": "deploy", "active_ms": 2},
    {"address": "box-b/t3", "machine": "box-b", "name": "assistant", "title": None, "status": "blocked", "folder": "helper", "active_ms": 1},
]
calls, turns = [], {}
# The device's stream (/api/announcements): the agent's spoken lines arrive here, as they do from the real server.
stream, stream_lock, next_id = [], threading.Condition(), [0]


def speak(t, text, hz=660, kind="progress"):
    with stream_lock:
        next_id[0] += 1
        stream.append({"id": next_id[0], "kind": kind, "address": t, "seq": next_id[0], "who": "agent", "from": t, "relayed": None,
                       "text": text, "file": False, "play": kind != "me", "say": text if kind != "me" else "",
                       "audio": beep(0.3, hz) if kind != "me" else None})
        stream_lock.notify_all()


pair_polls = [0]


class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, obj, code=200):
        body = json.dumps(obj).encode()
        self.send_response(code); self.send_header("content-type", "application/json"); self.send_header("content-length", str(len(body)))
        self.end_headers(); self.wfile.write(body)

    def handle_any(self):
        u = urllib.parse.urlsplit(self.path); q = urllib.parse.parse_qs(u.query)
        body = self.rfile.read(int(self.headers.get("content-length") or 0))
        calls.append(f"{self.command} {u.path} client={self.headers.get('x-voice-client')}")
        open(f"{STATE}/calls.log", "a").write(calls[-1] + "\n")
        if u.path == "/api/pair":
            ok = json.loads(body or b"{}").get("code") == CODE
            if ok:
                pair_polls[0] = 0
                return self.reply({"request": "req-1", "expires_in": 120}, 202)  # a valid code only asks; the Mac answers
            return self.reply({"error": "That code has expired or was already used. Show a new one."}, 403)
        if u.path == "/api/pair/wait":
            # the outcome is the word in STATE/pair_mode: allow (default), deny, expire; the first poll is always "still waiting"
            mode = open(f"{STATE}/pair_mode").read().strip() if os.path.exists(f"{STATE}/pair_mode") else "allow"
            pair_polls[0] += 1
            if json.loads(body or b"{}").get("request") != "req-1" or mode == "expire":
                return self.reply({"error": "That pairing request has expired. Scan a new code."}, 403)
            if pair_polls[0] == 1:
                return self.reply({"pending": True})
            if mode == "deny":
                return self.reply({"error": "The pairing was refused on the Mac."}, 403)
            return self.reply({"key": KEY})
        if self.headers.get("x-voice-key") != KEY:
            return self.reply({"error": "This device is not paired with this Mac (or was removed). Pair it again."}, 401)
        t = q.get("t", [""])[0]
        if u.path == "/api/sessions":
            return self.reply({"sessions": SESSIONS, "device": self.headers.get("x-voice-client"), "pin": {"device": None, "mine": False}})
        if u.path == "/api/announcements":
            after, wait = int(q.get("after", ["-1"])[0]), min(float(q.get("wait", ["0"])[0]), 3)
            with stream_lock:
                if after < 0:
                    return self.reply({"items": [], "last": next_id[0] if not stream else stream[0]["id"] - 1, "epoch": 1})
                stream[:] = [x for x in stream if x["id"] > after]
                if not stream and wait:
                    stream_lock.wait(wait)
                items = [x for x in stream if x["id"] > after]
            return self.reply({"items": items, "last": items[-1]["id"] if items else after, "epoch": 1})
        if u.path == "/api/hear":
            try:
                w = wave.open(io.BytesIO(body)); n, rate, ch = w.getnframes(), w.getframerate(), w.getnchannels()
                s = struct.unpack("<%dh" % (n * ch), w.readframes(n))
                heard = f"clip {n / rate:.1f}s {rate}Hz ch{ch} peak {max(abs(v) for v in s) if s else 0}"
            except Exception as e:
                heard = f"bad wav: {e}"
            return self.reply({"heard": heard})
        if u.path == "/api/say":
            words = json.loads(body)["text"]
            if os.path.exists(f"{STATE}/steer"):  # pretend the session is mid-step
                return self.reply({"heard": words, "steered": True, "status": "working"})
            turns[t] = 0
            speak(t, "On it.", 880)
            return self.reply({"heard": words, "status": "working", "spoken": "", "audio": None})
        if u.path == "/api/collect":
            turns[t] = turns.get(t, 0) + 1
            if t.startswith("box-b") or turns[t] == 2:
                return self.reply({"status": "blocked", "spoken": "", "audio": None, "blocked": True,
                                   "ask": {"text": "It is asking for permission: Bash(uptime)", "what": "approve Bash(uptime)", "shown": "Bash(uptime)",
                                           "can": True, "audio": beep(0.2, 440), "say": "It is asking for your permission."}})
            if turns[t] == 1:
                speak(t, "Checking now.", 660)
                return self.reply({"status": "working", "spoken": "", "audio": None})
            speak(t, "All done. Everything looks healthy and nothing needs you.", 520)
            return self.reply({"status": "idle", "spoken": "", "audio": None, "screen": ""})
        if u.path == "/api/answer":
            turns[t] = 5
            return self.reply({"answered": True, "choice": q.get("choice", [""])[0], "status": "working"})
        if u.path == "/api/history":
            items = [{"seq": 1, "who": "me", "text": f"earlier question in {t}"}, {"seq": 2, "who": "agent", "text": f"earlier answer in {t}"}]
            if os.path.exists(f"{STATE}/long"):  # enough to scroll through
                items = [{"seq": i, "who": "agent" if i % 2 else "me", "text": f"line {i} of a longer conversation in {t}"} for i in range(1, 15)]
            if os.path.exists(f"{STATE}/other-device"):  # the person's own words from another device arrive on the stream
                speak(t, f"typed elsewhere in {t}", kind="me")
            return self.reply({"items": items, "reading": 0})
        if u.path == "/api/now":
            return self.reply({"sent": True})
        if u.path == "/api/stop":
            return self.reply({"stopped": True, "status": "idle"})
        self.reply({"error": "not found"}, 404)

    do_GET = do_POST = handle_any


class CA(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        body = open(f"{STATE}/ca.crt", "rb").read() if self.path == "/ca.crt" else b""
        self.send_response(200 if body else 404); self.send_header("content-length", str(len(body))); self.end_headers(); self.wfile.write(body)


make_certs()
srv = http.server.ThreadingHTTPServer(("127.0.0.1", PORT), H)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); ctx.load_cert_chain(f"{STATE}/leaf.crt", f"{STATE}/leaf.key")
srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
threading.Thread(target=http.server.ThreadingHTTPServer(("127.0.0.1", PORT + 1), CA).serve_forever, daemon=True).start()
print(f"https://127.0.0.1:{PORT}/#pair={CODE}", flush=True)
srv.serve_forever()
