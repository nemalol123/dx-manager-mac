# Third-party components

| Component | Use | License |
|:--|:--|:--|
| [DX Manager](https://github.com/maze-mei/DX-Manager) / [One UI 9 fork](https://github.com/yingjiahang/DX-Manager-OneUI9) | original project and overlay-display mechanism | MIT, © 2026 maze |
| [scrcpy](https://github.com/Genymobile/scrcpy) 5.0.1 server | modified and bundled (`server-src/`) | Apache-2.0, © Genymobile, Romain Vimont |
| Android Debug Bridge | not in public releases; bundled unmodified in local builds | Apache-2.0 sources; the Google binary is distributed under the Android SDK terms (see below) |

**adb.** The source code is Apache-2.0, but the binary comes from Google's platform-tools, whose SDK terms restrict redistribution.
Public releases are therefore built with `ADB=none scripts/package.sh` and use the adb installed on the Mac (Homebrew `android-platform-tools`,
the Android SDK, or a path set in Settings → Advanced). A local `scripts/package.sh` build still bundles the adb it finds, for personal use.

Studied, no code copied: `yongtingzhengcn-web/dex-for-mac` (MIT), `ErenKaynak/dex-script` (no license: ideas only).
