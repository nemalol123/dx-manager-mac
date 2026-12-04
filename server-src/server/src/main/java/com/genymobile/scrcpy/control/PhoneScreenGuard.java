package com.genymobile.scrcpy.control;

import com.genymobile.scrcpy.CleanUp;
import com.genymobile.scrcpy.device.Device;
import com.genymobile.scrcpy.util.Ln;
import com.genymobile.scrcpy.util.PhoneState;
import com.genymobile.scrcpy.util.Settings;

import android.os.SystemClock;
import android.view.KeyEvent;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.util.HashSet;
import java.util.Set;

/**
 * DX Manager: lets the owner use the phone while DeX runs, without DeX ever stopping.
 * <p>
 * The DeX display shares the power state of the phone (One UI 9), so the phone must stay awake: its panel is switched off instead.
 * <ul>
 *     <li>Power button while the panel is off: the phone fell asleep, it is woken up at once and its (lock) screen is shown.</li>
 *     <li>Power button while the panel is on: the phone fell asleep, it is woken up at once and its panel is switched off.</li>
 *     <li>Pen or volume key while the panel is off: the panel is switched on (the touchscreen itself is off with the panel).</li>
 *     <li>Panel on and the phone untouched for its screen timeout (10 s on the lock screen): the panel is switched off.</li>
 * </ul>
 * Only real input devices of the phone count as phone activity (read with getevent), never the input injected for DeX.
 */
public final class PhoneScreenGuard {

    private static final long PERIOD_MS = 150;
    private static final long LOCKED_TIMEOUT_MS = 10_000;

    private final CleanUp cleanUp;
    private final boolean startHidden;
    /** Switch the panel off after the phone's idle timeout; off: only the power button switches it off. */
    private final boolean idleOff;
    private volatile long lastPhoneInput = SystemClock.uptimeMillis();
    private volatile boolean panelHidden;
    private Thread thread;
    private Process getevent;

    public PhoneScreenGuard(CleanUp cleanUp, boolean startHidden, boolean idleOff) {
        this.cleanUp = cleanUp;
        this.startHidden = startHidden;
        this.idleOff = idleOff;
    }

    private void setPanel(boolean on) {
        if (Device.setDisplayPower(0, on)) {
            panelHidden = !on;
            if (cleanUp != null) {
                cleanUp.setRestoreDisplayPower(!on);
            }
            Ln.i("Phone panel " + (on ? "on" : "off"));
        }
    }

    public boolean isPanelHidden() {
        return panelHidden;
    }

    /** Switch the panel on or off on request of the client. */
    public void request(boolean on) {
        lastPhoneInput = SystemClock.uptimeMillis();
        setPanel(on);
    }

    private static final long TIMEOUT_CACHE_MS = 30_000;
    private long cachedTimeout;
    private long timeoutReadAt;

    /** The phone's screen timeout, re-read at most every 30 s (each read creates a settings provider). Guard thread only. */
    private long screenTimeout(long now) {
        if (timeoutReadAt == 0 || now - timeoutReadAt >= TIMEOUT_CACHE_MS) {
            cachedTimeout = readScreenTimeout();
            timeoutReadAt = now;
        }
        return cachedTimeout;
    }

    private static long readScreenTimeout() {
        try {
            String v = Settings.getValue(Settings.TABLE_SYSTEM, "screen_off_timeout");
            long t = Long.parseLong(v.trim());
            return t > 0 ? Math.min(t, 30 * 60_000L) : 60_000L;
        } catch (Exception e) {
            return 60_000L;
        }
    }

    private void watchInput() {
        try {
            Process p = Runtime.getRuntime().exec(new String[]{"getevent", "-pl"});
            Set<String> devices = new HashSet<>();
            try (BufferedReader r = new BufferedReader(new InputStreamReader(p.getInputStream()))) {
                String line, current = null;
                while ((line = r.readLine()) != null) {
                    if (line.startsWith("add device")) {
                        current = line.substring(line.indexOf("/dev/"));
                    } else if (current != null && line.trim().startsWith("name:")) {
                        String name = line.substring(line.indexOf('"') + 1, line.lastIndexOf('"')).toLowerCase();
                        boolean phone = !name.startsWith("dx manager") && !name.contains("scrcpy")
                                && (name.contains("touchscreen") || name.contains("e-pen") || name.contains("resin") || name.equals("gpio-keys"));
                        if (phone) {
                            devices.add(current);
                        }
                    }
                }
            }
            p.waitFor();
            if (devices.isEmpty()) {
                Ln.w("No phone input device found: touch detection disabled");
                return;
            }
            Ln.i("Phone input devices: " + devices);
            // Read the devices directly (the shell user is in the "input" group): no getevent child process, which outlived
            // the server when it was killed
            java.util.List<Thread> readers = new java.util.ArrayList<>();
            for (String path : devices) {
                Thread t = new Thread(() -> readDevice(path), "dxm-input-" + path.substring(path.lastIndexOf('/') + 1));
                t.setDaemon(true);
                t.start();
                readers.add(t);
            }
            for (Thread t : readers) {
                t.join();
            }
            if (directReadFailed && getevent == null) {
                watchWithGetevent(devices);
            }
        } catch (Exception e) {
            Ln.w("Phone input detection stopped: " + e.getMessage());
        }
    }

