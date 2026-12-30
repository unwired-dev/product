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
for name, start, end in re.findall(r"SHOWN (.+?) \| ([\d.]+) ([\d.]+)", log):
    if name == "setup":
        continue
    inside = [e for e in events if float(start) <= e["uptime"] <= float(end)]
    touches = [e["uptime"] for e in inside if e["event"] == "touch"]
    if len(touches) != 1 or any(e["event"] == "inactive" for e in inside):
        sys.exit(f"Expected one touch and no interruption in {name}, got {touches}")
    [touch] = touches
    after = [e for e in inside if e["uptime"] > touch]
    if name.startswith("switch"):
        lists = [e for e in after if e["event"] == "shown-list" and e["height"]]
        if not lists:
            sys.exit(f"No list shown in {name}")
        # The last change, so a list that settles late counts late.
        shown["switch"].append(lists[-1]["uptime"] - touch)
        heights.setdefault(name, set()).add(lists[-1]["height"])
    else:
        subject = name.removeprefix("body ")
        bodies = [e for e in after if e["event"] == "shown-body" and e["subject"] == subject]
        if not bodies:
            sys.exit(f"No body shown in {name}")
        provider = subject.split()[0]
        shown[provider].append(bodies[0]["uptime"] - touch)
        found[provider].append(bodies[0]["found"] - touch)
    stalls += [[name, e["milliseconds"]] for e in events if e["event"] == "stall"
               and e["uptime"] <= float(end) and e["uptime"] + e["milliseconds"] >= touch]

if {name: len(values) for name, values in shown.items()} != counts:
    sys.exit(f"Wrong sample counts: { {name: len(values) for name, values in shown.items()} }")
# Each mailbox has its own list height, so a switch that showed another list cannot pass.
if any(len(seen) != 1 for seen in heights.values()) or len(set.union(*heights.values())) != 3:
    sys.exit(f"Expected one list height for each mailbox, got {heights}")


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
}))
