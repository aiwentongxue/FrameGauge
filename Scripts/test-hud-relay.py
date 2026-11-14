#!/usr/bin/env python3
"""Exercise bounded HUD stderr capture without launching a game."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


def allocated(path):
    try:
        value = path.stat()
        return value.st_size, value.st_blocks * 512
    except FileNotFoundError:
        return 0, 0


def run(relay_binary, active_seconds, stopped_seconds, abnormal_exit=False):
    with tempfile.TemporaryDirectory(prefix="FrameGaugeRelayTest-") as folder:
        root = Path(folder)
        log = root / "stderr.log"
        marker = Path(str(log) + ".active")
        marker.touch()
        log.touch()
        relay = subprocess.Popen([relay_binary, str(log), str(marker), str(os.getpid()), "65536"],
                                 stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                                 stderr=subprocess.DEVNULL)
        # A mixed stream exercises non-HUD text and frequent 64 KB rotations.
        writer_code = ("import os,time\n"
                       "while True:\n"
                       " os.write(2,(b'noise'*10000)+b'metal-HUD: 1,1,1,16.67,1\\n')\n"
                       " time.sleep(0.02)\n")
        writer = subprocess.Popen([sys.executable, "-c", writer_code], stderr=relay.stdin,
                                  stdout=subprocess.DEVNULL)
        relay.stdin.close()
        try:
            time.sleep(active_seconds)
            before = allocated(log)
            marker.unlink()
            time.sleep(2)
            stopped = allocated(log)
            alive = writer.poll() is None and relay.poll() is None
            time.sleep(stopped_seconds)
            later = allocated(log)
            still_alive = writer.poll() is None and relay.poll() is None
            if abnormal_exit:
                writer.kill()
            else:
                writer.terminate()
            writer.wait(timeout=5)
            relay.wait(timeout=5)
            final = allocated(log)
            print(f"abnormal_exit={abnormal_exit} active_size={before[0]} active_allocated={before[1]} "
                  f"stopped_size={stopped[0]} stopped_allocated={stopped[1]} "
                  f"after_wait_size={later[0]} after_wait_allocated={later[1]} "
                  f"writer_alive_after_stop={alive} writer_alive_after_wait={still_alive} "
                  f"relay_exit={relay.returncode} final_size={final[0]}")
            assert before[0] <= 65536 and before[1] <= 131072
            assert stopped == (0, 0) and later == (0, 0)
            assert alive and still_alive and relay.returncode == 0 and final == (0, 0)
        finally:
            if writer.poll() is None:
                writer.terminate()
                writer.wait(timeout=5)
            if relay.poll() is None:
                relay.terminate()
                relay.wait(timeout=5)


def run_orphan_check(relay_binary):
    with tempfile.TemporaryDirectory(prefix="FrameGaugeRelayOrphan-") as folder:
        log = Path(folder) / "stderr.log"
        marker = Path(str(log) + ".active")
        marker.touch()
        log.touch()
        parent_code = ("import os,subprocess,sys\n"
                       "relay=subprocess.Popen([sys.argv[1],sys.argv[2],sys.argv[3],str(os.getpid()),'65536'],stdin=subprocess.PIPE,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)\n"
                       "writer=subprocess.Popen([sys.executable,'-c','import os,time\\nwhile True: os.write(2,b\"metal-HUD: 1,1,1,16.67,1\\\\n\"); time.sleep(0.02)'],stderr=relay.stdin,stdout=subprocess.DEVNULL)\n"
                       "relay.stdin.close()\n"
                       "print(relay.pid,writer.pid,flush=True)\n")
        parent = subprocess.run([sys.executable, "-c", parent_code, relay_binary, str(log), str(marker)],
                                capture_output=True, text=True, check=True)
        relay_pid, writer_pid = map(int, parent.stdout.split())
        try:
            time.sleep(3)
            writer_alive = subprocess.run(["kill", "-0", str(writer_pid)]).returncode == 0
            result = allocated(log)
            print(f"parent_exit_writer_alive={writer_alive} parent_exit_log_size={result[0]} "
                  f"parent_exit_log_allocated={result[1]}")
            assert writer_alive and result == (0, 0) and not marker.exists()
        finally:
            subprocess.run(["kill", "-TERM", str(writer_pid)], check=False,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            time.sleep(2)
            subprocess.run(["kill", "-TERM", str(relay_pid)], check=False,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("relay_binary")
    parser.add_argument("--active-seconds", type=float, default=30)
    parser.add_argument("--stopped-seconds", type=float, default=300)
    parser.add_argument("--orphan-check", action="store_true")
    parser.add_argument("--cycles", type=int, default=1)
    args = parser.parse_args()
    for cycle in range(args.cycles):
        run(args.relay_binary, args.active_seconds, args.stopped_seconds,
            abnormal_exit=cycle == args.cycles - 1 and args.cycles > 1)
    if args.orphan_check:
        run_orphan_check(args.relay_binary)
