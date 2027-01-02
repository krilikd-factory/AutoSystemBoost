package asb;

import android.app.ActivityThread;
import android.app.job.*;
import android.net.*;
import android.net.wifi.*;
import android.os.*;
import java.lang.reflect.Field;
import java.lang.reflect.Proxy;
import java.util.*;

/* Drives the real WifiView over simulated system services. The members are resolved by the real
 * native code (argument: the library built from asb_wifi_view.cpp). The tests use only names that
 * exist in Android 15-17, so the same file also runs against the framework classes themselves. */
public final class Sim {
    static native boolean start(Class<?> helper);

    static final int CELL = 0, WIFI = 1, ETH = 3, VPN = 4, NOT_METERED = 11, INTERNET = 12, MMS = 0;
    static NetworkCapabilities active; static boolean metered = true, mobileUp = true, wifiUp; static int wifiState = 1;
    static Object[] lastRequest; static String lastCall; static int fails;
    static JobInfo lastJob; static NetworkCapabilities second;

    static boolean denyRequest;
    static boolean best(Messenger app) { NetworkCapabilities n = lastCall.equals("requestNetwork") ? (NetworkCapabilities) lastRequest[1] : null; return n != null && lastRequest[0].equals(-1) && !n.hasCapability(NOT_METERED) && n.hasCapability(INTERNET) && lastRequest[2].equals(NetworkRequest.Type.LISTEN_FOR_BEST.ordinal()) && lastRequest[3] != app && lastRequest[6].equals(-1); }

    static void ok(boolean c, String what) { if (!c) { fails++; System.out.println("FAIL " + what); } }

    static Field f(Class<?> c, String n) throws Exception { Field x = c.getDeclaredField(n); x.setAccessible(true); return x; }
    static NetworkCapabilities caps(int[] transports, int... caps) throws Exception {
        NetworkCapabilities n = new NetworkCapabilities(); long t = 0, c = 0;
        for (int i : transports) t |= 1L << i; for (int i : caps) c |= 1L << i;
        f(NetworkCapabilities.class, "mTransportTypes").setLong(n, t); f(NetworkCapabilities.class, "mNetworkCapabilities").setLong(n, c); return n;
    }
    static int[] t(int... x) { return x; }
    static NetworkInfo info(int type, boolean up) {
        NetworkInfo n = new NetworkInfo(type, type == 0 ? 13 : 0, type == 0 ? "MOBILE" : "WIFI", type == 0 ? "LTE" : "");
        n.setDetailedState(up ? NetworkInfo.DetailedState.CONNECTED : NetworkInfo.DetailedState.DISCONNECTED, null, type == 0 && up ? "apn" : null); return n;
    }

    interface H { Object h(String n, Object[] a) throws Throwable; }
    static Object fake(Class<?> c, H h) {
        return Proxy.newProxyInstance(Sim.class.getClassLoader(), new Class<?>[] { c }, (p, m, a) -> {
            if (m.getDeclaringClass() == Object.class) return m.getName().equals("equals") ? (Object) (p == a[0]) : m.getName().equals("hashCode") ? (Object) 7 : "fake " + c.getName();
            return h.h(m.getName(), a); });
    }
    static IBinder binder(Object local) { return (IBinder) fake(IBinder.class, (n, a) -> n.equals("queryLocalInterface") ? local : n.equals("pingBinder") ? (Object) true : n.equals("getInterfaceDescriptor") ? "d" : null); }

    static IBinder rawConn, rawWifi, rawJobs, other;

    static void services() {
        rawConn = binder(fake(IConnectivityManager.class, (n, a) -> {
            switch (n) {
                case "getActiveNetwork": return active == null ? null : new Network(100);
                case "getActiveNetworkInfo": return active == null ? null : info(wifiUp ? 1 : 0, true);
                case "getNetworkInfo": return info((Integer) a[0], (Integer) a[0] == 0 ? mobileUp && active != null : wifiUp);
                case "getAllNetworkInfo": return new NetworkInfo[] { info(0, mobileUp), info(1, wifiUp), null };
                case "getNetworkForType": return (Integer) a[0] == 0 && mobileUp ? new Network(100) : null;
                case "getNetworkCapabilities":
                    if (!"org.example.one".equals(a[1])) throw new SecurityException("package");
                    if (a[0] != null && a[0].equals(new Network(200))) return new NetworkCapabilities(second);
                    return active == null ? null : new NetworkCapabilities(active);
                case "isActiveNetworkMetered": return metered;
                case "requestNetwork": if (denyRequest) throw new SecurityException("ACCESS_NETWORK_STATE");
                case "listenForNetwork": lastRequest = a; lastCall = n; return null;
                case "reportInetCondition": throw new RemoteException("real failure");
            }
            return null; }));
        rawWifi = binder(fake(IWifiManager.class, (n, a) -> n.equals("getWifiEnabledState") ? (Object) wifiState : n.equals("getConnectionInfo") ? new WifiInfo.Builder().build() : n.equals("setWifiEnabled") ? (Object) false : null));
        rawJobs = binder(fake(IJobScheduler.class, (n, a) -> { if (n.equals("schedule")) lastJob = (JobInfo) a[1]; return 1; }));
        other = binder(null);
    }

