package asb;

import android.net.NetworkCapabilities;
import android.net.NetworkInfo;
import android.net.NetworkRequest;
import android.net.wifi.SupplicantState;
import android.net.wifi.WifiInfo;
import android.os.Bundle;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.Message;
import android.os.Messenger;
import java.lang.reflect.Field;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

/* "Wi-Fi for chosen apps": runs inside an app the owner picked, loaded by the Zygisk library
 * before the app's own code. While the phone's default network is mobile data, the answers of the
 * connectivity, Wi-Fi and job services are rewritten in this process only: the app sees an enabled,
 * connected, unmetered Wi-Fi. Traffic still goes over the SIM. With a real Wi-Fi nothing changes.
 *
 * ServiceManager.sCache is replaced by a map that hands out wrapped binders, so the framework
 * classes stay as they are and no native hook is left behind. The hidden members it needs are
 * named in NEED and resolved by the native side (an app class may not look them up); the order of
 * NEED is the order of the array install() receives; "|" parts forms of one member. Any missing
 * member = no change at all. */
public final class WifiView {
    /* kind, class, name, signature: F field, f static field, M method, m static method. */
    public static final String[] NEED = {
        "f android/os/ServiceManager sCache Ljava/util/Map;",
        "m android/os/ServiceManager getService (Ljava/lang/String;)Landroid/os/IBinder;",
        "m android/app/ActivityThread currentOpPackageName ()Ljava/lang/String;",
        "m android/app/ActivityThread currentPackageName ()Ljava/lang/String;",
        "m android/net/IConnectivityManager$Stub asInterface (Landroid/os/IBinder;)Landroid/net/IConnectivityManager;",
        "m android/net/wifi/IWifiManager$Stub asInterface (Landroid/os/IBinder;)Landroid/net/wifi/IWifiManager;",
        "m android/app/job/IJobScheduler$Stub asInterface (Landroid/os/IBinder;)Landroid/app/job/IJobScheduler;",
        "M android/net/IConnectivityManager getActiveNetwork ()Landroid/net/Network;",
        "M android/net/IConnectivityManager getNetworkCapabilities (Landroid/net/Network;Ljava/lang/String;Ljava/lang/String;)Landroid/net/NetworkCapabilities;",
        "M android/net/IConnectivityManager getNetworkInfo (I)Landroid/net/NetworkInfo;",
        "M android/net/IConnectivityManager getNetworkForType (I)Landroid/net/Network;",
        "M android/net/IConnectivityManager requestNetwork (ILandroid/net/NetworkCapabilities;ILandroid/os/Messenger;ILandroid/os/IBinder;IILjava/lang/String;Ljava/lang/String;I)Landroid/net/NetworkRequest;"
            + "|M android/net/IConnectivityManager requestNetwork (ILandroid/net/NetworkCapabilities;ILandroid/os/Messenger;ILandroid/os/IBinder;IILjava/lang/String;Ljava/lang/String;)Landroid/net/NetworkRequest;",
        "F android/net/NetworkCapabilities mTransportTypes J",
        "F android/net/NetworkCapabilities mNetworkCapabilities J",
        "F android/net/NetworkCapabilities mNetworkSpecifier Landroid/net/NetworkSpecifier;",
        "F android/net/NetworkCapabilities mTransportInfo Landroid/net/TransportInfo;",
        "F android/net/NetworkInfo mNetworkType I",
        "F android/net/NetworkInfo mTypeName Ljava/lang/String;",
        "F android/net/NetworkInfo mSubtype I",
        "F android/net/NetworkInfo mSubtypeName Ljava/lang/String;",
        "F android/net/NetworkInfo mExtraInfo Ljava/lang/String;",
        "F android/net/NetworkInfo mIsRoaming Z",
        "F android/net/NetworkRequest networkCapabilities Landroid/net/NetworkCapabilities;",
        "F android/app/job/JobInfo networkRequest Landroid/net/NetworkRequest;",
        "F android/net/wifi/WifiInfo mSupplicantState Landroid/net/wifi/SupplicantState;",
    };

