# Sports card in Settings — implementation plan

Companion to `docs/superpowers/specs/2026-12-07-sports-settings-design.md`.
Approach 1: one card, one screen of links and switches, "off" hides the entry
and nothing else.

Each task is one commit and leaves the tree green on its own. Every task ends
with `python3 tools/preflight.py <its test files>`; the release gate is
`python3 tools/preflight.py` with no arguments.

## Task 1 — the pref

Files: `lib/utils/constants.dart`, `lib/services/storage_service.dart`,
`lib/services/app_preferences.dart`.

- `AppConstants.keyHideSports = 'vesper_hide_sports'` beside
  `keyHideMultiview`.
- `getHideSports()` / `setHideSports(bool)` and the viewer-scoped key
  convention the file already uses (`_vk(...)`).
- `AppPreferences.hideSports` loaded in `bootstrap` beside `hideMultiview`
  and changed through `setHideSports`, which updates the field, persists and
  notifies.

Tests: new `test/sports_visibility_test.dart` — default false, round-trip
through `StorageService`, and `AppPreferences` notify on change.

## Task 2 — hiding the entry

Files: `lib/widgets/main_navigation_rail.dart`,
`lib/widgets/iptv_bottom_bar.dart`, `lib/screens/tv_home_screen.dart`.

- `MainNavigationRail.build` filters `MainNavigationRail.items` for
  `movies`/`series` today; add `sports` to that predicate.
- `IptvBottomBar.build` conditions its `movies`/`series` entries; add `sports`.
- `TvHomeScreen._openSports()` returns early when
  `context.read<AppPreferences>().hideSports`. Rail, phone bar, library's
  returned destination and `SettingsAction.sports` all call it, so the one
  guard closes every path. Do not run `dart format` over this file.

Tests: `test/sports_visibility_test.dart` grows a rail and a bottom-bar case
(only `test/preview_controls_test.dart` references either widget today, so
the harness is new): each drops the Sports item with `hideSports` set and
keeps it otherwise. `_openSports` is a one-line guard covered by the emulator
pass, since mounting the shell for it would test a great deal of unrelated
navigation.

## Task 3 — the screen and the card

Files: new `lib/screens/settings/sports_settings_screen.dart`,
`lib/screens/settings/settings_menu_screen.dart`,
`lib/l10n/{es,fr,it}.dart`, `test/fixtures/l10n_untranslated.txt`.

- `SportsSettingsScreen` (`SettingsScaffold`): sections and rows as the design
  lists them. Scores, My Teams scores and odds are `TvSwitchListTile`s writing
  `setSportsHideScores`, `setSportsHideMyTeamsScores` and
  `setSportsShowOdds`; card size and its label come from
  `showSportsCardSizeSheet` / `sportsCardSizeLabel` in
  `lib/widgets/sports_header_controls.dart`, which the hub's own option row
  uses too.
- Links push `SportsLeagueManagerScreen`, `SportsTeamsScreen` and a
  `SportsTeamMappingScreen` route.
- `settings_menu_screen.dart`: new `SettingsSection('Sports')` between
  "Your TV" and "Movies & series", one tile "Sports hub", subtitle "Leagues,
  teams, scores and odds".
- Strings: reuse the hub's existing English where it already exists ("Game
  card size", "Show betting odds", "Hide scores"); new ones — "Sports hub",
  "Show the Sports hub", its subtitle, "Leagues", "Teams", "Team channels",
  "Scores & display" — translated in `es/fr/it`. The Teams row opens the
  hub's own favourites view (`favorites: true`), where "Add favorite" walks
  sport → league → team, so following is the first thing on the screen
  rather than a star at the end of a standings row.

Tests: new `test/sports_settings_test.dart` — switches start from storage,
each flip writes its key, the card-size sheet persists, and the three links
push their routes. `l10n_parity_test` covers the strings.

## Task 4 — both surfaces true

Files: `lib/screens/sports_screen.dart` only.

The hub is already `RouteAware` (`sports_screen.dart:137`), subscribed through
`RouteAwareRegion` (`:3171`, `lib/utils/route_observer.dart`) to
`appRouteObserver`, and `didPopNext()` (`:935`) already cancels its
`_returnRefresh` debounce, clears `_covered` and schedules a silent `_load`
350 ms later. That is the hook; no new observer, no lifecycle change.

- Add `_rereadDisplayPrefs()` and call it in the synchronous part of
  `didPopNext()`, before the debounce is scheduled. It re-reads
  `hideScores`, `hideMyTeamsScores`, `showOdds` and `cardSize` and calls
  `setState` only when one differs, so a routine Back does not rebuild the
  event board.
- Then, still in `didPopNext()`, schedule a post-frame check: when `mounted`,
  not `_covered` and `getHideSports()` is true, pop the hub. Post-frame
  because the pop is issued from a navigator callback that is still running.
- The other direction needs nothing: the hub writes storage on every toggle
  and the settings screen reads storage when it builds.

Tests: new `test/sports_settings_refresh_test.dart` mounts the hub under a
pushed route, changes a display pref, pops, and asserts the hub's state
follows; a second case sets `hideSports` and asserts the hub pops.

## Task 5 — docs and the emulator pass

Files: `docs/NOTES.md` (hidden, not disabled — and why the hub's sheets stay),
`README.md` (one line: sports configuration is in Settings too).

Emulator, on the kept-booted `vinoteca-test`:

1. `adb -s emulator-5554 shell ip route`; if there is no default route, toggle
   wifi off and on and confirm with `ping -c 2 8.8.8.8`.
2. Install the built APK and open Settings → Sports. Check the card, the
   switch and the rows on a TV layout, including remote focus order and that
   no row needs a scroll to reach.
3. Turn the hub off: Sports leaves the rail and the phone tab bar; Settings
   still opens. Turn it back on.
4. Flip scores, odds and card size, then open the hub and confirm each took
   effect there. Reopen Settings and confirm the switches still agree.
5. Open the three links and come back with Back.
6. Screenshot the card, the screen and the hub after the changes.

Record in the delivery message what was seen and what was not. No CHANGELOG
line until the release cut, and no release unless it is asked for.
