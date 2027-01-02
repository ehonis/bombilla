# Driving Bombilla through MCP

Guide for agents that edit video with Bombilla. Everything the editor
can do is a tool; there is no step that needs the UI.

## Connect

`bombilla` is the command-line tool, inside the app at
`/Applications/Bombilla.app/Contents/Helpers/bombilla`. `bombilla info` prints
the address, the settings file and the exact commands for this Mac;
`bombilla tools` lists every tool.

Only one process can have a project open. When the person has the app open,
work through the app, so you both edit the same project and they see your
edits as you make them:

```bash
claude mcp add bombilla -- /Applications/Bombilla.app/Contents/Helpers/bombilla mcp
```

`bombilla mcp` passes your calls on to the running app, and opens the app when
it is closed (`--no-launch` does not). From another machine the same command
runs over ssh:

```bash
claude mcp add bombilla -- ssh <mac> /Applications/Bombilla.app/Contents/Helpers/bombilla mcp
```

The app itself only listens on its own Mac (`127.0.0.1`), with a bearer token
that is in the settings file and that no tool ever returns.

Without the app, the same editor runs with no window: `bombilla stdio`.

## Editing next to a person

- **"This", "here".** `ui_state` says what the person is looking at: the clips
  they selected, the clip under the playhead, the playhead, the part of the
  timeline in view and a range they marked. "Make this longer" is the selected
  clip, or with none selected the one under the playhead. `place` and `tab` say which
  part of the window is in front.
- **The window has five places**: Plan, Footage, Edit, Color and Share. `ui_place` with
  `place`, and `tab` for a part of it, goes there: `{"place": "color", "tab": "Accent"}`,
  `{"place": "share", "tab": "Export"}`. Its answer, like that of every `ui_*` tool, says what
  is on screen afterwards, so read it: a place can refuse to be left while a post there cannot be saved, and the window gets
  no larger than its screen. Before a project is open, Footage can browse
  sources and Share offers Post, Queue, Sent and Accounts. Open or
  create a project before asking for Color. When Bombilla is active and
  the editor window has the keyboard, wait for the person to finish typing
  or close the command palette before switching to Footage. Export needs
  an open project with a clip. The playhead and the selection stay. The person is
  working in that window, so go somewhere when they asked to see it or when what you made is
  there; tools work the same whatever is in front. `ui_window` opens the history, the project's
  settings and the app's own windows. `ui_screenshot` shows you what they see.
- **Say what you do.** Call `edit_begin` with a few words when you start on a
  request. The clips you change are marked on their timeline under that title,
  the Edit menu shows `Undo <agent>: <title>`, and one undo (⌘Z) takes back
  everything you did since.
- **Menus and shortcuts.** Changing bindings with `keymap_set` or
  `keymap_reset` updates the app's menus and tooltips at once. A key a menu
  item had goes to your binding; ⌘Q, ⌘H, ⌘, and ⌘Z, X, C, V, A are refused, and so
  is a key that does not exist (the error says how to write one). A key can run any
  tool but `keymap_set`, `keymap_reset` and those that post. A key with a
  `batch_apply` does what that batch does from you: its commands take titles along only
  where they say `follow: true`, each by itself, whatever the person's switch says. `ui_menus`
  lists every menu item's title, key, and whether it is on and checked.
  `settings_set` refuses a value that cannot work, also inside an object, and says
  which can. Values you leave as they are never stand in the way.
- **They edit too.** When someone changed the project after you last looked,
  your next edit is refused with `stale_revision` and nothing happens. Any
  reading tool counts as looking, and lists what the others did under
  `changedByOthers`. Read what your edit depends on again and retry.

## Start every session with `agent_onboard`

One call returns the rules, a map of all tools, the open project in brief,
its notes index, the `spec` and `progress` notes in full, and the commands
applied since the newest note was written. Read that instead of walking the
whole timeline or watching the video. `agent_guide` returns this guide, or
one section of it.

## Notes: your memory between sessions

Each project keeps markdown notes (`notes_*` tools), inside the project.

- **spec**: what the edit must become: goal, format, style, the person's
  rules for it. Read it first and keep it current.
- **progress**: what is done, what is next, open questions. Rewrite it
  before you stop, so the next session starts from it.
- Anything else: decisions, notes on a clip or a stretch of time (pass
  `clips`, `from`, `to`), things to check.
