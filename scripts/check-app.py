#!/usr/bin/env python3
"""Opens the app with its own settings folder and checks that it works:
its MCP server answers, ui.selfTest works the window like a person, and a
picture of the window is saved to look at.

usage: scripts/check-app.py <Bombilla.app> <video, 34 s or longer> <output folder> [--keep]

--keep leaves the app running and prints how to talk to it.
"""
import base64
import glob
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request

APP, MEDIA, OUT = (os.path.abspath(p) for p in sys.argv[1:4])
PORT = 19798
os.makedirs(OUT, exist_ok=True)
home = tempfile.mkdtemp(prefix="bombilla-app-")
env = dict(os.environ, BOMBILLA_HOME=home)
settings = os.path.join(home, "settings.json")
subprocess.run([f"{APP}/Contents/Helpers/bombilla", "info"], env=env, check=True, stdout=subprocess.DEVNULL)
with open(settings) as f:
    s = json.load(f)
s["mcp"]["port"] = PORT
with open(settings, "w") as f:
    json.dump(s, f)
TOKEN = s["mcp"]["token"]


def call(name, timeout=600, **args):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": args}}).encode()
    req = urllib.request.Request(f"http://127.0.0.1:{PORT}/mcp", data=body, headers={
        "Content-Type": "application/json", "Authorization": f"Bearer {TOKEN}"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        res = json.load(r)["result"]
    if res.get("isError"):
        raise SystemExit(f"{name} failed: {res['content'][0]['text']}")
    for c in res["content"]:
        if c["type"] == "image":
            res.setdefault("structuredContent", {})["png"] = base64.b64decode(c["data"])
    return res.get("structuredContent", {})


log = open(os.path.join(OUT, "app.log"), "w")
app = subprocess.Popen([f"{APP}/Contents/MacOS/Bombilla"], env=env, stdout=log, stderr=log)
failed, started = [], time.time()
try:
    for _ in range(100):
        try:
            print("app:", call("app_info")["version"])
            break
        except (OSError, KeyError):
            if app.poll() is not None:
                raise SystemExit(f"the app stopped with status {app.returncode}; see {log.name}")
            time.sleep(0.2)
    else:
        raise SystemExit("the app's server did not answer in 20 s")

    # Something to look at: three cuts and a zoomed clip.
    p = call("project_create", path=os.path.join(home, "check.bombilla"), preset="reel")
    main = p["tracks"][0]["id"]
    asset = call("media_import", paths=[MEDIA])["added"][0]["id"]
    call("batch_apply", commands=[{"name": "clip_add", "args": {
        "track": main, "asset": asset, "start": i * 4, "sourceStart": i * 9 + 1, "sourceDuration": 4}} for i in range(3)])
    call("player_seek", time=5)
    call("ui_zoom", to="fit")
    time.sleep(1)
    with open(os.path.join(OUT, "window.png"), "wb") as f:
        f.write(call("ui_screenshot")["png"])

    if "--keep" in sys.argv:
        print(f"running: port {PORT}, settings {settings}, pid {app.pid}", flush=True)
        os._exit(0)

    # An agent on another machine: `ssh <mac> bombilla mcp` is this program.
    bridge = subprocess.Popen([f"{APP}/Contents/Helpers/bombilla", "mcp", "--no-launch"], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def ask(method, **params):
        bridge.stdin.write((json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}) + "\n").encode())
        bridge.stdin.flush()
        return json.loads(bridge.stdout.readline())["result"]

    ask("initialize", protocolVersion="2025-06-18", capabilities={}, clientInfo={"name": "check", "version": "1"})
    under = ask("tools/call", name="ui_state", arguments={})["structuredContent"]["underPlayhead"][0]
    r = ask("tools/call", name="clip_trim", arguments={"id": under["id"], "edge": "end", "by": 1, "mode": "ripple"})
    longer = [c for c in call("timeline_get")["clips"] if c["id"] == under["id"]][0]
    if r.get("isError") or abs(longer["end"] - under["end"] - 1) > 0.02:
        failed.append({"check": "'make this longer' through bombilla mcp", "detail": str(r)[:300]})
        print("FAIL", failed[-1])

    t = time.time()
    r = call("ui_selfTest", media=MEDIA)
    with open(os.path.join(OUT, "selftest.json"), "w") as f:
        json.dump(r, f, indent=1)
    failed += [c for c in r["checks"] if not c["ok"]]
    print(f"self-test: {len(r['checks']) - len(failed)} of {len(r['checks'])} checks passed in {time.time() - t:.0f} s")
    for c in failed:
        print("FAIL", c["check"], c.get("detail", ""))

    app.terminate()
    app.wait(20)
    r = ask("tools/call", name="project_get", arguments={})
    if not r.get("isError") or "not open" not in r["content"][0]["text"]:
        failed.append("bridge")
        print("FAIL the bridge should say the app is closed:", r)
    bridge.stdin.close()
except OSError as e:
    # It went away in the middle of a call: say where, not only that.
    try:
        print(f"FAIL the app stopped with status {app.wait(20)}: {e}")
    except subprocess.TimeoutExpired:
        print(f"FAIL the app did not answer: {e}")
    failed.append("stopped")
    for _ in range(30):
        time.sleep(1)
        reports = [r for r in glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/Bombilla*.ips")) if os.path.getmtime(r) > started]
        if reports:
            shutil.copy(reports[0], OUT)
            with open(reports[0]) as f:
                r = json.loads(f.read().split("\n", 1)[1])
            print(json.dumps(r.get("exception")), json.dumps(r.get("asi")), json.dumps(r.get("lastExceptionBacktrace", []))[:3000])
            for frame in r["threads"][r["faultingThread"]]["frames"][:40]:
                print("  ", r["usedImages"][frame["imageIndex"]].get("name"), frame.get("symbol", hex(frame["imageOffset"])))
            break
finally:
    if "--keep" not in sys.argv:
        app.terminate()
        try:
            app.wait(10)
        except subprocess.TimeoutExpired:
            app.kill()
        shutil.rmtree(home, ignore_errors=True)
sys.exit(1 if failed else 0)
