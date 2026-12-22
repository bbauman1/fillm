# Fillm

Show your coding agent what's wrong instead of typing it out. Fillm is a tiny macOS menu bar app: press a shortcut, talk, point and draw on the screen, and press it again. Your agent gets a timestamped transcript and small pictures of the moments that matter, pasted right into Claude, Codex, Cursor, ChatGPT or your terminal.

Everything happens on your Mac. Nothing is uploaded, and there's no account.

https://github.com/user-attachments/assets/ffea1619-fdee-4048-9ae7-0ce57fd792a0

**[Download Fillm](https://github.com/bbauman1/fillm/releases/latest/download/Fillm.dmg)** (Apple silicon, macOS 26 or later)

## Using it

- **⌥⇧R** start / stop. Stopping copies a timestamped transcript and small pictures of the key moments to the clipboard. They are also pasted into the app you were in, or you can drag the files from the little pill that pops up. The recording bar turns into it when you stop. Point at it for more: copy again (⌘C), copy as text (⌘T), save (⌘S), show in Finder (⌘R), close (esc). These shortcuts only work while the pointer is on it.
- **Hold ⌃ Control and drag** to draw. It starts at once, and the cursor ring turns red. Accidents are taken back: strokes under 12 points long, strokes made while ⌃ was held for less than 0.15 s, and ones that turned into a shortcut like ⌃C. **Double-tap ⌃**, or press **⌥⇧D**, to keep drawing on without holding it; the same again or Esc turns it off. Clicks don't reach other apps while it's on. **⌥⇧C** clears ink. Each stroke gets a numbered badge.
- **Rough shapes become neat ones** when you let go: rectangles, circles and ovals, arrows and straight lines. An arrow's head can be a separate stroke, if you draw it right after the line. Anything else stays as you drew it. You can turn this off in Settings › Recording.
- **Hold ⌃⇧ and drag** from corner to corner to draw a rectangle, like taking a screenshot of an area. While drawing stays on, just hold ⇧.
- **Hold right ⌘** while you talk for a voice note. Or double-tap it to start, and tap it once to stop. It records only the microphone, never the screen, so it works without Screen Recording. Your words are pasted as plain text, without timestamps or files, and stay on the clipboard. The text is kept with your recordings; the sound isn't.
- All of these can be changed in Settings › Shortcuts, also to one modifier by itself: right ⌘, ⌥, ⇧ or ⌃, or fn. Pressed along with another key, like in ⌘C, it does nothing. Keys by themselves need the Accessibility permission; without it, ⌥⇧V starts and stops voice notes.
- **Updates** are downloaded in the background and installed when Fillm quits. To get one right away, pick **Restart to Update** in the menu.
- Opening the app again (Spotlight, Raycast) also starts and stops a recording.

## What the agent gets

Most agents can't play video, so by default they get stills and text:

1. `feedback-<time>-transcript.md`: an on-device transcript merged into one timeline with the marks, clicks and changes on screen. Positions are percentages of the screen. Lines point to the numbered picture that shows them, like `→ #3`.
2. `feedback-<time>-01.jpg` and so on: numbered pictures, packed onto sheets of at most 1536x1024 so that models don't scale them down. A mark or a click is a close-up at full size. The whole screen is shown small, only when it has changed. An animation, layout shift, page change or scroll is shown before, during and after. If something opened and closed again, you see it open. Highlights that only follow the cursor are joined into one picture, and left out first. There are up to 12 moments for the first minute and one more for every 15 seconds after that; marks are always kept.

How it's copied depends on the app in front when you stop:

- **Terminals** (Ghostty, Terminal, iTerm2, Warp, kitty, WezTerm, Alacritty): the transcript as text, with the folder of the pictures and the video, for agents that open files themselves. After an automatic paste the clipboard gets the files, so pasting again works in a chat.
- **Other apps**: the files. If there are more than 10 (20 in the Claude app), the pictures go into one PDF.

With **Full-Size Pictures** on, every moment is a full-screen still or strip instead, and more than 19 become one storyboard PDF. That takes about 4 to 5 times the tokens.

With **Include the video** on, there is also `feedback-<time>.mp4`: H.264 + mono AAC, at 1x screen resolution (never retina), 10 fps, low bitrate. Roughly 3 to 6 MB per minute. The cursor has a yellow ring, clicks pulse red, ink is red with numbered badges.

The folder also has a `feedback-<time>-events.json` with the raw marks, clicks, cursor path, speech and motions, so the files above can be made again from the video. It is not copied.

Recordings live in `~/Library/Caches/Fillm` and are deleted after 7 days (you can change that). The menu lists recent ones to copy, open or save again. Use **Save…** there or on the pill to keep one; it always saves the video, transcript and frames. Voice notes are in the same list, marked "Voice note", and are only text.

## Settings (menu bar icon, then Settings…)

- **Shortcuts**: every shortcut, and drawing by holding or double-tapping ⌃, each on or off, or with ⌥ or fn instead
- **General**: open at login, updating automatically (on by default), looking for an update now, and setup again (introduction, permissions and a guided first recording)
- **Recording**: video quality (Compact: 1280px, 8 fps; Balanced, the default; Sharp: 2560px, 15 fps), drawings (fade after 3 seconds by default, after 6, or stay until cleared), cleaning up rough shapes (on by default), and silencing other audio (pauses Spotify and Music and mutes the speakers, then restores both; on by default)
- **Speech**: whether the speech model is ready, removing it, and using Apple's model only
- **Sharing**: paste into the app you're in when you stop (on by default; needs Accessibility permission, and skips Finder), copy as (automatic by default, always files, or always text with file paths), include the video (off by default), and full-size pictures (off by default)
- **Privacy**: delete recordings after 1, 7 (default) or 30 days, and whether each permission is on

## Privacy

Everything is recorded, transcribed and packed on your Mac. Fillm downloads its speech model once. Your screen, voice and transcripts never leave your Mac. There are no uploads, account or analytics.

- **Updates**: once a day Fillm asks github.com, where its releases are, for a new version. It says which version of Fillm you have, and nothing about you or your recordings. An update is only installed if it has Fillm's signature. You can turn this off in Settings › General, and then it never asks.

- The download is [Cohere Transcribe 2 Nano](https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml), 585 MB from huggingface.co, at a fixed version and checked against SHA-256 checksums. It starts when the app is first opened, goes on after a quit or without a connection, and lands in `~/Library/Application Support/Fillm/Models`. You can remove it or use only Apple's model in Settings.
- Fillm never downloads Apple's speech model. It's only the backup, if your Mac already has it.

- An app only gets what you paste or drag into it, or what is pasted for you when you stop. After that, that app's own rules apply. An agent in a terminal gets the path of the video, so it can open it.
- Speech is only ever recognized on the Mac. Cohere's model detects 14 languages: Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Polish, Portuguese, Spanish and Vietnamese. It works on each phrase while you record. You can record while it's still downloading: what you say is kept, and after you stop the bar shows how far the download is, with Send Without Words and Cancel. Then it's transcribed and pasted, if you're still in the same app. If Cohere's model fails or was removed, and for other languages your Mac is set to, Apple's takes over if it's there. Otherwise you're told so and get a recording without a transcript. It never uses Apple's servers instead.
- What's copied isn't offered to your other devices by Universal Clipboard.

## Build from source

Requires macOS 26+ on Apple silicon and Xcode 26+ command line tools. Transcription uses Cohere's model through [FluidAudio](https://github.com/FluidInference/FluidAudio), with Apple's SpeechAnalyzer as the backup.

```sh
./scripts/build-app.sh        # builds, signs and installs to /Applications (not while a recording is running)
open /Applications/Fillm.app
```

`build-app.sh` signs with your Apple Development identity if you have one, so macOS keeps the Screen Recording permission across rebuilds. Otherwise it signs ad hoc, and macOS may ask again after each build.

On first use macOS asks for Screen Recording and Microphone permission. If Spotify or Music is open when you record, it also asks to let Fillm control it; if you say no, the speakers are still muted.

`DRAFT=1 ./scripts/release.sh` makes a DMG that runs on your own Mac. A signed and notarized DMG for other Macs needs your own Apple Developer ID; the top of `scripts/release.sh` says how to set it up.

The `scripts/*-check.sh` scripts test setup, permissions, shortcuts and more without touching your settings.

## Evals

`evals/` measures how well agents understand each output format, from recordings you make yourself. See [evals/README.md](evals/README.md).

## Contributing

Issues and pull requests are welcome. For anything bigger than a small fix, please open an issue first so we can talk it through. Before sending a pull request, build with `./scripts/build-app.sh` and run the check scripts that touch what you changed.

## License

[MIT](LICENSE). Fillm uses FluidAudio and Cohere Transcribe 2 Nano, both under the Apache License 2.0, and Sparkle, under the MIT License; see [Resources/Acknowledgements.txt](Resources/Acknowledgements.txt).
