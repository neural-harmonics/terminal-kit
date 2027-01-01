"""Run with python3 -B Tests/background_activity.py after swift build."""
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import time
import uuid

from headless import Peer


def sample(children):
    pids = ",".join(str(child.pid) for child in children)
    rows = subprocess.check_output(["ps", "-p", pids, "-o", "rss=,time="], text=True)
    memory, cpu = 0, 0
    assert len(rows.splitlines()) == len(children)
    for row in rows.splitlines():
        rss, elapsed = row.split()
        minutes, seconds = elapsed.split(":")
        memory += int(rss)
        cpu += int(minutes) * 60 + float(seconds)
    return memory, cpu


def exercise(daemon, duration):
    with tempfile.TemporaryDirectory() as home:
        children, watchers, owners = [], [], []
        try:
            for _ in range(6):
                record = dict(id=str(uuid.uuid4()).upper(), secret=uuid.uuid4().hex,
                              title="Disposable", folder=home, provider="Shell", terminalMode=True,
                              standaloneShell=True, executable="/bin/bash", startupCommand="read -r line")
                child = subprocess.Popen([daemon], stdin=subprocess.PIPE,
                                         env=dict(os.environ, HOME=home, CFFIXED_USER_HOME=home,
                                                  TERMINAL_KIT_RECORDS=home))
                children.append(child)
                child.stdin.write(json.dumps(record).encode())
                child.stdin.close()
                for _ in range(200):
                    if Path(home, record["id"]).exists():
                        break
                    time.sleep(0.025)
                owner = Peer(record)
                owners.append(owner)
                owner.send("claim")
                owner.until("control")
                watchers.append(Peer(record, "status/1"))
            time.sleep(1)
            start = sample(children)
            ready, _, _ = select.select([p.sock for p in watchers], [], [], duration)
            assert not ready, "Unexpected status traffic or silent session terminated"
            end = sample(children)
            print(f"{duration}s · 6 silent sessions · RSS {start[0]} → {end[0]} KiB · CPU {end[1]-start[1]:.2f}s")
            assert end[0] - start[0] < 6 * 1024
            assert end[1] - start[1] < max(1, duration * 0.05)
            for owner in owners:
                owner.type_line("done")
                owner.until("exit")
            for child in children:
                assert child.wait(timeout=5) == 0
            print("PASS bounded idle daemon resources, no periodic activity packets, shells responsive")
        finally:
            for peer in owners + watchers:
                peer.sock.close()
            for child in children:
                if child.poll() is None:
                    child.terminate()
                    child.wait(timeout=5)


if __name__ == "__main__":
    exercise(sys.argv[1] if len(sys.argv) > 1 else ".build/debug/TerminalDaemon",
             int(sys.argv[2]) if len(sys.argv) > 2 else 60)