    static JobInfo job(NetworkCapabilities n) throws Exception {
        NetworkRequest q = Request.of(n); return Request.job(q);
    }

    public static void main(String[] args) throws Exception {
        System.load(args[0]);
        services();
        ServiceManager.REAL.put("wifi", rawWifi); ServiceManager.REAL.put("connectivity", rawConn); ServiceManager.REAL.put("jobscheduler", rawJobs); ServiceManager.REAL.put("window", other);
        if (args.length > 1 && args[1].equals("broken")) {
            // One member missing: nothing is changed.
            ok(!start(Broken.class), "a missing member must refuse");
            ok(!WifiView.install(new Object[3]), "a short list must refuse");
            ok(f(ServiceManager.class, "sCache").get(null).getClass() == HashMap.class, "the process must stay unchanged");
            System.exit(fails == 0 ? 0 : 1);
        }
        ok(start(WifiView.class), "install");
        // The framework fills its cache later and refuses a map that is not empty.
        Map<String, IBinder> common = new HashMap<>(); common.put("connectivity", rawConn); common.put("jobscheduler", rawJobs); common.put("window", other);
        ServiceManager.initServiceCache(common);
        ok(ServiceManager.getService("window") == other, "other services stay themselves");
        ok(ServiceManager.getService("absent") == null, "unknown service");
        ServiceManager.asked = 0;
        IBinder wb = ServiceManager.getService("wifi");
        ok(wb != rawWifi && wb == ServiceManager.getService("wifi") && ServiceManager.asked == 1, "one wrapped Wi-Fi binder, asked once");
        ok(wb.pingBinder() && wb.equals(wb) && !wb.equals(rawWifi) && wb.hashCode() == wb.hashCode(), "binder basics");
        IConnectivityManager cm = IConnectivityManager.Stub.asInterface(ServiceManager.getService("connectivity"));
        IWifiManager wm = IWifiManager.Stub.asInterface(wb);
        IJobScheduler js = IJobScheduler.Stub.asInterface(ServiceManager.getService("jobscheduler"));

        // Mobile data.
        active = caps(t(CELL), INTERNET, 16);
        NetworkCapabilities n = cm.getNetworkCapabilities(new Network(100), "org.example.one", null);
        ok(n.hasTransport(WIFI) && !n.hasTransport(CELL) && n.hasCapability(NOT_METERED) && n.hasCapability(16), "capabilities");
        ok(n.getTransportInfo() instanceof WifiInfo && ((WifiInfo) n.getTransportInfo()).getNetworkId() == 1, "transport info");
        ok(!cm.isActiveNetworkMetered(), "metered");
        NetworkInfo i = cm.getActiveNetworkInfo();
        ok(i.getType() == 1 && i.isConnected() && i.getTypeName().equals("WIFI") && i.getSubtype() == 0 && i.getExtraInfo() == null, "active info");
        ok(cm.getNetworkInfo(1).isConnected() && cm.getNetworkInfo(1).getType() == 1, "Wi-Fi info");
        ok(!cm.getNetworkInfo(0).isConnected() && cm.getNetworkInfo(0).getType() == 0, "mobile info");
        ok(cm.getNetworkInfo(9).getType() == 9, "other types untouched");
        NetworkInfo[] all = cm.getAllNetworkInfo();
        ok(all[0].getType() == 1 && all[0].isConnected() && all[1].getType() == 0 && !all[1].isConnected() && all[2] == null, "all info");
        ok(cm.getNetworkForType(1) != null && cm.getNetworkForType(0) == null, "network for type");
        ok(wm.getWifiEnabledState() == 3, "Wi-Fi enabled");
        WifiInfo w = wm.getConnectionInfo("org.example.one", null);
        ok(w.getNetworkId() == 1 && w.getSupplicantState() == SupplicantState.COMPLETED && w.getRssi() == -50 && "02:00:00:00:00:00".equals(w.getBSSID()), "connection info");
        ok(!wm.setWifiEnabled("org.example.one", true), "other Wi-Fi calls reach the service");
        try { cm.reportInetCondition(1, 1); ok(false, "no exception"); } catch (RemoteException e) { ok("real failure".equals(e.getMessage()), "the service's own exception"); }

        // Requests and their events.
        List<Message> got = new ArrayList<>();
        Messenger app = new Messenger(new Handler(Looper.getMainLooper()) { @Override public void handleMessage(Message m) { got.add(m); } });
        NetworkCapabilities need = caps(t(WIFI), 13, 14);
        cm.requestNetwork(-1, need, 1, app, 0, null, -1, 0, "org.example.one", null, 0);
        NetworkCapabilities sent = (NetworkCapabilities) lastRequest[1];
        ok(sent.hasTransport(WIFI) && sent.hasTransport(CELL) && sent.hasCapability(INTERNET) && sent.hasCapability(13) && !need.hasTransport(CELL), "Wi-Fi request widened on a copy");
        ok(lastRequest[3] != app, "events go through the helper");
        Message m = new Message(); m.what = 5; m.getData().putParcelable("NetworkCapabilities", new NetworkCapabilities(active));
        ((Messenger) lastRequest[3]).send(m);
        ok(got.size() == 1 && got.get(0) == m && m.what == 5 && ((NetworkCapabilities) m.getData().getParcelable("NetworkCapabilities")).hasTransport(WIFI), "event rewritten");
        Message lost = new Message(); lost.what = 4; ((Messenger) lastRequest[3]).send(lost); ok(got.size() == 2 && got.get(1) == lost, "event without capabilities, in order");
        cm.listenForNetwork(caps(t(), NOT_METERED, INTERNET), app, null, 0, "org.example.one", null, 0);
        ok(best(app), "an unmetered listener follows the best network");
        cm.listenForNetwork(caps(t(WIFI), 13, 14, 15), app, null, 1, "org.example.one", "tag", 0);
        ok(best(app) && ((NetworkCapabilities) lastRequest[1]).hasTransport(WIFI) && ((NetworkCapabilities) lastRequest[1]).hasTransport(CELL) && ((NetworkCapabilities) lastRequest[1]).hasCapability(15) && lastRequest[7].equals(1) && "org.example.one".equals(lastRequest[8]) && "tag".equals(lastRequest[9]), "a Wi-Fi listener too");
        m = new Message(); m.getData().putParcelable("NetworkCapabilities", new NetworkCapabilities(active)); ((Messenger) lastRequest[3]).send(m);
        ok(((NetworkCapabilities) m.getData().getParcelable("NetworkCapabilities")).hasTransport(WIFI), "its event");
        cm.listenForNetwork(caps(t(WIFI, CELL), INTERNET), app, null, 0, "org.example.one", null, 0);
        ok(lastCall.equals("listenForNetwork") && lastRequest[1] != app, "a listener for both stays a listener");
        denyRequest = true; cm.listenForNetwork(caps(t(WIFI), 13), app, null, 0, "org.example.one", null, 0); denyRequest = false;
        ok(lastCall.equals("listenForNetwork") && lastRequest[1] == app && !((NetworkCapabilities) lastRequest[0]).hasTransport(CELL), "without the permission as the app wrote it");
        cm.listenForNetwork(caps(t(WIFI, CELL), INTERNET), app, null, 0, "org.example.one", null, 0);
        Messenger both = (Messenger) lastRequest[1];
        cm.listenForNetwork(caps(t(CELL), INTERNET), app, null, 0, "org.example.one", null, 0);
        ok(lastRequest[1] == app && ((NetworkCapabilities) lastRequest[0]).hasTransport(CELL) && !((NetworkCapabilities) lastRequest[0]).hasTransport(WIFI), "the SIM asked by name stays the SIM");
        cm.listenForNetwork(caps(t(WIFI), 6), app, null, 0, "org.example.one", null, 0);
        ok(!((NetworkCapabilities) lastRequest[0]).hasTransport(CELL), "Wi-Fi Direct untouched");
        cm.listenForNetwork(caps(t(2), NOT_METERED), app, null, 0, "org.example.one", null, 0);
        ok(((NetworkCapabilities) lastRequest[0]).hasCapability(NOT_METERED) && !((NetworkCapabilities) lastRequest[0]).hasTransport(CELL), "Bluetooth request untouched");
        NetworkCapabilities ap = caps(t(WIFI)); f(NetworkCapabilities.class, "mNetworkSpecifier").set(ap, Request.specifier());
        cm.listenForNetwork(ap, app, null, 0, "org.example.one", null, 0);
        ok(!((NetworkCapabilities) lastRequest[0]).hasTransport(CELL), "a chosen access point stays Wi-Fi");
        cm.requestNetwork(-1, null, 2, app, 0, null, -1, 0, "org.example.one", null, 0);
        ok(lastRequest[1] == null && lastRequest[3] != app, "default network callback");

        // Real Wi-Fi while the SIM is still up: the SIM is the SIM everywhere.
        NetworkCapabilities sim = active; active = caps(t(WIFI), INTERNET);
        m = new Message(); m.getData().putParcelable("NetworkCapabilities", new NetworkCapabilities(sim)); both.send(m);
        ok(((NetworkCapabilities) m.getData().getParcelable("NetworkCapabilities")).hasTransport(CELL), "SIM event beside a real Wi-Fi");
        second = sim;
        ok(cm.getNetworkCapabilities(new Network(200), "org.example.one", null).hasTransport(CELL), "SIM capabilities beside a real Wi-Fi");
        active = sim;

        // Jobs.
        js.schedule(null, job(caps(t(), NOT_METERED, INTERNET)));
        ok(!Request.caps(lastJob).hasCapability(NOT_METERED) && Request.caps(lastJob).hasCapability(INTERNET), "unmetered job");
        js.schedule(null, Request.job(null)); ok(lastJob != null, "job without a network");

        // VPN over mobile, an MMS-only network, a mobile network without an active package.
        active = caps(t(CELL, VPN), INTERNET);
        n = cm.getNetworkCapabilities(new Network(100), "org.example.one", null);
        ok(n.hasTransport(VPN) && n.hasTransport(WIFI) && !n.hasTransport(CELL) && n.getTransportInfo() == null, "VPN over mobile");
        active = caps(t(CELL), MMS);
        n = cm.getNetworkCapabilities(new Network(100), "org.example.one", null); ok(n.hasTransport(CELL) && !n.hasTransport(WIFI), "MMS network untouched");
        ok(wm.getWifiEnabledState() == 1, "no mobile internet, no Wi-Fi");
        active = caps(t(CELL), INTERNET); ActivityThread.pkg = null; ok(wm.getWifiEnabledState() == 1 && cm.isActiveNetworkMetered(), "no package: real answers"); ActivityThread.bound = "org.example.one"; ok(wm.getWifiEnabledState() == 3, "before the Application object"); ActivityThread.pkg = "org.example.one";

        // Real Wi-Fi, real Ethernet, no network: everything as the phone says.
        active = caps(t(WIFI), INTERNET); wifiUp = true; wifiState = 3;
        ok(cm.isActiveNetworkMetered(), "a metered real Wi-Fi stays metered");
        ok(cm.getActiveNetworkInfo().getType() == 1 && cm.getNetworkInfo(0).isConnected(), "real Wi-Fi info"); ok(wm.getConnectionInfo("org.example.one", null).getNetworkId() == -1, "real connection info");
        active = caps(t(ETH), INTERNET); ok(cm.getNetworkCapabilities(new Network(100), "org.example.one", null).hasTransport(ETH), "Ethernet"); wifiUp = false;
        active = null; wifiState = 1; ok(cm.getActiveNetworkInfo() == null && wm.getWifiEnabledState() == 1 && !cm.getNetworkInfo(1).isConnected() && cm.getNetworkCapabilities(null, "org.example.one", null) == null, "offline");
        if (fails == 0) System.out.println("PASS " + "sim"); System.exit(fails == 0 ? 0 : 1);
    }

    public static final class Broken { public static final String[] NEED = { "f android/os/ServiceManager sCache Ljava/util/Map;", "M android/os/ServiceManager noSuchMethod ()V" }; public static boolean install(Object[] m) { throw new IllegalStateException("must not be called"); } }
}
