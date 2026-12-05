# Short videos (YouTube Shorts, TikTok, Reels)

Three vertical videos, 40 to 43 seconds each, with square versions, covers and subtitles.

**Every pixel of the product in these videos comes from the real application.** Each picture of
Lifeboat is a PNG that the Mac app drew of its own windows in demo mode (`Lifeboat --demo
--snapshot`, pretend browsers and invented data, no real user data). The motion is real too: the
app's scene harness steps its real model through a sequence (typing one more letter, switching to
the next Space, confirming the import) and draws each step. The video tool only moves, scales,
crops and cross-fades those pictures, and adds what is around them: a gradient backdrop drawn by
code, a drop shadow, rounded clipping, the Lifeboat mark from `shared/brand` (drawn by
`render-icon.swift`) and typeset captions. No interface is drawn by hand and nothing is generated
by an image model. The narration is synthetic speech: macOS `say` as a placeholder, or ElevenLabs
once the key is set up.

## What is here

| Path | What it is |
| --- | --- |
| `scripts/*.json` | The three scripts: per beat, the narration, the on-screen caption and the frames to show |
| `frames/` | The motion frames (58 PNGs, light), drawn by the app: `motion-<sequence>-NN-light.png` |
| `out/<name>.mp4` | 1080×1920, H.264 High, yuv420p, 30 fps, AAC 48 kHz, faststart, narration at about -14 LUFS |
| `out/<name>-square.mp4` | 1080×1080 version of the same video, for feeds |
| `out/<name>-cover.png` | 1080×1920 cover frame (the hook) |
| `out/<name>.srt` | The narration as subtitles, for platforms that take a caption file |
| `build.sh` | Builds everything; `--voice elevenlabs` for the real voice, `--capture` to redraw the frames |
| `build.py` | Narration, timing, subtitles, loudness, encoding |
| `narrate.py` | One audio file per beat, cached by a hash of text, voice and model |
| `tools/render.swift` | Draws each video frame from a timeline (CoreGraphics), piped to ffmpeg |
| `.cache/` | Audio cache, intermediate files and the compiled renderer (git-ignored) |

The scenes that draw the motion frames are in
`apple/Packages/LifeboatUI/Sources/LifeboatUI/Demo/SnapshotScenes+Motion.swift`. They are not in
the default scene list, so `marketing/captures/mac` is unchanged; they are drawn only with
`--only motion-`.

## The three videos

### `keep-your-arc` "Arc is shutting down. Keep your Arc." (41 s)

| Caption | Narration | Pictures |
| --- | --- | --- |
| Arc stops working December 22 | Arc stops working on December twenty-second. You can keep its sidebar. | Sidebar, Work Space |
| Arc's sidebar, on Chrome or Safari | Lifeboat brings Arc's sidebar to Chrome and Safari. It's not a new browser. Your tabs stay put. | Motion: switching Work, Personal, Side Project, Reading |
| Import from Arc | Choose Import from Arc. Lifeboat finds Arc's sidebar file and shows what it will bring. | Motion: an empty sidebar, then the Import from Arc preview |
| Spaces, pinned tabs, folders | Spaces, pinned tabs, folders and favorites come over. Each Space picks its browser. | The preview, panning down its list |
| Your Spaces, back | Nothing opens until you click. Your Spaces are waiting in the sidebar. | Motion: the import summary, then the sidebar in each imported Space (Studio, Home, Research) |
| Back up StorableSidebar.json | Still on Arc? Copy its StorableSidebar file somewhere safe today. | The preview, naming the file |
| End card | Lifeboat is free and open source. The importer is new, so if yours looks wrong, please open an issue. | Mark, "Lifeboat. Free and open source.", the repository |

### `arc-style-in-30-seconds` "Your browser, Arc-style, in 30 seconds" (41 s)

| Caption | Narration | Pictures |
| --- | --- | --- |
| Arc-style, on the browser you have | Arc's way of working, on the browser you already use. Thirty seconds. | Sidebar, Work Space |
| Favorites, pins, folders | A sidebar: favorites, pinned tabs in folders, and your open tabs. | The sidebar, panning down |
| Spaces keep things apart | Spaces keep work and home apart. Switch, and you see only that Space's tabs. | Motion: switching Spaces |
| Type to find any tab | One shortcut opens the command bar. Type, and it finds the tab. | Motion: "q3 bud" typed a letter at a time |
| Links open in a mini window | Links from Mail or Slack open in a mini window. Keep one by sending it to a Space. | Motion: the mini window bar, then Open in Space |
| Idle tabs archive themselves | Tabs left unused for twelve hours move to a searchable archive. | Motion: thirteen hours pass, the check runs, the tabs leave the sidebar, the archive has them |
| Clear, with Undo | Or clear them yourself, with undo. | Motion: Clear asks first, then archives with Undo |
| End card | Lifeboat. Free and open source, for Chrome and Safari. | |

### `command-bar` "The command bar that finds any tab" (43 s)

