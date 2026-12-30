# Changelog

## 0.2.213 — 30 December 2026

- Kickoff reminders for followed teams: a banner appears at the top of the app 10 minutes before a game involving a team you follow, with the game title and a countdown. Only followed teams trigger it, and it auto-hides after 15 seconds; if several followed games are due, it moves to the next one.
- On phones and tablets, Watch appears when channel matching already knows a channel and opens it (or switches the current fullscreen player). On TV the banner is passive, with no buttons or focus changes, so it never takes remote focus.
- Turn reminders off under Settings > Sports > Reminders (on by default). Hiding the Sports hub suppresses them too, and they stay hidden while Multiview is open.
- In-app only: no notification permission, no background work, and nothing runs while the app is closed or in the background.

## 0.2.212 — 30 December 2026

- Android live TV now restarts the picture by itself when the video decoder stops drawing frames while the sound keeps playing, for example after a provider reconnect while Live TV pause and rewind is on.
- Multiview can now save frames when the box falls behind: silent tiles skip every other frame (or two in three with three or more screens) while the audible tile keeps every frame; streams must be H.264 or HEVC above 40 fps, and keyframes and referenced frames are never dropped. Settings > Playback adds Multiview frame saver (Auto, Always or Off; default Auto); Off disables both the frame saver and automatic lighter copies.
- Multiview now switches one silent live screen above 720p to a known lighter copy from the same channel link, station or provider backup when several tiles drop frames with a full buffer. It uses labels or heights already seen, never probes a stream, never opens an extra provider connection, and tries each channel once per session.
- TV Multiview now matches the display refresh rate to the audible stream (25/50 Hz to 50 Hz, 30/60 Hz and 29.97/59.94 to their 60 Hz mode) at the current resolution, and hands the display back to the TV on exit. This one needs a real TV check.

## 0.2.211 — 22 December 2026

- Android live TV can now pause, rewind and use skip buttons over the one provider connection: while a live channel plays, the app keeps a rolling copy on the device and the player reads that copy instead of holding the download. Settings > Playback adds Live TV pause & rewind (Off, 10, 30 or 60 minutes; default 30) and Skip buttons (5, 10, 15, 30 or 60 seconds; default 10). Applies to progressive MPEG-TS live channels on the main player; HLS, catch-up, VOD and Multiview are unchanged.
- Live TV pause & rewind storage now adapts to the device: the copy takes at most 75% of free space while keeping a 1–2 GB reserve free (still capped at 6 GB), and low storage falls back to memory only. Settings > Playback shows free space, the effective cap, and a recommended window for typical HD (about 13 Mbit/s).

## 0.2.210 — 22 December 2026

- Guide clean-up now removes old guide rows in small steps, so a large guide refresh no longer freezes the app.
- Guide scrolling now builds programme blocks at the side of the screen only when they come into view, and content checks wait while a stream plays so a playlist update cannot stutter the picture.

## 0.2.209 — 20 December 2026

- Android TV Multiview tiles now draw in native video surfaces behind the app instead of through Flutter's shared texture path, to remove the bottleneck that made two 720p streams stutter together. Phones and tablets keep the existing texture path.
- Fixed Fill screens overlap in TV Multiview: a native tile picture now stays inside its own cell. A TV that cannot create a native tile also falls back to the normal texture path instead of showing a black tile.
- Same app behavior as 0.2.207, plus a retry frame when a tile position cannot be sent at first so an idle screen still places its tile. Please test two 720p streams together on the TV.

## 0.2.208 — 20 December 2026

- Android TV Multiview tiles now draw in native video surfaces behind the app instead of through Flutter's shared texture path, to remove the bottleneck that made two 720p streams stutter together. Phones and tablets keep the existing texture path.
- Fixed Fill screens overlap in TV Multiview: a native tile picture now stays inside its own cell. A TV that cannot create a native tile also falls back to the normal texture path instead of showing a black tile.
- Same app behavior as 0.2.207; this build fixes a timing-sensitive test so all checks pass. Please test two 720p streams together on the TV.

## 0.2.207 — 20 December 2026

- Android TV Multiview tiles now draw in native video surfaces behind the app instead of through Flutter's shared texture path, to remove the bottleneck that made two 720p streams stutter together. Phones and tablets keep the existing texture path.
- Fixed Fill screens overlap in TV Multiview: a native tile picture now stays inside its own cell.
- Fixed native tile setup so a TV that cannot create a native tile falls back to the normal texture path instead of showing a black tile.
- On Android TV the app uses a transparent window so tile pictures show through it, and full screen hides the other tiles. Please test two 720p streams together on the TV.

## 0.2.206 — 20 December 2026

- Multiview on Android TV now draws each tile in its own native video surface behind the app instead of through Flutter's shared texture path. This removes the shared render bottleneck that made two 720p streams stutter together.
- Phones and tablets keep the existing texture path.
- On Android TV the app now uses a transparent window so tile pictures show through it, and full screen hides the other tiles. Please test two 720p streams together on the TV.

## 0.2.205 — 19 December 2026

- Multiview two-screen playback now keeps 1080p at the feed's frame rate instead of capping video at 720p and 30 fps; four screens keep the lighter 540p/30 limit.
- Each Multiview tile now buffers up to 32 MB on larger-RAM devices, up from a fixed 16 MB, to hold high-bitrate streams better; small-RAM devices keep 16 MB.

## 0.2.204 — 18 December 2026

- Hourly guide updates now recheck only Sports cards whose guide channels changed, including later programmes and removed listings; the recheck runs quietly and the rest of the board stays checked and stable.
- Checked guide-only events on the Events board: events in a selected guide league appear, while events from hidden or unselected guide leagues stay filtered out. No filter change was needed.

## 0.2.203 — 18 December 2026

- The Sports Hub board and its guide coverage now restore from disk on a cold open in about 240 ms after the screen opens, then recheck in the background instead of running the full guide scan again.
- The saved Sports board is cleared on guide refresh, playlist or day changes, and its expired guide coverage and ended events are pruned on restore.
- Completed per-day Sports Hub channel mappings now follow household sync, so a phone can preload the board and a TV shows those channels at once before its background recheck.
- Sports Hub now matches fixtures by channel name as soon as the channel list is ready, so cards can show their channel without waiting for the guide; the guide fills in the remaining cards and adds guide-only events for today in the background.

## 0.2.202 — 17 December 2026

- Guide preload now reads each channel's current and next programme in one pass, and guide refreshes write rows in larger SQLite batches, so large guides start and update faster.
- Stale sports search titles are pruned only after a guide refresh, not on every launch.
- Sports Hub now reuses the loaded guide map, avoids a duplicate channel index and second discovery scan, and no longer loads old live channels from a library-only playlist. A cold Sports Hub start on the onn 4K Pro dropped from about 58 seconds to about 30 seconds.
- Memory-pressure trims now wait for queued Sports work, so the prepared channel index is kept instead of rebuilt.

## 0.2.201 — 17 December 2026

- A playlist's Live TV, Movies or Series choices no longer reset when its connection details refresh. This fixes a regression in 0.2.200.
- Playlist edits and background connection updates both survive when they happen at the same time.

## 0.2.200 — 17 December 2026

- Restoring a backup or receiving a transfer now applies the restored theme, clock format, language, resume pill and buffering setting at once, without restarting the app.
- The in-app updater now checks the downloaded APK size and SHA-256 checksum before installing it, and refuses a file that does not match.
- A restore or transfer interrupted part-way no longer leaves a mix of old and new settings on the device.
- Editing a playlist no longer loses a connection update (working server, expiry or connection count) that happened at the same time.
- CI now runs the source privacy scan and tool tests on every push, and uses the same Flutter 3.47.7 version as releases.

## 0.2.199 — 17 December 2026

- A team or sports pick added on one TV now reaches the other TVs within about a minute: the app checks every 20 seconds and sends a change after 10 seconds instead of waiting up to 2 minutes.
- A team list added on a TV whose startup sync failed is no longer replaced by the older household list.
- Sports picks and followed teams now apply on a running TV even while a stream plays, and on Check now and when the app returns to the foreground.
- A failed startup sync now retries after 5 seconds instead of waiting for the next check.

## 0.2.198 — 16 December 2026

- Team favorites added on one TV now reach the other TVs. Two sync bugs dropped the new teams before they were uploaded: an older household team list could win over a fresh edit, and an edit made while a sync check was running was never uploaded.

## 0.2.197 — 16 December 2026

- Leagues you show or hide on one TV now reach the other TVs correctly. A league removed on one TV stays removed, and a league added on another TV is kept.
- A TV joining an existing sync takes the household's league list instead of mixing in its own default leagues.

## 0.2.196 — 16 December 2026

- Synced settings now apply to a running TV as soon as nothing is playing, without a restart.
- Synced sports picks, followed teams and sports preferences now update the Sports hub and player scores panel while the app runs.
- While a stream plays, settings and sports picks wait and are applied on the next idle tick, player exit or launch, like playlists.
- Household updates pull from the cursor offline too, and local edits made while a change waits are kept.

## 0.2.195 — 16 December 2026

- A playlist added on one TV now reaches the other TVs without restarting the app:
- Check now on the Sync screen always asks the store and pulls the latest household changes, even when this TV has no edit of its own to send.
- A synced playlist list is written and the playlists reload as soon as nothing is playing, including when a TV joins the sync. While a stream runs, the list waits so playback is not interrupted.
- The Sync screen now says playlists join as soon as nothing is playing, instead of at the next launch.

## 0.2.194 — 16 December 2026

- The Sports hub guide scan builds its title dictionary in one reusable worker instead of spawning a new isolate for every batch, which shortens the first scan of a large guide.
- Guide searches stay exact while the dictionary builds, and a failed encoding worker falls back to local work instead of blocking the scan.

## 0.2.193 — 16 December 2026

- Running TVs now pick up household changes while they stay open: an idle minute asks for changes and downloads nothing when the household is unchanged.
- The sync service no longer writes its database on routine reads, so open TVs cost less.
- Creating a household sync now succeeds or fails as one step, so a failed attempt can be retried instead of leaving a broken sync.
- A slow connection at startup can no longer change settings after the app has started.

## 0.2.192 — 16 December 2026

- This build is ready for the new sync guard: old app versions can still read the household, but cannot replace or delete its settings once the guard is turned on.
- Update one TV with this build before turning on the guard, then update the other TVs when convenient.
- If the sync service asks for a newer app, the Sync screen now says this TV needs an update instead of a generic service error.

## 0.2.191 — 16 December 2026

- Adding a TV to sync no longer lets its old settings overwrite the household.
- Restoring a backup on a synced TV now asks first: stop sync and restore only this TV, or restore and replace the household.
- Sync now merges channel names, EPG overrides, channel links, hidden groups per content type, and per-playlist settings correctly instead of wiping or reverting them.
- Playlist connection details stay on each TV and no longer cause sync conflicts or revert playlist edits.
- A device with an old sync record no longer overwrites newer household settings it has never seen.

## 0.2.190 — 16 December 2026

- Large playlists and TV guides now load much faster: a 50,000-channel playlist and a 168,000-programme guide refresh finish in about a third of the time, and the screen stays responsive while they load.
- The guide database now uses SQLite's WAL mode and larger write batches, so guide updates block the guide less.
- Xtream live channel lists and movie or series categories now decode and build in one background step, which cuts the pause on the main screen.

## 0.2.189 — 14 December 2026

- Any device on your sync can now rename any other device: tap the pencil on a row, type the name, and it shows on every device. Before, only a device could name itself.
- A name you type is kept. The device it belongs to no longer puts its own name back over it, and you can rename it again whenever you want.

