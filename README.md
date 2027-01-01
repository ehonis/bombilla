<img src="docs/images/icon.png" width="96" alt="">

# Bombilla

A native Mac video editor you and your AI agent edit together, in the same
project, at the same time. Built for personal use.

![The sample project: a counter over a mountain, looks to pick from beside the picture, and a plan above the timeline with two shots still to film](docs/images/editor.png)

- **Everything is a tool.** Every capability of the editor is an MCP tool, a
  menu item or key runs the same tool, and all of it shares one undo history.
- **Nothing is flattened.** Cuts, looks, effects and animated layers stay
  editable data in the project folder. Source footage is never changed,
  and copied only when you ask.
- **Graphics are code you can both change.** Titles, counters, wipes and sounds
  come from HTML or any program, with their source in the project and a slider,
  field or color well for everything worth changing. Code in a project from
  someone else never runs until you allow it.
- **Faces stay private.** One click puts a black box on a face and keeps it
  there through the clip. Drag it wherever it is wrong. A check lists every
  moment a face still shows, and an export says so too.
- **Color like film.** Curves, `.cube` LUTs, glow, grain and vignette in saved
  looks, on 10-bit footage from decode to export. Log footage goes through
  your camera's LUT, or a built-in curve for DJI D-Log M.
- **Start from a plan.** Write the shots the film needs before there is any
  footage, take the checklist to the shoot on your phone, and see above the
  timeline what is missing and where the cut drifted. Pin comments to a moment;
  you and the agent answer and resolve them.
- **The card can go back in the camera.** See every clip on a card, pick what
  you want, and edit from small previews inside the project. Copy only what
  the film uses. Or leave the originals on another Mac: edit on the laptop and
  export there.
- **Post it from here.** Sign in to your own YouTube, Instagram and TikTok and send a
  finished video from the app, to TikTok as a draft for your phone. An agent can
  stage a post for you to send, or post it itself where you allow that. [How to set it up](docs/posting.md)
- **Made for real footage.** Metal rendering, and an export that re-renders only
  what changed.

## Install

Needs an Apple Silicon Mac with macOS 26 or later, and Xcode 26 or its Command
Line Tools.

```bash
git clone https://github.com/ehonis/bombilla.git && cd bombilla && scripts/install.sh
```

That builds a release and puts `Bombilla.app` in `/Applications`. To update,
`git pull` and run `scripts/install.sh` again.

## Connect an agent

An agent and you work in the same open project, live: its edits are marked on
your timeline, and one undo takes back what it did.

```bash
claude mcp add bombilla -- /Applications/Bombilla.app/Contents/Helpers/bombilla mcp
```

From another machine, the same through ssh (the app itself never listens on
the network):

```bash
claude mcp add bombilla -- ssh <mac> /Applications/Bombilla.app/Contents/Helpers/bombilla mcp
```

[docs/agent-guide.md](docs/agent-guide.md) is the guide agents follow; the
`agent_onboard` tool gives them the short version.

## Export on another Mac

The Mac with the footage needs Bombilla and Remote Login (System Settings ›
General › Sharing), and ssh to it must work without a password. Add it with
File › Footage › Other Macs, or ask your agent to. Footage (⌘2) then lists
that Mac's cards and folders too, and Share › Export has it under "Where it is made".

## Try it

`scripts/make-sample.py` builds a small project from the code in
[examples/sample](examples/sample): three shots, an animated title, a counter
that lands on a sound, and a wipe. Everything goes through the tools an agent
uses.

```bash
scripts/make-sample.py /Applications/Bombilla.app/Contents/Helpers/bombilla ~/Movies/Sample.bombilla
```

## Work on it

```bash
scripts/swift.sh build      # debug build
scripts/test.sh             # all tests
scripts/build-app.sh        # build/Bombilla.app
```

[AGENTS.md](AGENTS.md) has the rules, [docs/product.md](docs/product.md) what
it is for, [docs/architecture.md](docs/architecture.md) how it works.

## Credits

Bombilla is built on
[Danial MCP Editor](https://github.com/danialrp/danial-mcp-editor) by Danial
Panah (MIT). Most of the engine is that project's work: the command model,
playback, Metal rendering, export and MCP server. Bombilla removes its built-in
browser, social media downloader and Edits bridge, and goes its own way from
there. See [NOTICE](NOTICE).

MIT licensed, see [LICENSE](LICENSE).
