#!/usr/bin/env python3
"""Opens the app with its own settings folder and checks that it works:
its MCP server answers, ui.selfTest works the window like a person, and a
picture of the window is saved to look at. Then a disk image stands in for a
camera's card and is ejected while the film on it plays.

usage: scripts/check-app.py <Bombilla.app> <video, 34 s or longer> <output folder> [--part NAME] [--keep]

--part runs one part of ui.selfTest, for two runs side by side (the app has the
list of parts); what this script checks itself goes with the last one.
--keep leaves the app running and prints how to talk to it.
"""
import base64
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request

APP, MEDIA, OUT = (os.path.abspath(p) for p in sys.argv[1:4])
PART = sys.argv[sys.argv.index("--part") + 1] if "--part" in sys.argv else None
PORT = 19798
os.makedirs(OUT, exist_ok=True)
home = tempfile.mkdtemp(prefix="bombilla-app-")
# Made-up accounts, in a debug build only: what counts as a look at a post is checked with them.
env = dict(os.environ, BOMBILLA_HOME=home, BOMBILLA_TRACE_EJECT="1", BOMBILLA_FAKE_PLATFORMS="connected")
settings = os.path.join(home, "settings.json")
subprocess.run([f"{APP}/Contents/Helpers/bombilla", "info"], env=env, check=True, stdout=subprocess.DEVNULL)
with open(settings) as f:
    s = json.load(f)
s["mcp"]["port"] = PORT
with open(settings, "w") as f:
    json.dump(s, f)
TOKEN = s["mcp"]["token"]


