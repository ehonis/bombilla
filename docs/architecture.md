# Bombilla: architecture

How the editor is built, and what was measured on the way. What it is for is
in [product.md](product.md). The tools describe themselves: `bombilla tools`
lists them, and [agent-guide.md](agent-guide.md) says how to work with them.

Most of this design, and every measurement marked "measured", comes from the
editor Bombilla is built on (see [NOTICE](../NOTICE)).

## Shape of the system

One native app, one process. Everything goes through one command layer.

```
   MCP clients (agents)        Person
          │                      │
   ┌──────▼──────┐        ┌──────▼──────┐
   │  MCP server │        │  UI (AppKit │
   │  (local)    │        │  + SwiftUI) │
   └──────┬──────┘        └──────┬──────┘
          └──────────┬───────────┘
              ┌──────▼──────┐
              │ Command bus │  one actor, one order of events
              └──────┬──────┘
              ┌──────▼──────┐      ┌───────────────┐
              │ Project     │─────▶│ Journal +     │
              │ store       │      │ snapshot      │
              └──────┬──────┘      └───────────────┘
                     │ state changes
   ┌─────────┬───────┴─┬───────────┐
   ▼         ▼         ▼           ▼
 Playback  Export   Analysis  HyperFrames
 engine    engine             host
   └────┬────┘
        ▼
  Render graph (Metal) + audio graph
```

Rules that hold everywhere:

1. The UI and the MCP server are both clients of the command bus. Neither has
   a private path to the model.
2. Commands address things by ID. No command depends on what is selected or
   which panel is open, so an agent and the person can work at the same time.
3. The same render graph produces preview frames and export frames, so what
   plays is what is exported.
4. Source media is never copied or transcoded on import. The app reads the
   original files.

## Modules

Swift packages inside one repository. Lower rows never import higher rows.

| Package | Contents | Depends on |
|---|---|---|
| `EditorApp` | Windows, timeline view, player view, inspector, keymap handling | all below |
| `bombilla` | The editor without a window: starts the MCP server over HTTP or stdio | `MCPServer`, `MediaEngine` |
| `MCPServer` | JSON-RPC handler, HTTP and stdio transports, tool schemas from the catalog | `EditorKit` |
| `HyperFramesHost` | Composition folders, slice renderer, slice cache | `EditorKit`, `MediaEngine` |
| `ExportEngine` | Segment renderer, encoder, muxer, presets | `MediaEngine` |
| `PlaybackEngine` | Composition builder, player, frame capture | `MediaEngine` |
| `Analysis` | Audio levels, silence finder, loudness, frame statistics | `MediaEngine` |
| `MediaEngine` | Decoding, render graph, color engine, effects, audio graph | `EditorCore`, `Posting` (for its tools) |
| `Posting` | The person's accounts, their sign-ins, and posting. Uses the system's Security, Network and CryptoKit | `EditorKit` |
| `EditorKit` | Command bus, project store, journal, undo, user settings, tool catalog, jobs | `EditorCore` |
| `EditorCore` | Data model, commands, time math. Pure Swift, no Apple media frameworks | none |

`EditorCore` has no dependency on AVFoundation or Metal. It is tested without
media and is the only place where editing logic lives.

The app can start without a window (`--headless`), so an agent can run a whole
job with no UI on screen.

## Data model

All types are value types and `Codable`.

- **Time.** Rational, in ticks of 1/240000 s. That base divides evenly by 30
  and 60 fps frames and by 48 kHz audio samples, so cuts land on exact frames
  and exact samples.
- **Project.** Canvas size, frame rate, dynamic range (SDR Rec.709 or HDR
  Rec.2100 HLG), tracks, media pool, looks, transcripts, markers.
- **Media asset.** A reference to a file (path plus bookmark and a content
  fingerprint), with probed properties: codec, size, frame rate, color tags,
  audio layout.
- **Track.** Kinds: `main` (the camera footage, ripple behavior), `overlay`
  (layers above it), `audio` (voice, music, sound effects).
- **Clip.** Asset, source range, timeline start, speed, transform keyframes,
  opacity, effect instances, look reference, audio gain, fades.
- **HyperFrames layer.** A composition folder and the timeline range it
  covers. Renders into slice clips.
- **Look.** A set of color parameters, stored once and referenced
  by clips or by a whole track.
- **Cover.** A solid box over part of a media file's picture, such as a face:
  a path (one box a frame, or a single one), changes made by hand, and when it
  shows. See Covering faces.
- **Plan.** A row of cards, one for each shot the film needs, with the footage
  that belongs to each. **Comment.** A remark pinned to a moment. See Plan and
  comments.
- **Transcript.** Words with source-time ranges, tied to an asset. Timeline
  positions are derived through the clip mapping, so a transcript follows
  cuts and speed changes without being rewritten.

A project is a folder package:

```
Name.bombilla/
  project.json        last compacted snapshot
  journal.jsonl       commands applied since that snapshot
  files/              source and assets of code layers, named by content
  hyperframes/        composition folders
  looks/              looks saved in this project
  notes/              markdown notes for agents and the person
  cache -> (outside the package, in the user cache folder)
```

Notes are plain markdown files with a short header (title, clips, time
range, the project revision when written, time of writing). They sit outside
the command journal and undo: they describe the edit rather than being part
of it. Writes are atomic file replacements; a removed note goes to the Trash.
`agent.onboard` reads the index, `spec.md` and `progress.md`, and compares
the newest note revision with the project to list the commands applied since.

Media stays where it is until `footage.copy` is asked to move it. Previews of
footage live in the package's `previews` folder. Caches live outside the package and can be deleted at
any time without losing work.

## Commands

A command is a small `Codable` value whose stored properties are exactly its
tool arguments:

```swift
protocol EditorCommand: Codable, Sendable {
    static var name: String { get }          // "timeline.split"
    static var spec: CommandSpec { get }     // description and parameters
    mutating func prepare(in project: Project) throws
    func apply(to project: inout Project) throws
}
```

- `prepare` runs once, before the first apply: it snaps times to the frame
  grid and assigns the ids of anything the command creates. The journal
  stores the prepared command, so replaying it after a crash gives exactly the
  same result, ids included.
- The command bus (`EditorSession`) is one actor. It prepares and applies the
  commands on a copy of the project, writes the journal line, then makes the
  copy current.
- **Undo and redo** keep the project as it was before and after each step.
  Projects are value types, so unchanged tracks and clips share storage and a
  step costs only what it changed. Every command is undoable with no extra
  code. The undo depth is a user setting.
- **Batches.** A list of commands can be applied as one atomic step with one
  undo entry and one notification. Editing hundreds of clips is one call.
- **Revisions.** Every applied command increments the project revision.
  A caller may pass the revision it last saw; a mismatch fails the call
  instead of editing stale state.
- **Registry.** Each command registers its name, parameter schema and
  description once. MCP tools, menu items and keymap actions are generated
  from the registry, which is how parity is kept.
- **Queries** are the read side: pure functions over the project or over an
  engine, registered the same way.
- **Jobs.** Work that takes time (export, analysis, transcription,
  HyperFrames render, image generation) runs as a job with an ID, progress,
  result and cancel. Jobs never block the command bus.

### Autosave and recovery

The journal line is written and flushed before a command is reported as done.
After a crash the app loads `project.json` and replays the journal. The snapshot is rewritten atomically when the journal grows past a set
size (1000 lines or 16 MB) and when the project closes. There is no save
button. Undo still reaches steps older than the snapshot; their undo and redo
lines carry the project they give, since the journal no longer holds the step
itself. A journal can only be replayed by an app that knows its commands: one from before `look.duplicate` and
`project.setAccent`'s `recolor` cannot recover a crash of this one.

Times in tool arguments and commands are limited to 10^9 s (about 31 years),
and so is the timeline. Values derived from them stay where seconds in JSON
convert back to the exact tick; saved files are read with a wider limit
(10^13 s), so a project always opens.

## Playback and rendering

### Decoding

VideoToolbox hardware decoding of the original files through AVFoundation.
Small previews are made only when asked for and used where the original is not
connected (see Footage); an export never reads one unless it is asked for a
draft. A clip that cannot be decoded in real time is reported to the caller,
and nothing is transcoded silently.

The compositor offers the decoders a list of pixel formats and each decoder
hands over one it produces natively: 10-bit HEVC arrives as `x420`, 8-bit as
`420v`, and video with alpha (ProRes 4444, HEVC with alpha) as `y416`. The
alpha format must come first in the list: an HEVC file with alpha can also
produce `x420` natively, which silently drops its alpha (measured).
A decoded frame that cannot be read is skipped and the frame below shows.

### Timeline to composition

The project is translated into an `AVMutableComposition`: one segment per
clip, and for pictures speed applied by scaling the segment's time range. Sound
is never scaled: a clip at another speed plays a file made at that speed (see
Audio, "Speed"). Rebuilding the composition after an edit touches only segment
tables, so it stays cheap with hundreds of cuts.
`AVPlayer` drives playback and owns the audio and video clock, which keeps
sync after any number of cuts.

### Render graph

A custom video compositor renders every frame with Metal:

```
for each visible layer, bottom to top:
  decoded pixel buffer (zero-copy texture, 8 or 10 bit YUV)
    → to linear working space (Rec.2020 primaries, 16-bit float)
    → look, only if the clip or its track has one       
    → covers: solid boxes, drawn over the graded picture
    → effects in order
    → transform: position, scale, rotation from keyframes
    → composite with premultiplied alpha
→ to output space: Rec.709 SDR or Rec.2100 HLG
→ screen (HDR, or an SDR preview converted last) or encoder
```

- Looks and effects are per clip, so graphics layers pass through untouched
 .
- An SDR source in an HDR project is placed at reference white and is not
  stretched: BT.2408, SDR white at 203 cd/m², with the HLG system gamma
  (1.2) undone on luminance, so it looks on an HLG display as it does in SDR
  (a test checks this against the BT.2100 reference display).
- The shader is the only SDR/HLG converter. A layer's color space comes
  from its file's format description. The compositor declares that it
  conforms source color itself (`canConformColorOfSourceFrames`), so
  AVFoundation hands every frame over as stored. Without it AVFoundation
  converts frames to a space of its choosing (with SDR and HLG in one
  composition, to HLG), skips the first frame of every decode session, and
  tags converted and unconverted frames alike; retagging the tracks no
  longer prevented that (measured: SDR gray 502 arrived as 454). Tracks
  keep the file's tags; only the Dolby Vision box of HLG files is dropped,
  as it triggers tone mapping by itself. Spaces
  the shader does not convert (PQ, Display P3) are left to AVFoundation.
  Color tests go through encoded files and a built composition and check
  every frame, not the first.
- Preview range (setting `preview.dynamicRange`: `auto`, `project`, `sdr`).
  Raw footage must look as the same file does in a plain player. SDR
  footage sent to the screen as HLG does not: it is brighter or darker with the display's headroom and with the window in front or behind
  (measured). So `auto` plays an HLG project in HLG only when its timeline
  has HDR footage and the display has HDR (potential headroom, watched as
  the window moves); otherwise in SDR. The SDR preview is the HLG frame,
  with looks, effects and blending as exported, converted last: exact up to
  white for SDR material, rolled off as in an SDR project with HLG material.
  One opaque SDR picture with no effect or depth skips HLG: the result is the
  same, and pure colors stay pure (through half-float HLG and back their
  empty channels rose by up to 12 levels).
  Only the player and what is drawn over it use it. Export, `frame.capture`
  and the color tools keep the project's range.
- The color space (gamma 1.961, as plain players and CapCut show a Rec.709
  file) is always attached to SDR frames: from the tags alone the player reads
  the camera curve of BT.709 instead, and shows gray 8 as 20.
- Caches tell open projects apart by the session's `instanceID`, never by
  the object's address, which the next session can reuse, and keep the
  preview modes apart. An HDR source in an SDR project is tone mapped.
- HEVC and ProRes 4444 with alpha are decoded with their alpha channel and
  composited directly.
- When paused, a parameter change re-renders only the current frame.
- A time with no source picture (a gap, or a file whose first frame starts
  after zero) renders black. Returning an error there stops playback for the
  whole timeline.

### Open-GOP video

Cameras and screen recorders often write open-GOP HEVC: the 2 or 3 frames
shown just before a keyframe are decoded after it and refer to the group
before. AVFoundation starts decoding at that keyframe when a segment begins
on such a frame, so those frames never come out (found on a test recording: 2 to 3 frames lost at about one cut in ten). Measured behavior
and the design that follows from it:

- `DecodeStart` reads the file's sample table (decode and display order,
  keyframe flags) and tells, for a clip's first frame, whether it is such a
  leading frame and which earlier keyframe decoding must start from.
- Such a clip goes on a spare composition track, inserted from the earlier
  keyframe. The extra frames before the clip (the lead-in) are decoded but
  not drawn: the instruction lists the spare track as needed during the
  lead-in, and the compositor skips it. The lead-in plays at the clip's
  speed when there is room before the clip and is squeezed into the room
  there is otherwise (measured to work down to 4 ms). Spare tracks are reused
  when free. Playing and exporting straight through then give every frame.
- Jumping straight to one of those frames still fails, in a way that depends
  on the reader: an image generator returns another frame of the file, and a
  reader whose time range starts on one waits forever. The built composition
  lists these short stretches (`inOrderOnly`). Frame capture decodes them in
  order from the lead-in; `safeStart` moves any read start out of a stretch;
  the player seeks to the lead-in and steps forward, and while paused there
  the window shows the frame from frame capture over the player (an sRGB
  picture, so its brightness can differ slightly from the video). Export
  segments must start through `safeStart` too.
- A clip at exactly 0 s has no room for a lead-in. The builder then also
  builds the same timeline one second later, where it has, and keeps it
  with the composition (`preroll`). Export renders the picture from that
  one, frame capture and the paused player read those first frames from
  it, and the sound comes from the timeline as it is. Plain playback from
  0 s can still show other frames for those first few frames.
- A jump can also leave any other frame wrong when the timeline holds open-GOP
  video: AVFoundation asks the compositor once, with a track still on the frame
  it showed before. Measured on macOS 27 with an overlay: one jump in three, a
  step back by one frame two times in five, steps forward not in 1130 (but seen
  in a clip at double speed). With a single track, and on macOS 26, only on the
  jump after a leading frame: there 3 in 100 on a busy machine. Not seen with
  the closed-GOP HEVC, H.264 and ProRes files tried.
  On the files tried every decoded frame carried its own time, so the compositor
  compares it with the start of the frame the file has for that moment
  (`FrameTimes`, a sample cursor through the clip's speed and the file's edit
  list; 10 to 30 µs on the Mac used). No frame rate can stand in for that: a file can
  hold one frame for a second and the next for a thirtieth, and the picture left
  from before can be one frame old. When they differ it tells the player
  (`LateFrames`), and while paused the player draws again: 1 to 7 drawings until
  the right frame came, a few milliseconds. After 24 late drawings of one
  landing the picture is taken as it is. On the files tried that was a leading frame
  in the middle of a clip (below), or a right picture with an odd date: the keyframe after
  leading frames that were stepped through (one frame early), or a frame stepped to just after
  the file's own edit list changes the speed. Waiting for the picture
  before a seek returns (`seekingWaitsForVideoCompositionRendering`) does not help.
