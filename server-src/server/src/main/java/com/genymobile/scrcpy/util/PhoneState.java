package com.genymobile.scrcpy.util;

import com.genymobile.scrcpy.device.Device;

import android.os.IBinder;
import android.os.SystemClock;

import java.lang.reflect.Method;
import java.util.List;
import java.util.concurrent.CopyOnWriteArrayList;

/**
 * DX Manager: one poller for the power and lock state of the phone, shared by the automatic display switch, the phone status messages and
 * the screen guard (they used to make the same binder calls each on their own thread).
 * <p>
 * While at least one user holds it, {@code isScreenOn(0)} is read every 150 ms and {@code isDeviceLocked} every 400 ms, or at once when the
 * screen state changes. Readers get the published values (no binder call), can wait for the next sample, or be notified on change.
 */
public final class PhoneState {

    public interface Listener {
        /** Called on the poller thread when the screen or the lock state changed. */
        void onPhoneStateChanged(boolean screenOn, boolean locked);
    }

    private static final long SCREEN_PERIOD_MS = 150;
    private static final long LOCK_PERIOD_MS = 400;

    private static final Object MONITOR = new Object();
    private static final Object POLL_LOCK = new Object();
    private static final List<Listener> LISTENERS = new CopyOnWriteArrayList<>();

    private static int users;
    private static Thread thread;

    private static volatile boolean screenOn;
    private static volatile boolean locked = true;
    /** Number of samples published (0: none yet, the readers query the services directly). */
    private static volatile long sampleSeq;
    private static long lastLockRead;

    private static volatile Object trust;
    private static volatile int isDeviceLockedArgs;
    private static volatile Method isDeviceLockedMethod;

    private PhoneState() {
    }

    /** Start polling (reference counted). */
    public static void acquire() {
        synchronized (MONITOR) {
            if (users++ == 0) {
                thread = new Thread(PhoneState::loop, "dxm-phone-state");
                thread.setDaemon(true);
                thread.start();
            }
        }
    }

    /** Stop polling once the last user released it. */
    public static void release() {
        synchronized (MONITOR) {
            if (users > 0 && --users == 0) {
                thread.interrupt();
                thread = null;
                sampleSeq = 0;
                MONITOR.notifyAll();
            }
        }
    }

    public static void addListener(Listener listener) {
        LISTENERS.add(listener);
    }

    public static void removeListener(Listener listener) {
        LISTENERS.remove(listener);
    }

    private static boolean polling() {
        return sampleSeq > 0;
    }

    public static boolean isPolled() {
        return polling();
    }

    /** Both values of one sample: bit 0 screen on, bit 1 locked. */
    public static int snapshot() {
        synchronized (POLL_LOCK) {
            return (isScreenOn() ? 1 : 0) | (isLocked() ? 2 : 0);
        }
    }

    /** Interactive state of the main display (last sample, or read now if nobody polls). */
    public static boolean isScreenOn() {
        return polling() ? screenOn : Device.isScreenOn(0);
    }

    /** Lock state (last sample, or read now if nobody polls). */
    public static boolean isLocked() {
        return polling() ? locked : readDeviceLocked();
    }

    /** True while the phone is in use: awake and unlocked. */
    public static boolean phoneInUse() {
        if (polling()) {
            return screenOn && !locked;
        }
        return Device.isScreenOn(0) && !readDeviceLocked();
    }

    /** Sequence number of the last published sample. */
    public static long sampleSeq() {
        return sampleSeq;
    }

    /** Wait until a sample newer than {@code seq} is published, for at most {@code timeoutMs}; returns the current sequence number. */
    public static long awaitSample(long seq, long timeoutMs) throws InterruptedException {
        long deadline = SystemClock.uptimeMillis() + timeoutMs;
        synchronized (MONITOR) {
            while (sampleSeq == seq) {
                long remaining = deadline - SystemClock.uptimeMillis();
                if (remaining <= 0) {
                    break;
                }
                MONITOR.wait(remaining);
            }
            return sampleSeq;
        }
    }

    /** Read both states now and publish them (for a caller that just changed them and must not act on a stale sample). */
    public static void refresh() {
        poll(true);
    }

    private static void loop() {
        boolean logged = false;
        while (!Thread.currentThread().isInterrupted()) {
            try {
                poll(false);
                Thread.sleep(SCREEN_PERIOD_MS);
            } catch (InterruptedException e) {
                break;
            } catch (Throwable t) {
                if (!logged) {
                    Ln.e("Phone state polling error", t);
                    logged = true;
                }
                SystemClock.sleep(SCREEN_PERIOD_MS);
            }
        }
    }

    private static void poll(boolean forceLock) {
        synchronized (POLL_LOCK) {
            long now = SystemClock.uptimeMillis();
            boolean first = sampleSeq == 0;
            boolean on = Device.isScreenOn(0);
            boolean lock = locked;
            // Screen on and locked: an unlock (fingerprint, face) can come any moment, read it on every tick
            if (first || forceLock || on != screenOn || (on && locked) || now - lastLockRead >= LOCK_PERIOD_MS) {
                lock = readDeviceLocked();
                lastLockRead = now;
            }
            boolean changed = first || on != screenOn || lock != locked;
            screenOn = on;
            locked = lock;
            synchronized (MONITOR) {
                // Published only while polled (a late sample of a released poller must not make readers trust stale values)
                if (thread != null && (Thread.currentThread() == thread || !first)) {
                    sampleSeq++;
                }
                MONITOR.notifyAll();
            }
            if (changed) {
                // Under the poll lock: listeners see the changes in order (they must be quick)
                for (Listener listener : LISTENERS) {
                    listener.onPhoneStateChanged(on, lock);
                }
            }
        }
    }

    private static Method isDeviceLockedMethod() throws ReflectiveOperationException {
        Method m = isDeviceLockedMethod;
        if (m == null) {
            synchronized (PhoneState.class) {
                m = isDeviceLockedMethod;
                if (m == null) {
                    IBinder binder = (IBinder) Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "trust");
                    trust = Class.forName("android.app.trust.ITrustManager$Stub").getMethod("asInterface", IBinder.class).invoke(null, binder);
                    for (Method candidate : trust.getClass().getMethods()) {
                        if (candidate.getName().equals("isDeviceLocked")) {
                            m = candidate;
                        }
                    }
                    if (m == null) {
                        throw new NoSuchMethodException("ITrustManager.isDeviceLocked");
                    }
                    isDeviceLockedArgs = m.getParameterTypes().length;
                    isDeviceLockedMethod = m;
                }
            }
        }
        return m;
    }

    /** ITrustManager directly: KeyguardManager cannot be instantiated in this process on Android 17. */
    private static boolean readDeviceLocked() {
        try {
            Method m = isDeviceLockedMethod();
            Object r = isDeviceLockedArgs == 2 ? m.invoke(trust, 0, 0) : m.invoke(trust, 0);
            return (Boolean) r;
        } catch (Throwable t) {
            // When in doubt, consider the phone locked: DeX then stays on the independent display
            Ln.w("Could not read the lock state: " + t);
            return true;
        }
    }
}