def post(method, timeout=600, **params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    req = urllib.request.Request(f"http://127.0.0.1:{PORT}/mcp", data=body, headers={
        "Content-Type": "application/json", "Authorization": f"Bearer {TOKEN}"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.load(r)["result"]


def call(name, timeout=600, **args):
    res = post("tools/call", timeout, name=name, arguments=args)
    if res.get("isError"):
        raise SystemExit(f"{name} failed: {res['content'][0]['text']}")
    for c in res["content"]:
        if c["type"] == "image":
            res.setdefault("structuredContent", {})["png"] = base64.b64decode(c["data"])
    return res.get("structuredContent", {})


def take_card_out():
    """A card taken out while the film plays, and put in again."""
    card, disk = os.path.join(home, "card"), os.path.join(home, "card.dmg")
    os.makedirs(f"{card}/DCIM/100MEDIA")
    shutil.copy2(MEDIA, f"{card}/DCIM/100MEDIA/CLIP_0001.MOV")
    subprocess.run(["hdiutil", "create", "-quiet", "-srcfolder", card, "-fs", "ExFAT", "-volname", "BOMBI CARD", "-format", "UDRW", disk], check=True)
    subprocess.run(["hdiutil", "attach", "-quiet", disk], check=True)
    volume = "/Volumes/BOMBI CARD"
    try:
        if [c["name"] for c in call("footage_cards")["cards"] if c["camera"]] != ["BOMBI CARD"]:
            failed.append("card")
            print("FAIL the card is not listed as a camera's:", call("footage_cards"))
        call("ui_footage", path=volume)
        project = call("project_create", path=os.path.join(home, "card.bombilla"), preset="lesson")
        clip = call("job_wait", id=call("footage_import", paths=[volume])["jobId"], timeout=120)["result"]["added"][0]
        time.sleep(1)
        with open(os.path.join(OUT, "card.png"), "wb") as f:
            f.write(call("ui_screenshot")["png"])
        call("clip_add", track=project["tracks"][0]["id"], asset=clip["id"], start=0, sourceStart=0, sourceDuration=30)
        time.sleep(1)
        call("player_play")
        time.sleep(1)
        before = call("player_state")
        out = subprocess.run(["diskutil", "eject", volume], capture_output=True, text=True)
        if out.returncode:
            # The volume can already be unmounted if the device eject failed.
            files = subprocess.run(["/usr/sbin/lsof", "-nP", "-p", str(app.pid)], capture_output=True, text=True)
            held = [line for line in files.stdout.splitlines() if volume + "/" in line or line.endswith(volume)]
            print("Bombilla files on the card at refusal", "\n".join(held) or "(none)", files.stderr)
            print("Card still mounted", os.path.ismount(volume), "diskutil", out.stdout, out.stderr)
            with open(log.name, errors="replace") as app_log:
                for line in app_log:
                    if "eject:" in line:
                        print(line.rstrip())
        time.sleep(2)
        after, where = call("player_state"), call("footage_status")["originals"]
        ok = out.returncode == 0 and after["playing"] and after["error"] is None and after["time"] > before["time"] and where["preview only"] == 1
        if not out.returncode or not os.path.ismount(volume):
            subprocess.run(["hdiutil", "attach", "-quiet", disk], check=True)
        time.sleep(1)
        back = call("footage_status")["originals"]
        if not ok or back["here"] != 1:
            failed.append("card")
        print("PASS" if ok and back["here"] == 1 else "FAIL", "a card is taken out while the film plays, and comes back", "" if ok else (out.stderr, before, after, where, back))
    finally:
        subprocess.run(["diskutil", "eject", volume], capture_output=True)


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

    tool = [t for t in post("tools/list")["tools"] if t["name"] == "ui_selfTest"][0]
    parts = tool["inputSchema"]["properties"]["part"]["enum"]
    if PART not in [None, *parts]:
        raise SystemExit(f"no part {PART} in the self-test; it has {', '.join(parts)}")
    outside = PART in (None, parts[-1])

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
    if outside:
        under = ask("tools/call", name="ui_state", arguments={})["structuredContent"]["underPlayhead"][0]
        r = ask("tools/call", name="clip_trim", arguments={"id": under["id"], "edge": "end", "by": 1, "mode": "ripple"})
        longer = [c for c in call("timeline_get")["clips"] if c["id"] == under["id"]][0]
        if r.get("isError") or abs(longer["end"] - under["end"] - 1) > 0.02:
            failed.append({"check": "'make this longer' through bombilla mcp", "detail": str(r)[:300]})
            print("FAIL", failed[-1])

    t = time.time()
    # All of it in one call took up to 818 s on a CI Mac, so CI asks for one part in each job.
    r = call("ui_selfTest", timeout=900, media=MEDIA, **({"part": PART} if PART else {}))
    if r["ran"] != ([PART] if PART else parts):
        raise SystemExit(f"asked for {PART or 'every part'}, and {r['ran']} ran")
    with open(os.path.join(OUT, "selftest.json"), "w") as f:
        json.dump(r, f, indent=1)
    failed += [c for c in r["checks"] if not c["ok"]]
    print(f"self-test: {len(r['checks']) - len(failed)} of {len(r['checks'])} checks passed in {time.time() - t:.0f} s")
    for c in failed:
        print("FAIL", c["check"], c.get("detail", ""))

    if outside:
        take_card_out()

    app.terminate()
    app.wait(20)
    r = ask("tools/call", name="project_get", arguments={}) if outside else None
    if r and (not r.get("isError") or "not open" not in r["content"][0]["text"]):
        failed.append("bridge")
        print("FAIL the bridge should say the app is closed:", r)
    bridge.stdin.close()
except OSError as e:
    # It went away in the middle of a call: say where, not only that.
    try:
        print(f"FAIL the app stopped with status {app.wait(20)}: {e}")
    except subprocess.TimeoutExpired:
        print(f"FAIL the app did not answer: {e}", flush=True)
        # What it was doing, for a wait that never ends. app.log has the last step.
        try:
            subprocess.run(["sample", str(app.pid), "3", "-file", os.path.join(OUT, "stuck.txt")], capture_output=True, timeout=30, check=True)
        except (OSError, subprocess.SubprocessError) as s:
            print(f"no sample of the app: {s}")
    failed.append("stopped")
    subprocess.run([os.path.join(os.path.dirname(os.path.abspath(__file__)), "crash-reports.py"), str(time.time() - started), OUT])
finally:
    if "--keep" not in sys.argv:
        app.terminate()
        try:
            app.wait(10)
        except subprocess.TimeoutExpired:
            app.kill()
        shutil.rmtree(home, ignore_errors=True)
sys.exit(1 if failed else 0)