    private static final long CELL = 1L, WIFI = 1L << 1, ETHERNET = 1L << 3, VPN = 1L << 4;
    private static final long P2P = 1L << 6, NOT_METERED = 1L << 11, INTERNET = 1L << 12;
    private static final int TYPE_MOBILE = 0, TYPE_WIFI = 1, WIFI_STATE_ENABLED = 3;
    private static final int LISTEN_FOR_BEST = 6;   // NetworkRequest.Type, the order is part of the service call
    private static final String CAPS_KEY = "NetworkCapabilities";

    private static Field sCache, fTransports, fCaps, fSpecifier, fTransportInfo;
    private static Field fType, fTypeName, fSubtype, fSubtypeName, fExtra, fRoaming, fRequestCaps, fJobRequest, fSupplicant;
    private static Method mGetService, mOpPackage, mPackage, mConnectivity, mWifi, mJobs;
    private static Method mActive, mCapsOf, mInfoOf, mNetworkOf, mRequest;

    private WifiView() {}

    /* True only when everything is in place; until the last line the process is unchanged. */
    @SuppressWarnings("unchecked")
    public static boolean install(Object[] m) {
        try {
            if (m == null || m.length != NEED.length) return false;
            for (Object o : m) ((java.lang.reflect.AccessibleObject) o).setAccessible(true);
            int i = 0;
            sCache = (Field) m[i++]; mGetService = (Method) m[i++]; mOpPackage = (Method) m[i++]; mPackage = (Method) m[i++];
            mConnectivity = (Method) m[i++]; mWifi = (Method) m[i++]; mJobs = (Method) m[i++];
            mActive = (Method) m[i++]; mCapsOf = (Method) m[i++]; mInfoOf = (Method) m[i++]; mNetworkOf = (Method) m[i++]; mRequest = (Method) m[i++];
            fTransports = (Field) m[i++]; fCaps = (Field) m[i++]; fSpecifier = (Field) m[i++]; fTransportInfo = (Field) m[i++];
            fType = (Field) m[i++]; fTypeName = (Field) m[i++]; fSubtype = (Field) m[i++]; fSubtypeName = (Field) m[i++];
            fExtra = (Field) m[i++]; fRoaming = (Field) m[i++]; fRequestCaps = (Field) m[i++]; fJobRequest = (Field) m[i++];
            fSupplicant = (Field) m[i++];
            Map<String, IBinder> old = (Map<String, IBinder>) sCache.get(null);
            if (old == null) return false;
            Services services = new Services(old);
            sCache.set(null, services);
            return sCache.get(null) == services;
        } catch (Throwable t) {
            return false;
        }
    }

    /* ServiceManager's cache. size() stays true to the real one: ServiceManager.initServiceCache()
     * refuses a map that is not empty. */
    private static final class Services extends HashMap<String, IBinder> {
        private final ConcurrentHashMap<String, IBinder> wrapped = new ConcurrentHashMap<>();
        private final ThreadLocal<Boolean> asking = new ThreadLocal<>();

        Services(Map<String, IBinder> old) { super(old); }

        @Override public IBinder get(Object key) {
            IBinder raw = super.get(key);
            if (!"connectivity".equals(key) && !"wifi".equals(key) && !"jobscheduler".equals(key)) return raw;
            String name = (String) key;
            IBinder ready = wrapped.get(name);
            if (ready != null) return ready;
            // The question below comes back here through ServiceManager.getService().
            if (asking.get() != null) return raw;
            try {
                if (raw == null) {
                    asking.set(Boolean.TRUE);
                    try { raw = (IBinder) mGetService.invoke(null, name); } finally { asking.remove(); }
                    if (raw == null) return null;
                }
                IBinder w = wrap(name, raw);
                IBinder first = wrapped.putIfAbsent(name, w);
                return first != null ? first : w;
            } catch (Throwable t) {
                return raw;
            }
        }
    }

