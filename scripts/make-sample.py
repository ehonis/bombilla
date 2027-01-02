#!/usr/bin/env python3
"""Makes the sample project from nothing but the code in examples/sample:
three shots of footage, an animated title, a counter, a wipe and a tap that
stays on the counter's landing. Everything goes through the same MCP tools an
agent uses, so it is also a check of them.

usage: scripts/make-sample.py <bombilla> <new project.bombilla> [--check]

--check then changes the headline, moves the wipe, rewrites the counter's
code and exports; deletes every cache of the project and its export, and
checks that opening it again and exporting gives the same picture. If they
differ, both movies and the differing frames stay beside the project.
"""
import base64
import json
import os
import shutil
import subprocess
import sys
import tempfile

TOOL, PROJECT = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
SOURCE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "examples", "sample")


def source(name):
    with open(os.path.join(SOURCE, name)) as f:
        return f.read()


class Editor:
    """An agent connected to an editor without a window."""

    def __init__(self):
        self.p = subprocess.Popen([TOOL, "stdio"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.rpc("initialize", protocolVersion="2025-06-18", capabilities={}, clientInfo={"name": "sample", "version": "1"})

    def rpc(self, method, **params):
        self.p.stdin.write((json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}) + "\n").encode())
        self.p.stdin.flush()
        line = self.p.stdout.readline()
        if not line:
            raise SystemExit(f"{params.get('name', method)}: the editor stopped with status {self.p.wait(30)}")
        r = json.loads(line)
        if "error" in r:
            raise SystemExit(f"{method}: {r['error']['message']}")
        return r["result"]

    def __call__(self, tool, **args):
        r = self.rpc("tools/call", name=tool, arguments=args)
        if r.get("isError"):
            raise SystemExit(f"{tool}: {r['content'][0]['text']}")
        for c in r["content"]:
            if c["type"] == "image":
                r.setdefault("structuredContent", {})["png"] = base64.b64decode(c["data"])
        return r["structuredContent"]

    def export(self, path, preset="reel"):
        job = self("export_start", path=path, preset=preset, overwrite=True)["jobId"]
        s = self("job_wait", id=job, timeout=600)
        if s["state"] != "done":
            raise SystemExit(f"export: {s}")

    def close(self):
        self.p.stdin.close()
        self.p.wait(60)


def check():
    out = os.path.splitext(PROJECT)[0] + " export.mp4"
    at = [1.4, 4.0, 4.5, 5.9, 7.2]

    def frames(edit):
        """Frames of the exported file, read back in a project of their own."""
        with tempfile.TemporaryDirectory() as tmp:
            edit("project_close")
            edit("project_create", path=os.path.join(tmp, "look.bombilla"), preset="reel")
            file = edit("media_import", paths=[out])["added"][0]["id"]
            seen = [edit("frame_captureSource", asset=file, time=t, maxWidth=270)["png"] for t in at]
            edit("project_close")
        return seen

    edit = Editor()
    project = edit("project_open", path=PROJECT)["id"]
    layers = {a["name"]: a for a in edit("layer_list")["layers"]}
    before = edit("frame_capture", time=1.4)["png"]
    edit("layer_setParams", id=layers["Title"]["id"], values={"headline": "Two days on the ridge"})
    assert edit("frame_capture", time=1.4)["png"] != before, "the headline did not change"
    edit("clip_nudge", ids=[layers["Wipe"]["clips"][0]["id"]], frames=6)
    code = edit("layer_read", id=layers["Counter"]["id"])["source"]["index.html"]
    edit("layer_write", id=layers["Counter"]["id"], files={"index.html": code.replace("font-size: 30vw", "font-size: 24vw")})
    edit.export(out, "youtube")
    report = edit("export_verify", path=out)
    first = frames(edit)
    edit.close()
    # Keep the first movie until we know whether the pictures match.
    folder, name = os.path.split(os.path.splitext(PROJECT)[0])
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        saved = os.path.join(tmp, "first.mp4")
        os.rename(out, saved)
        cache = os.environ.get("BOMBILLA_CACHES") or os.path.expanduser("~/Library/Caches/Bombilla")
        for kind in ("layers", "export"):
            # Not there: the caches moved, and the check would compare an export with itself.
            shutil.rmtree(os.path.join(cache, kind, project))
        edit = Editor()
        edit("project_open", path=PROJECT)
        edit.export(out, "youtube")
        second = frames(edit)
        edit.close()
        same = [a == b for a, b in zip(first, second)]
        print("export:", {k: report[k] for k in ("frames", "duration") if k in report}, "same picture without caches:", same)
        if not all(same):
            results = tempfile.mkdtemp(prefix=name + " mismatch-", dir=folder)
            os.rename(saved, os.path.join(results, "first.mp4"))
            os.rename(out, os.path.join(results, "second.mp4"))
            for t, a, b in zip(at, first, second):
                if a != b:
                    for label, png in (("first", a), ("second", b)):
                        with open(os.path.join(results, f"{label}-{t}s.png"), "wb") as f:
                            f.write(png)
            raise SystemExit(f"the export changed after the caches were deleted. See {results}")


