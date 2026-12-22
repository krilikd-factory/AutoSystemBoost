package asb;

import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;

/*
 * SOTER key check (V67-test10), started by runtime/asb_soter_fix.sh through app_process as root.
 *
 * CommercialEngineerMode's Key Status page shows whether the phone's SOTER key works. The same
 * question can be asked without opening the page: the app's own class
 * com.oplus.engineermode.security.SecurityInterface has the static calls isSoterKeySupport() and
 * verifyAttkKeyPair() (the public tool Rprop/RKPConfig calls them this way as root). This helper
 * loads that class from the app installed on the phone and calls those two, nothing else: both
 * only read. No key is created, exported or changed, and no identifier is read or printed.
 *
 *   check <app.apk> [vendor jar...]   state=pass|fail|unknown type=<return type> raw=<answer>
 *                                     or state=unknown reason=<why>
 * A boolean true or an int 0 is a pass; any other boolean or int is a fail; an answer of another
 * type is reported and never guessed.
 */
public final class Soter {
    static final String API = "com.oplus.engineermode.security.SecurityInterface";

    private Soter() {}

    static String safe(Object v) {
        String s = String.valueOf(v).replaceAll("[^A-Za-z0-9_.-]", "_");
        return s.length() > 40 ? s.substring(0, 40) : s;
    }

    static String verdict(Object v) {
        if (v instanceof Boolean) return (Boolean) v ? "pass" : "fail";
        if (v instanceof Integer) return (Integer) v == 0 ? "pass" : "fail";
        return "unknown";
    }

    static Object ask(Class<?> api, String name) throws Exception {
        Method m = api.getDeclaredMethod(name);
        if (!Modifier.isStatic(m.getModifiers())) throw new NoSuchMethodException(name);
        m.setAccessible(true);
        return m.invoke(null);
    }

    static ClassLoader loader(String path, ClassLoader parent) throws Exception {
        return (ClassLoader) Class.forName("dalvik.system.PathClassLoader")
            .getConstructor(String.class, ClassLoader.class).newInstance(path, parent);
    }

    static String check(Class<?> api) {
        String step = "support";
        try {
            Object s = null;
            try { s = ask(api, "isSoterKeySupport"); } catch (NoSuchMethodException ignored) { }
            if (Boolean.FALSE.equals(s)) return "state=unknown reason=not_supported";
            step = "verify";
            Object v = ask(api, "verifyAttkKeyPair");
            return "state=" + verdict(v) + " type=" + (v == null ? "null" : safe(v.getClass().getSimpleName())) + " raw=" + safe(v);
        } catch (Throwable t) {
            Throwable c = t instanceof InvocationTargetException && t.getCause() != null ? t.getCause() : t;
            return "state=unknown reason=" + step + "_" + safe(c.getClass().getSimpleName());
        }
    }

    public static void main(String[] args) {
        String out;
        try {
            if (args.length < 2 || !"check".equals(args[0])) out = "state=unknown reason=bad_request";
            else {
                ClassLoader up = Soter.class.getClassLoader();
                StringBuilder jars = new StringBuilder();
                for (int i = 2; i < args.length; i++) jars.append(i > 2 ? ":" : "").append(args[i]);
                if (jars.length() > 0) up = loader(jars.toString(), up);
                out = check(Class.forName(API, true, loader(args[1], up)));
            }
        } catch (Throwable t) {
            out = "state=unknown reason=load_" + safe(t.getClass().getSimpleName());
        }
        System.out.println(out);
        System.out.flush();
        /* The vendor stub may leave binder threads behind. */
        Runtime.getRuntime().halt(0);
    }
}
