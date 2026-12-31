# Yihao's Notch

A quiet companion for the MacBook's notch, and for screens without one, inspired by
[Boring Notch](https://github.com/TheBoredTeam/boring.notch). The notch stays a plain
black notch until it has something to say, and opens into a small panel when you
want it.

<p align="center">
  <img src="docs/images/open-panel.png" width="788"
       alt="The open panel: the song playing with its artwork, a synced lyric line and controls, beside a five-day calendar strip and today's agenda with a Join button">
</p>

## Download and install

**[Download the latest version](https://github.com/liuy7713/YihaosNotch/releases/latest/download/YihaosNotch.dmg)**
(free; a Mac with Apple silicon and macOS 15 or later).

1. Open the downloaded file and drag **Yihao's Notch** into **Applications**.
2. Open it from Applications. macOS says Apple "could not verify" it: click **Done**.
   Not the blue **Move to Bin** (or Move to Trash) button, which is the default and
   deletes the app. The warning is expected: the app isn't notarized by Apple, which
   needs a paid developer account, so macOS can't check who made it.
3. Open **System Settings › Privacy & Security**, scroll down to **Security**, and click
   **Open Anyway** next to "Yihao's Notch" was blocked. Enter your password, then
   click **Open Anyway** once more. (No button? Open the app again and come back: it
   only shows for about an hour.) This step needs an administrator account.
4. The welcome screen does the rest. Every permission is optional and explained.

Only download it from this repository's
[Releases](https://github.com/liuy7713/YihaosNotch/releases) page; copies from
anywhere else aren't mine. Each release lists the file's SHA-256, so you can check
yours with `shasum -a 256 ~/Downloads/YihaosNotch.dmg`.

**Updating:** from version 1.6.0 the app looks for new versions once a day. When one
is out, a small dot appears on the gear in the panel, and Settings offers **Update**:
it downloads the new version, checks it's signed by the same developer, replaces
itself and restarts, with no Open Anyway this time. (If something goes wrong, Settings
says what, and offers to try again or to open this page. Updates installed by a version
later than 1.18.0 are also watched as they start: if macOS can't open the new version, or
it ends straight away, the previous one normally comes back and says so.) On a version
before 1.6.0, download the new one, drag it over the old one in Applications, open it, and
repeat steps 2–3 if macOS says "Not Opened".

## What it does

**Closed**, the notch grows small "wings" either side for whatever matters right now:
the album art and bars of what's playing, a countdown before your next event (which
takes over from music or a timer for the minute before it starts and two after), a
running timer (or Focus or Break, during a Pomodoro), the charger connecting (charging
or just plugged in, and the charger's wattage), your AirPods switching on, or Claude Code
or Codex waiting for you (once connected, below).

<p align="center">
  <img src="docs/images/closed-notch.png" width="475"
       alt="The closed notch with wings: album art and bars for music, a dot and 7m before a meeting, and a running timer">
</p>

<p align="center">
  <img src="docs/images/hover-open.gif" width="788"
       alt="The notch opening from its music wings into the full panel, then closing again">
</p>

**Open** (rest the pointer on the notch, click it, or swipe down on it with two
fingers), it shows the cards below. A click goes to what the notch was showing: a meeting's
row in the agenda, the timer, the files it's holding, or the agent that's waiting. With
anything being converted, or just converted, a button in the header goes back to it.

- **Now Playing** for Music and Spotify: artwork, controls, a scrubber and a synced
  lyric line.
- **Calendar**: a five-day strip you can scroll a week either way, and the agenda for
  the chosen day, with all-day events on one line at the top. Clicking an event shows
  it in Calendar; Zoom, Teams, Meet, Webex, Whereby, Jitsi (meet.jit.si) and FaceTime links
  get a Join button (until the event ends) that opens the meeting, in its app where it has
  one. When today has nothing left, a line says what's next. Settings chooses which
  calendars are shown.
- **Timer**: click the clock in the header, or click the timer's wings while it runs.
  Seven presets and a custom tile (marked ↕): scroll on it to pick from 1 to 180
  minutes, one stop per scroll tick (single minutes to 10, fives to an hour, then
  quarter hours), and click to start; it keeps its value. Past an hour the wings show "1h 30". A finished timer stays in
  the notch until you open it, or for a minute once you're at the Mac. A timer carries on
  after a restart or an update.
- **Pomodoro**, under the timer's tiles: 25 minutes of focus, then a 5 minute break, over
  and over, with a 15 minute break after every four rounds of focus. It moves on by itself,
  with the timer's sound, until you click Stop. The closed notch shows Focus or Break and
  the time left; the open timer shows the round, with Pause, Skip and Stop. If the Mac was
  asleep when a stage ended, the next one starts when it wakes.
- **Keep Awake**: click the cup in the header and the Mac and its screen stay on until you
  click it again. Right-click it for 1, 2 or 5 hours instead. A full, bright cup means it's
  on; the closed notch looks as usual. It carries on after a restart or an update. When the
  time you chose is up, the closed notch shows a cup and "Off" for a moment. A low battery
  doesn't turn it off, so on a MacBook that isn't plugged in, keep an eye on the charge.
  Closing a MacBook's lid, choosing Sleep and locking the screen still work as usual.
- **Codex limits**, if you turn them on in Settings: one small line under the music with how
  much of your plan's five hours is used, when that resets, and how much of the week. Codex
  notes these on your Mac after each reply, so they're as of its last reply here: use on
  another Mac or in the cloud shows once Codex next replies on this one. After a reset the
  line goes until then.
- **Coding agents' sessions**, if you turn them on in Settings: a small counter in the
  header, there only while Claude Code or Codex has a session on this Mac that's working,
  waiting for you or finished in the last hour. Click it to list them in the calendar's
  place, each with its project, its state, how long it has waited and all the tokens it has
  used since it began. That counts the conversation an agent reads again from its cache at
  every step, which is most of it in a long session; rest the pointer on a session to see
  input, output, cache write and cache read apart. Click a session to bring its app
  forward; a finished one then leaves the list. Codex has to be connected (below) to show
  as waiting. Codex doesn't say when an approval is given, so once you've been to it, a
  session says "Asked for approval" until it carries on. A Codex session with nothing new
  for 12 hours leaves the list, even if it's still waiting. Tokens include Claude Code's
  subagents, but not Codex's. The app can't show how much of your Claude plan is left.
- **Camera mirror**: a quick check before a call, with Center Stage (keeps you framed as
  you move) on cameras that have it, such as recent MacBooks' 12 MP camera, toggled from a
  button in the mirror.

<p align="center">
  <img src="docs/images/timer.png" width="788"
       alt="The open panel with a 25-minute timer running: the time left, when it ends, and Pause and plus one minute buttons">
</p>

**Converting files**: drag a file onto the notch and it opens with the formats that
file can become; one click converts. The result goes to Downloads (or next to the
original, or a folder of your choice, in Settings), never replacing anything, with
Show in Finder and Undo, and you can drag it straight out of the notch into an email
or upload: every file it made, or the folder they're in. If some files couldn't be
converted, or a video lost its sound, it says so in amber. It also mentions what was left
out: a GIF's other frames, hidden sheets, or an MKV's other sound tracks, subtitles and
chapters. For five minutes after you've seen it, the last conversion waits in the tray in
the header, to drag, find or dismiss.
Only which files they were is remembered, and not after the app quits. It all happens on
your Mac; nothing is uploaded.

**Collecting and merging files**: the notch holds what you drop until you convert it or
take it out, so you can drop one file, fetch the next from another folder and drop that
too. While it's holding files, the closed notch shows a tray and how many (music, a timer
or a meeting goes first), and the tray button in the open panel switches between them and
the usual cards. Several photos and PDFs show in the order they'll be merged: drag them
into the order you want, scroll sideways when there are many, and click **One PDF**.
A held file can be dragged out again too, into a folder, an email or an upload box: that
makes a copy there, the original stays where it is, and the notch keeps holding it. When
dragging changes the order, pull the file out past the panel's lower edge.
Point at a file and click its ✕ to take it out, or the ✕ in the corner for all of them;
the files themselves are never touched. The first file gives the merged PDF its name and,
with "next to the original" chosen in Settings, its folder; both are shown before you
click. A merge has every page of every file or isn't made at all, and a file that has been
moved, deleted or replaced since you dropped it is pointed out, and nothing is made until
you've clicked **OK**. One that goes, or whose disk is
pulled out, while it's being converted counts as not converted.
Files that couldn't be converted stay held, to try again. Held files are let go when the
app quits.

<p align="center">
  <img src="docs/images/convert.png" width="788"
       alt="A photo dropped on the notch, with buttons to convert it to JPEG, PNG or PDF">
</p>

| Drop | Get |
|---|---|
| Photos (HEIC, JPEG, PNG, WebP, AVIF, RAW and more) | JPEG, PNG, HEIC (a folder of them for a scanned TIFF of several pages), a PDF (several photos make one PDF, with every page of a scanned TIFF), the text in it, or a PNG without its background |
| PDF | PNG or JPEG of each page, its text (read from the pages if it's a scan), a smaller PDF, or a new PDF of the pages you pick; several PDFs merge into one |
| Word, Pages, RTF, OpenDocument, HTML or text | PDF, Word or plain text |
| Markdown | PDF, Word or HTML |
| Video (MOV, MP4, M4V, MKV) | MP4, just its sound as M4A, or a smaller video |
| Audio (MP3, M4A, WAV, FLAC, AIFF) | M4A or WAV |
| Slides (PowerPoint, Keynote, OpenDocument) | PDF, PNG or JPEG of each slide, or PowerPoint (.pptx); needs Microsoft PowerPoint or Keynote |
| Spreadsheets (Excel, Numbers, OpenDocument, CSV) | PDF, Excel (.xlsx) or CSV; needs Microsoft Excel or Numbers, except .xlsx to CSV (without either, a CSV is treated as text) |

**Text** reads the words in a photo, a screenshot or a scanned PDF, in English, Chinese and
the other languages macOS can read, and **Copy text** then puts them on the clipboard. Check
names and numbers: reading a picture isn't perfect. On a bill in very small print, most of a
column of amounts can be missing without a gap to show it, and now and then a £ is still read as a 2. The first time after installing or
updating can take half a minute, while macOS gets ready. **Remove background** keeps the
people, animals or things that stand out in a photo and trims the rest away; when nothing
does (a landscape), it says so. **Smaller video** makes an MP4 (HEVC) of at most 1080p for
sending: in a test, ten seconds of 1080p went from 11 MB to 5, and of 4K from 33 MB to 5. A
video that's small already is left alone.

**Pick pages…**, with one PDF in the notch, makes a new PDF of some of its pages. Type them as
"1, 4-6", in the order you want them, counting from the first page whatever is printed on
it. The original stays as it is. Links to other pages and the PDF's bookmarks aren't
carried over, and a page with boxes to tick keeps its answers but can't be filled in any more.

**Asking about a document**: with one PDF, Word or Pages document, Markdown or text file in the
notch, **Summarise** gives you three short points and **Ask…** answers a question about it, in
your language. Under the answer is the closest line in the file (with its page, in a PDF), to
check it against; it's left out when none has much to do with the question. **Show page** opens
a PDF at that page, with the line marked when it's certain which words they are, and **Copy
line** copies the line with the file's name and page. When it can't find
an answer it says so. It's Apple's own AI, running on your Mac, so nothing is sent anywhere,
and the answers and the file's words are forgotten when you take the file out, when it changes,
or when the app quits. It needs macOS 26 or later and a Mac with Apple Intelligence turned on;
without them the two buttons aren't there. Long files are read in parts, which takes a while
for a summary (it shows how far it is, and **Stop** ends it), and a whole book is too long to
summarise but not to ask about. It's a small AI and can be wrong, so read the line under the
answer: it may say otherwise. When the pages were pictures, check names and numbers too (it
says so). A PDF with a page that can't be read isn't answered about at all. Esc gives the
keyboard back to the app you were in.

Slides and spreadsheets are converted by Microsoft PowerPoint and Excel when you have
them, and otherwise by Apple's Keynote and Numbers (which can't open the
OpenDocument ones). Keynote, Numbers and Pages files always go through their own app.
With Microsoft Word installed, PDF and Word versions of documents are made by Word,
so they look exactly as Word prints them; without it, Pages makes them from Word files
(pictures and page breaks come through), and macOS's own text system makes the rest
(text, fonts and tables come through, the exact page layout doesn't, and it says so when
pictures were left out). macOS
can't create MP3 or WebP files, so those aren't offered. MKV videos are copied into an
MP4 without re-encoding the picture, so it's quick and loses nothing; that works for
H.264 and HEVC video (most MKVs), not VP9 or AV1. 5.1 sound in FLAC or Opus can't be
converted, so those videos come out without sound (and say so). Drop several files, at once or
one after another, to convert them all to the same format; more than five are saved together in one folder, such as
"Converted to JPEG". Files that can't become the same format (photos and videos, say)
have to be converted separately: one that doesn't fit with those already held isn't
added, and the notch says so. Files it can't convert at all
(a ZIP, a folder, a slide show) are still shown until it closes, with a note saying so and, where
there is one, what to do instead, such as the app it needs. The apps work on a copy,
so the original is never touched, and documents you have open in them are left alone;
an app the notch opened quits when it's done. Password-protected files are refused
straight away. CSV comes out as UTF-8 with each sheet (each table, for Numbers files)
as its own file, and values as stored: dates as 2026-11-17, times as 14:30:00,
numbers without currency signs or thousands separators. From a Numbers file, values
come out as Numbers shows them. Location data is removed from
converted photos (an address written in them too) and videos unless you turn that off.
Some drones also write it into a video's subtitles; that isn't removed.

**Coding agents**: connect Claude Code or Codex in Settings › Coding agents, and the
notch says when a session can't go on without you: "Claude · Needs input" for a
permission or a question, "Codex · Needs approval" for an approval (the one thing Codex
reports), or how many are waiting. It works with their desktop apps and in a terminal,
for sessions running on this Mac (not in the cloud). Click it to go to the app; when
several are waiting, the panel opens on them to choose from, with each one's project and
how long it has waited. You answer in the agent itself: the notch has no
Allow or Deny. It goes when the session carries on or when you've been to the app it's
in, and if that app is already in front, after 30 seconds. If several wait in one app, the
others are still there after your first visit. A prompt you answer within a
few seconds never shows. It comes before music and timers, and after a meeting that's
starting.

It also says when one has finished something that took a minute or more, if you're in
another app by then: "Claude · Done". Click it to go there. It goes once you've been to
the app or opened the panel, or after a minute; if you're away from the Mac, that minute
starts when you're back. Claude Code isn't done while its subagents are still working.
Turn it off in Settings › Coding agents.

Connect adds hooks to the agent's own settings (`~/.claude/settings.json`, or
`~/.codex/hooks.json`) beside any you have, and keeps the file as it was next to it, with
`.before-yihaos-notch` on its name. Disconnect takes them out again. (If you've moved
an agent's settings with `CLAUDE_CONFIG_DIR` or `CODEX_HOME`, the app can't find them.) Codex runs new hooks
only once you trust them: in Codex, open Settings › Hooks.

Optionally, the volume and brightness keys show a small indicator in the notch instead
of the macOS pop-up (in the header while the panel is open).

**Clean Keyboard**: right-click the gear in the open panel and choose Clean Keyboard.
After three seconds to lift your hands (Esc or Cancel stops it there), the keyboard,
trackpad and any mouse turn off for 30 seconds (15 seconds or a minute in Settings)
while you wipe them, with the screen lightly dimmed and a countdown in the middle. They
come back on their own. On a MacBook only Touch ID ends it early: pressing it locks the Mac (with
Control, Command or Option held down it's ignored, as those would restart or shut down
without saving). Sleep and closing the lid end it too. Caps Lock can't quite be switched
off: its light may blink, but the app puts it straight back. A key still pressed at the
end (a cloth on Delete, say) doesn't type into your document: your app gets the keyboard
back once it's let go, or after 10 seconds if it's still held. While a password field or Secure Keyboard Entry is on, macOS lets
no app pause the keyboard, so it says so instead of starting, and a password dialog
appearing part-way ends it. It turns input off on its own thread, and a watchdog turns
it back on within a few seconds of the end even if something goes wrong, quitting the
app if it has to.

**Without a notch** (a Mac mini, an iMac, or a MacBook with its lid closed), it lives at
the top centre of your main display. At rest it's a small black lip above the menu bar's
words. What would show in the wings shows in one narrow tab instead, which covers what's
under it in the menu bar while it's there. Start dragging a file anywhere and the lip pops
out a little, then says "Drop to convert" as you get close; the panel opens once you let
go. It stays there over full-screen apps, where music, a running timer and other things that
last leave just the lip, so they don't cover the app's own toolbar or tabs, and an alert goes
back to the lip after a few seconds. The camera
mirror uses a webcam if one is connected (never your iPhone), and the battery only shows on
a Mac that has one. On a MacBook you can turn this off in Settings: **Show on a screen
without a notch**.

It's on one screen at a time: the built-in display when its notch is there, otherwise the
main one. It sits at 0% CPU when idle. A copy that had been running for 42 hours was using
46 MB of memory, as Activity Monitor counts it.

On macOS 26 or later, Settings can make the open panel **Glass** instead of Black: Apple's
Liquid Glass, darkened, with a little of what's behind it showing through. The layout is
the same, and the closed notch stays black to blend with the camera. With Reduce
Transparency or Increase Contrast on, the panel stays black.

Text is at least 4.5:1 against the panel, lyrics included, whatever colour the album art
gives them and, on glass, even over a white window. It follows the Accessibility display
settings: Increase Contrast brightens text, outlines and past events; Differentiate
Without Colour rings today in the calendar; Reduce Motion swaps slides and bounces for
fades. Text sizes are fixed, as the notch has no room to grow.

## Requirements

- A Mac with Apple silicon, with or without a notch. Any notched model and display
  scaling works: sizes are read from the screen. (On an Intel Mac, macOS says the app
  isn't supported.)
- macOS 15 or later.

## Permissions

The welcome screen on first launch asks for each one in turn, with a reason, and any
can be skipped; a skipped one is asked for when its feature is first used.

| Permission | Used for |
|---|---|
| Calendars | Showing your events and meeting links. Read-only. |
| Camera | The mirror. The camera runs only while the mirror is on screen. |
| Automation (Music, Spotify) | Reading what's playing and controlling playback. |
| Automation (Microsoft Word, PowerPoint, Excel; Keynote, Numbers, Pages) | Only when you convert something that app converts: slides, spreadsheets, a Keynote, Numbers or Pages file, or a document with Word (or, without Word, a Word file with Pages). Word and PowerPoint also ask once for access to the folder they work in (`~/Library/Caches/com.yihao.YihaosNotch/Word` or `PowerPoint`). Turn off "Use Microsoft Word for documents" (or "Use Pages for Word documents") in Settings to never ask Word or Pages for documents. |
| Downloads folder | macOS asks the first time a converted file is saved there (or into Desktop or Documents, if you choose those). |
| Data from other apps | macOS asks the first time you drop a file that another app keeps in its own storage (a photo dragged out of WeChat, say). |
| Accessibility (macOS 27.3 and later call it **System & App Protection Override**; 27.0 to 27.2, Device Control and Data Access) | For Clean Keyboard, which turns the keyboard and trackpad off while it runs and lets everything through again when it ends (asked for the first time you choose it; it reads no keys, it only holds them back), and for the optional volume/brightness indicator, which needs to catch those keys before macOS does (off by default). A Magic Keyboard's brightness keys arrive as ordinary key presses (codes 144/145), so with this on, and only while an external keyboard is connected (anything that presents itself as one counts, such as some mouse receivers, security keys or Karabiner's virtual keyboard), the app also sees key presses: on its own thread, reading nothing but the key code and passing every other key straight back. Settings says so too. |

macOS 27.3 warns at length before giving that last one, in the same words for every app that
asks: it lists everything the permission could allow, not what this app does with it. Leave
Clean Keyboard and the volume and brightness indicator alone and it's never asked for;
everything else works without it.

## Privacy

On a screen without a notch, and with converting on, the app notices when the mouse button
goes down and checks, ten times a second until it's let go, whether files are being dragged
and how close the pointer is. It doesn't look at which files until you bring them to the
notch.

Converting files, and summarising or asking about them, happens entirely on your Mac. Only three things go over the network. Lyrics lookups send the title, artist, album
and length of the current track to [LRCLIB](https://lrclib.net), a free lyrics
database; turning off Synced lyrics in Settings stops them. When Spotify is playing,
its album art is downloaded from Spotify's own image servers (the address Spotify
reports). And once a day the app asks GitHub for this repository's latest release,
which sends nothing about you; turning off Check for updates daily stops it, and an
update downloads only when you click Update. There are no analytics. Clean Keyboard
records nothing you press: it only holds input back.

With a coding agent connected, its hooks run a small script on your Mac, which notes a
waiting session's ID, its folder, the time and the app it's in, under
`~/Library/Application Support/YihaosNotch/agents`, and deletes the note when the wait
is over. It notes when a turn began, too, and when one that took a minute or more ended.
For Codex it also notes the turn's ID and a short checksum of what needs approval, to
know when that's done; the command can't be read back from it. Nothing you or the agent
wrote is kept, and nothing is sent anywhere.

With Codex limits turned on, the app reads the end of Codex's newest session files in
`~/.codex/sessions` as the panel opens, and takes only the limits from them. Nothing is kept
or sent. Codex's format for these isn't documented, so an update to Codex could make the line
disappear until the app catches up.

With the list of sessions turned on, the app reads the files Claude Code and Codex keep in
`~/.claude` and `~/.codex`, and the Claude app's own notes of its sessions, while the panel
is open. It takes each session's title, folder, state and token counts, passes over what was
said, and sends nothing; what it took stays in memory only, until you turn the list off.
These formats aren't documented either, so an update to an agent could leave its sessions
out until the app catches up.

Display brightness has no public API, so it's set through Apple's private
DisplayServices framework (as MonitorControl and similar tools do). If that ever stops
working, the brightness keys simply fall back to macOS.

## Using it

Open the app again (from Finder or Spotlight), or click the gear in the open panel, to
show Settings; it has no Dock icon or menu bar item. Settings opens beneath the notch;
its footer has Show Tour… (the welcome's tour and permissions) and Quit. While Settings
or the welcome is open the app shows a Dock icon, so the window gets the keyboard (macOS
won't give it to an app without one) and ⌘, ⌘W and Esc work. ⌘Q closes the window
too rather than quitting, since quitting would silently stop the notch; quit from the
footer, the Dock menu or by right-clicking the gear. On the very first welcome, Esc and
⌘W do nothing, so a stray key can't skip the setup, and the close button only puts it
away: opening the app again brings it back where you left it, until you finish it.

Only one copy runs at a time. Opening a second copy (say, the one on the disk image)
hands over to the running one, unless it's a newer build, in which case the older copy
quits and the newer one starts; if the older copy is converting or cleaning the keyboard,
it finishes first and then opens the newer one. (A copy older than 1.10.5 can't wait like
that, so you're asked before it's quit.) Opening the app again after an update has been dragged over the
running copy restarts it on the new version, once any conversion running then is done. If
something went wrong with the last one, the restart waits until you've closed what the notch
says about it, and until files that couldn't be converted are converted or taken out.

## Uninstall

1. Open the app again to show Settings, click **Disconnect** for any coding agent you
   connected, turn off **Open at login**, and click **Quit**.
2. Drag **Yihao's Notch** from Applications to the Bin.
3. Optionally, to remove its settings and permission grants, run these in Terminal:
   `defaults delete com.yihao.YihaosNotch` and
   `tccutil reset All com.yihao.YihaosNotch`.

## Troubleshooting

- **Nothing appears:** it's on one screen only, the MacBook's own when its notch is there,
  and otherwise the main display. On a MacBook, check that **Show on a screen without a
  notch** is on in Settings.
- **No events, music or camera:** check System Settings › Privacy & Security ›
  Calendars, Camera, or Automation (Music, Spotify), or replay the tour from
  Settings › Show Tour….
- **No lyrics for a song:** LRCLIB doesn't have it, so none show.
- **Codex is connected but never shows:** it skips hooks you haven't trusted. In Codex,
  open Settings › Hooks and trust the ones that mention YihaosNotch.
- **Clean Keyboard says "Typing is protected right now":** a password field is focused
  somewhere, or Terminal's Secure Keyboard Entry is on (Terminal › Secure Keyboard
  Entry); macOS lets no app pause the keyboard then. Close the field or turn it off.
- **The keyboard still seems off after Clean Keyboard:** it can't stay off past the
  countdown; click the window you were typing in. If it ever happens, open an issue with
  the log: `log show --last 10m --predicate 'subsystem == "com.yihao.YihaosNotch" &&
  category == "CleanKeyboard"'`.
- **Brightness indicator stopped after a macOS update:** it relies on a private macOS
  framework (see Privacy); the keys fall back to the normal macOS pop-up.
- **Still stuck?** [Open an issue](https://github.com/liuy7713/YihaosNotch/issues/new/choose)
  with your Mac model, macOS version and the app version (shown in Settings).

## Building from source

[![Check](https://github.com/liuy7713/YihaosNotch/actions/workflows/check.yml/badge.svg?branch=master)](https://github.com/liuy7713/YihaosNotch/actions/workflows/check.yml)

Needs Xcode 26 (Swift 6.2). `./scripts/build.sh --install` builds and installs it;
[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) covers signing, releases, development flags,
tests and the code layout. It's a hobby project: issues and small pull requests are
welcome (run `./scripts/check.sh` first; GitHub runs it on each one too), and replies may take a while.

## Licence

[MIT](LICENSE): use, change and share it freely, keeping the copyright notice. It comes
with no warranty. Lyrics are fetched from [LRCLIB](https://lrclib.net) while the app
runs and belong to their rights holders; none are included here. Not affiliated with
Apple, Spotify or Boring Notch.
