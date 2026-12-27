<!-- What changes for people using the app, in a sentence or two. -->


## Checked

<!-- docs/DEVELOPMENT.md (Performance) explains each point. Where one doesn't apply, say why. -->

- [ ] **What it touches**, how often that runs, and the work it takes away as well as adds
- [ ] **Before and after** on the same input, as release builds: Mac, macOS, runs, usual and worst
- [ ] **When**: first time and again, a much larger input, notch closed, screen locked, feature off
- [ ] **What it costs**: main thread, processor, memory, files, network, helpers, energy
- [ ] **How it ends**: stopped, restarted, too late, permission taken away, error, sleep
- [ ] **What mustn't change**: the result's quality, privacy, keyboard and VoiceOver; a test, or how it was checked by hand
- [ ] **The commit checked**, what may still go wrong, and how to take it back

- [ ] `./scripts/check.sh` passes
- [ ] Looked for ways to make the app lighter
- [ ] No personal data, signing material or paths under a home folder, in the change or in pictures
