package com.genymobile.scrcpy;

import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.drawable.Drawable;
import android.util.Base64;

import java.io.ByteArrayOutputStream;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/**
 * DX Manager: lists the launchable apps with their labels and icons, for the Mac-side taskbar. Read only; one line per app:
 * {@code package \t component \t label \t base64 PNG icon}.
 */
public final class AppInfo {
    private AppInfo() {
    }

    public static void main(String... args) {
        android.os.Looper.prepareMainLooper();
        Workarounds.apply();
        int size = args.length > 0 ? Integer.parseInt(args[0]) : 96;
        PackageManager pm = FakeContext.get().getPackageManager();
        Intent intent = new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER);
        List<ResolveInfo> list = pm.queryIntentActivities(intent, 0);
        Set<String> seen = new HashSet<>();
        StringBuilder out = new StringBuilder();
        for (ResolveInfo r : list) {
            String pkg = r.activityInfo.packageName;
            if (!seen.add(pkg)) {
                continue;
            }
            String label = pkg, icon = "";
            try {
                label = String.valueOf(r.loadLabel(pm)).replaceAll("[\\t\\n\\r]", " ").trim();
            } catch (Throwable ignored) {
                // keep the package name
            }
            try {
                // Straight from the app's resources: Samsung "live" icons (calendar) draw text, which needs fonts app_process lacks
                int res = r.activityInfo.getIconResource();
                android.content.pm.ApplicationInfo ai = r.activityInfo.applicationInfo;
                Drawable d = pm.getResourcesForApplication(ai).getDrawableForDensity(res != 0 ? res : ai.icon, 480, null);
                Bitmap b = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888);
                d.setBounds(0, 0, size, size);
                d.draw(new Canvas(b));
                ByteArrayOutputStream png = new ByteArrayOutputStream();
                b.compress(Bitmap.CompressFormat.PNG, 100, png);
                icon = Base64.encodeToString(png.toByteArray(), Base64.NO_WRAP);
            } catch (Throwable ignored) {
                // no icon
            }
            out.append(pkg).append('\t').append(pkg).append('/').append(r.activityInfo.name).append('\t').append(label).append('\t').append(icon).append('\n');
        }
        System.out.print(out);
        System.out.flush();
        System.exit(0);
    }
}
