package asb;

import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/*
 * Touch report rate through the phone maker's touch HAL (V66 test50/51, experimental, option
 * touch_report_rate, off by default). Started by runtime/asb_touch_rate.sh through app_process
 * as root.
 *
 * Field test49/50 (OnePlus 15): the touch chip has no report-rate node in sysfs or proc, and its
 * only device node (/dev/tcm0) speaks the chip's raw command protocol, which ASB never writes. The
 * maker's route is the touch HAL, vendor.oplus.hardware.touch.IOplusTouch/default. Field test50:
 * the phone's own Java stub of that HAL (vendor.oplus.hardware.touch-V1-java.jar) has six methods,
 * none named for a game mode - the HAL is a gateway to the touch driver's nodes:
 *   int    isTouchNodeSupport(int deviceId, int nodeFlag)
 *   String touchReadNodeFile(int deviceId, int nodeFlag)
 *   int    touchWriteNodeFile(int deviceId, int nodeFlag, String info)
 * (the interface LineageOS's hardware/oplus also uses; version 2 only adds calls after these, so
 * version 1's transaction codes reach a version 2 service unchanged). LineageOS's "high touch
 * polling rate" for these phones is one call: node 26 (game_switch_enable) on touch IC 0, "1" on,
 * "0" off. The maker's touch driver (OnePlusOSS, touchpanel_proc.c) reads that value as hex into
 * its noise_level: 0 = off, anything above 0 = game mode; its Synaptics chip driver knows two more
 * levels, 0xb INTELLIGENT_GAME_MODE and 0xc EXTREME_GAME_MODE (the extreme game report rate, where
 * the phone's device tree sets one). This helper writes that node ONLY through the HAL's own
 * generated stub found on the phone (the real transaction codes and parameter types) and refuses
 * everything else:
 *   - deviceId is always 0 (the main panel);
 *   - nodeFlag 26, the game switch: "0", "1", "b" or "c" (b only to give back a level the phone had);
 *   - D12 (field test52, OnePlus 15, hbp5 touch service: node 26 answers -1, flags 182 and 184 are
 *     supported): newer LineageOS-based trees for these phones (AxionOS hardware/oplus,
 *     OplusTouchConstants.h) switch high touch polling through REPORT_RATE_NODE = 182 (a report-rate
 *     mode, "3" when on, "0" off) or HIGH_FRAME_ENABLE_NODE = 184 ("1"/"0", read back as
 *     "high_frame_value: N"). Node 184 takes "0" or "1"; node 182 a decimal mode 0..15 (only to
 *     write "3" or give back the mode the phone had).
 * Without the stub nothing is ever sent: a guessed transaction code could run any call. initialize()
 * is never called. No phone identifiers are read or printed.
 *
 * Modes (key=value lines, exit 0 on success):
 *   probe [jar...]           stub=found|missing source=<jar or classpath>
 *                            service=ok|<why> version=<n>
 *                            api=node|none   (the three node calls with exactly these types)
 *                            node26_support=<n>|error  node26=<value>|error   (reads only)
 *                            node182_support=, node182=, node184_support=, node184= (reads only)
 *                            supported_nodes=<ic:flag=answer,...>|none supported_total=<n>
 *                              (only when node 26 is not supported: support checks only)
 *                            methods=<names> methods_total=<n>
 *   get <node> [jar...]      value=<what the HAL reads back>
 *   set <node> <v> [jar...]  result=ok returned=<int>; refusals: result=refused reason=<why>
 */
public final class Touch {
    static final String SERVICE = "vendor.oplus.hardware.touch.IOplusTouch/default";
    static final String STUB = "vendor.oplus.hardware.touch.IOplusTouch$Stub";
    static final int DEVICE = 0;
    static final int GAME_SWITCH = 26;
    static final int REPORT_RATE = 182;
    static final int HIGH_FRAME = 184;

    private Touch() {}

