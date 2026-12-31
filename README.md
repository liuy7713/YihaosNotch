# Yihao's Notch

**Your Mac's notch, put to use.** It shows your music, your next meeting and your timers,
and converts the files you drop on it. The rest of the time it's just a black notch.

Free, open source, and at home on Macs without a notch too.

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

The [guide](docs/GUIDE.md) explains each of these in detail.

## Install

1. [Download the app](https://github.com/liuy7713/YihaosNotch/releases/latest/download/YihaosNotch.dmg),
   open the file and drag **Yihao's Notch** into **Applications**.
2. Open it. macOS says Apple "could not verify" it: click **Done**. (The blue **Move to
   Bin** or **Move to Trash** button deletes the app.)
3. Go to **System Settings › Privacy & Security**, scroll down to **Security** and click
   **Open Anyway**. Enter an administrator's password, then click **Open Anyway** once more.
   (No button? Open the app again, then come back.)
4. Follow the welcome screen. Every permission is optional.

**Why the warning?** Apple only checks apps from developers with a paid account, and this
is a free project without one. So only download it from this repository's
[Releases](https://github.com/liuy7713/YihaosNotch/releases) page, where each version lists
a SHA-256 to check your copy against.

You only do this once: after that, the app tells you about new versions and updates itself
when you click **Update** in Settings.

## Privacy

Your files stay on your Mac, and there are no analytics. The app goes online for three
things: lyrics (it sends the song's title, artist, album and length to
[LRCLIB](https://lrclib.net)), Spotify's album art, and a daily check for updates. You can
turn off lyrics and the update check. [More on privacy](docs/GUIDE.md#privacy) and
[permissions](docs/GUIDE.md#permissions).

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