## 0.2.188 — 14 December 2026

- The sync screen now lists the devices on your sync by name, not by a code: "Office TV", "Kitchen tablet", "Pixel 8". Each device names itself from Android, and the pencil on your own row lets you type a different name. Other rows are read-only; only their own device writes them.
- A name is sealed on the device, like the rest of the sync, so the sync service stores something it cannot read.
- A sync now holds ten devices instead of four. The app no longer names a number, so the service decides it and the limit can move without an app release.

## 0.2.187 — 12 December 2026

- A club you follow now shows in Sports even when its league is off. Its games appear in My Teams and in the board, and the rest of that league stays out of the way.
- This was the reason a followed ECHL, WHL, AHL or SPHL club never showed: those leagues are off until you add them, so there was nothing to carry the club's games. It works the same for every league now, the NHL included.

## 0.2.186 — 12 December 2026

- The ECHL, WHL, AHL and SPHL now work in the League manager and the team picker exactly like every other league. Add one and you get its games; follow a club and it is a favourite in My Teams; turn it off and it stays off.
- Removed the special rules made for these leagues in the last two betas: a followed club no longer puts its league back on, and there is no longer a separate "off" state, a Remove league command or a hidden row list that only these leagues had.

## 0.2.185 — 12 December 2026

- Turning a league off now sticks. Before this, a club you follow could put its league back on the Sports screen, so ECHL and WHL could not be turned off.
- A league you turn off takes its card, its games and its followed rows with it. Its clubs stay saved, and come back if you turn the league on again.
- A league row's hold menu has a new Remove league action. It turns the league off and also stops following every club of it, so nothing is left behind.

## 0.2.184 — 12 December 2026

- The Add team picker now lists the AHL, ECHL, WHL and SPHL, so you can pick a club from any of them. The clubs carry their logos, as the other hockey clubs do.
- Following a club now keeps its league's games and card on the Sports screen even when the league itself is off.

## 0.2.183 — 12 December 2026

- ECHL, WHL, AHL and SPHL now show real games, with live scores, team lists and league tables, read from the leagues' own stats feed. Tap a team in the table to follow it and get its channels.
- The ECHL, WHL and SPHL stay off until you add them in the League manager. The AHL stays on.

## 0.2.182 — 12 December 2026

- High-A baseball listed no teams in the team panel. A High-A league publishes one table with no divisions, which the reader rejected; it now reads that table, and the panel falls back to the level's own team list. All four minor levels are covered by the test.
- The WHL, ECHL, SPHL, World Juniors, IIHF World Championship and CFL were added to Sports lists without being asked for. They now stay off until you add them in the League manager.

## 0.2.181 — 12 December 2026

- New guide-only leagues: WHL, ECHL, SPHL, World Juniors, IIHF World Championship and the CFL. A broadcast named for one of them is now its own card and finds its own guide slot instead of being labelled AHL.
- Olympic hockey, men's and women's, is a score league in the League manager. It is off by default because it only has games in an Olympic February.
- USL League One is a score league and is on by default.
- Triple-A, Double-A, High-A and Single-A baseball: each day's fixtures and its standings, one table per division, read from the MLB StatsAPI. All four levels are off by default like the other regional feeds; turn them on in the League manager.
- The Australian Baseball League reads the same feed and works as before.

## 0.2.180 — 9 December 2026

- The "switched to …" notice on the player now clears itself after five seconds; press OK on the remote to take the Undo, or tap the notice to close it on a phone.

## 0.2.179 — 8 December 2026

- The "no sound" card now lands ten seconds after the sound stops, not twelve: the extra two-second "is it quiet right now?" check is gone, so one ten-second grace decides it. The boundary is pinned by a test on both sides (9999 ms no, 10000 ms yes).
- On the sports hub, a feed that gets that card now moves to the next recommended feed for the game when no backup channel is configured for it — a configured backup still wins, and the undrawn-picture case takes the same route. The notice says which happened: "no sound" or "no picture".

## 0.2.178 — 8 December 2026

- The "no sound" dead-channel check now names a silent feed after ten seconds instead of twenty, the same grace the picture check uses — a placeholder is silent from its first frame, so there was nothing to wait for. The settings text, the notes and the Spanish, French and Italian translations say ten seconds too.

## 0.2.177 — 8 December 2026

- Channels that draw a black screen and send no sound are now caught as well. The dead-channel check reads the audio the player is actually fed, so a provider placeholder that renders frames while playing silence is named on the player — "No sound from this feed" — instead of sitting there looking healthy. Twenty seconds is the threshold, and a feed whose audio cannot be measured (a passthrough bitstream, or no audio track at all) is never called silent.
- "Report channels that never draw a picture" is now "Report channels that play nothing", since it covers both kinds of dead feed. It still ships off, and the music exemption still only applies while it is on.
- Spanish, French and Italian carry the new text.

## 0.2.176 — 8 December 2026

- Settings → Playback & preferences → Playback now has "Report channels that never draw a picture", off by default: the dead-channel card, its ten-second rule and the automatic switch to a linked backup stop entirely while it is off, for every channel at once.
- "Treat music channels as playing" now only applies while that switch is on; flipping either one re-judges the channel already playing, so nothing waits for the next channel change.
- Spanish, French and Italian carry the new settings text, and the Playback list scrolls to the rest of its rows.

## 0.2.175 — 8 December 2026

- Settings → Playback & preferences → Playback now has "Report channels that never draw a picture", off by default: the dead-channel card, its ten-second rule and the automatic switch to a linked backup stop entirely while it is off, for every channel at once.
- "Treat music channels as playing" now only applies while that switch is on, and flipping either one re-judges the channel already playing, so nothing waits for the next channel change.

## 0.2.174 — 8 December 2026

- A channel that reports itself as playing but never draws a picture is now named on the player ("No picture from this feed") instead of leaving you on black, with Retry and Switch channel; with channel-links automatic failover on, the player moves to the linked backup after ten seconds instead of waiting for a stall.
- Settings → Playback & preferences → Playback has "Treat music channels as playing", off by default: music, radio, hits and FM channels are kept out of that no-picture verdict so a channel that is audio by design is not reported as down.

## 0.2.173 — 7 December 2026

- Settings, Themes no longer claims "eight palettes": the screen holds thirteen, the team colour sets included. The row now says what the page is - palettes and surfaces, from true black to light - instead of counting them.
- Settings, Library preferences now reads "Tabs, content sources and category refresh", which is what that page offers: the Movies and Series tab switches, the way into a playlist's content, and the category refresh. "On-demand browsing" was only an explanation, not something to set.
- Both rows are translated in Spanish, French and Italian.

## 0.2.172 — 7 December 2026

- Settings, Sports, Teams now opens the favourites list with its "Add favorite" button - the same screen the Sports hub's star opens - instead of a league's standings, where following meant finding the star at the end of a row. Pick sport, then league, then team (or athlete, in the sports that rank them).

## 0.2.171 — 7 December 2026

- Settings now has a Sports card: your leagues, My Teams, team channels, scores, betting lines and card size in one place, instead of only inside the Sports hub.
- One switch hides the Sports hub from the TV menu and the phone tab bar. Nothing is deleted: your leagues, teams and channel picks stay saved for when you turn it back on.
- The Sports hub follows those settings when you come back from Settings and when the app resumes, so a change made from your phone shows up without a restart. A hub hidden while you were in Settings closes itself.

## 0.2.170 — 6 December 2026

- Fixed: a playlist refresh could fail outright when the Xtream probe's own saved state could not be read - a cache directory the app cannot open, for instance. The probe is best-effort now: it asks nothing, and the refresh it belongs to carries on.
- The setup screen's team list also stops leaving its requests behind once the screen is gone.

## 0.2.169 — 6 December 2026

- Fixed: an Xtream playlist could still sit a day behind. The 20-minute "has anything changed?" check now asks the panel about one live category at a time and rotates through them, so a channel your provider adds during the day shows up without downloading the whole list, and a category that did move is merged from the answer already in hand.
- A category the panel added, removed or renamed is a different kind of change, so that case still fetches the live list the ordinary way rather than merging into channels the app does not already hold.
- "Update content every" now runs while the app stays open: a 30-minute tick refreshes the playlists whose own interval has passed, instead of the setting quietly meaning "next time you restart". Coming back from the background checks as well.
- The tick never walks a movie or series catalogue and never downloads while something is playing, so a background refresh cannot take the screen or the account's connection allowance away from a stream.
- The page behind the TV's setup code now asks which teams you follow, and the picks arrive with the playlist, so My Teams and the pinned Live Sports category have something to show on the first launch instead of after a trip to Sports.

## 0.2.168 — 5 December 2026

- Fixed: when a launch also updated a playlist, the new 20-minute "has anything changed?" check could download the same playlist a second time a moment later. The check now runs after the launch update, and the update records what it fetched, so a launch costs one download per playlist that needed one.
- The check itself still costs a HEAD request and nothing else when the provider's file has not changed - including for playlists with "Update at startup" off.

## 0.2.167 — 5 December 2026

- "Update at startup" is a switch on each playlist now, instead of one device-wide setting that re-fetched every provider. Turn it on for the playlist that carries your game-day channels and leave the big ones on their own interval.
- If you had the old switch on, every playlist you already have starts with it on; if it was off, they all stay off. A playlist you add from now on starts off, so switching one on is always deliberate.
- A launch refresh still fetches the channel list only, as before. The interval refresh is the one that also updates a playlist's movie and series catalogue.
- The old toggle is gone from Settings > General, and from the page you open on your phone to change settings.

## 0.2.166 — 5 December 2026

- Playlists are now checked for provider-side changes every 20 minutes instead of only on their "Update content every" schedule, so a channel your provider adds during the day - the game-day feeds that are not there at 6am and are by 9am - shows up minutes later rather than at the next scheduled update. The check is a HEAD request for an M3U playlist: no body, a few hundred bytes, and only an actual change triggers the update.
- Panels that do not report a file size or last-modified date are left alone, and their playlists update on their schedule as before rather than being polled blindly.
- Xtream and Stalker playlists keep their interval: those panels only show a new channel inside the full channel list, which is the download itself, so there is nothing cheaper to ask.

## 0.2.165 — 5 December 2026

- "Update content every" now offers 6 hours and 12 hours next to the day options, and a playlist you add starts on 12 hours instead of 3 days. A day can be too long for a provider that reshuffles its categories during the day, and every launch can be too frequent for one that rarely changes; the shorter choices are the middle ground.
- Playlists you already have keep the cadence they had: a saved day interval is read back as the same number of hours, so nothing shifts underneath you.

## 0.2.164 — 5 December 2026

- M3U playlists now have the same "Update content every" setting as Xtream and Stalker playlists, and it does something: once the chosen number of days has passed, the playlist re-fetches itself in the background at launch. No question, no blocking screen, and a failed update keeps what you already have and tries again next time.
- The setting was never actually being read, for any playlist type - which is why the "Update content now?" prompt never appeared on your Xtream playlists. A stale playlist simply stayed stale until you refreshed it by hand. Every playlist now follows its own interval.

## 0.2.163 — 5 December 2026

- Leaving a fullscreen stream no longer hands you back an empty guide. When the category you were watching from no longer matches a row in the guide's own column - a merged column relabels its rows - the return used to land on that blank row and stay there with "No channels found." until you went back and picked the category again. It now lands on the channel that is playing.

## 0.2.162 — 5 December 2026

- Sports event cards on a wide screen no longer draw the overflow stripe over the "what's on that channel now" line: once a game had a suggestion the landscape card was 7 px shorter than its own contents, and is now tall enough for them.

