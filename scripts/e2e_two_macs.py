#!/usr/bin/env python3
"""Two Macs on one: reads footage on "the other Mac", edits its previews and
exports there, through the command line and the tools an agent uses.

ssh is replaced by a small program that runs the command here with a home and
caches of its own; the originals are moved after they were read, so this side
cannot see them. Everything else is what runs between two real Macs.

With --sshd it goes through the real ssh and rsync: an ssh server of its own,
on this computer only, with keys made for the run and thrown away after it.

usage: scripts/e2e_two_macs.py <bombilla command line> <video, 8 s or longer> [--sshd]
"""
import base64
import json
import os
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
import zlib

TOOL, MEDIA = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
top = tempfile.mkdtemp(prefix="bombilla-two-")
here, there = os.path.join(top, "here"), os.path.join(top, "there")
for d in (here, there, f"{there}/card/DCIM", f"{here}/bin"):
    os.makedirs(d, exist_ok=True)
ssh = f"{here}/bin/ssh"
with open(ssh, "w") as f:
    # Drops ssh's options and the name of the Mac; a login may print something first.
    f.write(f"""#!/bin/bash
while [[ "$1" == -* ]]; do shift 2; done
[[ "$1" == studio ]] || {{ echo "ssh: could not resolve $1" >&2; exit 255; }}
shift
[[ "$*" == *rsync* ]] || echo "Welcome to the studio"
export BOMBILLA_HOME="{there}/home" BOMBILLA_CACHES="{there}/caches"
exec /bin/bash -c "$*"
""")
server = None
if "--sshd" in sys.argv:
    keys = f"{here}/ssh"
    os.makedirs(keys, mode=0o700)
    for k in ("host", "me"):
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "", "-f", f"{keys}/{k}"], check=True)
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    with open(f"{keys}/server", "w") as f:
        f.write(f"""Port {port}
ListenAddress 127.0.0.1
HostKey {keys}/host
AuthorizedKeysFile {keys}/me.pub
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
StrictModes no
PidFile none
SetEnv BOMBILLA_HOME={there}/home BOMBILLA_CACHES={there}/caches
""")
    with open(f"{keys}/known", "w") as f:
        f.write(f"[127.0.0.1]:{port} " + open(f"{keys}/host.pub").read())
    with open(f"{keys}/client", "w") as f:
        f.write(f"Host studio\n HostName 127.0.0.1\n Port {port}\n IdentityFile {keys}/me\n IdentitiesOnly yes\n UserKnownHostsFile {keys}/known\n")
    with open(ssh, "w") as f:
        f.write(f'#!/bin/bash\nexec /usr/bin/ssh -F "{keys}/client" "$@"\n')
    server = subprocess.Popen(["/usr/sbin/sshd", "-D", "-e", "-f", f"{keys}/server"], stderr=open(f"{here}/sshd.log", "w"))
    for _ in range(50):
        with socket.socket() as s:
            if s.connect_ex(("127.0.0.1", port)) == 0:
                break
        time.sleep(0.1)
os.chmod(ssh, 0o755)
env = dict(os.environ, BOMBILLA_HOME=f"{here}/home", BOMBILLA_CACHES=f"{here}/caches", BOMBILLA_SSH=ssh)
failed = []


def check(what, ok, detail=""):
    print("PASS" if ok else "FAIL", what, "" if ok else detail)
    if not ok:
        failed.append(what)