- `notes_list` shows every note in one line; read only what you need, one
  section at a time with `section`. `notes_write` with mode `section`
  changes one part without rewriting the rest.
- Each note records the project revision it was written at. If the project
  moved on, `agent_onboard` lists the commands since; `history_list` with
  `since` gives the details.

## Basics

- **Names.** Tools are named `domain_verb`: `project_create`, `clip_add`,
  `timeline_split`.
- **Time** is seconds on the timeline, snapped to the project's frame grid.
  Source times (`sourceStart`, `sourceDuration`) are seconds in the media file.
- **Ids.** Every object has an id. Tools take ids, never a selection. You may
  choose ids yourself (`id` on `clip_add`, `track_add`, `marker_add`), which
  lets one batch refer to things it creates.
- **Revisions.** Every change returns the new `revision` and the commands as
  applied, with times snapped and new ids filled in. `ifRevision` makes a
  change apply only to exactly that revision.
- **Dry run.** Pass `dryRun: true` to check a change and see how it would be
  applied, without making it.
- **Undo.** Every change is undoable: `history_undo`, `history_redo`,
  `history_revertTo`. `history_list` shows what changed and when.
- **While you edit**, a sky playhead shows the person where each change lands.
  It disappears after ten seconds of quiet. Clicking the label or an edge
  arrow reveals the change in Edit. Reading alone shows no playhead.
- **Nothing to save.** Every confirmed change is already on disk. A crash or a
  kill loses nothing; `project_open` recovers.
- **Errors** come back as tool errors with a code (`not_found`, `invalid`,
  `conflict`, `locked`, `stale_revision`, `io`) and a message that says what
  to change.

## A typical start

1. `project_create` with `path` and a `preset` (`reel`, `youtube`, `lesson`;
   `settings_get` lists them), or `project_open`.
2. `media_import` with file paths. Files are referenced, never copied.
3. `clip_add` on the main track (its id is in `project_get`).
4. Cut with `timeline_split`, `timeline_deleteToEdge`, `timeline_deleteRange`.
   Make a clip longer or shorter with `clip_trim`: mode `ripple` moves the rest
   along, `roll` moves a cut. Change the order with `clip_reorder`.
5. Read back with `timeline_get` or `clip_list`.

## Looking at the result

- `frame_capture` returns the rendered frame at a time as an image, drawn
  exactly as playback and export draw it. `frame_sheet` returns a grid of
  frames over a range. Use them to check every visual change.
- `frame_captureSource` shows a media file before any editing.
- `player_seek`, `player_play`, `player_jump` move the playhead the person sees.
- `player_shuttle` takes `action` of `forward`, `reverse`, `stop`, `slowForward` or
  `slowReverse`. Repeat a direction for 2×, 4× and 8×. Slow is half speed.
  `player_state.rate` is signed and zero when paused. `player_toggle` resumes at 1×.
- `ui_fullPicture` fills the editor display with the film in Edit, Color or
  Share › Export. `ui_followPlayhead` sets whether the timeline pages during
  playback. Both take `on` or toggle when omitted.

## Footage from a card or another Mac

- `media_mark` with `id`, `from` and `to` in file seconds sets the range
  shown under a video or sound in both browsers. Give just `id` to clear it.
  `media_get` returns `marks` as `start` and `duration`. The library uses
  that range for drops, Return in the grid and attaching a file to a plan card.
  While finding footage for a shot, Return and double-click in Footage
  attach the selection to that shot. In Edit they add it to the cut.
  What goes to the main track takes the person's playhead to its end, as a
  paste does, so the next one follows it. Your own `clip_add` leaves it alone.
  For `clip_add` pass those values as `sourceStart` and `sourceDuration`.
  Existing clips keep their own ranges.

- `footage_cards` lists what is connected; `footage_list` with `path` lists
  every clip on it with recording time, size and available format details
  (`bitDepth`, `transfer` and `hdr` for HDR). An unreadable folder returns an error.
  `ui_footage` shows the same list with pictures in Footage, for the
  person to choose from. With `media` it selects files of the project there,
  and with `play` it plays the first one large, to show the person a take. While
  the person types, has the palette open or imports files there, it is refused,
  and nothing changes.
  The person opens this viewer with Space, or L on a card. J K L, the arrows
  and I and O work in it, and it leaves the film's playhead alone.
- `footage_import` with `paths` adds them and makes small previews, as a job.
  Then the card can be taken out: editing goes on with the previews.
  `footage_status` says for every file whether the original is here.