## 0.2.161 — 5 December 2026

- Live games in the Sports hub are named in a fraction of a second instead of after the guide snapshot is built: the early pass that matches on channel names no longer builds and ships a snapshot it is not allowed to score. On a test catalogue of 4,000 channels the first live row appeared in about 55 ms instead of 3.0 s.
- That pass also jumps ahead of the queued startup warm-up, so opening Sports while the app is still preparing no longer waits behind it. Matching results are unchanged: the full pass still builds the snapshot once and a test pins that the early rows are identical.

## 0.2.160 — 5 December 2026

- A guide that failed while every other guide updated is now retried on its own, about 45 minutes later, instead of waiting out the refresh interval: one provider hiccup no longer costs half a day of listings. The retry downloads only the guide that failed - the guides that worked, and the extra gap-filling guides, are left alone.
- The TV guide now says "Updating TV guide…" in its top corner while a refresh is running, including the "Filling guide gaps" phase, so a guide that keeps its old listings while it downloads no longer looks like one that stopped updating.
- A guide row with no listings yet says "Loading guide…" while the first download is still running, rather than showing nothing until it finishes.

## 0.2.159 — 4 December 2026

- The Team mapping exercise now proposes only the teams that actually play: the ones with a fixture in the next three days, plus any team you already mapped, plus any team whose game started last night and is still running. "Show all N teams" brings back the full roster, and Apply all still writes only the rows on screen.
- The exercise reads the four fixture cards it needs at once instead of one after another, so a slow scores provider no longer stalls the screen for four round trips before a single row appears.
- Holding OK on a channel that came from a team mapping now offers "Stop using this team channel": it forgets that team's saved channel, drops it for this game too, and leaves Undo in place so a mis-tap puts the mapping back for every future game.
- Leaving a league while it is still loading can no longer map that league's teams under the next league you open.

## 0.2.158 — 4 December 2026

- While watching a game whose two teams each have a mapped channel, the Scores panel now shows a "Feeds" row with both team feeds and OK on that game switches between them, so a wrong pick can be fixed without leaving playback.
- The fullscreen button on the Sports preview now passes the game to the player, which is what lets the Scores panel know there are two feeds to swap.

## 0.2.157 — 4 December 2026

- A game whose two teams each have a mapped channel no longer shows the home team's feed before you have answered: its card and the preview both say "Two feeds · Choose" until you pick one.
- After you pick, the card keeps naming the feed that is playing instead of falling back to the home team's channel.

## 0.2.156 — 4 December 2026

- When both teams in a game have their own mapped channel, the "Which feed?" answer is now remembered for the session instead of saved as that game's pick, so a later change to the team's channel and the planned in-play feed swap still apply to it.
- Holding OK on such a game now lists both mapped feeds, so the feed can be switched there without leaving the board.

## 0.2.155 — 4 December 2026

- When both teams in a game have their own mapped channel, opening it now asks "Which feed?" instead of silently playing the home team's. The answer is remembered for that game, so later opens go straight in, and a channel that carries both sides or only one mapped side still opens without a question.

## 0.2.154 — 4 December 2026

- A mapped live game is no longer re-scored on reload just because another live game has no answer yet, and its preview and a tap use the channel its card shows while it is unscored.
- A saved Team mapping now shows up as the game's channel without the matcher scoring that game at all, labelled "Team channel" on the card and in the channel picker. A rejected suggestion and a mapping whose channel has left the playlists both still fall back to ordinary matching.

## 0.2.153 — 4 December 2026

- Reloading Sports no longer re-checks games that already have a channel: a saved team, series or game channel counts as answered straight away, so a restart goes to the cards instead of starting the channel search again.
- A board where every game already has a channel also skips the whole-day guide scan that used to run on every visit.

## 0.2.152 — 4 December 2026

- Team names in the saved mappings list stay names: Sports saving its own team names no longer replaces the ones the mapping screen stored, which had put raw team ids back on screen.
- Unfollowing a team still forgets its saved logo, and leaves every other team's name and logo in place.

## 0.2.151 — 4 December 2026

- Team names in the saved mappings list stay names: Sports saving its own team names no longer replaces the ones the mapping screen stored, which had put raw team ids back on screen.

## 0.2.150 — 4 December 2026

- A mapped team channel now shows on the Sports card straight away, before the guide has been read. Mapped cards no longer sit on "Waiting for guide" after a restart.
- The saved mappings list names its teams instead of showing raw team ids, and folds each league behind a single row, so a fully mapped league no longer fills the screen.
- A saved channel that has since left the playlist no longer keeps an empty card on the board.

## 0.2.149 — 4 December 2026

- A mapped team channel now shows on the Sports card straight away, before the guide has been read. Mapped cards no longer sit on "Waiting for guide" after a restart.
- The saved mappings list names its teams instead of showing raw team ids, and folds each league behind a single row, so a fully mapped league no longer fills the screen.

## 0.2.148 — 4 December 2026

- Team mapping: Sports options now opens a screen that proposes the channel named after each team for a whole league, so a dedicated feed like a 49ers channel is used for every game with that team. Review the rows, change or skip any of them, then apply the league at once.
- A mapped team channel always wins over ordinary matching, and the same screen lists every saved mapping and clears a row, a league or the whole list after a confirm that names the counts. Game picks and rejections stay as they were.
- Live, Plus and Feed channels are never proposed as a team's channel: they are a different feed, not another copy of the team's.

## 0.2.147 — 4 December 2026

- TVs that had saved the old built-in sync address move to the new one automatically instead of waiting on a server that no longer exists.

## 0.2.146 — 4 December 2026

- Pairing with the recovery code now works: its QR opens a page that shows the code with a Copy button, and the Join box on the other TV accepts the recovery code as well as the 16-digit code.
- Pasting onto either phone page is forgiving: a whole link, digits with spaces, or text from a camera scan all work.
- Fixed Copy doing nothing on Android phones.
- The built-in sync address no longer carries a personal name.

## 0.2.145 — 4 December 2026

- Sync screen fields now open the keyboard on OK like every other TV field: the server address and join-code fields were missing the TV text-field gate, which could trap D-pad navigation on remotes.

## 0.2.144 — 4 December 2026

- Sync between TVs: favorites, sports picks, channel names and settings now follow the whole household with no account — Settings → Devices & app → Sync between TVs; one TV shows a single-use code, the others join it, and a recovery code is the way back if every TV is replaced.
- Pair with the phone in your pocket instead of typing the 16 digits: scan the shown code to open a page and copy the digits, or choose Pair with phone on the joining TV and send the code from the phone (five minutes, single use, works over mobile data).

## 0.2.143 — 3 December 2026

- Fixed high-confidence Sports matches losing their channels on refresh: when the guide rebinds a game's programmes (slot rollover, retitle), the card now keeps showing its channels while the recheck runs instead of flashing back to pending with nothing on screen.
- A genuinely changed event (different teams or timing on the same slot) still invalidates outright, and an actually-ended programme still withdraws; the recheck after a rebind still runs immediately.

## 0.2.142 — 3 December 2026

- A Sports game matched with high confidence now sticks like a channel you picked yourself: the board leaves it alone for up to six hours while its programme runs instead of rechecking it every few minutes.
- "High confidence" means the same evidence the picker shows as High confidence (guide, channel name, category) plus your saved pick; weaker guesses and games with no channels are still rechecked on the short cycle.
- A programme ending, kick-off, or listing change still ends the match early, and hiding a game or picking a different channel still takes effect immediately.

## 0.2.141 — 3 December 2026

- Provider categories that name plain content now fold into the right folder instead of sitting loose at the root: HOCKEY into Sports, MOVIES into Entertainment, KID'S CORNER into Kids, SPECIAL EVENTS and streams into Live events & PPV, USA and USA LOCALS into US television, plus WWE and March Madness into Sports.
- Anything else is yours to place: hold a category in Live TV and choose File under… to put it in a folder (Sports, Entertainment, Live events & PPV, a region, 24/7, 4K). It is remembered on this device, and File under… > Leave where it is puts it back.
- Merging and StreamSports organisation now work together, so a merged guide is the folded list rather than a raw provider dump. Turn it on in Settings > Playlists & guide > Merge and Organize Playlists (off by default).

## 0.2.140 — 3 December 2026

- Merge and Organize Playlists now always gives you StreamSports' organised list, whatever each playlist's own layout is set to. Organised and merged are no longer mutually exclusive: guides, Sports and Movies arrive as one folded list instead of falling back to raw provider titles when one playlist was left on them.
- Turn it on in Settings > Playlists & guide > Merge and Organize Playlists (off by default). Selecting a merged folder reads the channels from every playlist that carries it.
- Guide regions fold their spellings, so "TV Guide (US)" from one provider and "TV Guide (USA)" from another are one row.
- Fixed: Move to Top on a merged category row did nothing; it now moves the category to the top in every playlist that carries it.

## 0.2.139 — 3 December 2026

- Merge and Organize Playlists now does what it says. With it on, the guide builds one category tree for every playlist: one US guide, one Sports folder, one Movies row, and no playlist headings. Turn it on in Settings > Playlists & guide; it is off by default.
- Guide regions fold their spellings, so a provider's "TV Guide (US)" and another's "TV Guide (USA)" are one row instead of two nearly identical ones.
- Selecting a merged folder reads the channels from every playlist that carries it, so the group really is the merged group.
- Fixed: Move to Top on a merged category row did nothing; it now moves the category to the top in every playlist that carries it.

## 0.2.138 — 3 December 2026

- New: Settings > Playlists & guide > Merge and Organize Playlists. When two playlists both carry USA, Sports and Movies, the guide shows one of each instead of one set per playlist. Turn it off to browse each playlist's own categories separately.
- Titles that look the same now merge even when a provider pads them with invisible characters or extra spacing; anything visibly different still stays apart.
- Fixed: Move to Top on a merged category row did nothing; it now moves the category to the top in every playlist that carries it.

## 0.2.137 — 3 December 2026

- The guide's category column is now one list across your playlists. When two playlists both carry USA, Sports and Movies, you get USA, Sports and Movies — once each — instead of the same three categories twice.
- Opening one of those categories shows that category's channels from every playlist that has it, with the same one-row-per-station collapse, so the group really is the merged group rather than one provider's copy of it.
- A category only one playlist has keeps its own row, and hiding, favouriting or reordering a shared category applies to all the playlists that carry it, so it cannot hide on one and come back from the other.
- Organised folders merge only when every playlist uses them; if one playlist is on raw titles, the merged column lists raw titles.

## 0.2.136 — 3 December 2026

- The guide now lists one row per station, so a channel carried by two playlists is no longer two rows in Live TV. The row shows how many feeds it stands for, and the playlist name on focus is the one that member came from.
- A station's row is chosen once: your preferred playlist's copy when the guide has data for it, otherwise a copy that does have data, because a row with no timeline is the thing a station exists to avoid. Starring the row stars the whole station, and resuming a channel from any copy lands on the station's row; splitting or dismissing the station still brings the other copies back as their own rows.
- Browse one playlist's own channels and nothing is merged: that list is still every channel the provider carries, exactly as before.

## 0.2.135 — 3 December 2026

- Fixes the hang introduced by the station update. On a large account - a few thousand channels that also exist on another playlist - opening Settings > Your TV > Channel links, or the app restoring onto that screen, could stop responding long enough for Android to offer to close it. Working out the stations is now cheap, happens only when you open the Stations screen, and no longer writes thousands of entries to storage on the way.
- The Stations button on Channel links no longer shows a count, because counting them was what forced that work on every visit; the station list itself is built as you scroll it.
- Everything from the previous version still works: Split, Not the same channel and Put back together all survive a catalogue refresh, and a feed that fails or keeps stalling still falls over to its station's other copies.

