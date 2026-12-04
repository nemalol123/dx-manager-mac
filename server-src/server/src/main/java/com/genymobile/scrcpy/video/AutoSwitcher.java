package com.genymobile.scrcpy.video;

import com.genymobile.scrcpy.util.Ln;
import com.genymobile.scrcpy.util.PhoneState;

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

    /** True while the phone is in use: awake and unlocked (shared poller, or read now if it is not running). */
    public static boolean phoneInUse() {
        return PhoneState.phoneInUse();
    }

    public void start() {
        PhoneState.acquire();
        thread = new Thread(() -> {
            int agree = 0;
            long seq = PhoneState.sampleSeq();
            try {
                while (!Thread.currentThread().isInterrupted()) {
                    // One decision per sample of the shared poller (every 150 ms)
                    long next = PhoneState.awaitSample(seq, 4 * PERIOD_MS);
                    if (next == seq && PhoneState.isPolled()) {
                        // Timed out: the same sample must not count twice towards the agreement
                        continue;
                    }
                    seq = next;
                    boolean inUse = PhoneState.phoneInUse();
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
            } finally {
                PhoneState.release();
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
