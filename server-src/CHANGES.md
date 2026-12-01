# Changes to the scrcpy server

Base: scrcpy v5.0.1 `server/` (Genymobile, Apache License 2.0, see `LICENSE.scrcpy`). Every modified file keeps its upstream history in
https://github.com/Genymobile/scrcpy. The version string is unchanged so that a stock 5.0.1 client still accepts this server.

- `NewDisplayCapture`: on Android 17 (SDK 37) a decorated display uses `VIRTUAL_DISPLAY_FLAG_ALLOWS_CONTENT_MODE_SWITCH` instead of
  `SHOULD_SHOW_SYSTEM_DECORATIONS` + `OWN_CONTENT_ONLY` (same idea as scrcpy pull request 7055), which makes it eligible for desktop windowing.
  Options: `dxm_desktop_mode` (default true), `dxm_refresh_rate`, `dxm_always_unlocked` (default **false**: the keyguard is respected).
- `DisplayManager` wrapper: requested refresh rate of the virtual display (default limit: 60 Hz).
- `Streamer`: optional 8-byte send date in frame headers (`dxm_ext=true`).
- Control messages 100–104: set bit rate, request key frame, ping, genuine mouse event, mouse wheel event with modifiers. Device message 100: pong.
