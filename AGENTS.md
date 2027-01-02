# Working on Bombilla

A fast-iteration personal project: check that the UI and the behavior work
(run it, look at it), then ship. For using the editor through MCP, read
[docs/agent-guide.md](docs/agent-guide.md).

- [docs/product.md](docs/product.md): what it is for, and the rule that decides.
- [docs/architecture.md](docs/architecture.md): how it is built, and what was
  measured. When a decision changes, change it in the same commit.

## Build and test

```bash
scripts/swift.sh build
scripts/test.sh                 # everything, in parallel parts
scripts/test.sh --built         # the same, without building first
scripts/test.sh NAME...         # suites or tests matching a pattern
scripts/build-app.sh            # build/Bombilla.app
scripts/install.sh              # the same, into /Applications
```

- **The gate is CI**: Xcode 26.3 (Swift 6.2) on macOS 26. A build with newer
  tools proves nothing about it. Do not use API newer than macOS 26.0 without
  an availability check.
- `BOMBILLA_JOBS` sets how many compile jobs run at once (default 4). Run one
  build at a time.
- `BOMBILLA_HOME` moves the settings folder. Set it for every run that is not
  the real thing, so a test never touches the installed app's settings.
- A test with a wall-clock limit is named `timed...` and runs alone after the
  others. Never loosen a limit to get a green run.
- `FullPropertyTests` sends every command in random order and checks the
  project's rules, undo, the journal and a reopen after each step. After
  changing a command, run it longer: `FP_STEPS=300 FP_SALT=<any number>`.
  Each bug it finds also gets a plain case in `FoundByPropertyTests`.
- `RealFootageTests` runs only when `BOMBILLA_REAL_FOOTAGE` names a camera file
  (keep it in `local/`). Run it after changing color, the compositor or export.
- `ui.selfTest` works the app window like a person, and `ui.perfTest` times its
  redraws. Run both on the app after changing the timeline or the player.
  `part` runs half of `ui.selfTest` (`scripts/check-app.py --part film`), as the
  jobs in CI do. A new section goes into one of the parts in `SelfTestRun.swift`.
- The HyperFrames render test needs `BOMBILLA_HF_COMMAND`, for example
  `'["npx","--yes","hyperframes"]'`.

## Layout

| Path | What lives there |
|---|---|
| `Sources/EditorCore` | Data model, time math, commands. Pure Swift, no media frameworks |
| `Sources/EditorKit` | Command bus, journal, undo, user settings, tool catalog |
| `Sources/Posting` | Accounts on YouTube, Instagram and TikTok, their sign-ins, and posting |
| `Sources/MediaEngine` | AVFoundation and Metal: playback, rendering, export |
| `Sources/MCPServer` | MCP protocol and transports |
| `Sources/EditorApp` | The app (AppKit) |
| `Sources/bombilla` | The command line |
| `Effects/` | Built-in effects: a `manifest.json` and an `effect.metal` per folder |
| `local/` | Git-ignored: test media, results, anything machine-specific |

## Rules

1. **Never limit the agent, never strand the person.** A capability is a tool
   before it is a button, and what an agent makes stays editable by hand.
2. **New write capability = new command.** A struct conforming to
   `EditorCommand`, registered in `CommandRegistry.all`, is an MCP tool
   automatically. Its stored properties are exactly its declared parameters
   (a test checks this).
3. **Determinism.** Anything random or time-dependent (new ids, snapped times)
   is decided in `prepare`, never in `apply`. Replaying the journal gives the
   identical project.
4. **Errors are for agents.** Throw `EditorError` with a message that says what
   to change.
5. **Values live in settings or data**, not in code: presets, keymaps, effects.
6. **Old projects open.** New fields decode with `decodeIfPresent`.
7. **No dependencies** without a reason written into the architecture.
8. **The repository is public.** No personal paths, names of machines, tokens,
   footage, faces or client material in code, docs, tests, screenshots or
   commits. Test with generated media.
9. **Keys stay in the Keychain, and the person decides what is posted.** No tool, setting,
   file or log holds a key of the person's YouTube, Instagram or TikTok
   accounts, and nothing an agent can call signs in. Staging never posts. `post.send` is the only
   tool that does, within what the person allowed for that account under Share › Accounts
   (off at first), and no tool changes that. A debug build with `BOMBILLA_FAKE_PLATFORMS=1` (or
   `connected`) and a `BOMBILLA_HOME` of its own shows both without an account.
10. **Licenses.** MIT code may be borrowed with credit in `NOTICE`. No GPL or
   AGPL code.
