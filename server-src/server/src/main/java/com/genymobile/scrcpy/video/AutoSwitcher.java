package com.genymobile.scrcpy.video;

import com.genymobile.scrcpy.device.Device;
import com.genymobile.scrcpy.util.Ln;

import android.os.IBinder;
import android.os.IInterface;

import java.lang.reflect.Method;

/**
 * DX Manager: full DeX (desktop display, shares the power state of the phone) while the phone is awake and unlocked, the virtual device
 * display (own power state) while it sleeps or is locked. Decided here, on the phone, so that the switch happens within a few hundred
 * milliseconds; the client then moves the apps.
 */
public final class AutoSwitcher {

    private static final long PERIOD_MS = 150;
    private static final int AGREEMENT = 2;

    private static volatile boolean lastInUse = true;

    private final NewDisplayCapture capture;

    /** State seen by the last check (no binder call: used for every input event). */
    public static boolean lastPhoneInUse() {
        return lastInUse;
    }
    private Thread thread;

    public AutoSwitcher(NewDisplayCapture capture) {
        this.capture = capture;
    }

    private static Object trust;
    private static Method isDeviceLocked;

    /** True while the phone is in use: awake and unlocked. */
    public static boolean phoneInUse() {
        if (!Device.isScreenOn(0)) {
            return false;
        }
        return !isDeviceLocked();
    }

    /** ITrustManager directly: KeyguardManager cannot be instantiated in this process on Android 17. */
    private static synchronized boolean isDeviceLocked() {
        try {
            if (isDeviceLocked == null) {
                IBinder binder = (IBinder) Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "trust");
                trust = Class.forName("android.app.trust.ITrustManager$Stub").getMethod("asInterface", IBinder.class).invoke(null, binder);
                for (Method m : trust.getClass().getMethods()) {
                    if (m.getName().equals("isDeviceLocked")) {
                        isDeviceLocked = m;
                    }
                }
            }
            Object r = isDeviceLocked.getParameterTypes().length == 2 ? isDeviceLocked.invoke(trust, 0, 0) : isDeviceLocked.invoke(trust, 0);
            return (Boolean) r;
        } catch (Throwable t) {
            // When in doubt, consider the phone locked: DeX then stays on the independent display
            Ln.w("Could not read the lock state: " + t);
            return true;
        }
    }

    public void start() {
        thread = new Thread(() -> {
            int agree = 0;
            try {
                while (!Thread.currentThread().isInterrupted()) {
                    Thread.sleep(PERIOD_MS);
                    boolean inUse = phoneInUse();
                    lastInUse = inUse;
                    boolean wantVdm = !inUse;
                    if (wantVdm == capture.isUsingVdm() || capture.isSwitching()) {
                        agree = 0;
                        continue;
                    }
                    if (++agree >= AGREEMENT) {
                        agree = 0;
                        capture.switchHost(wantVdm);
                    }
                }
            } catch (InterruptedException e) {
                // stopped
            } catch (Throwable t) {
                Ln.e("Automatic display switching stopped", t);
            }
        }, "dxm-auto-switch");
        thread.setDaemon(true);
        thread.start();
    }

    public void stop() {
        if (thread != null) {
            thread.interrupt();
        }
    }
}
