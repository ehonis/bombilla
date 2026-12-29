#!/usr/bin/env python3
"""Prints where Bombilla, its command line or a test last crashed.

usage: scripts/crash-reports.py [seconds to look back, default 1800] [folder to copy the reports to]
"""
import glob
import json
import os
import shutil
import sys
import time

since = time.time() - float(sys.argv[1] if len(sys.argv) > 1 else 1800)
folder = os.path.expanduser("~/Library/Logs/DiagnosticReports/")
found = []
for _ in range(30):  # macOS writes a report some seconds after the crash
    found = [r for name in ("[Bb]ombilla", "swiftpm-testing-helper") for r in glob.glob(f"{folder}{name}*.ips") if os.path.getmtime(r) > since]
    if found:
        break
    time.sleep(1)
for path in sorted(found, key=os.path.getmtime)[-3:]:
    if len(sys.argv) > 2:
        os.makedirs(sys.argv[2], exist_ok=True)
        shutil.copy(path, sys.argv[2])
    with open(path) as f:
        r = json.loads(f.read().split("\n", 1)[1])

    def frames(list):
        for f in list:
            print("  ", r["usedImages"][f["imageIndex"]].get("name"), f.get("symbol", hex(f["imageOffset"])))

    print(os.path.basename(path), json.dumps(r.get("exception")), json.dumps(r.get("asi")))
    frames(r.get("lastExceptionBacktrace", [])[:30])
    frames(r["threads"][r["faultingThread"]]["frames"][:40])
if not found:
    print("no crash report")