- Not solved: a jump to a leading frame in the middle of a clip, on either
  macOS, leaves the picture from before. Only those at a clip's start have a
  still over them.

### Memory and disk

- Textures come from a fixed-size pool. Decoded frames are not retained past
  presentation.
- Timeline thumbnails and waveforms are generated lazily and stored in a
  bounded cache with least-recently-used eviction. Blocking media reads run
  on dedicated dispatch queues via Swift task executors. Two sound reads
  (waveforms or loudness), three picture reads (including skimming, face
  detection and mattes) and three file probes can run concurrently. Waiting
  for a slot suspends the caller so tool calls can still make progress.
- The only rendered media the editor writes are HyperFrames slices, export
  segments and the sound of clips at another speed. The last is kept up to
  `sound.cacheGB` (default 4) for all projects together, least recently used first
  to go and never what a composition still plays, in this Bombilla or another.

## Accounts

The person signs in to their own YouTube, Instagram and TikTok accounts, each
through a free developer app they made themselves: the repository is public
and there is no server, so no client id or secret can come with the app.
[posting.md](posting.md) is the guide for it.

- **Two halves.** `AccountBook` (`accounts.json` in the settings folder) holds
  what everyone may see: names, state, what to do about a problem. Tokens and
  client secrets are in the login Keychain and are read by the `Accounts` actor
  alone. The tools get the book; only the app makes an `Accounts`, and its
  tokens are not visible outside the module. So no tool can return one.
- **Sign-in** is each platform's own OAuth page in the default browser, with a
  random `state`, and PKCE where the platform has it (Google in base64url, TikTok
  in hex; Meta does not document it). A listener on 127.0.0.1, on a free port,
  takes the one answer that knows the `state` and closes.
- **Staying signed in.** Google's and TikTok's short tokens are renewed when they
  are used and each time the app starts. TikTok's renewal ends the refresh
  token it was made with, so uploads running at once share one renewal. A
  Page's token at Meta has no end date; the Facebook login it came from ends after
  60 days, so accounts are checked with the Page's token. `/me/accounts` leaves out Pages a
  business portfolio owns, so when it gives none the ids the person ticked are read from the
  sign-in (`debug_token`) and each Page is asked for by its id.
- **Instagram goes through Facebook Login.** Meta documents an upload from this
  Mac (`upload_type=resumable`) only for that login. With Instagram's own login
  the video must first be on a public address, and it is not ours to put there. The
  price is a Facebook Page linked to the account.
- **The Keychain and signing.** macOS gives an item only to the program that made
  it, known by its signature. `build-app.sh` signs with the certificate Xcode makes for an Apple
  account when there is one, so sign-ins survive an update. An ad-hoc build, or one signed
  with a certificate that has no team, can be asked about again after each rebuild. The newer data-protection keychain needs a
  provisioning profile, which a local build does not have.
- **Errors** come from the platforms, so anything that looks like a key is cut
  out before a message is shown or saved. Redirects are never followed.
- `FakePlatforms` stands in for all three in tests and debug builds. It is not
  compiled into a release, so nothing can point the installed app elsewhere.

## Posting

A post is one title and caption with a part for each platform: account, file, its
own caption, privacy, and what became of it. Each is a file in `posts` in the
settings folder, a draft first and the history afterwards.

- **The person decides what goes out.** Tools get `PostBook`: they write drafts and read
  what happened. `Poster` sends, and only the app makes one. A button in the
  post under Share calls `send` or `retry`; for agents there is one tool, `post.send`, which only the
  app has. `post.prepare` never sends, whatever it is given.
- **An agent posts only within the person's rule** (`Agents.swift`). Each account has one: never
  (the default), what the person has looked at, or also unseen when they say so; up to which
  privacy, where a time to go public counts as public; and how many in 24 hours. It is set in the
  accounts under Share and nowhere else. What counts is in the Keychain, with a copy in `accounts.json` for
  `account.list`. `Poster.allow` asks for all of it before the files are read and again right
  before the first one goes, with the draft as it is on disk by then, and the count is written before
  sending. An agent cannot send a file to an account that was sent there before (the same file, or one of the
  same size), whatever became of it: going on with one that failed or was stopped is the person's. A new export of the same
  film is another file, and is not noticed.
- **A look is a digest.** When a draft has been in sight for two seconds, from its
  beginning to its end, and somebody has used the mouse or keyboard since it came up, the digest of its content is kept in the Keychain
  (`Onlooker`). Any change makes another digest, so it needs another look. Going to another place starts
  the look over. An agent can open the draft with `ui.post`, which is why that alone does not count.
  Share keeps the review message with the exact draft it describes. Switching drafts or
  editing one hides the old message immediately, even while a file check is waiting.
- **One type says whether it is in sight** (`Sight`), and it says no until everything says yes: the app is
  the one in use; the window is out and has the keyboard; Share is on Post, Queue or Sent; nothing is asked over it but the
  question about this very post; the words' area is wholly on a screen; and nothing of the app is in front of it. What
  is in front is read from the window server and the view tree, not from a list of popovers and messages, so
  a new thing over the window counts by itself. While a post shows, messages go beside the heading, where no word of the post is.
- **A tool cannot make a look.** Every `ui.*` tool an agent calls, except those that only read, starts the look over, and only
  what the person does after it counts. So a window an agent made taller or full screen does not turn a draft that
  needed a scroll into one that was read. The draft and both confirmation sheets measure their
  scroll view and the height of the marked words on each look. Changes to those sizes, the
  window size or the accounts, a reloaded draft and a film arriving from an export all require
  fresh input and another look at both ends.
- **What the app cannot know** is whether the person really said it. `asked` holds their words as the
  agent gives them, shown with the post, and the Mac tells them at once that an agent posts. A program that
  can click on the Mac's screen, or write to the person's Keychain, can do all that the person can.
- **What was on the screen goes out.** The button hands over the post the person
  was shown, not the one on disk, so a draft an agent changes meanwhile changes
  nothing. Any program can write the files of posts, so a digest of what was
  approved is kept in the Keychain, and *Try again* goes on only with that. A video is
  known by its file, size and time from the check to the last byte. Someone who puts
  other content in the same file and sets its time back is not caught: that takes a
  program running as the person.
- **The queue is drafts with a number.** `Post.queue` is a place in it, so an agent can
  fill it and nothing else changes: the person looks over all of them on one sheet, and
  `Poster.send` takes what stood there. It checks every post first, and when one cannot go
  none does. A queue that sends by itself would break the rule above.
- **One upload at a time to each platform**, in the order of the clicks (`Poster.turn`). Ten at once would
  share the line until every one is slow. A part without `progress` waits for its turn. One that
  fails or is stopped leaves the line, and one that may be out is asked about
  without holding a place. *Go on with all* takes what was stopped and what failed for a
  reason that passes, never what a platform turned down or what went out from another post since.
- **Never twice.** Before the step after which a video can be out, the part is
  marked `committed` on disk. From then on it is never called "not posted" unless the
  platform says so. `Sender.look` asks what arrived and sends nothing; only when the answer
  is no does a click send it again. When nobody can say, the part is `unsure` and
  waits for the person to look. A video of the same title counts as this one only if it
  is the only one with the same number of bytes and no other post is known to be it.
- **One change at a time.** The window, the tools and other programs each have a
  `PostBook`, so every change holds a lock file across reading and writing. The app
  that sends holds a second one until it quits, so of two open Bombillas only one sends.
- **Nothing goes on by itself.** After a restart an upload stands still until the
  person goes on with it. Only its state is asked for.
- **Apart from each other.** Every part runs in a task of its own, so one that
  fails leaves the others alone.
- **Upload addresses are secrets.** Whoever has one can write to the upload, so it is
  in the Keychain until the video is through.
- **Limits** are checked before sending, from the platforms' pages as of December
  2026 (`Platform.checks`). The `social` export preset is within all of them, and
  exports have their index in front, as Instagram asks.
- **YouTube** takes the file in pieces of 8 MB (resumable upload). The video exists
  once the last byte is there. `privacyStatus` is always sent, since a video
  without it is public, and starts as private. A channel takes several videos in one post,
  each file once: that is how a Short goes with the long video. YouTube makes the Short, by shape
  and length. `publishAt` goes with `private`, and YouTube publishes at that time; a time that has
  passed would publish at once, so it stops the upload instead. Since November 2026 an app
  without Google's audit can upload public videos, 100 a day.
- **Instagram** gets the file from this Mac too: a container that nobody sees
  (`upload_type=resumable`), the file in one request that goes on where it broke off, a
  wait until Meta says `FINISHED`, and then `media_publish`. Only that last request puts it out. A container
  can say that it was published, so after a lost answer it is asked. Anything but
  "published", "error" or "expired" is not a no: the part is `unsure`, and the person
  looks. Sending again starts by asking the same
  container, so a late "published" still counts. A caption
  Meta dropped is told. Nothing is ever put on a public address.
- **TikTok** gets a draft (`inbox/video/init`), not a post: posting directly takes an
  audit of the app by TikTok, and before that everything it posts stays private. The
  file goes in pieces of 32 MB, or whole up to 64 MB, to an address that lasts an hour.
  `SEND_TO_USER_INBOX` is `waiting`; only `PUBLISH_COMPLETE` is `posted`. The API takes
  no caption for a draft, so the person copies it.

## Color engine

A look holds the parameters below:

| Group | Parameters |
|---|---|
| Adjust | exposure, clarity, highlights, shadows, contrast, brightness, whites, blacks, saturation, vibrance |
| White balance | temperature, tint |
| HSL | hue, saturation, luminance for eight fixed bands and for any number of picked colors |
| Style | sharpen, noise reduction, fade, vignette |
| Film | grain, its size and color; glow, its threshold, size and tint |
| Curves | tone curves for red, green, blue and all; a `.cube` LUT and its amount |

- The look runs in the layer shader, in the same pass that decodes the
  picture, before it is converted to the project's color space, so preview,
  frame capture and export give the same result. A layer without a look
  skips all of it.
- Order: noise reduction and sharpen (from the luma of the four
  neighboring pixels), clarity (two rings of samples at 0.8% of the
  picture's longer side and half of it, so preview and a 4K export look the
  same), exposure (in linear light, ±1.5 stops at ±100, with a shoulder that
  rolls bright colors toward white with their hue instead of clipping one
  channel), white balance, then one tone curve on luma (highlights, shadows,
  whites, blacks, brightness, contrast as an S-curve about 50%), saturation
  and vibrance, HSL bands and picked colors (hue shift up to ±30°,
  saturation and value scaled), LUT, curves, then what belongs to the whole
  picture: glow, fade, grain (new every frame), vignette. The
  formulas are in `Sources/MediaEngine/Render/Shaders.swift`.
- The tone controls change light, not color: the curve gives each pixel a
  new luma and its channels are scaled together, so hue and colorfulness
  stay (next to black the change is added as gray, so noise is not
  multiplied; a color pushed past white moves toward gray of the same luma
  until it fits). Each part of the curve is monotone on its own range and
  they are applied one after another, so no combination of sliders can swap
  two tones.
- Adjust and white balance sliders, fade and vignette answer softly near 0
  (half the slope at 0, one and a half at 100). One step of any slider moves
  no pixel by more than 4 levels of 255, and four steps from 0 by no more
  than 5: a few steps are a fine touch, never a different picture.
- The scale is this editor's own: values are not meant to equal another editor's or
  CapCut's. What is fixed is behavior. Each control is rendered through the
  shader on a test chart (gray steps, the eight band colors strong and weak,
  skin, fine and coarse detail, flat gray) and must do its job and leave the
  rest alone: highlights leave tones below 40% untouched, shadows those
  above 50%, whites below 55%, blacks above 30%; brightness and contrast keep
  black, white and the order of tones; saturation and vibrance keep grays and
  brightness; temperature leaves green and tint moves red and blue together;
  sharpen, noise reduction and clarity leave flat areas untouched; a zero or
  disabled look changes nothing (`Tests/MediaEngineTests/LookRenderTests.swift`).
  Every slider is also swept one step at a time over its whole range on a
  256-tone ramp and color rows, checking the step limits, tone order, hue,
  direction and a visible effect at the ends, alone and in pairs at their
  ends (`LookSweepTests.swift`). `LookSheetTests.swift` writes a contact
  sheet from any frame for judging by eye.
- Slider values reach the compositor through a look table kept with the
  built composition and read at every frame. A change that only moves look
  values (a drag, or `look.update`) updates that table: no composition is
  built, playback picks the values up at the next frame and a paused frame
  is drawn again. When a drag ends, is given up or is refused, the table gets
  the values of the project as it is stored. A color slider follows the mouse through ordinary events
  rather than NSSlider's tracking loop, in which the player would not draw;
  a double click puts it back to where it started.
- A control of the inspector that the mouse holds (`DragControl`) ends in one of two ways. Letting go sets
  the value. Everything else gives it up through `cancelDrag`: Escape, whatever has the keyboard, another place,
  tab or clip, a closed project, a control that leaves the window or is hidden. Then no command is sent, not
  even one with the old value: that one would go over what an agent set meanwhile, and make clips that differ
  the same. The panel shows the project as it is, and a release that comes later does nothing. A click on
  a slider's track is let go already while it waits for a second one, so going elsewhere sets it. An edit made elsewhere
  during a drag builds the picture again without it, so what is held then shows itself once more.
- A window gives the keyboard to what is pressed before the press arrives, so a number in the inspector would be
  typed in before it is known whether this is a drag. A view in it that never takes the keyboard gets the press
  (`ScrubNumberField.hitTest`); a click starts the typing at the release.
- Saturation and vibrance stop at the edge of the color range, so a boost
  never clips a channel and changes brightness.
- An HSL band reaches from its own hue to the hues of the bands on either
  side, falling to zero there. All weights add up to one, so changing a band
  touches its own color and the hues between it and its neighbors, never a
  neighbor's own color.
- Evaluated per pixel rather than baked into a lookup table: simpler, and
  fast enough for 4K playback: 3.0 ms a frame on an M6 for a 10-bit 4K picture with
  a log input, a LUT, curves, glow, grain and every slider set.
- **Curves** go through their points as a natural cubic spline, held inside
  0 to 1, like ffmpeg's `curves`. They reach the shader as 256 steps, read
  with interpolation.