- `footage_copy` copies only what the film uses to a folder and compares every
  copy. Show its `dryRun` first. `footage_find` finds files that moved.
- An export needs the originals. It says which are missing; `draft: true` uses
  the previews instead, for a look and never for the final file.
- Originals on another Mac: `mac_set` with a name and how ssh reaches it, then
  `on` in `footage_list`, `footage_import` and `export_start`. The originals
  stay there and only previews travel. Bombilla must be installed on both.

## Sound, cuts and transcripts

- `audio_findSilence` lists the pauses the cut rules would remove;
  `audio_applySilenceCuts` removes them in one undoable step and sets the
  join fades. Rules come from `settings_get` (`cutRules.silence`) and can be
  overridden per call with `rules`.
- `audio_normalize` brings the voice track to the loudness target, never past
  the peak ceiling. `audio_loudness` measures a file or the timeline.
- `transcript_import` loads a JSON transcript (words with start and end).
- `transcript_get` returns words at their current timeline times, so after
  cuts and speed changes the times are still right. `transcript_find` finds
  a phrase.
- Sound effects are their own clips on an audio track (`track_add` kind
  `audio`, then `clip_add` with the sound file): they never change the voice.
  `clip_setAudio` sets gain and fades.
- `clip_detachAudio` puts clips' sound on an audio track and mutes the
  pictures, so sound and picture can be cut apart (J and L cuts).
- `audio_record` records a voice-over from the microphone onto a Voice
  track where recording starts (the person talks; you start and stop it only
  when they ask).

## Color and light

- A look holds the Adjust, White Balance, HSL, Style, Film (grain, glow) and
  Curves values, and may have a LUT. Create it with
  `look_create`, use it with `look_assign` on the camera clips or the main
  track, never on graphics. `look_update` changes every clip that uses it.
  `look_reset` with its `id` clears the grade in one undo step, including picked
  colors, curves and the LUT. Give `tab` (Adjust, White, HSL, Style, Film or
  Curves) to clear just that group. Camera input and assignments stay as they are.
- When one clip of a shared look is to change alone, `look_duplicate` with its `clips`
  first, then update the copy. `ui_copyGrade` and `ui_pasteGrade` are the person's
  Copy Grade and Paste Grade (⌥⌘C, ⌥⌘V): the clips share the look from then on.
  On a locked track `look_assign` and `look_duplicate` are refused (`locked`), for all the
  clips or none, and so is `look_remove` of a look that is worn there. Changing the values of
  such a look (`look_update`, `look_reset`, a picked color, a LUT) still works, and shows on the locked clips too.
- To match a reference (a film still, another clip): `color_compare` gives the
  frame's and the reference's statistics and their difference; change the
  look, check again, repeat. `frame_capture` shows the result.
- `color_sample` reads a color (for example skin) from the camera picture;
  `look_addPickedColor` then changes only that color.
- `look_update` with `curves` draws tone curves: `{"all": [[0, 0.05], [0.5, 0.5],
  [1, 0.95]]}`. `look_setLUT` gives a look a `.cube` file; `lutAmount` sets how
  much of it shows. Order: sliders, LUT, curves, glow, fade, grain, vignette.
- Flat, gray-looking footage is log. Say so once per file with
  `media_setInput` before grading: `lut` with the camera maker's own `.cube`
  is exact; `dlogm` (DJI D-Log M) is close, not exact.
- `look_saveProfile` keeps a finished look for later projects;
  `look_loadProfile` brings it back. `look_listProfiles` also lists the looks
  that come with the app (`Last light`, `Golden hour`, `Cold morning`, `Night drive`, `Faded print`,
  `Silver`). The person sees them as pictures of the frame under the playhead,
  so a look you save shows up there too: give it a name that says how it feels.

## Effects and zoom

- `effect_catalog` lists what is installed and each effect's parameters.
  `effect_add` puts one on clips: `in` effects at the clip start, `out` at
  its end, filters for the whole clip. `effect_set` changes it.
- Zoom and moves are keyframes: `clip_setKeyframes` with property `scale`
  (or `x`, `y`, `rotation`, `opacity`) and a list of `{time, value, easing}`
  in timeline seconds. They stay on the same picture if the clip is trimmed,
  split or sped up later.
  The list replaces the property's keyframes; `merge: true` adds to them, or
  changes the one already on that frame.
