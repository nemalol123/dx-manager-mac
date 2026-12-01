# Third-party components

| Component | Use | License |
|:--|:--|:--|
| [DX Manager](https://github.com/maze-mei/DX-Manager) / [One UI 9 fork](https://github.com/yingjiahang/DX-Manager-OneUI9) | original project and overlay-display mechanism | MIT, © 2026 maze |
| [scrcpy](https://github.com/Genymobile/scrcpy) 5.0.1 server | modified and bundled (`server-src/`) | Apache-2.0, © Genymobile, Romain Vimont |
| Android Debug Bridge | bundled unmodified binary | Apache-2.0 sources; the Google binary is distributed under the Android SDK terms (see below) |

**adb.** The source code is Apache-2.0, but the binary comes from Google's platform-tools, whose SDK terms restrict redistribution. Bundling it is fine
for a personal build (DX Manager and scrcpy releases do the same). Before *publishing* a release, either replace it by a build from the AOSP sources
(`ADB=/path/to/adb scripts/package.sh`) or let the user select an installed one (Settings → Advanced).

Studied, no code copied: `yongtingzhengcn-web/dex-for-mac` (MIT), `ErenKaynak/dex-script` (no license: ideas only).