- **LUTs** are `.cube` files, 1D or 3D up to 129 points, read between the four
  nearest points (tetrahedral), as color programs do. The file is
  copied into the project's `files/`, so a look renders the same on another
  Mac, and beside a saved profile that uses it. An export stops when one
  cannot be read instead of leaving it out.
- **Glow** is drawn first as a small picture of its own: the graded
  highlights above the threshold, four samples to a pixel so small lights do
  not flicker, blurred, then laid over like a second exposure. Its size
  is a part of the picture's shorter side. What a cover hides gives no light.
- **Grain** is bell-curved noise in pixels of a 1080 frame, so preview, 4K
  export and a preview file show the same grain. The **vignette** is a lens's
  own falloff (cosine to the fourth), round in any shape of frame.
- **Flat (log) footage** is turned into a normal picture before the look, per
  file, since it says how the file was recorded (`MediaAsset.input`): through a
  `.cube` made for the camera, or for DJI's D-Log M by a curve. DJI
  publishes no formula for D-Log M. The curve here is a
  [fit of DJI's own LUT](https://luttie.app/blog/what-is-dji-d-log-m) for the
  dark and middle tones, with this editor's own highlight roll-off, and no gamut
  conversion. It has not been checked against real D-Log M footage. DJI's LUT is not
  included: its license does not say it may be passed on.
- **Ten bits** all the way: decode, half-float shading, HEVC Main 10 out. A
  test exports a ramp with curves on it and counts 789 shades of gray, where 8 bits
  hold 220 (`ColorTests.swift`).
- **"Last light"** (`Looks/`) comes with the app. It was designed as an ffmpeg
  filter chain; a test compares it with ffmpeg's own output: within 3 levels
  of 255, 1.1 on average.
- A picked color is a hue with a reach in degrees and a soft edge,
  weighted by how close a pixel's saturation is to it. At most four per look.
  The color comes from `color.sample` or the system color sampler.
- A look is a small JSON file. Saving a profile writes it to `looks/` next to
  the settings file; loading one copies it into the project as a new look
 .
- Scope: a look is attached to a clip, to a list of clips or to a track.
- **Clips share a look, and there is a way out.** A look on several clips is one grade, so a change shows in all of
  them, and the panel says how many. `look.duplicate` (*Change Only This Clip*) gives clips a copy with every value,
  the LUT and the picked colors. The ids of the copy's colors are made from the copy's own id, so a replay makes the same ones.
  Paste Grade shares the look that was copied (`GradeClipboard.swift`) for the same reason: clips of one scene
  change together until one is taken out. The clipboard holds the look itself, so it can be pasted after
  the look was deleted, and only in its own project, as its LUT lies there. Without that file nothing is pasted.
- **One clip is the active one** when several are picked (`ActiveClip.swift`): the one under the playhead, else the first in the
  film, and one on a hidden track only when no other is picked. Its values show, Copy Grade copies it, and a slider changes its look, with every clip that shares it. When it has no
  look and another one picked has, only it gets the new one, so nobody's own grade goes; when none has one, all of them get
  one together. A look picked by name or pasted goes on all of them.
- **A locked track keeps the looks it wears.** Assigning, duplicating and deleting a look are refused in `prepare`, whole or not at
  all, when one clip or track they would change is locked. Old journals still replay, as `apply` does not ask. The values of a
  look are not locked: a change of a look that a locked clip wears goes in, and shows on that clip too.
- **What is held or dragged stays in the window.** The player has a build of its own (`PreviewMode.player`), also when its
  picture is the same as the output's, so a comparison or a slider in the hand reaches no saved still and no agent's frame, and the
  levels never read a frame made for somebody else. It costs nothing that could be measured: with 300 cuts of 4K at 60, an edit
  and then an agent's frame took 70 ms with two builds and 64 to 78 ms with one, and the app held 980 MB either way.
- **Levels** (`WaveformView.swift`) shows how bright the picture is from left to right. It reads the frames the player
  draws anyway (`ShownLight.swift`): 512 × 480 points on a utility queue, the newest frame only, at most ten times a
  second. The compositor only notes that a frame is done. Folded away, or with the window hidden, minimized or covered, it
  reads nothing. The weights of red, green and blue are those of the output's color space. In HLG white lies at three
  quarters, with the highlights an HDR display shows above it.
- For agents: frame capture, histogram and waveform statistics, per-region
  averages, and a comparison of a timeline frame against a reference image
 . The agent reads the numbers, sets parameters, and reads again.

## Effects

An effect is a plug-in folder with a manifest and Metal source:

```
Effects/blur.gaussian/        built in (in the app: Contents/Resources/Effects)
  manifest.json               id, name, kind, passes, parameters, duration, mipmaps
  effect.metal                fragment functions written with EFFECT(name)
<settings folder>/effects/    the person's own plug-ins, same layout
```

- A plug-in is shader source and data only, no executable code. It is
  compiled at load with a fixed header (`effectShaderHeader` in
  `EffectCatalog.swift`) that gives it the `EFFECT(name)` signature, the
  context (picture size, pixel size, progress, time in the clip, a size scale
  of short side / 1080, a per-frame seed, the pass index), the parameters as
  floats in manifest order, and helpers (`fxEase`, `fxGaussian`).
- The manifest's parameter list (number with range, boolean, choice) is
  checked by the effect tools and generates the MCP schema text and the
  inspector controls, so a new effect needs no change to the core, the UI or
  the MCP layer. A folder dropped into the user folder appears after
  `effect.reload` or the next start; a broken one is listed with the reason
  (compile error, missing function, bad manifest) and never stops the others.
  A user plug-in with a built-in's id replaces it.
- Kinds: `filter` (whole clip), `in` (progress 0 to 1 over its duration from
  the clip start) and `out` (progress 0 to 1 ending at the clip end). On a
  split the left half keeps the `in` effects and the right half the `out`
  effects; filters go on both. Sound fades follow the same rule: the
  fade-in stays on the left half and the fade-out on the right, so a cut
  never dips the sound; a trim, cut or speed change that makes a clip
  shorter than its two fades shrinks them in proportion.
- An instance stores the plug-in id, its kind and all parameter values in
  the clip, so a changed plug-in default does not change old projects. A
  missing plug-in is skipped at render and shown in the panel.
- Render path: a clip without effects is drawn straight onto the frame, as
  before. A clip with effects is first drawn with its look at its own size
  into an offscreen half-float texture, each pass then runs into a second
  texture (ping-pong), and the result is placed with the clip's transform.
  All of it is one GPU command buffer per frame; textures come from a pool,
  so playback allocates nothing. Effects run in the output color space with
  premultiplied alpha.
- `"mipmaps": true` makes the GPU build mipmaps of each pass input. The
  Gaussian helper then reads a coarser level for wide radii, so it takes at
  most 6 taps each side at any radius without aliasing.
- Measured, one 4K frame (`EffectPerformanceTests`): plain
  1.8 ms, with one simple effect 2.4 ms, with a Gaussian blur 8.3 ms at any
  radius (19 ms before mipmaps). A blur at a lower working resolution would
  cut this further; it is not built because the measured cost fits the frame
  budget.
- First set: `fade.in`, `fade.out`, `blur.in`, `blur.gaussian`.
- The person matte will arrive as texture 1 of every effect pass; until
  then it is one white pixel and `hasMatte` is 0.

### Keyframes

- A clip can animate x, y, scale, rotation and opacity. Each keyframe has a
  time, a value and an easing toward the next one (linear, ease, hold).
- Times are stored in the clip's source time, so a keyframe stays on the
  same picture through trims, splits and speed changes. Tools take timeline
  time by default and convert it once, in `prepare`.
- The compositor evaluates keyframes and effect progress per frame. Clips
  with neither take the static path.

## Audio

- Internal format: 48 kHz, 32-bit float.
- Timeline audio is part of the same composition as the picture. Gains, fades
  and the short join fade at every cut are volume ramps in the audio mix.
- **Every clip at its own level.** Of two volumes at one time, the end of one clip
  and the start of the next, the mixer keeps one and glides from it through
  all of the next clip. So a clip between two faded ones was silent, a muted
  clip was heard, and -9/+4/-12 dB came out as 0.279 and 0.265 where the last two
  should be 0.448 and 0.071 (measured, on macOS 27). Moving the points apart does not help, not even by 30 ms.
  - One rule: the mixer is never asked to change a level faster than it can, which is from nothing to full in 25 ms.
    Only a fade the person made may be shorter, and keeps its length.
  - A track has *lanes*: each has composition tracks (also for its made sounds, below) and volumes of its
    own. A clip goes on the lane of the one before if that ended at the level it starts at,
    or has been free for 50 ms, else on the first lane where that is so, else on a
    new one. Most films have one lane, cuts between levels make two, and clips of a frame or two more (four at most at 60 fps).
  - A last level counts only if the mixer had 25 ms to get there. After a fade of 5 ms a muted clip was heard for 20 ms (measured).
  - Ramps cover each clip from start to end, also where nothing changes. After
    a gap a lane stands at its next clip's level from halfway through it, so that 50 ms give the mixer its 25.
  - At a split the same sound goes on, and a hard change of level would click. So halves with
    different gains stay on one lane, and the second goes from one to the other in 25 ms. Where only one side fades, the other goes
    to or from nothing in 25 ms. Whichever does that is 50 ms long or more. A shorter one goes on another lane with a
    hard cut, and so does any other sound, also a made one at almost the same speed.
  - With more than one lane 48 kHz clips start on a whole sample: the one sample too
    many (see below) would sound together with the next clip.
  - A muted clip at its own speed is laid all the same, at zero: without it what follows moves, at 44.1 kHz.
- The audio mix can only lower a level. For gains above 0 dB a track's
  volume ramps are scaled by its largest gain and an audio tap multiplies the
  track by that gain again, so each clip ends at exactly its own gain.
- **Speed.** The sound of a clip at another speed is stretched once, with its
  pitch kept, into a 48 kHz float file as long as the clip. Every
  composition plays that file unscaled, so the player, both export formats and
  the loudness all have the same sound at the same time, and a fast clip cannot
  move what comes after it.
  - Why not the scaled segment AVFoundation offers (measured on macOS 27): for
    clips of a movie file, 7 to 16 reads in 20 of one film put all its sound
    4,095 samples (85 ms) late, and the rest did not. The same cut from a WAV file never did, but
    there what followed a clip drifted, 1,446 samples after a minute at
    1.22 and up to 1,985 at 1.1. `.timeDomain` was 548 early to 897 late outside
    the clip, and above 32× or below 1/32× the reader gave no sound at all.
    macOS 26.7 never was 4,095 late in 600 reads, but its reads differ too, and
    at 2× at least 29 in 150 had lost a click.
  - The stretcher is the system's NewTimePitch unit, driven by hand offline
    (`PitchStretcher`). The same source gives the same bytes. It rounds its speed
    (1,250 samples off after a minute at 1.22), so the speed is corrected by at
    most 1% from how much source it has taken; then the middle of every click
    stays within 70 samples through a minute, at 0.5, 1.1, 1.22 and 2. Its transient
    preservation is off: with it the loudness of speech at 2× followed the
    source at 0.85, without it at 0.99, as AVFoundation's did.
  - Around the clip the stretcher is given silence: it looks some 20 ms around,
    and sound that was cut away was heard at the edges. A word that starts
    right at the cut is at most 1.5 dB softer in its first and last 20 ms from
    0.8× up, and 2.6 dB at 0.5×, and all of it is heard: AVFoundation ran late there and lost the last
    15 ms of it (-36 dB or less at most speeds). The clip's own sound
    mirrored at its edges was worse, up to 4.5 dB down for a tone.
  - **Where a sped clip meets other sound** the two waves do not fit, and the
    step between them clicks: up to 0.41 for a tone of 0.4, where
    AVFoundation's stretching smoothed it over. So a run fades in and out within 2 ms,
    in its file. What the stretcher is given fades within 1.5 ms as well, or
    it smears the hard edge over the 20 ms around it. Inside a
    run (a split) nothing fades. A clip at its own speed beside it fades too, by one of two files:
    - Of a 48 kHz file, an *edge*: 2 ms that lie over the clip's own sound
      and take away exactly what a fade would (it fits to 3e-8). Until it is
      made the clip plays as it is. The clip starts on a whole
      sample of its file, at most 21 µs early: from between two, AVFoundation
      plays one sample too many at the end.
    - Of any other sample rate, a *copy* at 48 kHz of the clip and all it carries on
      with, which takes its place once it is made. AVFoundation converts such a file up
      to 70 samples off, depending on where in the film it is, so nothing fits over
      it, and a film with one beside a sped clip read differently from one read to
      the next. Above five minutes (115 MB in stereo) there is no copy and the edge stays hard,
      as between two clips at their own speed.
    - Why not volume ramps: the mixer never moves a volume faster than from
      nothing to full in 25 ms, so a ramp of 5 ms only dips to 0.8, and
      short ramps differ from read to read, by up to 0.001 (measured). That long a
      ramp takes 7 dB off the start of a word. A film without a change of speed has none of this.
  - A file has as many channels as its source, two at most. In two, one channel
    measures 3 LU louder, and `audio_normalize` would turn a fast clip down.
  - Files are in `~/Library/Caches/Bombilla/sound/<project>/`, named by a SHA-256 of the
    source's path, its size and date now (not what the project remembers, so a
    file replaced in its place is heard), its channels, the source range, the length,
    the stretcher's version and that of macOS. Gains, fades and mutes are not in them. Clips that carry on
    from each other (a split) share one, so a cut changes no sample. They are
    written beside their place and moved there when whole, and made again when
    missing, of the wrong length or not to be opened, so nothing of them is in a project.
  - Whoever plays files of a project holds a shared `flock` on its folder, and
    only a folder nobody else holds is trimmed. So making room in one program
    never takes what another one plays, and a program that ends lets go.
    `export_clearCache` does not ask: it throws them away whoever plays them, and they are made again.
  - Export and loudness wait for them, in a composition builder of their own. The player does not: a clip whose
    sound is not there yet is silent, everything else is in step, and the
    player is rebuilt once all of them are there, and every 3 s while there are
    more to make. A rebuild while playing holds the playhead until the new
    item has landed. That takes 29 ms for a clip of 3 s, 0.42 s
    for a minute and 4.2 s for ten (debug build); a film of 98 clips of 2.9 s, all at 1.22,
    1.3 s the first time and 4.5 ms for each build after (0.8 ms
    before), and with every other one at 1.22 0.8 s and 7.8 ms. Rendering its sound for an export takes 0.71 s (0.75 s before).
  - A cancelled export makes no more of them, except one the player waits for too.
  - A clip whose sound cannot be made is silent and the film plays. The window
    and `player_state.soundError` name the clip and the reason, and it is tried
    again every 30 s for as long as it is wanted. When it is there, whoever made it (an
    export, another Bombilla), the player gets it, once. An export stops with that reason.
  - Nothing is made for a composition that is gone. When a project is closed or
    another one opened, what its player still waited for is dropped; an export goes on, and when it has
    ended nothing of it is tried again.
  - The player gets a new item when sound arrives, which takes a moment. What is
    pressed in that moment (pause, a step, another speed) counts, not what played before.
    AVPlayer's own rate does not count right after that either: on macOS 26 it gives
    the one from before again for up to 5 ms (measured), after a pause as after a start.
  - The files have composition tracks of their own, one for each number of channels,
    beside the track's other clips. On one track with two kinds of sound (compressed and not, or two
    sample rates) the tap for gains above 0 dB stops the player at 0 s and
    the reader for good (measured); without a tap the mix plays.
  - Faster than 32× or slower than 1/32× a clip is silent.
