# Kagayaku Mobile: plan for a personal iPhone version

Goal: watch anime on the iPhone, streamed from TorBox or downloaded to the phone. Tap a word in the Japanese
subtitles to look it up, and add a card to AnkiMobile with the same `hiyou` fields as desktop Kagayaku: word,
sentence, translation, screenshot, sentence audio and word audio.

**Decided (2026-12-03)**

- **No Mac.** Develop on Windows, build the iPhone app in the cloud, and sideload it.
- **TorBox Essential.** The `requestdl` download links are available; the HLS `createstream` endpoint (Pro only) is not.
- **AnkiMobile with `hiyou` synced.** AnkiMobile is the only way cards are added.
- **Must work away from home.** Nothing may depend on the home PC being on.

---

## 1. Verdict

**It's viable without a Mac.** The cost is a slower test loop on the phone (about 10–15 minutes from a code
change to running on the iPhone). Away from home, the app needs only:

- **TorBox:** the internet, while streaming or downloading.
- **AnkiMobile:** installed on the same phone. Adding a card works **offline**.

Everything else is local: dictionary, subtitles, known words and the card queue. An episode downloaded
beforehand works fully offline, on a plane for example.

| Risk | Plan | Spike |
|---|---|---|
| Building and signing without a Mac | Flutter, a cloud macOS build, Sideloadly or SideStore (§2) | S0 ✅ |
| Media for AnkiMobile cards | A small web server inside the app, which AnkiMobile downloads the media from (§4.1) | S2 ✅ |
| Sentence audio from a stream | libavformat called from Dart (works, S3); slow over the network, so clips are cut in the background after queueing (§5.3) | S3 ✅ |
| Full transcript when streaming | Subtitle files in the torrent, then Jimaku, then a transcript built as you watch (§5.2) | S4 |
| No HLS on Essential means full-size files on mobile data | Download to the phone on Wi-Fi; stream on mobile data only if you choose to (§5.1) | — |

---

## 2. Toolchain: Flutter on Windows, built in the cloud

- **Flutter + [media_kit](https://github.com/media-kit/media-kit)** (libmpv; MKV, HEVC 10-bit, ASS, track
  selection, screenshots, the current subtitle text as it plays).
- **Development on Windows:** the app also runs as a **Windows desktop app** with the same media_kit player.
  The TorBox library, player, subtitle overlay, tap lookup, card building and transcript can all be built and
  debugged there, with Flutter hot reload.
  - On Windows, a development-only sender sends cards through your desktop AnkiConnect, so the whole flow can
    be tested at home.
- **iPhone build:** a cloud macOS machine runs `flutter build ios --release --no-codesign`, then packages
  `Runner.app` into an unsigned `.ipa`.
  - **Codemagic** (free personal tier with Mac minutes; easiest), or
  - **GitHub Actions** `macos-latest`. Free and unlimited on a *public* repo. On a private repo, macOS minutes
    count 10×, so about 15–20 builds a month on the free plan.