| Caption | Narration | Pictures |
| --- | --- | --- |
| Where was that tab? | Dozens of tabs, two browsers, four Spaces. Where was that one tab? | Motion: switching Spaces, quickly |
| One shortcut, over any app | Lifeboat's command bar opens over any app with one shortcut. | The empty command bar |
| Every Space, every browser | Type a few letters. It searches open tabs in every Space, Chrome and Safari together. | Motion: "lisbon" typed, then a pan to the Space and browser column |
| Pins and the archive too | Pinned tabs and the archive too, so a page you closed is still one search away. | Motion: "q3 bud" typed |
| Typos forgiven | A typo is fine. Sprint, misspelled, still finds the sprint board. | Motion: "sprnit board" typed |
| Open it in another browser | Option Return opens it somewhere else: a mini window, another Chrome profile, or Safari. | Motion: "launch" typed, then Open With |
| Search the archive | And the archive window has its own search, by Space. | Motion: "lisbon" typed into the archive |
| End card | Lifeboat. Free and open source, for Chrome and Safari on the Mac. | |

Every claim is one the repository README makes. None of them mentions an App Store or a Chrome
Web Store listing.

## Building

Needs macOS, Xcode (for `swiftc`), ffmpeg (`brew install ffmpeg`) and Python 3. From the
repository root:

```sh
marketing/video/build.sh                          # all three, placeholder voice (macOS say)
marketing/video/build.sh --only command-bar       # one video
marketing/video/build.sh --no-square              # skip the 1080x1080 versions
marketing/video/build.sh --capture                # redraw frames/ with the app's demo mode first
```

A full build takes about three minutes. `--capture` uses `apple/build/Build/Products/Debug/Lifeboat.app`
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

**One command for the real voice** (spends ElevenLabs credits, about 1,700 characters for all three):

```sh
marketing/video/build.sh --voice elevenlabs
```

This installs the official `elevenlabs` SDK (`requirements.txt`) into uv's isolated environment
(`uv run --no-project --with-requirements ...`; nothing is installed in the repository or the
system Python), synthesises each beat with `text_to_speech.convert_with_timestamps` (model
`eleven_v4`, `mp3_44100_128`, stability 0.5, similarity boost 0.75, with the neighbouring beats as
`previous_text` and `next_text` so they join without seams), and rebuilds all videos with subtitles
timed to each word. Audio is cached per beat in `.cache/audio`, so a second run costs nothing
unless the text, voice or model changed. If no key is found it falls back to `say` and says so.

**Choosing a voice.** The default is George (`JBFqnCBsd6RMkjVDRZzb`), a premade voice. Pick another
in the ElevenLabs Voice Library, copy its voice id, and either export it or add it to the key file:

```sh
ELEVENLABS_VOICE_ID=<voice id> marketing/video/build.sh --voice elevenlabs
```

`ELEVENLABS_MODEL_ID` changes the model the same way. For the placeholder, `LIFEBOAT_SAY_VOICE`
and `LIFEBOAT_SAY_RATE` choose the `say` voice and speed.

## Posting

Layout: captions and the product stay out of the bottom 20% and the right 12% of the vertical
videos, where the platforms put their buttons and descriptions. The headline is at the top, the
picture in the middle, one line of subtitles under it.

| Platform | File | Notes |
| --- | --- | --- |
| YouTube Shorts | `<name>.mp4` | Up to 3 minutes is allowed; these are 40 to 43 s. Title: the script's title. Put the repository link in the description. Choose the cover frame in the app, or use `<name>-cover.png` where custom thumbnails are allowed. |
| TikTok | `<name>.mp4` | Captions are burned in; you can also upload `<name>.srt` or let TikTok generate its own. Choose the first second as the cover. |
| Instagram Reels | `<name>.mp4`, `<name>-cover.png` as the cover | Use `<name>-square.mp4` for a feed post instead of a Reel. |
| X, LinkedIn, Mastodon | `<name>-square.mp4` | Square plays well in feeds. Attach `<name>.srt` where the site takes captions. |

Caption text to post with each, kept plain:

- **keep-your-arc**: "Arc stops working on December 22. Lifeboat is a free, open-source app that brings Arc's sidebar, Spaces and pinned tabs to Chrome and Safari, and imports your Arc sidebar. github.com/F-N-Industries-LLC/eai-000003-lifeboat #arcbrowser #chrome #safari"
- **arc-style-in-30-seconds**: "Spaces, pinned tabs, a command bar, a mini window for links and auto-archive, on the browser you already use. Free and open source. github.com/F-N-Industries-LLC/eai-000003-lifeboat #macapps #productivity"
- **command-bar**: "One shortcut, every tab: open tabs in every Space and browser, pins and the archive, typos forgiven. Free and open source. github.com/F-N-Industries-LLC/eai-000003-lifeboat #macapps #chrome"

Two or three hashtags are enough. Before posting, check that the claims still match the README
(the Arc date, what is tested), as the Reddit drafts in `../reddit/` advise.

## Size

The six MP4s are 5 to 8 MB each and the motion frames 12 MB in all, so they are kept in the
repository like `marketing/captures`. Only `.cache/` is ignored.
