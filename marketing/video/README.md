# Short videos (YouTube Shorts, TikTok, Reels)

Three vertical videos of 37 to 43 seconds and six short clips of 12 to 14 seconds, each with a
square version, a cover and subtitles. All are narrated by ElevenLabs (model `eleven_v4`, voice
George).

**Every pixel of the product in these videos comes from the real application.** Each picture of
Lifeboat is a PNG that the Mac app drew of its own windows in demo mode (`Lifeboat --demo
--snapshot`, pretend browsers and invented data, no real user data). The motion is real too: the
app's scene harness steps its real model through a sequence (typing one more letter, switching to
the next Space, confirming the import) and draws each step. The video tool only moves, scales,
crops and cross-fades those pictures, and adds what is around them: a gradient backdrop drawn by
code, a drop shadow, rounded clipping, the Lifeboat mark from `shared/brand` (drawn by
`render-icon.swift`) and typeset captions. No interface is drawn by hand and nothing is generated
by an image model. The narration is synthetic speech from ElevenLabs (macOS `say` as a
placeholder when no key is set up).

## What is here

| Path | What it is |
| --- | --- |
| `scripts/*.json` | The three longer scripts: per beat, the narration, the on-screen caption and the frames to show |
| `scripts/shorts/*.json` | The six short clips, in the same format |
| `frames/` | The motion frames (58 PNGs, light), drawn by the app: `motion-<sequence>-NN-light.png` |
| `out/<name>.mp4` | 1080×1920, H.264 High, yuv420p, 30 fps, AAC 48 kHz, faststart, narration at about -14 LUFS |
| `out/<name>-square.mp4` | 1080×1080 version of the same video, for feeds |
| `out/<name>-cover.png` | 1080×1920 cover frame (the hook) |
| `out/<name>.srt` | The narration as subtitles, for platforms that take a caption file |
| `out/shorts/` | The same four files for each short clip |
| `build.sh` | Builds everything; `--voice elevenlabs` for the real voice, `--capture` to redraw the frames |
| `build.py` | Narration, timing, subtitles, loudness, encoding |
| `narrate.py` | One audio file per beat, cached by a hash of text, voice and model |
| `tools/render.swift` | Draws each video frame from a timeline (CoreGraphics), piped to ffmpeg |
| `.cache/` | Audio cache, intermediate files and the compiled renderer (git-ignored) |

The scenes that draw the motion frames are in
`apple/Packages/LifeboatUI/Sources/LifeboatUI/Demo/SnapshotScenes+Motion.swift`. They are not in
the default scene list, so `marketing/captures/mac` is unchanged; they are drawn only with
`--only motion-`.

## The three longer videos

### `keep-your-arc` "Arc is shutting down. Keep your Arc." (43.2 s)

| Caption | Narration | Pictures |
| --- | --- | --- |
| Arc stops working December 22 | Arc stops working on December twenty-second. You can keep its sidebar. | Sidebar, Work Space |
| Arc's sidebar, on Chrome or Safari | Lifeboat brings Arc's sidebar to Chrome and Safari. It's not a new browser. | Motion: switching Work, Personal, Side Project, Reading |
| Import from Arc | Choose Import from Arc. Lifeboat finds Arc's sidebar file and shows what it will bring. | Motion: an empty sidebar, then the Import from Arc preview |
| Spaces, pinned tabs, folders | Spaces, pinned tabs, folders and favorites come over. | The preview, panning down its list |
| Your Spaces, back | Nothing opens until you click. Your Spaces are waiting in the sidebar. | Motion: the import summary, then the sidebar in each imported Space (Studio, Home, Research) |
| Back up StorableSidebar.json | Still on Arc? Copy its StorableSidebar file somewhere safe today. | The preview, naming the file |
| End card | Lifeboat is free and open source. The importer is new, so please report problems. | Mark, "Lifeboat. Free and open source.", the repository |

### `arc-style-in-30-seconds` "Your browser, Arc-style, in 30 seconds" (36.7 s)

| Caption | Narration | Pictures |
| --- | --- | --- |
| Arc-style, on the browser you have | Arc's way of working, on the browser you already use. Thirty seconds. | Sidebar, Work Space |
| Spaces keep things apart | Spaces keep work and home apart. Switch, and you see only that Space's tabs. | Motion: switching Spaces |
| Type to find any tab | One shortcut opens the command bar. Type, and it finds the tab. | Motion: "q3 bud" typed a letter at a time |
| Links open in a mini window | Links from Mail or Slack open in a mini window. Keep one by sending it to a Space. | Motion: the mini window bar, then Open in Space |
| Idle tabs archive themselves | Tabs left unused for twelve hours move to a searchable archive. | Motion: thirteen hours pass, the check runs, the tabs leave the sidebar, the archive has them |
| End card | Lifeboat. Free and open source, for Chrome and Safari. | |

### `command-bar` "The command bar that finds any tab" (40.6 s)

