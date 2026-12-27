"""Run one XCTest command. Stop it when its app raises a file-access prompt or it hangs.

An unanswered prompt blocks the volume for every process on the Mac, even after the app
exits (#4763). Usage: run-xctest.py <app bundle ID> <time limit in seconds> <command...>
Exits 124 at the time limit and 125 on a prompt or when it cannot watch for one, otherwise
as the command did.
"""
import contextlib
import os
import re
import signal
import subprocess
import sys
import threading
import time

bundle, limit, command = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
# A handler that raised could end this script before it stops the command.
received = []
for number in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(number, lambda number, _: received.append(number))
# Only file access: a journey answers the Contacts prompt itself.
prompt = re.compile(r'AUTHREQ_PROMPTING: .*service=(kTCCServiceSystemPolicy\w+).*' + re.escape(bundle))
services = []


def stop():
    # A child of xcodebuild that survives it would keep the caller's pipe and locks open.
    # Darwin denies a signal to a group whose last process is exiting.
    with contextlib.suppress(ProcessLookupError, PermissionError):
        os.killpg(test.pid, signal.SIGTERM)
    with contextlib.suppress(subprocess.TimeoutExpired):
        test.wait(15)
    with contextlib.suppress(ProcessLookupError, PermissionError):
        os.killpg(test.pid, signal.SIGKILL)
    test.wait()


def watch():
    for line in log.stdout:
        if match := prompt.search(line):
            services.append(match[1])
            return


log = subprocess.Popen(
    ['log', 'stream', '--style', 'compact', '--predicate',
     'process == "tccd" AND eventMessage CONTAINS "AUTHREQ_PROMPTING"'],
    stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, text=True, errors='replace')
test = subprocess.Popen(command, start_new_session=True)
reader = threading.Thread(target=watch, daemon=True)
reader.start()
deadline = time.monotonic() + limit
# The reader ends on a prompt, or when the log does.
while ((status := test.poll()) is None and reader.is_alive() and not received
       and time.monotonic() < deadline):
    time.sleep(0.2)
# A signal during the cleanup below must not replace the reason for the stop.
interrupted = received[:1]
unwatched = not reader.is_alive()
log.terminate()
# Also after a normal exit, for the children it left.
stop()
# The log can hold a prompt from just before the command ended.
reader.join(15)
if services:
    status = 125
    print(f'Stopped the test run: {bundle} raised a privacy prompt ({services[0]}) that can block '
          'this Mac until it is closed. Close it as docs/agents/native-validation.md '
          'describes under "Keep Mac test apps off external drives".', file=sys.stderr)
elif interrupted:
    status = 128 + interrupted[0]
elif unwatched:
    status = 125
    print('Stopped the test run: `log stream` ended, so a privacy prompt would go unnoticed.',
          file=sys.stderr)
elif status is None:
    status = 124
    print(f'Stopped the test run: it did not finish within {limit} s. '
          'Check the screen for an unanswered prompt.', file=sys.stderr)
sys.exit(status if status >= 0 else 128 - status)
