"""Join one successful XCUITest log to the app's uptime events on the same device."""
import json
import math
import re
import sys
from pathlib import Path

log = Path(sys.argv[1]).read_text()
events = [json.loads(line) for line in Path(sys.argv[2]).read_text().splitlines()]


def times(event):
    return [e["uptime"] for e in events if e["event"] == event]


launches = times("launch")
if len(launches) != 11 or "** TEST EXECUTE SUCCEEDED **" not in log:
    sys.exit("Expected one seed, ten launches and a successful test")

if any(t >= launches[1] for t in times("provider-body")):
    sys.exit("Provider read after priming")

stalls = [e for e in events if e["event"] == "stall"]
windows = re.findall(r"WINDOW (\w+) ([\d.]+) ([\d.]+)", log)
counts = {"launch": 10, "switch": 21, "Outlook": 10, "Gmail": 10, "query": 10}
samples = {name: [] for name in counts}
overlap = []
for name, start, end in windows:
    if name not in counts:
        continue
    start, end = float(start), float(end)
    if name == "launch":
        if not start <= launches[len(samples[name]) + 1] <= end:
            sys.exit("Missing launch in sample")
    elif name != "query":
        touches = [t for t in times("touch") if start <= t <= end]
        if len(touches) != 1:
            sys.exit(f"Expected one touch in {name}, got {touches}")
        start = touches[0]
    samples[name].append(end - start)
    for stall in stalls:
        if stall["uptime"] <= end and stall["uptime"] + stall["milliseconds"] >= start:
            overlap.append([name, len(samples[name]), stall["milliseconds"]])

report = {}
for name, values in samples.items():
    if len(values) != counts[name]:
        sys.exit(f"Wrong sample count for {name}: {len(values)}")
    ranked = sorted(values)
    report[name] = {
        "p50": round(ranked[math.ceil(0.5 * len(values)) - 1], 1),
        "p95": round(ranked[math.ceil(0.95 * len(values)) - 1], 1),
        "ms": [round(value, 1) for value in values],
    }
report["sessionStallsMs"] = [s["milliseconds"] for s in stalls]
report["inSamples"] = overlap
report["providerReads"] = len(times("provider-body"))
report["peakBytes"] = max(e.get("peak", 0) for e in events if e["uptime"] >= launches[-1]) or None


def overlapping(start, end, stalls=stalls):
    return [s["milliseconds"] for s in stalls
            if s["uptime"] <= end and s["uptime"] + s["milliseconds"] >= start]


opens = [(float(a), float(b)) for a, b in re.findall(r"ALONE ([\d.]+) ([\d.]+)", log)]
touches = [[t for t in times("touch") if start <= t <= end] for start, end in opens]
if len(opens) != 5 or any(len(found) != 1 for found in touches):
    sys.exit("Expected five message opens with one touch each")
if any(found[0] + 1000 > end for found, (_, end) in zip(touches, opens)):
    sys.exit("Expected a second without queries after each touch")
if not any(t > opens[-1][1] for t in times("touch")):
    sys.exit("App log ends before the message opens do")
report["bodyAloneStallsMs"] = [overlapping(t, t + 1000) for [t] in touches]


def split(events):
    """The events of each launch, starting with its launch event."""
    launches = []
    for event in events:
        if event["event"] == "launch":
            launches.append([])
        launches[-1].append(event)
    return launches


def only(launch, name):
    found = [event for event in launch if event["event"] == name]
    if len(found) != 1:
        sys.exit(f"Expected one {name} event in a launch, got {len(found)}")
    return found[0]


if len(sys.argv) > 3:
    alone = split(json.loads(line) for line in Path(sys.argv[3]).read_text().splitlines())
    if len(alone) != 10 or any(e["event"] == "provider-body" for launch in alone for e in launch):
        sys.exit("Expected ten launches without a provider read")
    # The test saw both mailboxes in its relaunches, so the same list height means All Inboxes.
    unified = {only(launch, "list")["height"] for launch in split(events)[1:]}
    samples = []
    for launch in alone:
        shown = only(launch, "list")
        # The main queue runs this after every ping sent in the first 2.5 seconds, so none is missing.
        only(launch, "settled")
        if launch[0]["milliseconds"] <= 0:
            sys.exit("Launch has no process start time")
        start = launch[0]["uptime"] - launch[0]["milliseconds"]
        measured = max(start + 2500, shown["uptime"])
        if any(e["event"] == "inactive" and e["uptime"] <= measured for e in launch):
            sys.exit("Something interrupted a launch")
        if shown["height"] not in unified:
            sys.exit(f"Launch showed a list of {shown['height']}, not All Inboxes {unified}")
        samples.append({
            "ms": round(shown["uptime"] - start, 1),
            "stallsMs": overlapping(
                start, start + 2500, [e for e in launch if e["event"] == "stall"]),
        })
    report["launchAlone"] = {
        # Nearest-rank p95 of ten samples is the slowest.
        "p95": max(sample["ms"] for sample in samples),
        "ms": [sample["ms"] for sample in samples],
        "stallsMs": [sample["stallsMs"] for sample in samples],
    }
print(json.dumps(report))
