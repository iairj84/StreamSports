# A Sports card in Settings

Status: design approved 2026-12-07. Approach 1 of three; "off" hides the
Sports entry and changes nothing else.

## Intent

Sports configuration is only reachable from the Sports hub. Leagues, My Teams
and team-channel mapping are separate routes pushed from that 5,600-line
screen, and scores, odds and card size are switches tucked into its own
sheets. A viewer who is setting the app up from Settings never sees them, and
there is no way to say "I don't use Sports" at all — the tab is always there.

This adds one Sports card to Settings that holds the whole of that
configuration, plus a switch that hides the Sports entry everywhere it is
offered. The hub keeps its own sheets; this is a second door, not a move.

## Goals

- One Sports card in Settings opening one screen with: the hub on/off switch;
  links to Leagues, My Teams and Team channels; and real switches for scores,
  My Teams scores, odds and card size.
- Turning the hub off removes Sports from the TV rail, the phone tab bar and
  every route into the hub, and keeps all sports data.
- Both surfaces stay true: a change made in Settings is visible in the hub
  (and vice versa) without a restart.

## Non-goals

- Reproducing the hub's event list, filters or preview in Settings.
- Deleting or fetching less when the hub is off. Hidden, not disabled: the
  pref stops nothing that already runs, and no scoreboard or guide request
  changes.
- Moving the hub's own sheets into Settings (approach 2, a later decision if
  this one earns it).
- Channel filter, preferred playlist and online extras. Approved scope is
  scores, odds and card size; those three stay in the hub's overflow.
- Mirroring the new pref in `phone_settings.dart` (the phone already sends
  `scores` and `multiview`). Follow-up once the TV switch exists.
- The in-app kickoff banner (#3 in `oppos.md`), which stays its own item.

## Anti-goals

- A settings screen that browses events. It configures; it does not watch.
- Two keys for one setting, or a hub sheet and a Settings switch that can
  disagree.
- "Off" quietly meaning "stop fetching" — the switch's subtitle must say what
  it does not do.

## Constraints

- `SettingsSection` + `TvMenuTile`, like every other section in
  `settings_menu_screen.dart`; `SettingsScaffold` for the page.
- TV focus and 34 px controls come from the shared widgets; no bespoke rows.
- New English strings go into `lib/l10n/{es,fr,it}.dart` or, when left in
  English, into `test/fixtures/l10n_untranslated.txt` — `l10n_parity_test`
  fails otherwise.
- Never run `dart format lib/screens/tv_home_screen.dart`.
- `docs/NOTES.md` records the hidden-not-disabled decision; README gains the
  user-facing line. CHANGELOG only at the release cut.

## Approaches considered

1. **One card, one screen of links and switches** (chosen). Three of the five
   groups are already standalone routes, so Settings links to them; only the
   display switches are new UI, and they write the same `StorageService` keys
   the hub's sheets write.
2. **Move configuration out of the hub into Settings.** Cleaner in the long
   run, but a heavy diff across the hub's sheets, with the hub's widget tests
   behind them. Not now.
3. **Open the hub itself in a "settings" mode.** No duplicated UI, but a
   settings page that behaves like a TV event board is confusing on a remote,
   and the hub is tuned for focus and scrolling.

## The design

### The pref

`AppConstants.keyHideSports = 'vesper_hide_sports'`, beside
`keyHideMultiview`. `StorageService.getHideSports()` defaults false;
`AppPreferences.hideSports` is loaded in `bootstrap` and changed through
`setHideSports(bool)`, which also notifies. Same shape as `hideMultiview`,
which is already read by the rail, the bottom bar and one settings switch.

### Hiding the entry

- `MainNavigationRail.build` already filters `movies` and `series` from
  `MainNavigationRail.items`; add `sports` to that filter.
- `IptvBottomBar.build` already conditions `movies` and `series` items; add
  `sports` the same way.
- `TvHomeScreen._openSports()` returns early when `hideSports` is set. Every
  caller — the rail, the phone bar, the library's returned destination and
  `SettingsAction.sports` — goes through it, so one guard closes all of them.
  The hub's own bottom bar keeps its item; the hub cannot be open while it is
  hidden.

### The screen

`lib/screens/settings/sports_settings_screen.dart`, a `StatefulWidget` reading
`StorageService` directly (the same pattern as `GeneralSettingsScreen`).

**Sports hub**

- "Show the Sports hub" — `hideSports` inverted. The subtitle says the
  leagues, teams and channel picks are kept.

**Follow**

- Leagues — pushes `SportsLeagueManagerScreen`.
- My Teams — pushes `SportsTeamsScreen`.
- Team channels — a `SportsTeamMappingScreen` route (the hub calls
  `showTeamChannelMapping`, which is a route itself).

**Scores & display**

- "Hide scores" — `setSportsHideScores`, inverted like the hub's toggle.
- "Hide scores for my teams" — `setSportsHideMyTeamsScores`.
- "Show betting odds" — `setSportsShowOdds`.
- "Game card size" — `showSportsCardSizeSheet`, the same sheet the hub's
  option row opens, so the sizes and their labels cannot drift apart.

The menu card sits in a new `SettingsSection('Sports')` between "Your TV" and
"Movies & series", subtitle "Leagues, teams, scores and odds".

### Keeping both surfaces true

The hub reads the four display prefs in `initState` only. Settings can be
pushed over the hub on a phone (its bottom bar), so on return the hub must
re-read them; it already observes `appRouteObserver`, so `didPopNext` gains a
re-read of `hideScores`, `hideMyTeamsScores`, `showOdds` and `cardSize`. If
`hideSports` became true while it was covered, the hub pops itself instead of
showing a surface Settings says is gone.

The reverse direction needs nothing: the hub writes storage on every toggle,
and the settings screen reads storage when it builds.

## Testing

- Widget test for the screen: switches start from storage, flipping each
  writes the key, the card-size sheet persists a choice, and the three links
  push their routes.
- Widget tests for visibility: `MainNavigationRail` and `IptvBottomBar` drop
  the Sports item with `hideSports` true; `_openSports` does not push.
- A hub test for the return path: toggling a pref while the hub is covered
  changes the hub's state on pop; `hideSports` pops the hub.
- `l10n_parity_test` for the new strings.
- Emulator on `vinoteca-test`: the card and switch on a TV layout, the rail
  losing and regaining Sports, the three links, and a scores/odds/card-size
  change showing in the hub. Focus order on the remote is the thing host
  tests cannot show.
