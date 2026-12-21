"""Bound one storage probe command, including the wait before XCTest starts."""

import os
import re
import signal
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path


def record(event):
    # No command arguments, environment, test parameters or assertion output.
    message = f"{datetime.now(timezone.utc).isoformat()} {stage} {event}"
    try:
        with (probe / "progress.log").open("a") as progress:
            print(message, file=progress)
    except OSError:
        # Even a full disk must not prevent simulator or build cleanup.
        try:
            os.write(2, f"Storage progress log unavailable. {message}\n".encode())
        except OSError:
            pass


def stop_group(process):
    # The leader can exit on TERM while a descendant keeps the result bundle open.
    try:
        os.killpg(process.pid, signal.SIGTERM)
        end = time.monotonic() + 2
        while time.monotonic() < end:
            process.poll()
            os.killpg(process.pid, 0)
            time.sleep(0.05)
        os.killpg(process.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    process.wait(timeout=5)


def interrupt(signum, frame):
    raise SystemExit(128 + signum)


def run():
    start = time.monotonic()
    deadline = start + budget
    if budget <= 0:
        record("verification budget exhausted")
        return 1
    record("started")
    process = subprocess.Popen(command, start_new_session=True)
    started = False
    try:
        if log:
            # Only the exec child consumes the credential pipe.
            sys.stdin.close()
        while True:
            result = process.poll()
            if log:
                started = read_progress(started, result is not None)
            if result is not None:
                record(f"exited {result}")
                return 0 if result == 0 else 1
            now = time.monotonic()
            if now >= deadline:
                record("deadline exceeded")
                return 1
            if log and not started and now - start >= startup:
                record("test session startup timed out before first test")
                return 124
            try:
                process.wait(timeout=min(1, deadline - now))
            except subprocess.TimeoutExpired:
                pass
    finally:
        if process.returncode is None:
            stop_group(process)


def read_progress(started, finished):
    while True:
        offset = log.tell()
        line = log.readline()
        if not line or (not finished and not line.endswith("\n")):
            # The next write may complete a partial test marker.
            log.seek(offset)
            return started
        if not started and re.search(r"Test run started|Test Case .* started", line):
            record("test run started")
            started = True
        match = re.search(r"◇ Test (\w+)\([^)]*\) started\.", line)
        if match:
            started = True
            record("test started " + match[1])


stage, seconds, startup_seconds, *command = sys.argv[1:]
probe = Path(os.environ["UNWIRED_STORAGE_PROBE"])
budget = int(seconds)
startup = int(startup_seconds)
log = None
if stage.startswith("test-"):
    log = (probe / f"{stage}.log").open(encoding="utf-8", errors="replace")
signal.signal(signal.SIGTERM, interrupt)
signal.signal(signal.SIGINT, interrupt)
sys.exit(run())
