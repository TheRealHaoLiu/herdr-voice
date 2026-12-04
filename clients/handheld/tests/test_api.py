"""The app's server calls (hvc/api.py) against the stand-in server (mock_server.py). Runs anywhere with Python 3 and the
`cryptography` package (for the stand-in's certificates); no device, screen, keyboard or sound needed.

    python3 tests/test_api.py          (scratch files go to $HVC_TEST_DIR, or a new temporary folder)
"""
import io, json, os, subprocess, sys, tempfile, time, unittest, wave

HERE = os.path.dirname(os.path.abspath(__file__))
SCRATCH = os.environ.get("HVC_TEST_DIR") or tempfile.mkdtemp(prefix="hvc-test-")
os.makedirs(SCRATCH, exist_ok=True)
os.environ["XDG_CONFIG_HOME"] = os.path.join(SCRATCH, "config")   # before store is imported: its folder is fixed then
sys.path.insert(0, os.path.dirname(HERE))
from hvc import api, store  # noqa: E402


def free_port():
    import socket
    while True:
        s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close()
        t = socket.socket()
        try:
            t.bind(("127.0.0.1", p + 1)); return p   # the certificate door is on the next port
        except OSError:
            pass
        finally:
            t.close()


def clip(secs=1.0):
    out = io.BytesIO()
    with wave.open(out, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000); w.writeframes(b"\x10\x00" * int(16000 * secs))
    return out.getvalue()


class AgainstMock(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.state = os.path.join(SCRATCH, "mock")
        os.makedirs(cls.state, exist_ok=True)
        cls.proc = subprocess.Popen([sys.executable, os.path.join(HERE, "mock_server.py"), cls.state, str(free_port())],
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        cls.link = cls.proc.stdout.readline().strip()
        server, key = api.pair(cls.link)
        c = store.config(); c["server"] = server; store.save_config(c)
        cls.a = api.Api(server, key, "handheld-t")

    @classmethod
    def tearDownClass(cls):
        cls.proc.terminate(); cls.proc.wait(5)

    def stream(self, last, want=1):
        got, end = [], time.time() + 5
        while len(got) < want and time.time() < end:
            r = self.a.announcements(last, wait=1)
            got += r["items"]; last = r["last"]
        return got, last

    def drained(self):
        """The stream's position after everything waiting on it."""
        last = self.a.announcements(-1)["last"]
        while True:
            r = self.a.announcements(last, wait=0)
            if not r["items"]:
                return last
            last = r["last"]

    def test_1_pairing_stored_the_certificate_authority(self):
        self.assertTrue(os.path.exists(store.CA))
        self.assertTrue(store.config()["server"].startswith("https://127.0.0.1:"))

    def test_2_sessions(self):
        rows = self.a.sessions()
        self.assertEqual([s["address"] for s in rows], ["t1", "box-a/t2", "box-b/t3"])

    def test_3_a_turn_replies_on_the_stream_and_collect_follows_it(self):
        last = self.drained()
        j = self.a.say("t1", "run the tests", spoken=False)
        self.assertEqual(j["status"], "working")
        self.assertEqual(j.get("spoken"), "")
        got, last = self.stream(last)
        self.assertEqual([(x["kind"], x["text"], x["play"]) for x in got], [("progress", "On it.", True)])
        self.assertTrue(got[0]["audio"])
        self.assertEqual(self.a.collect("t1")["status"], "working")
        got, last = self.stream(last)
        self.assertEqual(got[0]["text"], "Checking now.")
        ask = self.a.collect("t1")["ask"]
        self.assertEqual(ask["what"], "approve Bash(uptime)")
        self.assertTrue(self.a.answer("t1", "allow", ask["what"])["answered"])
        self.assertEqual(self.a.collect("t1")["status"], "idle")

    def test_4_history_and_the_persons_words_from_another_device(self):
        open(os.path.join(self.state, "other-device"), "w").close()
        try:
            last = self.drained()
            items = self.a.history("t1")
            self.assertEqual([x["who"] for x in items], ["me", "agent"])
            got, _ = self.stream(last)
            self.assertEqual([(x["kind"], x["text"]) for x in got], [("me", "typed elsewhere in t1")])
        finally:
            os.unlink(os.path.join(self.state, "other-device"))

    def test_5_hear_now_stop(self):
        self.assertTrue(self.a.hear(clip())["heard"].startswith("clip 1.0s 16000Hz ch1"))
        self.assertEqual(self.a.now("t1"), {"sent": True})
        self.assertTrue(self.a.stop("t1")["stopped"])

    def test_6_a_wrong_key_is_an_error_with_words(self):
        bad = api.Api(self.a.server, "wrong", "handheld-t")
        with self.assertRaises(api.ApiError) as e:
            bad.sessions()
        self.assertEqual(str(e.exception), "This device is not paired with this Mac (or was removed). Pair it again.")

    def test_8_pairing_waits_for_the_mac_and_says_how_it_ended(self):
        mode = os.path.join(self.state, "pair_mode")
        words = []
        try:
            for outcome, text in (("deny", "The pairing was refused on the Mac."),
                                  ("expire", "That pairing request has expired. Scan a new code.")):
                open(mode, "w").write(outcome)
                with self.assertRaises(api.ApiError) as e:
                    api.pair(self.link, progress=words.append)
                self.assertEqual(str(e.exception), text)
            open(mode, "w").write("allow")
            before = len(words)
            server, key = api.pair(self.link, progress=words.append)
            self.assertEqual(key, self.a.key)
            self.assertEqual(words[before:], ["Waiting for approval on the Mac…"])
        finally:
            os.path.exists(mode) and os.remove(mode)
        self.assertIn("POST /api/pair/wait client=None", open(os.path.join(self.state, "calls.log")).read())

    def test_7_a_bad_pairing_link(self):
        with self.assertRaises(api.ApiError):
            api.pair("https://127.0.0.1:1/#nothing")


if __name__ == "__main__":
    unittest.main(verbosity=1)
