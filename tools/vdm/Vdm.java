import android.companion.virtual.*;
import android.hardware.display.*;
import android.media.ImageReader;
import android.media.Image;
import android.os.*;
import java.lang.reflect.*;
import java.time.Duration;

public class Vdm {
    static class L extends Binder implements IVirtualDeviceActivityListener, IVirtualDeviceSoundEffectListener, IVirtualDisplayCallback {
        public IBinder asBinder() { return this; }
        @Override protected boolean onTransact(int code, Parcel data, Parcel reply, int flags) { return true; }
    }
    static Object call(Object o, String name, Object... args) throws Exception {
        for (Method m : o.getClass().getMethods()) if (m.getName().equals(name) && m.getParameterCount() == args.length) { m.setAccessible(true); return m.invoke(o, args); }
        throw new NoSuchMethodException(name);
    }
    static String sh(String c) throws Exception { java.lang.Process p = Runtime.getRuntime().exec(new String[]{"sh", "-c", c}); java.util.Scanner s = new java.util.Scanner(p.getInputStream()).useDelimiter("\\A"); String r = s.hasNext() ? s.next() : ""; p.waitFor(); return r.trim(); }
    public static void main(String[] a) throws Exception {
        Looper.prepare();
        int assoc = Integer.parseInt(a[0]);
        int flags = Integer.parseInt(a[1]);
        IBinder b = (IBinder) Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "virtualdevice");
        Object vdm = Class.forName("android.companion.virtual.IVirtualDeviceManager$Stub").getMethod("asInterface", IBinder.class).invoke(null, b);
        Object asb = Class.forName("android.content.AttributionSource$Builder").getConstructor(int.class).newInstance(2000);
        call(asb, "setPackageName", "com.android.shell");
        Object as = call(asb, "build");
        Object pb = Class.forName("android.companion.virtual.VirtualDeviceParams$Builder").getConstructor().newInstance();
        call(pb, "setName", "DX Manager");
        call(pb, "setLockState", 1);
        try { call(pb, "setScreenOffTimeout", Duration.ofHours(12)); call(pb, "setDimDuration", Duration.ofHours(12)); } catch (Exception e) { System.out.println("timeouts: " + e); }
        Object params = call(pb, "build");
        L l = new L();
        Object vd = call(vdm, "createVirtualDevice", new Binder(), as, assoc, params, l, l);
        System.out.println("virtual device id=" + call(vd, "getDeviceId"));
        ImageReader r = ImageReader.newInstance(1920, 1080, 1, 3);
        VirtualDisplayConfig cfg = new VirtualDisplayConfig.Builder("DX Manager VDM", 1920, 1080, 160).setSurface(r.getSurface()).setFlags(flags).build();
        int id = (Integer) call(vd, "createVirtualDisplay", cfg, l);
        System.out.println("display id=" + id);
        
        boolean shot1 = false, shot2 = false; long t0 = SystemClock.uptimeMillis(); int frames = 0; long last = 0; int step = 0;
        while (SystemClock.uptimeMillis() - t0 < Integer.parseInt(a[2]) * 1000L) {
            Image im = r.acquireLatestImage();
            if (im != null) {
                frames++; last = im.getTimestamp();
                long sec = (SystemClock.uptimeMillis() - t0) / 1000;
                if ((sec == 9 && !shot1) || (sec >= Integer.parseInt(a[2]) - 3 && !shot2)) {
                    Image.Plane pl = im.getPlanes()[0];
                    android.graphics.Bitmap bm = android.graphics.Bitmap.createBitmap(pl.getRowStride() / pl.getPixelStride(), 1080, android.graphics.Bitmap.Config.ARGB_8888);
                    bm.copyPixelsFromBuffer(pl.getBuffer());
                    String f = "/data/local/tmp/dxm-" + (shot1 ? "after" : "before") + ".png";
                    java.io.FileOutputStream o = new java.io.FileOutputStream(f); bm.compress(android.graphics.Bitmap.CompressFormat.PNG, 90, o); o.close();
                    if (shot1) shot2 = true; else shot1 = true;
                    System.out.println("saved " + f);
                }
                im.close();
            }
            long s = (SystemClock.uptimeMillis() - t0) / 1000;
            if (s / 4 != step) { step = (int) (s / 4); System.out.println(s + "s frames=" + frames + " phone=" + sh("dumpsys power | grep -m1 -o 'mWakefulness=[A-Za-z]*'") + " " + sh("dumpsys trust | grep -m1 -oE 'deviceLocked=[01]'") + " panel=" + sh("dumpsys SurfaceFlinger | grep -m1 -oE 'powerMode=[A-Z_]+'") + " groups=" + sh("dumpsys power | grep -E 'groupId=|wakefulness=' | tr -s ' ' | tr '\\n' ' ' | cut -c1-160")); }
            if (s == Integer.parseInt(a[3])) { sh("input keyevent 26"); System.out.println("--- phone power key pressed"); t0 -= 1000; }
            SystemClock.sleep(8);
        }
        System.out.println(sh("dumpsys display | grep -oE 'DisplayInfo.\"DX Manager VDM\", displayId [0-9]+, displayGroupId [0-9]+' | head -1"));
        call(vd, "close");
        System.out.println("closed");
        System.exit(0);
    }
}
