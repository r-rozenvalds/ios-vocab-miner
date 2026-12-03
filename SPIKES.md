# Phase 0 spikes: how to run them

The spike app has four tabs: **TorBox** (S1), **Anki** (S2), **FFmpeg** (S3) and **Log**. The log is also written
to `spike.log`, which you can open in the Files app under *On My iPhone → Kagayaku Mobile*. Use **Copy log** and paste
the log back to Claude.

## S0: build and install (no Mac needed)

1. Push this repo to GitHub. Pushing to `main` runs the workflow `.github/workflows/ios.yml`: tests on Linux, then
   the iPhone build on macOS (about 10–15 min). You can also start it by hand under *Actions → ios → Run workflow*.
2. Download the artifact **Kagayaku-ipa-N** (a zip that contains `Kagayaku-N.ipa`) from the workflow run.
3. Install it from Windows:
   - **Sideloadly** (https://sideloadly.io): plug in the iPhone, drop in the `.ipa`, sign in with your Apple ID.
     Needs iTunes and iCloud installed from Apple's website (not the Microsoft Store versions).
   - On the iPhone: *Settings → General → VPN & Device Management*, trust your Apple ID. Then
     *Settings → Privacy & Security → Developer Mode → On* (the phone restarts).
4. Later, set up **SideStore** so the app renews itself while you're away. Do this once S0 works.

**S0 passes when** the app opens and the Log tab shows `media server listening on 127.0.0.1:8787`.

## S1: TorBox streaming

1. On the TorBox tab, paste your API key (from torbox.app → Settings → API) and press **Load**.
2. Expand a finished torrent. Tap the network icon next to an episode: the log should show `HTTP 206` and a `content-range`.
3. Tap the episode to play it. Check the following:
   - It starts within a few seconds. The log shows `S1: file loaded after N ms`.
   - The green line at the top shows `hwdec-current=videotoolbox` and `video-codec=hevc…` (or h264), with
     `pixelformat` such as `yuv420p10` for 10-bit releases.
   - `aid` points to the Japanese track (see the `tracks:` line in the log).
   - **Seek 50%** and ±10 s respond quickly.
   - Subtitle text appears at the bottom, if the file has an embedded subtitle track.
4. Press the camera button to take a screenshot. The Anki test card then uses that frame.

## S2: AnkiMobile with media from 127.0.0.1

1. Anki tab: check the deck and note type (`hiyou`). Press **Send test card to AnkiMobile**.
2. AnkiMobile opens and adds the card, then returns to Kagayaku through `x-success`. The log should show:
   - `lifecycle: inactive/hidden/paused`, then
   - `media server: GET /m/spike_….jpg` and `…_w.wav` (AnkiMobile downloading the media), then
   - `deep link received: kagayaku://anki/added?id=…`.
3. In AnkiMobile, open the card (search `tag:kagayaku_spike`). Check that the image shows and the audio plays.
   Delete the test cards afterwards.
4. Repeat in **airplane mode**, and once with the **PNG** option. Note whether WAV audio works.

**S2 passes when** the media requests arrive and the card has both the image and the audio. If the GETs never arrive,
iOS suspended the app too early. That's the planned fallback case (a background task or keeping the audio session active).

## S3: FFmpeg from Dart

1. FFmpeg tab: press **Check symbols**. It should print the `libavformat` and `libavcodec` versions.
2. Play a TorBox episode first, then press **Probe stream** (seek 600 s). Note the times for open, seek and reading the
   packets, and the decoder name (aac / ac3 / opus / flac…).

**S3 passes when** the symbols resolve and seek + read takes under about 2 s on Wi-Fi.

## S4: subtitles

Done separately: check, for a show you watch, whether the torrent has `.ass/.srt` files (the subtitle icon on the
TorBox tab) and whether Jimaku has the episode.

## S3b: sentence audio from mpv's cache (no network)

Streaming probes (S3) took 2.5–4.7 s to open and 2.9–5.6 s to seek: too slow per card. mpv already keeps
about 190 s of the stream in memory, so instead: play an episode for at least 10 s, then press the **scissors**
button in the player. It runs mpv's `dump-cache` for the last 6 s into a temp file and reads that file's audio with libav.

**S3b passes when** the dump and the local read together take well under 1 s.