- Sound effects and music are ordinary clips on audio tracks.
- Loudness is measured to ITU-R BS.1770 (integrated, short-term, true peak)
  and offered as a query, so an agent can set gains against a target.
- Export: AAC at the highest bitrate the preset allows, or uncompressed PCM in
  a MOV container when the preset asks for it.

## Analysis

- **Levels.** RMS and peak per 10 ms for each media file, read as a stream
  (a 20-minute file is never held in memory), computed once and cached on disk
  by the file's fingerprint. They feed the timeline waveforms and the silence
  finder.
- **Loudness.** Integrated loudness to ITU-R BS.1770 (K-weighting, 400 ms
  blocks, absolute and relative gates), loudest 3 s and highest sample peak,
  of a file or of the timeline as it sounds.
- **Silence finder.** The production flow's rules, deterministic:
  loud speech is the 99.5th percentile of levels; silence is 20 dB below it;
  a sound of 60 ms or less between silences is a click; the quiet end of a
  word (down to 15 dB under the silence line) belongs to the word; padding is
  kept after the word and before the next one; the silence after the last
  word is never cut, and neither is a pause at a clip's own edge. Cut edges
  are rounded inward to whole frames, so they never touch sound.
  `audio.findSilence` only lists the cuts; `audio.applySilenceCuts` makes
  them in one undoable step and sets the join fades.
- **Voice level.** `audio.normalize` measures the track alone and sets one
  gain on its clips to reach the loudness target, stopping earlier if the peak
  would pass the ceiling, in 0.5 dB steps.
- **Frame statistics** for the color tools.

Default cut rules, stored in settings:

| Setting | Default |
|---|---|
| Speed for talking-head footage | 1.22 |
| Loud speech | 99.5th percentile of 10 ms levels |
| Shortest pause that is cut | 0.25 s |
| Silence threshold | 20 dB below loud speech |
| Quiet word ending | down to 15 dB below the silence line |
| Click (counts as silence) | 60 ms or shorter |
| Kept after the last word | 0.35 s |
| Kept before the next word | 0.10 s |
| Join fade | 0.05 s |
| Voice loudness target | -16 LUFS, peak ceiling -1 dB |

## Code layers

A layer is a picture or a sound made by code. The project keeps the code, not
only what came out of it: source, assets, fonts, the command and the controls
(`MediaAsset.layer`). It is an asset like any other, so its clips are moved,
trimmed, split, masked, faded and given effects by hand.

- **Engines.** `text` and `shape` are drawn by the editor. `html` is a web
  page drawn frame by frame. `script` is any program: it is given a folder
  with the layer's files and writes pictures, a movie, a still or a sound.
  A finished file can be stored with its source (`finished`): it is shown
  until something in the layer changes, then the code makes it again.
- **Files** live in `files/` in the project, named by the hash of their
  content (`ProjectFiles`). Nothing refers to the folder they came from, and
  every earlier state of a layer can be undone to, because its files are
  still there.
- **Controls** (`LayerParam`: text, number, color, time, choice, file,
  toggle) are declared by the code's author and shown in the Clip panel. A
  time can follow a marker: its value is then worked out from the marker's
  place in the clip (`Project.resolvedParams`). Clips can be anchored to the
  same marker, so moving it moves a sound and the animation it belongs to
  together, as one command (`marker.set`).
- **Rendering.** `LayerHost` names a render by a digest of all it depends on:
  code, files, values of the controls, size, frame rate, length. Changing one
  control renders that layer and nothing else; going back finds the earlier
  render. Pages, and programs that take `{from}`, render in pieces of
  `layers.chunkSeconds`, nearest to the playhead first, each kept as HEVC with
  alpha. Until a new piece exists the timeline plays the last one. Export,
  stills and captured frames wait for the layers they show, and the hashes of
  the pieces are part of the export's segment hashes. Everything in
  `~/Library/Caches/Bombilla/layers` can be deleted (a test exports, deletes
  every cache, and compares the second export).
- **Same frame, same picture.** A page's clock stands still and is moved from
  frame to frame: `Date`, `performance.now`, timers, `requestAnimationFrame`,
  CSS and web animations and registered GSAP timelines read it, and
  `Math.random` is seeded. A page is always driven through every frame before
  the one that is drawn, so a frame does not depend on where rendering
  started. `layer.check` draws frames twice and names those that differ. One
  page pixel is one picture pixel on every screen: the view's own scale is set
  to 1 with a WebKit call that is not in the SDK. Zooming the page out on a
  Retina display instead made type sized in `vw` half as large (measured).
- **Versions** (`Project.versions`) each hold their own tracks, markers, looks
  and layer settings. Files and renders are shared, so a version costs a few
  kilobytes and switching is one undoable command.

### Whose code runs

A project can come from anywhere, and a script layer runs as the person. So
code runs only when it was written on this Mac, through the tools or the code
window, or when the person allowed it.

- Approval (`TrustStore`, in the settings folder, never in a project) is for
  the code: a hash of its command and files. Changed code is new code, unless
  the change was made here to code that was already allowed. A stranger's
  files count as their code before anything runs them. HyperFrames
  folders are edited in place by other programs, so they are named by the
  folder itself; a copied project holds other folders.
- Opening a project from elsewhere runs nothing. Its layers are striped on the
  timeline, a yellow bar shows all the code and asks, and `bombilla allow
  <project>` asks at a terminal, naming each file and where to read it. No tool can answer for the person: an
  agent is told to ask. The person's own agents can run programs through
  `layer.create`; whoever can reach the MCP server could always write files and
  is trusted as the person is.
- A page has no network: only the layer's own files load, whatever asks for
  them. This keeps renders repeatable and a page from sending anything out.
  Programs are not sandboxed.
- What a project file says is checked before it is used (`Project.checkSound`,
  on open and for every step of the journal): ids cannot point at another
  folder, layer files stay inside their layer, sizes and times are possible.
- A page that gives no answer is stopped after 30 s and 2 s for each frame, so
  it cannot hold up the other layers.

## HyperFrames host

- A composition is a HyperFrames project folder inside the project package
  (`hyperframes/<id>/`: `index.html`, `compositions/`, `assets/`). It is a
  media asset of kind `hyperframes`, so it is placed, moved, trimmed and
  split like any clip. Agents edit its files through the `hf.*` tools or on
  disk.
- Rendering is done by the HyperFrames command line (headless Chrome),
  chosen by measurement. The command is a user setting
  (`hyperframes.command`), so a machine can point it at its own wrapper that
  pins a version.
- A composition renders in slices of `hyperframes.sliceSeconds` (default 5)
  with alpha. HyperFrames renders alpha output only from time 0, so each
  slice renders from a copy of the folder shifted to the slice (`HFDocument`):
  elements with `data-start` are moved or trimmed to it, sub-compositions
  get their own offset, and every registered GSAP timeline is wrapped so the
  copy's time 0 plays the slice's start. Every slice frame matches a render
  of the whole composition (tested).
- A slice is cached under a hash of what its frames depend on: the root
  page, the sub-compositions it shows during the slice, every other file of
  the folder (large files by size and date), the HyperFrames version and the
  render settings. A change to one sub-composition re-renders only the
  slices that show it (tested). HyperFrames writes ProRes 4444; the
  slice is kept as HEVC with alpha, which is small and plays in hardware.
- Up to `hyperframes.parallelSlices` slices render at once.
- A program is waited for by asking whether it still runs, never with
  `waitUntilExit`: on a thread of Swift's pool that missed the end of a program
  that had already ended, in about one of a hundred short runs, and waited for
  ever (measured). One that does not stop at its limit or at a cancel is killed
  after 3 s with its children, and an output that a child keeps open is
  followed for 1 s after the program's end. ssh and rsync are waited for the
  same way.
- The timeline plays each slice's current render, or its last render while
  it is stale; a slice never rendered is empty. When renders finish, the
  player rebuilds.
- Looks never apply to a composition. Export renders missing slices
  first; their hashes are part of the export segment hashes.
- In the window the layer is a rose block, like other layers. It is moved and trimmed like
  any clip; what it shows is changed through its files.
- A depth composition (elements `#back` and `#front`, hidden per pass by
  the classes `pass-back` / `pass-front` on `<html>`) renders each slice in
  two passes, stacked in one file: back on top, front below. Its
  `const EDGE = [[start, end], ...]` lists when the person's outline is lit.
  `<video id="src">` (footage placed only for previewing in Studio) is left
  out of every render.

### Person matte

- A footage file's matte (`MediaAsset.matte`: `vision` or `imported`,
  command `media.setMatte`) follows source time. `MatteStore` makes it in
  chunks of `matte.chunkSeconds` source seconds, cached in
  `~/Library/Caches/Bombilla/mattes/` under a hash of the file, the
  mask source (imported masks by name, size and date) and the settings.
  Only the chunks the timeline shows are made; an older chunk plays while
  it is remade.
- Masks: Vision person segmentation (`matte.quality`, default accurate) on
  each frame turned upright and scaled to the matte size (longest side
  `matte.maxSize`), or imported PNGs named by source millisecond, the two
  nearest blended by time. Vision masks then get back
  what moves fast next to the body (`matte.motionFill`): a pixel whose
  brightness, at half the matte size, differs by more than
  `motionThreshold` from both the frame before and the frame after is
  moving now (the wall a hand has just left is not); moving pixels
  connected to the mask within `motionReach` matte pixels are added. Then
  the repair in time: closing in time over `closeSeconds`, and the wide matte as
  the union over `growSeconds`. A chunk decodes `2r + g` extra frames on
  each side, so it equals one pass over the file (tested).
- Measured on 1080p 30 fps test footage: about 75 ms a
  frame with two chunks at once, median overlap of a frame with the one
  before 0.998, lowest 0.956. Vision leaves out the chair but loses the tips
  of fast, blurred fingers; the motion fill gives them back (checked on a
  blurred hand against the wall, nothing added on the wall).
- A chunk file is HEVC, twice as tall as the matte: the tight matte on top,
  the wide one below, each pixel the signed distance to the outline (128 +
  4 per pixel, positive inside, exact transform clamped at 32 px). Cutting
  1 px inside, softening and growing the outline then need one texture read
  and no filtering on the GPU; distances also survive compression far
  better than a hard mask. A sidecar JSON keeps each frame's overlap with
  the frame before and change of area (`matte.status`).
- On the timeline each track with matted clips gets a matte track laid out
  like its clips (cuts, speed); the compositor receives the matte frame
  with the footage frame (tested frame by frame).
- Drawing a depth layer: each pass (back on top of the frame, front below)
  is first drawn alone at its own size and runs through the clip's effects,
  like any layer with effects. The matte of the nearest matted layer below
  it is drawn into a screen-sized texture as output-pixel distances,
  following the clip's transform. The elements cast a shadow on the wall
  behind the person: the alpha of the casting passes at a quarter of the
  size, Gaussian-blurred in two passes, offset, and cut by the person like
  the back pass, so it never falls on the person (`matte.shadow`: on or off,
  color, opacity, offset, blur, which passes cast it). The back pass is cut by
  phi((d - cutInset) / cutSoftness) of the tight matte (or the wide one
  with `matte.cutWith = wide`), the outline fills the band between the
  tight matte and the wide matte grown by the edge radius, the front pass
  goes on top: the same order as a composite made outside, with the shadow
  under the back pass. Edge radius, blink,
  fade and vertical profile come from `matte.edge` and are timed at the
  middle of each frame. Without a matte nothing is cut.
- Export makes the chunks it needs first; their hashes and the matte
  settings are part of the segment hashes.

## Covering faces

- A cover belongs to the media file and counts in its source time and in
  fractions of its upright picture. So cutting, moving, slowing, cropping and
  zooming leave it on the face, every clip and version that shows the moment
  has it, and nothing has to be tracked again. A clip can leave covers out.
- `FaceFinder` looks at every frame with Apple Vision, on this Mac: face
  rectangles, and where a body has no visible face, a head worked out from its
  eyes, ears, nose and neck. What was found is cached per file in chunks of
  10 s (measured: a 12 s 1080x1920 clip in 6 s, then at once).
- `FaceTracker` is pure and turns that into people and boxes. A face joins the
  person nearest to it; one that would have to jump is someone else. The box is
  a square 1.6 times the face, its center raised by 12 % of the face. The place
  is averaged over 7 frames; the size is the largest of 15 frames, then averaged
  over 15, so the box is large before the face is. Frames without a face take
  the nearest one, also after the person left: a box that disappears a moment
  early shows the face.
- The path is stored in the project, so a replay needs no tracking. A change by
  hand is a pin: its difference from the path fades out over half a second on
  both sides, runs into the next pin, or holds. Tracking again keeps the pins.
- The shader draws covers after the look and before the clip's effects: black
  is 0 whatever the grade does, and effects see the box instead of what is under
  it. Boxes are read from the live table looks use, so dragging one builds no
  composition.
- `face.check` compares the faces found in what the timeline shows (after crop
  and place on the canvas) with the covers, frame by frame. An export of a
  project with covers runs it last and puts what it found in its report as a
  warning; the file is still made. Vision can miss a face, so an empty list is
  no proof.

## MCP server

- The protocol is implemented in the repository (JSON-RPC 2.0 with
  `initialize`, `ping`, `tools/list`, `tools/call`); there is no SDK
  dependency.
- Two transports: HTTP on the loopback interface (`bombilla serve`), with a bearer
  token generated on first run and kept in the user's settings file, and
  stdio (`bombilla stdio`) for clients that start servers as child processes.
  Requests from a non-local browser origin are refused.
- Tools and their schemas are generated from the tool catalog, which itself
  generates every write tool from the command registry. MCP tool names use
  `_` where the editor uses `.` (`timeline_split`), because MCP clients accept
  only letters, digits, `_` and `-`. `bombilla tools`
  prints the full list.