- **Installing and signing (no Mac needed):**

  | | Free Apple ID | Apple Developer ($99/yr) |
  |---|---|---|
  | Install | Sideloadly from Windows; **SideStore** refreshes it on the phone | Sideloadly |
  | Expires | **After 7 days.** With Sideloadly alone, a trip longer than 7 days means the app stops opening. **SideStore refreshes it on the phone over Wi-Fi or mobile data**, so use SideStore. | After 1 year |

  **Recommendation:** start with free Apple ID + SideStore (one-time setup from Windows: a pairing file plus
  SideStore's VPN app). Switch to the paid account if refreshing becomes a nuisance.
- **Debugging on the iPhone without Xcode:**
  - an in-app log viewer with a share button for the log file;
  - `idevicesyslog` (libimobiledevice for Windows) to stream the device log over USB;
  - all iPhone-only code kept small and behind interfaces, so most bugs show up on Windows first.
- **Rule:** **no native Swift code** unless a spike requires it. Everything iPhone-specific goes through Dart,
  `dart:ffi` or existing plugins. Swift written without a Mac can only be checked by a cloud build.

---

## 3. What carries over from desktop Kagayaku

About **1,500 lines** of Python are ported to Dart, file by file.

| Desktop module | Mobile (Dart) |
|---|---|
| `dictionary/deinflect.py` + `data/ja_transforms.json` | Port it; reuse the JSON rules unchanged |
| `dictionary/kana.py`, `translator.py`, `subtitles/tokenizer.py` | Port them (the longest-match lookup Yomitan uses; no MeCab) |
| `dictionary/db.py` + **`dictionary.db`** | Same schema, opened read-only with `sqflite`. **The cloud build makes the database** by running the existing Python importer on `data/dictionaries/*.zip`, then puts it in the app bundle (about 100 MB; too big to commit to git). No importer on the phone. |
| `subtitles/loader.py`, `sync.py`, `model.py` | Port them; a small ASS/SRT/VTT parser replaces `pysubs2` |
| `anki/card_builder.py`, `template.py` | Port them (`{expression}`, `{sentence}`, `{explanation}`, `{pitch}`, `{frequency}`…) |
| `anki/known_words.py` | Becomes the reader for the known-words snapshot (§4.2) |
| `storage.py` schema, `config.py` | Reuse them (`mined_cards`, `file_state`, `known_words`; settings as JSON) |
| `tests/` | `tools/export_fixtures.py` writes the expected Python results to JSON, and the Dart tests must match them. This runs on every cloud build. |

---

## 4. Anki: AnkiMobile only, works anywhere

### 4.1 Adding cards

```
anki://x-callback-url/addnote?type=hiyou&deck=Japanese%20Mined%20Cards
  &fldFront%20target%20word=持参
  &fldFront%20sentence=こちらが<br><strong>持参</strong>した…
  &fldBack%20translation=…
  &fldBack%20explanation=<p>持参 (じさん) ★★★★</p><p>∙ bringing; taking; carrying</p>
  &fldBack-Image=http://127.0.0.1:8787/m/7f3a.jpg
  &fldBack-audio=http://127.0.0.1:8787/m/7f3a_w.m4a
  &fldBack-audio-example=http://127.0.0.1:8787/m/7f3a_s.m4a
  &tags=kagayaku%20Violet_Evergarden&x-success=kagayaku://added
```

- AnkiMobile downloads any field value that is a URL ending in an image or audio extension, and attaches it as
  media ([docs](https://docs.ankiweb.net/ankimobile/url-schemes)).
- Kagayaku serves the files from a `dart:io` web server on **127.0.0.1**. Both apps are on the phone, so this
  works **without internet**.
- **Spike S2 checks** that iOS doesn't suspend Kagayaku before AnkiMobile has downloaded the files (2–3 small files,
  under a second). Ways to keep it alive, tried in this order:
  1. a background task (about 30 s of grace time, through a small plugin);
  2. keeping the audio session active, since this is a video player with the *audio* background mode;
  3. last resort: putting the media on a private storage bucket instead (needs internet).
- **Queue mode (default):** cards are saved locally while you watch; nothing switches apps. **Send N cards
  to Anki** then works through the queue: open URL → AnkiMobile adds the card → `x-success` returns to
  Kagayaku → next card.
  **Instant mode** (optional): add each card right away.
- A queued card stays in the queue until `kagayaku://added` comes back, so no card is lost if a step fails.
- **Duplicates:** AnkiMobile rejects duplicates itself (no `dupes=1`). Kagayaku also checks its own mined
  history and the known-words snapshot before queueing a card.
- Media formats: **JPG** (640 px) and **m4a or WAV** audio. AnkiMobile goes by file extension, so WebP and MP3
  are avoided until S2 confirms they work.

### 4.2 Known words away from home

AnkiMobile can't be queried, so the phone keeps a **snapshot**:

1. Desktop Kagayaku gets **File → Publish known words**. It writes `known_words.json` (term, reading,
   status) and uploads it to a **private GitHub Gist**. It does this automatically after each refresh.
2. The phone downloads the Gist when it has internet (one token, read-only) and keeps a local copy for offline use.
3. Words mined on the phone are added to the local list immediately (the purple "mined" state) and stay until the
   next snapshot includes them.

As a result, known-word underlines, i+1 markers and coverage work anywhere. They're only as current as the last
time the desktop app ran, which is fine, because statuses change slowly.

### 4.3 Word audio

`flutter_tts` with **AVSpeechSynthesizer** voices (Kyoko or Otoya; download the *Enhanced* or *Premium* versions
in iOS settings), rendered to a file for `{word-audio}`. Works offline. VOICEVOX isn't available away from home.

---

## 5. Playback and TorBox (Essential)

### 5.1 Library, streaming and downloads

- `GET /v1/api/torrents/mylist`: torrents with their `files`. The list is cached for 10 minutes;
  `bypass_cache=true` on pull-to-refresh. The API key is stored in the iOS Keychain (`flutter_secure_storage`).
- **Stream:** `GET /v1/api/torrents/requestdl?token=…&torrent_id=…&file_id=…&redirect=true` gives a
  **permalink**. Each request to it redirects to a fresh download link, so the 1–3 h time limit doesn't matter.
  mpv follows the redirect and seeks with range requests (checked by spike S1).
- **Download to the phone** (recommended without HLS): a background download (`background_downloader`)
  of the episode, plus its subtitle files, to the app's storage. It continues when the app is closed. Downloaded
  episodes play and mine **fully offline**. Delete after watching (a "watched → delete" option).
- **Mobile data:** a full HEVC release is roughly 300 MB–1.5 GB per episode. The app shows the file size and warns
  before streaming on mobile data. Settings: *Stream on mobile data: ask / allow / never*.
- Optional: add a magnet link (`createtorrent`) from the phone, for example by sharing a link to Kagayaku.
- The token is part of the permalink URL, so it's removed from logs.

Episode list: video files sorted with the desktop episode matcher. Subtitle files in the same torrent are
matched to their episode automatically.

### 5.2 Subtitles, in order of preference

1. **`.ass/.srt` files in the torrent.** Downloaded through `requestdl` (a few KB each), so the full transcript
   is ready at once.
2. **[Jimaku](https://jimaku.cc) search** (needs a free API key). Search by show name, choose the episode file;
   cached once downloaded. The existing auto-sync aligns it to the English track. (The endpoints still need
   checking: the API docs page is rendered by JavaScript.)
3. **Embedded tracks:** media_kit provides the current line (primary and secondary) as it plays. Tap lookups
   and the translation field work. The transcript **fills in as you watch**. With a downloaded episode, the
   full embedded track is read from the local file, so the transcript, coverage and i+1 are all available.
4. Import from the Files app.

Kagayaku draws the subtitles itself, so each word can be tapped; mpv's subtitle rendering is turned off.

### 5.3 Card media

- **Screenshot:** media_kit `screenshot()` (the video frame without subtitles), scaled to 640 px JPG in Dart.
- **Sentence audio** (spike S3, tested 2026-12-03): `dart:ffi` calls into the libavformat/libavcodec libraries
  that media_kit ships for iOS (FFmpeg 6.0; demuxers and decoders only, **no muxers or encoders**). For each card:
  1. Open the downloaded file, or the stream's CDN URL (resolve the TorBox redirect once).
  2. Seek to `start − 150 ms`.
  3. Decode the selected audio track until `end + 250 ms`.
  4. Mix down to mono, 24 kHz (swresample).
  5. Write **WAV** in Dart (about 250 KB per clip). AnkiMobile accepts WAV (S2).

  Measured over the network: open 2.5–4.7 s, seek 2.9–5.6 s. So for streams, **one libav context stays open per
  episode in a background isolate** (the open cost is paid once, when the episode starts), and clips are cut **after**
  you tap ＋, while you keep watching: the card waits in the queue anyway. Downloaded episodes are local: instant.
  mpv's `dump-cache` (cut from the in-memory cache) doesn't work: the FFmpeg build has no Matroska muxer.

  On Windows during development, `ffmpeg.exe` runs behind the same interface.
- **Update 2026-12-04 (phase 3):** sentence audio uses a second, hidden mpv instead of FFI decoding:
  `vid=no`, `ao=pcm`, `ao-pcm-file=…`, `audio-channels=mono`, `audio-samplerate=24000`, `audio-format=s16`,
  `start`/`end` = the line ± padding. mpv's PCM output runs far faster than real time (5.5 s of audio in 30 ms
  from a local file with libmpv on Windows), uses mpv's own decoders and resampler, and needs no FFmpeg struct
  offsets. Over the network each clip pays the stream open (2–6 s) in the background.
  Word audio: AVSpeechSynthesizer.write through a small method channel in AppDelegate.swift (16-bit PCM → WAV).
- **Mining from the transcript:** the same path at that line's timestamps; a hidden second player takes the
  screenshot.

### 5.4 Touch interface

| Desktop | iPhone |
|---|---|
| Hover a word | **Tap a word**: pause and show the popup (frequency, pitch accent, definitions, **＋ Anki**) |
| A / D / S | Swipe left / right on the subtitle = previous / next line; double-tap = replay the line |
| Space | Tap the video |
| Z / X delay | ± in the subtitle menu (saved per episode, as on desktop) |
| P auto-pause | Toggle in the menu |
| T / H panels | Bottom sheet or sidebar: Transcript · History · **Queue** |
| N skip OP/ED | Skip button from chapter names |

---

## 6. Architecture

```
kagayaku_mobile/ (Flutter, iOS 17+ and Windows for development)
├─ lib/core/         pure Dart; tested against the Python fixtures
│  ├─ dictionary/    deinflector, kana, translator, dictionary_db (sqflite, read-only)
│  ├─ subtitles/     parser (ass/srt/vtt), sync, tokenizer, episode_matcher
│  ├─ anki/          card_builder, templates, known_words, card_queue
│  │                 senders: AnkiMobileSender (iOS), AnkiConnectSender (Windows development only)
│  └─ storage/       app_db, settings
├─ lib/media/        player (media_kit), clip_extractor (FFI on iOS, ffmpeg.exe on Windows), media_server, tts
├─ lib/torbox/       client, downloads, secure storage
├─ lib/ui/           library, player + subtitle_overlay + popup, transcript, history, queue, settings
├─ tools/            build_dictionary.py (desktop importer), export_fixtures.py
└─ .github/workflows or codemagic.yaml   tests → build dictionary.db → unsigned .ipa
```

---

## 7. Phases

| # | Phase | Contents | Rough effort (evenings) |
|---|---|---|---|
| 0 | **Spikes** | **S0** a trivial Flutter app → cloud build → installed on the iPhone with SideStore · **S1** media_kit plays a TorBox permalink on the iPhone (HEVC 10-bit, seeking, Japanese audio track) · **S2** AnkiMobile `addnote` with media from the in-app server, on an iPhone in airplane mode · **S3** FFI libavformat clip from the permalink, in under 2 s · **S4** a full Japanese subtitle file for one real show (torrent / Jimaku) | 5–8 |
| 1 | Core port | Dictionary, deinflection, tokenizer, subtitle parsing and sync, card builder; the fixtures pass in the cloud build | 6–10 |
| 2 | Player MVP (on Windows first) | TorBox library, player, subtitle overlay, tap → popup; then on the iPhone | 6–8 |
| 3 | Anki | Screenshot, clip, TTS, card queue, AnkiMobile sender with `x-success` | 5–7 |
| 4 | Away from home | Background downloads, offline mode, mobile-data rules, known-words Gist (desktop publishes it, phone reads it) | 4–6 |
| 5 | Study features | Underlines, i+1, coverage, transcript mining, history, OP/ED skip, resuming playback | 6–8 |
| 6 | Polish | Jimaku search, magnet sharing, log viewer, settings | open-ended |

**Stop or continue after phase 0:**
- S0 or S1 fails → the plan isn't viable without a Mac. Reconsider a second-hand Mac mini.
- S2 fails → the media goes on a storage bucket (adding cards then needs internet).
- S3 fails → a small native AVFoundation plugin.

---

## 8. Desktop-side changes

1. Put the desktop repo in git, and make it importable by the mobile repo's build (a submodule, or copy the
   `app/dictionary` importer into `tools/`).
2. `tools/export_fixtures.py`: expected results for the port.
3. **Publish known words** to a private Gist (automatically after each refresh).

## 9. Still to decide

- Repo visibility: a **public** GitHub repo gets unlimited free macOS builds. Otherwise private repo + Codemagic.
- A Jimaku API key and a GitHub token for the Gist (both free).
