package com.genymobile.scrcpy.video;

import com.genymobile.scrcpy.FakeContext;
import com.genymobile.scrcpy.util.Command;

import java.util.HashSet;
import java.util.Set;

/** DX Manager: the display currently shown on the Mac and the apps it holds. */
public final class DexDisplay {

    private static volatile int id = -1;

    private DexDisplay() {
    }

    public static void set(int displayId) {
        id = displayId;
    }

    /** UIDs of the apps that have an activity on the DeX display. */
    public static Set<Integer> appUids() {
        Set<Integer> uids = new HashSet<>();
        int display = id;
        if (display < 0) {
            return uids;
        }
        try {
            String dump = Command.execReadOutput("dumpsys", "activity", "activities");
            boolean mine = false;
            for (String line : dump.split("\\n")) {
                if (line.startsWith("Display #")) {
                    mine = line.startsWith("Display #" + display + " ");
                } else if (mine) {
                    int i = line.indexOf("packageName=");
                    if (i >= 0) {
                        String pkg = line.substring(i + 12).split("[\\s]")[0];
                        try {
                            uids.add(FakeContext.get().getPackageManager().getPackageUid(pkg, 0));
                        } catch (Exception e) {
                            // uninstalled meanwhile
                        }
                    }
                }
            }
        } catch (Exception e) {
            // keep the previous routing
            return null;
        }
        return uids;
    }
}
