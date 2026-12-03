# Writes android.* stubs for running the real BtCodec.java in a plain JVM ($1 = source dir).
J="$1"; mkdir -p "$J/android/bluetooth" "$J/android/content" "$J/android/os"
printf 'package android.bluetooth; public final class BluetoothAdapter { public static BluetoothAdapter getDefaultAdapter() { return null; } public boolean getProfileProxy(android.content.Context c, BluetoothProfile.ServiceListener l, int p) { return false; } }\n' > "$J/android/bluetooth/BluetoothAdapter.java"
printf 'package android.bluetooth; public final class BluetoothDevice implements android.os.Parcelable {}\n' > "$J/android/bluetooth/BluetoothDevice.java"
printf 'package android.bluetooth; public interface BluetoothProfile { int A2DP = 2; interface ServiceListener { void onServiceConnected(int p, BluetoothProfile x); void onServiceDisconnected(int p); } }\n' > "$J/android/bluetooth/BluetoothProfile.java"
printf 'package android.content; public abstract class BroadcastReceiver { public abstract void onReceive(Context c, Intent i); }\n' > "$J/android/content/BroadcastReceiver.java"
printf 'package android.content; public abstract class Context { public abstract Intent registerReceiver(BroadcastReceiver r, IntentFilter f, String p, android.os.Handler h); public void sendBroadcast(Intent i, String receiverPermission) { throw new UnsupportedOperationException("stub"); } }\n' > "$J/android/content/Context.java"
printf 'package android.content; public class Intent { private final String a; public final java.util.Map<String, Object> extras = new java.util.LinkedHashMap<String, Object>(); public int flags; public Intent() { a = null; } public Intent(String a) { this.a = a; } public String getAction() { return a; } public Intent putExtra(String k, android.os.Parcelable v) { extras.put(k, v); return this; } public Intent addFlags(int f) { flags |= f; return this; } }\n' > "$J/android/content/Intent.java"
printf 'package android.content; public class IntentFilter { public void addAction(String a) {} }\n' > "$J/android/content/IntentFilter.java"
cat > "$J/android/os/Handler.java" <<'X'
package android.os;
public class Handler {
    public static java.util.List<Long> delays = new java.util.ArrayList<Long>();
    static final class T { long at; Runnable r; }
    static final java.util.List<T> q = new java.util.ArrayList<T>();
    public static int pending() { return q.size(); }
    public Handler(Looper l) {}
    public final boolean postDelayed(Runnable r, long d) { delays.add(d); T t = new T(); t.at = SystemClock.now + d; t.r = r; q.add(t); return true; }
    public final void removeCallbacks(Runnable r) { java.util.Iterator<T> i = q.iterator(); while (i.hasNext()) if (i.next().r == r) i.remove(); }
    public final void removeCallbacksAndMessages(Object o) { if (o == null) q.clear(); }
    /* Runs every task due up to the given uptime, in time order, moving the clock. */
    public static void runUntil(long until) {
        while (true) {
            T best = null;
            for (T t : q) if (t.at <= until && (best == null || t.at < best.at)) best = t;
            if (best == null) break;
            q.remove(best);
            if (best.at > SystemClock.now) SystemClock.now = best.at;
            best.r.run();
        }
        if (until > SystemClock.now) SystemClock.now = until;
    }
}
X
printf 'package android.os; public interface Parcelable {}\n' > "$J/android/os/Parcelable.java"
printf 'package android.os; public final class Looper { public static void prepareMainLooper() {} public static Looper getMainLooper() { return null; } public static void loop() {} }\n' > "$J/android/os/Looper.java"
printf 'package android.os; public final class SystemClock { public static long now = 0; public static long uptimeMillis() { return now; } }\n' > "$J/android/os/SystemClock.java"
# The as-shell mode (log sender): the uid calls, recorded; "refuse" models a setuid that did not take.
mkdir -p "$J/android/system"
printf 'package android.system; public final class Os { public static int uid = 0, gid = 0; public static boolean refuse = false; public static String order = ""; public static void setgid(int g) { order += "g"; if (!refuse) gid = g; } public static void setuid(int u) { order += "u"; if (!refuse) uid = u; } public static int getuid() { return uid; } }\n' > "$J/android/system/Os.java"
mkdir -p "$J/android/media"
# V66 test31: the AudioManager callbacks the watcher registers (public API signatures). The sim
# drives them through BtCodec.audioDevices / playbackChanged, as the framework would.
printf 'package android.media; public class AudioDeviceInfo { public int type = 8; public int getType() { return type; } }\n' > "$J/android/media/AudioDeviceInfo.java"
printf 'package android.media; public abstract class AudioDeviceCallback { public void onAudioDevicesAdded(AudioDeviceInfo[] d) {} public void onAudioDevicesRemoved(AudioDeviceInfo[] d) {} }\n' > "$J/android/media/AudioDeviceCallback.java"
printf 'package android.media; public final class AudioPlaybackConfiguration { public int state = 2, uid = 10001; public int getPlayerState() { return state; } public int getClientUid() { return uid; } }\n' > "$J/android/media/AudioPlaybackConfiguration.java"
printf 'package android.media; public class AudioManager { public abstract static class AudioPlaybackCallback { public void onPlaybackConfigChanged(java.util.List<AudioPlaybackConfiguration> c) {} } public void registerAudioDeviceCallback(AudioDeviceCallback c, android.os.Handler h) {} public void registerAudioPlaybackCallback(AudioPlaybackCallback c, android.os.Handler h) {} public java.util.List<AudioPlaybackConfiguration> getActivePlaybackConfigurations() { return new java.util.ArrayList<AudioPlaybackConfiguration>(); } }\n' > "$J/android/media/AudioManager.java"