- Check with `frame_sheet` over the clip, or `frame_capture` at a moment.
- `clip_freezeFrame` holds the frame at a time for a while (one source
  frame stretched: same look, matte and color, silent).
- Pictures (PNG, JPEG, HEIC) import like video (`media_import`) and go on
  any picture track; give `sourceDuration` for their length.

## Titles, graphics and sounds made by code

Anything you can make with code can go on the timeline and stay editable. Never
hand over a finished video of a graphic alone: put its source in a layer, so
the person can change it later without you.

- `layer_create` with `engine`:
  - `text` and `shape`: drawn by the editor. Set `values` (`text`, `font`,
    `size`, `color`, ...). Start here for plain titles and boxes.
  - `html`: a web page with transparency. Its clock moves frame by frame: CSS
    and web animations, `requestAnimationFrame`, timers and GSAP timelines in
    `window.__timelines` work, or define `window.render(seconds, layer)`. It has no
    network: pass libraries, fonts and pictures in `files`
    (`{"gsap.js": {"copy": "/path/gsap.min.js"}}`).
  - `script`: any program. `{out}` in `command` is where it writes; `output` says
    what: `frames` (one picture per frame), `video`, `still` or `audio`. With
    `{from}` and `{to}` in the command it is asked for short stretches, so a
    change shows sooner.
- **Declare controls** (`params`) for everything the person may want to change:
  headline, colors, numbers, when something happens. They get a field, slider
  or color well for each, and you both change them with `layer_setParams`
  without touching the code.
- With `start` it is placed on a free track. Look at it with `frame_capture`, or
  alone with `layer_snapshot`; `layer_list` says what is rendered, being
  rendered or failed, and why.
- `layer_read` returns the source, `layer_write` changes it. Read before you
  write: the person may have changed it in the app's code window.
- Something made with other software (After Effects, Blender, a generator): pass
  the result as `finished` with its source in `files` and the command that makes
  it. It is shown as it is until something in the layer changes.
- **A sound on a hit:** add a marker, `clip_setAnchor` the sound to it, and
  `layer_linkParam` the animation's time control to it. `marker_set` then moves
  both.
- `clip_setMask` shows part of a clip through a rectangle or ellipse.
- A layer in state `notAllowed` holds code that came with the project. Only the
  person can allow it, in the app or with `bombilla allow`. Ask; do not copy the
  code into a new layer to get around it.

## Covering faces

- `face_track` with a clip puts a solid box on the face seen most and follows it
  through the whole clip, also where it turns away and after it has left. Call
  it again for the next person, or with `everyone`. `face_find` lists who is
  there.
- A cover belongs to the footage: every clip of the file has it, cuts and speed
  changes leave it in place. `cover_show` leaves covers out on one clip.
- `cover_pin` corrects it at one moment; the frames around it follow.
  `cover_add` puts a box by hand where the tracker sees nothing. `cover_update`
  sets when it shows and its color, `cover_unpin` takes corrections back.
- Finish with `face_check`: the stretches where a face shows and is not covered.
  Export runs it too and puts a `warnings` entry in its report. Look at the
  frames yourself as well (`frame_capture`), the check can miss a face. Tell the
  person about every warning.

## Planning a film

- In the window, use `ui_place` with `place: "plan"` and `tab` set to `Board`,
  `On the day` or `Agent notes`. To open a particular card, use `ui_panel`
  with `panel: "Plan"` and the card's id in `card`.
- On the Plan board, `ui_addCard` presses Add shot and `ui_moveCard` moves
  the selected card left or right (`by` is -1 or 1). Both request an edit.
  To write a card directly and wait for the result use `plan_add` or `plan_move`.
- A project can start as a plan. `plan_add` makes a card: what happens, `shot`,
  `camera`, target `length`, `feel`, `notes`, `mustHave`. Send a whole plan with
  one `batch_apply`.
- To customize the empty board, use `settings_set` on `planTemplates` with an
  array like `[{"name":"Two beats","shots":["Opening","Ending"]}]`. The
  inspector's `planShotTypes` setting is an array of names. An empty array
  hides the corresponding menu.
- Set the whole film's target with `plan_target` (`length` in seconds, 0 clears).
  `plan_compare` returns `target`, `cutLength`, the sum of explicit lengths
  (`plannedLength`) and `estimatedLength` including 3 s per open card.
