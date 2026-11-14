#!/usr/bin/env python3
"""Compare captured HUD intervals with the fixture's MTLDrawable.presentedTime."""
import csv
import json
import pathlib
import statistics
import sys
from collections import Counter
from itertools import combinations

folder = pathlib.Path(sys.argv[1])
frames = json.loads((folder / "recording.json").read_text())["frames"]
sequence_counts = Counter(int(frame["sequence"]) for frame in frames)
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


candidates = [(sum(value > 1 for value in items), -len(items), sum(items) / len(items), offset, items)
              for offset in range(-200, 201)
              if len(items := errors(offset)) >= min(100, len(hud) // 2)]
_, _, _, offset, differences = min(candidates)
hud_long = [(number, value) for number, value in sorted(hud.items()) if value >= 40]
presented_long = [(number, value) for number, value in intervals.items() if value >= 40]
long_matches = []
if presented_long and len(hud_long) >= len(presented_long):
    choices = []
    for candidate in combinations(hud_long, len(presented_long)):
        pairs = [(presented_number, hud_number, hud_number - presented_number,
                  abs(hud_value - presented_value))
                 for (presented_number, presented_value), (hud_number, hud_value)
                 in zip(presented_long, candidate)]
        choices.append((sum(pair[3] for pair in pairs), max(pair[2] for pair in pairs) - min(pair[2] for pair in pairs), pairs))
    long_matches = min(choices, key=lambda choice: (choice[0], choice[1]))[2]
result = {
    "fixture": folder.name,
    "matched_sequence_offset": offset,
    "matched_pairs": len(differences),
    "median_absolute_error_ms": statistics.median(differences),
    "maximum_absolute_error_ms": max(differences),
    "pairs_above_1ms": sum(value > 1 for value in differences),
    "duplicate_hud_sequences": sum(count - 1 for count in sequence_counts.values() if count > 1),
    "hud_long_frames": hud_long,
    "presented_long_frames": presented_long,
    "long_frame_matches": long_matches,
    "sequence_shift_detected": len({match[2] for match in long_matches}) > 1,
}
print(json.dumps(result, ensure_ascii=False, indent=2))
