# Changes to the scrcpy server

Base: scrcpy v5.0.1 `server/` (Genymobile, Apache License 2.0, see `LICENSE.scrcpy`). Every modified file keeps its upstream history in
https://github.com/Genymobile/scrcpy. The version string is unchanged so that a stock 5.0.1 client still accepts this server.

- `NewDisplayCapture`: on Android 17 (SDK 37) a decorated display uses `VIRTUAL_DISPLAY_FLAG_ALLOWS_CONTENT_MODE_SWITCH` instead of
  `SHOULD_SHOW_SYSTEM_DECORATIONS` + `OWN_CONTENT_ONLY` (same idea as scrcpy pull request 7055), which makes it eligible for desktop windowing.
  Options: `dxm_desktop_mode` (default true), `dxm_refresh_rate`, `dxm_always_unlocked` (default **false**: the keyguard is respected).
- `DisplayManager` wrapper: requested refresh rate of the virtual display (default limit: 60 Hz).
- `Streamer`: optional 8-byte send date in frame headers (`dxm_ext=true`).
- Control messages 100–104: set bit rate, request key frame, ping, genuine mouse event, mouse wheel event with modifiers. Device message 100: pong.
- `AppInfo` entry point (read only): launchable apps with labels and 64 px icons, for the Mac-side taskbar while the phone is locked. Icons come straight from app resources (Samsung live icons need fonts app_process lacks).
- Control message 107: two-finger trackpad scrolling, injected like a real Android 14+ touchpad gesture (SOURCE_MOUSE, TOOL_TYPE_FINGER, CLASSIFICATION_TWO_FINGER_SWIPE, AXIS_GESTURE_SCROLL_X/Y_DISTANCE) so apps scroll it natively and fling it themselves.
- `dxm_own_power_group`: leaves out `VIRTUAL_DISPLAY_FLAG_DEVICE_DISPLAY_GROUP`. **No effect on One UI 9**: the firmware still puts the display in group 0.
- `util/InputPorts`: removes input port associations (`scrcpy:PID` → DX Manager display) left by a killed server; run at start and by the clean-up helper.
