package asb;

import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Locale;

/*
 * Touch report rate through the phone maker's touch HAL (V66 test50, experimental, option
 * touch_report_rate, off by default). Started by runtime/asb_touch_rate.sh through app_process
 * as root.
 *
 * Field test49/50 (OnePlus 15): the touch chip has no report-rate node in sysfs or proc, and its
 * only device node (/dev/tcm0) speaks the chip's raw command protocol, which ASB never writes. The
 * maker's own route is the touch HAL, vendor.oplus.hardware.touch.IOplusTouch/default, whose
 * binaries name gameMode, extremeGameReportRate and similar calls. This helper talks to that HAL
 * only through the HAL's own generated Java stub, found on the phone (the default class path, or
 * a framework jar the shell names): the stub carries the real transaction codes and parameter
 * types. Without the stub nothing is ever sent - a guessed transaction code could run any method,
 * including ones that change the phone's state for good.
 *
 * What may be called:
 *   - read: a method with no parameters whose name starts with get/is or ends with Support(ed),
 *     and whose name speaks of game, rate, report or sample;
 *   - set:  a method whose name speaks of game mode or a report/sample rate, is not a read, and
 *     takes exactly one int (or one boolean); the value is 0..3 (boolean: 0/1).
 * Everything else is refused. No phone identifiers are read or printed.
 *
 * Modes (key=value lines, exit 0 on success):
 *   probe [jar...]           stub=found|missing source=<jar or classpath> version=<n>
 *                            then m=<name>(<params>)-><return> code=<n> for the interesting
 *                            methods and methods_total=<n>
 *   get <method> [jar...]    value=<result>
 *   set <method> <n> [jar...] result=ok returned=<result>; refusals: result=refused reason=<why>
 */
public final class Touch {
    static final String SERVICE = "vendor.oplus.hardware.touch.IOplusTouch/default";
    static final String STUB = "vendor.oplus.hardware.touch.IOplusTouch$Stub";

    private Touch() {}

    static String lower(String s) { return s.toLowerCase(Locale.ROOT); }

    static boolean interesting(String name) {
        String n = lower(name);
        return n.contains("game") || n.contains("rate") || n.contains("report") || n.contains("sample")
            || n.contains("freq");
    }

    static boolean isRead(Method m) {
        String n = lower(m.getName());
        return m.getParameterTypes().length == 0 && interesting(m.getName())
            && (n.startsWith("get") || n.startsWith("is") || n.endsWith("support") || n.endsWith("supported"));
    }

    static boolean isSet(Method m) {
        String n = lower(m.getName());
        if (n.startsWith("get") || n.startsWith("is") || n.endsWith("support") || n.endsWith("supported")) return false;
        boolean named = n.contains("gamemode") || n.contains("reportrate") || n.contains("samplerate")
            || n.equals("setgamemode");
        if (!named) return false;
        Class<?>[] p = m.getParameterTypes();
        return p.length == 1 && (p[0] == int.class || p[0] == boolean.class);
    }

    /* The stub class: the default class path first, then each jar the shell named. */
    static Class<?> stub(String[] jars, int from, String[] where) {
        try {
            Class<?> c = Class.forName(STUB);
            where[0] = "classpath";
            return c;
        } catch (Throwable ignored) { }
        for (int i = from; i < jars.length; i++) {
            try {
                ClassLoader cl = (ClassLoader) Class.forName("dalvik.system.PathClassLoader")
                    .getConstructor(String.class, ClassLoader.class)
                    .newInstance(jars[i], Touch.class.getClassLoader());
                Class<?> c = Class.forName(STUB, false, cl);
                where[0] = jars[i].substring(jars[i].lastIndexOf('/') + 1);
                return c;
            } catch (Throwable ignored) { }
        }
        return null;
    }

    static Object hal(Class<?> stub) throws Exception {
        Class<?> sm = Class.forName("android.os.ServiceManager");
        Object binder = sm.getMethod("checkService", String.class).invoke(null, SERVICE);
        if (binder == null) throw new IllegalStateException("no_service");
        Class<?> ib = Class.forName("android.os.IBinder");
        Object proxy = stub.getMethod("asInterface", ib).invoke(null, binder);
        if (proxy == null) throw new IllegalStateException("no_interface");
        return proxy;
    }

    static Class<?> iface(Class<?> stub) {
        for (Class<?> i : stub.getInterfaces()) {
            if (i.getName().endsWith(".IOplusTouch")) return i;
        }
        return null;
    }

