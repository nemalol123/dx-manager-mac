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

    private static Object taskManager;
    private static java.lang.reflect.Method rootTasksOnDisplay;
    private static java.lang.reflect.Field childTaskNames;
    private static boolean directFailed;
    private static final java.util.Map<String, Integer> UIDS = new java.util.HashMap<>();

    /** UIDs of the apps that have a task on the DeX display (minimized ones included). */
    public static Set<Integer> appUids() {
        int display = id;
        if (display < 0) {
            return new HashSet<>();
        }
        Set<String> packages = directFailed ? null : packagesDirect(display);
        if (packages == null) {
            packages = packagesFromDump(display);
        }
        if (packages == null) {
            return null; // keep the previous routing
        }
        Set<Integer> uids = new HashSet<>();
        for (String pkg : packages) {
            Integer uid = UIDS.get(pkg);
            if (uid == null) {
                try {
                    uid = FakeContext.get().getPackageManager().getPackageUid(pkg, 0);
                    UIDS.put(pkg, uid);
                } catch (Exception e) {
                    continue; // uninstalled meanwhile
                }
            }
            uids.add(uid);
        }
        return uids;
    }

    /** One binder call for the tasks of the display (a full "dumpsys activity" every second cost the system much more). */
    private static Set<String> packagesDirect(int display) {
        try {
            if (taskManager == null) {
                android.os.IBinder binder = (android.os.IBinder) Class.forName("android.os.ServiceManager").getMethod("getService", String.class)
                        .invoke(null, "activity_task");
                taskManager = Class.forName("android.app.IActivityTaskManager$Stub").getMethod("asInterface", android.os.IBinder.class)
                        .invoke(null, binder);
                rootTasksOnDisplay = taskManager.getClass().getMethod("getAllRootTaskInfosOnDisplay", int.class);
                childTaskNames = Class.forName("android.app.ActivityTaskManager$RootTaskInfo").getField("childTaskNames");
            }
            Set<String> packages = new HashSet<>();
            for (Object info : (java.util.List<?>) rootTasksOnDisplay.invoke(taskManager, display)) {
                String[] names = (String[]) childTaskNames.get(info);
                if (names == null) {
                    continue;
                }
                for (String n : names) {
                    int slash = n == null ? -1 : n.indexOf('/');
                    if (slash > 0) {
                        packages.add(n.substring(0, slash));
                    }
                }
            }
            return packages;
        } catch (Throwable t) {
            directFailed = true;
            com.genymobile.scrcpy.util.Ln.w("Task query unavailable, falling back to dumpsys: " + t);
            return null;
        }
    }

    private static Set<String> packagesFromDump(int display) {
        try {
            String dump = Command.execReadOutput("dumpsys", "activity", "activities");
            Set<String> packages = new HashSet<>();
            boolean mine = false;
            for (String line : dump.split("\\n")) {
                if (line.startsWith("Display #")) {
                    mine = line.startsWith("Display #" + display + " ");
                } else if (mine) {
                    int i = line.indexOf("packageName=");
                    if (i >= 0) {
                        packages.add(line.substring(i + 12).split("[\\s]")[0]);
                    }
                }
            }
            return packages;
        } catch (Exception e) {
            return null;
        }
    }
}
