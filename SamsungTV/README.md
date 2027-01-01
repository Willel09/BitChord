# BitChord for Samsung Smart TV

A Tizen web app with two sources:

- **YouTube Music**, straight from the TV. No computer needed.
- **Your own files**, streamed from the **BitChord TV Companion**, a small Python program on a computer on the same network.

```
SamsungTV/
  app/                      the Tizen web app (this folder is what gets packaged)
    config.xml              Tizen TV widget config (tv-samsung profile, Tizen 4.0+)
    js/ytm.js               YouTube Music: library, search, streams, link with the Mac
    js/google.js            Sign in with Google: code on the TV, library through the TV client
    service/service.js      small on-TV relay for YouTube's API
    index.html, css/, js/   UI, remote handling, queue, player, companion client
  companion/
    bitchord_tv_server.py   the companion (Python 3.7+, standard library only)
  tools/                    installer script and package_wgt.py
  tests/                    logic, config, companion and UI tests
```

## YouTube Music

The TV shows your **YouTube Music** library (not your YouTube one), asked for the same way BitChord on the Mac and iPhone asks.

### Sign in with Google (default, no computer)

On the TV choose **Sign in with Google**, open google.com/device on your phone and enter the code. The TV keeps the tokens in its local storage and sends them to `youtube.com` only. **Settings → Remove sign-in** deletes them and revokes them at Google.

YouTube Music's web client refuses this kind of sign-in, so the library is asked through YouTube's TV client for the same `FEmusic_` pages (`js/google.js`). **Not yet confirmed with a real account.** If YouTube will not give the Music library this way, the TV says so and offers the Mac link; plain YouTube playlists are never shown instead.

With this sign-in Home shows general YouTube Music picks, not personal ones; new playlists must be made on the phone; unlisted songs are left out; pins and custom covers from the Mac are not there.

### Link with your Mac (alternative)

1. On the TV choose **Link with your Mac**. It shows a 12-character code.
2. In BitChord on the Mac, signed in to YouTube Music: **Settings → Playback → Install on Samsung TV…**, choose the TV, type the code, press **Send my sign-in to the TV…** and confirm.
3. From then on the TV works with the Mac off.

The send also carries pins, per-playlist track sorting, custom covers (as many as fit, newest first) and imported playlists; the TV keeps a copy. To refresh them, use **Send only pins and covers** with a new code, or pair the TV with the Mac's companion and leave sharing on.

**Security (Mac link).** What is sent is your YouTube sign-in (the session cookies): whoever has it can use your account as the Mac can. It goes over the home network only, encrypted (AES-256-GCM, key from the code with PBKDF2), to a listener that is open only while the code is on screen (5 minutes, 5 wrong tries). On the TV it is stored unencrypted in the app's local storage and sent only to `music.youtube.com`. **Settings → Remove sign-in** deletes it and everything copied from the TV; it does not sign out at Google. To cut off a TV you no longer have, sign out of that session in your Google account's security settings (this also signs the Mac out; sign in again).

**Expiry.** There is no fixed lifetime. Google ends a session when you sign out of it, change the password or it decides to. The TV then says so; link again.

**Risks.** This is YouTube's unofficial API. It can change or stop working, and using it may break YouTube's terms.

**Why the relay.** A packaged app may not call YouTube directly or set cookies. `service/service.js` does it on the TV itself.

## What it does

- **Browse:** Home (library summary, Shuffle all, Recently added, Albums, Artists), Albums, Artists, Songs (paged as you scroll), album and artist pages.
- **Playlists:** `.m3u` / `.m3u8` files anywhere in the music folders.
- **Lyrics:** a `.lrc` file with the same name as the song; **Lyrics** on Now Playing shows them, following the song when timed.
- **Search:** songs, albums and artists, matching as you type, ignoring case and accents.
- **Playback:** the TV's own audio decoder plays the actual file through HTTP range requests, so seeking works. Play, Shuffle, Add to queue, Play next, repeat off/all/one, shuffle on/off, and a Now Playing screen with Up next.
- **Queue:** jump to a song, move it up or down, remove it, or clear the queue. It is still there after a restart, paused at the same second (`js/resume.js`; no audio addresses are stored, and signing out removes it).
- **Lost connection:** the song stays, is retried with longer and longer pauses, and carries on from the same second. Only a song that is itself broken is skipped.
- **Sleep timer:** in Now Playing, 15, 30, 45 or 60 minutes or the end of the song.
- **Search** keeps the eight latest searches, with a Clear button.
- **Own playlists:** create, rename and delete, when linked with a Mac. YouTube does not offer this to the Google sign-in, and the library says so.
- **Language:** Swedish on a Swedish TV, otherwise English (`js/i18n.js`, one table).
- **Remote:** arrows move focus spatially, OK selects, Back steps back (on Home it first moves focus to the menu, then two presses in a row exit). Play/Pause, Play, Pause, Stop, ⏮ ⏭ and ⏪ ⏩ (10 s) work on every screen. On the Now Playing seek bar, Left and Right move 10 s. The colour keys are shortcuts: on a song, **B** (green) plays it next and **C** (yellow) adds it to the queue; in the queue, **A** removes, **C** moves up and **D** moves down. **D** (blue) elsewhere opens Now Playing. Smart Remotes without colour keys get the same actions from the ⋯ button on each row. Pointer clicks work too.