- Every tool is available at all times, whatever the UI shows.
- Results are compact and paginated. Frames are returned as images.
- Several clients may connect. Their commands are ordered by the command bus,
  and the UI shows agent edits as they happen.
- `bombilla mcp` connects a client that talks over stdio to the running app,
  so an agent on another machine needs ssh and nothing else: the app never
  listens on the network.

### Two editors, one project

- Every call runs in an `EditContext`: who is editing (the person, or an agent
  connection by name) and the last revision they have seen. The journal
  records who made each step.
- An agent's edit is refused when someone else changed the project after it
  last looked (`stale_revision`). The check is on the whole project, not on
  the clips an edit touches: an edit that is still valid can still be wrong
  when what is around it changed, and looking again is cheap.
- A person's edit is for the film they see. A key or a click is done a moment
  later, when another project or version can be open, often with clips of the same
  ids. So the window notes both at once (`EditContext.film`, `start(for:)`), the
  session compares them in the same turn in which it makes the edit, and refuses
  when they differ. (`EditContext.session` is the project alone, for work that goes on through
  a change of version, such as an import.) A gap keeps the film it was picked in, a name being typed the one it was begun in.
  The looks, the accent and the buttons of the Clip panel go the same way, and a menu with Copy
  and Paste Grade keeps the film and the clips it was opened for.
- An agent's steps in a row are a run: one undo for the person, however many
  steps it took. `edit.begin` starts a new run and names it; without it a run
  ends when someone else edits or after 2 minutes.
- The window reads the project, revision, last record and undo group together.
  Notifications can coalesce. For the uninterrupted tail of the last agent's
  run, each record travels with its own before and after states from undo.
  Reopening a project, switching versions, a person's edit, undo and dismissal
  clear the live marks. Undo by an agent names the undone step in History's
  words. It never labels the group now underneath.
- `ProjectDiff` supplies both the lasting sky name strips and the count in the
  pill. It compares layer definitions and the look each clip inherits or
  overrides. Surviving clips still in order can slide with a ripple. A reorder
  keeps the longest sequence in its old order, preferring earlier old indices
  on ties. `ChangeSpot` finds the earliest touched edge, marker or comment.
  A removed item beyond the remaining film points to the end.
- While the agent works, a hollow sky playhead glides to each change in 150 ms.
  A sky outline inside the touched clips lasts about a second. A drag holds
  the marks back until release. Reduce Motion skips glides and fades. A
  separate overlay redraws the affected strips. The person's amber playhead,
  selection, scroll and playback stay put. Only clicking the pill or edge
  mark goes to Edit and reveals the destination. The last agent to write
  has the playhead. Ten seconds of quiet ends the live display, even outside
  Edit. VoiceOver announces each group once per opening, including across
  pauses. No presence state goes into the project or journal.
- In debug builds `ui.perfTest` measures display intervals over two passes
  from the same cut, with and without live marks. Each pass makes 50 edits
  with a 60 ms sleep after each, then allows 1.3 s for rings to clear.
  In one 500-cut run, `over16ms` (strictly over 16.7 ms) counted 58 of
  145 intervals with marks and 57 of 146 without. Both had 47 over 25 ms.
  Drawing the overlay took 0.05 ms at the median and 0.20 ms at worst.
  Neither pass sustained 60 fps.

## UI

- AppKit window. The timeline is a custom view that draws only the clips in
  view, and the player is an `AVPlayerLayer`, which shows HDR footage in HDR
  on displays that have it (preview range, above). Panels added later may use SwiftUI.
- One window with five places (*Places*, below). Only what is about the app rather than the film
  is a window of its own: Settings, Keyboard Shortcuts, and the code editor.
- The MCP server runs inside the app, on the same open project. The window
  follows every change, whoever made it.
- Dragging works out commands (`HandEdit` for edges, `Landing` for clips that
  are moved or come from the library or Finder; both pure and tested by
  themselves), applies them to a copy of the project and draws that copy;
  letting go applies the same commands to the project as one step. What is shown while dragging is what happens, and a
  drag never ends in an error. An agent's edit in the middle of a drag is
  taken into account, since the copy is made from the project as it is then.
- On the main track the rest follows an edge and clips change places, so there
  are no gaps to clean up. While an edge is dragged the player shows the frame at that edge, from a
  composition of that one clip made as long as its file, so no composition is
  built per mouse move.
- **A clip that lands makes room or overwrites**, on every track, by the switch
  on the timeline's bar (`timeline.landing`; ⌘ does the other one for one drag).
  *Make room*: over the first half of a clip it goes before it, over the second
  half after it. A gap is room: a clip that fits goes in and nothing moves, and
  later clips on that track move only by what is missing (`PlacementMode.push`).
  Off the main track a clip by hand goes back from the mouse at most 24 points to
  fit before the next one; further away it starts at the mouse and the next one
  moves (`Way.pull`). It used to go back as far as it took, which held a title
  seconds away from the hand. Without a `pull` (an agent's `clip.move`) it still does. A clip put back where the order stays the same changes nothing.
  Music never makes way by hand (`Way.follows`): it is in the way like a locked
  clip, and what is held takes the nearest place beside it, however far that is.
  With no such place the label says so before the drop, which changes nothing.
  A paste or a copy that is sent on like this says where it went and what was in
  the way. ⌥ goes in exactly at the mouse, splits the clip there and moves everything
  after it. With a shot in the hand that is the film, whichever of the held clips
  the mouse has: a title goes by the shot it lies on, and the shots go in side by side without a
  hole. A copy does the same, and only the film is cut in two. A sound put in alone moves
  only what has to make room when something that stays lies behind it, and is refused
  when that is where it would go. *Overwrite* cuts away what is covered and moves nothing; until the
  mouse lets go that part looks out over the clip, hatched and struck out, and
  the label names it. Only the main track closes behind a clip that
  leaves, and only when making room.
- **Titles, sounds and markers go with their shot** (`Follow`). When an edit moves
  a shot of the main track, a clip on another track moves by what the moment of
  footage under its start moved, so it stays on that moment through an insert
  that splits the shot, a trimmed head, Q and W, a reorder or a change of speed.
  A marker does the same, and what is anchored to one moves with it, once.
  What the person selected and dragged goes where they put it. Left alone are
  locked tracks, *music* (a sound under more than one shot, or longer than its
  own), a picture over the whole film, and what lay on a shot that is gone. Where
  two then meet, the later one makes room. A sound of the same file in step with
  exactly one shot is that shot's own, cut to start early or end late, and goes
  with it although it lies under two. It **keeps step or isn't moved at all**, for a
  voice beside the lips is worse than one that stayed. When something is in its way, a
  landing (a drag, a paste, a reorder, a nudge) is refused and names it. A delete,
  a trim or a change of speed goes ahead, the sound stays where it was, and the
  edit says so (`ApplyResult.stayed`). The label says it while the mouse still holds
  it. Where there is little room names are cut, never the reason. An agent's error names
  the command of the batch, and what a person reads leaves that out (`PlainWords.swift`).
- **Each of them is placed once per gesture** (`Gesture`), however many commands
  the gesture is: from where it was before the first one, to where the whole
  leaves the moment under it. Working it out command by command moved a title
  twice when it was held together with its shot, and let an exact insert
  lose its place half way. What stays (`Project.staying`) is an obstacle from
  the start rather than put back afterwards. A marker and the clips anchored to
  it go as a whole; if one of them can't (music, a locked track, something in the
  way, the start of the film) none does. Only when a held clip is put right on
  them do they go on, and then together. Both halves of a cut know which clip they
  came from, so footage that is in the film twice is never mistaken for the
  other. `GesturePropertyTests` makes random films and gestures and checks this.
- **What the app does in one go is one gesture, a batch is not.** A batch the
  person put on a key does what the same batch does from an agent: each command
  follows where it says `follow`, worked out by itself. Mixed commands, some
  of which follow and some not, have no one answer to where a title was before.
- **The result is stored, not the rule.** The switch beside Snapping
  (`timeline.follow`, on) speaks for edits by hand; an agent asks with `follow`,
  off unless it does. `prepare` works the new starts out and stores them in that
  same field, on the last command of the gesture, so a journal from before this replays as it did, one undo takes
  all of it back, and the drag's label ("3 clips follow") counts what will land.
  From outside `follow` is only true or false: an agent can't send starts. An
  older Bombilla can't read the starts in a journal that isn't compacted yet, so
  close the project here, which empties the journal, before you open it in an older one.
  It used to be that no edit touched another track; people then moved every title
  by hand after each change to the cut.
- **Selected clips move together.** On each destination track, touching clips
  push as one block. Search in both directions from the requested position for
  the nearest shift that fits the group, earlier on a tie. By hand that counts
  only within the 24 points; further away the group stays at the mouse, and one
  that would start inside a clip goes to that clip's nearer side. A copy uses the
  same rule. Main takes a block side by side at a cut, from zero through the
  last clip's end. A drop at either end stays there. If no cut fits all tracks,
  Main decides and the other tracks make room. What stays (`follow`) makes none:
  when it or the start of the film leaves no cut, nothing lands, and the label or
  the error says why. Beside a cut it would leave black. They keep their distance to
  the clip in the hand if it lands on Main, otherwise to the first clip in
  the block. The label says when separated clips on Main will be packed
  together. For `clip.move` with `push` and `along`, `prepare` records the
  starts unless supplied.
  Replay uses the saved times without searching.
- While something is held only that is lit, at the place where it lands. At the
  mouse is a lighter copy, small for a file from outside, and an arrow at the
  edge of the track when the place is out of sight. The label stands beside the
  track, never on it nor on the ruler.
- What makes way glides there in 0.14 s (`Glide`, off with Reduce Motion); the
  project itself is never in between. A drag from outside has the same preview:
  the file says “Reading length…” while a temporary three-second outline stands in. The
  drag's own picture is hidden, since the clip is already drawn where it goes.
  Its end catches on edges only once its length is known. A drop is worked out
  again when it is applied, for the project it was let go over: a file that got
  into the library meanwhile is used from there, and when another project was
  opened nothing is placed. If an early Finder overwrite would cut a different
  range, the corrected hatching stays until Return applies it or Escape cancels.
  The label then has both answers as buttons as well (`WaitingLabel`, a view over
  the timeline, so the playhead does not run through it). A drop takes the
  keyboard: Return went to Finder, whose window was still the active one.
  Scrubbing and edits that leave the proposed clips and losses unchanged
  keep that preview. Leaving Edit or changing the result dismisses it with
  a message. A known length or a Make room drop needs no confirmation.
- Over the timeline a plan card previews its first accepted take with that
  take’s source marks, using the same landing and undo path as a library
  drop. The label identifies the take when several are accepted, and Tab takes the
  next one. A card whose shot is removed meanwhile says so and lands nothing. Returning
  to the strip resumes reordering. While the insertion line is visible,
  releasing the card moves it there, even above the strip. Escape cancels
  either gesture. Suggestions stay in the plan.
- Over the top picture track or under the last sound track a new track opens. It
  stays open for the rest of the drag, so the tracks do not jump; a file on its
  way in from the library crosses the ruler, so there it opens only after 0.3 s.
- Snapping (`timeline.snapping`, the button beside the switch, N) catches the
  start or the end of what is held within 8 points; ⌃ skips it for one drag.
  Being right on an edge counts, so the line and the tick stay steady.
  The in and out marks are edges too. A playhead that is dragged catches within
  6 points; a click goes exactly where it is, as people click to look at a moment.
  Zoomed out so far that three edges are within reach, it catches on none.
  SF Symbols has no magnet, so its icon is two arrows that meet at a line, and
  point away from it when it is off.
- **Every gesture is one step or none.** Escape takes back whatever is held, and
  a gesture that ends where it began applies nothing. The code of each is a file
  of its own (`TimelineBox`, `TimelineBlade`, `TimelineSound`, `TimelineClipboard`,
  `TimelineFine`, `TimelineHeaders`, `TimelineRuler`)
  beside the view, which only passes the mouse on.
- A drag from empty track space is a box: it lights what it touches at once and
  selects when the mouse lets go, so the panels are not filled again for every
  clip on the way. A click there clears the selection and moves the playhead.
- **A click in a gap picks the gap** (`TimelineGap`): it gets an outline, and Delete
  closes it on its own track; titles go with their shots as in any edit. Its
  right-click menu does the same. The space after the last clip is none.
- The blade (B, the switch on the bar; A is the pointer) cuts at the frame its
  line shows and leaves the playhead alone. Ends of the clip's own track do not
  pull it, and within 3 points of one it offers no cut: a second click on a cut
  would leave a piece too thin to see. What a click cuts is worked out again on
  the project as it is when the cut is made. Cutting is all it does to a clip: it
  trims, moves and shapes nothing, and empty space is as with the pointer. B held
  for longer than 0.3 s, or while something was cut, is only for as long as it is
  held, or until the window loses the keyboard or another place is shown.
- Going to another place puts back whatever is held over the timeline, and the
  picture there is the playhead's. The blade stays chosen, as the selection does.
  The keys of the blade, of ⌘B and of cut, paste and duplicate count only in Edit.
- **Under the blade the picture is the film at that frame** (`FilmStill`), titles,
  pictures and grade included, read from the composition the player already has.
  Clips whose file is missing are not in it: over one the blade shows the film
  without it, and past the end of what is left the player's picture stays, never
  a frame of another clip. Trimming shows the clip alone, because there the frame
  sought is the clip's own. Nothing lies over the picture while the film runs: whatever was shown or
  on its way when it started is dropped.
- The picture over the player is the last one asked for. A control that is let go ends only its own preview, so
  the blade's frame stays when the mouse went straight on to the timeline (`endTimelineFrame` ends that one), and
  crop mode's picture comes back after it. Escape first gives up what the mouse holds, then goes to what has the
  keyboard, and only then puts the blade away.
- ⌘B cuts the selected clips under the playhead, else the clip under it on the
  main track, and says why when it cuts nothing (`Blade.atPlayhead`). ⇧⌘B cuts every
  track that is not locked, whatever is selected. ⌥⌘A selects what starts at or
  after the playhead (`$later`), not the clip it runs through.
- Q and W choose the same way (`Blade.toEdge`, `ui.deleteToEdge`): they take the
  start or the end of the selected clips under the playhead, else of the one on the
  main track. Only the main track closes up. What stays of a selected clip stays
  selected, though cut from the front it is a new clip.
- **⌥ when a clip is picked up drags a copy, ⌥ pressed later means exactly
  here.** The first is what Final Cut and Finder do. Letting ⌥ go and pressing it
  again during a copy also means exactly here, so nothing is lost.
