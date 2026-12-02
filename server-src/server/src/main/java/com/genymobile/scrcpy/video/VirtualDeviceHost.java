package com.genymobile.scrcpy.video;

import com.genymobile.scrcpy.FakeContext;
import com.genymobile.scrcpy.util.Ln;

import android.hardware.display.VirtualDisplay;
import android.hardware.display.VirtualDisplayConfig;
import android.view.Surface;

import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.time.Duration;

/**
 * DX Manager: hosts the DeX display on a virtual device (VirtualDeviceManager, like app streaming to a computer).
 * <p>
 * The displays of a virtual device belong to the display group of that device, which has its own power state: the phone can sleep, be
 * locked and have its screen off while the DeX display keeps running. On One UI 9 this is the only way: a display created by DisplayManager is
 * always put in the default group, whatever its flags.
 * <p>
 * Requires a companion device association owned by com.android.shell (created by the client with the owner's consent).
 */
public final class VirtualDeviceHost {

    private static final int LOCK_STATE_DEFAULT = 0;
    private static final int LOCK_STATE_ALWAYS_UNLOCKED = 1;

    private final Object device;

    private VirtualDeviceHost(Object device) {
        this.device = device;
    }

    private static Object invoke(Object target, String name, Object... args) throws ReflectiveOperationException {
        for (Method m : target.getClass().getMethods()) {
            if (m.getName().equals(name) && m.getParameterTypes().length == args.length) {
                return m.invoke(target, args);
            }
        }
        throw new NoSuchMethodException(target.getClass().getName() + "." + name);
    }

    public static VirtualDeviceHost create(int associationId, String name, boolean alwaysUnlocked) throws ReflectiveOperationException {
        Object vdm = FakeContext.get().getSystemService("virtualdevice");
        if (vdm == null) {
            throw new ReflectiveOperationException("No virtual device service");
        }
        // The calls must be attributed to com.android.shell (the owner of the association), not to the system context
        Field context = vdm.getClass().getDeclaredField("mContext");
        context.setAccessible(true);
        context.set(vdm, FakeContext.get());

        Object builder = Class.forName("android.companion.virtual.VirtualDeviceParams$Builder").getConstructor().newInstance();
        invoke(builder, "setName", name);
        invoke(builder, "setLockState", alwaysUnlocked ? LOCK_STATE_ALWAYS_UNLOCKED : LOCK_STATE_DEFAULT);
        try {
            // The session keeps the display active (keep_active); these only prevent the device from dimming on its own
            invoke(builder, "setScreenOffTimeout", Duration.ofHours(24));
            invoke(builder, "setDimDuration", Duration.ofHours(24));
        } catch (ReflectiveOperationException e) {
            Ln.w("Virtual device timeouts not supported: " + e);
        }
        Object params = invoke(builder, "build");
        Object device = invoke(vdm, "createVirtualDevice", associationId, params);
        Ln.i("Virtual device created (association " + associationId + ")");
        return new VirtualDeviceHost(device);
    }

    public VirtualDisplay createDisplay(String name, int width, int height, int dpi, Surface surface, int flags, float refreshRate)
            throws ReflectiveOperationException {
        VirtualDisplayConfig.Builder builder = new VirtualDisplayConfig.Builder(name, width, height, dpi).setSurface(surface).setFlags(flags);
        try {
            // Without it, a virtual device display has no home (no DeX desktop, no taskbar)
            VirtualDisplayConfig.Builder.class.getMethod("setHomeSupported", boolean.class).invoke(builder, true);
        } catch (ReflectiveOperationException e) {
            Ln.w("Home not supported on the virtual display: " + e);
        }
        if (refreshRate > 0) {
            builder.setRequestedRefreshRate(refreshRate);
        }
        return (VirtualDisplay) invoke(device, "createVirtualDisplay", builder.build(), null, null);
    }

    public void close() {
        try {
            invoke(device, "close");
        } catch (ReflectiveOperationException e) {
            Ln.w("Could not close the virtual device: " + e);
        }
    }
}
