package asb;

import java.lang.reflect.Method;

/*
 * Calls on networks without 3G (plan 4 L2), started by runtime/asb_calls_2g.sh through
 * app_process as root.
 *
 * Where 3G is switched off, a call that VoLTE cannot carry falls back to 2G (CSFB). Some ColorOS
 * builds keep 2G blocked through the "enable 2G" reason of the allowed network types
 * (TelephonyManager.ALLOWED_NETWORK_TYPES_REASON_ENABLE_2G), so with VoLTE unregistered the call
 * rings into nothing. The approach (set that reason's mask so it allows 2G again, per active
 * subscription) follows the MIT-licensed oneplus-2g-csfb-fix; this is an independent
 * implementation. The shell script decides when; it saves the original mask and restores it.
 *
 * Only public java.* types are referenced at compile time; the telephony and subscription
 * services are reached through ServiceManager by reflection, and each method is found by name
 * so a build that adds a calling-package parameter still matches. Nothing here reads or prints
 * a phone number, ICCID, IMSI or IMEI: only subscription ids, slot indexes and type masks.
 *
 * Modes (one line of key=value output each, exit 0 on success):
 *   subs               sub=<id> slot=<index> for each active subscription
 *   get <sub>          mask=<allowed types for the enable-2G reason>
 *   set <sub> <mask>   write the mask, read it back: result=ok|readback mask=<read>
 */
public final class Net2g {
    private static final int REASON_ENABLE_2G = 3;

    private Net2g() {}

    private static Object service(String name, String stub) throws Exception {
        Class<?> sm = Class.forName("android.os.ServiceManager");
        Object binder = sm.getMethod("getService", String.class).invoke(null, name);
        if (binder == null) throw new IllegalStateException("no_service_" + name);
        Class<?> ib = Class.forName("android.os.IBinder");
        Object svc = Class.forName(stub).getMethod("asInterface", ib).invoke(null, binder);
        if (svc == null) throw new IllegalStateException("no_interface_" + name);
        return svc;
    }

    /* Calls the first public method with this name whose parameters can be filled: ints and
     * longs in order from the given numbers, booleans false, the first String the shell's
     * package name and any further String null. */
    private static Object call(Object target, String name, long... nums) throws Exception {
        Exception last = null;
        for (Method m : target.getClass().getMethods()) {
            if (!m.getName().equals(name)) continue;
            Class<?>[] p = m.getParameterTypes();
            Object[] a = new Object[p.length];
            int n = 0, strings = 0;
            boolean ok = true;
            for (int i = 0; i < p.length && ok; i++) {
                if (p[i] == int.class) { if (n < nums.length) a[i] = (int) nums[n++]; else ok = false; }
                else if (p[i] == long.class) { if (n < nums.length) a[i] = nums[n++]; else ok = false; }
                else if (p[i] == boolean.class) a[i] = Boolean.FALSE;
                else if (p[i] == String.class) a[i] = (strings++ == 0) ? "com.android.shell" : null;
                else ok = false;
            }
            if (!ok || n != nums.length) continue;
            try {
                return m.invoke(target, a);
            } catch (java.lang.reflect.InvocationTargetException e) {
                last = e.getCause() instanceof Exception ? (Exception) e.getCause() : e;
            }
        }
        if (last != null) throw last;
        throw new NoSuchMethodException(name);
    }

    private static Object phone() throws Exception {
        return service("phone", "com.android.internal.telephony.ITelephony$Stub");
    }

    private static long get(Object tel, int sub) throws Exception {
        return ((Number) call(tel, "getAllowedNetworkTypesForReason", sub, REASON_ENABLE_2G)).longValue();
    }

    public static void main(String[] args) {
        String mode = args.length > 0 ? args[0] : "";
        try {
            if (mode.equals("subs")) {
                Object isub = service("isub", "com.android.internal.telephony.ISub$Stub");
                int[] ids = (int[]) call(isub, "getActiveSubIdList");
                if (ids != null) {
                    for (int id : ids) {
                        int slot = -1;
                        try { slot = ((Number) call(isub, "getSlotIndex", id)).intValue(); } catch (Exception ignored) { }
                        System.out.println("sub=" + id + " slot=" + slot);
                    }
                }
            } else if (mode.equals("get") && args.length == 2) {
                System.out.println("mask=" + get(phone(), Integer.parseInt(args[1])));
            } else if (mode.equals("set") && args.length == 3) {
                int sub = Integer.parseInt(args[1]);
                long want = Long.parseLong(args[2]);
                Object tel = phone();
                call(tel, "setAllowedNetworkTypesForReason", sub, REASON_ENABLE_2G, want);
                long now = get(tel, sub);
                System.out.println((now == want ? "result=ok" : "result=readback") + " mask=" + now);
                if (now != want) System.exit(3);
            } else {
                System.out.println("result=bad_request");
                System.exit(2);
            }
        } catch (Throwable t) {
            System.out.println("result=error reason=" + t.getClass().getSimpleName());
            System.exit(1);
        }
    }
}
