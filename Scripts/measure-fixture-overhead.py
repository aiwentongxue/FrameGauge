#!/usr/bin/env python3
"""Repeatable local fixture comparison. Keep other GPU loads stable while running."""
import csv
import json
import os
import pathlib
import subprocess
import sys
import time

fixture = pathlib.Path(sys.argv[1]).resolve()
probe = pathlib.Path(sys.argv[2]).resolve()
root = pathlib.Path(sys.argv[3]).resolve()
repeats = int(sys.argv[4]) if len(sys.argv) > 4 else 1
relay = pathlib.Path(sys.argv[5] if len(sys.argv) > 5 else os.environ.get("FRAMEGAUGE_HUD_RELAY_PATH", "")).resolve()
if not relay.is_file() or not os.access(relay, os.X_OK):
    raise SystemExit("Pass the executable FrameGaugeHUDRelay path as argument 5 or FRAMEGAUGE_HUD_RELAY_PATH")
root.mkdir(parents=True, exist_ok=True)


def children(pid):
    result = subprocess.run(["pgrep", "-P", str(pid)], capture_output=True, text=True)
    return [int(line) for line in result.stdout.splitlines() if line.isdigit()]


def reading(pid):
    result = subprocess.run(["ps", "-p", str(pid), "-o", "%cpu=,rss="], capture_output=True, text=True)
    fields = result.stdout.split()
    return (float(fields[0]), int(fields[1])) if len(fields) == 2 else None


def run(mode, iteration):
    folder = root / f"{mode}-{iteration}"
    folder.mkdir(exist_ok=True)
    presented = folder / "presented.csv"
    env = os.environ.copy()
    env.pop("MTL_HUD_ENABLED", None)
    env.pop("MTL_HUD_LOG_ENABLED", None)
    env.update(FRAMEGAUGE_FIXTURE_FPS="60", FRAMEGAUGE_FIXTURE_SECONDS="8",
               FRAMEGAUGE_FIXTURE_LOG=str(presented), FRAMEGAUGE_HUD_RELAY_PATH=str(relay))
    command = [str(fixture / "Contents/MacOS/FrameGaugeFrameFixture")]
    if mode == "hud":
        command = [str(probe), "record-hud", str(fixture), "9"]
    started = time.monotonic()
    with open(folder / "command.log", "wb") as output:
        process = subprocess.Popen(command, cwd=folder, env=env, stdout=output, stderr=output)
        cpu, rss, probe_cpu, probe_rss = [], [], [], []
        while process.poll() is None:
            if mode == "hud":
                own = reading(process.pid)
                if own:
                    probe_cpu.append(own[0])
                    probe_rss.append(own[1])
            pids = [process.pid] if mode == "baseline" else children(process.pid)
            for pid in pids:
                name = subprocess.run(["ps", "-p", str(pid), "-o", "comm="], capture_output=True, text=True).stdout
                if "FrameGaugeFrameFixture" not in name:
                    continue
                value = reading(pid)
                if value:
                    cpu.append(value[0])
                    rss.append(value[1])
            time.sleep(0.2)
        code = process.wait()
    points = []
    if presented.exists():
        with presented.open(newline="") as file:
            points = [(int(a), float(b)) for a, b in csv.reader(file)]
    positive = [value for _, value in points if value > 0]
    fps = (len(positive) - 1) / (positive[-1] - positive[0]) if len(positive) > 1 else None
    result = dict(mode=mode, iteration=iteration, exit_code=code, elapsed_s=time.monotonic() - started,
                  presented_count=len(points), presented_fps=fps,
                  fixture_cpu_percent_mean=sum(cpu) / len(cpu) if cpu else None,
                  fixture_rss_kib_mean=sum(rss) / len(rss) if rss else None,
                  fixture_cpu_samples=len(cpu))
    if mode == "hud":
        database = folder / "recording.sqlite"
        result["database_bytes"] = database.stat().st_size if database.exists() else None
        result["database_bytes_per_second"] = result["database_bytes"] / result["elapsed_s"] if result["database_bytes"] else None
        frame_csv = folder / "frames.csv"
        result["exported_frames"] = sum(1 for _ in frame_csv.open()) - 1 if frame_csv.exists() else None
        result["framegauge_cpu_percent_mean"] = sum(probe_cpu) / len(probe_cpu) if probe_cpu else None
        result["framegauge_rss_kib_peak"] = max(probe_rss) if probe_rss else None
        result["framegauge_cpu_samples"] = len(probe_cpu)
    return result


results = [run(mode, iteration) for iteration in range(1, repeats + 1) for mode in ("baseline", "hud")]
with (root / "overhead.json").open("w") as file:
    json.dump(results, file, indent=2)
print(json.dumps(results, indent=2))