- `plan_update` sets `shotOnDay` independently of attached footage. Set
  `reference` to the full path of a picture for the board, or "" to clear it.
  A reference does not count as footage. `plan_move` changes story order only.
- In `plan_get` and `plan_compare`, `missing` lists shots with neither footage
  nor a filming tick. A tick without footage gives the shot the state `filmed`.
  Each accepted card has a one-based `number` shared by the board and phone.
  For moves, use the zero-based `index`, which includes suggestions.
  `plan_checklist` writes the phone list. Set `open` for shots still to film.
- `plan_attach` puts footage on a card: `clips` on the timeline, or part of a
  `media` file. Clips cut from attached footage belong to the card by
  themselves. To change just the range on an existing take, give `card`,
  `take` and `from` or `to` in file seconds. The cut stays as it was.
  `plan_detach` clears links to clips of that file across versions when
  no remaining take on the card covers them.
- `plan_addToCut` puts the filmed plan into the cut in one undo step: the first
  accepted take of every card without a clip there, in plan order, at the end
  of the main track, with its in and out. `cards` limits it. `added` names the
  take's file and the new clip. Cards whose file is missing, or whose footage has
  no picture or less than a frame, come back in `leftOut`. Ask with `dryRun` first.
  A `conflict` means that the takes kept changing while their files were looked
  for. Nothing was added, so call it again. In the window it is
  "Add 3 shots to the cut" at the top of Plan.
- When you are not sure, give `suggest` with your reason: it waits for the
  person's yes. For a good clip nobody planned, `plan_add` with `suggest`, then
  attach the clip to that card. `plan_match` finds candidates by words; look at
  the pictures (`frame_captureSource`) before you suggest one.
- After cutting, `plan_compare` tells how the cut differs: lengths, cards out of
  order, cards not in the cut, clips nobody planned. Drift can be right. Say
  so, or ask, rather than cutting back to the plan by yourself.

## Comments

The project in `agent_onboard` reports `openComments` on the cut and
`openCardComments` on plan cards. Read both with `comment_list`.

`comment_list` gives the open comments with where each is now. "Hold this
longer" from the person is a request: do it, answer with `comment_reply` what
you did, and `resolve` it. Ask your own questions the same way with
`comment_add`, on the moment they are about. To discuss a planned shot even
before filming, give `card` instead of `time`. These comments belong to the
card across cuts. Reply, resolve and remove them with the same tools.

## Versions, loops, stills and credits

- `version_add` makes version B of the whole edit and goes on in it; nothing is
  copied on disk. `version_compare` shows one moment of all versions side by
  side.
- `player_loop` repeats a stretch while the person watches.
- `export_still` saves a frame, whole or cut to 4:5, 3:4, 9:16 or 1:1.
  `ui_guide` shows over the player what the 3:4 profile grid keeps.
- Write down where every music track, sound and stock clip came from with
  `media_setCredit`; `media_credits` lists them and what is missing.

## HyperFrames

- `hf_create` makes a composition inside the project; write its
  `index.html` and `compositions/*.html` with `hf_writeFile`. The usual
  HyperFrames model applies: a root with `data-composition-id`, size, fps and
  duration; elements and sub-compositions with `data-start` and
  `data-duration`; each GSAP timeline registered in `window.__timelines`.
- `hf_check` lints it, `hf_snapshot` shows a frame. `hf_place` puts it on an
  overlay track; `hf_render` renders it as a job and the timeline picks the
  slices up.
- Fix one part at a time: put each scene in its own sub-composition. A
  change re-renders only the slices that show it (`hf_status`).
- Big binary assets (fonts, logos) can be copied into the folder on disk;
  `hf_get` shows where it is.

## Elements behind the person

- Turn the matte on for the footage: `media_setMatte` with `vision`, or
  `matte_import` a folder of masks made elsewhere (SAM 3, for example). Then `matte_generate`
  and wait for the job.
- Read `matte_status` before using it, and look at its worst frames with
  `matte_snapshot`. A matte that blinks, loses a hand or takes in the chair
  is not used: import better masks or keep elements away from that moment.
- Write the composition with an element `#back` (behind the person) and `#front`,
  plus the CSS `html.pass-back #front, html.pass-front #back { display: none; }`.
  `const EDGE = [[start, end]]` lights their outline in those windows. Place
  it on a track above the footage; `hf_render` renders both passes.
