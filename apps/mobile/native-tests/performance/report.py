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
print(json.dumps(report))
