#!/usr/bin/env python3
"""Checks that the parts of the window's self-test, run in jobs of their own,
were all of it: every part the app lists ran once, every check belongs to the
part that ran, and no test in the source is left without a caller.

usage: scripts/check-parts.py <folder with each run's selftest.json, in folders of their own>
"""
import glob
import json
import os
import re
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
wrong, ran, listed, checks = [], [], set(), 0
for path in sorted(glob.glob(os.path.join(sys.argv[1], "*", "selftest.json"))):
    with open(path) as f:
        r = json.load(f)
    ran += r["ran"]
    listed.add(tuple(r["parts"]))
    checks += len(r["checks"])
    for part in r["ran"]:
        n = sum(c["part"] == part for c in r["checks"])
        print(f"{part}: {n} checks in {r['checks'][-1]['at'] if r['checks'] else 0:.0f} s")
        if not n:
            wrong.append(f"{part} checked nothing")
    wrong += [f"{c['check']!r} is in no part that ran" for c in r["checks"] if c["part"] not in r["ran"]]
if len(listed) != 1:
    wrong.append(f"expected one list of parts, got {sorted(listed)}")
for part in sorted({p for parts in listed for p in parts} | set(ran)):
    if ran.count(part) != 1:
        wrong.append(f"the part {part} ran {ran.count(part)} times; each part in SelfTestPart needs one job in .github/workflows/ci.yml")

# A test that nothing calls is in no part. Debug tools do not count: CI never runs them.
code = ""
for path in glob.glob(os.path.join(ROOT, "Sources", "EditorApp", "**", "*.swift"), recursive=True):
    with open(path) as f:
        code += re.sub(r"(?ms)^ *#if DEBUG$.*?^ *#endif$", "", f.read())
for name in sorted(set(re.findall(r"\bfunc (test[A-Z]\w*)", code))):
    # Some names are used twice, with other parameters: each wants a call.
    written, used = len(re.findall(rf"\bfunc {name}\b", code)), len(re.findall(rf"(?<!func )\b{name}\b", code))
    if used < written:
        wrong.append(f"{name} is written {written} times and called {used} times in ui.selfTest")

print(f"self-test: {checks} checks over {len(ran)} parts")
for w in wrong:
    print("FAIL", w)
sys.exit(1 if wrong else 0)
