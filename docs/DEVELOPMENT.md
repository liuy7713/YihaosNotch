# Developing Yihao's Notch

For using the app, see the [README](../README.md) and the [guide](GUIDE.md).

## Build and run

```sh
./scripts/make-signing-identity.sh   # once: a local signing identity and its backup (below)
./scripts/build.sh                   # builds ~/Library/Caches/YihaosNotch/Yihao's Notch.app
./scripts/build.sh --install         # also installs to /Applications and launches it
```

Signing every build with the same identity lets macOS remember the app's permissions
across rebuilds; without it, the build is signed ad hoc and permissions are asked
for again after every rebuild. The identity lives in its own keychain in
`~/.yihaos-notch/signing`, outside the project so it never syncs anywhere. Its password is kept in your login keychain with no trusted apps, so
each build shows a macOS dialog: click **Allow** (not *Always Allow*). That way no
other software can sign as this app and inherit its permissions. Only allow that
dialog right after you've started `./scripts/build.sh` yourself: any program can
trigger it, so one that appears out of the blue should be denied.

Builds use the hardened runtime with only the entitlements in
`Resources/YihaosNotch.entitlements`.

**The identity's backup** is written as it's created (it asks for a passphrase), to
`~/Documents/YihaosNotch-signing-backup-<date>.p12`, so a damaged keychain never costs
you the app's permissions. It's made from the key before it enters the keychain;
afterwards the key can only be exported by typing the keychain's password, which is
never shown, so an identity made before this has the one backup it already has.
Check it once with `./scripts/verify-signing-backup.sh FILE.p12`, which confirms the backup
opens with your passphrase and holds the identity the app is signed with (without a file, it
takes the newest in Documents). Keep the
file and its passphrase in your password manager: together they let anyone sign as
this app. If a build ever reports that the signing keychain didn't unlock,
restore the same identity (every permission keeps working):

```sh
security delete-keychain ~/.yihaos-notch/signing/*.keychain-db && rm -rf ~/.yihaos-notch/signing
./scripts/make-signing-identity.sh --restore ~/path/to/YihaosNotch-signing-backup.p12
```

