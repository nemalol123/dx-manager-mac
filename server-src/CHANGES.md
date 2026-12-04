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
- Device message 101: wakefulness and lock pushed when they change (two binder calls every 400 ms) instead of the client running four `dumpsys` commands every 1.5 s.
- Per-app audio routing reads the tasks of the DeX display with `IActivityTaskManager.getAllRootTaskInfosOnDisplay` (one binder call) instead of a full `dumpsys activity activities` every second; UIDs are cached. `dumpsys` stays as a fallback.
- The screen guard reads the phone's input devices directly (the shell user is in the `input` group) instead of a `getevent` child process, which outlived the server when it was killed.
- Control message 107: two-finger trackpad scrolling, injected like a real Android 14+ touchpad gesture (SOURCE_MOUSE, TOOL_TYPE_FINGER, CLASSIFICATION_TWO_FINGER_SWIPE, AXIS_GESTURE_SCROLL_X/Y_DISTANCE) so apps scroll it natively and fling it themselves.
- `dxm_own_power_group`: leaves out `VIRTUAL_DISPLAY_FLAG_DEVICE_DISPLAY_GROUP`. **No effect on One UI 9**: the firmware still puts the display in group 0.
- `util/InputPorts`: removes input port associations (`scrcpy:PID` → DX Manager display) left by a killed server; run at start and by the clean-up helper.
- `util/PhoneState`: one shared poller for `isScreenOn(0)` (150 ms) and `ITrustManager.isDeviceLocked` (400 ms, or at once when the screen
  state changes) used by the auto switch, device message 101 (sent on change through a listener, repeated every 10 s) and the screen guard
  (ticks on each sample; caches `screen_off_timeout` for 30 s).
- Raw audio: after 200 ms of continuous all-zero PCM no packet is sent until sound returns (packet format unchanged; the gap means idle).
- Input injection reuses the pointer arrays of mouse, wheel and trackpad events and recycles every injected `MotionEvent`.
- Per-app audio routing refreshes on `ITaskStackListener` callbacks (plain Binder, no AIDL stub) with a 5 s safety poll; 1.5 s poll if
  the listener cannot be registered.