## 0.2.134 — 3 December 2026

- Stations: the same channel carried by more than one of your playlists is now one station, and the player falls over between its feeds instead of ending the stream. A feed that fails to open, or a stream that keeps stalling, tries the station's other copies before you see an error; a link you set on purpose (ESPN to ESPN2) is still tried first.
- Settings > Your TV > Channel links > Stations lists every station with its feeds and the playlist each came from, so a merge you disagree with is visible and fixable. Split takes one feed out, Not the same channel takes them all apart, and Put back together undoes either — a split or dismissal used to be permanent.
- Splits, dismissals and rejoins are remembered across catalogue refreshes, and playback never bounces between two struggling copies of the same channel.

## 0.2.133 — 2 December 2026

- Settings > Playlists & guide > a playlist now offers three ways it can take part
- in Sports: Match and browse (the default), Sports only, and Off.
- Sports only is new. The playlist's channels still match your games in Sports and
- the Live Sports row, but they are kept out of Live TV, out of the guide's groups
- and out of that playlist's program guide download, so a big provider with a
- rough guide no longer clutters daily browsing while its coverage still finds
- your games. Movies and series from that playlist are untouched, and the playlist
- stays on, so a matched channel still plays.
- Off is the old switch: still browsable and searchable by hand, never suggested.

## 0.2.132 — 2 December 2026

- Sports now finds your channel when the playlist names a match by the two cities
- ("New England vs. Philadelphia") and the scoreboard uses the clubs' full names
- ("New England Revolution", "Philadelphia Union"). Those feeds used to be offered
- only as "Possible · Tournament coverage", and on a channel with no guide data
- the card could end up showing no channel at all. They are recognised by name
- now, and a label that mixes a city with a different club's name is still
- refused.
- Opening Live Sports in the guide no longer reloads the category from scratch.
- It uses the rows the background load already produced and only refreshes once
- they have aged out, so it stops dropping back to "Looking for live games..."
- every time you open it.

## 0.2.131 — 2 December 2026

- Search now sits at the top of the guide bar, above Favorites, Live Sports,
- History and All channels — one press up from the guide you are already
- browsing. It used to be reachable only from the remote's Search key or from
- Settings.
- Live Sports no longer sits on "Looking for live games..." while it works out
- which channel each game is on. The app now loads that category in the
- background once the guide and the sports data have finished their own startup
- work, so opening it finds rows already there. If its rows have aged out by the
- time you open it, it refreshes quietly instead of blanking the list.

## 0.2.130 — 2 December 2026

- Search now sits in the guide bar, under All channels, next to Favorites, Live
- Sports and History — one press from the channels you are already browsing. It
- used to be reachable only from the remote's Search key or from Settings.
- Live Sports no longer sits on "Looking for live games..." while it works out
- which channel each game is on. The app now loads that category in the
- background once the guide and the sports data have finished their own startup
- work, so opening it finds rows already there. If its rows have aged out by the
- time you open it, it refreshes quietly instead of blanking the list.

## 0.2.129 — 2 December 2026

- The Sports hub now gets ready in the background at launch instead of on your
- first visit. It indexes your channels as soon as they load, discovers sport
- events from the guide once the guide has finished its own startup load, and
- fetches the day's fixtures while you are still on Live TV. Opening Sports now
- lands on results instead of starting all of that work.
- Fixed a cold-start trap in the guide: if the cursor was in the guide while the
- category column was still loading, Back did nothing at all — and the press
- after it did the same thing — so the only way out was force-closing the app.
- Back now always moves one column, and Up/Down enter the guide even when it has
- not put the cursor on a row yet.

## 0.2.128 — 1 December 2026

- Sports starts checking channels three seconds after you open it instead of waiting for the whole guide to load first, so a big playlist no longer sits on "Waiting for channel check" for a minute.
- A check that could not read the guide no longer reports every card as checked with no channel. Those events stay pending and are tried again.

## 0.2.127 — 1 December 2026

- Sports now has a 4K sports row that gathers the sports channels out of the provider's 4K and 8K bucket - ESPN 4K, Sky Sports 4K, NBA TV 8K and similar - while the bucket itself stays exactly as it was. Both sizes share one row when the provider has both.

## 0.2.126 — 1 December 2026

- Sports channels and Sports networks are now one folder: the generic sports bundle sits inside Sports networks alongside Sky Sports, TNT Sports, DAZN, ESPN+ and Flo Sports, so Sports no longer lists two rows for the same thing.

## 0.2.125 — 1 December 2026

- The folder that groups Sky Sports, TNT Sports, DAZN, ESPN+ and Flo Sports is now called Sports networks, so it no longer shares its name with the generic Sports channels collection. Two entries in Sports no longer read the same.

## 0.2.124 — 1 December 2026

- US and Canadian playlists now file a plain Football category under American football; Soccer, UK and Arabic Football stay in the renamed Football (soccer) folder, and its channels say so too.
- NCAAF, NCAA Football, College Football, NCAAB and College Basketball now fold into American football and Basketball instead of falling through to a region guide.

## 0.2.123 — 1 December 2026

- Choosing a playlist organisation now shows the organised Live TV folders it would produce, from the categories already on the device, before you commit to it.
- The preview changes nothing and works from the cache; on very large providers it shows the first 400 rows and says so.

## 0.2.122 — 1 December 2026

- Choosing a playlist organisation now shows the organised Live TV folders it would produce, from the categories already on the device, before you commit to it.
- The preview changes nothing and works from the cache; on very large providers it shows the first 400 rows and says so.

## 0.2.121 — 1 December 2026

- Installing an update now sticks: the published APK carries the version it is released as, so 0.2.121 replaces the build your device has been stuck on instead of reinstalling 0.2.118.
- If a device still shows 0.2.118 after installing an earlier update, install this build once and it will report 0.2.121.

## 0.2.120 — 29 November 2026

- Returning to the Sports hub compares its saved matches by a plain revision number, so an internal rebuild cannot trigger a needless channel pass.
- No visible change; a board you return to is reused exactly as before.

## 0.2.119 — 29 November 2026

- Returning to the Sports hub can no longer re-run channel matching just because an internal map was rebuilt: the saved match signature now compares a plain revision number.
- Nothing visible changes; a board you return to is reused exactly as before.

## 0.2.118 — 29 November 2026

- Opening the Sports hub during startup no longer matches the guide twice: the first pass waits for the guide cache to finish loading, so a cold open costs one pass instead of two.
- Scores still appear straight away; only channel matching waits for the guide.

## 0.2.117 — 29 November 2026

- A poll that returns the same scores no longer rebuilds the Sports board or re-reads your saved picks, so a quiet board costs nothing while it is open.
- Channel checking itself is unchanged: a resume still reports the fresh guide scan, and a failed check still says so.

## 0.2.116 — 29 November 2026

- A channel check that failed no longer blinks off and back on every thirty seconds: the background score poll leaves the message until a check actually replaces it.
- A poll that returns the same scores no longer rebuilds the Sports board or re-reads your saved picks, so a quiet board costs nothing while it is open.

## 0.2.115 — 29 November 2026

- Playlist notifications no longer rebuild a merged list of every channel just to compare it, so favourites, score updates and category changes stay cheap on large playlists.
- A catalogue change that does matter - a refresh, a rename, a hidden group, or a playlist losing every channel - still bumps the live revision and reaches the guide and Sports exactly as before.

## 0.2.114 — 29 November 2026

- Every playlist notification no longer rebuilds a merged list of all your channels just to compare it, so favourites, score updates and category changes stay cheap on large playlists.
- A real catalogue change - a refresh, a rename, a hidden group - still bumps the live revision and reaches the guide and Sports exactly as before.

## 0.2.113 — 29 November 2026

- Refreshing a playlist that sends the same channels no longer re-indexes the catalogue or restarts Sports matching: the list already on screen stays in place.
- A refresh that does change channels still replaces them, so renames, removals and new channels reach the guide and Sports exactly as before.

## 0.2.112 — 29 November 2026

- Live cards no longer flash back to a spinner every few minutes: a result that merely ages out is now refreshed in the background, with no channel-check status and no card leaving the Possible filter.
- Live fixtures are still re-checked on their five-minute horizon, so the rotation safety net is unchanged; the board only changes if the new result differs.

## 0.2.111 — 28 November 2026

- Each Xtream playlist's details panel now has a check button beside Active connections that re-reads the count from your provider with a single login request, without updating the playlist or interrupting anything playing.
- A failed check keeps the last known number and reports it, and a panel that does not report the field shows a dash.

## 0.2.110 — 28 November 2026

- The Xtream playlist details now shows how many connections the account had in use at the last update, next to the maximum your provider allows.
- The count is stored with the playlist and refreshed by Refresh playlist, so a stream refused on a one-connection login is easy to explain; panels that do not report it show no row.

## 0.2.109 — 28 November 2026

- Score polls every 30 seconds no longer flip a finished Sports board into its loading state, and no longer erase a failure you are reading.
- The Sports hub keeps its channel index when only the guide changed, so returning after a guide refresh rechecks evidence without re-indexing every channel first.

## 0.2.108 — 28 November 2026

- Switching a playlist between organised and provider layout now always refreshes the live catalogue, even when the stored setting ends up where it started.
- Sports matches are rechecked on their fixture's own horizon rather than every five minutes, so a fixture hours away is no longer rechecked all afternoon.
- A playlist whose visible channel list is replaced or emptied drops stale matched cards, and a day with no matches shows the empty state again.
- Search results refresh when the visible channel list is replaced, and the remote returns focus to the search field.

## 0.2.107 — 28 November 2026

- Sports matches are rechecked on their fixture's own horizon - five minutes while live or about to start, half an hour later today, six hours once over - instead of every five minutes for everything.
- A fixture hours from kick-off is no longer rechecked all afternoon, while a live match still refreshes when its channels rotate.
- A playlist whose visible channel list is replaced or emptied drops its stale matched cards, so a day with no matches shows the empty state again.
- Search results refresh when the visible channel list is replaced, and the remote returns focus to the search field.

## 0.2.106 — 28 November 2026

- A playlist whose visible channel list is replaced or emptied now counts as a catalogue change, so the Sports hub drops stale matched cards instead of showing them.
- The Sports hub shows "No games with a matched channel" again for a day with no matches instead of keeping the previous board.
- Search results refresh when the visible channel list is replaced, and the remote returns focus to the search field.

## 0.2.105 — 28 November 2026

- Guide refreshes no longer mark every Sports match unchecked: an extra guide source starting reports status only instead of publishing new evidence.
- A plain app notification (a favourite, a score, library metadata) no longer looks like a new channel list, so returning to the Sports hub restores its board instead of starting a fresh match pass.
- Channel renames now go through a single field that marks the live catalogue dirty, so an in-place rename anywhere still triggers Sports matching.
- Sports matches are rechecked when their evidence moves - kick-off, fixture end, programme or listing transitions, a stopped programme - rather than every five minutes.

## 0.2.104 — 28 November 2026

- Add a per-playlist "Search in Sports hub" switch, off by default for nobody: every playlist keeps searching until it is turned off.
- A switched-off playlist still feeds browsing, the guide and the hub picker's hand search; only automatic suggestions drop it, and a channel you picked yourself survives.
- Returning to the hub keeps its completed channel matches when the guide has refreshed, rechecking them in the background instead of starting from an empty board.
- Keep four hub snapshots instead of two, so a day or preferred-playlist variant cannot push out the board you were about to return to.

