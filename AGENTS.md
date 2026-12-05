# StreamSports agent guide

## Project

StreamSports is a free Android IPTV player (phones, TV boxes, Android TV): live TV with a guide, sports events with channel matching, replays and highlights, movies and series, multiview. Bring your own M3U, Xtream or Stalker playlist; the app ships no channels or subscriptions.

Stack: Flutter/Dart, provider state, sqflite catalog/EPG, a video_player_android fork vendored in third_party/. One ARM/arm64 APK, released through GitHub.

Env: Flutter 3.47.7, JDK 21, Android SDK. Copy `.env.example` to `.env`, `chmod 600 .env`; never pass the whole `.env` to `--dart-define-from-file` (secrets would embed in the app).

```sh
flutter pub get        # keep pubspec.lock; verify with --enforce-lockfile
flutter run
flutter analyze
flutter test --concurrency=1
python3 tools/audit_repository.py
python3 -m unittest discover -s tools/tests
flutter build apk --release --target-platform android-arm,android-arm64  # then tools/audit_apk.py on the APK
python3 tools/cut_release.py --notes-file release-notes.txt  # bump, changelog, build, commit, tag, push, publish
```

## Documentation rules

- README.md covers user-facing features and setup; docs/*.md cover install/development/release detail. Update whichever changed.
- CHANGELOG.md gets a dated line for every change, newest first; create it if missing.
- docs/NOTES.md records design decisions, trade-offs and dead ends (why, not what).
- Commit messages explain why: imperative one-line subject, footer `Generated with Codebuff` + `Co-Authored-By: Codebuff <noreply@codebuff.com>`.

## Skill workflow

- New app or feature: brainstorming, then writing-plans, then executing-plans.
- Bug or failing test: systematic-debugging first.
- UI work: frontend-design for direction, checked with webapp-testing.
- Before saying done: verification-before-completion, then requesting-code-review.
- Before putting a web tool online: security-review.
- Commits: git-commit. Docs work: documentation-writer.

## Verification workflow

- During development run `flutter analyze` and the focused tests for the
  change, plus `tools/audit_repository.py` and the tools unit tests when
  touching `tools/`. `python3 tools/preflight.py <test files>` runs all four
  at once and prints each check's time.
- The gate before a release is `python3 tools/preflight.py` with no test
  files: the analyzer and both audits. The Flutter suite comes from CI's
  shard matrix on the pushed commit, not from the cut (measured in
  docs/NOTES.md).
- The full suite is verified by CI's 4-shard matrix (separate machines,
  about 5 minutes). Do not run the 4 shards in parallel in one checkout:
  measured about 37 minutes wall time with 8 timing/perf flakes on code
  that passes the serial run clean, versus about 22 minutes for one serial
  `flutter test --concurrency=1` run. Run the full suite locally only when
  CI cannot cover the change.
- After anything that publishes - a release cut, a promotion, a `main`
  fast-forward - open the CI run for that exact commit SHA and read every
  job (analyze and all four shards) before the work is called done. Report
  the result in the delivery message; a red run is the agent's to find, not
  the user's to notice. `tools/publish_beta_mirror.py` exposes
  `github_token`, `call` and `API` for `actions/runs?head_sha=<sha>` and
  `actions/runs/<id>/jobs`.
- When a job fails, fetch that job's log, name the test file and the
  assertion, then run that test file serially here. If it passes, rerun the
  failed jobs once with `POST actions/runs/<id>/rerun-failed-jobs` and treat
  a green rerun as one of the flakes above; a second failure is real and is
  fixed before the release is reported as delivered.
- Poll background jobs about every 60 seconds; longer sleeps just add idle
  time after the job already finished.
- Release in as few passes as possible: run `cut_release.py` with
  `--accept-audit-findings` once the only findings are the known
  checkout-path matches. It bumps, builds with the new version pinned, and
  reads the version back out of the APK before publishing, so a build can
  no longer carry an older version under a newer tag. `--skip-build` reuses
  whatever is under `build/` and is refused when that APK names another
  version; if a run stops after bumping, revert with
  `git checkout -- pubspec.yaml CHANGELOG.md` before retrying so the
  version does not bump twice.

## Emulator checks

Keep the `vinoteca-test` AVD booted and ready, and use it as the default way
to see a change working:

```sh
"$ANDROID_HOME/emulator/emulator" -avd vinoteca-test -no-window -no-audio \
  -no-boot-anim -no-snapshot-save -gpu swiftshader_indirect &
adb -s emulator-5554 wait-for-device
adb -s emulator-5554 shell getprop sys.boot_completed   # expect 1
```

- Host tests and CI stay the correctness gate; the emulator answers "does it
  actually do this on a device" for sports passes, startup timing, playback
  and layout. Prefer it over guessing when a change touches runtime
  behaviour, and say in the delivery message what was seen and what was not.
- After boot check `adb shell ip route`. This image sometimes comes up with
  wifi connected but no default route, and then every request in the app
  fails with "The server could not be reached". Turn wifi off and on with
  `cmd wifi set-wifi-enabled disabled` then `enabled`; confirm with
  `ping -c 2 8.8.8.8`.
- `adb root` works on this (google_apis) image, so app data can be seeded:
  pull `shared_prefs/FlutterSharedPreferences.xml`, patch it, push it back
  and restore the app's uid/gid. On Windows, prefix `/data/...` arguments
  with `MSYS2_ARG_CONV_EXCL='*'` or Git Bash rewrites them as local paths.
- Profile builds carry the timing logs: `flutter build apk --profile
  --dart-define=IPTV_PROFILE_SPORTS=true`, then
  `adb logcat -s flutter:V | grep IPTV_SPORTS`. Compare like for like - the
  same tap timing and catalogue either side - and report numbers, not
  impressions.
- A throwaway M3U + XMLTV served from the host makes pass timings
  reproducible without a provider login; reach it with `adb reverse
  tcp:8099 tcp:8099` rather than the emulator's NAT address. Never put
  provider credentials in the repository, a commit or a log line.

## Release definitions (binding)

These are the meanings used in this repository; do not reinterpret them as a
local-only Git action.

- **"Commit" / "commit to" / "cut and release"** = full delivery, not just
  `git commit`: commit the change, bump the patch version and build number, add
  the CHANGELOG entry, build the release APK, run `tools/audit_apk.py`, commit
  the release, tag it, push `beta`, publish the versioned prerelease and refresh
  the `beta-latest` mirror. Finish only when the APK is published.
- **"Push beta to main"** = fast-forward `main` to `beta`; it does not publish
  the stable channel.
- **"Promote" / "commit to stable" / "release to stable"** = run
  `tools/promote_stable.py --tag <tag>` to republish the tested APK into
  `stable-latest`, then fast-forward `main`. There is no stable branch commit.
- A narrower request must say so explicitly: **"commit only"**, **"no
  release"**, **"local commit"**, or **"push only"**.

If publishing is blocked by the environment, report the blocker instead of
calling the task complete; the change is not delivered until the APK is out.

## Working rules

- Small focused changes, one concern per commit.
- "Commit" means commit and release as defined above. A change that no APK
  carries is not delivered.
- Run analyze and the relevant tests (or a build) before saying done.
- Ask before deleting files or changing dependencies (pubspec.yaml/lock).
- Never commit secrets, keystores, .env, private datasets or build output; scan with Gitleaks before releases.
