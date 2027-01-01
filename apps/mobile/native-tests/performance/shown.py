"""Time each tap of testDeviceShown to what the Swift app then shows, from the app's own log."""
import json
import math
import re
import sys
from pathlib import Path

log = Path(sys.argv[1]).read_text()
events = [json.loads(line) for line in Path(sys.argv[2]).read_text().splitlines()]
if "** TEST EXECUTE SUCCEEDED **" not in log:
    sys.exit("Expected a successful test")
if any(e["event"] == "provider-body" for e in events):
    sys.exit("Provider read: run testDeviceWarmCache first")

counts = {"switch": 21, "Outlook": 10, "Gmail": 10}
shown = {name: [] for name in counts}
found = {"Outlook": [], "Gmail": []}
stalls = []
heights = {}
# The test launches the app a second time for the samples, and that launch starts a new app log.
samples = [
    (name, float(start), float(end))
    for name, start, end in re.findall(r"SHOWN (.+?) \| ([\d.]+) ([\d.]+)", log)
    if float(end) > events[0]["uptime"]
]
opened = [start for name, start, _ in samples if name.startswith("body")]
if not opened or any(e["event"] == "shown-body" and e["uptime"] < opened[0] for e in events):
    sys.exit("Expected no message on screen before the first measured one")
for name, start, end in samples:
    if name == "setup":
        continue
    inside = [e for e in events if start <= e["uptime"] <= end]
    touches = [e["uptime"] for e in inside if e["event"] == "touch"]
    if len(touches) != 1 or any(e["event"] == "inactive" for e in inside):
        sys.exit(f"Expected one touch and no interruption in {name}, got {touches}")
    [touch] = touches
    after = [e for e in inside if e["uptime"] > touch]
    if name.startswith("switch"):
        lists = [e for e in after if e["event"] in ("changed-list", "shown-list")]
        if not lists or not lists[-1]["height"]:
            sys.exit(f"No list left on screen in {name}")
        if lists[-1]["event"] == "changed-list":
            sys.exit(f"The list was still changing at the end of {name}")
        # The last change, so a list that settles late counts late.
        shown["switch"].append(lists[-1]["uptime"] - touch)
        heights.setdefault(name, set()).add(lists[-1]["height"])
    else:
        subject = name.removeprefix("body ")
        bodies = [e for e in after if e["event"] == "shown-body" and e["subject"] == subject
                  and touch < e["found"] <= e["uptime"]]
        if not bodies:
            sys.exit(f"No body shown in {name}")
        provider = subject.split()[0]
        shown[provider].append(bodies[0]["uptime"] - touch)
        found[provider].append(bodies[0]["found"] - touch)
    stalls += [[name, e["milliseconds"]] for e in events if e["event"] == "stall"
               and e["uptime"] <= end and e["uptime"] + e["milliseconds"] >= touch]

if {name: len(values) for name, values in shown.items()} != counts:
    sys.exit(f"Wrong sample counts: { {name: len(values) for name, values in shown.items()} }")


def summary(values):
    ranked = sorted(values)
    return {
        "p50": round(ranked[math.ceil(0.5 * len(values)) - 1], 1),
        "p95": round(ranked[math.ceil(0.95 * len(values)) - 1], 1),
        "ms": [round(value, 1) for value in values],
    }


print(json.dumps({
    "shown": {name: summary(values) for name, values in shown.items()},
    "found": {name: summary(values) for name, values in found.items()},
    "stalls": stalls,
    # More than one height for a mailbox means that a list was still settling in some sample.
    "heights": {name: sorted(seen) for name, seen in heights.items()},
}))