    static String sig(Method m) {
        StringBuilder b = new StringBuilder(m.getName()).append('(');
        Class<?>[] p = m.getParameterTypes();
        for (int i = 0; i < p.length; i++) b.append(i > 0 ? "," : "").append(p[i].getSimpleName());
        return b.append(")->").append(m.getReturnType().getSimpleName()).toString();
    }

    static int code(Class<?> stub, String name) {
        try {
            Field f = stub.getDeclaredField("TRANSACTION_" + name);
            f.setAccessible(true);
            return f.getInt(null);
        } catch (Throwable t) {
            return -1;
        }
    }

    static Method find(Class<?> ifc, String name) {
        for (Method m : ifc.getMethods()) if (m.getName().equals(name)) return m;
        return null;
    }

    static String show(Object v) {
        if (v == null) return "null";
        if (v instanceof int[]) {
            int[] a = (int[]) v;
            StringBuilder b = new StringBuilder();
            for (int i = 0; i < a.length && i < 16; i++) b.append(i > 0 ? "," : "").append(a[i]);
            return "[" + b + "]";
        }
        String s = String.valueOf(v).replaceAll("[^A-Za-z0-9_.,:=\\-\\[\\] ]", "?");
        return s.length() > 64 ? s.substring(0, 64) : s;
    }

    public static void main(String[] args) {
        String mode = args.length > 0 ? args[0] : "";
        try {
            int jarsFrom = mode.equals("probe") ? 1 : mode.equals("get") ? 2 : mode.equals("set") ? 3 : args.length;
            if (args.length < jarsFrom) { System.out.println("result=bad_request"); System.exit(2); }
            String[] where = new String[] {"-"};
            Class<?> st = stub(args, jarsFrom, where);
            Class<?> ifc = st == null ? null : iface(st);
            if (ifc == null) {
                System.out.println("stub=missing");
                System.exit(mode.equals("probe") ? 0 : 4);
            }
            if (mode.equals("probe")) {
                System.out.println("stub=found source=" + where[0]);
                String ver = "-";
                try {
                    Object h = hal(st);
                    Method v = find(ifc, "getInterfaceVersion");
                    if (v != null && v.getParameterTypes().length == 0) ver = show(v.invoke(h));
                    System.out.println("service=ok version=" + ver);
                } catch (Throwable t) {
                    Throwable c = t instanceof java.lang.reflect.InvocationTargetException && t.getCause() != null ? t.getCause() : t;
                    System.out.println("service=" + (c.getMessage() != null && c.getMessage().startsWith("no_") ? c.getMessage() : c.getClass().getSimpleName()));
                }
                List<String> out = new ArrayList<>();
                int total = 0;
                for (Method m : ifc.getMethods()) {
                    if (m.getDeclaringClass() != ifc || Modifier.isStatic(m.getModifiers())) continue;
                    total++;
                    if (!interesting(m.getName())) continue;
                    String kind = isRead(m) ? "read" : isSet(m) ? "set" : "no";
                    out.add("m=" + sig(m) + " code=" + code(st, m.getName()) + " use=" + kind);
                }
                Collections.sort(out);
                for (String s : out) System.out.println(s);
                System.out.println("methods_total=" + total);
                return;
            }
            String name = args[1];
            Method m = find(ifc, name);
            if (m == null) { System.out.println("result=no_method"); System.exit(5); }
            if (mode.equals("get")) {
                if (!isRead(m)) { System.out.println("result=refused reason=not_a_read sig=" + sig(m)); System.exit(6); }
                System.out.println("value=" + show(m.invoke(hal(st))));
                return;
            }
            if (mode.equals("set")) {
                if (!isSet(m)) { System.out.println("result=refused reason=not_a_rate_setter sig=" + sig(m)); System.exit(6); }
                int n = Integer.parseInt(args[2]);
                Class<?> p = m.getParameterTypes()[0];
                if (n < 0 || n > 3 || (p == boolean.class && n > 1)) {
                    System.out.println("result=refused reason=value_out_of_range"); System.exit(6);
                }
                Object h = hal(st);
                Object r = m.invoke(h, p == boolean.class ? (Object) Boolean.valueOf(n != 0) : (Object) Integer.valueOf(n));
                System.out.println("result=ok returned=" + (m.getReturnType() == void.class ? "void" : show(r)));
                return;
            }
            System.out.println("result=bad_request");
            System.exit(2);
        } catch (Throwable t) {
            Throwable c = t instanceof java.lang.reflect.InvocationTargetException && t.getCause() != null ? t.getCause() : t;
            System.out.println("result=error reason=" + c.getClass().getSimpleName());
            System.exit(1);
        }
    }
}
