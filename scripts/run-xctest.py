"""Run one XCTest command. Stop it when its app raises a file-access prompt or it hangs.

An unanswered prompt blocks the volume for every process on the Mac, even after the app
exits (#4763). Usage: run-xctest.py <app bundle ID> <time limit in seconds> <command...>
"""
import re
import signal
import subprocess
import sys
import threading

bundle, limit, command = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
for number in (signal.SIGINT, signal.SIGTERM):
    signal.signal(number, lambda received, _: sys.exit(128 + received))
# Only file access: a journey answers the Contacts prompt itself.
prompt = re.compile(r'AUTHREQ_PROMPTING: .*service=(kTCCServiceSystemPolicy\w+).*' + re.escape(bundle))
services = []


def stop():
    test.terminate()
    try:
        test.wait(15)
    except subprocess.TimeoutExpired:
        test.kill()


def watch():
    for line in log.stdout:
        if match := prompt.search(line):
            services.append(match[1])
            stop()
            return


log = subprocess.Popen(
    ['log', 'stream', '--style', 'compact', '--predicate',
     'process == "tccd" AND eventMessage CONTAINS "AUTHREQ_PROMPTING"'],
    stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, text=True)
test = subprocess.Popen(command)
threading.Thread(target=watch, daemon=True).start()
try:
    status = test.wait(limit)
except subprocess.TimeoutExpired:
    status = 124
    print(f'Stopped the test run: it did not finish within {limit} s. '
          'Check the screen for an unanswered prompt.', file=sys.stderr)
finally:
    log.terminate()
    if test.poll() is None:
        stop()
if services:
    status = 1
    print(f'Stopped the test run: {bundle} raised a privacy prompt ({services[0]}) that can block '
          'this Mac until it is closed. Close it as docs/agents/native-validation.md '
          'describes under "Keep Mac test apps off external drives".', file=sys.stderr)
sys.exit(status if status >= 0 else 128 - status)