if __name__ == "__main__":
    edit = Editor()
    with tempfile.TemporaryDirectory() as tmp:
        # The footage: a page exported to a file, then kept beside the project.
        edit("project_create", path=os.path.join(tmp, "footage.bombilla"), preset="reel")
        edit("layer_create", engine="html", files={"index.html": source("scenes.html")}, duration=12, start=0)
        footage = os.path.splitext(PROJECT)[0] + " footage.mp4"
        edit.export(footage)
        edit("project_close")

    p = edit("project_create", path=PROJECT, preset="reel", name="Sample")
    main = p["tracks"][0]["id"]
    clip = edit("media_import", paths=[footage])["added"][0]["id"]
    edit("batch_apply", commands=[{"name": "clip_add", "args": {
        "track": main, "asset": clip, "start": i * 3, "sourceStart": i * 4 + 0.5, "sourceDuration": 3}} for i in range(3)])
    hit = edit("marker_add", time=4.4, name="lands")["applied"][0]["args"]["id"]

    graphics = edit("track_add", kind="overlay", name="Titles")["applied"][0]["args"]["id"]
    edit("layer_create", engine="html", name="Title", files={"index.html": source("title.html")}, duration=2.8, start=0.2, track=graphics, params=[
        {"name": "headline", "kind": "text", "value": "Three days on the ridge"},
        {"name": "color", "value": "#FFFFFF"}, {"name": "accent", "value": "#E8553D"}])
    counter = edit("layer_create", engine="html", name="Counter", files={"index.html": source("counter.html")}, duration=2.6, start=3.2, track=graphics, params=[
        {"name": "from", "value": 0, "min": 0, "max": 5000}, {"name": "to", "value": 1840, "min": 0, "max": 5000},
        {"name": "unit", "value": "meters up"}, {"name": "lands", "kind": "time", "value": 1.2, "min": 0.1}])["layer"]
    wipe = edit("track_add", kind="overlay", name="Wipes")["applied"][0]["args"]["id"]
    edit("layer_create", engine="html", name="Wipe", files={"index.html": source("wipe.html")}, duration=0.9, start=5.6, track=wipe, params=[
        {"name": "accent", "value": "#E8553D"}, {"name": "covers", "kind": "time", "value": 0.4, "min": 0.1, "max": 0.8}])
    tap = edit("layer_create", engine="script", name="Tap", output="audio", files={"tap.py": source("tap.py")}, command=["python3", "tap.py", "{out}", "{params}"],
               duration=0.35, start=4.4, params=[{"name": "pitch", "value": 190, "min": 60, "max": 800}, {"name": "click", "value": 0.5, "min": 0, "max": 1}])["layer"]
    # The tap and the counter's landing stay on one marker.
    edit("clip_setAnchor", ids=[tap["clips"][0]["id"]], marker=hit)
    edit("layer_linkParam", id=counter["id"], param="lands", marker=hit)
    print("layers:", ", ".join(f"{a['name']} ({a['engine']})" for a in edit("layer_list")["layers"]))
    edit.close()
    print(PROJECT)
    if "--check" in sys.argv:
        check()
