package com.genymobile.scrcpy.util;

import com.genymobile.scrcpy.AndroidVersions;
import com.genymobile.scrcpy.wrappers.ServiceManager;

import android.os.Build;

import java.io.File;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * DX Manager: the input port association of the UHID devices (scrcpy:PID → display) is normally removed by the server. If the server is
 * killed, it survives until the phone reboots: remove those whose server process is gone.
 */
public final class InputPorts {

    private static final Pattern ASSOCIATION = Pattern.compile("port: (scrcpy:(\\d+))\\s+uniqueId: virtual:com\\.android\\.shell,\\d+,DX Manager ");

    private InputPorts() {
        // not instantiable
    }

    public static void removeStale() {
        if (Build.VERSION.SDK_INT < AndroidVersions.API_35_ANDROID_15) {
            return;
        }
        try {
            String dump = Command.execReadOutput("dumpsys", "input");
            Matcher m = ASSOCIATION.matcher(dump);
            while (m.find()) {
                if (!new File("/proc/" + m.group(2)).exists()) {
                    ServiceManager.getInputManager().removeUniqueIdAssociationByPort(m.group(1));
                    Ln.i("Removed stale input port association " + m.group(1));
                }
            }
        } catch (Throwable e) {
            Ln.w("Could not clean input port associations: " + e.getMessage());
        }
    }
}
