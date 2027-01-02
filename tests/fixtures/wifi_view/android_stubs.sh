#!/bin/sh
# android_stubs.sh DIR - writes the few framework classes WifiView touches, with the member names
# and types of Android 15-17, so the real helper and the real native resolver run on a desktop JVM.
set -eu
D="$1"
w() { mkdir -p "$D/$(dirname "$1")"; { printf 'package %s;\n' "$(dirname "$1" | tr / .)"; cat; } > "$D/$1.java"; }
w android/os/IInterface <<'X'
public interface IInterface { IBinder asBinder(); }
X
w android/os/IBinder <<'X'
public interface IBinder { String getInterfaceDescriptor(); IInterface queryLocalInterface(String d); boolean pingBinder(); }
X
w android/os/RemoteException <<'X'
public class RemoteException extends Exception { public RemoteException(String s) { super(s); } }
X
w android/os/Looper <<'X'
public final class Looper { private static final Looper MAIN = new Looper(); public static Looper getMainLooper() { return MAIN; } }
X
w android/os/Bundle <<'X'
public class Bundle { private final java.util.HashMap<String, Object> m = new java.util.HashMap<>();
  @SuppressWarnings("unchecked") public <T extends Parcelable> T getParcelable(String k) { return (T) m.get(k); }
  public void putParcelable(String k, Parcelable v) { m.put(k, v); } }
X
w android/os/Parcelable <<'X'
public interface Parcelable {}
X
w android/os/Message <<'X'
public final class Message { public int what; private Bundle data; public Bundle getData() { if (data == null) data = new Bundle(); return data; } public void setData(Bundle b) { data = b; } }
X
w android/os/Handler <<'X'
public class Handler { public Handler(Looper l) { l.getClass(); }
  public final boolean sendMessage(Message m) { return sendMessageAtTime(m, 1); }
  public boolean sendMessageAtTime(Message m, long t) { handleMessage(m); return true; }
  public void handleMessage(Message m) {} }
X
w android/os/Messenger <<'X'
public final class Messenger { private final Handler h; public Messenger(Handler h) { this.h = h; } public void send(Message m) throws RemoteException { h.sendMessage(m); } }
X
w android/os/ServiceManager <<'X'
import java.util.Map;
public final class ServiceManager { private static Map<String, IBinder> sCache = new java.util.HashMap<>();
  public static final Map<String, IBinder> REAL = new java.util.HashMap<>(); public static int asked;
  public static IBinder getService(String n) { IBinder b = sCache.get(n); if (b != null) return b; asked++; return REAL.get(n); }
  public static void initServiceCache(Map<String, IBinder> c) { if (sCache.size() != 0) throw new IllegalStateException("setServiceCache may only be called once"); sCache.putAll(c); } }
X
w android/app/ActivityThread <<'X'
public final class ActivityThread { public static String pkg = "org.example.one"; public static String bound; public static String currentOpPackageName() { return pkg; } public static String currentPackageName() { return bound; } }
X
w android/net/Network <<'X'
public class Network { public final int netId; public Network(int n) { netId = n; } public boolean equals(Object o) { return o instanceof Network && ((Network) o).netId == netId; } public int hashCode() { return netId; } }
X
w android/net/NetworkSpecifier <<'X'
public abstract class NetworkSpecifier {}
X
w android/net/TransportInfo <<'X'
public interface TransportInfo {}
X
w android/net/NetworkCapabilities <<'X'
public final class NetworkCapabilities implements android.os.Parcelable { private long mNetworkCapabilities, mTransportTypes; private NetworkSpecifier mNetworkSpecifier; private TransportInfo mTransportInfo;
  public NetworkCapabilities() {} public NetworkCapabilities(NetworkCapabilities n) { mNetworkCapabilities = n.mNetworkCapabilities; mTransportTypes = n.mTransportTypes; mNetworkSpecifier = n.mNetworkSpecifier; mTransportInfo = n.mTransportInfo; }
  public boolean hasTransport(int t) { return (mTransportTypes >> t & 1) != 0; } public boolean hasCapability(int c) { return (mNetworkCapabilities >> c & 1) != 0; }
  public NetworkSpecifier getNetworkSpecifier() { return mNetworkSpecifier; } public TransportInfo getTransportInfo() { return mTransportInfo; } }