    private static volatile Object sConnectivity;

    private static IBinder wrap(String name, final IBinder raw) throws Throwable {
        final Object service;
        final Calls calls;
        Method as;
        if ("connectivity".equals(name)) { as = mConnectivity; service = as.invoke(null, raw); calls = new Connectivity(service); sConnectivity = service; }
        else if ("wifi".equals(name)) { as = mWifi; service = as.invoke(null, raw); calls = new Wifi(service); }
        else { as = mJobs; service = as.invoke(null, raw); calls = new Jobs(service); }
        ClassLoader own = WifiView.class.getClassLoader();
        final Object local = Proxy.newProxyInstance(own, new Class<?>[] { as.getReturnType() }, calls);
        return (IBinder) Proxy.newProxyInstance(own, new Class<?>[] { IBinder.class }, new Calls(raw) {
            @Override Object call(Method m, Object[] a) throws Throwable {
                return "queryLocalInterface".equals(m.getName()) ? local : raw(m, a);
            }
        });
    }

    private abstract static class Calls implements InvocationHandler {
        final Object target;
        Calls(Object target) { this.target = target; }

        @Override public final Object invoke(Object proxy, Method m, Object[] a) throws Throwable {
            if (m.getDeclaringClass() == Object.class) {
                if ("equals".equals(m.getName())) return proxy == a[0];
                if ("hashCode".equals(m.getName())) return System.identityHashCode(proxy);
                return target.toString();
            }
            return call(m, a);
        }

        abstract Object call(Method m, Object[] a) throws Throwable;

        /* The real service answers, its own exceptions included. */
        final Object raw(Method m, Object[] a) throws Throwable {
            try { return m.invoke(target, a); } catch (InvocationTargetException e) { throw e.getCause(); }
        }
    }

    /* Is the default network mobile data right now? A VPN carries its underlying transports. */
    private static boolean onMobile() {
        try {
            Object cm = sConnectivity;
            if (cm == null) {
                ((Map<?, ?>) sCache.get(null)).get("connectivity");
                cm = sConnectivity;
                if (cm == null) return false;
            }
            Object net = mActive.invoke(cm);
            Object pkg = mOpPackage.invoke(null);
            if (pkg == null) pkg = mPackage.invoke(null);   // the Application object is not there yet
            if (net == null || pkg == null) return false;
            Object nc = mCapsOf.invoke(cm, net, pkg, null);
            return nc != null && mobile((NetworkCapabilities) nc);
        } catch (Throwable t) {
            return false;
        }
    }

    private static boolean mobile(NetworkCapabilities nc) throws Exception {
        long t = fTransports.getLong(nc);
        return (t & CELL) != 0 && (t & (WIFI | ETHERNET)) == 0 && (fCaps.getLong(nc) & INTERNET) != 0;
    }

    private static WifiInfo wifiInfo() throws Exception {
        WifiInfo w = new WifiInfo.Builder().setNetworkId(1).setRssi(-50)
            .setBssid("02:00:00:00:00:00").build();   // what an app without the location permission sees
        fSupplicant.set(w, SupplicantState.COMPLETED);
        return w;
    }

    /* Answers belong to this process: each one is a fresh copy out of a Parcel. */
    private static void toWifi(NetworkCapabilities nc) throws Exception {
        if (nc == null || !mobile(nc)) return;
        long t = fTransports.getLong(nc);
        if ((t & VPN) == 0) {
            WifiInfo w = wifiInfo();
            fSpecifier.set(nc, null);
            fTransportInfo.set(nc, w);
        }
        fCaps.setLong(nc, fCaps.getLong(nc) | NOT_METERED);
        fTransports.setLong(nc, t & ~CELL | WIFI);
    }

    private static NetworkInfo typed(NetworkInfo n, int type, String name) throws Exception {
        fType.setInt(n, type); fTypeName.set(n, name);
        fSubtype.setInt(n, 0); fSubtypeName.set(n, ""); fExtra.set(n, null); fRoaming.setBoolean(n, false);
        return n;
    }

