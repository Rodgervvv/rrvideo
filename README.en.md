<div align="right">

<strong>English</strong> · <a href="README.md">简体中文</a>

</div>

<div align="center">

<img src="docs/readme/logo.png" width="104" height="104" alt="RRVideo app icon">

# RRVideo

**Your sources. Your library. A native player for iPhone.**

A native iPhone player written in SwiftUI: connect your own TVBox configuration or Emby,
and bring multi-source catalogs, source discovery, playback, and casting together in one complete flow.

[![iOS 17+](https://img.shields.io/badge/iOS-17%2B-FF6A00?style=flat-square&logo=apple&logoColor=white)](https://developer.apple.com/ios/)
[![SwiftUI](https://img.shields.io/badge/SwiftUI-FF6A00?style=flat-square&logo=swift&logoColor=white)](https://developer.apple.com/xcode/swiftui/)
[![Version](https://img.shields.io/badge/v3.2.0-build%2017-FF6A00?style=flat-square)](ios/RRVideo/Resources/Info.plist)
[![Portfolio project](https://img.shields.io/badge/Portfolio%20project-1F6FEB?style=flat-square)](#project-positioning)
[![Built-in sources](https://img.shields.io/badge/built--in%20sources-0-2EA043?style=flat-square)](#supported-configurations)
[![License](https://img.shields.io/badge/license-MIT-3DA639?style=flat-square)](LICENSE)

**No bundled sources · Not on the App Store · Download the unsigned IPA and sign it yourself, or build from source**

[Three-step quick start](#three-step-quick-start) · [Features](#features) · [Supported configurations](#supported-configurations) · [For developers](#for-developers) · [FAQ](#faq)

</div>

![RRVideo interface mockup: poster wall, details and source discovery, native player](docs/readme/showcase.jpg)

> The image above is a **UI mockup** showing the current information hierarchy and interaction style. Posters and stills come from TMDB for demonstration only; **they do not mean the app bundles these titles or sources**.

## Project positioning

RRVideo is a **portfolio project** that brings content scattered across multiple scraper sites into one browsable, searchable,
playable iPhone experience. It has no account system and does not supply content: sources, playback routes, and watch history stay on your device and in your own configuration.

| Two playback engines | One config, many sources | No accounts, no bundled content |
| :---: | :---: | :---: |
| System AVPlayer first; VLC handles MKV and other special codecs | Scraper sites in a TVBox subscription can be merged, sorted, health-checked, and swapped | Configuration stays on-device and is never uploaded to a server |

## Features

- **Poster wall and classic home** — The new home screen is enabled by default, with recommendations organized under **Editor's Picks**（编辑精选） and **For You**（为你推荐） at the top. You can switch to the classic single-source home screen in Settings.
- **Multi-source aggregation and health ranking** — One TVBox configuration can include multiple scraper sites. Sources are parsed and speed-tested on import, failing sources are automatically demoted, and playback failures trigger a source switch based on health.
- **Cross-source search and detail-page source discovery** — Search in the top-right corner of the home screen aggregates results across sources. When you open a title, the detail page automatically looks for playable routes, and you can also pick a source manually.
- **Native playback and casting** — Dual AVPlayer / VLC engines with resume, auto-play next, and playback speed; AirPlay and DLNA casting let your phone act as a remote.
- **Local-first data** — Favorites, watch history, watchlist, watched marks, backups, and imports all happen on-device, with no account required.
- **Optional content enhancements** — Ratings from Douban, IMDb, Rotten Tomatoes, and Trakt, higher-resolution artwork, synopsis translation, and ad filtering. Skipping these does not affect connecting your sources.

### Two home screens: which one is the default?

| Mode | Where to find it | Best for |
| --- | --- | --- |
| **New poster wall (default)** | Shown directly after adding a source | Playing from your own library while browsing charts and discovering titles |
| **Classic home** | **Settings → Content & Recommendations → turn off New Home**（设置 → 内容与推荐 → 关闭「新版首页」） | A single-source feed for the current source only |

The poster wall's editorial rows are arranged by `HomeCatalog` and currently include Weekly Buzz, Now Playing, yearly / recent top-rated titles,
series and variety recommendations, IMDb Popular, TMDB Trending, seasonal anime, Douban Top 250, and more; the exact rows vary with data-source toggles and available content.

## Three-step quick start

### 1 · Choose how to install

**Option A: Download the unsigned IPA (no rebuild required)**

Go to [Releases](https://github.com/Rodgervvv/rrvideo/releases/latest) and download `RRVideo-<version>-unsigned.ipa`.
It is built from the matching release source and contains the complete app, but **no code signature or provisioning profile**.
Sign it with your own Apple developer certificate and a provisioning profile that includes your target device's UDID,
using any tool that can re-sign IPA files, then install it on an iOS 17+ iPhone.
A free personal signing profile usually lasts 7 days; re-sign the same IPA to renew it without rebuilding.

**Option B: Build from source**

You need **macOS + Xcode 15 or later**, [XcodeGen](https://github.com/yonaskolb/XcodeGen), and Python 3.
The project targets **iOS 17+ and iPhone only**, and is not available on the App Store.

```bash
git clone https://github.com/Rodgervvv/rrvideo.git
cd rrvideo/ios
brew install xcodegen
bash scripts/fetch-vlckit.sh   # Optional, but required for MKV / special codecs
xcodegen generate
open RRVideo.xcodeproj
```

In Xcode, select the `RRVideo` scheme and your own iPhone, choose your personal Team under **Signing & Capabilities**,
then click **Run**. If the first launch reports “Untrusted Developer”, trust the certificate under
**Settings → General → VPN & Device Management**（设置 → 通用 → VPN 与设备管理） on your iPhone.

> `fetch-vlckit.sh` downloads about 233 MB of VLCKit, which takes even more space after extraction. The app still builds without it,
> and AVPlayer works, but the VLC engine falls back to an empty implementation.

### 2 · Connect your own sources

Copy your TVBox configuration URL, open the app, and tap **Add Source → Paste**（添加片源 → 粘贴） using the system paste button.
After you tap Paste, the app connects automatically and opens the home screen on success; if it fails, the URL stays so you can retry or edit it directly.

You can also enter a URL manually, scan a QR code, or use **Other Methods**（其他方式） to connect a CMS source, Emby, or restore a backup.
Later, add and manage sources under **Settings → Sources & Configuration**（设置 → 片源与配置）. Configurations and Emby credentials are stored only on this device.

### 3 · Find a stream and start playing

Tap a poster on the home screen to open the **detail page**. The app searches sources for playable routes inside the detail page and shows a play button once enough sources are found.
You can also tap **More**（更多） in the top-right corner of the detail page to open manual source selection and choose a route yourself.

During playback:

- The first playback may request **Picture in Picture** and **Local Network** permissions for casting or accessing LAN sources;
- Use the top-right corner to open **Playback Settings**（播放设置） for episodes, aspect ratio, sleep timer, etc., and **Playback Speed**（倍速）;
- Tap **Cast**（投屏） to use AirPlay or DLNA and send content to a TV or set-top box.

> If the home screen is empty, check source health under **Settings → Sources & Configuration**（设置 → 片源与配置） first. When no source is available, the app will not invent content.

## Supported configurations

| Configuration / source type | Support | Notes |
| --- | --- | --- |
| TVBox `type 0` / `type 1` | ✅ | Apple CMS XML / JSON APIs |
| TVBox `type 3`, `.js` drivers | ✅ | Built-in QuickJS runs host-provided JS spiders |
| TVBox `type 3`, `csp_*` drivers | ❌ | Depend on Java JAR / dex, which cannot run on iOS; marked unavailable |
| Emby media server | ✅ | Added separately by signing in under Sources & Configuration |
| TVBox / Base64- and AES-encrypted configuration formats | ✅ | Parsed on import; actual usability depends on the configuration itself |

RRVideo **does not include any source lists or recommend specific subscription URLs**. Please verify the legality and terms of use of any configuration you use;
the availability, content compliance, and access speed of third-party scraper sites are determined by those sites or configuration providers.

## For developers

<details>
<summary><strong>Expand: full build, signing, and test commands</strong></summary>

### Command-line build

The repository uses XcodeGen to generate the project. `RRVideo.xcodeproj` is a reproducible artifact; edit `ios/project.yml` to change project configuration.
The following commands run from the repository root; if you are already in `ios/`, omit the leading `cd ios`.

```bash
cd ios
bash scripts/fetch-vlckit.sh
xcodegen generate
xcodebuild -project RRVideo.xcodeproj -scheme RRVideo \
  -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath ./build/dev -allowProvisioningUpdates build
```

> `DEVELOPMENT_TEAM` in the repository is not your signing team. Select your own Team in Xcode's Signing settings,
> or edit `DEVELOPMENT_TEAM` in `ios/project.yml`. To verify compilation only, add `CODE_SIGNING_ALLOWED=NO`.

### 16 offline probes

These Swift / C probes compile source code directly and run assertions without a device or simulator. Every probe's exit code is collected:

```bash
cd ios
failed=0
for probe in scripts/*-probe; do
  echo "==> $probe"
  if ! bash "$probe/run.sh"; then
    echo "FAILED: $probe" >&2
    failed=1
  fi
done
exit "$failed"
```

Re-run the relevant probes after changing ad rules, configuration parsing, the JS engine, title normalization, the category tree, playback restoration, or main-thread IPC.

### Xcode tests

Unit tests live in `ios/Tests/` and XCUITests in `ios/UITests/`. Run the test targets in Xcode, or use `xcodebuild test`.
UI tests rely on offline launch arguments (such as `-offlinePosterWall` and `-offlineClassic`); make sure a simulator or device is available before running them.

### Preview the UI without any sources

`ios/scripts/rrmock/` provides a local mock CMS source with fake posters and HLS segments:

```bash
cd ios
bash scripts/rrmock/prepare_assets.sh   # Generates fake posters and 24-second HLS; requires ffmpeg
python3 scripts/rrmock/server.py        # Listens on 127.0.0.1:8799
```

Then enter the following under **Sources & Configuration → Add Source → CMS API**（片源与配置 → 添加片源 → CMS 接口）:

```text
http://127.0.0.1:8799/api.php/provide/vod/
```

### Project structure

```text
RRVideo/
├── ios/                        Actively maintained iOS SwiftUI project
│   ├── project.yml             XcodeGen project definition
│   ├── RRVideo/
│   │   ├── App/                AppStore, routing, launch
│   │   ├── Core/               Config parsing, data fetching, health checks, cache, ratings
│   │   │   └── Discovery/      Poster-wall catalog (Douban / TMDB / IMDb / AniList merge)
│   │   ├── Playback/           AVPlayer / VLC engines, casting, ad proxy
│   │   ├── UI/                 Screens (including PosterWall/ for the new home screen)
│   │   └── Resources/          Info.plist, JS runtime, icons
│   ├── Tests/                  Unit tests
│   ├── UITests/                XCUITest
│   └── scripts/                Offline probes, local mock source, VLCKit download script
├── harmony-archive/            Legacy HarmonyOS ArkTS version (read-only archive, not built)
└── docs/                       Designs, screenshots, brand assets
```

</details>

## FAQ

<details>
<summary><strong>The home screen is empty, or all posters are gray?</strong></summary>

Usually there is no healthy source, or the current network cannot reach the scraper sites. Check each source's health under **Settings → Sources & Configuration**（设置 → 片源与配置）;
if all show as unavailable, inspect request errors in **Diagnostic Logs**（诊断日志）, or try another configuration of your own.

</details>

<details>
<summary><strong>Playback reports “engine unavailable”?</strong></summary>

The VLC engine is not bundled into the app. Confirm that `cd ios && bash scripts/fetch-vlckit.sh` has run and that `ios/Vendor/MobileVLCKit-binary` exists,
then run `xcodegen generate` and build again. With AVPlayer only, standard formats still play.

</details>

<details>
<summary><strong>A poster keeps spinning, or the app says there are no sources?</strong></summary>

The detail page searches sources in the background and only reports a result after finishing when there are few sources or none are reachable. Increase concurrency under **Settings → Sources → Concurrent Searches**（设置 → 片源 → 并发检索数）,
add more healthy sources, or pick a route from **More → Select Source Manually**（更多 → 手动选源） on the detail page.

</details>

<details>
<summary><strong>TMDB / IMDb rows do not appear on the new home screen?</strong></summary>

These rows depend on optional data sources. Check TMDB / Trakt credentials and toggles under **Settings → Content & Recommendations → Data Sources & Credentials**（设置 → 内容与推荐 → 数据源与凭据）;
TMDB requires a v3 API key or a v4 read access token. Without credentials, Douban rows still work; only the corresponding rows are missing.

</details>

<details>
<summary><strong>Can I watch without configuring anything?</strong></summary>

No. This repository does not include content, sources, or subscription URLs; the app only parses the configuration you provide and plays what it contains.

</details>

## Privacy and boundaries

- **Local first**: configurations, favorites, history, resume positions, and settings stay on the device; Emby / TMDB credentials go into the on-device Keychain.
- **No account system**: RRVideo does not offer registration, login, or cloud sync, and does not operate any content platform.
- **No bundled sources**: all media content comes from third-party scraper sites or Emby servers configured by the user; there is no official affiliation with those services.
- **Compliant use**: follow the laws and regulations of your region and the terms of use of your content sources; users are responsible for how they configure and use the app.

## Third-party components and assets

VLCKit / VideoLAN is licensed under LGPL; see [`VLCKit-COPYING.txt`](ios/RRVideo/Resources/VLCKit-COPYING.txt).
QuickJS is in `ios/ThirdParty/quickjs`; see [`LICENSE`](ios/ThirdParty/quickjs/LICENSE) (MIT).

Compatibility scripts under `ios/RRVideo/Resources/js/` come from various upstream projects or build pipelines,
including CryptoJS (some algorithms retain BSD-style notices) and Cheerio; their copyrights and licenses belong to their original authors.
Verify the corresponding upstream license before modifying, extracting, or redistributing them.

The README showcase image uses TMDB posters and stills as UI demonstration assets; the works and images remain the property of their respective rights holders.
This project is not officially affiliated with TMDB, Douban, IMDb, AniList, Trakt, or any streaming platform.
To regenerate the showcase image, run:

```bash
bash docs/readme/generate.sh
```

## License

RRVideo's original source code, build configuration, and documentation are licensed under the [MIT License](LICENSE) (SPDX: `MIT`),
Copyright (c) 2026 Rodger. You may freely use, modify, distribute, and redistribute them as long as you retain the copyright and license notices.

This license **does not cover** third-party components and demonstration assets in the repository, including QuickJS, VLCKit / VideoLAN,
compatibility scripts under `ios/RRVideo/Resources/js/`, and TMDB posters and stills in the README; those continue to be governed by their respective notices and licenses.

The legacy HarmonyOS version is archived under [`harmony-archive/`](harmony-archive/HANDOFF-总览.md) and is no longer maintained.
