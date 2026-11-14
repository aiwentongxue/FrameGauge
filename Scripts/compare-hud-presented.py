#!/usr/bin/env python3
"""Compare captured HUD intervals with the fixture's MTLDrawable.presentedTime."""
import csv
import json
import pathlib
import statistics
import sys

folder = pathlib.Path(sys.argv[1])
frames = json.loads((folder / "recording.json").read_text())["frames"]
hud = {int(frame["sequence"]): float(frame["presentIntervalMS"])
       for frame in frames if frame["validity"] == "valid"}
with (folder / "presented.csv").open(newline="") as source:
    rows = [(int(number), float(timestamp)) for number, timestamp in csv.reader(source)]
times = {number: timestamp for number, timestamp in rows}
intervals = {number: (timestamp - times[number - 1]) * 1000
             for number, timestamp in rows if number > 3 and number - 1 in times
             and timestamp > 0 and times[number - 1] > 0}


def errors(offset):
    return [abs(hud[number + offset] - interval)
            for number, interval in intervals.items() if number + offset in hud]


candidates = [(sum(items) / len(items), -len(items), offset, items)
              for offset in range(-200, 201)
              if len(items := errors(offset)) >= min(100, len(hud) // 2)]
_, _, offset, differences = min(candidates)
result = {
    "fixture": folder.name,
    "matched_sequence_offset": offset,
    "matched_pairs": len(differences),
    "median_absolute_error_ms": statistics.median(differences),
    "maximum_absolute_error_ms": max(differences),
    "pairs_above_1ms": sum(value > 1 for value in differences),
    "hud_long_frames": [(number, value) for number, value in sorted(hud.items()) if value >= 40],
    "presented_long_frames": [(number, value) for number, value in intervals.items() if value >= 40],
}
print(json.dumps(result, ensure_ascii=False, indent=2))