- **Copies are whole clips** (`clip.paste`, `Landing.paste`): the clipboard keeps
  the clips themselves, not their ids, so they can be pasted when the originals
  are gone and in another version. Effects, keyframes, masks, speed, sound and
  crop come along. The look comes along too, and is added to a version that
  lacks it. A link to a marker or a card of the plan stays only where that marker
  or card is. A layer is shared, not copied: its text changes in both places.
  Comments belong to a moment of the footage and are not copied. Each clip goes
  to the track it was on, or, when that is gone, to a free one of its kind or a
  new one. A look the version has with other values stays as it is there, and the
  window names it. `clip.paste` holds what comes in to the limits of the single
  commands, which both take from `ClipLimits`.
- **A paste starts at the playhead and takes it to its end**, as in Final Cut, so
  pastes follow one another. All clips keep their distances, also gaps between
  clips of the main track. Off the main track what is in the way moves on whole.
  Clips of the main track go between others; where that would start something
  before 0 s, or move what lies before the playhead, the next place that works is
  taken, at the latest after the end. Undoing a paste takes the playhead back to
  where that paste was made and redoing it goes on again, unless it was moved in
  between. The history says which step it was, by the seed of its command: undoing
  a deletion, a change of version or another paste of the same clip also brings
  pasted clips back, and leaves the playhead alone. While the film plays it is left alone. Duplicate leaves the playhead
  and goes on from the copies, which are selected.
- **So does footage a person adds to the main track** with Return, a double-click,
  Add to cut or Add at playhead: one after another they stand in that order, in
  both placement modes. It is the same code and the same way back (`goOn`).
  Titles, sounds and drops leave the playhead alone. While the film plays, each
  goes in where the running playhead is, so one may split the one before it.
- Volume and fades are shaped on the clip: a line over the sound, a handle at
  each end, both through `clip.setAudio`. They show on the clip under the mouse
  and on selected ones. At 44–64 points across, selecting a sound puts its
  fade handles at the top corners and leaves the edge below for trimming. The
  waveform follows the volume and the fades. A fade ends at half the clip, as it
  does in playback. A muted clip is dimmed, has a mark and no line.
- **Slip is ⌥⌘, slide is ⇧⌘, both held when the clip is taken.** They need two
  keys because one alone already means something for a move, and they are keys and
  not tools on the bar because nobody stays in them for long. Slip moves the
  footage under a clip (`clip.slip`) and goes with the mouse: to the right is an
  earlier part. Slide moves the clip, or the selected ones on its track, and what
  touches them gives and takes the room (`clip.slide`); their own part of the file
  stays. Each stops where the file or a neighbor ends and the label says which.
  Inspector slip buttons move a source frame per press, or a project frame
  for sound without pictures. The trim label names Ripple, Trim or Roll.
- While footage slips, a clip slides or a cut moves, the picture is the two frames
  that change, side by side (`TwoUp`): first and last of the clip, or the last
  before and the first after. On the main track each comes from a composition of
  that one clip, as with a trim. On a track over it they are frames of the film with
  the change in it, since a title alone is on black; there, where nothing touches the
  clip that slides, they are its own first and last. A trim keeps one frame, since
  only one changes.
- The two frames are up from the first move until the clip is let go, and only
  `TwoUp` puts them there. Every gesture that shows something starts with
  `previewBegins`, which ends what the last one left running. Playing, Escape and
  leaving Edit take them away at once, and the outline of the selected clip is off
  while they are up. Taking hold stops the film; Space then plays it with the clip
  still held.
- The label of a trim has the change in seconds and frames, the new length and how
  much footage is left on that side.
- `,` and `.` slide a clip of the main track that touches others: it has no room to
  move by itself. Elsewhere they move the clip, as before.
- **Solo** (`Track.solo`) silences every track that is not soloed, in playback and in
  export alike. Share › Export says so before it starts and the export in its
  warnings, by what is heard: a soloed track that is muted or has no sound is not
  named as heard. It is kept in the project like mute, so it can be undone. Mute
  wins over solo. The names' column offers it on main and audio tracks; a track of
  another kind that an agent soloed shows it there too, to be turned off.
- Track heights (`timeline.heights`, by track id) belong to the person, not to the
  project: an agent's view and another person's are not changed, and there is no
  step to undo. A picture track over the film is 54 points high unless changed, so
  its pictures have room under the name.
- A track held by its name passes another once it covers half of it, counted from
  where the tracks were when it was taken, so tracks of unequal height do not
  flicker. Pictures stay above sound, and the main track is not held.
- The ruler and marker lane stay at the visible top while tracks scroll. Their
  drawings and hit targets share that origin. Labels leave four points around
  the playhead cap and range grips. Track names and buttons stay centered together.
- **The marked range stays** until Escape (with nothing selected), ⌥X or a new one.
  It used to go with any click, which is no use for a mark that is set to work
  with. An in mark alone reaches to the end of the film. Where a mark and the
  playhead are in one place the mouse takes the playhead, which is what comes next
  after I. Marks belong to one version of one project and are never saved.
- **A key never cuts what the person cannot see.** Delete takes the marked range only
  with nothing selected and both ends in view; else it cuts nothing, says so and
  offers to show the range. Delete on selected clips, and the keys that cut at the
  playhead, go there first, along the film and down the tracks. Selected clips go
  even when not all of them fit in the view, since the person chose them; then it
  says how many were out of view. `BestView` looks for that place both ways together:
  how many clips are in view changes only where one of them comes in or goes out, so
  trying those places finds the most there can be. Cutting a range says what was cut.
  Tools are not limited by the view.
- **Keyframes of the selected clip are diamonds on it** (`TimelineKeyframes`), one
  for each moment whatever is keyed there. A click goes to it; moving and
  removing them stays in the Clip panel.
- **One press takes one thing.** Delete, Q, W, ⌘B and Escape do nothing more while
  they are held: Delete would go on from the clip to the marked range, and Q and W
  from clip to clip. In a text field Delete repeats as everywhere.
- A clip or an edge that is held goes back when another version opens. Its clips
  have the same ids there, so the drop would land in the wrong one.
- The ruler has two rows: times, which scrub, and a lane for markers and comments,
  so a name never covers a time. A name ends before the next thing in the lane.
  Going somewhere on it keeps the selection, so a clip can be picked and then cut
  at another moment; Escape and a click on empty track space clear it.
- Amber on the timeline is what is picked, where a drag lands, and the playhead.
  A switch that is on is a filled gray button, the zoom is gray, and a planned shot
  without footage is a dashed gray box: with all of those amber too, the selection
  did not stand out.
- On a paused picture the covers of the clip in the Clip panel and the selected
  clip have an outline with corners (`PictureOverlay`). Dragging works like on
  the timeline: a copy of the project is changed and shown, letting go sends
  the same change as a tool. A click selects the smallest clip under it. A shot
  that fills the picture is resized by its corners but not moved by a drag.
- Menus follow the macOS layout: the app, File, Edit, Insert, Clip, Timeline,
  Playback, View, Window, Help. Help › Keyboard Shortcuts (⌘/) lists every
  key from the current keymap and the menus. `⌘W` closes the front window; on
  the editor it closes the project and leaves Welcome, as `⇧⌘W` does, and the
  app stays open without a window. While an export, an import, a copy or a post
  is running, closing and quitting ask first (`Leaving.swift`), and work that
  is stopped takes its temporary files with it. `⇧⌘R` shows the project in Finder, and `⇧⌘Y`
  opens History. Menu titles are in title case, buttons and headings in sentence
  case. ⌘F goes to the search field of what is in front, and Escape there clears it
  and gives the list the keys; a note or the words come back as they were, and a late
  answer changes nothing. ⌘S sets the number or text being typed and says that the film
  saves by itself. It never adds anything: a comment or a reply stays in its field, and a
  number that cannot be read keeps what was typed, and the line says so.
  Only Return adds a comment or a reply (`CommentDrafts.swift`). One that is left, by a
  click or because an agent went to another place, waits in its field with an edge in the
  person's color. It is kept in the window, by film and by card or comment, until it is
  added, dropped with Escape or its comment is gone. View lists the panels of the place in front, numbered
  as they stand on screen (⌥⌘1, ⌥⌘2…). The card's items are in the File menu of Plan
  and Footage only.
- Recent films are in Open Recent and the Dock menu, where macOS shows them even when
  the app is closed. Clear Menu empties both and leaves the open film. An app with a
  `BOMBILLA_HOME` of its own stays out of the Mac's list (`RecentFilms.swift`). A film
  dropped on Welcome opens.
- When the window comes back from behind another app the keys go to what had them, else
  to the list of the place or the timeline (`KeysComeBack.swift`). AppKit would give them
  to the rail, where the arrows change the place. Only Tab puts them there.
- What failed is said in plain words (`PlainWords.swift`). Errors are written for agents
  (rule 4) and read part by part: a part with the name of a tool, a parameter or a setting,
  as they are registered, or an id is left out, and every other part stays, wherever it
  stands. Only with nothing left does the person read "Couldn’t change the speed". A
  message too long for the line keeps its end, where the way out stands. Which one of
  several commands it was ("command 2 (clip.add): ") is left out first. Many parameters are
  ordinary words ("to", "mode", "start"), and count in three shapes only: `pass overwrite`,
  `mode is push` (also `must be`, `is one of`) and `mode "push"`, the last two with a value that
  parameter takes. Anything else is taken for English. A message for agents that fits none of them
  is written anew, in `PeopleWordsTest` with the real messages and the line each becomes; the rule
  gets no fourth shape. Files go by their name where
  it is sure where the path ends, nothing in quotes is changed, and a word is an id only
  when it cannot be read as a word. The original waits behind Details whenever the line says less.
- No system blue in lists and search fields of our own: the chosen row is a shade lighter (`QuietRow`),
  with the amber ring while its list has the keyboard, and every search is a `SoftSearchField`. That one
  stays an `NSSearchField`, which ⌘F, Esc and VoiceOver ask for. A ring shows only while its
  window has the keyboard, on fields (`FocusRing.isLit`) and on everything we draw (`FocusRing.draw`), and comes
  back with it: what has the keys is redrawn when any window gets or loses them, a sheet or popover too.
- The box that checks a file for import is our own (`TickBox`): empty it is the ground with a line that is always there,
  checked it is the accent. It can't be changed while an import runs. VoiceOver asks a button's cell, so its label is set there.
- Sliders fill from their neutral value (0, or 1 for speed and scale, the
  center for position), blue toward higher values and red toward lower.
- Color presets (look profiles) are saved, updated, renamed, deleted and
  applied in Color; the last one used stays selected across
  launches (a per-viewer UI preference in user defaults).
- The notes agents write are beside the plan, as formatted Markdown, with
  search and a way to the clips and time a note is about.
- On the timeline a text layer shows its words once and a counter shows its
  endpoints and unit, pinned inside the visible part of the clip. Mauve stays
  on the name strip. Other picture layers keep their filmstrip.
- The timeline zooms from 6000 px a
  second (a 60 fps frame 100 px wide) to 0.02 px a second (hours on one
  screen); times show hours from an hour on. Sound shows as CapCut-style
  bars: across sound clips, along the bottom of picture clips.
- Every menu item and key runs a tool from the same catalog agents use. Menu
  items show their live keymap binding in the key column, single keys such as Q and M
  too. The menu bar (`MenuBar.swift`) only takes keys with ⌘, ⌃, ⌥ or fn, so a single
  key still goes to what has the keyboard first and is typed in a text field.
  Undo, Redo, Cut, Copy, Paste, Delete and Select All route through the
  responder chain so ⌘Z undoes typing inside text fields and project edits
  everywhere else. Timeline edits count only while the editor is in front with
  no sheet or popover on it and nobody typing. Menus, keys and `runEntry` ask
  `takesCommands` and the current place's `keyCounts`.
  In Plan, ⌘N finishes the field being typed and adds one card, even when
  held. ⌥⌘← and ⌥⌘→ move a card outside text fields. Elsewhere ⌘N opens
  New Project. The person's own bindings take precedence. `NSMenuItemValidation`
  disables items that cannot act, by rules read from the project (`MenuRules.swift`):
  trying each command on a copy took 72 ms to open Edit with 500 clips selected.
  A test holds every rule to what its command does on random projects.
  Undo and Redo name what they undo (`HistoryWords`, shared with History),
  including agent runs (`Undo Claude: grade footage`). Each command spec
  supplies its action phrase and the small label beside the agent's playhead.
  Tooltips resolve
  shortcuts from the live keymap through one helper, and keymap changes over
  MCP refresh menus, tooltips and both shortcut lists immediately. Restoring
  defaults asks first, and applies only to the bindings the person confirmed.
- A key is changed by pressing it (`KeyRecorder`): "Press a key…" stands in its
  place, Escape ends that, and while it waits even ⌘Q goes to it. Taking a key
  from another action asks first. Settings checks both bindings as shown and
  writes the change under one lock. The row keeps its place, and an action that
  lost its key stays in the list. Add… is one sheet: a list of what the menus can
  do, and the same recorder. Tool names and arguments wait under Advanced; without it an
  action that has no words of its own is a "Custom action", and is not in Add's list.
  `Keymap.tool` is the one rule for what a key may run, for the sheet, the list and
  `keymap.set`, in both spellings of a name: the editor's and the window's tools, never one that posts or changes the
  keys. A key held while it is recorded does nothing more until it is let go (`HeldKey`).
- Settings draws what the settings say (`UserSettings.kinds`): a switch, a menu, a
  number with its unit or a text, from the type of each field and the rule beside
  it in `SettingKind.swift`. `settings.set`, an export preset and the size of a project ask the
  same rules, so a new setting needs no work in the window. Every value that changes is checked, also
  inside an object, and an old one that wouldn't pass never blocks another. A refusal stands
  under its row. The window follows the settings while it is open: what is being typed
  stays, and Escape shows what is stored by then. Lists, raw
  values and what the app remembers by itself show with Advanced on.
- Project questions and open/save panels attach as window-scoped sheets
  (`Sheets.swift`); track, marker and version renames happen in place, comments
  open in a small popover at the playhead, and Save Export Preset / Other Macs
  use styled form sheets. Only a failed start, and quitting with a sheet already
  up, are app-modal. An answer about a project counts only while that project is
  open (`about:`), and Return never confirms losing something (`Sheets.sure`).
  Escape closes each of them from any field (`Sheets.escaping`), as a text field
  keeps the key from the Cancel button.
  An unsent comment is kept for its moment until it is sent or emptied.
- **One sound at a time.** The film and the viewer in Footage have a player each.
  Whichever starts pauses the other, and the viewer pauses when its window is
  minimized or hidden. Another file put in the place of the one it shows is
  opened instead, as that is what Return adds by then.