## 0.2.103 — 25 November 2026

- Add five true-black team palettes: Red October (Phillies), Orange Friday (Giants), Philly Special (Eagles), Death Valley (Clemson) and Happy Valley (Penn State).
- Each team accent is lifted only as far as a 4.5:1 focus ring on black needs, so the reds, greens, oranges and purple stay legible at TV distance.
- Theme choice is stored by id; the phone pairing page offers the same five palettes with matching colours.
- A test now locks the stored palette ids, so a future rename cannot silently reset a viewer to Dark grey.

## 0.2.102 — 24 November 2026

- Rebuilt and republished from the restored development machine to verify the release pipeline end to end; no app changes.

## 0.2.101 — 21 November 2026

- Auto-Pair now matches a channel to its provider's "*" copy on the name's
- letters, digits and "+" instead of an exact trailing asterisk, so spacing or
- a different star character in the provider's names no longer leaves the pair
- unlinked ("SPT | ESPN" beside "SPT | ESPN*" links).
- An ambiguous match in another playlist no longer blocks linking to that
- playlist's own backup.

## 0.2.100 — 21 November 2026

- Automatic failover no longer has a half-hour cooldown that let two bad feeds
- take turns: after one switch, both of its channels are left alone until
- playback stops.
- A channel being torn down, reloaded or reconnected can no longer trigger a
- switch from its last buffering update; the stall count is dropped with the
- stream it belonged to.

## 0.2.99 — 21 November 2026

- Channel links can now fail over by themselves: a live channel that stalls
- twice (three seconds or more each) in ten minutes switches to its linked
- backup, with an Undo snackbar naming both channels.
- Off by default. Turn it on in Settings > Your TV > Channel links, beside the
- links it acts on.
- The switch only runs in the fullscreen player, never bounces between two
- feeds within 30 minutes, and leaves Multiview alone.

## 0.2.98 — 21 November 2026

- Auto-Pair Channels now links a channel to its provider's own backup copy in
- the same playlist ("ESPN" to "ESPN *"), not only to the same channel on
- another playlist, so the player's one-press failover works for the common
- duplication layout.
- Only names that differ by the trailing backup marker are paired this way; a
- quality variant such as "ESPN HD" and a second ambiguous backup are left for
- the manual picker, and an exact match in another playlist still wins.

## 0.2.97 — 21 November 2026

- Settings > Your TV > Channel links: point a channel at the feed that should
- replace it. The provider's own backup copy in the same playlist ("ESPN *"
- beside "ESPN") is listed first, and another playlist's copy still works.
- The player's one-press failover button is now reachable: set a link once and
- "Switch to ..." appears beside the playback controls.
- Channel links no longer require a second playlist.

## 0.2.96 — 21 November 2026

- The channel actually airing a game now outranks a league category channel: a
- guide listing naming the fixture ranks above a group that merely matches the
- league, which is what showed "NCAAF 01" for every college football game on the
- board.
- The channel picker offers the game's broadcasters before the league label in
- its search suggestions.

## 0.2.95 — 21 November 2026

- The channel actually airing a game now outranks a league category channel: a
- guide listing naming the fixture ranks above a group that merely matches the
- league, which is what showed "NCAAF 01" for every college football game on the
- board.
- A listed broadcaster keeps its rank when the guide agrees with it, instead of
- being demoted to a plain guide hit by its higher score.
- The channel picker offers the game's broadcasters before the league label in
- its search suggestions.

## 0.2.94 — 21 November 2026

- A transfer whose answer is lost no longer ends at "that device is no longer waiting": after a dropped connection the sender asks the receiving device for the approval it is already holding, and carries on.
- A failed connection now names the OS reason in one short line, so a report says whether the other device is gone or its answer was lost on the way.

## 0.2.93 — 21 November 2026

- A transfer no longer fails after the other device accepted: the approval is kept on the receiving device and collected over short connections, so a locked phone or a dropped Wi-Fi socket no longer ends with "that device is no longer waiting".
- Accepting on the TV and then picking the phone back up finishes the transfer instead of asking for a second attempt.
- The six-digit code, the encryption and the one-use approval are unchanged, and a device still on the previous build transfers as before.

## 0.2.92 — 20 November 2026

- Transfer to another device is usable as soon as the other device answers: the search used to run a fixed ten seconds, so a found device sat disabled behind a spinner.
- The other device is listed by its own name - its Android device name, or its model - instead of every row reading "This device", in the list and in the code prompt.
- Starting a transfer on a device that already ran one no longer leaves a hidden listener behind, which is what made a second attempt fail after a first one worked.
- A failure now says what happened - the other device stopped waiting, did not answer in time, or rejected the request with a status code - instead of one sentence for all three.
- The sender waits longer for the other device to answer, so its decline or code mismatch is shown instead of a timeout.

## 0.2.91 — 20 November 2026

- The update prompt now reaches testers running an early build: an install whose build is newer than the stable mirror is recognised as an early build and follows Early builds on its own, instead of being compared against a stable feed that is always behind it.
- A channel you pick yourself is never changed, and a viewer who never opted in is still never offered a beta.

## 0.2.90 — 20 November 2026

- A favorite college team now counts in every view of its competition: a team saved from the ACC or Big Ten list shows in the full College Football list, and a team saved there shows in the conference list. Before, two favorites could show as one depending on which leagues you had selected.
- The same rule covers Top 25 views and college basketball, and a team id that happens to repeat in another sport is still not treated as your team.

## 0.2.89 — 20 November 2026

- A live channel that stalls now waits for three seconds of video before it resumes, so one dropout is one short pause instead of a loop of micro-stutters.
- Channel changes, seeking and a first start still begin at once, and a Buffering preset, a Live buffer reserve or Gradual mode keeps its own threshold.

## 0.2.88 — 20 November 2026

- The Live Sports guide names the game in its block now: "Manhattan 31 / Miami 52", away first, the winning score in bold, then the clock and who has the ball - instead of "MAN 32-51 * 15:00 * 1st" over a repeated game title that ran past the block.
- The channel label drops its orange score line, so the game's name gets both lines of that narrow column, and the score lives only in the guide.
- A tennis or golf block without a score reads its round and leader instead, and hiding scores leaves the clock on its own.

## 0.2.87 — 20 November 2026

- The Live Sports guide shows the game now: the score sits above the row name, and the block airing right now leads with it - "NU 48-68 · Q3 4:12" - then the game itself, instead of a programme title that only named who was playing.
- Games the guide has no schedule for, tennis included, read as the game and its score instead of "No program data available", and only the current block carries the score, so later programmes are not painted with a score from an hour ago.
- Cutting a release no longer leaves its version bump behind when it stops before its release commit, so a retry starts from the same version instead of refusing a dirty tree.

## 0.2.86 — 20 November 2026

- Live Sports rows are named for the game now: a golf afternoon reads "RSM Classic" instead of "GOLF CHANNEL HD" three times, and the line under it is the game rather than the channel's EPG - "Round 3 · Leader · S. Scheffler · -12", or "BUF 17-14 · Q3 4:12 · 2nd & 7 at NE 32" for a team game. Hiding scores keeps the clock and leaves out the possession line, and the Sunday lead channel keeps its own name because it is a channel and not a fixture.

## 0.2.85 — 20 November 2026

- Releases cut in well under half the time: the release gate no longer reruns the 94 layout and navigation cases locally. CI's four-shard matrix has already run them on the pushed commit, and on the release machine that step was the entire gate (177-182s) while covering nothing the release commit changed.
- Both privacy audits stay in the local gate because CI runs neither of them, and a cut carrying Dart changes CI has not seen still passes the focused tests through the same gate.
- `tools/preflight.py` with no test files now runs the analyzer and both audits alone. It used to start `flutter test` over the whole suite, which is the form the project's own rules forbid in one checkout.
- The layout test suite is split into seven focused files, so its cases run in parallel instead of one 253s file setting the gate.
- `docs/NOTES.md` records the measurements, including why the version bump cannot move after the build: the bump invalidates Flutter's AOT compile, and a release carrying Dart changes pays that compile either way.

## 0.2.84 — 20 November 2026

- The release checks now run at the same time. `tools/preflight.py` starts the analyzer, the focused Flutter tests and both privacy audits together, prints each one's wall time as it finishes and fails with that check's own output; the gate that took 485s in sequence measured 317s.
- `docs/development.md` and `docs/release.md` show the one-pass gate, and `docs/NOTES.md` records the measurements, why the saving comes from overlap rather than parallel `flutter test`, and the next lever (the 253s live-layout test file).

## 0.2.83 — 20 November 2026

- Live TV's groups column gains a pinned Live Sports category above the playlist groups: one row for each live game in your followed leagues and teams, on the channel Sports would start for it, followed teams first.
- It loads when opened and rechecks on every open, says so while it looks, and shows a plain "no live games" line when nothing is on rather than an empty guide.
- Each row carries its game's score under the channel, or the game clock when scores are hidden, and keeps it current while the category is open.
- On NFL Sundays the playlist's own RedZone channel leads the category when it carries one, since that afternoon is on that one channel.

## 0.2.82 — 19 November 2026

- **Fixes**
- Search results are ordered by evidence: your explicit pick, then the card's confident match, then anything that answers what you typed, and only then the card's weak guesses. The previous change put every typed hit above every card channel, which buried a channel you had picked for the event under any channel whose name contained the word.

## 0.2.81 — 19 November 2026

- **Fixes**
- The channel picker now searches the same evidence as the live guide. Typing a network the card names (for example CBSSN) found nothing when the network only appeared in the listing's synopsis, because the picker read programme titles alone; it now reads title and synopsis, as the guide search always has.
- A row the query actually answers now outranks the card's own low-confidence guesses. Searching a network no longer puts an unrelated programme that merely mentions the sport above the service itself.
- **Internal**
- docs/NOTES.md records why the picker reads listings and why seeded evidence sorts below query hits; the day-window fallback stays title-only because it reuses the guide store's title index.

## 0.2.80 — 19 November 2026

- Standings for the leagues that publish their own table (B.League, NPB, KBO, ABL, EASL and both K League divisions) now come from one table instead of a per-provider chain of ifs, so the season rule and the ABL's previous-season retry are declared with the request they belong to. Same requests, same seasons, same tables.
- ESPN's own standings and enrichment pipeline (field hockey, World Rugby, the rugby competitions, NPC, the NCAA soccer polls) stays explicit because it composes rather than dispatches, and MotoGP keeps its own source because a class table needs a season lookup first.

## 0.2.79 — 19 November 2026

- Adding a scoreboard league is one entry in a feed catalogue instead of edits in six switches. lib/services/scoreboard_feeds.dart now declares each provider's request, POST body, size cap, decoding, cache window, schedule strategy and parser; the ESPN parser moved to its own library so sports_service is about fetching and caching only.
- No behaviour change for any league: same feeds, same cache keys, same expiry rules, same parsers. An unknown or newer-build league source still reports as unsupported instead of requesting a path this build cannot score.

## 0.2.78 — 19 November 2026

- AUD-002: the app no longer participates in Android backup, so a provider login cannot be copied to Google's backup transport or a device-to-device migration. Both rule files exclude the whole data set, and SECURITY.md now explains where credentials live and how a configuration moves between devices.
- AUD-003: a failed guide or playlist request no longer publishes the viewer's login. Error text shown in Settings and on the home screen is rebuilt from the provider's host and port, with username/password pairs redacted; provider messages that carry no address, such as an account rejection, read exactly as before.
- AUD-004: an unreadable saved configuration can no longer make the app unlaunchable. Playlist entries that do not decode are skipped instead of failing every launch, and a restore or transfer whose playlist section is unreadable is refused before it replaces a working configuration - as is any payload that tries to write a device-only setting.

