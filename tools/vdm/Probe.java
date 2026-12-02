import java.lang.reflect.*;
public class Probe {
    static void dump(String name, String filter) {
        try {
            Class<?> c = Class.forName(name);
            for (Method m : c.getDeclaredMethods()) if (filter == null || m.getName().matches(filter)) System.out.println(name.replaceAll(".*\\.", "") + "." + m.getName() + Arrays.toString(m.getParameterTypes()).replace("class ", ""));
            for (Field f : c.getDeclaredFields()) if (Modifier.isStatic(f.getModifiers()) && f.getType() == String.class && (filter == null || f.getName().matches(filter))) { f.setAccessible(true); System.out.println(name.replaceAll(".*\\.", "") + "." + f.getName() + " = " + f.get(null)); }
            if (name.endsWith("Builder")) for (Constructor<?> k : c.getDeclaredConstructors()) System.out.println("new " + name + Arrays.toString(k.getParameterTypes()));
        } catch (Throwable t) { System.out.println(name + ": " + t); }
    }
    static class Arrays { static String toString(Object[] a) { return java.util.Arrays.toString(a); } }
    public static void main(String[] a) {
        for (java.lang.reflect.Method m : android.view.MotionEvent.class.getMethods()) if (m.getName().equals("obtain") && m.getParameterTypes().length >= 15) System.out.println("obtain" + java.util.Arrays.toString(m.getParameterTypes()));
        for (String f : new String[]{"CLASSIFICATION_TWO_FINGER_SWIPE","AXIS_GESTURE_SCROLL_X_DISTANCE","AXIS_GESTURE_SCROLL_Y_DISTANCE","AXIS_GESTURE_X_OFFSET","AXIS_GESTURE_Y_OFFSET"}) try { System.out.println(f+"="+android.view.MotionEvent.class.getField(f).getInt(null)); } catch (Throwable t) { System.out.println(f+": "+t); }
    }
}