- The elements cast a light shadow on the wall, never on the person: tune it with
  `settings_set` under `matte.shadow` (`enabled`, `opacity`, `offsetX`,
  `offsetY`, `blur`, `color`, `from` = back, front or both). Clip effects
  work on depth compositions like on any clip.
- Fast hands blur. Vision mattes add back what moves fast next to the body
  (`matte.motionFill`, on by default); if a fingertip is still cut, raise
  `matte.motionReach`, lower `matte.motionThreshold`, or set
  `matte.cutWith` to `wide`.

## Accent color for motion graphics

- The person picks the accent in the app's Accent panel, on the
  video's own frame (color wells and an eyedropper; solid, gradient or three
  colors; the light variant mixed or picked by hand; a live preview with a
  lower third, a counter and a highlighted word;
  contrast shown). `project_setAccent`
  sets it when asked for a color; `accent_get` reads it.
- Name the color control of a layer `accent` when it is the film's accent.
  `project_setAccent` with `recolor: true` (the button *Use in film*) gives the
  new color to every control of that name, and to those that hold a color of the accent
  saved before, in one undo step. White, black and gray follow by name only.
- `accent_writeCSS` puts it into a composition as `accent.css`; link it from
  `index.html`. `accent_export` writes the skill's `accent_pick.json`.

## Export

- `export_listPresets` shows the formats (reel, story, lesson, youtube,
  master). `export_start` with `path` and `preset` runs as a job; any field
  can be overridden (size, frame rate, dynamic range, codec, bit rate).
- Follow it with `job_wait` or `export_status`. The finished report includes the original `projectId`,
  `projectRevision` and `renderDigest` of the cut when the job started. If it stops, run the same
  export again: finished segments are reused. After a small edit, exporting
  again renders only what changed. The export is kept under **Recent exports**, and a draft that holds it tells the
  person once the film was cut after it. To give a draft the new cut, export and prepare it again with its `id` and the new file.
- `export_verify` checks the file: frames, duration, codec, color tags,
  sound, and whether the duration matches the project.

## Posting a finished video

Staging and posting are two steps. Stage a post, show it, and stop there: the person
sends it, or tells you to. "Get this ready for YouTube" asks for the first step only. Never
say that something is posted before `post_get` does.

1. `account_list` says which accounts there are, whether they work, and in `agents` what you
   may do there. Only the person signs in and changes that: `ui_place` with `share` and
   `Accounts` shows them where.
2. Export with the `social` preset, one file for each shape the platforms need.
3. `post_prepare` with a `title`, a `caption` and one entry in `platforms` for each:
   `{"platform": "youtube", "file": "/path/film.mp4", "privacy": "private"}`. Each can have
   its own `caption`. It answers with `stops` (what has to change first) and `notes`.
   Only YouTube has a `privacy`: an Instagram post is public at once, and TikTok gets
   a draft that the person posts on the phone.
   To change the draft, call it again with its `id`. If the person changed it in the meantime you are told:
   read it with `post_get` and prepare it again.
   A Short and a long video go in one post as two entries for `youtube`, each with its `file` and
   if needed its own `title`. `publishAt` (`"2027-01-31T18:00:00Z"`) keeps a YouTube video
   private until then.
   For several videos, prepare each with `"queue": true` and show them together with
   `ui_post` and `"queue": true`: the person sends them with one click.
4. `ui_post` with the `id` shows it to the person, in Share. Put what they should know in `note`.
5. When the person says to post it, `post_send` with its `ids` and in `asked` what they said. It
   works where `agents` is `afterLook` or `whenAsked`, for the exact version they looked at
   under Share, to its end: after any change, show it again. Show each one with its own `id`; the list of
   the queue is not a look, only the sheet behind *Review and post…* is. Otherwise they send it themselves. `withoutLook` is for one
   case: they told you to stage and post in one go, and the account has `whenAsked`. A refusal says
   what to do. Do not look for a way around one. A draft that changed while the person was in it waits for them:
   ask them to choose *Keep as a new draft* or *Discard* under Share, then read it with `post_get`.
   Each time you change what the window shows or its size, their look starts over: show the post, then leave
   the window alone while they read.
6. `post_get` tells what became of each platform, with links; `post_list` is the
   history. `processing` means the platform has it.
   `waiting` means a TikTok draft is in the person's inbox, not posted yet. `unsure` means nobody knows whether
   it arrived: ask the person to look, and do not prepare it again before they have.

## Many edits at once