    /* The only nodes and the only values ASB may write. */
    static boolean nodeAllowed(int node) { return node == GAME_SWITCH || node == REPORT_RATE || node == HIGH_FRAME; }
    static boolean valueAllowed(int node, String v) {
        if (v == null) return false;
        if (node == GAME_SWITCH) return "0".equals(v) || "1".equals(v) || "b".equals(v) || "c".equals(v);
        if (node == HIGH_FRAME) return "0".equals(v) || "1".equals(v);
        if (node == REPORT_RATE) return v.matches("[0-9]|1[0-5]");
        return false;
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

    /* A method with exactly this name, parameter types and return type, or null. */
    static Method exact(Class<?> ifc, String name, Class<?> ret, Class<?>... params) {
        for (Method m : ifc.getMethods()) {
            if (!m.getName().equals(name) || m.getReturnType() != ret) continue;
            Class<?>[] p = m.getParameterTypes();
            if (p.length != params.length) continue;
            boolean same = true;
            for (int i = 0; i < p.length; i++) same &= p[i] == params[i];
            if (same) return m;
        }
        return null;
    }
    static Method support(Class<?> ifc) { return exact(ifc, "isTouchNodeSupport", int.class, int.class, int.class); }
    static Method read(Class<?> ifc) { return exact(ifc, "touchReadNodeFile", String.class, int.class, int.class); }
    static Method write(Class<?> ifc) { return exact(ifc, "touchWriteNodeFile", int.class, int.class, int.class, String.class); }

    /* What the HAL reads back, made safe for one log line. */
    static String show(Object v) {
        if (v == null) return "null";
        String s = String.valueOf(v).trim().replaceAll("[^A-Za-z0-9_.,:=\\- ]", "?");
        return s.length() > 48 ? s.substring(0, 48) : s;
    }

    static Throwable cause(Throwable t) {
        return t instanceof java.lang.reflect.InvocationTargetException && t.getCause() != null ? t.getCause() : t;
    }

    static int node(String s) {
        try { return Integer.parseInt(s); } catch (NumberFormatException e) { return -1; }
    }

    /* Field test51 (OnePlus 15, hbp5 touch service): node 26 answers -1 to both the support check
     * and the read. Which node flags does this HAL know at all? Only isTouchNodeSupport is asked -
     * nothing is read or written - for touch ICs 0 and 1 and flags 0..255; the answers that are not
     * negative are printed (at most 40), so a later build can pick the right node from evidence. */
    static void scan(Class<?> ifc, Object h) {
        Method m = support(ifc);
        StringBuilder b = new StringBuilder();
        int found = 0, failed = 0;
        for (int d = 0; d <= 1; d++) {
            for (int n = 0; n <= 255; n++) {
                int r;
                try { r = node(show(m.invoke(h, d, n))); } catch (Throwable t) { failed++; continue; }
                if (r < 0) continue;
                if (found < 40) b.append(found > 0 ? "," : "").append(d).append(':').append(n).append('=').append(r);
                found++;
            }
        }
        System.out.println("supported_nodes=" + (found == 0 ? "none" : b.toString()));
        System.out.println("supported_total=" + found + " scan_errors=" + failed);
    }

    public static void main(String[] args) {
        String mode = args.length > 0 ? args[0] : "";
        try {
            int jarsFrom = mode.equals("probe") ? 1 : mode.equals("get") ? 2 : mode.equals("set") ? 3 : args.length;
            if (args.length < jarsFrom || jarsFrom == 0) { System.out.println("result=bad_request"); System.exit(2); }
            String[] where = new String[] {"-"};
            Class<?> st = stub(args, jarsFrom, where);
            Class<?> ifc = st == null ? null : iface(st);
            if (ifc == null) {
                System.out.println("stub=missing");
                System.exit(mode.equals("probe") ? 0 : 4);
            }
            boolean api = support(ifc) != null && read(ifc) != null && write(ifc) != null;
            if (mode.equals("probe")) {
                System.out.println("stub=found source=" + where[0]);
                Object h = null;
                try {
                    h = hal(st);
                    String ver = "-";
                    Method v = exact(ifc, "getInterfaceVersion", int.class);
                    if (v != null) ver = show(v.invoke(h));
                    System.out.println("service=ok version=" + ver);
                } catch (Throwable t) {
                    Throwable c = cause(t);
                    h = null;
                    System.out.println("service=" + (c.getMessage() != null && c.getMessage().startsWith("no_") ? c.getMessage() : c.getClass().getSimpleName()));
                }
                System.out.println("api=" + (api ? "node" : "none"));
                if (api && h != null) {
                    String sup, val;
                    try { sup = show(support(ifc).invoke(h, DEVICE, GAME_SWITCH)); } catch (Throwable t) { sup = "error"; }
                    try { val = show(read(ifc).invoke(h, DEVICE, GAME_SWITCH)); } catch (Throwable t) { val = "error"; }
                    System.out.println("node26_support=" + sup);
                    System.out.println("node26=" + val);
                    boolean newer = false;
                    for (int n : new int[] {REPORT_RATE, HIGH_FRAME}) {
                        String s2, v2;
                        try { s2 = show(support(ifc).invoke(h, DEVICE, n)); } catch (Throwable t) { s2 = "error"; }
                        if (node(s2) == 1) {
                            newer = true;
                            try { v2 = show(read(ifc).invoke(h, DEVICE, n)); } catch (Throwable t) { v2 = "error"; }
                        } else v2 = "-";
                        System.out.println("node" + n + "_support=" + s2);
                        System.out.println("node" + n + "=" + v2);
                    }
                    if (node(sup) <= 0 && !newer) scan(ifc, h);
                }
                List<String> names = new ArrayList<>();
                for (Method m : ifc.getMethods()) {
                    if (m.getDeclaringClass() != ifc || Modifier.isStatic(m.getModifiers())) continue;
                    names.add(m.getName());
                }
                Collections.sort(names);
                StringBuilder b = new StringBuilder();
                for (int i = 0; i < names.size() && i < 12; i++) b.append(i > 0 ? "," : "").append(names.get(i));
                System.out.println("methods=" + b);
                System.out.println("methods_total=" + names.size());
                return;
            }
            if (!mode.equals("get") && !mode.equals("set")) { System.out.println("result=bad_request"); System.exit(2); }
            if (!api) { System.out.println("result=no_node_api"); System.exit(5); }
            int n = node(args[1]);
            if (!nodeAllowed(n)) { System.out.println("result=refused reason=node_not_allowed"); System.exit(6); }
            if (mode.equals("get")) {
                System.out.println("value=" + show(read(ifc).invoke(hal(st), DEVICE, n)));
                return;
            }
            String v = args[2];
            if (!valueAllowed(n, v)) { System.out.println("result=refused reason=value_not_allowed"); System.exit(6); }
            Object r = write(ifc).invoke(hal(st), DEVICE, n, v);
            System.out.println("result=ok returned=" + show(r));
        } catch (Throwable t) {
            System.out.println("result=error reason=" + cause(t).getClass().getSimpleName());
            System.exit(1);
        }
    }
}
