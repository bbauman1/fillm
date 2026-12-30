# Fillm

Show your coding agent what's wrong instead of typing it out. Fillm is a tiny macOS menu bar app: press a shortcut, talk, point and draw on the screen, and press it again. Fillm turns your words into a prompt and picks pictures of the moments you pointed out.

Everything happens on your Mac. Nothing is uploaded, and there's no account.

https://github.com/user-attachments/assets/ffea1619-fdee-4048-9ae7-0ce57fd792a0

**[Download Fillm](https://github.com/bbauman1/fillm/releases/latest/download/Fillm.dmg)** (Apple silicon, macOS 26 or later)

## Using it

- **⌥⇧R** starts and stops a screen recording. When you stop, Fillm copies your feedback and can paste it into the app you were using. Hover over the result pill to keep it open. Use **⌘C** to copy everything again, **⌘I** for its attachments, **⌘T** for the full transcript with local paths, **⌘S** to save, **⌘R** to show in Finder or **Esc** to close. Drag the pill to share the full set of files.
- **⌥⇧A** records one window or an area instead of the whole screen. Drag an area, click a window, or click the desktop for the whole screen after all; Esc cancels. What's outside is dimmed while you record and isn't in the video, and positions in the transcript are of that part. The area stays where it is if the window moves.
- **⌥⇧4** takes a screenshot to draw on. Drag an area or click a window, like for a recording. Then drag to draw (rough shapes become neat ones here too) and click, or just start typing, to add a note; a note can be dragged, and clicking it changes it. **↩** or the green button copies the picture and pastes it into the app you were in, **⌘C** only copies it, **⌘Z** takes the last thing back, and **Esc** cancels. A terminal gets the path of the file instead of the picture. It needs Screen Recording, and works without a microphone.
- **⌥⇧P**, or the pause button in the bar, pauses and resumes. Nothing is recorded meanwhile and the timer stands still. The transcript says where the pause was and how long it took.
- **Hold ⌃ Control and drag** to draw. It starts at once, and the cursor ring turns red. Accidents are taken back: strokes under 12 points long, strokes made while ⌃ was held for less than 0.15 s, and ones that turned into a shortcut like ⌃C. **Double-tap ⌃**, or press **⌥⇧D**, to keep drawing on without holding it; the same again or Esc turns it off. Clicks don't reach other apps while it's on. **⌥⇧C** clears ink. Each stroke gets a numbered badge. The ink is thicker where you draw slowly, and a circle, rectangle, underline, line, arrow or scribble is named in the transcript, with where an arrow points.
- **Rough shapes become neat ones** when you let go: rectangles, circles and ovals, arrows and straight lines. An arrow's head can be a separate stroke, if you draw it right after the line. Anything else stays as you drew it. You can turn this off in Settings › Recording.
- **Hold ⌃⇧ and drag** from corner to corner to draw a rectangle, like taking a screenshot of an area. While drawing stays on, just hold ⇧.
- **Hold right ⌘** while you talk for a voice note. Or double-tap it to start, and tap it once to stop. It records only the microphone, never the screen, so it works without Screen Recording. Your words are pasted as plain text, without timestamps or files, and stay on the clipboard. They are written the way you chose in Settings › Writing; the pill can copy them as you said them (⌘O). **Esc** throws the note away. While you talk, the bar is only the time, the sound of your voice and a stop button. The text is kept with your recordings; the sound isn't.
- **⌥⇧E** changes text you've selected: select it, press ⌥⇧E, say what to change (“make this shorter”, “translate to German”), and press it again. The new text is pasted over the selection. Fillm only copies the result if you switch apps, move the selection or the app can’t confirm what’s still selected. The pill can copy the text as it was (⌘O). It's done by Apple Intelligence on your Mac, so it needs a Mac that has it, and the Accessibility permission to read the selection. Up to 400 words at a time. If the change strays too far, nothing is pasted.
- **⌥⇧L** pastes your last recording, screenshot or voice note again, into the app in front.
- All of these can be changed in Settings › Shortcuts, also to one modifier by itself: right ⌘, ⌥, ⇧ or ⌃, or fn. Pressed along with another key, like in ⌘C, it does nothing. Keys by themselves need the Accessibility permission; without it, ⌥⇧V starts and stops voice notes.
- **Updates** are downloaded in the background and installed when Fillm quits. To get one right away, pick **Restart to Update** in the menu.
- Opening the app again (Spotlight, Raycast) also starts and stops a recording.

## What the agent gets

Choose **Settings › Sharing › Recording prompt**.

- **Smart** is the default. One request stays short. Several requests can become numbered steps with picture references like `#3`. Fillm uses pauses, phrases like “next” and the timing of your marks and screen changes to group your words. It prioritizes annotations and motion, selecting up to three JPEG sheets for a short request or six for a walkthrough.
- **Concise** gives you just your words and up to two pictures, prioritizing marks.
- **Detailed** shares the timestamped Markdown transcript and all the selected pictures. If there are too many files for the app, the pictures go into a PDF. **Always Files** also uses this export.

Smart and Concise clean up speech locally. Fillm prepares the entire recording before it pastes once. If a required picture is missing, it skips the paste. It never presses Send. Hover over the pill and press **⌘C** to copy everything again or **⌘I** for just the attachments.

With **Automatic** selected, T3 Code gets editable text and one image showing all the selected pictures together. Smart prompts there also link to the original JPEGs, full timeline and video on your Mac. Other chats get a prompt text file and the original pictures together. Fillm also uses this file format for video attachments and images too large to combine.

Terminals get the prompt and picture paths on one line, with the same extra paths in Smart mode. Other chats get no local paths. **Always Text with File Paths** uses the terminal format in any app. Local paths work only while the files are available on that Mac. If a prompt would leave out speech or a Smart prompt cannot fit all the marks, Fillm points to the full timeline locally or shares the Detailed export in other chats.

### The full recording

The timestamped transcript combines speech, marks, clicks, pauses and screen changes. It tracks app switches throughout the recording. For the first 60 entries it also includes window titles when the window overlaps the area you recorded. Compact sheets are at most 1536 × 1024 pixels. They show close-ups of marks and clicks, and strips of what happened before, during and after a screen change.

With **Full-Size Pictures** on, each chosen moment is a full-screen still or strip. Fillm picks up to 60 moments, keeping marks and the final frame even above that limit. More than 19 become one storyboard PDF. That takes about 4 to 5 times the tokens.

With **Include the video** on, there is also `feedback-<time>.mp4`: H.264 + mono AAC, at 1x screen resolution (never retina), 10 fps, low bitrate. Roughly 3 to 6 MB per minute. The cursor has a yellow ring, clicks pulse red, ink is red with numbered badges.

The folder also has a `feedback-<time>-events.json` with the raw marks, clicks, cursor path, speech and motions, so the files above can be made again from the video. It is not copied.

Fillm looks for changes on screen as you record. On long recordings it samples moments across the timeline before making pictures. The video and transcript still cover the whole recording. Fillm checks free space every 15 seconds of incoming media and tries to stop early below 512 MB.

Every minute during capture, Fillm saves confirmed speech, marks, clicks and app changes in a local recovery file. It removes this file after saving the final event log. If the video fails to finish, Fillm keeps the folder, tries to save a readable timeline and offers to show the files in Finder. A partial video may be unplayable. Fillm skips pasting that recording.

Recordings live in `~/Library/Caches/Fillm` and are deleted 7 days after the files are saved (you can change that). The menu lists recent ones to copy, open or save again. Fillm reuses the last set of pictures when the files and your prompt and picture settings are unchanged. Use **Save…** there or on the pill to keep one; it always saves the video, transcript and frames. Voice notes are in the same list, marked "Voice note", and are only text. Screenshots are there too, each as one PNG.

## Settings (menu bar icon, then Settings…)

- **Shortcuts**: every shortcut, and drawing by holding or double-tapping ⌃, each on or off, or with ⌥ or fn instead
- **General**: open at login, updating automatically (on by default), looking for an update now, the recording bar (top or bottom of the screen, and how long it stays once it's pasted: not at all, a moment, or 20 seconds), and setup again (introduction, permissions and a guided first recording)
- **Writing**: how voice notes are written. Formality goes from Texting (all lowercase) through Casual, Natural (the default: what you said, tidied up) and Polished (without the detours) to Formal (expands contractions when the meaning is clear), with a preview. Capitals, capital I, the full stop at the end and apostrophes can each be changed, and so can leaving out filler words and words said twice. Replacements fix names and words that keep coming out wrong. You can also use them for filenames, like “dot env” for `.env`. **Rewrite with Apple Intelligence** (on by default on Macs that have it) smooths the text on your Mac to match the formality and follows your own instructions; if the rewrite strays from what you said, you get the tidied text instead. **Paragraphs and lists** (off by default) keeps a line break where you say “new paragraph” or “new line”, and lets the rewrite split a long note into paragraphs; never in a terminal, where a line break can run a command. **In these apps** gives an app its own formality, and its own choice about paragraphs, for voice notes that are pasted into it. **Tidy recordings too** (off by default) takes filler words out of screen recordings and applies your replacements. The menu's **Voice Note Style** changes the formality without opening Settings. The rules know English; other languages keep their words and only get the capitals and the full stop.
- **Recording**: which microphone to use (the Mac's own choice by default; if the one you chose isn't connected, the Mac's choice is used until it is), video quality (Compact: 1280px, 8 fps; Balanced, the default; Sharp: 2560px, 15 fps), drawings (fade after 3 seconds by default, after 6, or stay until cleared), cleaning up rough shapes (on by default), and silencing other audio (pauses Spotify and Music and mutes the speakers, then restores both; on by default)
- **Speech**: whether the speech model is ready, removing it, and using Apple's model only
- **Sharing**: paste into the app you're in when you stop (on by default; needs Accessibility permission, and skips Finder), recording prompt (Smart, Concise or Detailed), copy as (automatic by default, always files, or always text with file paths), include the video (off by default), and full-size pictures (off by default)
- **Privacy**: delete recordings after 1, 7 (default) or 30 days, and whether each permission is on

## Privacy

With rewriting on, Fillm starts polishing voice notes during pauses and checks the draft against the final transcript. After transcription, it waits up to two seconds for all remaining rewrites. If any part fails or takes too long, it uses the usual cleanup for the whole note. Transcription can take longer. If you switch writing styles during a long note, Fillm can use the new style’s cleanup for the whole note.

Everything is recorded, transcribed, tidied and packed on your Mac. Rewriting uses Apple Intelligence on the Mac, never a server. Fillm downloads its speech model once. Your screen, voice and transcripts never leave your Mac. There are no uploads, account or analytics.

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

The `scripts/*-check.sh` scripts test setup, permissions, shortcuts, writing styles, ink and more without touching your settings. Run `./scripts/prompt-check.sh` to check prompt formatting, selected images, local references and paste handling with generated media and a private clipboard.

`./scripts/long-check.sh` simulates a day of microphone buffers, text and screen changes, writes a sparse 24-hour video and checks a three-minute movie with both tracks. It uses generated input and an accelerated clock. It does not record your screen or microphone. `./scripts/speed-check.sh -draft YES` times the wait from Stop to finished text with synthetic speech and the local models.

## Evals

`evals/` measures how well agents understand each output format, from recordings you make yourself. See [evals/README.md](evals/README.md).

## Contributing

Issues and pull requests are welcome. For anything bigger than a small fix, please open an issue first so we can talk it through. Before sending a pull request, build with `./scripts/build-app.sh` and run the check scripts that touch what you changed.

## License

[MIT](LICENSE). Fillm uses FluidAudio and Cohere Transcribe 2 Nano, both under the Apache License 2.0, and Sparkle, under the MIT License; see [Resources/Acknowledgements.txt](Resources/Acknowledgements.txt).
