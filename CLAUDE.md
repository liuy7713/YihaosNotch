# Working on Yihao's Notch

A macOS notch app (SwiftPM, Swift 6, macOS 15+). README.md is a short
introduction for people new to the app: keep it short, and put how a feature works in
docs/GUIDE.md. docs/DEVELOPMENT.md explains build, release and layout; this file holds the rules
that aren't obvious from the code.

## Every change
- Run `./scripts/check.sh` before committing; it needs no signing.
- `./scripts/build.sh` signs with the local identity, so the user has to click **Allow**
  (not Always Allow) on the "YihaosNotchSigning" dialog. Tell them before each build.
- Commits are authored "Yihao Liu" with the GitHub noreply address set in the repo
  config. Never use another email. No "Co-Authored-By" or other AI attribution lines
  in commit messages, tags, releases or PRs.
- The repo is **public**: never commit `notes/`, `dist/`, screenshots with personal
  data (real events, device names, camera frames), signing material or absolute paths
  under /Users.
- Versions: `scripts/bump-version.sh patch|minor|major`, then `scripts/release.sh`
  (clean tree; it tags), then push the branch and the tag, then
  `scripts/publish-release.sh NOTES.md` (GitHub Release; the notes say what's new in
  words for people using the app). Keep only the latest DMG in `dist/`.
- `notes/` (reviews) is git-ignored on purpose.
- Keep the app light. At the end of every change, and before every release, look for ways to
  make it lighter; docs/DEVELOPMENT.md (Performance) has the budget, how to measure and the
  checklist, which the pull request template repeats.
- The project folder may be in iCloud, which can offload files, git's own included: if git
  or a build says a file is missing or hangs, see whether it's downloaded before repairing.
- GitHub's Mac has an older Xcode than this one may: it refuses some code that compiles here,
  and lacks the newest macOS's API (`#if compiler(…)` as well as `#available`).
- After changing how text or amounts are taken apart or put together, run
  `EVERY_CASE=1 swift test --filter SignTests`: the normal run only takes a sample.
- A release with a new feature people need to learn (a new gesture, a new thing in the
  panel) also teaches it: add a tip and a scene to the tour (`HowToPage` in
  WelcomeView.swift, `NotchDemo`), and raise `AppSettings.welcomeVersion`, so everyone
  who updates sees the tour again at launch (they skip the permissions; first-time
  users get the whole welcome). Small fixes and tweaks don't.

## Invariants
- Nothing asks for a permission at launch or before the welcome is finished. Each
  prompt comes from something the user just did (`CalendarService.start` takes
  `requestingAccess` with no default for this reason).
- Reading Music or Spotify sends Apple events, which prompts: NowPlaying only starts
  after the welcome.
- Only one copy runs (`SingleInstance`). A launch with arguments is exempt, so always
  start test copies with at least one development flag (e.g. `-welcomeCompleted 1` or
  `--preview-open`), or they'll take over from or defer to the user's installed app.
- Stop test copies by PID or exact path, never `pkill -x YihaosNotch`: that also kills
  the user's app.
- Don't click, type or post synthetic key events while the user is using the Mac, and
  don't turn on the camera in tests. Delete screenshots after use.
- A new version must leave settings and saved state so that the previous one can still
  read them: it comes back if the new one doesn't start.
- Tests must never touch EventKit, AVCaptureDevice, Apple events or event taps.
- Tests run at the same time and share `AppSettings.shared`: one that changes it goes in
  `ConvertServiceSuites`, whose tests take turns, and puts the old value back.
- After every `await`, check again what was true before it: the file, the track or the task
  may be another by then.
- The signing identity lives in `~/.yihaos-notch/signing`, never in the project. Never
  create a new one (every permission would have to be granted again); restore the
  backup with `make-signing-identity.sh --restore`. Never run `security
  show-keychain-info` or `set-keychain-settings` on the signing keychain.
