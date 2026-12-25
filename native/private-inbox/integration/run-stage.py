"""Bound one storage probe command, including the wait before XCTest starts."""

import contextlib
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
    # Keep the leader unreaped until the last signal so its PID cannot be
    # reused for another group. Descendants can outlive a leader that took TERM.
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(process.pid, sig)
        except ProcessLookupError:
            break
        except OSError as error:
            record(f"cleanup {sig.name} failed: {type(error).__name__}")
        if sig == signal.SIGTERM:
            time.sleep(2)

    # Darwin can deny a signal to an exiting group. Reap the leader and
    # verify absence separately. After wait, never send a real signal again.
    end = time.monotonic() + 5
    try:
        process.wait(timeout=5)
    except (OSError, subprocess.TimeoutExpired) as error:
        record(f"cleanup unconfirmed waiting for leader: {type(error).__name__}")
        return
    reported = False
    while time.monotonic() < end:
        try:
            os.killpg(process.pid, 0)
        except ProcessLookupError:
            record("process group stopped")
            return
        except OSError as error:
            if not reported:
                record(f"cleanup group check failed: {type(error).__name__}")
                reported = True
        time.sleep(0.05)
    record("cleanup unconfirmed for process group")


def interrupt(signum, frame):
    raise SystemExit(128 + signum)


def capture_stall(event):
    # Never wait here: the capture competes with whatever stalled the host.
    record(f"{event}, load {os.getloadavg()[0]:.0f} on {os.cpu_count()} CPUs")
    prefix = probe / f"stall-{stage}-{int(time.time())}"
    capture = """top -l 1 -o cpu -n 40 > "$1-top.log" 2>&1 &
for pid in $(pgrep -x StorageHost); do sample $pid 3 -file "$1-$pid.log"; done
wait"""
    try:
        return subprocess.Popen(
            ["/bin/zsh", "-fc", capture, "capture", str(prefix)],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError as error:
        record(f"stall capture failed: {type(error).__name__}")
        return None


def run():
    start = time.monotonic()
    deadline = start + budget
    if budget <= 0:
        record("verification budget exhausted")
        return 1
    record("started")
    process = subprocess.Popen(command, start_new_session=True)
    started = False
    capture = None
    polled = active = start
    try:
        if log:
            # Only the exec child consumes the credential pipe.
            sys.stdin.close()
        while True:
            now = time.monotonic()
            if now - polled >= 11:
                # The loop polls every second, so the host itself was held up.
                record(f"host did not run for {int(now - polled) - 1} seconds")
            polled = now
            result = process.poll()
            if log:
                position = log.tell()
                started = read_progress(started, result is not None)
                if log.tell() != position:
                    active = now
                elif started and result is None and now - active >= quiet:
                    # Before the 120-second test allowance ends the stalled test.
                    active = float("inf")
                    capture = capture_stall(f"no test output for {quiet} seconds")
            if result is not None:
                record(f"exited {result}")
                return 0 if result == 0 else 1
            if now >= deadline:
                record("deadline exceeded")
                return 1
            if log and not started and now - start >= startup:
                record("test session startup timed out before first test")
                capture = capture_stall("no test ran")
                return 124
            try:
                process.wait(timeout=min(1, deadline - now))
            except subprocess.TimeoutExpired:
                pass
    finally:
        if process.returncode is None:
            stop_group(process)
        if capture and capture.poll() is None:
            with contextlib.suppress(OSError):
                os.killpg(capture.pid, signal.SIGKILL)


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
        paused = re.search(r"StorageHost did not run for \d+ seconds", line)
        if paused:
            record(paused[0])


stage, seconds, startup_seconds, *command = sys.argv[1:]
probe = Path(os.environ["UNWIRED_STORAGE_PROBE"])
budget = int(seconds)
startup = int(startup_seconds)
quiet = int(os.environ.get("UNWIRED_STORAGE_QUIET_SECONDS", 60))
log = None
if stage.startswith("test-"):
    log = (probe / f"{stage}.log").open(encoding="utf-8", errors="replace")
signal.signal(signal.SIGTERM, interrupt)
signal.signal(signal.SIGINT, interrupt)
sys.exit(run())