X
w android/net/NetworkInfo <<'X'
public class NetworkInfo { public enum DetailedState { CONNECTED, DISCONNECTED } private int mNetworkType, mSubtype; private String mTypeName, mSubtypeName, mExtraInfo; private boolean mIsRoaming; private DetailedState s = DetailedState.DISCONNECTED;
  public NetworkInfo(int t, int st, String n, String sn) { mNetworkType = t; mSubtype = st; mTypeName = n; mSubtypeName = sn; }
  public void setDetailedState(DetailedState d, String r, String e) { s = d; mExtraInfo = e; }
  public boolean isConnected() { return s == DetailedState.CONNECTED; } public int getType() { return mNetworkType; } public int getSubtype() { return mSubtype; } public String getTypeName() { return mTypeName; } public String getExtraInfo() { return mExtraInfo; } public boolean isRoaming() { return mIsRoaming; } }
X
w android/net/NetworkRequest <<'X'
public class NetworkRequest { public enum Type { NONE, LISTEN, TRACK_DEFAULT, REQUEST, BACKGROUND_REQUEST, TRACK_SYSTEM_DEFAULT, LISTEN_FOR_BEST } public final NetworkCapabilities networkCapabilities; public NetworkRequest(NetworkCapabilities n) { networkCapabilities = n; } }
X
w android/net/IConnectivityManager <<'X'
import android.os.*;
public interface IConnectivityManager extends IInterface { Network getActiveNetwork() throws RemoteException; NetworkInfo getActiveNetworkInfo() throws RemoteException; NetworkInfo getNetworkInfo(int t) throws RemoteException; NetworkInfo[] getAllNetworkInfo() throws RemoteException;
  Network getNetworkForType(int t) throws RemoteException; NetworkCapabilities getNetworkCapabilities(Network n, String p, String a) throws RemoteException; boolean isActiveNetworkMetered() throws RemoteException;
  NetworkRequest requestNetwork(int uid, NetworkCapabilities need, int type, Messenger m, int timeout, IBinder b, int legacy, int flags, String p, String a, int methods) throws RemoteException;
  NetworkRequest listenForNetwork(NetworkCapabilities need, Messenger m, IBinder b, int flags, String p, String a, int methods) throws RemoteException;
  void reportInetCondition(int t, int p) throws RemoteException;
  abstract class Stub { public static IConnectivityManager asInterface(IBinder b) { IInterface i = b.queryLocalInterface("android.net.IConnectivityManager"); return i instanceof IConnectivityManager ? (IConnectivityManager) i : null; } } }
X
w android/net/wifi/SupplicantState <<'X'
public enum SupplicantState { DISCONNECTED, COMPLETED, UNINITIALIZED }
X
w android/net/wifi/WifiInfo <<'X'
public class WifiInfo implements android.net.TransportInfo { private SupplicantState mSupplicantState = SupplicantState.UNINITIALIZED; private int id = -1, rssi = -127; private String bssid;
  public String getBSSID() { return bssid; }
  public int getNetworkId() { return id; } public int getRssi() { return rssi; } public SupplicantState getSupplicantState() { return mSupplicantState; }
  public static final class Builder { private final WifiInfo w = new WifiInfo(); public Builder setNetworkId(int i) { w.id = i; return this; } public Builder setRssi(int r) { w.rssi = r; return this; } public Builder setBssid(String b) { w.bssid = b; return this; } public WifiInfo build() { return w; } } }
X
w android/net/wifi/IWifiManager <<'X'
import android.os.*;
public interface IWifiManager extends IInterface { int getWifiEnabledState() throws RemoteException; WifiInfo getConnectionInfo(String p, String a) throws RemoteException; boolean setWifiEnabled(String p, boolean on) throws RemoteException;
  abstract class Stub { public static IWifiManager asInterface(IBinder b) { IInterface i = b.queryLocalInterface("android.net.wifi.IWifiManager"); return i instanceof IWifiManager ? (IWifiManager) i : null; } } }
X
w android/app/job/JobInfo <<'X'
public class JobInfo { private final android.net.NetworkRequest networkRequest; public JobInfo(android.net.NetworkRequest r) { networkRequest = r; } public android.net.NetworkRequest getRequiredNetwork() { return networkRequest; } }
X
w android/app/job/IJobScheduler <<'X'
import android.os.*;
public interface IJobScheduler extends IInterface { int schedule(String ns, JobInfo j) throws RemoteException;
  abstract class Stub { public static IJobScheduler asInterface(IBinder b) { IInterface i = b.queryLocalInterface("android.app.job.IJobScheduler"); return i instanceof IJobScheduler ? (IJobScheduler) i : null; } } }
X