class Editor:
    def __init__(self):
        self.p = subprocess.Popen([TOOL, "stdio"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
        self.rpc("initialize", protocolVersion="2025-06-18", capabilities={}, clientInfo={"name": "two macs", "version": "1"})

    def rpc(self, method, **params):
        self.p.stdin.write((json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}) + "\n").encode())
        self.p.stdin.flush()
        line = self.p.stdout.readline()
        if not line:
            raise SystemExit(f"{params.get('name', method)}: the editor stopped with status {self.p.wait(30)}")
        return json.loads(line)["result"]

    def ask(self, tool, /, **args):
        r = self.rpc("tools/call", name=tool, arguments=args)
        for c in r["content"]:
            if c["type"] == "image":
                r.setdefault("structuredContent", {})["png"] = base64.b64decode(c["data"])
        return r.get("isError", False), r.get("structuredContent", {}), r["content"][0].get("text", "")

    def __call__(self, tool, /, **args):
        bad, out, text = self.ask(tool, **args)
        if bad:
            raise SystemExit(f"{tool}: {text}")
        if "jobId" in out:
            out = self("job_wait", id=out["jobId"], timeout=600)
            if out["state"] != "done":
                raise SystemExit(f"{tool}: {out.get('error')}")
            return out["result"]
        return out


def pixels(png):
    """The rows of an 8-bit PNG as (width, height, channels, bytes)."""
    at, data = 8, b""
    while at < len(png):
        size, kind = struct.unpack(">I4s", png[at:at + 8])
        body = png[at + 8:at + 8 + size]
        if kind == b"IHDR":
            width, height, depth, color = struct.unpack(">IIBB", body[:10])
        if kind == b"IDAT":
            data += body
        at += size + 12
    n = {0: 1, 2: 3, 4: 2, 6: 4}[color] * depth // 8
    raw, wide, out, above = zlib.decompress(data), width * n, bytearray(), bytearray(width * n)
    for y in range(height):
        how, row = raw[y * (wide + 1)], bytearray(raw[y * (wide + 1) + 1:(y + 1) * (wide + 1)])
        for i in range(wide):
            left, up, corner = row[i - n] if i >= n else 0, above[i], above[i - n] if i >= n else 0
            if how == 1:
                row[i] = row[i] + left & 255
            elif how == 2:
                row[i] = row[i] + up & 255
            elif how == 3:
                row[i] = row[i] + (left + up >> 1) & 255
            elif how == 4:
                p = left + up - corner
                row[i] = row[i] + min((abs(p - left), 0, left), (abs(p - up), 1, up), (abs(p - corner), 2, corner))[2] & 255
        out += row
        above = row
    return width, height, n, bytes(out)