| Caption | Narration | Pictures |
| --- | --- | --- |
| Where was that tab? | Dozens of tabs, two browsers, four Spaces. Where was that one tab? | Motion: switching Spaces, quickly |
| One shortcut, every browser | Type a few letters. It searches open tabs in every Space, Chrome and Safari together. | Motion: "lisbon" typed, then a pan to the Space and browser column |
| Pins and the archive too | Pinned tabs and the archive too, so a page you closed is still one search away. | Motion: "q3 bud" typed |
| Typos forgiven | A typo is fine. Sprint, misspelled, still finds the sprint board. | Motion: "sprnit board" typed |
| Open it in another browser | Option Return opens it somewhere else: a mini window, another Chrome profile, or Safari. | Motion: "launch" typed, then Open With |
| End card | Lifeboat. Free and open source, for Chrome and Safari on the Mac. | |

## The short clips (`out/shorts/`)

One idea each: a hook headline over the first sentence (about 2 to 3 seconds), one or two sentences
over a real motion sequence, then a short end card ("Lifeboat. Free and open source." and the
repository) held for one second.

| File | Length | Hook headline, then second headline | Narration | Pictures |
| --- | --- | --- | --- | --- |
| `arc-import` | 13.4 s | Arc shuts down Dec 22 / Bring your sidebar to Chrome | Arc shuts down on December twenty-second. Lifeboat imports your Arc Spaces and pinned tabs into Chrome or Safari. | Sidebar, then motion: the import preview and the imported Spaces |
| `find-any-tab` | 12.9 s | Find any tab in a few keystrokes / Every Space, every browser | Lost a tab? Press one shortcut. Type a few letters, and it searches every Space in Chrome and Safari. | Motion: the empty command bar, "lisbon" typed, a pan to the browser column |
| `spaces` | 13.9 s | Spaces for Chrome and Safari / One Space per part of your life | Arc-style Spaces, for Chrome and Safari. Switch, and the sidebar shows only that Space's pins and tabs. | Motion: switching Spaces |
| `tabs-tidy-themselves` | 13.5 s | Tabs that clean themselves up / Idle tabs move to the archive | Too many tabs? Tabs you haven't used for twelve hours close into a searchable archive. Pinned tabs stay. | Motion: the auto-archive sequence |
| `mini-window` | 14.1 s | Links open in a mini window / Keep it, or let it go | Links from Slack or Mail open in a small mini window. Send it to a Space with one key, or leave it and it's archived later. | Motion: the mini window bar, then Open in Space |
| `typos` | 11.8 s | Typos still find it / sprnit board → Sprint board | Typing too fast? Swap two letters, and the command bar still finds your sprint board. | Motion: "sprnit board" typed |