`batch_apply` takes a list of `{"name": "clip_add", "args": {...}}` and applies
them as one atomic step: one revision, one undo, and if any command fails,
nothing is applied. Use it for anything above a handful of edits; 2,000 clips
in one batch take about a quarter of a second.

## Editing rules worth knowing

- A track never has overlapping clips. `clip_add` and `clip_move` take a
  `mode` for what is in the way: `place` (the default) needs free space, `push`
  moves later clips only as far as needed and cuts nothing, `insert` moves all
  later clips by the whole length and splits a clip it lands in, `overwrite` cuts
  away what it covers and moves nothing. None of them touches another track
  unless you ask with `follow`. One thing does move: a clip that `clip_move` takes off the main track leaves
  no gap there, whatever the mode; pass `ripple` false to keep the rest in place.
- `clip_move` with `along` moves more clips by the same distance in one step, or
  to `starts` of their own. With `push` and no explicit `starts`, the nearest
  shift that fits the whole selection wins (earlier on a tie). Touching clips
  on the destination push as one. On Main, clips go side by side at a cut,
  at the latest the end of the last remaining clip. At either end or when no
  cut works for every track, the other tracks make room. They keep their
  distance to `id` if it lands on Main, otherwise to the first clip in the block.
  Read the prepared starts from the result. Give explicit starts for exact
  placement.
- `clip_paste` puts whole clips on the timeline, `[{"track", "clip"}]` as `ui_copy`
  returns them: with every property, a new id where one is taken, and `mode` as above. Use it to bring
  clips to another version (pass their `looks` as well), or back after they were
  deleted. A version that has a look of that id keeps its own, also when its
  values differ, so the clips may look different there. Values are held to the
  same limits as `clip_setSpeed`, `clip_setAudio`, `clip_setTransform` and the
  others, and the error names the clip and what to change. `clip_copyTo` and
  `clip_duplicate` copy clips that are still there.
- `ui_copy`, `ui_paste`, `ui_duplicate`, `ui_split` and `ui_deleteToEdge` do what the
  person's ⌘C, ⌘V, ⌘D, ⌘B and Q and W do, with their selection, playhead and switch. `ui_tool` gives the mouse
  the pointer or the blade. Without a `time`, `ui_paste` takes the playhead to the
  end of what it pasted, so calling it again puts the next one behind it; its
  `looksDiffer` names the looks this version has with other values. For the person, clips go
  around music; `note` then says where they went and what was in the way.
- `clip_slide` moves clips between their neighbors: the one before gets longer and
  the one after shorter, or the other way round, and nothing else moves. `clip_slip`
  keeps the place and shows another part of the file.
- `track_set` with `solo` silences every track that is not soloed, in playback and
  in exports; an export then says in its warnings what can be heard. Mute wins over
  solo.
- `ui_mark` sets the person's in and out marks (`ui_state` has them as
  `markedRange`), and `ui_nudge` does what their , and . do. The marks go when
  another version or project is opened; `ui_select` with no ids leaves them.
- What happens when the person drops a clip is their setting: `ui_landing`
  (`makeRoom` or `overwrite`) and `ui_snap`, saved as `timeline.landing` and
  `timeline.snapping`. It changes nothing about your own edits.
- Deleting on the main track closes the gap (ripple). Other tracks keep their
  timing unless told otherwise. `follow: true` on a command that moves shots
  (`clip_add`, `clip_move`, `clip_trim`, `clip_remove`, `clip_reorder`,
  `clip_setSpeed`, `timeline_deleteToEdge`, `timeline_deleteRange` and the others
  that list it) takes titles, sounds and markers along, each by what the moment of
  footage under its start moved. Music stays: a sound under more than one shot,
  or longer than its own. So do locked tracks, and what lay on a part that is
  gone. A shot's own sound that is cut to start before it or end after it goes
  with it, in step: when something is in its way, putting a shot somewhere is refused
  and names it, and any other edit goes ahead with the sound left where it was, which
  the answer says in `stayed`. A marker and the clips anchored to it go together or not at all.
  `follow` is true or false, never an object; the answer lists the new starts in
  it, so leave them out when you send the command again. For the person's own edits
  this is `timeline.follow`, the button beside Snapping, which `ui_follow` sets.
- Locked tracks refuse every edit until `track_set` unlocks them.
- A clip's speed is the ratio of its source length to its timeline length.
  Splitting never makes the timeline drift.