    private volatile boolean directReadFailed;
    private final java.util.List<java.io.FileInputStream> streams = new java.util.concurrent.CopyOnWriteArrayList<>();

    private void readDevice(String path) {
        try (java.io.FileInputStream in = new java.io.FileInputStream(path)) {
            streams.add(in);
            byte[] event = new byte[24 * 16];
            while (in.read(event) > 0) {
                lastPhoneInput = SystemClock.uptimeMillis();
            }
        } catch (java.io.IOException e) {
            if (!stopped) {
                Ln.w("Cannot read " + path + " directly: " + e.getMessage());
                directReadFailed = true;
            }
        }
    }

    /** Fallback: getevent reads one device or all of them; keep the lines of the phone's own devices. */
    private void watchWithGetevent(Set<String> devices) throws IOException {
        getevent = Runtime.getRuntime().exec(new String[]{"getevent", "-q"});
        try (BufferedReader r = new BufferedReader(new InputStreamReader(getevent.getInputStream()))) {
            String line;
            while ((line = r.readLine()) != null) {
                int colon = line.indexOf(':');
                if (colon > 0 && devices.contains(line.substring(0, colon))) {
                    lastPhoneInput = SystemClock.uptimeMillis();
                }
            }
        }
    }

    private volatile boolean stopped;

    public void start() {
        Thread inputThread = new Thread(this::watchInput, "dxm-phone-input");
        inputThread.setDaemon(true);
        inputThread.start();

        PhoneState.acquire();
        thread = new Thread(() -> {
            try {
                if (startHidden) {
                    setPanel(false);
                }
                long seenInput = lastPhoneInput;
                boolean blankWhenAwake = false;
                long seq = PhoneState.sampleSeq();
                while (!Thread.currentThread().isInterrupted()) {
                    // Tick on each sample of the shared poller (every 150 ms): the power button is seen within one period
                    seq = PhoneState.awaitSample(seq, 2 * PERIOD_MS);
                    long now = SystemClock.uptimeMillis();
                    if (!PhoneState.isScreenOn()) {
                        // Power button (or proximity): keep DeX alive, the phone wakes up at once
                        boolean show = panelHidden;
                        Device.pressReleaseKeycode(KeyEvent.KEYCODE_WAKEUP, 0, Device.INJECT_MODE_ASYNC);
                        lastPhoneInput = now;
                        blankWhenAwake = !show;
                        Thread.sleep(250);
                        // Do not act on a sample taken before the wake-up: read the state again now
                        PhoneState.refresh();
                        seq = PhoneState.sampleSeq();
                        if (show) {
                            // Waking up does not undo the panel power mode set by us: switch it on explicitly
                            setPanel(true);
                            Ln.i("Phone woken up: lock screen shown");
                        } else {
                            Ln.i("Phone turned off: kept awake with its panel off");
                        }
                        continue;
                    }
                    if (blankWhenAwake) {
                        blankWhenAwake = false;
                        setPanel(false);
                        seenInput = lastPhoneInput;
                        continue;
                    }
                    long input = lastPhoneInput;
                    if (panelHidden) {
                        if (input != seenInput) {
                            // The owner touched the phone: show what is touched
                            setPanel(true);
                        }
                    } else if (idleOff) {
                        boolean locked = !PhoneState.phoneInUse();
                        long timeout = locked ? LOCKED_TIMEOUT_MS : screenTimeout(now);
                        if (now - input > timeout) {
                            setPanel(false);
                        }
                    }
                    seenInput = input;
                }
            } catch (InterruptedException e) {
                // stopped
            } catch (Throwable t) {
                Ln.e("Phone screen guard stopped", t);
            } finally {
                PhoneState.release();
            }
        }, "dxm-screen-guard");
        thread.setDaemon(true);
        thread.start();
    }

    public void stop() {
        stopped = true;
        for (java.io.FileInputStream in : streams) {
            try {
                in.close();
            } catch (IOException e) {
                // closing
            }
        }
        if (thread != null) {
            thread.interrupt();
        }
        if (getevent != null) {
            getevent.destroy();
        }
    }
}