    @SuppressWarnings("deprecation")
    private static NetworkInfo mobileOff(NetworkInfo n) throws Exception {
        n.setDetailedState(NetworkInfo.DetailedState.DISCONNECTED, null, null);
        return typed(n, TYPE_MOBILE, "MOBILE");
    }

    /* A request for Wi-Fi or for an unmetered network also accepts mobile internet. A request for
     * one given access point, for Wi-Fi Direct or for another transport stays as it is. True when
     * the request did not accept mobile data before. */
    private static boolean widen(NetworkCapabilities need) throws Exception {
        long t = fTransports.getLong(need), c = fCaps.getLong(need);
        if (fSpecifier.get(need) != null || (c & P2P) != 0 || (t != 0 && (t & WIFI) == 0)) return false;
        if (t != 0) { fTransports.setLong(need, t | CELL); c |= INTERNET; }
        fCaps.setLong(need, c & ~NOT_METERED);
        return (t & CELL) == 0 && (t != 0 || (c & NOT_METERED) != 0);
    }

    private static final class Connectivity extends Calls {
        Connectivity(Object target) { super(target); }

        @Override Object call(Method m, Object[] a) throws Throwable {
            String n = m.getName();
            if (n.equals("listenForNetwork")) {
                Object[] b = listenForBest(a);
                // Needs a permission a listener for Wi-Fi alone may do without: then as the app wrote it.
                if (b != null) try { return raw(mRequest, b); } catch (SecurityException e) { return raw(m, a); }
            }
            if (n.equals("requestNetwork") || n.equals("listenForNetwork")
                    || n.equals("pendingRequestForNetwork") || n.equals("pendingListenForNetwork")) return raw(m, request(a, n.equals("requestNetwork")));
            Object r = raw(m, a);
            try {
                if (r instanceof NetworkCapabilities) {
                    if (!n.startsWith("getRedacted") && mobile((NetworkCapabilities) r) && onMobile()) toWifi((NetworkCapabilities) r);
                } else if (r instanceof NetworkCapabilities[]) {
                    if (onMobile()) for (NetworkCapabilities nc : (NetworkCapabilities[]) r) toWifi(nc);
                } else if (n.equals("isActiveNetworkMetered")) {
                    return Boolean.TRUE.equals(r) && onMobile() ? Boolean.FALSE : r;
                } else if (n.equals("getNetworkInfo") || n.equals("getNetworkForType")) {
                    int type = (Integer) a[0];
                    if ((type != TYPE_WIFI && type != TYPE_MOBILE) || !onMobile()) return r;
                    boolean info = n.equals("getNetworkInfo");
                    if (type == TYPE_MOBILE) return info && r != null ? mobileOff((NetworkInfo) r) : null;
                    Object cell = (info ? mInfoOf : mNetworkOf).invoke(target, TYPE_MOBILE);
                    if (cell == null) return r;
                    return info ? typed((NetworkInfo) cell, TYPE_WIFI, "WIFI") : cell;
                } else if (r instanceof NetworkInfo) {
                    if (fType.getInt(r) == TYPE_MOBILE && onMobile()) typed((NetworkInfo) r, TYPE_WIFI, "WIFI");
                } else if (r instanceof NetworkInfo[] && onMobile()) {
                    for (NetworkInfo i : (NetworkInfo[]) r) {
                        if (i == null) continue;
                        int type = fType.getInt(i);
                        if (type == TYPE_MOBILE) typed(i, TYPE_WIFI, "WIFI"); else if (type == TYPE_WIFI) mobileOff(i);
                    }
                }
            } catch (Throwable t) { /* the real answer stays */ }
            return r;
        }