Only one copy runs at a time (see the [guide](GUIDE.md#settings-quitting-and-second-copies)). A launch with arguments (the
development flags below) is exempt, so a test build runs beside the installed app.

## Releasing

To give the app to someone, build a disk image:

```sh
./scripts/release.sh                 # writes dist/YihaosNotch-<version>.dmg
```

They open it, drag the app into Applications, and the welcome screen takes it from
there: no Terminal, no Xcode. Before each release, raise the version with
`./scripts/bump-version.sh patch|minor|major` (fixes, features, big changes); it also
raises the build number, which macOS and the app use to tell which copy is newer.
`release.sh` only releases a committed tree, runs `scripts/check.sh` first, refuses a
version that's already tagged on another commit, and tags the commit `v<version>`
when it's done (push with `git push origin HEAD v<version>`). Then
`./scripts/publish-release.sh NOTES.md` publishes it as a GitHub Release, with NOTES.md
(what's new, for people using the app) at the top: the image under its
own name and as `YihaosNotch.dmg` (the README's always-latest download link), with
HOW-TO-OPEN.txt and notes giving the SHA-256 and the signing certificate's hash. `--allow-dirty` makes an
untagged trial image. A release is never signed ad hoc: without the signing identity
`release.sh` stops. Next to each image it writes `YihaosNotch-<version>.manifest` (the
commit, version, build, SHA-256 and signer), and `publish-release.sh` publishes only
when the image, the app inside it, that manifest and the tag on GitHub all agree, taking
the notes' checksum and certificate from the image itself rather than the build folder.
It also asks GitHub about its Check: unless that has passed for exactly the tagged commit, on
the push rather than in a pull request, it refuses. `--without-check` is for when GitHub can't
say: it publishes, with a warning, if the answer can't be had, or if the Check hasn't run while
GitHub's status page says that its Actions aren't working. It never passes over a Check that
failed or hasn't finished: fix it, or run it again. The first run asks whether the script may control Finder, which
it uses to lay out the disk image window.

**Reading a crash report.** The program goes out without the names of its own functions, which
are half its size, so a report from someone's Mac shows only addresses (`YihaosNotch 0x1023f9018
0x1020e0000 + 3248152`). `release.sh` keeps what turns them back into names and lines, in
`~/.yihaos-notch/symbols/<version>-<build>-<id>.dSYM` on the Mac that made the release: about
20 MB each, and a release without its own can't be read. The id is the start of the UUID that
the report gives for YihaosNotch under Binary Images. With the two addresses of a line, the
second one after `-l`:

```sh
atos -arch arm64 -o ~/.yihaos-notch/symbols/1.18.0-41-3748BD47.dSYM/Contents/Resources/DWARF/YihaosNotch \
     -l 0x1020e0000 0x1023f9018
```

They hold that Mac's folder names, so they're never published or committed. For your own
builds, `sample` and Instruments also need `~/Library/Caches/YihaosNotch/YihaosNotch.dSYM`,
which the next build replaces.

**Without a Developer ID** (today), the image is signed with the local identity. It
works, but macOS can't verify who made it, so each person allows it once in System
Settings › Privacy & Security › Open Anyway; the script writes `dist/HOW-TO-OPEN.txt`
with those steps to send along.

**With a Developer ID** (Apple Developer Program, $99 a year), the same command signs
the app and image with it and has Apple notarize both, so they open anywhere without a
warning. Once, after installing the "Developer ID Application" certificate from your
developer account, store the notarization credentials (it asks for an app-specific
password, created at account.apple.com):

```sh
xcrun notarytool store-credentials YihaosNotch --apple-id YOU@EXAMPLE.COM --team-id TEAMID
```

Releases signed with a Developer ID are a different identity from your local builds,
so installing one over a local build asks for the permissions again (and vice versa).

### Development flags

Pass these to the built app, e.g. `open ~/Library/Caches/YihaosNotch/Yihao\'s\ Notch.app --args --preview-open`:

| Flag | Effect |
|---|---|
| `--preview-open [SECONDS]` | Opens the panel at launch and keeps it open (for screenshots); with SECONDS, closes it again after that long. |
| `--preview-cycle` | Opens and closes the panel every 1.5 s (for tuning animations). |
| `--preview-timer` | Starts a 25-minute timer and shows the timer view. |
| `--preview-pomodoro` | Starts a Pomodoro and shows the timer view. |
| `--preview-swap` | Flips the right column between calendar and timer every 2 s. |
| `--simulate-notch WxH` | Lays out as if the notch were W×H points, to check other models and display scalings (a 14" ranges from about 140×24 to 225×38). Accepts 60–400 × 16–60. Also works on a Mac without a built-in display. |
| `--simulate-no-notch` | Treats a MacBook's screen as one without a notch: the lip, narrow tabs, and the pop-out while dragging a file. (A Mac without a notch does this anyway.) |
| `--music-idle-seconds N` | Paused music leaves the closed notch after N seconds instead of 120. |
| `--preview-settings` | Opens Settings at launch. |
| `--preview-welcome N` | Shows the welcome screen at page N (0–2), even if it has been finished. |
| `--preview-awake [SECONDS]` | Turns Keep Awake on, for real, for SECONDS if given (then it ends as if its time were up). Look for it in `pmset -g assertions`. With `--demo` it isn't remembered. |
| `--preview-agents` | Shows a made-up Claude Code session waiting for input (add `--demo`, and `--preview-open` for the panel). |
| `--preview-agents-several` | The same with three sessions, to choose from. |
| `--preview-agent-done` | The same, with a session that finished a long task. |
| `--preview-sessions` | Lists made-up Claude Code and Codex sessions in the panel (add `--demo` and `--preview-open`). |
| `-panelLook glass` | Glass for the open panel on macOS 26 (a setting given as an argument, so it isn't saved). |
| `--preview-battery` | Shows a made-up MacBook battery charging in the panel's header, on any Mac. |
| `--preview-hud` | Cycles the volume, brightness, headphone and charging indicators (charging shows the real power state). The real volume and brightness are untouched. |
| `--preview-convert PATH…` | Shows the files as if dropped on the notch together (add `--preview-open` to keep the panel open on it). |
| `--preview-convert-to FORMAT` | With `--preview-convert`, converts the file a second later as if FORMAT's button were clicked. FORMAT is a `ConvertTarget` case: `pdf`, `png`, `jpeg`, `word`, `text`, `powerPoint`, `excel`, `csv`, `cutout`, `smallerVideo`… The result is saved where Settings says (Downloads by default). |
| `--without-office` | Converts as if Microsoft Office weren't installed, so slides, spreadsheets and Word files go to Keynote, Numbers and Pages. |
| `--preview-ask QUESTION` | With `--preview-convert`, asks about that file with a stand-in for Apple's AI, for Macs that don't have it: it answers with the line that matches best, or finds nothing for a question ending in `??`. `""` only opens the box; without QUESTION, use the panel's buttons. |
| `--demo` | Shows made-up content for screenshots: a track with lyrics and artwork drawn in code, and a week of invented events with a meeting on the next quarter hour. Music, Calendar, headphones, the media keys and update checks aren't started, so nothing real appears. Add `--preview-open`, `--preview-timer` or `--preview-convert PATH` for the other scenes. |
| `--demo-meeting` | As `--demo`, with the track paused, so the closed notch counts down to the meeting (add `-eventReminderMinutes 15` if the reminder is set shorter). |
| `--clean-seconds N` | Clean Keyboard runs for N seconds (5 to 60) instead of the Settings length, for quick tests. |
| `--update-feed URL` | Reads the release description from URL (a copy of GitHub's `releases/latest` JSON) instead of GitHub, checks two seconds after launch, and accepts the image from any address; the signature check still applies, so only a build signed with your identity installs. Logs the permission state at launch (category Updater), for checking an update keeps it. |

The README's and the guide's screenshots are taken with `--demo` (plus `-welcomeCompleted N`, N being
`AppSettings.welcomeVersion`, and `-calendarEnabled 1`), capturing only the app's
window (`screencapture -o -l WINDOWID`, the window ID from
`CGWindowListCopyWindowInfo` for the test copy's PID) so the menu bar and desktop stay
out, then placed on a plain background. The opening animation is the same window
recorded with ScreenCaptureKit under `--demo --preview-cycle`, one open-and-close
cycle on a flat background (a gradient bands in a GIF's 256 colours). The dropped photo is a made-up picture too:
screenshots in this public repository must never show real events, tracks, file names
or device names.

The media-key handling and Clean Keyboard (category CleanKeyboard; at debug level
it logs each system key's subtype, which is how the Touch ID button's was found) log
to the unified log:
`log stream --predicate 'subsystem == "com.yihao.YihaosNotch"' --level debug`.

The app icon is drawn in code (`scripts/icon/render-icon.swift`); run
`./scripts/make-icon.sh` after changing it.

### Checks and tests

```sh
./scripts/check.sh   # debug build, tests, plist and script syntax; no signing, about a minute
```

`YIHAOS_NOTCH_SCRATCH=FOLDER` builds somewhere else, for two copies of the project checked
at once. The `MeasureTests`, which hold the big jobs to memory limits, take a minute or more
and so aren't part of it: after changing one of those jobs, run
`MEASURE=1 swift test --no-parallel --filter MeasureTests`.

Some tests go through a long list: every way to write an amount, to hold a photo or to be
stopped. The normal run takes a sample of each, and `EVERY_CASE=1 ./scripts/check.sh` all of
them, to the same limits. `release.sh` does that, and so should whoever changes what one of
them is about. In a test it's `everyCase` (`Eventually.swift`).

Run it before every commit. The tests (`Tests/YihaosNotchTests`, Swift Testing) cover
the pure logic where past bugs landed: what the closed notch shows, lyrics parsing,
meeting links (look-alike domains, redirects, https only), player data, which copy
carries on when two run, and the version bump. Clean Keyboard's rules are kept apart
from the system so they can be tested: which events the tap swallows
(`CleaningPolicy`), when the watchdog steps in (`Watchdog`), and the session's steps,
run against a fake system (`CleanKeyboardSession` with `CleaningSystem`). A real
session is checked by hand, with `--clean-seconds 5`. The coding agents' hook script and the
edits to their settings run for real, on folders of their own, never on `~/.claude` or
`~/.codex`. They never touch Calendar, the camera,
Apple events or event taps: those would ask for permissions on Terminal's behalf, or
control the real Music app. Window behaviour is checked by eye with the flags above.

`DrawingTests` draws the main views in their usual states with made-up content, out of
sight, and checks that each draws and isn't blank. To look at the result without the app,
`DRAWINGS=FOLDER swift test --filter DrawingTests` writes every one as a picture. It leaves
out the camera mirror and the welcome's permissions, which start something real as they
appear, and glass.

`APPLE_AI=1 swift test --filter AppleAITests` asks Apple's own on-device model about
made-up documents, through the app's own code. Run it on a Mac with Apple Intelligence
after changing what the model is given or told; without `APPLE_AI`, or without the model,
it's skipped.

GitHub Actions runs the same script on every push to master and every pull request
(`.github/workflows/check.yml`, on a `macos-26` runner with Xcode 26.6 selected through
`DEVELOPER_DIR`). It reads the repository and nothing else: no secrets and no signing,
which stays on the Mac that releases. On CI a failure also prints the full build or test
output, folded under "Full output". Third-party actions are pinned to a commit SHA;
when updating one, pin the new release's commit and keep the version in the comment.
A pull request starts from the last build, and only what changed since is built again; for
that `check.sh` gives each file a time made from its contents, as a checkout gives them all a
new one. Only a build that was finished is saved, whatever the tests then say.

Master, and a pull request that raises the version for a release, are built from nothing, with
every case of the long lists; so is a run started by hand (Actions > Check > Run workflow, on
any branch), for when a saved build is in doubt. `release.sh` does the same once more on the
commit it signs. The usual run's sample is always the same one, so it never sees what's wrong
with the rest: whatever fails in a full run gets a case of its own that every run takes.

A run started by hand can also be on macOS 15, the oldest the app runs on, with the last Xcode
that runs there. It opens the published app too (`scripts/try-launch.sh`: the welcome, the panel,
Settings, a few conversions) and keeps pictures of the screen with the run. Do one before each
release that touches the system's own features. For a test that fails by chance, a run can
repeat the tests, all of them or `only` some, with the processor kept busy or not; at your own
Mac, `ONLY=PATTERN TIMES=10 ./scripts/check.sh` does. A pattern that no test matches is an error. The tests picked that way run together, those
that read web pages too, unlike in a full check on macOS 15 (below).

A test removes the files it makes, also when it fails (`OwnFolder`). The check on GitHub warns
about any that are left.

On GitHub's macOS 26 the tests run two at a time: with more, macOS's reader of web pages runs out
of its ten seconds. The Swift of Xcode 26.3 knows no such limit, so on macOS 15 a full check runs
them one after another (`--no-parallel`), in about 17 minutes: first those that have a web page
read, without a second try, and then all the others. A new test that has one read must be added to
`web_pages` in `check.sh`. What costs most is reading text from pictures, as GitHub's Macs have no
Neural Engine, so a new test of that should read as few pictures as will do.

### Performance

The app sits in the notch all day, so it has a budget. `./scripts/weigh.sh` sets a build
beside it (`release.sh` runs it at the end); a figure over its budget is a warning and a
reason to look, not a reason a release stops.

| What | Budget |
|---|---|
| Processor, notch closed and nothing going on | under 0.1% of one core |
| Memory, after the panel has been used and closed for a minute | under 60 MB |
| Memory during one conversion or reading | a review above 500 MB, whatever the file's length |
| Program | under 6 MB |
| Download | under 3 MB |
| Agent hook, each time it runs | under 30 ms |
| Anything switched off | nothing runs |

`weigh.sh` reads the sizes, the hook's time, and the memory and processor time of a test
copy with made-up content: first with the notch closed, then with the panel open and music
playing, and then the memory left in that copy a minute after the panel has closed. That
takes two and a half minutes, 45 seconds of them with the panel on the screen; it only
happens on the Mac that makes the release. The processor time is the app's own;
what macOS does to put it on the screen is in processes of its own, so even a figure too
small to read doesn't mean that drawing is free. An app that isn't seen draws nothing at all:
when the panel wasn't, as with the display asleep or the screen locked, the script says so and
gives no figure. It doesn't see what helper programs cost either, and a copy it starts has only just
begun: for memory after a day's use, look at the installed app in Activity Monitor. `--jobs` adds
what the big jobs cost, from the `MeasureTests` (`Measure.swift` says how to write one).

**Keep the app light.** At the end of every change, and before every release, look for ways
to make it lighter: work that needn't run, or needn't run so often, and memory, files and
helpers that can be let go sooner.

A change's description goes through this list, saying why where a point doesn't apply (a
change to the docs has no effect on the running app):

1. **What it touches**, how often that runs, and what people get from it. Name the work it
   takes away as well as the work it adds.
2. **Before and after**, on the same input, both as release builds: the Mac, its macOS, how
   many runs, the usual and the worst figure.
3. **When**: the first time and again, an ordinary input and one 10 or 100 times larger, the
   notch closed, the screen locked, the feature switched off. What still runs then, and why.
4. **What it costs**: time on the main thread, processor and wakeups, memory at its peak and
   afterwards, files and temporary space, network, helper programs, energy.
5. **How it ends**: stopped halfway, started again, a result that comes too late, a permission
   taken away, an error, sleep. Its tasks, timers, observers and helpers all end.
6. **What mustn't change**: the quality of the result, privacy, the keyboard and VoiceOver. A
   test, or how it was checked by hand. Nothing is made faster by losing data or skipping a
   safety check.
7. **The commit that was checked**, what may still go wrong, and how to take it back.

To compare two builds:

- Use release builds with the same settings, the same made-up files, and the same power and
  displays. Measure the first run by itself.
- Then at least five runs of each, taking turns. Give the median and the range, and measure
  the unchanged build twice to see how much the figures move by themselves.
- Look at the closed notch, the open panel, and a large job, and at memory a minute and five
  minutes after it. Open and close, or start and stop, 20 times: memory shouldn't keep
  growing.
- Look into any difference that's larger than that noise and about 10%, and comes back when
  measured again. Say so where a figure couldn't be measured.

### Updates that don't start

After an update from Settings, the previous version is kept until the new one has shown that
it starts. Its own program, run once more without a window (`--watch-update`, handled in
`Main` before there's an app), opens the new version and watches it (`UpdateWatcher`). It
isn't a development flag: the app is opened without it.

| What happens | What it does |
|---|---|
| The new version is still answering ten seconds after it finished starting | Deletes the previous version, and ends |
| macOS refuses to open it, or a process of it that was seen has ended without a word, and nothing has run for three seconds | Exchanges the two again, once, and opens the previous version. Settings opens and says so |
| It can't be put back, or the new version's program has been taken away | Moves the previous version to a lasting place and opens it there. Settings says where |
| It was quit, gave way to another copy, hangs, or it can't be told | Changes nothing. It stays ten minutes at most |

"Can't be told" includes a list of processes that couldn't be read, and a process identifier
alone. A copy that gives way isn't a failure, but the one that runs after it is watched too.

The two sides talk through small files in
`~/Library/Application Support/YihaosNotch/update/<bundle identifier>`: `attempt.json`
(`UpdateAttempt`), and in `reports` one for each launch of the new version (`UpdateReport`), so
that two copies never write the same one. What's left of them, the next launch tidies up
(`UpdateArrival`). An update dragged over the app by hand has no previous version to go back
to, so it isn't watched.

A previous version that couldn't be put back is in `Previous Version/<bundle identifier>`
beside it, in a folder of its own with a note of the app it belongs to (`KeptVersions`). It
goes once a later update of that very app has started; nothing else in there is touched.

The log says how each one ended (category Updater).

## Layout

| Path | What |
|---|---|
| `Window/` | Overlay panel, which screen the notch is on (`ScreenLocator`), hover/click/swipe handling, noticing a file drag begin (`FileDragWatcher`, on screens without a notch only) |
| `Core/` | Settings, theme and transitions, notch shape and measurements with or without a hardware notch (`NotchGeometry`), view model (state and live-activity priority), running other programs for a limited time (`Command`) |
| `Views/` | The morphing shape, open panel, compact live activities |
| `Features/NowPlaying` | Music and Spotify via distributed notifications and AppleScript; LRCLIB lyrics |
| `Features/Calendar` | EventKit events, meeting-link detection (Zoom/Teams/Meet/Webex/Whereby/Jitsi/FaceTime) |
| `Features/Battery` | IOKit power-source notifications |
| `Features/Camera` | Mirror; the camera runs only while it's visible |
| `Features/System` | Volume/brightness keys (event tap, opt-in), headphone connection, how long the Mac has been left alone (`SystemIdle`) |
| `Features/Timer` | Countdown timer, opened from the header clock; `Pomodoro` holds the cycle's lengths and order. A running or paused timer is saved, by the clock on the wall, for after a restart |
| `Features/KeepAwake` | The header's cup: one IOKit power assertion that stops the screen, and so the Mac, sleeping by itself; when it ends, and remembering it |
| `Features/Convert` | Files dropped on the notch: which formats each kind can become (`ConvertCatalog`; the ones that change a file rather than its format get a second row of buttons), the conversions (ImageIO, PDFKit, AVFoundation, the text system, and over AppleScript Microsoft Office or, without it, Keynote, Numbers and Pages: `ConvertApp` picks and prepares them, `Office` and `IWork` drive them), Markdown to HTML with Foundation's parser, reading web pages and text files that aren't UTF-8 (`TextDecoding`, which refuses what it can't tell), taking out of a web page whatever would load from the web (`OfflineHTML`, which keeps only what it knows to load nothing), reading text from pictures and cutting out backgrounds with Vision (`TextReading`, one page at a time as macOS 26 can crash with several, `Cutout`; `SecondReading` has a list without a single amount read again in two halves, and keeps one of the two readings whole; a page that kept even one amount stays as it was read, however many it lost; `MisreadPound` looks again at the line of an amount such as 25.00 among others with a £ and without a currency beside it, as macOS takes a £ for a 2 here and there, and changes only that), MP3s put end to end in one file (`JoinedMP3` has macOS read past the first one's note of its own length, and the result says so if a second or more of the sound is still missing, or less where another kind of sound follows), macOS's own exports (`SteadyStart` keeps Stop out of the moment one starts, which would end the app or leave the export hanging), videos at a lower bit rate (`SmallerVideo`), photos as a PDF whose pages go to the disk one at a time (`PDFFile`, which writes the PDF itself, as Core Graphics keeps every picture in memory until the end; with a PDF among them, PDFKit puts the pages together in memory), every photo drawn anew from its pixels in one of macOS's own colour profiles (`Converters.pixels`), so that nothing else in its file can come along, whatever kind of file it is, and made ready two at a time up to 25 megapixels each, and saving without replacing anything (`OutputPlacement`; what's put on another disk is first copied to a private folder there and noted, as only a file's number on its disk tells it from one put in its place: `SavedOutput` claims nothing else, for a drag or for Undo, and Undo leaves what was written to since; `ExclusiveCopy` is for exFAT, FAT and some servers, which can't move a file to a name only if it's free: it makes a new one there, which every disk can, and fills it). macOS says a PDF or a HEIC was written even when the disk filled up: `WholeFile` checks the PDFs it writes for us. `WorkFolder` names the temporary folders that copies of files pass through after the process using them, so that quitting and the next launch remove what's left without touching a running copy's; `ConvertApp.sweep` does the same for the copies the other apps work on, leaving any that were changed since. `ProgressRelay` tells the panel how far it's got, ten times a second at most. `ConvertService` holds dropped files between openings, in merging order; Stop goes back to the formats at once, and what can't be interrupted ends out of sight, saving nothing, while an update waits for it (`isWorking`). `HeldFiles` is the strip they're shown and reordered in. Pages are counted in and taken from a private copy (`FileSnapshot`), so they're all from the version whose pages were counted. `PageSelection` reads "1, 4-6", and `PagePicker` and `PagePanel` are the box it's typed in |
| `Features/Ask` | Summarising a held document or answering questions about it with Apple's on-device model (FoundationModels, macOS 26; linked weakly, as the app runs on 15). `FileText` splits the words into passages and finds the ones about a question by matching words, which needs no model, leaving out nothing but bullets and rules and keeping a minus, "£" or tick on a line of its own with the line it's about; `Figure` knows what belongs to a figure (its sign, brackets, currency, "CR"), so that nothing that takes a text apart, a summary's bullets included, parts them (`SignTests` takes signed amounts in every layout through every step: run it with `EVERY_CASE=1` after changing any of them). The model reads an amount split over lines on one (`Figure.onOneLine`), and as it may still leave a minus out, `SignCheck` compares its reply with the file and puts a note under it, also when the reply has a minus where the file's dash may not be one; `Asker` decides what the model reads (all of it, the passages that match, or part after part) and when there's no answer, and picks the closest line out of what the model was given, always shown as only that, since comparing words can't prove an answer; `FileRevision` ties what was read to the file's exact contents, and `FileSnapshot` is a private copy that stays that version while a PDF is read or a page is shown, even if the file changes and changes back (on the same disk a clone, which takes no room); `AskModel` is the model, or a stand-in in tests; `AskService` follows the held file; `AskPanel` shows it. `ClosestLine` is that line with its place, to copy or look up, and `PageWindow` shows its page, once the file is known to be the one that was read. The line is marked only when its letters and digits stand in one place on the page (`ClosestLine.range`): "non-refundable" over two lines and "nonrefundable" further down read the same, so then the page opens without a mark. While its box is there the notch's panel can take the keyboard (`NotchPanel.takesKeyboard`), without activating the app |
| `Features/CleanKeyboard` | Turning input off for wiping: one HID event tap on its own thread, its rules and watchdog, the session's steps, the overlay, and putting Caps Lock back |
| `Features/Update` | Daily check of GitHub's latest release; installs it by swapping the bundle after checking the image's SHA-256 and that it's signed by the same certificate, then that it runs on this macOS and processor. Settings names what went wrong and offers what helps (`UpdateService.actions`); macOS's disk image tools get a limited time, and what may still be mounted isn't deleted. The first start of an update is watched, see [Updates that don't start](#updates-that-dont-start) |
| `Features/Agents` | Claude Code and Codex waiting for the user. `AgentHooks` adds and removes the hook entries in their settings with jq (part of macOS 15); `AgentHookScript` is the script they run, which keeps one file per waiting agent (the main one or a subagent) in each session; it also notes when a turn began and leaves a `.done` file if it ends a minute or more later; `AgentBoard` decides which to show and for how long; `AgentService` watches the folder and the frontmost app. Changing a Codex entry's command makes Codex ask for trust again; changing the script doesn't. The panel's list of sessions is apart from the hooks: `AgentSessionReader` reads the agents' own files (undocumented, so anything unexpected shows less or nothing), `AgentSession` holds what they come to, and `AgentSessionsService` reads them every two seconds while the panel is open. Only Codex's waiting comes from the hooks: its files don't say |
| `Features/Usage` | Codex's plan limits, read from the `token_count` events in its session files (undocumented, so anything unexpected shows nothing) as the panel opens |
| `Settings/` | Settings window |
| `Onboarding/` | First-launch welcome: what it is, how to open it, permissions one at a time |