- **Clicking a control leaves playback keys with the film.** In places with
  a player, Space plays and arrows step. Text, lists, the picture, the footage
  grid and the plan board and take strip keep their own keys after a click
  (`KeepsKeysAfterClick` in `EditorWindow`). Tab
  goes to controls, a 2 pt amber ring shows the item, and Escape goes back. A
  control names the keys it uses (`TakesKeys`); every other key is the
  timeline's. A held key is like a drag: one change when it comes up. A click
  on anything but text first sets the value being typed, and the panels wait for
  its release before they are built again, so the pressed button stays.
- **A value goes to the clip it was set on.** A control reads its clips and look
  when it is used, never in the task that runs the command, and a panel ends a
  held key or typing (`PanelFocus.settle` and `TrackSlider.settleNow`) before
  it turns to other clips. A drag in progress is cancelled when the selection changes.
- VoiceOver exposes
  timeline tracks and heights, lock, mute, solo and hide checkboxes, clips
  and marks (`TimelineView+Accessibility.swift`), footage tiles and their marks,
  the Plan board and strip, and toast announcements. Reduce Motion and Increase
  Contrast are honored through
  `Accessibility.swift`.
- Secondary windows remember their frames in `window-frames.json` inside the
  active settings folder (`WindowState.swift`, never touching the installed
  app's saved state under `BOMBILLA_HOME`) and set `.fullScreenAuxiliary` so
  they can sit beside a full-screen editor.
- **Two colors, for the two who edit** (`Theme.swift`). Amber is the person:
  the playhead, play, what is selected, a value that was moved, their comments,
  a shot still to film. Sky is the agent: its clips while it works, its comments,
  its Undo. Everything else is a neutral dark gray, so it does not tint what the eye
  makes of the footage. Text is at least 4.5:1 on what is under it. Numbers and times are set in the rounded system font with
  digits of equal width; nothing else is.
- Controls are the app's own drawing on AppKit's classes (`Controls.swift`,
  `CommitSlider`), so keys, VoiceOver and the self-test work as with stock ones.
  A slider's value can be typed: click it.
- An export shows as a tile in the rail while it runs, whoever started it, on
  the Export button and under Share, which stops it. Nothing shows a status that is as it should be: no server address, no
  "rendered", no revision number.
- Clips show their pictures (`Filmstrips.swift`). They are read in the background
  at a few sizes, wait while the film plays, and a clip draws what is there: the
  timeline never waits for one. The two lists of footage, in Edit and in Footage, share what they read (`Shelf`), at most
  700 pictures, and forget it when another film opens. A see-through layer is shown close up, cropped
  to what is drawn on it.
- Looks are chosen by eye (`LookGallery.swift`): each is a small picture of the
  current frame with that look on it. Pointing at one tries it on the picture
  without an edit; a click applies it. A look whose values were all reset counts as the original, and one changed on
  the clip has a dot after its name.
- **The Clip panel answers where it was asked** (`ClipAnswer.swift`): one line under the row of the button pressed, with a
  spinner while it works. It belongs to its project and its clip, track or film: when another one is picked it goes, and one that comes
  late is dropped. It follows the job it started, by its id (`JobCenter.onStart`), and a failure says what to do. No job
  id or tool name shows.
- Footage and the Media pane in Edit use the same searchable browser. Source
  files precede layers in recording order and in Edit. Layer pictures and
  sound come from existing renders or native drawings. Browsing never
  runs layer code. Only visible rows request pictures and waveforms. One
  image generator follows
  the pointer until it leaves the file. Each finished frame shows while the
  next one is read. Moving allows a nearby key frame. At rest the exact
  frame replaces it.
- I and O mark the file under the pointer when moving over its picture
  was the last action, even while holding Option to listen. Another key
  or a click elsewhere returns those keys to the keyboard focus. Moving
  alone leaves the field editor in place. Letters in a search field stay
  there. Return and Down focus the grid and pick its first result. A mark
  in Footage selects the file unless already selected and focuses the grid.
  Return and double-click attach to the shot being sought, or add to the
  cut otherwise. The search survives a visit to Edit, whose library always
  adds to the cut. On return to Footage a selected file gets the keyboard
  once the grid is in the window, unless the rail still has it or another
  control is in use. On a card, Space toggles the highlighted
  files that can be imported.
- **A take is played in Footage** (`FootageViewer`), over the grid with the
  sources still there. Space opens it, on a card a double-click or L. It has an
  `AVPlayer` of its own, so the film's playhead and composition are untouched,
  and it reads the original while that is here, for a picture as sharp as its
  size. It gets the keys before the grid. I and O mark at its playhead, and
  Return does what Return does in the grid. macOS's own preview panel was not
  used: it has no marks, no J K L, and hides what it was opened from.
- A cell in Footage is as wide as its picture (`FootageGrid.frames`), so rows
  hold as many files as fit and up and down go to the nearest cell. A row is as
  high as its highest picture.
- What every layer looks like is kept while its film is open (`LayerPictures.swift`): a picture of
  256 points at most, or the levels of its sound, for 200 layers at most. It is read from
  the layer's render as soon as there is one, in view or not, so Footage and the library start
  with pictures. Only what was rendered already is read: browsing never runs a script or opens a
  page. Until then a tile says how far the render is. The pictures go with their layer, and with the film.
  A layer is looked at again when what it is drawn from changed, a marker it follows too, and only the
  tiles in view are looked at side by side: the others take turns.
- A file’s optional marks live on its media asset. A library drag carries
  the asset id alongside the URL. The timeline, picture and plan use the
  marked range. Finder drops use whole files. Selection, drag and import
  follow the filtered order. Hidden ticks remain checked for later.
  Import in Footage adds to the pool only and selects what came in. In
  Edit, Import and add places the new clips too, as one undo step.
  Moving four points starts a drag. Cancelling brings Footage back.
- Panels: Clip holds speed, sound (gain, mute, fades),
  fit and crop, slip, replace, the footage's person matte, a HyperFrames
  layer's render, status and lint, and the track-wide sound tools (pauses,
  loudness, gaps, join fades); Words shows a transcript at its timeline
  places (click a word to go there, search). History opens from the rail.
- Timeline: track headers have lock, mute, solo and hide buttons (double-click
  the name to rename); markers are flags under the ruler's times that edges snap
  to, one flag for all on a frame of the film as its rate is now; I and O, or ⌥-drag on the ruler, mark a range that Delete removes from
  every track;
  right-click menus on clips, headers, the ruler, markers and the picture. Footage
  dropped on the picture goes to the end of the main track, pictures and sound
  to a free overlay or audio track at the playhead. Return or a double-click in
  the library adds footage exactly at the playhead. Make room splits Main there
  and moves the tail. Overwrite starts there too. Only drags use the midpoint.
- The inspector for effects and looks is generated from parameter schemas.
- The keymap maps key chords to tools with fixed arguments; `$playhead`,
  `$selection` and `$later` (the clips from the playhead on) are filled in when the
  key is pressed. The default follows
  CapCut; a user `keymap.json` next to the settings file replaces it, and
  the `keymap` tools change it. A bound key is taken from the menu item that
  had it, except the keys of the Mac and of typing (⌘Q, ⌘H, ⌘, and ⌘Z X C V A),
  which `keymap.set` refuses, as it does a key that cannot be pressed. What a key may run
  (`Keymap.tool`) is asked again when it is pressed, for a file written by hand. A key for a tool that
  changes between two menu items (G) does that whichever item it stands on. A keymap
  saved with one still opens, without it.
- The person sees agent work live: timeline edits, and jobs with progress.

### Places

`Sources/EditorApp/Places`. The film is planned, brought in, cut, colored and sent
out, and each of those has a place in the one window: Plan, Footage, Edit, Color and Share.

- A place is a type behind `Place`: its view, its buttons for the top row, its heading and tabs, whether
  the film is in sight there, which keys count (`takes`), whether it can be left now (`mayLeave`),
  and `willShow`, `didHide`, `update` and `resized`. `Shell.swift` holds
  the rest: the rail, the top row and `go(to:tab:)`. To add one, write the type, name it in
  `PlaceName` and list it in `places`.
- **Going somewhere changes only the view.** Project, version, undo, playhead, selection
  and marked range belong to the window, so all of it is there in the next place. The film stops only
  when the new place has no picture. Undoing something made in another place says where, with a button to it.
- There is one picture with one transport (`Stage`). Edit, Color and Share › Export take turns having
  it, so going between them starts no second player. Color and Export show it bare: the frame around a selected clip, with its
  handles, belongs to Edit, and in Color to the tools that need it.
- Color and Share › Export are one frame: the picture takes the width, and the pane at the right (420 at first) has the inspector's look.
- **A post that cannot be kept holds its place.** With a draft that cannot be saved, the rail, the keys and `ui.place` stay
  in Share with the error in sight, and closing or quitting asks first. Closing the window quits the app, as there is one window.
- **The name and the versions share the top row.** The name keeps at least 120 points and is cut in its middle; versions
  without room are in the "…" menu, and the current one always has its tab.
- **The picture pane is as wide as the film needs.** In Edit a tall film gets its own width and 96 points
  at each side, and the panes beside it get the rest, up to 420 each. The picture pane is the last to give way:
  under 1080 the left pane starts hidden. Under 1000 only one side opens at a time, always beside the picture.
  The inspector stays beside the picture during crop and mask edits, so its fields and the handles work together.
- What is in the panes never decides the size of the window: their constraints are weaker than
  the 500 that holds a window at its size. A tool never makes the window larger than the part of its screen that can be seen.
- `WindowMemory` writes `window.json` in the settings folder: frame, place, tab in each, the sizes of
  panes once they were dragged (library, inspector, timeline, and those of Color and Export), panes hidden by hand, and the last export's folder and preset.
  It is how the window was left, whoever left it so: `ui.place` and `ui.panel` change it as a click does. It is not a setting and
  not in user defaults, so a run with its own `BOMBILLA_HOME` never moves the installed app's window.
- The agent item in the rail shows what really goes on: `MCPHandler` tells who calls and when a call
  is done. It turns while a call takes over a second or changed the project just now, and is red when agents cannot connect.
- Each place says which kinds of keys count in it (`Keys`: window, play, pick, cut), and `keyCounts` asks it for a tool's
  name. A tool nobody sorted counts as a cut, so Delete, ⌘B, nudging and I/O do nothing in Share, where Space still plays. Undo works everywhere.
- Leaving Edit in the middle of a drag puts back what is held (`TimelineView.putBack`, `cancelDrag` for the controls), so letting go never changes a film nobody sees.
- `ui.selfTest` goes through every place and back and checks that playhead and selection stayed.

### Starting and finding work

Welcome has no selected place. Without a project, Plan and Edit start a
film through the same save panel as the Welcome buttons. Color waits for a
project. Footage can browse sources and Share has the same posts and accounts,
with Export available once a film is open. The export form and draft use
only media in the active cut and require a positive duration. A finished file
keeps a digest of the cut captured when the export starts. Share compares it
with the current cut, so undo can make an export current again. EditorCore
hashes the project as sorted JSON with the system CryptoKit SHA-256, leaving
out unused media, other versions and notes. A marker counts when a layer
uses it for timing. This compares saved project inputs, without reading
external files again.

Recent covers read the last saved
snapshot and the first available picture on a visible video track. This takes
no project lock, runs no code from the project and skips footage with a cover
on it. Check the journal before the snapshot, since compaction writes the
snapshot before emptying the journal. A missing, unreadable or nonempty
journal means a placeholder. A cover may have been added since the snapshot.
Opening the film still uses normal journal recovery. Files dropped
on the window go through project creation and the same import and placement
as a drop on the picture, after the new project's id reaches the window.

Only the save panel can replace a project. After confirmation, check for a
real project directory and its snapshot before creating a missing lock file.
Take the package's exclusive lock and prepare a new film on the same volume.
Move the old package to the Trash only once the new one is complete. If
putting the new film in place fails, move the original back. The
`project.create` tool still refuses an existing path.

The command palette (⌘K) walks the menus and their tool entries, adds the
remaining bindings from the active keymap, then the places' tabs, clips,
markers and recent projects. It checks menu actions through the editor's
responder chain before the search field takes focus. After the palette
closes, the chosen menu action goes through that chain again. Commands
with only a key run their binding. The palette has no remote dispatch tool. It
omits test tools, post tools and keys that would dispatch other keys. The Post menu
item still only opens the page. While the palette is up, it covers the
window, so a post behind it cannot count as read. The palette and full-screen
picture pass only Quit, Hide, Hide Others and Minimize to the app menus.
The palette sends text editing shortcuts to its search field.

### Plan and comments

- A card (`PlanCard`) says what happens, the shot, the camera, a target length,
  the feel, notes and whether the film needs it. A filming tick is independent
  of attached footage. A reference is a path to a picture, never a take.
  The system type of the extension is checked when preparing the command,
  so replay never needs the file or a type lookup. The first usable take
  picture wins, followed by the reference and then the shot symbol.
  `Project.comparePlan` numbers accepted shots and derives footage and cut
  status. Only unticked shots without footage are left to film. The film target is
  optional. The board hatches the three seconds allowed for each open card,
  included only in the estimate, and omits suggestions until accepted.
- The board draws visible shots on a single canvas. It reads the first frame
  of a marked take off the main thread and uses the timeline's `Glide` on
  both axes while dragging. Only a drop changes the project, via `plan.move`.
  The camera groups on the filming list do not change story order.
- `plan.addShots` puts the filmed shots into the cut: the first accepted take of
  each card with no clip there, in plan order, at the end of the main track. The
  command only knows the project. Which files are on this Mac is asked first by
  `ShotsToCut`, for the tool `plan.addToCut` and the button alike, and holds no
  edit up while a disk answers. What was looked at is each card's take with its
  range, and the file by path and fingerprint: an id stays when the file behind it
  is replaced, and when that is undone. The session compares that with its project
  in the step that writes, so nothing comes in between and the journal holds only
  the command. If it differs there is another look, three at most. Other changes,
  such as new words on a card, are no reason for one, and a lock or an agent with
  an old picture is told at once.
- Shots without a file, a picture or a whole frame are left out and named. A frame
  is measured before rounding (`Project.hasFrame`), for the command, the menu and
  the buttons. A missing first take leaves its card out: another take would be a
  choice nobody made, so the shot's menu names the one it offers.
- What a person does belongs to the project they see. The session is taken with the
  gesture, before a file panel opens or a task starts. An edit that waits for its
  turn holds on to it, and `EditContext.session` does the same for a tool: with
  another project open by then, neither changes anything. A copy of a project has
  the same ids in it, so an id never proves that it is the same project.
- Files dropped between shots, or on an empty plan, make a shot each, in one undo
  step. The gap is remembered by the shots around it, as reading a file takes a
  moment and the plan may change meanwhile. `ShotDrops` reads several drops side by
  side and lets them in one by one in the order they were made, per project. Only
  drops wait for each other there, never a paste or an undo. While the mouse holds
  the files only their types are known, so a shot is promised only for what
  `Incoming` takes by its name. Find footage
  with a card open imports only what is checked, and attaches it: two steps, so
  undoing the attachment keeps the import.