        /* A listener reports every network that fits. Widened to mobile data it would report the SIM
         * beside a real Wi-Fi too, and its loss as the loss of Wi-Fi. So a listener for Wi-Fi or for
         * an unmetered network follows the best one of them instead: the SIM now, the real Wi-Fi
         * when it comes. The app's other conditions stay (a VPN is no Wi-Fi). Null = the call goes
         * on as it is. */
        private Object[] listenForBest(Object[] a) {
            try {
                int n = mRequest.getParameterTypes().length;
                if (a.length + 4 != n || !(a[0] instanceof NetworkCapabilities) || !(a[1] instanceof Messenger)) return null;
                NetworkCapabilities need = new NetworkCapabilities((NetworkCapabilities) a[0]);
                if (!widen(need)) return null;
                Object[] b = new Object[n];
                b[0] = -1; b[1] = need; b[2] = LISTEN_FOR_BEST; b[3] = new Messenger(new Events((Messenger) a[1], true)); b[4] = 0;
                b[5] = a[2]; b[6] = -1;
                System.arraycopy(a, 3, b, 7, a.length - 3);
                return b;
            } catch (Throwable t) {
                return null;
            }
        }

        private Object[] request(Object[] a, boolean best) {
            if (a == null) return a;
            try {
                Object[] b = a.clone();
                boolean mobileOnly = false;
                for (int i = 0; i < b.length; i++) {
                    if (!(b[i] instanceof NetworkCapabilities)) continue;
                    NetworkCapabilities need = new NetworkCapabilities((NetworkCapabilities) b[i]);
                    // An app that asks for the SIM by name gets the SIM, described as it is.
                    mobileOnly = fTransports.getLong(need) == CELL;
                    widen(need); b[i] = need;
                }
                for (int i = 0; i < b.length; i++)
                    if (b[i] instanceof Messenger && !mobileOnly) b[i] = new Messenger(new Events((Messenger) b[i], best));
                return b;
            } catch (Throwable t) {
                return a;
            }
        }
    }

    /* NetworkCallback events: rewritten on the thread that delivers them and passed straight on,
     * so their order is kept and no thread is added. */
    private static final class Events extends Handler {
        private final Messenger to;
        /* Only the best network is reported: mobile data there means there is no Wi-Fi. */
        private final boolean best;
        Events(Messenger to, boolean best) { super(Looper.getMainLooper()); this.to = to; this.best = best; }

        @Override public boolean sendMessageAtTime(Message msg, long when) {
            try {
                Bundle b = msg.getData();
                NetworkCapabilities nc = b.getParcelable(CAPS_KEY);
                if (nc != null && mobile(nc) && (best || onMobile())) { toWifi(nc); b.putParcelable(CAPS_KEY, nc); }
            } catch (Throwable t) { /* the real event goes on */ }
            try { to.send(msg); return true; } catch (Throwable t) { return false; }
        }
    }

    private static final class Wifi extends Calls {
        Wifi(Object target) { super(target); }

        @Override Object call(Method m, Object[] a) throws Throwable {
            Object r = raw(m, a);
            try {
                if (m.getName().equals("getWifiEnabledState")) return onMobile() ? (Object) WIFI_STATE_ENABLED : r;
                if (m.getName().equals("getConnectionInfo")) return onMobile() ? wifiInfo() : r;
            } catch (Throwable t) { /* the real answer stays */ }
            return r;
        }
    }

    /* "Only on Wi-Fi" background work (WorkManager included) is held back by the system, not by the
     * app, so the condition is relaxed in the job itself. */
    private static final class Jobs extends Calls {
        Jobs(Object target) { super(target); }

        @Override Object call(Method m, Object[] a) throws Throwable {
            String n = m.getName();
            if (a != null && (n.equals("schedule") || n.equals("enqueue"))) {
                for (Object job : a) {
                    if (job == null || job.getClass() != fJobRequest.getDeclaringClass()) continue;
                    try {
                        NetworkRequest q = (NetworkRequest) fJobRequest.get(job);
                        if (q != null) widen((NetworkCapabilities) fRequestCaps.get(q));
                    } catch (Throwable t) { /* the job goes as the app wrote it */ }
                }
            }
            return raw(m, a);
        }
    }
}
