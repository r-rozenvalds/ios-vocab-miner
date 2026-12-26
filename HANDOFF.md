# Handoff: state on 2026-12-26 and what to do next

Read this first, then PLAN.md (the full design) and SPIKES.md (what was measured on the phone).

## Where things stand

| Phase | State |
|---|---|
| 0 Spikes | Done. S0/S1/S2 passed; S3 led to the hidden-mpv clipper (PLAN.md §5.3 "Update 2026-12-04") |
| 1 Core port | Done. `lib/core` matches the desktop Python (`tools/reference/app`) on fixtures + the full dictionary (CI) |
| 2 Player MVP | Done, tested on the iPhone: library → episodes → player, tap lookup, resume |
| 2b Jimaku | Done, tested: "Find on Jimaku" works; the next episode fetches its subtitles by itself |
| 3 Anki mining | Done, tested (CI #8): card looks right; TTS word audio and the sentence clip both work |
| 4 Away from home | Done, tested (CI #12), except airplane mode |
| 5 Study features, home screen, adding torrents | Done; CI #15 used on the phone (log of 2026-12-23): search, cached marks, adding, chapters and analysis work |
| 6 Polish | Started: see "Seasons, episodes and releases" |

User feedback on build #8 (iPhone, iOS 27.2) gave two issues. A later test (same build) added four more. The
fixes below are pushed and await the user's test of the next CI build:

- **Episode navigation (issue 1, done):** ⏮/⏭ episode buttons in the top bar; "Next: Episode N" in the last
  2 minutes; the line buttons are now "‹ Line" / "Line ›" / "Replay line" in a centre cluster with ±10 s and
  play. Switching uses `pushReplacement`; `_openPlayers` keeps landscape during the swap and `playerClosed`
  refreshes the episode list.
- **AnkiMobile "Could not connect to server":** iOS suspended Kagayaku as soon as AnkiMobile opened. The first card
  worked only because AnkiMobile fetched within ~0.1 s. Now `KagayakuBackground` (AppDelegate.swift, channel
  `kagayaku/app`) holds a background task during each AnkiMobile round trip. `MediaServer.served` records the
  downloads, so a failure says "could not download the media" and logs "downloaded X of Y media files".
- **Heat:**
  - (a) After backgrounding, VideoToolbox fails (-12903 invalid session) and mpv decoded HEVC in software for the
    rest of the file. The player now restarts hwdec on resume, and up to 3 times after a "next decoding method"
    fallback. It logs `player: decoder …, WxH`.
  - (b) The player rebuilt on every position tick; it now rebuilds only when the line, the shown second (with
    controls) or the near-end state changes.
  - (c) The user also streams a 2160p HEVC file (Frieren, Feibanyama). That's inherently hot; suggest 1080p.
- **Scrubber misclicks on subtitles:** the bottom bar is a single 40 px slider row at the very edge. The subtitle
  line is drawn above the controls (bottom 64 when shown).
- **Issue 2 (Jimaku sync):** the user now reports no drift over whole episodes (Bocchi E01–E03 BDRip ja[cc],
  Frieren Amazon WEBRip). Keep the fixes below as a backlog; the quick candidate switch is still worth doing.

## Ground rules (from the user)

- **Commit and push to `origin main` yourself after each update.** No PRs. End commit messages with the
  `Co-Authored-By` trailer the harness gives you.
- The user tests by installing the CI artifact `Kagayaku-ipa-N` (GitHub Actions, public repo
  r-rozenvalds/ios-vocab-miner) with Sideloadly, then sends back the Diagnostics → Log text. Tell them the run
  number and what to test. CI status can be read without auth:
  `curl -s "https://api.github.com/repos/r-rozenvalds/ios-vocab-miner/actions/runs?head_sha=<sha>"`.
- The user prefers **several features per test build** to one build per small change.
- There's no Mac. The Swift code (`ios/Runner/AppDelegate.swift`, which also holds the TTS channel) only compiles
  in CI. Keep new native code in that file: it's already in the Xcode project.
- **Never commit API keys.** The repo is public. The user types the TorBox and Jimaku keys into the app.

## Seasons, episodes and releases (2026-12-26): awaiting the user's test

From the user's feedback on CI #15:

- **Library grouped by show → season → episode** (`lib/app/library.dart`): torrents with the same title
  (`titleKey`) are one `Show`; `Show.groups` has one `EpisodeGroup` per episode with all its `releases`.
  `Show.playlist` picks one release per episode for previous/next (same torrent, then same group).
  `lib/ui/episodes_screen.dart` has season chips and an "N releases" sheet. Different names of one show
  (romaji vs English) merge only when a release name mentions both (`titleAliases`, `mergeTitles`).
- **Release names** are parsed in `lib/core/subtitles/release.dart` (mobile only; `episodes.dart` must stay
  identical to the desktop). Season packs: season from the file name, else its folders, else the torrent name.
- **Jimaku entries** are remembered per season (`jimaku_seasons`), then per torrent (`jimakuEntryOf`).
- **Search by episode:** "show e05" / "show s2e5" sends up to 3 Nyaa searches (`searchTerms`); results are grouped
  (`groupResults`), including packs that can hold the episode. After adding a cached torrent, a message offers to open
  its episodes.
- **"File name too long" when choosing a Jimaku file:** the cache file was named after the percent-encoded URL (9
  bytes per Japanese character; the limit is 255). `cacheName` shortens it; a failed cache write no longer loses the file.
- **Home bar stays visible:** Flutter sets the auto-hide flag once, while rotating. The cause isn't confirmed. The
  player now asks iOS again 1.5 s after opening and after resuming (`refreshHomeIndicator`), and logs
  `player: home bar: … autoHide=…`. If it still shows with autoHide=true, iOS itself is keeping it (it comes back on
  every touch and hides after a few seconds without one).

- **Continue watching:** ✕ on a card removes the show from the row (`cont_hidden` in the episode state) until it's
  played again; Undo in the message. Nothing else is deleted.

## Adding torrents from the phone (2026-12-23): works on the phone

TorBox's own search service (search-api.torbox.app) isn't documented for Essential and its host didn't resolve,
so the app searches **Nyaa** instead and adds the pick with `createtorrent` (main API, Essential has API access).

- `lib/torbox/search.dart`: `NyaaClient.search` (RSS `?page=rss&q=&c=&f=`, 75 results, parsed with regexes,
  no xml package), `magnetFor` (hash + public trackers), `parseMagnet` (link inside text, bare hex, base32).
- `TorboxClient.addMagnet` (multipart POST createtorrent → torrent_id) and `checkCached` (`checkcached?format=list`;
  `parseCached` also accepts the object shape, since the exact response wasn't confirmed from the docs).
- `lib/ui/add_torrent_screen.dart`: library app bar ＋ → search, category chips (All / English / Raw, remembered),
  Trusted, Cached-only, sort. Cached results (⚡) sort first. "Magnet link" pastes from the clipboard.
- `magnet:` is registered in Info.plist, so a magnet link tapped in Safari opens Kagayaku, which offers to add it
  (`AppServices.incomingMagnet`; cold start reads `defaultRouteName`; `onGenerateInitialRoutes` keeps the library
  as the first route). Log lines: `nyaa: …`, `torbox: N of M cached`, `torbox: added …`.
- To verify on the phone: that checkcached marks known-cached releases, and that the magnet handler wins over any
  other installed torrent app.

## Phase 5 (study features) + new home screen: awaiting the user's test

- **Analysis** (`lib/app/analysis.dart`, `analyzeTrack`): on `Isolate.run` with its own read-only DictionaryDB +
  Translator (`DictionaryService.rulesJson`). It tokenizes every line of the shown subtitle file and runs
  `computeCoverage`, giving unknown words per line (i+1 = exactly 1, -1 = song line) and the episode coverage. It
  also fills the player's colouring cache. The summary goes to the episode state as `cov`
  `{pct, unknown, i1, words}`, and the episode list shows it. It runs on each TrackSub select, and again when the
  dictionary finishes unpacking. The log line is `analysis: N lines in X ms: …`.
- **Transcript** (`lib/ui/transcript_panel.dart`): the top-bar list button (file subtitles only) opens a right
  panel. The current line follows playback, unless the user scrolled within 5 s. It has "i+1 only" and line
  colours. A tap seeks to the line and pauses; then the user taps words in the subtitle as usual.
- **OP/ED skip:** mpv chapters (`chapter-list/N/title|time`) → `songRegion` (ported). Without OP/ED chapters,
  runs of ♪ lines (gaps < 15 s, ≥ 45 s; `songRunsFromLines`) are used. A "Skip opening/ending" button appears
  top-right while inside one.
- **Mining history** (`lib/ui/history_screen.dart`, library menu): QueuedCard now stores torrent/file/ts/show/
  episode, and the queue keeps 1000 sent cards. A tap opens the episode at the mined moment
  (`PlayerScreen.startMs`); `AppServices.shows` holds the last library.
- **Home** (`lib/ui/home_view.dart`):
  - "Continue watching" shows the last-opened episode per show (or "Up next" if it was finished), with the frame
    where you stopped. The player saves frames to `thumbs/` (25 s after opening, every 90 s of playback, and on
    back).
  - A poster grid with AniList covers (`lib/app/library_art.dart`): a GraphQL search by show title, one request
    at a time, cached in `covers/`; misses are remembered in `cover_tried`.
  - Order: by the new episode-state field `played` (written by the player's `_saveState`), then TorBox order.
  - Episode rows show the frame and the coverage line.

## Phase 4 (away from home): tested OK on build #12 (2026-12-04)

Downloads (1–1.25 GB in ~1.5 min, survived an app restart), local playback, Jimaku subtitles prefetched, 588 ms
local clips, known-words colours, Anki sending: all confirmed. The airplane-mode / offline-banner path hasn't
been exercised yet. After build #12, the hwdec restart only runs after a real background trip (`paused`), not
after Control Center (`inactive`).

- **Downloads** (`lib/app/downloads.dart`, `background_downloader` 9.6): iOS background URLSession, group
  `episodes`, task id `ep_<torrent>_<file>`. Files go to `ApplicationSupport/downloads/<torrent>_<file>.<ext>`;
  the folder is excluded from backup (`excludeFromBackup` on the `kagayaku/app` channel). The URL is the TorBox
  permalink (it redirects to a fresh CDN link). `requiresWiFi` unless "Download on mobile data" is on. State
  comes from the plugin's database at start (`FileDownloader().start()`). Completed records whose file is gone
  are dropped.
- **Subtitles prefetched at download time:** the torrent's subtitle files (TorboxClient now caches `download()`
  on disk under `ApplicationSupport/torbox/files`). Otherwise, with the show's Jimaku entry, the best Jimaku file
  is cached and saved as the episode's `sub`/`jimaku_url`, so the player loads it offline via
  `_loadJimakuSaved`.
- **Offline library:** `myList` saves the last response (`torbox/mylist.json`). Without a connection it returns
  that and sets `offlineSince`; the library shows an "Offline" banner.
- **Player:** plays the local file when downloaded (`_mediaUrl`); sentence clips cut from it, which is instant.
  "Delete watched downloads" deletes on close within the last 2 min.
- **Mobile data** (`downloads_ui.dart` `confirmStream`, checked before opening or switching episodes):
  - offline + not downloaded → explain and refuse;
  - cellular → follow the ask / allow / never rule, showing the file size and offering "Download on Wi-Fi".
  - Settings are in library menu → Downloads (with the list, sizes and delete).
- Not done yet from PLAN §5.1: magnet sharing (phase 6).

## Build #10 feedback (tested: cooler, Anki sending works, controls fine) and what followed

- Toasts ("Queued for Anki", "Sent N cards") were SnackBars at the bottom, over the subtitle line. The player now
  draws its own toast at the top (`_toast`); `AnkiQueueButton(onMessage:)` routes the queue's result there.
- "‹ Line": in the first **3 s** of a line it goes to the previous line (was 1.5 s); later it restarts the line.
  The user asked for "a larger grace period"; if they meant the other direction, flip the threshold.
- **Unknown-word colours (phase 5 underlines, pulled forward):**
  - `tools/publish_known.py` (run on the PC) reads the desktop's `%APPDATA%/Kagayaku/app.db` known_words table,
    which desktop Kagayaku refreshes from Anki. It uploads `known_words.json` (`{version, updated, words:
    {term: status}}`, ~12k words, 222 KB) to a **secret Gist**. The token and Gist id live in
    `%APPDATA%/Kagayaku/gist.json`, never in the repo. It prints the raw URL.
  - Phone: library menu → Known words (URL + switch). `KnownWordsService` (`lib/app/known_service.dart`)
    caches the snapshot and spreads statuses to all spellings (`buildWordIds` on an isolate with its own
    read-only db connection). It also keeps words mined on the phone (`settings.minedWords`) as "mined".
  - Player: lines are tokenized (`tokenize`, main isolate, one line per timer tick, 3 lines ahead). Colours:
    unknown vocabulary orange, mined purple, Anki new/learning underlined blue/yellow, mature plain. Nothing is
    coloured "unknown" until a snapshot exists.
- The desktop folder (`../kagayaku`) isn't a git repo, so a desktop "publish automatically" hook wasn't added;
  the user reruns the script after the desktop app has refreshed from Anki.

## Issue 1 (done): "Is the next episode button supposed to skip 5 seconds?"

The ⏭ button (`Icons.skip_next`, tooltip "Next line") in `lib/ui/player_screen.dart` (`_chrome()`) jumps to the
next subtitle line's start. It looks like a next-episode button. With mis-timed or sparse subtitles, it seems to
skip a few seconds.

To fix:
1. Make the line buttons look like line navigation. For example, use `Icons.keyboard_arrow_left`/`right`, or
   small "‹ line"/"line ›" text buttons next to "replay line". Keep the swipe on the subtitle line.
2. Add real previous/next **episode** navigation:
   - Pass the show's episode list and the index to `PlayerScreen`. `EpisodesScreen` in `library_screen.dart` has
     `widget.show.episodes`.
   - Add ⏮/⏭ episode buttons in the top bar.
   - Near the end, or on `completed`, show a "Next episode" prompt.
   - Switch with `Navigator.pushReplacement`, so position saving and dispose still run.

## Issue 2 (not reproduced since; backlog): Jimaku subtitles stop matching after scrubbing further into the episode

The start of the episode matched. Further in, the lines are off. The offset isn't constant, so the existing
±0.1 s/±1 s delay buttons (long-press = 1 s) can't fix the whole episode.

Likely causes, in order:
- (a) **A different release with a different cut:** an extra or missing scene, a different OP/ED length, a
  recap or eyecatch. The result is a constant offset that **steps** at a cut point.
- (b) **A frame-rate mismatch:** a 25 fps (PAL) timed file against a 23.976 fps video gives an offset that
  **grows linearly**, about 4%, roughly 1 minute by the end.
- (c) A bug: unlikely, because `_currentText` is stateless (`track.lineAt(_pos)` with `track.delay`). Still,
  confirm that `_pos` follows seeks, and that `delay` isn't reset by `_register` when a track is reloaded.

**Diagnose first:**
- The log line `jimaku: <file name>: N lines` names the file that was picked. Judas releases are BD-based.
- Offline, use Python and the Jimaku API (the key comes from the user, not the repo). Download several Bocchi E01
  files (BDRip, Recluse BD, HDTV, SubsPlease, Netflix) and compare their line start times pairwise: is the
  difference a constant, a step, or linear?
- Ask the user whether the mismatch is a jump at one point or grows steadily. Ask them to try a 2nd/3rd candidate.

**Fixes, in order of value/cost:**
1. **Quick candidate switch:**
   - The subtitle menu lists the other ranked Jimaku files for this episode. Keep the last `files()` result and
     add "Other Jimaku files" with one-tap loading.
   - Remember per show which release pattern worked (the group tag / source token from `releaseTokens`). Rank it
     first for the next episodes: `jimakuEntryFor` → store `{entry, pattern}`.
2. **Duration sanity in ranking:**
   - Download the top ~5 candidates (about 40 KB each, cached by `JimakuClient.download`).
   - Penalize files whose last line ends after the video's duration, or much earlier than it.
3. **"Sync here" with anchors (handles steps and drift):**
   - Replace the single `SubTrack.delay` with a time map: a list of (subtitle ms → video ms) anchors.
     - With 1 anchor it behaves exactly like `delay`.
     - With ≥2 anchors it's piecewise linear, with the edge offsets held flat beyond the ends.
   - `videoStart/videoEnd/lineAt/nearestIndex/overlapping` in `lib/core/subtitles/model.dart` go through it.
   - Keep the desktop parity tests passing: the default is an empty map, which means delay 0.
   - UI: a "Sync" button. When the user hears a line, it shows the 5 nearest lines; tapping the one being spoken
     adds an anchor at the current position. Save anchors per episode in settings (`delay:<key>` → `map:<key>`).
4. **Automatic audio alignment (bigger task):**
   - Use the hidden-mpv PCM trick from `SentenceClipper` (`lib/anki/media.dart`) at 8 kHz mono.
   - Sample ~6 windows of ~40 s spread over the episode. Each pays a stream open of 2–6 s, so run in the background.
   - Run a simple VAD (frame energy in the 300–3000 Hz band + a threshold) → speech mask. Cross-correlate it with
     the subtitle line mask over ±30 s per window → one offset per window.
   - Fit constant / step / linear → anchors for the time map. Toast "Synced automatically", with undo.
   - Prototype on Windows first (see "Testing mpv on Windows").

The desktop `estimateOffset` (`lib/core/subtitles/sync.dart`) aligns against an English *subtitle* track. It only
helps when an English file exists, which isn't the case for Bocchi (Judas).

## Testing mpv on Windows (no phone needed)

The desktop app's libmpv is at `../kagayaku/resources/bin/libmpv-2.dll`, and `../kagayaku/.venv` has python-mpv.
`ffmpeg` is installed. `tools/mpv_cliptest.py` sets the same options as `SentenceClipper` (with media_kit's
`keep-open=yes` / `idle=yes`) and checks the WAV.

```
ffmpeg -f lavfi -i "sine=frequency=440:duration=60" ... test.mkv     # see git history / the script for the full line
../kagayaku/.venv/Scripts/python.exe tools/mpv_cliptest.py test.mkv out.wav
```

Measured: 5.5 s of audio in 30 ms; `eof-reached` fires at `end`; the header is finished on terminate
(WAVE_FORMAT_EXTENSIBLE, handled by `normalizeWav`).

## Code map (phase 2–3 additions)

- `lib/app/`:
  - `services.dart`: `AppServices.instance` (settings, media server, dictionary, card queue, clipper, voice).
  - `settings.dart`: JSON settings, per-episode state, Jimaku key/entries, Anki deck/type.
  - `library.dart`: shows and episodes from TorBox.
  - `dictionary_service.dart`: unpacks the bundled gzipped db.
- `lib/ui/`:
  - `library_screen.dart`, `player_screen.dart` (subtitle source choice, lookup, ＋ Anki → `_addCard`).
  - `subtitle_view.dart`, `lookup_panel.dart`, `jimaku_sheet.dart`, `anki_queue.dart`.
- `lib/subs/jimaku.dart`: the API client, zip extraction, `rankForEpisode` and `releaseTokens`.
- `lib/anki/`:
  - `media.dart`: `scaleScreenshot`, `normalizeWav`, `SentenceClipper` (hidden mpv), `WordVoice` (the
    `kagayaku/tts` channel).
  - `card_queue.dart`: the persistent queue and the AnkiMobile addnote/x-success round trip.
- `lib/spike/`: the phase-0 diagnostics, still reachable from the library menu → Diagnostics.
  - `log.dart` is the app log.
  - `media_server.dart` serves card media on 127.0.0.1:8787.
- CI (`.github/workflows/ios.yml`):
  - The test job: analyze, fixture freshness, tests, full-dictionary parity, then gzips the dictionary as an artifact.
  - The ios job: puts it in `assets/dictionary/` and builds the unsigned .ipa.

## Pitfalls already hit

- Bash heredocs that contain Python with mixed quotes broke twice. Write the edit script to the scratchpad with
  the Write tool and run it with `python -X utf8 script.py`. Plain `python` uses cp1252 on this machine.
- Dart sort isn't stable; the core uses `stableSort`. Python `re` semantics are emulated in `pyre.dart`.
- media_kit: call `setProperty` only after initialization (the default `waitForInitialization`). Earlier it
  crashed natively. mpv runs with `keep-open=yes`, and completion is reported via `eof-reached`.
- Hide media_kit's own `SubtitleView` when importing (`hide SubtitleView`); the app draws its own.
- Any test touching `CardQueue` needs `TestWidgetsFlutterBinding.ensureInitialized()` (lifecycle observer).
- The first player build saved `sub: 'emb:auto'` for opened episodes. That value is ignored on purpose (it was
  mpv's English pick).
- Flutter is at `C:\Users\User\flutter\bin\flutter` (3.50.1). Import `package:material_ui/material_ui.dart`;
  the old flutter/material import is deprecated in this SDK.

## After the two issues: remaining phases (PLAN.md §7)

- **4. Away from home:** first cut done (see above); the known-words Gist is also done.
  - Background download of an episode and its subtitles to the phone (`background_downloader`); downloaded
    episodes play, mine and clip locally, which is instant.
  - Offline mode; a mobile-data rule (ask/allow/never) with the file size shown.
  - A known-words Gist: the desktop publishes it, the phone reads it (`lib/core/known.dart` already ports the
    logic).
- **5. Study features:** first cut done (see above). known/new word underlines; i+1 sentences; coverage per episode; mining from a
  transcript list; history; OP/ED skip (`songRegion` / chapters are ported).
- **6. Polish:** magnet sharing to TorBox (`createtorrent`), a settings screen (subtitle size, pause on lookup,
  voice choice via the `voices` channel method), log viewer cleanup.