- Find footage carries the shot id for the open session. Add at playhead
  uses the take’s own source range and the current placement mode. The clip
  and its explicit link to the shot are applied in one command batch.
- Footage is attached as a *take*: part of a media file. A clip that shows
  mostly a take belongs to its card by itself, so splits, trims, copies and
  other versions need no bookkeeping. A clip attached by hand names its card,
  which wins, for footage used in two places. Removing a take clears this
  link across versions for clips of that file no remaining take covers.
- The plan belongs to the project and every version is held against it.
- What an agent proposes is stored as a suggestion with its reason (a take on a
  card, or a whole card) and counts for nothing until `plan.accept`.
- `PlanStrip` draws the cards at the timeline's own scale, each where it would
  be at the target lengths, with a line to where its clips are. That makes
  drift a slanted line. The cards out of order are those outside the longest
  run that is in order, so one moved shot marks one card, not all after it.
- A comment stores the media file and file time shown where it was put, and its
  place is found again from the clips (`Project.place(of:)`). When that moment
  is cut out, it stays listed as cut out. Cut comments belong to a version.
  A card holds its own discussion shared by every version, with no timeline pin.
- `by` on cards, takes and comments is filled in by the session from the
  connection that made the edit (`SignedCommand`), never by the caller.
- Writing the plan or a comment builds no new composition and exports nothing
  again: neither is part of a segment's fingerprint.

### Composition length

An AVComposition ends with its last real media, so a timeline whose end is
still pictures, HyperFrames layers or nothing would stop the player and
refuse seeks early. A one-second black video made once into the cache
(`Filler`) is stretched over the whole timeline on its own track; the
compositor never draws it. A film with sound alone or every picture track
hidden gets the same track even when the sound fills the timeline. The
compositor draws black at the film's frame rate, as it does in a gap.
A seek made while an edit's rebuild is pending
is kept and clamped to the new length, not the old one.

### Shuttling and pausing

The composed item played natively backward at ½, 1, 2, 4 and 8× on macOS 27.
Both directions use the player clock. Only 1× and 2× forward have sound.
The two edges of a loop are watched, each in its own direction. The full-screen
picture uses another layer of the same player on the editor display. The
timeline pages in either direction, leaving a manual scroll alone until
the playhead catches up or playback starts over (`timeline.followPlayhead`).
A person's paused step or jump reveals its own destination once when it
lands, with 40 points to spare, even when a rebuild lands it or shortens
the film. With no further cut, the jump reveals the current playhead.
A cancelled or replaced move and an agent's navigation leave the view
where the person put it.
Zoom keeps the head still if visible, otherwise the middle of the visible time
range. Pinch and vertical ⌘-scroll hold the time under the pointer.

Playback draws ahead. After a loop the notice for a late frame 21 arrived
while the clock still read 20. Dropping that notice left 20 showing on 21
at 27 of 32 pauses with the numbered overlay. The player keeps the last 32
late times for the playing composition and checks the paused frame against
them before using the usual bounded redraw. All 32 pauses showed 21.

In reverse the displayed timestamp can instead be the upper boundary of
the frame. On a loop from frame 10 to 22 at −2× the picture was one frame
ahead in 23 of 32 pauses. Recomputing the picture at the paused clock
showed the correct frame in all 32 pauses each at −1× and −2×.

### Scrubbing

The player takes seeks, frame steps and jumps to cuts in the order they
arrive, before waiting for an edit to rebuild. Steps and jumps to cuts
count from the preceding target, even if the decoder has yet to show it.
A seek to a time can go ahead as soon as it is ready. It replaces all
earlier targets, but an earlier step still pauses playback. The callers
return when the latest target lands. A cancelled
scrub leaves the queue immediately. A project change drops its old requests.

When the player reopens its files, the old item is gone before the new
one exists. Keep the frame rate and the latest requested time through
that gap. The replacement item lands the seek using its own duration.

Seeks are exact (zero tolerance) and one runs at a time: a seek asked for
while another decodes does not cancel it; the running one goes on to the
newest time once it lands (chase), and a long step through an open-GOP
lead-in gives way as soon as a newer time is asked for. Cancelling instead
left the picture frozen until the mouse stopped. While the ruler is dragged
the side panels do not follow the clip under the playhead; they follow
where the drag ends, and a hidden tab rebuilds only when it is shown
(rebuilding the Clip and Effects panels took about 50 ms, once per clip
crossed). Measured with `ui.perfTest` on 500 cuts of 4K 60 HEVC zoomed out
so each event crosses cuts: 120 events in 2.6 s, every seek landed, about
49 new pictures from the compositor (the decoder's limit); before, 7 s and
41 seeks, the main thread blocked about 50 ms per event.

## Export

- The timeline is cut into segments of `export.segmentSeconds` (default 2 s)
  on frame boundaries. Each segment is rendered by the same compositor as the
  player and encoded on its own, so it starts with a keyframe.
- A segment is stored in `~/Library/Caches/Bombilla/export/<project>/`
  under a SHA-256 of everything that affects its frames: the engine version,
  the output format, and for each visual track the clips seen in the
  segment (all their fields, the file's fingerprint, their looks and covers, and the
  code of their effect plug-ins). A segment already there is not rendered
  again, so an interrupted export continues where it stopped and after
  an edit only the segments whose frames changed are rendered. New
  segments are written under a temporary name and renamed when complete.
  If the video writer fails, export removes the unfinished segment and reports
  the cause without retrying because the error may persist, as with a full disk.
- Reading starts through `safeStart` and frames
  before the segment are dropped.
- The sound is rendered in one pass with the player's audio mix (gains,
  fades), as AAC or 24-bit PCM, once the sound of every clip at another speed is
  made (Audio, "Speed").
- Segments and sound are joined into the output without re-encoding. The
  output is written under a temporary name and moved into place when
  finished, so a failed export leaves no half file; a replaced file goes to
  the Trash.
- `export.parallelSegments` (default 2) segments render at once; the hardware
  encoder is the limit (measured).
- Stalls: AVFoundation can wait forever for a frame it cannot decode from
  where reading started (open-GOP video in a strongly slowed clip). A
  segment whose reader takes longer than `export.stallSeconds` (default 20)
  for one frame is read again from 4 s earlier, then from the start of the
  timeline; after that the export fails with a message. Every call into a
  segment's reader runs on one serial queue of its own, because
  `cancelReading` must not run while `copyNextSampleBuffer` does
  (AVAssetReader.h; a watchdog that cancelled from its own thread crashed
  inside the read). The watchdog only gives the slow read up: the segment
  moves on to its retry, and the queue cancels the reader once that read
  returns. A read that never returns keeps its queue's thread and reader
  parked for the life of the process, one per such stall. Time spent waiting
  for the encoder does not count as a stall.
- Encoders: HEVC Main 10 or H.264 High through VideoToolbox, ProRes 422 HQ or
  4444. Color tags are written for Rec.709 or BT.2020 HLG.
- The composition renders every output frame (`containsTweening`), so a
  60 fps export of 30 fps footage has 60 distinct frame times, and fades and
  keyframes move every frame.
- Presets are data in the user settings; shipped: reel, story, lesson,
  youtube, master. Size, frame rate or dynamic range left out of a preset
  mean the project's own.
- Measured with test footage (14 s, 1080p 30):
  lesson preset 2.8 s (5x real time), reel preset (1440x2560 60 fps HLG)
  8.7 s (1.6x), re-export with nothing changed 0.12 s. Exported frame against
  the editor's own frame: mean difference 1.3 of 255, the encoding loss.

## Footage

`footage.list` lists clips, sounds and pictures under a card or folder in
recording order. Six tasks share the three file readers. `footage.import`
adds the chosen ones where they are and makes a preview of each.

- **A preview is the same clip, smaller.** It has the frame times, sound,
  color tags, bit depth and stored rotation of its original, so a cut, a
  crop, a tracked face or a grade made on it is right for the original. Tests
  compare both for all four rotations with uneven frame times.
- It is HEVC, `footage.previewSize` on the longest side (1280), with a
  keyframe twice a second and no frame that needs a later one, so it scrubs
  well. A file that is small already, or has transparency, is copied instead.
- It is found by the original's name, size and date. The project never names
  it, so previews can be deleted and made again. They are in the package, so a
  project copied to a laptop can be edited there.
- `Project.here` puts the file to read on this Mac into a copy of the project:
  the original, else the preview. Playing, looking, analysing and exporting go
  through it; commands store only the original's path.
- **Taking a card out.** macOS asks running programs before it ejects a disk
  (DiskArbitration). The app counts the disk as gone, even through links,
  stops listing it and plays from previews. Before agreeing to unmount,
  it checks that its file descriptors on the disk have closed. Missing
  thumbnails and waveforms are requested again on the switch to previews
  and when the originals return. If another app keeps the disk, an interrupted
  listing starts again too. Each eject has its own ID so a
  previous attempt cannot bring them back early. A lost file without a
  preview is named, and the rest of the film still plays.
- `footage.copy` copies the originals that any version of the film or a card
  of its plan uses, whole, reads each copy back and compares SHA-256, and only
  then points the project at it. It checks the free space first.
- Measured on an M-series Mac mini: 40 s of 4K 60 fps 10-bit HEVC at 100 Mbit/s became previews
  in 3.6 s (11 times real time), 513 MB to 26 MB.

### Exporting on another Mac

`export.start` with `on` exports on a Mac that has the originals. ssh carries
it: one run of `bombilla remote` there per request, JSON lines on standard
input and output, and rsync for files. Nothing listens on the network, and no
password is ever asked for or stored.

1. Originals are found there by path, else by name and size in the Mac's
   `footage` folders. A file only this Mac has, such as music, is sent.
2. Everything made by code is rendered here and sent as video, so nothing has
   to be installed there and no code of the project runs there.
3. The project, the sender's settings (without its token) and effects go to a
   folder of their own in that Mac's cache; the export runs with that folder as
   its settings and cache. Segments stay there, so a second export after an
   edit renders and sends only what changed.
4. The finished file comes back and is moved into place.

Splitting one export over several Macs is left out on purpose: on a 20 s clip,
copying took as long as rendering. `scripts/e2e_two_macs.py` runs the whole
path, with `--sshd` through a real ssh server on this computer, and compares the
frames with a local export.

## Performance targets

Measured and kept as automated tests. The numbers are
first targets and are tightened after the first measurements. Tests with a
wall-clock limit are named `timed...` and `scripts/swift.sh test` runs them
after the others, one at a time: in parallel with the GPU suites a 4K frame
timed many times longer than alone.

| Area | Target |
|---|---|
| Playback, 4K 60 fps, 500 cuts, one look, one overlay | 60 fps, no dropped frames in 60 s (measured: 0 dropped in 20 s, 4K 60, 500 cuts, no look yet) |
| Audio to video offset after cuts and speed change | under one frame |
| Applying one command on a 2,000-clip project | under 16 ms |
| Applying a 500-command batch | under 250 ms |
| Opening a 2,000-clip project | under 1 s |
| Memory while idle with a project open | under 400 MB (measured: 108 MB idle, 123 MB playing 4K) |
| Disk written on import | none beyond small analysis caches; with previews, about 40 MB a minute |
| Export of 2K 60 fps HEVC | faster than real time |

## Build and distribution

- Swift 6 with strict concurrency. Swift Package Manager only: the app
  builds with the Command Line Tools and needs no Xcode.
  `scripts/build-app.sh` assembles and signs `build/Bombilla.app`. Metal shaders are compiled from source at run time, which
  is also how effect plug-ins load them.
- `scripts/swift.sh` wraps `swift build` and `swift test` and adds the Swift
  Testing paths that the Command Line Tools need.
- CI runs `ui.selfTest` in parts, each in a job with an app of its own, because
  one run of all of it came close to its limit of 900 s. `SelfTestPart` is the
  only list of them. Each part makes its own film, so none needs what another
  left behind, and without a part the tool runs them one after the other. The
  job `install` is green only when every part on that list ran once and passed
  and no self-test function is left without a caller (`scripts/check-parts.py`).
  Every check has the second it ended (`at`) in `selftest.json`: when one part
  grows much longer, move a section to the other.
- Apple Silicon, macOS 26 or later.
- Not sandboxed, hardened runtime, signed for local use. The app needs to
  read media anywhere the person keeps it and to start the HyperFrames
  renderer.
- No third-party code. The MCP protocol layer is small and implemented
  here.
- HyperFrames runs as an external command, found and configured through user
  settings. The editor works without it.
- Machine-specific values (paths, tokens) live in user
  settings outside the repository.

## Still pictures

A picture in the media pool (kind `image`) is an endless source: its clips
last as long as they are placed. The composition builder decodes it once,
upright and at most 4096 px on its longest side, into a BGRA buffer with
straight alpha, and the instruction hands that buffer to the compositor in
place of a track frame; the clip's track carries empty time there. Looks,
effects, keyframes and transforms apply as to video.

## Accent color

The person's accent for motion graphics is project data (`project.setAccent`).
When `hyperframes.pickerPage` names the hyperframes skill's
`colour_picker.html`, the Accent tab shows that page itself in a web view,
read from the skill each time it loads (and again when the file changes), so
the editor always shows the skill's current picker. The editor gives the page
what the skill's script gives it (`/*__CONFIG__*/null`): up to six frames of
its own render as sRGB JPEG, served from memory under `bombilla-picker://`, the
saved pick in the skill's format and this session's saves. A script added
before the page's own clears its local storage (the project's accent wins)
and sends its `fetch("/save")` to the editor, which runs `project.setAccent`
and compares the page's CSS with `Accent.css`; a difference means the
picker's math changed and `Accent` must follow (`ui.selfTest` checks it).
With the setting empty the built-in panel below is shown instead. The
built-in panel picks on the video's own frame: solid, a two-stop
gradient, or three colors for cinematic scenes. Its derived values (ink by
WCAG contrast on every stop, `--acc-hi` as the first stop mixed toward white
unless the person picks it by hand) follow the hyperframes skill's picker
exactly (tested against its JavaScript). The panel's preview is a web view
with flat graphics on 1080 × 1920 stages (a lower third, and as examples a counter and
a highlighted word) over the film's own frame, as the render draws them.

**Use in film** sets the accent and, in the same command (`recolor`), gives it to every
layer that uses it: each color control named `accent`, and each that holds a
color of the accent saved before (`AccentLayers.swift`). White, black and gray
in an accent follow by name only, since half the titles wear them anyway. The panel
counts the layers that would really change, and its tooltip names them. An agent's
`project.setAccent` recolors only when it asks. Without a saved accent the panel starts from the
color most of those controls hold.