## 0.2.77 — 19 November 2026

- AUD-001: device transfer now requires the viewer's approval before applying a bundle, consumes that approval once, resets the handshake after refusal/timeout and closes the listener when the transfer ends. Adds regression coverage for unapproved, replayed, declined and timed-out handshakes.

## 0.2.76 — 19 November 2026

- Add docs/ARCHITECTURE.md: one map of the service graph, storage layers, data flow, build/test commands and beta/stable release flow, linked from the README.

## 0.2.75 — 19 November 2026

- Startup Retry now recovers instead of failing again with a late-initialization error.
- Promoting a beta to stable labels the build from its version tag, so stable devices are offered the promoted APK even when promotion runs from an older checkout.
- CI now analyzes and tests pushes to beta, and the settings navigation test no longer assumes the Multiview row is above the fold.

## 0.2.74 — 19 November 2026

- New Gold Rush appearance theme: true black surfaces with 49ers gold focus and a lifted scarlet for badges, swatches and the phone page's error tone.
- The phone settings and setup pages show Gold Rush as a theme choice and paint themselves in it when the TV already uses it.
- The Themes tile no longer quotes a palette count that goes stale with every new look.

## 0.2.73 — 19 November 2026

- The "Set up from phone" page no longer demands a playlist for a settings change: with every playlist field left blank it sends the theme, surface, clock, scores and update choices alone, and the TV applies them straight away.
- Typing anything in a playlist field still means a playlist, so the full login validation runs and a half-filled provider cannot be silently dropped.
- Either QR code can now change a setting; only a typed playlist adds one.

## 0.2.72 — 19 November 2026

- Settings from phone is its own page: Settings > Settings from phone opens a code that changes the TV's settings and nothing else, so a clock or buffer change no longer asks for a playlist.
- The phone page now covers what a remote makes tedious: theme and surface, clock and language, start-up buffering, live buffer, playback at startup, playlists at startup, picture-in-picture, the resume reminder, the Movies, Series and Multiview rows, hidden scores, and the update channel.
- Both phone forms open on the values the TV has now, so changing one switch leaves every other setting alone.
- Codes appear without waiting for the phone page to load, and changing the update channel no longer keeps the phone on Sending while the app checks the release feed.

## 0.2.71 — 18 November 2026

- The phone page now uses the app's own colours: every palette takes the exact surface, container, outline and accent values the TV's theme builds, and neutrals stay neutral so the accent only marks selection, the primary action and focus.
- Lime black no longer looks like a wireframe on the phone: fields, switches and cards are filled panels with faint hairlines, section labels are tracked caps, the selected chip keeps a ring instead of a fill, and Send is a solid accent button.
- Narrow phones stack the playlist-type chips rather than cutting their labels, the footer sits at the bottom of the sent screen, and the Light palette's selection colour now follows the palette instead of staying Classic blue.

## 0.2.70 — 18 November 2026

- The phone page is now a StreamSports screen instead of a generic web form: it carries the app's name and mark, its Dark grey, OLED, Light, Midnight, Ember, Forest and Lime black palettes, and the Classic, Modern and Stadium Night surfaces, so it matches the TV that showed the code.
- The phone page also picks up the TV's current theme and surface automatically, and choosing a theme or surface in the setup form repaints the page so the choice previews itself before it is sent.
- The playlist form, link box, channel renames and backup transfer were rebuilt on that same set of controls: app-style section labels, settings switches, a pill Send button and a proper sent state.

## 0.2.69 — 18 November 2026

- Set up from phone is now in Settings > Your TV, so a second playlist, a Stalker portal or a later theme change is one scan away without reinstalling.
- The phone setup page also offers the Live/Movies/Series choice per playlist, and a failed setup leaves the code screen up so the details can be corrected and scanned again instead of starting over.

## 0.2.68 — 18 November 2026

- A new install can now be set up entirely from a phone: one QR code carries the playlist plus the theme, surface, clock, spoiler setting and update channel, and the device applies all of it at once and opens ready to watch.
- Stadium Night now reaches the last surfaces that kept their own corners, so multiview thumbnails, category icons, the quality badge, the warm-up banner and picker chips follow the look. Classic and Modern render exactly as before.

## 0.2.67 — 18 November 2026

- Stadium Night now reaches every screen: dialogs, player sheets, menus, text fields, chips, posters and search follow the look's shapes, ring focus and type instead of keeping square corners and accent fills.

## 0.2.66 — 18 November 2026

- Stadium Night is now a real look, not just new colours: Settings > Themes > Surface adds it with pill shapes, ring-and-halo focus, tracked caps for headings and LIVE/FINAL, heavier team names and larger scores across the Sports hub and guide, keeping the same layout.

## 0.2.65 — 18 November 2026

- Settings > Themes gains an opt-in Stadium Night look: true black surfaces with an electric lime LIVE and focus accent across the Sports hub and guide, keeping the same layout.

## 0.2.64 — 18 November 2026

- Update channel options are plain rows again: RadioGroup trapped the remote inside Stable/Early builds so Download/Install below could never be reached.

## 0.2.63 — 18 November 2026

- Update offers now name their channel: the startup prompt and App updates show Stable build or Early build under the version.

## 0.2.62 — 18 November 2026

- Beta and stable release channels: cuts ship from beta, promotions copy the exact bytes to stable, and App updates gains a Stable/Early toggle.

## 0.2.61 — 18 November 2026

- The in-player Scores panel remembers the scope you left it on — Live, All, My Teams or a sport — and reopens there whenever that scope still has games, instead of always falling back to Live.
- Sports options has a new Hide My Teams scores toggle: scores are hidden only for games involving a followed team, and the Scores panel, Events rows, live list, schedule and details all show the record or kick-off time in their place, so switching scope cannot reveal the result.

## 0.2.60 — 18 November 2026

- Events opens with a My Teams row above the sport rows: every game involving a followed team in one place, ordered live, then upcoming, then final. The row follows the selected day and the time and channel filters, ignores the sport and league filters, keeps the games in their sport rows too, and hides on days none of your teams play.
- The in-player Scores panel cycles through a My Teams scope after All, showing only games involving followed teams; the scope is hidden when no teams are followed.

## 0.2.59 — 18 November 2026

- On the Teams tab, pressing up from the first followed team now lands on Add team instead of jumping to Close, so the remote walks up through Add team and the Leagues/Teams tabs in order.
- Add team lists a conference's own teams: picking SEC Football (or any college conference) asks the provider for that conference's standings instead of handing back every known team in the sport, and Top 25 views are no longer offered as team lists since a poll has no roster.

## 0.2.58 — 18 November 2026

- Leagues and teams are managed in one screen now: every competition sits under a sport that opens in place, ordered the way viewers reach for them (American football, basketball, baseball, hockey, soccer, then the rest), so choosing baseball shows baseball's leagues instead of the whole catalogue, and search still finds any league in any sport.
- Followed teams sit beside followed leagues: a Teams tab lists who you follow, Add team walks sport, league and then every team that league's table or team directory lists, and removing a team offers an undo.
- Leaving Sports while a channel or match check was still being written no longer throws that work away, so returning to the hub reuses what it already matched instead of re-checking the board.

## 0.2.57 — 18 November 2026

- Opening the sports hub no longer re-checks the whole board: matches completed earlier in the hour are reused, and a check that has aged only asks for that event to be rechecked instead of blanking its channels, so the card keeps the feeds it already had until a new check replaces them. The guide discovery from the same visit is reused too, so returning does not rescan the day.
- The roadmap now records the planned beta-to-main release channels, with beta builds promoted to main and an in-app option to be offered early builds.

## 0.2.56 — 18 November 2026

- Update playlists at startup refreshes the channels only: the full guide download that followed every launch is gone, and the guide updates on its own schedule, which already runs at launch when its listings are stale.
- After the in-app update finishes downloading, focus moves to Install update, so a remote finishes the update with one press instead of hunting for the button.
- Sports remembers each game's matched channels between launches: the stored-match keys were built from per-process hashes, so every start re-derived the whole board, and entries expired after five minutes. Keys are now deterministic, a match lives as long as its evidence (five minutes on air, half an hour later today, six hours once final), and a guide change still invalidates it.

## 0.2.55 — 17 November 2026

- Back from a sports guide returns the cursor to the category row you picked, instead of jumping to an earlier row in the rail.
- The schedule test suite now passes on Windows machines: the month and day filters are queried by each fixture's local calendar day.

## 0.2.54 — 17 November 2026
- Tennis listings name players as "Sinner, Jannik - Alcaraz, Carlos" again: matching kept reworking the channel name until the commas were gone, so the exact-fixture check never saw them. Renamed channels also fall back to their provider name here.
- The channel picker's search no longer reports "Search unavailable" when only its optional day-ahead guide read fails; names and now/next results stand on their own.
- Formula One coverage is treated as a known feed only once the build-up window opens, instead of flagging a race channel as live coverage an hour and a half early.
- Loading a playlist with no renamed channels no longer reads the whole catalogue twice, which halves that work on very large lists.
## 0.2.53 — 17 November 2026
- One shared OK-button check for TV remotes: the select/enter/numpad-enter/gamepad-A test lived in six copies across five files and is now a single helper, so a new remote spelling only needs adding once. Handlers with deliberately narrower key sets keep their own conditions.
- Workspace cleanup: removed about 100 MB of ignored local clutter (a stale 0.2.32 APK, an already-imported asset drop, and stray build logs).
## 0.2.52 — 17 November 2026
- Translation safety net: a new parity test checks every dictionary key still exists in the code, that {placeholders} match between English and translations, and that new user-visible strings are either translated or recorded. Backup and device-transfer screens fixed three labels that interpolated values before lookup, which had made them untranslatable.
- Continuous integration: pushes and pull requests now run analysis and the full test suite, sharded four ways.
- The patched Android player fork documents its three local changes against upstream 2.12.2 in third_party/video_player_android/PATCHES.md.
## 0.2.51 — 16 November 2026
- Sports hub rows no longer lose focus when the list refreshes or reorders mid-press: if the focused card is gone from its row, the row holds focus instead of letting the key fall through to a distant row.
## 0.2.50 — 16 November 2026
- Sports matching stays warm between hub visits: the title dictionary builds after the first screen and after every guide refresh, the matching worker idles for 20 minutes instead of two on capable devices, and every entry point indexes channels in the same preferred-first order so returning to the hub reuses the index instead of rebuilding it.
## 0.2.49 — 15 November 2026
- The sports picker search now reaches later listings, not just what is on now or next: a typed team that plays tonight shows those streams the same way the main guide search does. Short prefixes keep the instant now-and-next behavior.
## 0.2.48 — 15 November 2026
- Live down and distance gets its own line on sports hub cards instead of sharing the crowded status row, so it can no longer be squeezed off the card. Renamed channels also stay findable: matching now falls back to the provider name underneath a rename when the display name does not fit.
## 0.2.47 — 15 November 2026
- Live football cards no longer lose the down-and-distance line early in games: when ESPN has not composed the text yet, the app builds it from the numeric down and distance, and the short line is used when only that is present. Channel names also gain a Reset all renames button, restoring provider names everywhere for verifying matches.
## 0.2.46 — 15 November 2026
- Sports matching does less guide searching on busy days: team games now retrieve on one side of the matchup instead of every name, so a shared term serves both same-city games at once (each game still claims only its own listings). Guide searches also carry every stored form of each channel id, so mixed-case provider ids can no longer fall silently out of scope.
## 0.2.45 — 14 November 2026