## Easiest: install from BitChord for Mac

**Settings → Playback → Install on Samsung TV…** walks you through it:

1. **Developer Mode on the TV.** Apps → press `1 2 3 4 5` → Developer mode **On** → Host PC IP = the Mac's address (shown in the guide). Turn the TV off and on again.
2. **Find the TV.** The guide searches your network and shows when the TV accepts installs.
3. **Install.** **Open TV Installer** packs `~/Downloads/BitChord.wgt` and opens [SmartTV Installer](https://github.com/Krishnakant010/smarttv-installer). Choose Samsung, type the TV's IP, pick that file, press Install and sign in to a Samsung account when the browser asks. The first run downloads Node.js (checksum-checked) and the installer (fixed commit) into `~/Library/Application Support/BitChord/tv-installer`, a few hundred MB.
4. **Play.** **Start sharing with the TV** runs the companion and shows the address and PIN to type on the TV. Needs Apple's command line tools (`xcode-select --install`) for Python.

The same installer without the app: `sh SamsungTV/tools/tv_installer.sh`. The rest of this file is the manual way.

## 1. Run the companion

On a Mac, Linux or Windows computer that has your music and is on the same network as the TV:

```sh
python3 SamsungTV/companion/bitchord_tv_server.py --music ~/Music
# add more folders with more --music options; --port 8765 is the default
```

It prints the address to type on the TV and a six-digit pairing PIN:

```
On the TV, enter server: 192.168.1.20:8765
Pairing PIN: 418093  (valid 10 minutes, single use)
Library ready: 4210 tracks, 352 albums, 198 artists (6.3s).
```

Keep it running while you listen. Allow incoming connections if the computer's firewall asks.

It reads MP3, M4A/AAC, FLAC, WAV, Ogg Vorbis and Opus. Titles, artists, albums, album artist, track and disc numbers, year and embedded artwork come from ID3v2/ID3v1, MP4, FLAC and Vorbis tags. When tags are missing it falls back to the `Artist/Album/NN Title.ext` folder layout, and it uses `cover.jpg`, `folder.jpg` or `front.png` from the album folder. Settings → **Rescan library** on the TV picks up new files.

Other commands:

```sh
python3 bitchord_tv_server.py --list-clients        # paired TVs
python3 bitchord_tv_server.py --revoke <client id>  # remove a TV and invalidate its links
python3 bitchord_tv_server.py --no-pair ...         # serve paired TVs without offering a PIN
```

### Security

- It only answers private, loopback and link-local addresses (10/8, 172.16/12, 192.168/16, 169.254/16, fc00::/7, fe80::/10). Everything else gets a bare 403.
- The TV pairs with the PIN the companion prints. A PIN is single-use, expires after 10 minutes and is locked for 30 s after 5 wrong tries. Pairing returns a random bearer token; only its SHA-256 hash is stored, in `~/.bitchord-tv/clients.json` (mode 600, folder mode 700).
- Files are never addressed by path. The TV only sees opaque IDs from the scanned index. Every file must resolve inside a `--music` folder, and symlinks that point outside it are skipped. Audio and artwork URLs carry an HMAC-SHA256 signature tied to the track, the paired TV and an expiry time (6 h for audio, 7 days for artwork), because `<audio>` and `<img>` cannot send headers. Revoking a TV invalidates its signed links straight away.
- It uses plain HTTP on the LAN; there is no TLS. Use it on a home network you trust, not on public Wi-Fi. Don't port-forward it.

## 2. Install on the TV

Samsung TVs only install **signed** packages. To sign with Samsung's own Tizen tools instead of the installer above:

1. Install **Tizen Studio** with the **TV Extensions** and **Samsung Certificate Extension** (Package Manager). This puts the `tizen` and `sdb` command-line tools in `~/tizen-studio/tools/` and `tools/ide/bin/`.
2. **Turn on Developer Mode on the TV:** open **Apps**, enter `12345` on the remote, switch Developer mode **On**, enter your computer's IP address, then restart the TV.
3. **Create a certificate profile** in Tizen Studio's Certificate Manager. Choose a **Samsung** certificate (not plain Tizen), and add the TV's DUID when asked, so the TV accepts the distributor certificate. Name it, for example, `bitchord`.
4. Check the app folder (optional):

   ```sh
   python3 SamsungTV/tools/package_wgt.py   # validates app/ and writes build/BitChord-unsigned.wgt for review
   ```

5. Sign, connect and install:

   ```sh
   cd SamsungTV
   tizen build-web -- app                                     # copies app/ to app/.buildResult
   tizen package -t wgt -s bitchord -o build -- app/.buildResult   # writes build/BitChord.wgt, signed with the profile
   cd build
   sdb connect <TV IP>
   sdb devices                                   # note the TV's serial, e.g. 192.168.1.30:26101
   tizen install -n BitChord.wgt -t <device name from sdb devices>
   tizen run -p BtChordTV1.BitChord -t <device name>
   ```

   Alternatively, open `SamsungTV/app` in Tizen Studio as an existing Tizen TV web project and choose **Run As → Tizen Web Application**.

6. On the TV, open BitChord, enter the companion's address and PIN with the remote (press OK on a field to open the on-screen keyboard), and choose **Connect**. The TV remembers the companion until you choose **Forget this TV** in Settings.

App IDs: package `BtChordTV1`, application `BtChordTV1.BitChord`. Change both in `config.xml` before publishing your own build.

## 3. Tests

```sh
sh SamsungTV/tests/run-tests.sh
```

- `tests/js/` runs in macOS's built-in JavaScriptCore (`jsc`), no Node needed. It covers remote key mapping and Tizen key registration, queue rules (repeat, shuffle, play next, move, remove), spatial focus geometry, LAN address validation, pairing, bearer headers, 401 handling, and the playback source flow: signed stream URL → `<audio>`, unsupported formats skipped, expired links refreshed once, a newer selection winning over a slow earlier load. Set `JSC=/path/to/jsc` on other systems.
- `tests/test_companion.py` builds real tagged MP3, FLAC, M4A and WAV files and checks tag parsing, library grouping, symlink containment, artwork, accent-insensitive search, PIN expiry and lockout, signature binding and expiry, private-address filtering, range requests, path traversal attempts, revocation, and that every response matches `tests/fixtures/contract.json`. The JS tests replay that same contract.
- `tests/test_config.py` validates `config.xml` (profile, IDs, privileges), the icon, file references, DOM IDs, icon CSS, and that the JS and CSS avoid features older TV engines lack. It also checks the `.wgt` holds exactly `app/`.
- `tests/ui/smoke.py` (macOS, needs a GUI session and Swift) is an end-to-end check. It starts a real companion, loads the app in an offscreen 1920×1080 WebKit view and drives it with remote key codes: browse to an album, play real audio, track-next, play/pause, ⋯ menu, queue, Now Playing seek, search, settings, a wrong PIN, and pairing from the setup screen. Screenshots go to `SamsungTV/build/ui-smoke/`.

## Scope and limitations

- **TVs:** built for Samsung Tizen TVs from 2018 onwards (Tizen 4.0+, 1920×1080 layout scaled by the TV). Older Orsay models are not supported.
- **Formats:** whatever the TV's decoder plays. MP3, AAC/M4A and WAV work on all supported models, and FLAC on most. Ogg and Opus vary by model; tracks the TV reports it can't play are skipped with a message. The companion does not transcode.
- **Background:** Samsung suspends web apps that leave the foreground, so music stops when you switch to another app or input. There is no lock-screen or system media panel integration.
- **Discovery:** you type the companion's address. There is no automatic discovery (mDNS/SSDP).
- **What only a real TV can confirm:** that its media engine plays the segmented stream (if it cannot, the app falls back to the plain address, and Settings > Playback check says which was used), and that the relay service starts. Signed-in pages were tested with stand-in data, not a real account.
- `tests/ui/chromium_player.js` (Electron, needs the internet) plays real YouTube audio, muted, through the TV's relay: whole length, seeking, the true end, a refused address. (`TV_LANG=sv-SE` runs them in Swedish.) `tests/ui/nav_walk.py` and `tests/remote-walk/` drive every screen with only the arrows, OK and Back and fail on anything a remote cannot reach.
