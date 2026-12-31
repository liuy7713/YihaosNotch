# Yihao's Notch

**Your Mac's notch, put to use.** It shows your music, your next meeting and your timers,
and converts the files you drop on it. The rest of the time it's just a black notch.

Hover over or click the notch at the top of the screen to open it. Free, open source, and
at home on Macs without a notch too.

<p align="center">
  <img src="docs/images/open-panel.png" width="788"
       alt="The open panel: the song playing with its artwork, a synced lyric line and controls, beside a five-day calendar strip and today's agenda with a Join button">
</p>

<p align="center">
  <b><a href="https://github.com/liuy7713/YihaosNotch/releases/latest/download/YihaosNotch.dmg">Download for Mac</a></b><br>
  Apple silicon, macOS 15 or later
</p>

## What it does

- **Music:** controls and synced lyrics for Music and Spotify.
- **Calendar:** today's events, a countdown to the next one, and a Join button for calls.
- **Timers:** quick presets and Pomodoro.
- **Files:** drop one to convert it, merge photos and PDFs, or copy the text out of a picture.
- **Documents:** get a summary or ask a question, answered by Apple's AI on your Mac
  (needs macOS 26 and Apple Intelligence).
- **Coding agents:** see when Claude Code or Codex needs you, or is done.
- **Handy extras:** keep your Mac awake, check yourself in the camera, or lock the keyboard
  while you clean it.

<p align="center">
  <img src="docs/images/convert.png" width="788"
       alt="A photo dropped on the notch, with buttons to convert it to JPEG, PNG or PDF">
</p>

The [guide](docs/GUIDE.md) explains each of these in detail, including
[which files it converts and which need another app](docs/GUIDE.md#converting-files), such
as Microsoft Office or Keynote.

## Install

**Before you start:** this app isn't notarized by Apple, so macOS will warn you about it.
Only continue if you trust the source and have checked your download against the
[release page](https://github.com/liuy7713/YihaosNotch/releases/latest), which shows how.

1. [Download the app](https://github.com/liuy7713/YihaosNotch/releases/latest/download/YihaosNotch.dmg),
   open the file and drag **Yihao's Notch** into **Applications**.
2. Open it from Applications. macOS says Apple "could not verify" it: click **Done**. (The
   blue **Move to Bin** or **Move to Trash** button deletes the app.)
3. Go to **System Settings › Privacy & Security** and scroll down to **Security**. Click
   **Open Anyway**, authenticate if asked (as an administrator), and confirm. (No button?
   Open the app again, then come back: it only shows for about an hour.)
4. Follow the welcome screen. Every permission is optional.

These steps are only for the "could not verify" warning. If macOS says the app is damaged or
contains malware, stop and don't open it.

You only do this once: after that, the app tells you about new versions and updates itself
when you click **Update** in Settings.

## Privacy

The app has no analytics. It contacts [LRCLIB](https://lrclib.net) for lyrics (song title,
artist, album and duration), Spotify for artwork and GitHub for updates. You can turn off
lyrics and daily update checks.

Some documents can load external resources while they're converted, read for their text,
summarised or asked about. Only use documents you trust.

More on [privacy](docs/GUIDE.md#privacy) and [permissions](docs/GUIDE.md#permissions).

## Help

- [Something isn't working](docs/GUIDE.md#troubleshooting)
- [Uninstall](docs/GUIDE.md#uninstall)
- [Report a problem or suggest something](https://github.com/liuy7713/YihaosNotch/issues/new/choose)

## For developers

[![Check](https://github.com/liuy7713/YihaosNotch/actions/workflows/check.yml/badge.svg?branch=master)](https://github.com/liuy7713/YihaosNotch/actions/workflows/check.yml)

With Xcode 26, `./scripts/build.sh --install` builds and installs it. See
[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) for the rest. Issues and small pull requests are
welcome, though replies may take a while.

## Licence

[MIT](LICENSE): free to use, change and share, with no warranty. Lyrics come from LRCLIB and
belong to their rights holders. Inspired by
[Boring Notch](https://github.com/TheBoredTeam/boring.notch); not affiliated with it, Apple
or Spotify.
