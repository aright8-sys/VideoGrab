<p align="center">
  <img src="Assets/AppIcon.png" width="128" height="128" alt="VideoGrab logo">
</p>

<h1 align="center">VideoGrab</h1>

<p align="center">
  <strong>Open the panel at the top of your Mac screen, paste a link and download.</strong>
</p>

<p align="center">
  <a href="README.md">中文</a> ·
  <strong>English</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2014%2B-blue?logo=apple" alt="platform">
  <img src="https://img.shields.io/badge/Swift-SwiftUI-orange?logo=swift&logoColor=white" alt="swift">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="license">
</p>

<p align="center">
  <a href="https://github.com/aright8-sys/VideoGrab/releases/latest/download/VideoGrab.dmg"><strong>Download DMG</strong></a> ·
  <a href="https://github.com/aright8-sys/VideoGrab/releases/latest/download/VideoGrab.zip">Download ZIP</a> ·
  <a href="https://github.com/aright8-sys/VideoGrab/releases/latest">Release notes</a>
</p>

<p align="center">
  <img src="docs/VideoGrab.png" width="600" alt="VideoGrab download panel">
</p>

## Get started

Requires **Apple Silicon and macOS 14 or later**. Open the DMG and drag VideoGrab into Applications. The app is locally signed and has not been notarized by Apple.

Hover at the top center of your screen or press **Control–Option–D**. On displays without a notch, look for a small floating bar. Paste a link, choose a quality and click Download.

Use the window icon to manage tasks and accounts. Closing the main window keeps the panel available. To quit, choose Settings → About → Quit VideoGrab.

## What's in 3.0.7

- Open a finished download or reveal it in Finder. Dismissing the result keeps the file and its history entry.
- Pause and resume downloads, choose playlist items or torrent files, and search past downloads.
- Export subtitles, clips, cover art and Bilibili comments. HDR exports use stream copy and separate ASS comments to preserve color.
- Sign in with a QR code, a dedicated browser window or a cookies.txt file. Credentials, queued tasks and history are encrypted locally. Chrome access is opt-in. macOS may prompt for Keychain access after an update.

See [components and licenses](docs/components.md) and [test results](docs/verification.md).

## 🆕 Changelog

### v3.0.7 — Fix YouTube Chrome cookie auth & core update auto-retry

- 🔧 **Fixed YouTube & multi-profile Chrome cookie fallback** — extended opt-in Chrome cookie reading to YouTube, X, Douyin, and Kuaishou, automatically selecting the Chrome profile signed in to the target site; preserved `.google.com` auth cookies for YouTube imports/sign-in and added a standard Safari user agent to the standalone login window.
- 🔐 **Clearer macOS permission guidance** — pre-checks Chrome directory readability so public videos still download when Full Disk Access is off, distinguishes Keychain denial from Full Disk Access protection, and adds one-click "Read Chrome & Retry" and "Open Permissions" actions.
- 🔄 **Live "Update core" feedback & auto-retry** — clicking "Update core" or "Install Deno" on an error card now displays live progress and automatically retries the failed download upon completion; fixed fragment HTTP 403 retry detection when `--abort-on-unavailable-fragments` overwrites the final error line.

### v3.0.6 — Fix Xinpianchang downloads & format probing

- 🔧 **Fixed Xinpianchang 403 download failures** — adapted to Xinpianchang's updated H5 share page and media play-token verification, preserving matching request headers for pre-signed CDN streams so public videos no longer fail with a 403 retry loop.
- 🎚️ **Xinpianchang format probing** — "Formats & Episodes" now resolves available Xinpianchang progressive streams (resolution, bitrate, and file size) directly without hitting desktop anti-bot pages, and accepts H5 share URLs.

### v3.0.5 — Notch HUD panel, resumable downloads & media export

- 🖥️ **Top-edge Notch HUD panel** — hover at the top center of the screen or press `⌃⌥D` to open; play finished files or reveal them in Finder directly from the panel.
- ⚡ **Resumable engine & BitTorrent** — added `vg-engine` for multi-range resumable transfers, playlist/gallery multi-select, magnet links, and `.torrent` file selection.
- 🎬 **Media export & encrypted local storage** — export subtitles, cover art, Bilibili comments, and clips (HDR-safe stream copy), with locally encrypted credentials, queue state, and history.

### v2.5 — Vimeo removed & proxy detection fix

- 🛡️ **Proxy detection fixed (ATS)** — the app does not relax App Transport Security, so the cleartext-HTTP proxy probe was rejected and every foreign site (Pinterest / YouTube / …) complained "needs a local proxy". The probe now uses HTTPS and detection works again.
- 🗑️ **Vimeo downloads removed** — Vimeo videos are now DRM-encrypted (CENC adaptive streams, no clear direct source), so they can no longer be downloaded; the Vimeo downloader and headless-Chrome dependency were removed, and Vimeo links now say "not supported" clearly.

### v2.4 — In-app one-tap update

