# Upstream improvements to consider

Reviewed upstream VesperTV from our fork base (3 Nov, 1.0.56) to
21 Dec (1.0.78-dev.1383): 1,633 commits. Each idea below was checked
against the StreamSports tree.

**Already in StreamSports (not repeated):** native TV Multiview tiles, the
1080p two-screen Multiview limit, dead-feed checks and failover, station
merging, team-channel mapping, LAN sync and phone setup, guide WAL and batch
writes, Sports board disk cache, and our own TV search and keyboard.

**Not a fit:** Vesper AI, Media Hub add-ons, V-Musik, News, profiles and kids
locks, cloud sync/store features, remote assistance, desktop/Apple builds,
themes, and Tuliprox/Dispatcharr-specific code.

## Ranked for StreamSports

1. **Pause and rewind live TV (one connection) + Skip buttons** — *Size: large*
   Upstream keeps a 10/30/60-minute copy of the live stream on the box. The
   viewer can pause, rewind and forward without catch-up and without a second
   provider connection. Skip buttons become a setting (5–60 s). Our roadmap
   already plans a catch-up playhead, so this is the strongest sports win and
   can share native code. Limit: upstream supports only progressive MPEG-TS,
   not HLS, and not Multiview.

2. **V-Pulse** — *Size: large* — **Not now**
   **Not now (22 December 2026).** Keep this item on the list for later. We
   already have the OK Scores strip in the player; the missing pieces are the
   hold-Down card actions and per-game pin and hide.
   A RedZone-style strip of live game cards over the full-screen TV player.
   Left/Right moves through live games and changes the channel, using one
   stream and a short rest between swaps. Hold Down opens: Add to Multiview
   (up to 4), Game stats, Change channel, Highlights, Pin as main game, Hide
   this game. This fits a sports-first app directly. We would adapt it to our
   Sports board and matcher.

3. **Guide clean-up and refresh safety** — *Size: small to medium*
   Our `deleteEndedBefore` runs one big SQL delete after every guide refresh.
   Upstream measured this at about 82 MB of database log and a 4–7.6 s
   main-thread freeze on large guides, which triggers Android's "isn't
   responding" dialog. Upstream now deletes in small steps. It also stops
   hourly event refreshes from stuttering a live stream and stops rebuilding
   guide rows that are already on screen. This is the best value per hour and
   protects large playlists.

4. **Multiview frame saver and automatic lighter copies** — *Size: medium to large*
   After our native tiles removed the shared Flutter path, weak boxes can
   still overload when they decode 3–4 streams. Upstream drops extra frames
   when decoders fall behind, matches refresh rate, and switches a tile to a
   lighter copy of the channel. Our `MultiviewBudget` only sets resolution and
   frame caps for 2 vs 4 tiles.

5. **Native video layer for the main player** — *Size: medium to large*
   Upstream's main player draws on a native video layer behind Flutter, the
   same way our Multiview tiles now do. It is on by default on TV boxes. It
   fixes washed-out 4K HDR on Amlogic/Fire TV boxes and green flicker on
   Shield, and lowers GPU load in full screen and preview. We already have the
   transparent TV window and tile plumbing, so a large part of the work is in
   place. Needs real TV checks for overlays, clipping and transitions.

6. **Multiview extras: presets, stream info on each screen, full-screen bar,
   then 9 screens** — *Size: medium to large*
   Upstream has saved lineups (up to 5), per-tile stream info, a control bar
   for a full-screen tile, and an opt-in 3×3 grid. This is attractive for
   sports lineups. Start with presets and stream info. The 9-grid needs our
   session and tile code to grow from 4 to 9, plus lighter copies and
   decoder-error handling. Upstream warns weak boxes may not keep up and has
   not box-tested it.

7. **Phone stream dashboard + connection check** — *Size: medium to large*
   A QR code opens a phone page with live charts: bitrate, download speed,
   buffer, rebuffers, reconnects, dropped frames, and a Compare tab for other
   sources of the same channel. It runs only on home Wi-Fi and only while
   viewed. This gives us and testers hard evidence for Multiview and stutter
   fixes. The matching connection check shows how many provider connections
   are in use (a green/red badge in the picker) and can pick another
   playlist's copy when one account is full. It pairs well with our Stations.

8. **Playback compatibility pack** — *Size: small to medium each*
   - ClearKey DRM and per-channel headers from M3U lines, plus DASH links
     without `.mpd`.
   - Movies give up on a silent connection after 10 s instead of 30 s.
   - DTS software decoder for Amlogic boxes such as the onn 4K Pro.
   - Per-playlist DNS choice (Cloudflare/Google) and later a WireGuard tunnel
     for blocked providers.
   We already have per-playlist user-agent support. DRM and DASH fix channels
   that currently fail to play.

9. **TV player and guide convenience** — *Size: small to medium each*
   Sleep timer (15–120 min or end of programme), audio sync ±5 s, playback
   speed 0.75–3× for movies, replays and catch-up, programme search for the
   next 7 days with channel and time, multi-select move for channels and
   groups, channel numbers with remote number keys, and logos-only guide. Pick
   the sleep timer, programme search and multi-select first.

10. **Movie and series extras** — *Size: small to medium*
    "Other versions" lists other copies of the same title, best picture first.
    Own Movies/Series groups with icons and service logos. Separate update
    switches for Live, Movies and Series. Our 20-minute live change check
    already reduces the need for the last one.

11. **Big optional bets** — *Size: large*
    Recordings with series recording, offline downloads and network folder,
    external player (VLC/MX Player/Just Player), Play on TV from a phone, and
    profiles. These add new surfaces outside the live-sports core. Do them
    only if testers ask.

**Suggested order:** #1, #3 and #4 are shipped. #2 is on hold for now. Do #5
next, with a real TV check. Use #7 to measure the results before and after
those playback changes.