Each line of narration was checked against the repository README. The mini window frames come
from a link opened from Mail (the demo's routing rules send Slack links to a Chrome profile); the
narration names both apps, as the README does.

Every claim is one the repository README makes. None of them mentions an App Store or a Chrome
Web Store listing.

## Building

Needs macOS, Xcode (for `swiftc`), ffmpeg (`brew install ffmpeg`) and Python 3. From the
repository root:

```sh
marketing/video/build.sh --voice elevenlabs      # everything, with the real voice (cached audio is reused)
marketing/video/build.sh                          # everything, placeholder voice (macOS say)
marketing/video/build.sh --only command-bar,typos # some videos, by script name
marketing/video/build.sh --shorts                 # only the short clips
marketing/video/build.sh --no-square              # skip the 1080x1080 versions
marketing/video/build.sh --capture                # redraw frames/ with the app's demo mode first
```

A full build takes about six minutes. `--capture` uses `apple/build/Build/Products/Debug/Lifeboat.app`
(built by `apple/scripts/build.sh` if missing; set `LIFEBOAT_APP` to use another build) and always
runs it with `--demo`.

To change what a video says or shows, edit its script and build again: beat lengths follow the
speech. Frame references are `motion/<sequence>` (all frames of a sequence), `motion/<sequence>-NN`
(one frame) or `mac/<scene>` (a still from `marketing/captures/mac`). To change a picture, change
the app or the demo data and redraw; never edit a frame.

## The real voice (ElevenLabs)

The placeholder voice is macOS `say` (Samantha). The build prints that it is a placeholder every
time it uses it.

**The key.** `narrate.py` looks for `ELEVENLABS_API_KEY` in this order: the environment, the
repository's `.env` (git-ignored, written by `elevenlabs onboard`), then
`~/.config/lifeboat/elevenlabs.env`. To use the last one:

```sh
mkdir -p ~/.config/lifeboat
printf 'ELEVENLABS_API_KEY=%s\n' 'paste-your-key-here' > ~/.config/lifeboat/elevenlabs.env
chmod 600 ~/.config/lifeboat/elevenlabs.env
```

The key is read into the narration process only. It is never printed, logged, cached or written
anywhere else. Only the narration text of each beat is sent to ElevenLabs.

**One command for the real voice** (spends ElevenLabs credits only for beats not voiced before):

```sh
marketing/video/build.sh --voice elevenlabs
```

This installs the official `elevenlabs` SDK (`requirements.txt`) into uv's isolated environment
(`uv run --no-project --with-requirements ...`; nothing is installed in the repository or the
system Python), synthesises each beat with `text_to_speech.convert_with_timestamps` (model
`eleven_v4`, `mp3_44100_128`, stability 0.5, similarity boost 0.75, with the neighbouring beats as
`previous_text` and `next_text` so they join without seams), and rebuilds all videos with subtitles
timed to each word. Audio is cached per beat in `.cache/audio`, so a second run costs nothing
unless the text, voice or model changed. A sentence already voiced beside other neighbours is
reused rather than voiced again, so editing one beat re-voices only that beat. Every request is
printed with its character count. To see what a script would send without calling anything:

```sh
python3 marketing/video/narrate.py marketing/video/scripts/shorts/typos.json --voice elevenlabs --dry-run
```

If no key is found it falls back to `say` and says so.

**Choosing a voice.** The default is George (`JBFqnCBsd6RMkjVDRZzb`), a premade voice. Pick another
in the ElevenLabs Voice Library, copy its voice id, and either export it or add it to the key file:

```sh
ELEVENLABS_VOICE_ID=<voice id> marketing/video/build.sh --voice elevenlabs
```

`ELEVENLABS_MODEL_ID` changes the model the same way. For the placeholder, `LIFEBOAT_SAY_VOICE`
and `LIFEBOAT_SAY_RATE` choose the `say` voice and speed.

## Posting

Layout: the picture, the headline and the subtitles are centred on the 1080-pixel width, with equal
margins (70 px each side). Text stays out of the bottom 20% of the vertical videos, where the
platforms put their buttons and descriptions. The headline is at the top (balanced over two lines
when it wraps), the picture in the middle, one line of subtitles under it.

| Platform | File | Notes |
| --- | --- | --- |
| YouTube Shorts | `<name>.mp4` | Up to 3 minutes is allowed; these are 12 to 43 s. Title: the script's title. Put the repository link in the description. Choose the cover frame in the app, or use `<name>-cover.png` where custom thumbnails are allowed. |
| TikTok | `<name>.mp4` | Captions are burned in; you can also upload `<name>.srt` or let TikTok generate its own. Choose the first second as the cover. |
| Instagram Reels | `<name>.mp4`, `<name>-cover.png` as the cover | Use `<name>-square.mp4` for a feed post instead of a Reel. |
| X, LinkedIn, Mastodon | `<name>-square.mp4` | Square plays well in feeds. Attach `<name>.srt` where the site takes captions. |

Caption text to post with each, kept plain:

- **keep-your-arc**: "Arc stops working on December 22. Lifeboat is a free, open-source app that brings Arc's sidebar, Spaces and pinned tabs to Chrome and Safari, and imports your Arc sidebar. github.com/F-N-Industries-LLC/eai-000003-lifeboat #arcbrowser #chrome #safari"
- **arc-style-in-30-seconds**: "Spaces, pinned tabs, a command bar, a mini window for links and auto-archive, on the browser you already use. Free and open source. github.com/F-N-Industries-LLC/eai-000003-lifeboat #macapps #productivity"
- **command-bar**: "One shortcut, every tab: open tabs in every Space and browser, pins and the archive, typos forgiven. Free and open source. github.com/F-N-Industries-LLC/eai-000003-lifeboat #macapps #chrome"

For the short clips:

- **shorts/arc-import**: "Arc shuts down on December 22. Lifeboat imports your Arc Spaces and pinned tabs into Chrome or Safari. Free and open source: github.com/F-N-Industries-LLC/eai-000003-lifeboat #arcbrowser"
- **shorts/find-any-tab**: "One shortcut, then a few letters: every open tab in every Space, in Chrome and Safari. github.com/F-N-Industries-LLC/eai-000003-lifeboat #macapps"
- **shorts/spaces**: "Arc-style Spaces for Chrome and Safari. Each Space shows only its own pins and tabs. github.com/F-N-Industries-LLC/eai-000003-lifeboat #productivity"
- **shorts/tabs-tidy-themselves**: "Tabs you haven't used in twelve hours move to a searchable archive. Pinned tabs stay. github.com/F-N-Industries-LLC/eai-000003-lifeboat #productivity"
- **shorts/mini-window**: "Links from Slack or Mail open in a small mini window. Keep it in a Space, or let it go. github.com/F-N-Industries-LLC/eai-000003-lifeboat #macapps"
- **shorts/typos**: "Type it wrong, still find it. The command bar forgives a swapped letter. github.com/F-N-Industries-LLC/eai-000003-lifeboat #macapps"

Post the short clips a day or more apart rather than all at once, and pin the longer video of the
same idea in a comment where the platform allows it. Two or three hashtags are enough. Before posting, check that the claims still match the README
(the Arc date, what is tested), as the Reddit drafts in `../reddit/` advise.

## Size

The MP4s are 1.3 to 7.1 MB each (76 MB for all 18 files with covers and subtitles) and the motion
frames 13 MB, so they are kept in the repository like `marketing/captures`. Only `.cache/` is
ignored.