- ⬇️ **Install from the panel** — after "Check for updates", a new version can be downloaded, verified, and swapped in place, then the app relaunches; **Web download** remains available.
- 🔒 **Verified packages** — only this repo's tagged `VideoGrab.zip` is accepted, checked against GitHub's sha256 digest; the bundle ID must match and the version must be strictly newer. Downloads can be cancelled; a failed install rolls back.
- 📋 **Clipboard watch is optional** — turn it off from the link-list toolbar; the choice is remembered. New URLs are not ingested while a download or app update is running.

### v2.3 — Batch queue & clipboard auto-collect

- 📚 **Batch download queue** — paste multiple links at once and they download sequentially. The progress card shows "item n of N"; one failed link doesn't stop the queue. You get a single system notification at the end ("queue finished" or "X succeeded, Y failed"), and the result card lists failed links, copyable.
- 📋 **Clipboard auto-collect** — the app watches the clipboard in the background: every URL you copy in the browser lands in the download list automatically, no need to open the panel or paste manually. Copying a whole block of links from a text file works as well (one per line or inline). Duplicate copies count once.
- 🔢 **List-style link input** — each link is its own row with a numbered badge and a hairline divider, with a live counter in the footer strip. Rows are editable inline; pasting a multi-line block into a row splits it automatically. When the list grows past the available screen height it folds into a scroll area (height adapts to your screen) while the counter strip stays visible.
- 🔍 **Check for updates** — a new "Check for updates" button in the bottom-right queries GitHub Releases; a new version pops a banner that opens the download page, otherwise you get a brief "already latest" note.
- 🧹 **Single-link behavior unchanged** — with one link everything works exactly as before, including the single "download complete" notification.


### v2.2 — Vimeo downloads & hardening
- 🎬 **Vimeo downloads** — the usual extractor is blocked; VideoGrab uses local Chrome to pass the challenge and reassembles DASH segments (Google Chrome must be installed).
- ⚡ **Faster, leaner Vimeo** — segments fetch four at a time and stream to disk (long videos no longer sit entirely in memory); the title is taken as soon as it's ready, and Cloudflare challenge titles ("Just a moment…") never become the filename.
- 📌 **Pinterest** — native pins still go through yt-dlp; embedded Vimeo pins are handed to the Vimeo parser.
- 💬 **WeChat Channels** — recognized, then told clearly that download isn't supported (no public download API).
- 🛡️ **Proxy detection false positives fixed** — after finding an open local port, VideoGrab sends one real request through it to confirm it actually is a proxy; random apps squatting on 8080/8888 are no longer mistaken for Clash (which used to break all foreign-site downloads).
- 🔒 **Stricter site & URL matching** — hosts now match by domain suffix, so spoofed domains like `bilibili.com.evil.com` are no longer treated as Bilibili and forced direct; clipboard links only accept legal URL characters — links glued to Chinese text (no space) previously swallowed the entire sentence into the URL and failed, now they're cut at the first illegal character.
- 🔄 **ffmpeg follows app updates** — the writable copy carries a version fingerprint and is refreshed automatically when a newer build ships, instead of staying frozen at the first-installed version forever; yt-dlp still self-updates via "Update core" and is never overwritten.
- 🧵 **Two rare race conditions fixed** — the notification's target folder is lock-guarded against concurrent read/write, and stale callbacks from a cancelled download are invalidated by generation, so instantly starting a new download can't have its progress polluted by the dying one.
- 📦 **Reproducible builds** — `build-app.sh` pins yt-dlp / ffmpeg versions and verifies sha256 digests; truncated or tampered kernels abort the build, and mismatched existing ones are re-fetched automatically.
- ✅ **Automated tests added** — 13 tests pin down every site parser (domain matching / URL trimming / progress parsing / Xinpianchang quality picking / WeChat short IDs / Pinterest→Vimeo detection / Vimeo manifest parsing); run `swift test` once to know if a change broke something.

### v2.1 — Fix Xinpianchang downloads

- 🔧 **Fixed broken Xinpianchang downloads**: article pages now sit behind a Wangsu JS anti-bot challenge, so yt-dlp's direct page fetch gets `403 / 406`. VideoGrab now resolves the direct link via the mobile share API (which bypasses the challenge) and downloads it with a native downloader — the CDN requires a `Range` header and the link is an IP-bound pre-signed URL that can't be routed through yt-dlp.
- 🧾 **Scrollable error card**: long errors are no longer truncated or hidden behind the footer; fully selectable and copyable.

### v2.0 — Redesigned UI + Xiaohongshu support

A major release with a fully reworked interface and experience:

