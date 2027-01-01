"""Smoke test the installed protocol without a window, provider or saved user state."""
import base64
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile
import time
import uuid


class Peer:
    def __init__(self, record, mode="hello/1"):
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.settimeout(5)
        self.sock.connect(f'/tmp/osa-{os.getuid()}/{record["id"]}')
        self.generation = 0
        self.send(mode, record["id"] + record["secret"])
        self.snapshot = self.receive()
        assert self.snapshot["kind"] == "snapshot"

    def send(self, kind, value=""):
        payload = json.dumps(dict(kind=kind, value=value, generation=self.generation, sequence=0)).encode()
        self.sock.sendall(struct.pack(">I", len(payload)) + payload)

    def receive(self):
        size, = struct.unpack(">I", self.sock.recv(4, socket.MSG_WAITALL))
        return json.loads(self.sock.recv(size, socket.MSG_WAITALL))

    def until(self, kind):
        output = b""
        while True:
            packet = self.receive()
            if packet["kind"] == "delta":
                payload = packet["delta"]["payload"]
                if "output" in payload:
                    output += base64.b64decode(payload["output"]["_0"])
            if packet["kind"] == kind:
                if kind == "control":
                    self.generation = packet["generation"]
                return output

    def type_line(self, text):
        self.send("input", base64.b64encode((text + "\r").encode()).decode())


def exercise(daemon):
    with tempfile.TemporaryDirectory() as root:
        record = dict(id=str(uuid.uuid4()).upper(), secret=uuid.uuid4().hex, title="Disposable",
                      folder=root, provider="Shell", terminalMode=True, standaloneShell=True,
                      executable="/bin/bash", startupCommand="echo READY; read reply; echo \"$reply\" > result; "
                                     "printf 'Password: '; read -s discarded")
        child = subprocess.Popen([daemon], stdin=subprocess.PIPE,
                                 env=dict(os.environ, HOME=root, CFFIXED_USER_HOME=root, TERMINAL_KIT_RECORDS=root))
        try:
            child.stdin.write(json.dumps(record).encode())
            child.stdin.close()
            for _ in range(200):
                if Path(root, record["id"]).exists():
                    break
                time.sleep(0.025)
            watcher = Peer(record, "status/1")
            state = watcher.snapshot
            assert state["sessionActivity"]["kind"] == "interactive"
            assert not state["value"] and not {"requestID", "shellActivity", "terminalFrame", "delta"} & state.keys()
            assert "READY" not in json.dumps(state) and record["secret"] not in json.dumps(state)
            a = Peer(record)
            a.send("claim")
            a.until("control")
            b = Peer(record)
            b.send("claim")
            b.until("control")
            a.until("controlRevoked")
            a.type_line("wrong")
            a.sock.close()
            b.sock.close()
            time.sleep(0.3)
            c = Peer(record)
            c.send("claim")
            assert b"READY" in c.until("control")
            c.type_line("right")
            prompt = watcher.receive()
            assert prompt["sessionActivity"] == {"kind": "possibleSignIn", "live": True}
            assert not prompt["value"] and "Password" not in json.dumps(prompt)
            preview = Peer(record, "preview/1")
            assert not preview.snapshot["value"] and not preview.snapshot["terminalFrame"]["drawing"]
            preview.sock.close()
            print("PASS simulated sign-in hides prompt, activity details and the preview buffer")
            c.type_line("")
            c.until("exit")
            c.sock.close()
            watcher.until("exit")
            watcher.sock.close()
            print("PASS read-only session activity, no terminal data, no lease changes")
            assert child.wait(timeout=5) == 0
            assert Path(root, "result").read_text().strip() == "right"
            assert not Path(root, record["id"]).exists()
            print("PASS owner transfer, detached PTY, replay and exit", record["id"], child.pid)
        finally:
            if child.poll() is None:
                child.terminate()
                child.wait(timeout=5)


if __name__ == "__main__":
    exercise(sys.argv[1] if len(sys.argv) > 1 else ".build/debug/TerminalDaemon")
