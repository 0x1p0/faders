<div align="center">

<img src="docs/icon.png" width="128" alt="Faders icon">

# Faders

**Per-app volume for your Mac. Right in the menu bar.**

Turn Chrome down, Spotify up, and mute Slack: each app gets its own slider.<br>
No drivers, no kernel extensions, nothing installed system-wide.

[![Latest release](https://img.shields.io/github/v/release/0x1p0/faders?style=flat-square&color=7c5cff&label=download)](https://github.com/0x1p0/faders/releases/latest)
[![macOS 14.2+](https://img.shields.io/badge/macOS-14.2%2B-111?style=flat-square&logo=apple)](#install)
[![Swift](https://img.shields.io/badge/Swift-SwiftUI-f05138?style=flat-square&logo=swift&logoColor=white)](Sources/Faders)
[![CI](https://img.shields.io/github/actions/workflow/status/0x1p0/faders/ci.yml?branch=main&style=flat-square&label=build)](https://github.com/0x1p0/faders/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue?style=flat-square)](LICENSE)

<br>

<a href="docs/demo.mp4"><img src="docs/demo.webp" width="860" alt="Faders demo: per-app sliders, solo, call ducking, and per-app speakers"></a>

<sub>Click for the full-quality 1080p60 video.</sub>

<br><br>

<a href="https://github.com/0x1p0/faders/releases/latest"><b>⬇&nbsp; Download Faders for macOS</b></a>

</div>

<br>

## Features

| | |
|---|---|
| 🎚️ **A slider for every app** | Browsers, music, video players, games, calls. If it makes a sound, it gets a fader, with a live level meter. |
| 🔇 **One-click mute** | Every row has a mute button and a plain-English status: *Playing*, *Muted*, *On a call*, *Lowered*, *Solo*. |
| 🎧 **Solo** | Hear only one app and silence the rest. A banner lets you stop it in one click. |
| 📞 **Calls duck everything else** | When an app uses your microphone, other apps fade down (to 30% by default) and come back when the call ends. |
| 🔈 **Per-app speakers** | Send one app to your MacBook speakers while everything else stays on your AirPods. |
| 🚀 **Boost** | Optional, up to 150%, with a soft limiter so loud parts don't crackle. |
| 🕰️ **Set it before it plays** | *Other apps* lists apps that haven't made a sound yet. Mute Slack before its next ping. |
| 💾 **Remembers everything** | Settings stick per app. Apps you've customised are caught the instant they touch audio. |
| 🔄 **Update checks** | Faders tells you when a new version is out. |

## Install

1. Download the latest **`Faders-x.y.z.dmg`** from [Releases](https://github.com/0x1p0/faders/releases/latest).
2. Open it and drag **Faders** into **Applications**.
3. Launch Faders. Its icon appears in the menu bar.
4. Click **Allow Access**. macOS calls this *System Audio Recording*; Faders needs it to reroute each app's sound. **Nothing is recorded or saved, and nothing leaves your Mac.**

> [!NOTE]
> Release builds aren't notarized by Apple yet. If macOS says it can't verify Faders, open
> **System Settings → Privacy & Security** and click **Open Anyway**, or run:
> ```bash
> xattr -dr com.apple.quarantine /Applications/Faders.app
> ```

Requires **macOS 14.2 or later**. Universal binary for Apple silicon and Intel.

## How it works

Faders is built on Core Audio **process taps**, the API Apple added in macOS 14.2.

```
 App audio ──▶ process tap (captures and silences the original)
                    │
                    ▼
        private aggregate device ──▶ gain · solo · ducking · limiter ──▶ your speakers
```

- Each app's helper processes (Chrome renderers, Safari's WebContent, Electron helpers, CLI tools in Terminal) are grouped under the app you actually see.
- Apps are only rerouted once they've played sound or you've changed their settings. Everything else is left untouched.
- The audio thread is lock-free and allocation-free. Gain changes are ramped per sample, so faders never click.
- If Faders quits or crashes, macOS tears the taps down and every app goes straight back to normal.

## Build from source

```bash
git clone https://github.com/0x1p0/faders.git && cd faders
make run          # build ./build/Faders.app and launch it
make install      # copy to /Applications
make dmg          # styled drag-to-install DMG (needs: brew install create-dmg)
swift test        # unit tests for the audio renderer and updater
```

Xcode 15.3+ (Swift 5.10+) is all you need. The build script signs with your Apple Development
identity if you have one, so the audio permission survives rebuilds.

## Releasing

Push a version tag and GitHub Actions does the rest: tests, universal build, DMG, ZIP, checksums, and a published release.

```bash
git tag v1.1.0 && git push origin v1.1.0
```

Release notes come from `releases/<tag>.md` when present, otherwise they're generated from commits.
Every release ends with the first-launch help in `releases/FIRST-LAUNCH.md`.
To keep users' audio permission across updates, add a stable signing certificate as the
`FADERS_CERT_P12`, `FADERS_CERT_PASSWORD`, and `FADERS_SIGN_IDENTITY` repository secrets. Without them,
builds are ad-hoc signed.

## FAQ

**Does it work with every app?**
Anything that plays sound through Core Audio: Spotify, Music, browsers, Discord, Zoom, FaceTime, VLC, IINA, games, even `afplay` in Terminal.

**Will it add latency?**
A few milliseconds from the extra hop, unnoticeable for music and video.

**Why does it need the "System Audio Recording" permission?**
That's the permission macOS requires for process taps. Faders uses the tapped audio only to play it back at your volume, in memory, in real time.

**I updated and it asked for permission again.**
Ad-hoc-signed builds look like a new app to macOS after each update. Signed releases (see *Releasing*) keep the grant.

## License

[MIT](LICENSE) © 0x1p0
