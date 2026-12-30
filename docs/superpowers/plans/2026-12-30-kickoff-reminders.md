# Kickoff reminders plan (2026-12-30)

Design: `docs/superpowers/specs/2026-12-30-kickoff-reminders-design.md`.

1. Add `lib/services/kickoff_reminders.dart`: `KickoffReminder`,
   `KickoffReminders` lifecycle (`start`/`stop`/`refresh`/`refreshNow`),
   followed-team selection in the 10-minute window, lazy cached channel match
   using the existing matcher and filters, session dismissals, test seams.
2. Add `lib/widgets/kickoff_banner.dart`: root-overlay `Positioned` card,
   countdown, 15 s per-game auto-hide, touch Watch/close, passive TV, suspend
   while hidden or Multiview is open.
3. Wire storage key `vesper_sports_kickoff_reminders` (default true), Settings
   > Sports > Reminders switch, `MultiviewScreen.active`, and `main.dart`
   start/stop/resume + root overlay + Watch callback.
4. Add translations (`es`, `fr`, `it`), README bullet and `docs/NOTES.md`
   section; keep CHANGELOG for the release cut.
5. Add focused tests: `kickoff_reminders_test.dart`,
   `kickoff_banner_test.dart`, and a switch case in `sports_settings_test.dart`;
   run preflight on those plus `l10n_parity_test.dart` and `startup_test.dart`.
6. Audit with `freebuff-auditor`, fix worthwhile findings, re-run checks,
   commit, wait for green feature CI, then cut the next beta release.