- 🌹 **Xiaohongshu (RED) downloads** — supports `xiaohongshu.com` / `xhslink.com` short links; direct CN connection + automatic Chrome login cookies.
- 🎨 **Completely redesigned UI** — card-based layout on a frosted-glass background, a blue→indigo brand gradient echoing the app icon, and subtle top highlight strokes on every card.
- 🖼️ **New app icon** — reshaped to Apple's latest spec (transparent margins, standard squircle corners) instead of a hard square.
- 🎚️ **Icon-based quality picker** — Best / 1080p / 720p / Audio as four clear pill buttons with a highlighted selection.
- 📊 **Prettier download flow** — custom gradient progress bar + large animated percentage, smooth state transitions; success / failure shown as green / orange cards with one-click "open in Finder".
- ❓ **"Update core" help** — a clickable question mark next to it pops up an explanation of what the yt-dlp "core" is.
- ✨ **Enhanced input field** — inline clear button, link icon, one-tap paste.

## ⚠️ Disclaimer

> This is a personal project, **not affiliated with, authorized, or endorsed by Bilibili,
> Xinpianchang, YouTube, or Google**.
> It downloads videos via [yt-dlp](https://github.com/yt-dlp/yt-dlp), which may violate each
> platform's Terms of Service; downloading copyrighted content may carry legal risk.
>
> **Where your data goes**:
> - **Downloads**: yt-dlp runs locally; files are saved to a folder you choose.
> - **Login cookies**: saved locally and sent to the relevant sites for authentication.
> - **BitTorrent** connects directly to trackers and peers. File uploads are disabled.
> - **Core updates**: "Update core" fetches the latest yt-dlp from GitHub (overseas; uses local proxy).
> - **Update check**: queries the GitHub API for the latest version number; choosing one-tap install downloads the zip from GitHub and replaces the app locally. Read-only; nothing is uploaded.
>
> For personal, educational use only — **use at your own risk and respect platform ToS and copyright law**.

## How it works

### Network routing

Different sites need opposite network paths; the app picks automatically by hostname:

| Kind | Route |
| --- | --- |
| CN sites | Direct |
| Login-gated sites | Site login or optional Chrome fallback |
| Overseas sites | Detected local proxy or direct connection |
| Vimeo | Not supported now (removed; video is DRM-protected) |
| WeChat Channels | Title lookup only; no download |

On launch, inherited `*_proxy` environment variables are cleared so GUI and terminal behave consistently.

### Download core

The first build verifies yt-dlp, compiles FFmpeg from pinned sources and bundles both executables.
On first run they are copied to `~/Library/Application Support/VideoGrab/bin/` (writable, self-updatable).

### What is "Update core"?

The "Update core" button in Settings → About upgrades the **yt-dlp** download engine. The Go engine handles range requests and torrents. FFmpeg handles muxing and exports. Video sites change their pages and anti-bot measures often, which can break an older yt-dlp. **When a link suddenly fails to download, click "Update core" first**: it runs `yt-dlp -U`, self-updates the writable copy in Application Support (no reinstall needed), uses your local proxy or a direct connection automatically, and shows the new version when done.

### What is "Check for updates"?

The "Check for updates" button in Settings → About upgrades VideoGrab itself. It queries GitHub Releases for the latest version and compares it with the local one:

- **New version available** — choose **Install and Relaunch** when the release includes `VideoGrab.zip` and a SHA-256 digest. **View Release Notes** opens the release page.
- **Already up to date**: a brief note with the current version.
- The query goes to the GitHub API (overseas; uses your local proxy or a direct connection automatically). The anonymous API allows 60 requests/hour — plenty for manual checks.
- Auto-update only accepts this repo's tagged GitHub asset URLs and checks SHA-256 against GitHub's digest. There is no Developer ID, so quarantine is cleared and the bundle is ad-hoc signed only after that verification, so the new instance can launch.


## Build & run

Use an Apple Silicon Mac with Xcode Command Line Tools, Python 3 and a Go toolchain compatible with `engine/go.mod`. The first build creates an isolated Python environment in `.build/oss/` and builds the media tools. Run `./build-app.sh` and open `dist/3.0.7/VideoGrab.app`. Build outputs include ZIP, DMG, media component sources, a manifest and checksums.

### Notes

Use the account settings to sign in or import your own cookies.txt. TV login requires an authorized application key and secret. Direct links without HTTP Range support restart from the beginning. Subtitle and artwork availability varies by site. Keep local torrent files in place to resume. This build excludes cloud drives, Telegram, ED2K, live recording and comment exports.

## Project layout

```
Sources/VideoGrab/
  VideoGrabApp.swift       App lifecycle and global shortcut
  AppState.swift           State, clipboard auto-collect, batch queue scheduling
  Downloader.swift         yt-dlp wrapper, proxy routing, progress parsing
  Sites.swift              Site matching and URL trimming
  Notify.swift             Download-complete notifications
  UpdateChecker.swift      GitHub Releases update check
  SelfUpdater.swift        Download zip, verify hash, replace and relaunch
  PinterestResolver.swift  Pinterest native / embedded-video detection
  WechatChannels.swift     Channels lookup (no download)
  Xinpianchang.swift       Xinpianchang direct-link parser
build-app.sh               Packaging script (fetch cores + write LSUIElement)
```

## License

[MIT](LICENSE)