- The sports hub's Live now cards were missing the possession dot and down-and-distance line — they now show who has the ball and the spot, same as the schedule and player score cards.

## 0.2.44 — 14 November 2026

- Catch-up TV for M3U and Xtream playlists: live channels that offer it get a "Watch from start" button in the player (with "Back to live" to return), and already-aired guide programmes play from the archive when opened. Providers without catch-up behave exactly as before.

## 0.2.43 — 14 November 2026

- Live sports cards now show who has the ball: football cards carry a possession dot plus down and distance ("3rd 04:12 · 2nd & 7 at NE 32"), and baseball cards show the count, outs, and runners. The player score cards show the same.

## 0.2.42 — 14 November 2026

- Sports channels fill in faster on slow hardware: when the guide database is busy with a refresh, each check used to wait out the full read timeout again, stacking stalls back to back. The hub now backs off and matches on the in-memory guide instead, retrying the store once it is free.

## 0.2.41 — 13 November 2026

- Sports first opens are faster again: the channel index no longer JSON-encodes and hashes every catalogue row just to fingerprint it, which was seconds of single-threaded work on TV boxes on every cold build.

## 0.2.40 — 13 November 2026

- The Sports loading line now shows live seconds per stage, so a slow device reports whether its minute goes to indexing, guide reading or matching. The single-worker fallback now only applies below 2GB, so 3GB-class TV boxes get the faster overlapped path.

## 0.2.39 — 13 November 2026

- Sports first opens on memory-constrained TV boxes no longer risk a memory-pressure kill (and full restart) of the match: these devices now match on a single worker instead of running a second discovery isolate alongside it, returning the same results with roughly half the peak memory.

## 0.2.38 — 13 November 2026

- Sports first opens are faster on large providers: preparation returns once the channel index is built while guide discovery runs alongside it, concurrent discovery scans share one flight instead of each rescanning, less data crosses to the matching worker, and snapshot change checks no longer re-encode every programme row.

## 0.2.37 — 13 November 2026

- The Sports Hub index now warms up in the background after startup, so the first visit on large providers matches immediately instead of sitting on "Waiting for guide" for a minute.

## 0.2.36 — 13 November 2026

- The Sports Hub no longer restarts matching on guide ticks that change nothing, and it matches on in-memory listings instead of stalling when a heavy EPG refresh holds the database.

## 0.2.35 — 13 November 2026

- Large EPG imports skip programme text outside the retained guide window and reuse sports guide slices during refreshes, so heavy providers load faster and slow the Sports Hub less.

## 0.2.34 — 13 November 2026

- Channel zapping no longer waits on external subtitle files for live streams, and each tune now records where its time goes to guide further speed work.

## 0.2.33 — 13 November 2026

- Sports cards get a consistent type ramp: uppercase letterspaced league labels, bolder team names and event titles, tabular scores that never reflow as the game updates, and a stronger channel action.

## 0.2.32 — 13 November 2026

- Settings > Theme gains a Surface section: Modern rounds rows, cards, guide blocks and dialogs and softens focus to a thin border with a glow, while Classic keeps the current flat look.
- The player quality badge now labels 720p and 480p feeds too and is bigger and easier to read at TV distance.

## 0.2.31 — 12 November 2026

- Sports opens without waiting for every provider's guide: it reads only the channels it checks, so a large secondary guide no longer delays the hub.
- The guide's now and next window is indexed, so startup and the periodic refresh seek a few hours of listings instead of walking the whole store.

## 0.2.30 — 12 November 2026

- The guide wraps at the top too: Up on the first channel jumps to the last, and Menu still opens search.

## 0.2.29 — 12 November 2026

- Playing a game now picks the 4K copy when the provider lists the same feed more than once, while the channel list keeps its usual order and labels.
- The live channel list wraps at both ends: down on the last channel returns to the first, and up on the first drops to the last.
- The player shows the picture quality of the stream that is actually playing, read from the video track rather than the provider's name.
- A manual channel search labels a result as a Search match when the query matches that channel's guide programme.

## 0.2.28 — 9 November 2026

- Sports options adds Show betting lines: the book's spread and total from the scoreboard sit on each game card under the matchup and above the channel, and the preview and game details follow the same switch. It is on until you turn it off.
- Narrowing Schedule to a sport now shows that day's games from the day already loaded instead of requesting it again, so switching between All sports and Basketball is instant; widening still fetches the leagues it is missing.

## 0.2.27 — 9 November 2026

- Clean up names now strips type labels too, such as MOVIE, NEWS or SPT, and Settings > Channel names > Clean up names takes words you add yourself for labels it misses.
- Restoring a backup from your phone works now: the phone page has Save to phone and Restore from phone sides, Backup & restore has a tile for each, and the file you saved shows up in the phone's file picker.

## 0.2.26 — 9 November 2026

- Clean up names can now be reached with a remote: Apply sits above the preview, moving down walks the list of changes, and selecting a row leaves that channel alone.

## 0.2.25 — 9 November 2026

- Channel names can be cleaned up in one pass: Settings > Channel names > Clean up names strips region tags, quality markers and slot numbers, shows exactly what would change, and can undo the whole batch.
- Backups can now travel by phone: Backup & restore > Set up another device saves a backup onto your phone and sends it to another device, which restores it after asking — no computer or account needed.

## 0.2.24 — 9 November 2026

- Channel names can now be edited from your phone: Settings > Channel names shows a QR code, and scanning it opens a searchable list of your channels where new names go straight to the TV.
- College games whose channel shortens each team to three letters, such as "GRA @ 7 TEX", now match the game on the scoreboard.

## 0.2.23 — 9 November 2026

- A transfer or a backup restore now reloads the playlists in place, so the app no longer has to be closed and reopened afterwards.
- Restored channel names are applied in the same pass, so renamed channels show their new names straight away.

## 0.2.22 — 9 November 2026

- Settings, Devices & app adds Backup & restore: save a copy of this device's playlists, settings, sports picks, favorites and channel names, and put one back later.
- Up to five backups are kept on the device; older ones are removed as new ones are written, and restoring asks before it replaces anything.
- Transfer to another device now carries channel names with favourites, hidden channels and channel links.

## 0.2.21 — 9 November 2026

- Settings, Your TV adds Channel names: search your live channels and give any of them the name you want to see.
- A renamed channel shows the new name in the guide, the channel picker and Sports, and the name survives a playlist refresh or a provider update.
- Renaming never changes the playlist itself, and Use provider name puts the original back.
- Sports matching uses the name you gave a channel, so a renamed channel lines up with its games.

## 0.2.20 — 9 November 2026

- Sports options adds a game card size: small, standard or large. The size changes the cards and the rows around them, so remote navigation still lands on the right card.
- Sports options adds a preferred playlist. Games are matched against its channels first; the playlist you browse still covers games it does not carry.
- Playback and preferences now calls the two buffering settings Start-up buffering and Live buffer, with a line explaining that they do different jobs.

## 0.2.19 — 9 November 2026

- Beta releases now publish through one command that bumps the version, builds, audits, tags, uploads the versioned release and refreshes the rolling download.
- The TV installation guide documents the Downloader code for that rolling download, so a box can install without typing an address.
- No app screens or playback changed in this build; the download address and update checks stay the same.

## 0.2.18 — 8 November 2026

- Settings > Devices & app > Launcher icon saves the transparent artwork into Pictures/StreamSports on the device itself, so Projectivy — or any launcher that takes a picture per app — can pick it with "From picture" without a file being copied onto the television from a computer. Four versions ship: the mark and the 16:9 banner, each in white ink for dark backgrounds and in blue for light ones.
- The screen repeats where Projectivy keeps that setting and that turning off Tint custom icons leaves the cut-out colors alone, since the launcher otherwise repaints them.
- Android 10 and later writes the file through MediaStore and asks for no permission at all; older releases ask for storage access at the moment you tap, not at launch.

## 0.2.17 — 8 November 2026

- Every launcher surface now carries the designed artwork instead of the mark this build used to generate: a TV frame with yard lines and an on-field football, in the app's blue. That covers the phone and tablet icons, the adaptive icon and its themed (monochrome) variant, the television and Fire TV banner, and the transparent logos Projectivy uses on its own background.
- The iOS app icon and the web icons use the same artwork, and so does the logo shown inside the app, so nothing in the build is still wearing the old ring.
- The television banner now carries the wordmark, so the app is named on the TV row without relying on the label under the icon.

## 0.2.16 — 8 November 2026

- A channel written "Redzone" or "Red Zone" now counts as NFL RedZone, so an NFL RedZone game finds your provider's channel however the playlist spells it — from the game's channel suggestions and from the channel search alike.
- A provider's own team short codes now match ESPN's: a feed whose guide reads "ARZ @ SEA" finds ESPN's "ARI @ SEA", and the same holds for Washington, Jacksonville, San Francisco, Tampa Bay, New England, Green Bay, New Orleans, Kansas City and Las Vegas. Because the game matches, that feed also carries the fixture title in the guide.

## 0.2.15 — 8 November 2026

- The player's Scores tray shows one card per game again. A conference feed and its Top 25 poll can publish the same fixture under different event ids, and the old check read those as two different games; the tray now matches on the fixture itself — both teams and the kickoff time, in either order — and falls back to the event id for races, rounds and fight cards, which have no two sides to name. The Live now list, the Schedule panel and the Multiview game picker share the same check.
- Settings > Remote control can reach "What your remote does": each line there now takes focus and scrolls itself into view, so a remote stops on the reference instead of skipping past it into Extra buttons.
- Multiview hands the sound over on Up and Down as well as Left and Right, so a stacked pair of screens changes the voice from the remote without a sideways move.

## 0.2.13 — 7 November 2026

- NFL RedZone now has a card of its own in the football section on Sundays, carrying your provider's channel artwork, and the same card opens the player's Scores tray. It appears only on Sundays, only when the NFL is one of your leagues, and only while the playlist carries a channel for it.
- Tap it to open the remembered RedZone channel through the usual preview; hold it to choose between the RedZone channels in your playlist. That choice is remembered for every Sunday rather than for one day's fixture.
- The toolbar RedZone pill is gone: the card is the way in, on the day it is actually on.

## 0.2.12 — 7 November 2026

- Every tray that lists a day's games now shows one card per event: the scores pane in the player, the Live now list, the Schedule panel and the Multiview game picker. A conference feed and its Top 25 poll publish the same scoreboard row, and each tray had its own path to that data.
- Choosing only the poll still lists the game; the surviving card is labelled with the conference rather than the poll view.

## 0.2.11 — 7 November 2026

- A game that is both in a conference and in its Top 25 poll now gets one card, labelled with the conference, instead of appearing under each league in Events and Schedule. The poll view itself still shows the game when it is the only league selected.
- Stream info's "Buffered ahead" reports the live cushion the player actually holds. It previously grew with the time watched, because a live stream's media position keeps climbing.
- Each card in the Scores pane carries its sport's icon beside the league, so a football row and a basketball row are told apart at a glance when both are on.
- Scores opens on the game already playing when it was tuned from the Sports hub or from the pane, and falls back to the first live card otherwise.

## 0.2.10 — 7 November 2026

- Settings > Playback & preferences > Live buffer keeps a live channel playing through the short dropouts IPTV providers leave in a stream: Off, a reserve of 1.5, 4, 8 or 12 seconds, or Gradual.
- A reserve holds playback until that much live video is buffered, and re-earns it after a stall, so a gap plays out of the cushion instead of stopping the picture. A bigger reserve hides longer dropouts, but the channel starts later and plays that much further behind live.
- Gradual starts at once like Off, then plays at 96 % speed until it has built the same cushion, so a channel steadies the longer it is left on. Sound is time-stretched with pitch kept, so picture and sound stay in sync, and a speed the viewer chose is never overridden.
- The choice applies to the next channel opened, and only to live channels: a movie or episode keeps its normal start. Multiview is unchanged.

