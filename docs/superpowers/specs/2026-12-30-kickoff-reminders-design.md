# Kickoff reminders for followed teams

Status: design approved by the user in chat 2026-12-30 ("probably just for
saved/favorited teams"). In-app banner only; no notifications or background
work.

## Intent

A viewer who follows teams should not have to remember when their next game
starts. Ten minutes before a game involving a followed team, show one quiet
banner at the top of the app. It works from any screen, never takes over the
current playback, and on TV it never steals focus or remote keys.

This is item #2 in `oppos.md` and builds on the Sports hub, followed teams
(`SportsFollows`) and the existing channel matcher. It adds no provider
integration, notification permission, background scheduler or package.

## Goals

- Alert only for games involving followed teams (saved/favorited teams).
- Show the earliest upcoming game starting within ten minutes, with game title
  and countdown in whole minutes. Move to the next game when the current one
  is dismissed.
- On phones and tablets, offer **Watch** when channel matching already knows a
  channel: open the player, or switch the channel if a player is already
  fullscreen.
- Settings > Sports > **Reminders** switch, default on. Hiding the Sports hub
  suppresses reminders too.
- Stay in-app: no notification permission, no background job, no new
  package.

## Non-goals

- Notifications when the app is closed or in the background.
- Auto-tuning or focus-grabbing actions on TV. A stolen remote arrow is worse
  than a missed action (see the remote-focus note in `docs/NOTES.md`). An
  on-TV OK-to-watch action can be added later if wanted.
- Reminding about leagues or teams the viewer does not follow.
- Pre-match alerts for non-followed teams, "game starting" notifications after
  kickoff, or changing the Sports hub's live/upcoming lists.

## Approaches considered

1. **Local notification + background scheduling** — rejected: needs Android
   notification permission and background work, outside `oppos.md` item #2's
   in-app constraint, and does not exist in the project's current service
   graph.
2. **In-app banner for followed teams, passive on TV, Watch on touch**
   (chosen) — fits the existing root overlay pattern (`LiveResumeHint`),
   reuses the Sports score cache and channel matcher, and cannot interrupt
   playback or remote focus.
3. **In-app banner that grabs TV focus and auto-tunes** — rejected for this
   slice: it would take remote focus/arrow keys from whatever the viewer is
   doing and needs an Undo contract with playback/failover; leave it as a
   later decision.

## Design

### State service

`KickoffReminders` (`lib/services/kickoff_reminders.dart`) is a
`ChangeNotifier` singleton with injectable `clock`, poll `interval` (30 s),
`loadDay` and `findChannel` for tests.

- `start({storage, playlist, epg})` starts the poll timer, clears old session
  state and runs one refresh. `stop()` cancels it and clears state. `main.dart`
  starts it when the app is ready and stops it in `_disposeServices`; app
  resume calls `refreshNow()` so returning from background catches up at once.
- Each refresh checks `!hideSports` and `getSportsKickoffReminders()`, loads
  followed teams fresh, maps them to known leagues with `sportsLeagueById`, and
  calls `SportsService.gamesForDay` for today and (when the 10-minute window
  crosses midnight) tomorrow. Tests inject `loadDay`.
- Selection (`KickoffReminders.selectUpcoming`): `dedupeSportsEvents`, then
  keep only `GameState.pre`, not postponed/cancelled (`statusText` match),
  `follows.involves(game)`, not dismissed this session, and `start` inside
  `(now, now + 10 min]`. Sort by start, then title, then event key.
- Channel matching runs lazily before publishing reminders (bounded by a
  15 s timeout) and caches successful matches per key
  `SportsChannelPicks.eventKey(game)@startMillis`: `SportsChannelMatcher.shared(epg)`,
  `matchChannels` with the preferred Sports playlist, `matcher.prepare`,
  `matchDay([game], SportsChannelPicks.load(storage))`,
  `automaticSportsMatches`, then
  `preferredPlaybackChannel(rows, SportsChannelFilter.all) ?? rows.first`.
  Exceptions, timeouts and null answers are logged without ids, leave the key
  uncached for the next poll, and still show the banner without Watch. Active
  reminders are filtered against dismissals again after every await, so a
  close during an in-flight lookup cannot make the game reappear.
- `dismiss(reminder)` remembers its `key` (fixture + start) for the session,
  removes it from `active`, and prunes dismissed entries older than two hours
  on later refreshes. Concurrent refresh calls join the in-flight check and
  request one more pass.

### Banner overlay

`KickoffBanner` (`lib/widgets/kickoff_banner.dart`) is mounted once in
`MaterialApp.builder`'s root `Stack` beside `PreviewPipLauncher` and
`LiveResumeHint`, and always returns a `Positioned` so the stack cannot
collapse.

- Shows `active.first` as a dark top-center card with the sport icon, game
  title and countdown (`Kicks off in {minutes} min`, or
  `Starts in {minutes} min` for field events; `Kicks off now` at zero).
  Rebuilds the countdown every 5 s while visible. Backgrounding or hiding the
  app pauses the show timer and hides the banner without dismissing the game;
  resuming starts a fresh display window if the reminder is still active.
- Each game gets 15 s on screen, then `dismiss` marks it seen and the next
  reminder (if any) takes its place. A keyed timer does not reset when the
  channel arrives or unrelated rebuilds happen.
- Touch devices: close button, plus **Watch** when a channel is known. Watch
  dismisses the reminder, then calls the root callback: if
  `PlaybackService.isFullscreenActive`, switch the current player with
  `playback.play(channel)`; otherwise `PlayerScreen.open(navigator, channel,
  game: reminder.game)` from the root navigator.
- TV (`isTelevision`): no buttons, no focus request, no auto-tune. The banner
  is informational only, and hides after 15 s.
- Hidden when `prefs.hideSports` or the setting is off; the service also
  publishes nothing in those cases. `MultiviewScreen.active` (a static
  `ValueNotifier<bool>` tracked by mounted Multiview routes) suspends the
  banner without counting as shown or dismissed, avoiding a Player route
  pushed over live Multiview tiles.

### Setting

`AppConstants.keySportsKickoffReminders = 'vesper_sports_kickoff_reminders'`,
per viewer through `_vk`, default on via
`StorageService.getSportsKickoffReminders()/setSportsKickoffReminders(bool)`.
`SportsSettingsScreen` adds a **Reminders** section with a switch
(`ValueKey('sports-kickoff-reminders-switch')`) whose subtitle says
"Show a banner 10 minutes before your teams play."; toggling calls
`KickoffReminders.instance.refreshNow()`. The service is the single owner of
this switch (it clears or reloads the banner itself); `main.dart` only passes
the observable `hideSports` pref as `hidden`, so a MaterialApp rebuild with
the setting off cannot leave the banner hidden after it is turned back on.

### Strings and docs

New English strings are translated in `lib/l10n/{es,fr,it}.dart`: `Reminders`,
`Kickoff reminders`, `Show a banner 10 minutes before your teams play.`,
`Kicks off in {minutes} min`, `Starts in {minutes} min`, `Kicks off now`,
`Watch`. README documents the feature; `docs/NOTES.md` records the decisions,
limits and test coverage.

## Limits and follow-ups

- No reminder while the app is closed or backgrounded; the poll pauses when
  app lifecycle is not resumed.
- A game that comes due while Multiview is open waits until Multiview closes
  (if still upcoming); otherwise no banner.
- `SportsService.gamesForDay` can serve a cache entry up to about 50 s old
  near kickoff, so provider schedule changes follow its usual refresh timing.
- Channel lookup uses the same matcher and preferred playlist as the Sports
  hub; a game with no matched channel shows the banner without Watch.
- TV OK-to-watch/auto-tune is intentionally left for later.

## Tests

- `test/kickoff_reminders_test.dart`: 10-minute selection incl. followed-only
  teams, postponed/live/final/started exclusions, followed-league fetch,
  channel cache, midnight day rollover, session dismissal, disabled/hidden/no
  follows no-op, null-channel retry, dismissal during an in-flight lookup,
  channel failure retry.
- `test/kickoff_banner_test.dart`: countdown, Watch callback and dismissal,
  TV passivity, close advancing to the next game, auto-hide staying dismissed,
  hidden hub/Multiview suspend without dismissal, background pause/resume,
  5 s countdown refresh.
- `test/sports_settings_test.dart`: default-on switch writes its storage key.
- Not checked on a phone or TV device: visual placement, safe areas and remote
  focus behavior.