def difference(a, b):
    """None for the same picture, else how far apart the two are."""
    if a == b:
        return None
    (w, h, n, x), (w2, h2, n2, y) = pixels(a), pixels(b)
    if (w, h, n) != (w2, h2, n2):
        return f"{w}x{h} and {w2}x{h2}"
    off = [(abs(p - q), i // n) for i, (p, q) in enumerate(zip(x, y)) if p != q]
    if not off:
        return None
    xs, ys = [i % w for _, i in off], [i // w for _, i in off]
    return {"most": max(off)[0], "values": len(off), "of": len(x), "sum": sum(d for d, _ in off), "in": [min(xs), min(ys), max(xs), max(ys)], "size": [w, h]}


try:
    shutil.copy2(MEDIA, f"{there}/card/DCIM/CLIP 1.MOV")
    music = f"{here}/music.wav"
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16", MEDIA, music], check=True)

    e = Editor()
    e("project_create", path=f"{here}/film.bombilla", preset="lesson")
    e("mac_set", name="Studio", ssh="studio", tool=TOOL, footage=[f"{there}/disk"])
    check("the other Mac answers", e("mac_check", name="Studio")["ok"])
    listed = e("footage_list", path=f"{there}/card", on="Studio")["files"]
    check("its card is listed", [f["name"] for f in listed] == ["CLIP 1.MOV"], listed)
    clip = e("footage_import", paths=[f"{there}/card"], on="Studio")["added"][0]
    os.rename(f"{there}/card", f"{there}/disk")
    state = e("footage_status")["files"][0]
    check("only the preview is here", state["original"] == "preview only", state)

    project = e("project_get")
    main = project["tracks"][0]["id"]
    e("clip_add", track=main, asset=clip["id"], start=0, sourceStart=1, sourceDuration=4)
    check("the preview can be looked at", len(e("frame_capture", time=1)["png"]) > 1000)
    e("layer_create", engine="html", name="Title", duration=2, start=1, files={
        "index.html": "<style>body{margin:0;font:20vh sans-serif;color:#fff}</style><script>render=(t)=>{document.body.textContent='Take '+Math.round(t*10)}</script>"})
    sound = e("track_add", kind="audio")["applied"][0]["args"]["id"]
    song = e("media_import", paths=[music])["added"][0]["id"]
    e("clip_add", track=sound, asset=song, start=0, sourceStart=0, sourceDuration=4)

    out = f"{here}/film.mp4"
    bad, r, _ = e.ask("export_start", path=out, preset="lesson")
    bad = e("job_wait", id=r["jobId"], timeout=60)
    check("an export here asks for the original", bad["state"] == "failed" and "CLIP 1.MOV" in bad["error"], bad)
    draft = e("export_start", path=f"{here}/draft.mp4", preset="lesson", draft=True)
    check("a draft from previews says it is one", any("draft" in w for w in draft.get("warnings", [])), draft)
    first = e("export_start", path=out, preset="lesson", on="Studio")
    check("it exports on the other Mac", first["on"] == "Studio" and first["rendered"] > 0 and os.path.exists(out) and "warnings" not in first, first)
    check("what was sent has no token", '"token":""' in open(f"{there}/caches/remote/{project['id']}/sent/home/settings.json").read().replace(" ", ""))
    again = e("export_start", path=out, preset="lesson", on="Studio", overwrite=True)
    check("a second one renders nothing again", again["rendered"] == 0 and again["reused"] == first["segments"], again)

    # The same film exported where the original is seen: the same picture.
    e("footage_find", folders=[f"{there}/disk"])
    e("export_start", path=f"{here}/local.mp4", preset="lesson")
    at = [0.2, 1.5, 2.5, 3.9]
    a, b = (e("media_import", paths=[p])["added"][0]["id"] for p in (out, f"{here}/local.mp4"))
    # The encoder may spend its bits differently from run to run on a virtual Mac:
    # up to 8 of 255 on edges, 0.03 on average, from the same rendered frames.
    apart = [difference(*(e("frame_captureSource", asset=x, time=t)["png"] for x in (a, b))) for t in at]
    check("both Macs make the same picture", all(d is None or isinstance(d, dict) and d["most"] <= 16 and d["sum"] / d["of"] <= 0.1 for d in apart), dict(zip(at, apart)))
    facts = e("export_verify", path=out)
    check("with its sound", abs(facts["audio"]["duration"] - 4) < 0.1, facts)

    e("mac_set", name="Attic", ssh="attic")
    bad, _, text = e.ask("mac_check", name="Attic")
    check("a Mac that does not answer is said so", bad and "Attic" in text and "password" in text, text)
    bad, _, text = e.ask("mac_set", name="Bad", ssh="-oProxyCommand=touch x")
    check("an ssh option is not a Mac", bad, text)
    e("mac_clear", name="Studio")
    check("clearing leaves nothing there but the originals", not os.path.exists(f"{there}/caches/remote") and os.path.exists(f"{there}/disk/DCIM/CLIP 1.MOV"))

    # The command line on its own, on the Mac with the originals.
    e("project_close")
    e.p.stdin.close()
    e.p.wait(60)
    lines = subprocess.run([TOOL, "footage", f"{there}/disk"], env=env, capture_output=True, text=True, check=True).stdout
    check("bombilla footage", "CLIP 1.MOV" in lines, lines)
    r = subprocess.run([TOOL, "export", f"{here}/film.bombilla", f"{here}/line.mp4", "--preset", "lesson", "--footage", f"{there}/disk"], env=env, capture_output=True, text=True)
    check("bombilla export", r.returncode == 0 and os.path.exists(f"{here}/line.mp4"), r.stderr)
finally:
    if server:
        server.terminate()
        server.wait(10)
    if "--keep" in sys.argv:
        print(top)
    else:
        shutil.rmtree(top, ignore_errors=True)
sys.exit(1 if failed else 0)