## 0.2.9 — 7 November 2026

- Settings > Playback & preferences > Buffering offers four presets — Automatic, Quick start, Balanced and Smoothest — that set how much the main player buffers before it starts and before it resumes after a rebuffer. Automatic keeps the tuning this build ships with, so nothing changes unless a viewer picks one, and it applies to the next channel opened.
- The vendored Android player accepts those load-control values through its Pigeon API instead of hardcoding them. Multiview keeps its own smaller buffers, so several grid decoders cannot each reserve a deep one.

## 0.2.8 — 7 November 2026

- One table now holds every known spelling of a linear network — `BTN`/`Big Ten Network`, `ACCN`/`ACC Network`, `SECN`/`SEC Network`, `CBSSN`/`CBS Sports Network`, `NBATV`/`NBA TV`, `NFLN`/`NFL Network`, `MLBN`, `NHLN`, `LHN`/`Longhorn Network`, `P12N`/`Pac-12 Network`, `ESPNU`/`ESPN U`, `FS1`/`F-Sports 1`, `ESPN2`/`ESPN 2`, and the 2024 Bally/FanDuel rename — so a game listed under one spelling finds a playlist carrying another, in either direction and from the channel search as well.
- The persisted channel-name cache is versioned, so an install that had already indexed its playlist rebuilds the keys instead of keeping the spellings it learned earlier.
- An unscoped US shorthand still cannot pull in another region's copy of the network, and the playlist's own exact spelling is kept beside it.

## 0.2.7 — 7 November 2026

- The scoreboard's own broadcaster now outranks a guess made from a channel's category, and the primary network counts for more than a secondary one, so a game listed on ACC Network no longer falls to whichever listed network sorts first alphabetically.
- Provider spellings resolve: "F-Sports 1" for FS1, "ESPN 2" for ESPN2, and an unlabelled "TNT" in a plain sports group no longer fails the region check when it is the only copy of that service.
- Picking a channel for a game now lists that game's own channel at the top of the search, even when the typed words are team names the channel name does not contain, and a broadcaster's spelling finds the service on your playlist.

## 0.2.6 — 6 November 2026

- Remap the playback buttons themselves: OK/Select, Left, Right, Up and Down can each be set to Scores, Channel list, Last channel, Channel up/down, Stream info, Channel card, Play/pause, Top bar, Player controls, Back to guide, or Do nothing.
- The shipped behaviour is the default for every button and is stored as data, so an untouched install is unchanged and every choice survives a restart. Back, Play/pause and the channel keys keep their hardware meaning.

## 0.2.5 — 6 November 2026

- Settings > Remote control: a plain-language guide to what every button does in Live TV, the guide, the player and menus, including the ones the TV itself consumes and the extra buttons most remotes send no default for.
- Remap a spare button to Live TV, Sports, Search, Multiview, Movies, TV Shows or Settings. Nothing is remapped until you choose it, a button can only do one thing, and the buttons the app's navigation depends on are refused.

## 0.2.4 — 6 November 2026

- Carry matched fixture titles into the Live TV guide for the whole session, not only while Sports is open. Guide titles now publish from the match session itself, so a catalogue restored from the Sports cache retitles its channels too.
- Keep those rows current when the guide was hidden while matching finished, and show the fixture while fast-scrolling the guide.

## 0.2.3 — 6 November 2026

- Show matched fixtures in the Live TV guide for sports event channels whose provider publishes no listings. A channel the Sports hub has already matched to a game now reads “Chelsea vs Arsenal” for that game’s slot instead of “No information”.
- Keep the generated titles display-only. They are never written to the guide database and never read back as matching evidence, so a wrong channel cannot confirm itself, and the provider’s own listings always win where they exist.

## 0.2.2 — 6 November 2026

- Make **Schedule** follow the league list. It was listing every competition in the catalogue whatever had been hidden, so sports that were switched off still appeared in its sport and league pickers and in the fixtures it loaded. Schedule now uses the same shown leagues as Events and Standings.

## 0.2.1 — 6 November 2026

- Keep Sports to the competitions you can actually show or hide. Extra schedules used to invent a league for every competition a free feed listed that day (club friendlies, continental cups and other one-off events), so fixtures appeared a minute or two after opening Sports under leagues that had no row in the league list and could not be switched off.
- Match extra fixtures only to a listed competition, by name, by the feed's known aliases, or by short name. ONE Championship cards now sit under the ONE Championship entry.
- Drop any event whose league is not one of the shown leagues before it reaches the listings, so no later feed can put unlisted competitions back on Sports. Rugby's live feed still reports its per-competition slugs under the live rugby entry.

## 0.2.0 — 6 November 2026

- Rename the app to **StreamSports**, with a new launcher icon, adaptive and themed (monochrome) icon layers and a TV banner. The application ID is unchanged, so existing installs update in place.
- Add **Transfer to another device** over the local network: playlists and their logins, settings, sports picks, favorites, hidden channels, group order, channel links and guide overrides. The receiving device is replaced rather than merged, and says so before accepting.
- Encrypt transfers with an ephemeral X25519 exchange and AES-256-GCM; both screens show the same six-digit code before anything is sent. No server or account is involved, and device-only state (resume positions, update checks, caches, layout) never travels.
- Replace per-league favorites with a single shown/hidden list, including bulk show/hide, restore selection and a coverage hint.
- Add college conferences and Top 25 picks to the league list. Selecting a pick narrows its full competition; selecting both never silently means every game.
- Check for app updates hourly, with **Later** to dismiss and **Skip** to ignore a specific version.
- Keep Sports to the leagues the viewer selected: guide-discovered competitions no longer appear alongside chosen leagues.

Beta builds between 0.1.6 and 0.1.21 were incremental previews and did not get individual entries here.

## 0.1.5 — 4 November 2026

- Preserve the native video view across Live TV, Sports and fullscreen transitions to avoid video freezes while audio continues.
- Keep suspended and interrupted matches visible in Events, including medical timeouts, without treating them as finished results.
- Show sports channel matches and guide events progressively, including with the Possible channels filter, and retain fresh matches when changing filters or reopening Sports.
- Reduce rendering and background work during Live TV and Sports navigation, with more consistent remote focus while results load.
- Populate cached guide and category information sooner on startup, preserve custom grouping, and refine the Live TV guide's spacing, typography and column shading.
- Clarify All, Favourites, Favourite leagues and Favourite teams & athletes filters. Keep Events selections independent while sharing browsing selections between Standings and Schedule.
- Improve favourite-league management with search, sport filters, bulk selection, compact controls and consistent sport and league icons.
- Refine team and game details with clearer records, sport-specific statistics, period scores, rosters and fixture rows. Keep long lists lazy and details on demand.
- Improve calendar remote navigation and add an optional, cancellable Load month action using cached monthly feeds and compact day summaries.
- Add custom XMLTV guide sources with editing, enable/disable controls and background updates.
- Add optional per-playlist user-agent presets and custom values for playlist setup, provider requests, guide downloads and playback.
- Improve Xtream setup and imports, including copied endpoint URLs, panel paths, URL-encoded credentials, authentication responses and connection errors.
- Fix mobile favourites-search keyboard focus, improve theme consistency and preserve category and guide navigation when returning from Sports.

## 0.1.4 — 3 November 2026

- Show existing Events channel suggestions in Schedule, with direct playback and quick access to game details, without additional matching requests.
- Hide completed fixtures by default, add a visibility toggle and show a current-time marker in chronological schedules.
- Keep schedule dates, scroll position and remote focus consistent while browsing and applying fixture updates.
- Improve remote navigation through Sports tabs, schedule controls, standings, league selectors and long lists.
- Add sport and enabled-state filters, scoped bulk changes and paging to league management.
- Refine Sports favourites with search, restored team names, team details and filters across Events, Schedule and Standings.
- Keep landscape Sports panels beside the preview and portrait panels centred, with more compact controls and clearer team statistics.
- Show supplied player leaders, possession and last-play information while respecting hidden scores.
- Reduce off-screen rendering, reuse unchanged results and cancel replay/highlight scans when leaving their tabs.
- Separate the selected Sports tab from remote/keyboard focus and remove retained focus borders during touch navigation.
- Improve playlist refresh, partial-failure recovery, setup error messages and remote access to save and retry controls.
- Improve Stalker portal compatibility, field correction and optional-field navigation.

## 0.1.3 — 2 November 2026

- Add Stalker / MAC playlists alongside M3U and Xtream, with on-demand catalogue loading and native portal guide support.
- Add a Schedule tab that opens on today's enabled leagues, with local search, time ordering, optional sport grouping and week/month calendars.
- Keep schedule summaries and additional dates on demand, with cached results and cancellation when leaving a view.
- Browse standings, match details and team information beside the Sports preview, with compact controls, team badges and sport-specific tables.
- Expand regional scores, fixtures and standings, including Japanese and Korean baseball, New Zealand NPC, K League, NCAA competitions and more motorsport series where sources provide coverage.
- Add searchable sports favourites and clearer league selection, retaining sport and league choices between tabs.
- Improve Watch on channel selection with consistent suggestions, remembered sorting and filters for channels, regions, playlists and match evidence.
- Make Sports controls, fixtures and tables more compact on phones, while keeping remote navigation and enlarged text supported.
- Prevent portrait tennis cards from overflowing after choosing a channel.
- Show cached Live TV guide rows earlier during startup and reduce channel-name processing during sports matching.
- Add separate Live TV, Movies and Series visibility controls, with search and a persistent Done action.
- Keep playlist submission buttons accessible on small screens and improve local phone pairing when VPN interfaces are present.
- Load replays, highlights and optional sports details only when opened.
- Remove unused media-server, desktop, account-tracking, profile and online subtitle features and their dependencies.
- Remove the unused APK installer and its install-packages permission. Updates remain available through the published APK download.

## 0.1.2 — 1 November 2026

- Faster opening of Settings, Movies, Series and other pages, with less background layout work.
- Smoother TV category navigation after visiting Favourites or History.
- Faster multiview channel selection for large playlists, with the selected category kept visible when returning from the guide.
- Immediate TV transitions for nested settings and detail pages, while retaining phone navigation behaviour.
- Improved sports team-name matching and fewer unsupported channel suggestions for events with limited broadcast information.

## 0.1.1 — 1 November 2026

- Faster sports channel matching on cold starts, with improved cache reuse and guide processing.
- Improved matching for Japanese, Korean and other Asian leagues, plus NCAA events.
- Smoother browsing while sports results load, with more consistent focus and scroll position.
- Faster page navigation and Live TV menu, category and guide transitions.
- Search across all enabled Movies or Series categories and playlists, with missing categories loaded in the background.
- Search playlist categories in Group Management and enable or disable just the matching groups.
- Keep Add Playlist and Save buttons accessible on phones, including when the keyboard is open.
- Hide Android system bars during mobile multiview, with temporary swipe-to-reveal controls.
- Improved playback recovery, replay discovery and remote navigation reliability.

## 0.1.0 — 27 October 2026

- First public Android release for phones, Android TV and Google TV.
- Live TV guide, sports events, replays, highlights, Movies, Series and multiview.
- M3U and Xtream playlist support, category organisation, favourites and picture-in-picture.
- APK downloads with installation instructions, checksums and corresponding source packages.
