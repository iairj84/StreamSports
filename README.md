# StreamSports

A free IPTV player for Android phones, TV boxes and Android TV. Live TV with a guide, sports events with channel matching, replays and highlights, movies, series and multiview. Bring your own M3U, Xtream or Stalker / MAC playlist — no channels or subscriptions are included.

## Download

**[Download StreamSports-beta.apk](https://github.com/iairj84/StreamSports/releases/latest/download/StreamSports-beta.apk)** and open it on the device. That address always serves the newest promoted stable build, so it keeps working after every promotion. On a TV box, install [Downloader by AFTVnews](https://play.google.com/store/apps/details?id=com.esaba.downloader) and enter code **1976156** instead.

The same file installs on 32-bit and 64-bit ARM phones and TVs running Android 7.0 or newer. Older builds stay on [Releases](https://github.com/iairj84/StreamSports/releases) under their own names, and **Settings → Devices & app → App updates** checks for a newer build hourly — **Stable** by default, with an **Early builds** opt-in for testers on the beta channel.

[Installation help](docs/install.md) · [Changelog](CHANGELOG.md) · [Build instructions](docs/development.md)

## Get started

1. On a new install, **Set up on my phone** shows a QR code: scan it, add your playlist and choose the theme, surface, clock and update channel there, and the device applies all of it at once. Later, **Settings → Playlists & guide → Add Playlist** takes another playlist, **Settings → Your TV → Set up from phone** scans the same code again for a second playlist or a later look change, and **Pair with TV** can send one to another device on the same Wi-Fi.
2. Choose **Organise with StreamSports** or **Keep provider categories**. The picker previews the organised Live TV folders for that playlist before you commit, and the choice is presentation only: streams, guide links and favorites stay as they are. For Xtream playlists, enable Movies and Series under **Content from this playlist** if wanted.
3. To copy an existing setup to a second device, use **Settings → Devices & app → Transfer to another device**. Both devices must be on the same Wi-Fi; the receiving device is replaced with a copy of the sender's playlists, settings, sports picks, favorites and channel links.

## Features

- **Live TV** with a timeline guide, category management, favorites, hidden channels, picture-in-picture and, on Android, live pause, rewind and skip on progressive MPEG-TS live channels over the one provider connection. Several playlists share one category column: when both carry "Sports", the guide lists it once and the group holds both providers' channels. **Settings → Playlists & guide → Merge and Organize Playlists** turns this on (off by default) — one `US guide`, one `Sports` folder and one `Movies` row for every playlist that carries them, with no per-playlist headings. Provider categories that name plain content (`HOCKEY`, `MOVIES`, `KID'S CORNER`, `SPECIAL EVENTS`, `USA`, `WWE`) fold into the matching folder by themselves; for anything left over, hold a category and choose **File under…** to put it where you want it. That choice is remembered on the device. A pinned **Live Sports** category above the playlist groups lists the channel each followed game is playing on with its score, followed teams first and RedZone leading NFL Sundays.
- **Sports** across leagues, college conferences, Top 25 polls, motorsport and regional feeds — events, schedules, standings, team pages, replays and highlights, matched against your own channels.
- **Team channels**: **Sports → Team mapping** proposes the channel named after each team for a whole league, so provider channels like a dedicated 49ers feed are used for every game with that team instead of whatever matching picks. Review, change or skip any row before applying; the same screen lists what is saved and clears a row, a league or all of it. A *Live*, *Plus* or *Feed* channel is never proposed — those are a different feed, not the team's channel — and a mapping wins over ordinary matching until it is cleared.
- **Movies and series** with category browsing, search, favorites and watch history.
- **Multiview** for watching several live channels side by side, with a frame saver and automatic lighter copies when the box falls behind.
- **Channel failover**: link a channel to its provider's backup copy ("ESPN" to "ESPN *") or to the same service on another playlist. Switch to it in one press, or turn on the option in **Settings → Your TV → Channel links** and the player falls over by itself after the channel stalls twice in ten minutes, with Undo. A feed that reports itself as playing but shows nothing counts as down too: some providers sell a channel whose entry resolves while only a placeholder comes back. That placeholder is named on the player — **No picture from this feed** when nothing is drawn, or **No sound from this feed** when it renders frames but sends silence, which is the commoner of the two — and, with that option on, fails over to the backup after the grace period rather than waiting for a stall. Both live under **Settings → Playback & preferences → Playback**: **Report channels that play nothing** is the master switch and ships off, and **Treat music channels as playing** keeps music and radio feeds out of the verdict while it is on. On the sports hub a dead feed with no backup configured falls through to the next recommended feed for that game. Turning the master off stops the check, the card and that failover entirely.
- **Stations**: copies of the same channel from your different playlists are one station — one row in the guide, with how many feeds it stands for, so a feed that fails to open or keeps stalling falls over to the next copy instead of ending the stream. Starring that row stars the whole station, and resuming a channel from any copy lands on the station's row. The provider's backup copy and the deliberate link you set still come first. Review, split or dismiss them in **Settings → Your TV → Channel links → Stations** — and put a split or dismissed group back together there when you change your mind. A single playlist's own channel list stays unmerged, so browsing one provider's channels is still truthful.
- **Launcher artwork**: **Settings → Devices & app → Launcher icon** writes the designed artwork into the device's Pictures folder, ready to choose in Projectivy or another launcher.
- **Per-playlist guide sources**, including custom XMLTV guides, with per-playlist user-agent settings.
- **Sports settings anywhere**: **Settings → Sports** holds the hub's own
  configuration — show or hide the Sports hub, leagues, My Teams, team
  channels, scores, betting lines, card size and kickoff reminders. Hiding
  the hub only hides it: every league, team and channel pick stays saved.
- **Kickoff reminders**: a banner appears at the top of the app 10 minutes
  before a game involving a team you follow. Only followed teams trigger it.
  On phones and tablets, **Watch** opens the matched channel when one is
  known; on TV the banner stays passive so it never takes remote focus. Turn
  it off in **Settings → Sports → Reminders**. In-app only: nothing runs when
  the app is closed or in the background.
- **Per-playlist Sports scope**: under Settings → Playlists & guide → <playlist> → Sports, choose **Match and browse** (the default), **Sports only** — matched by Sports while its channels stay out of Live TV, the guide's groups and its EPG, so a big provider's rough guide never reaches daily browsing but its coverage still finds your games — or **Off**, left out of Sports matching while staying browsable and searchable by hand. Movies and series are unaffected whichever you choose.
- **Device transfer** over the local network, with no account and no server in the middle.
- **Sync between TVs**: favorites, playlists, sports picks, channel names and settings follow the whole household with no account — **Settings → Devices & app → Sync between TVs**; one TV shows a code, the others join it. Pair with the phone in your pocket instead of typing: scan the code to open the page and copy the digits, or choose Pair with phone on the joining TV and send the code from the phone. Restoring a backup on a synced TV asks first: stop sync and restore only that TV, or restore and replace the household.

## Screenshots

![Live TV guide on TV](docs/screenshots/live-tv.png)

| Live TV on phone | Sports on phone |
| --- | --- |
| <img src="docs/screenshots/live-tv-phone.png" width="300" alt="Phone Live TV guide"> | <img src="docs/screenshots/sports-phone.png" width="300" alt="Phone sports events"> |

<details>
<summary>More screenshots</summary>

| Replays | Highlights |
| --- | --- |
| <img src="docs/screenshots/replays-phone.png" width="300" alt="Replay listings"> | <img src="docs/screenshots/highlights-phone.png" width="300" alt="Sports highlights"> |

![Sports on TV](docs/screenshots/sports-tv.png)

![Sports in phone landscape](docs/screenshots/sports-landscape.png)

![Movies on TV](docs/screenshots/movies-tv.png)

</details>

Screenshots use [sample data](docs/screenshots/README.md).

## Development, licence and attribution

[Build instructions](docs/development.md) · [Architecture](docs/ARCHITECTURE.md) · [Release preparation](docs/release.md) · [Release checks](docs/release-readiness.md) · [Roadmap](docs/ROADMAP.md) · [Changelog](CHANGELOG.md)

[GPL-3.0](LICENSE). StreamSports is based on [VesperTV](https://github.com/NoXqc/VesperTV) by NoXqc and contributors, independently renamed and maintained. The name, icon and banner are this project's own and are not VesperTV artwork. [Attribution](NOTICE.md) · [Trademark terms](TRADEMARKS.md)
