<p align="center"><img src="docs/icon.png" width="128" alt="Playhead icon"></p>

# Playhead

A fast, native QuickTime Player alternative for macOS. Drop a file in and it plays; everything else is one key away.

![Playhead playing a video](docs/player.jpg)

## What it does

**Play**
- Anything AVFoundation plays (MP4, MOV, M4V, MP3, M4A, WAV, FLAC, HLS streams), plus MKV, WebM, AVI, FLV, WMV, OGG and Opus through an automatic ffmpeg remux when `ffmpeg` is installed
- Speed from 0.25× to 4× with pitch correction, J/K/L shuttle (including reverse), frame stepping
- Scrubber with hover thumbnails, buffered range, and frame-accurate seeking
- Embedded audio and subtitle tracks, external `.srt` / `.vtt` files (sidecar files load automatically)
- Queue with next/previous, loop one, loop all, and A–B loop
- Remembers where you stopped in long files
- Picture in Picture, AirPlay, float on top, full screen
- Audio files get a waveform you can click to seek, plus cover art

**Edit**
- Trim with draggable handles or `I` / `O`, then export just the clip
- Rotate, flip, brightness, contrast, saturation — previewed live and baked into exports
- Export as lossless original, 4K HEVC, 1080p, 720p, 480p, audio-only M4A, or GIF
- Save or copy the current frame as a PNG

**Record**
- Screen (pick a display, window or app with the system picker; optional microphone)
- Camera
- Microphone, with a live level meter

Recordings and saved frames go to `~/Movies/Playhead` and open in the player as soon as you stop.

**Themes**
- Five looks, each with its own palette and title typeface: Marais, Brera, Shibuya, Vesterbro (light) and Tribeca
- Switch from the swatches on the start screen, View › Theme, or the "…" menu; the choice is remembered

![The five Playhead themes](docs/themes.jpg)

**Inspect**
- Codec, resolution, frame rate, bitrate, color primaries, transfer function, HDR, bit depth, sample rate, channels, and a live readout of position, frame number and rate

## Install

Requires macOS 15 or later and the Swift toolchain (Xcode or the Command Line Tools: `xcode-select --install`). There is no Xcode project; one script builds the app.

```bash
git clone https://github.com/AdamGhaida/playhead.git
cd playhead
./build.sh install
```

`./build.sh` alone builds `build/Playhead.app`, and `./build.sh run` builds and launches it.

For MKV, WebM and other non-Apple containers:

```bash
brew install ffmpeg
```

## Keyboard

| Key | Action |
| --- | --- |
| `Space` / `K` | Play / pause |
| `←` `→` | Seek 5 s (hold `⇧` for 30 s) |
| `↑` `↓` | Volume |
| `J` `L` | Shuttle backward / forward (press again to go faster) |
| `,` `.` | Step one frame |
| `0`–`9` | Jump to 0–90 % |
| `[` `]` `\` | Slower / faster / normal speed |
| `F` | Full screen |
| `M` | Mute |
| `T` | Trim |
| `I` `O` | Set trim start / end |
| `B` | A–B loop point |
| `R` | Cycle loop mode |
| `P` | Picture in Picture |
| `S` | Save current frame |
| `⌘O` / `⌘U` | Open file / URL |
| `⌘E` | Export |
| `⌘I` / `⌘Y` / `⌘K` | Inspector / queue / color adjustments |
| `⌃⌘N` / `⌥⌘N` / `⌃⌥⌘N` | Record screen / camera / audio |

Click the video to play or pause, double-click for full screen. Hold `⌥` while dropping files to add them to the queue instead of replacing it.

## Development

```
Sources/Playhead/
  App.swift          app entry, menus, keyboard shortcuts
  PlayerModel.swift  playback engine and all player state
  ContentView.swift  window layout, welcome screen, side panels
  Controls.swift     control bar, scrubber, video surface
  Exporter.swift     export presets, GIF writer, export sheet
  Recorder.swift     screen, camera and audio capture
  Media.swift        ffmpeg bridge, subtitles, inspector metadata, waveform
  Theme.swift        colors and shared controls
  SelfTest.swift     headless smoke test
```

Run the smoke test against your own media (the last file must be a video):

```bash
scripts/selftest.sh song.mp3 clip.webm video.mp4
```

It loads each file, checks playback, thumbnails and metadata, then runs every export path and prints PASS / FAIL per step.

## License

MIT
