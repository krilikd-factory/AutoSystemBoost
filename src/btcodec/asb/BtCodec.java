package asb;

import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothProfile;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;

import java.io.FileOutputStream;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.List;

/*
 * LDAC playback quality helper, started by runtime/asb_bt_codec.sh through app_process.
 *
 * Android forgets the Developer options LDAC choice on every reconnect, because the stack only
 * keeps a codec preference for the current link. This helper asks the framework for the same
 * preference the Developer options screen sets (codecSpecific1 1000/1001/1002/1003) and reads the
 * codec status back. It never changes the codec type, bit depth or channel mode. The LDAC quality
 * is set while the active codec is LDAC (found by the framework's own codec name, so an OPlus
 * build that numbers LHDC/LDAC differently is still recognised). V66 test30: the same choice is
 * also applied to LHDC, whose quality lives in the same codecSpecific1 field in its own format -
 * 0x8000 plus a mode index (Savitech's Android convention: 5 Low 400, 6 Mid 500, 7 High 900,
 * 9 ABR kbps). It is written only where the link already reports its quality in that format
 * (0x80xx with an index of at most 9); any other encoding is left as it is and named. The sample rate
 * is changed only when the owner picked one and the headset lists it among its selectable LDAC
 * rates (the same list Developer options greys out); otherwise the current rate is kept.
 *
 * Modes:
 *   status            print the active codec, quality, rate and selectable rates, then exit
 *   apply <q> [s] [r] one attempt on the active LDAC/LHDC device, read back, exit with its verdict
 *   watch <q> [s] [r] stay resident: a new attempt on each connection, device, codec or
 *                     capability change; bounded writes, then a terminal outcome (see evaluate)
 * q is 990/660/330/abr, max or keep; r is 44/48/88/96/192, max or keep; s the state file.
 * max (V66 test31) = Maximum supported: the best quality the codec takes and the highest rate the
 * headset lists as selectable for the active codec, with a bounded, reported fallback.
 *
 * The watch uses broadcasts when the framework accepts the registration; otherwise it falls back
 * to an uptime-based check (Handler uses uptime, so nothing runs while the phone is suspended).
 *
 * V66 test30: a registration the framework accepts is not proof that broadcasts reach this
 * app_process. The watcher used to trust it at once and check only every 30 minutes; started
 * at boot before the headset connected, it then saw no connection and kept the stack's default
 * rate for half an hour of awake time - "the setting does not survive a reboot", while a start
 * from the WebUI with the headset already connected applied at once. Broadcasts now count only
 * after the first one actually arrives; until then the uptime cadence of the fallback applies.
 * After each connection, active-device or codec event three bounded follow-up checks (5, 15,
 * 45 s) catch the stack's own renegotiation, which can overwrite a preference just set.
 */
public final class BtCodec {
    /* AOSP numbering; the ROM's own constant and codec names are preferred at run time, because
     * an OPlus build that adds LHDC codecs can number them differently. */
    private static final int AOSP_SOURCE_CODEC_TYPE_LDAC = 4;
    private static int ldacType = -2;
    private static final long PRIORITY_HIGHEST = 1000000L;
    private static final String CODEC_CHANGED = "android.bluetooth.a2dp.profile.action.CODEC_CONFIG_CHANGED";
    private static final String ACTIVE_CHANGED = "android.bluetooth.a2dp.profile.action.ACTIVE_DEVICE_CHANGED";
    private static final String CONN_CHANGED = "android.bluetooth.a2dp.profile.action.CONNECTION_STATE_CHANGED";
    private static final String ADAPTER_CHANGED = "android.bluetooth.adapter.action.STATE_CHANGED";

    /* V66 test31 event-first watcher. Field 30.11 (OnePlus 15, LHDC V5): no broadcast ever reached
     * this app_process (events=broadcast_unverified for whole sessions), so a headset that came
     * later was found by an uptime cadence, and a healthy link was re-read every 2-30 min. Now:
     * framework callbacks (Bluetooth broadcasts, AudioManager device and playback callbacks) and
     * one-shot follow-ups only; one "is it kept" check after a write; a bounded fallback series
     * only while no event source can tell a connection. A healthy idle link schedules nothing. */
    private static boolean registered = false, devCb = false, pbCb = false, playbackActive = false, noDevice = true;
    private static boolean tickPending = false, verifyArmed = false, lastWriteInPlayback = false, activatedInPlayback = false, rearmBusy = false;
    private static int evConn = 0, evActive = 0, evCodec = 0, evAdapter = 0, evDevice = 0, evPlayback = 0, fallbackCount = 0, rearmCount = 0;
    /* V66 test34: a call on the headset restarts the A2DP session; the next music start may rearm
     * once more (rearmAllowed), bounded by REARM_MAX and the write budget. */
    private static int rearmAllowed = 0, callsEnded = 0;
    /* Field 03.12 (test46 fade log): the first music start on a link that already reads 192 kHz
     * found the DSP's A2DP session at 192 kHz already (PAL MFC 192000 before any write); the
     * first-playback rearm took it to 96 and back, two stream restarts = two audible fades. The
     * players are told the codec by the announce now, so the rearm is not made on a plain first
     * start: only where nothing else reached the player (announce refused) or after a call. */
    static boolean rearmOnStart = false;
    private static boolean callActive = false;
    private static String rearmCause = "none", modeSource = "none";
    private static Object audioMgr = null;
    static final int REARM_MAX = 3;
    /* Field 03.12 (test43, OnePlus 15, LHDC V5): the link read 192 kHz, the value-changing write
     * landed while one player was playing, and a player started later still did not show 192 kHz.
     * An application without Bluetooth privileges cannot ask the stack for the codec; it learns it
     * from the stack's CODEC_CONFIG_CHANGED broadcast, and only while its process is alive. A
     * player started after the last codec change therefore never hears of it (the manual
     * "Adaptive -> Maximum" worked because it was done while that player was playing). So the
     * CURRENT status of the stack - what getCodecStatus returns now, nothing made up - is sent
     * again as that broadcast when playback starts and when a new player joins: no codec write,
     * no audio re-open, on an event, rate limited. Inference from the field, not a documented
     * contract of any player: the result is published as announce_* and, where the broadcast
     * cannot be sent, the next playback start may rearm once more instead (bounded as before). */
    private static Context appCtx = null;
    private static boolean announceDue = false;
    private static int announceCount = 0, announceTries = 0, evOwnAnnounce = 0;
    private static long announceAt = -1;
    private static String announceState = "none";
    private static final java.util.HashSet<Integer> heardPlayers = new java.util.HashSet<Integer>();
    static final long ANNOUNCE_DELAY_MS = 1500, ANNOUNCE_GAP_MS = 2500, ANNOUNCE_ECHO_MS = 1500, ANNOUNCE_REOPEN_MS = 6000;
    static final int ANNOUNCE_RETRY_MAX = 6;
    private static String lastEventAction = "none", trigger = "boot_initial", lastEvalTrigger = "none", nextReason = "none";
    private static String rearmState = "not_needed", lastSt = "watch", lastWhy = "", ledgerKey = "";
    private static long lastEventUptime = -1, lastEvalUptime = -1;
    static final int FALLBACK_MAX = 6;
    static final long FALLBACK_MS = 300000, VERIFY_MS = 120000, DEBOUNCE_MS = 1200;

    private static Object a2dp;
    private static Handler handler;
    private static String mode = "status";
    private static long want = -1;
    private static int wantRate = 0;
    private static String stateFile = null;
    private static boolean events = false;
    private static boolean eventsSeen = false;   /* a broadcast has actually been received */
    private static int followups = 0;
    private static java.nio.channels.FileChannel lockChannel;   /* held for the life of a watcher */
    private static final long Q_MAX = 9999;              /* "max": the best quality the codec takes */
    /* V66 test32 link guard. Field 01.12 (OnePlus Ace 6, ColorOS 17, FiiO EH11, LDAC): Maximum held
     * LDAC at 990 kbps / 96 kHz and the owner heard heavy distortion and drop-outs; the same link
     * dropped twice in 90 min even at the stack's own adaptive quality. A fixed top bitrate has no
     * margin on such a link. Maximum now means the best quality the link KEEPS: when the link of
     * the device that had the top quality is lost and comes back, the quality for Maximum becomes
     * adaptive (LDAC ABR / LHDC ABR) for the rest of this watcher (until reboot or a new choice).
     * The rate stays the highest selectable. A fixed 990 choice is the owner's and is kept. */
    static final int LINK_GUARD_DROPS = 1;
    private static boolean linkLost = false, topActive = false, linkGuard = false, ldacIndexEnc = false;
    private static int linkDrops = 0;
    private static final int R_MAX = 0x40000000;         /* "max": the highest selectable rate */

    /* Not a codec mode. "as-shell <command...>" runs one command as the shell uid (2000) and
     * passes its output and exit code through. The log sender needs it: Android refuses to
     * issue a Uri permission grant on behalf of root, so a share sheet started as root hands
     * the archive's URI to the chosen app without the right to read it. Only this thread
     * changes its uid (bionic's setuid is per thread); the child is forked from it. */
    static int asShell(String[] args) {
        try {
            Class<?> os = Class.forName("android.system.Os");
            os.getMethod("setgid", int.class).invoke(null, 2000);
            os.getMethod("setuid", int.class).invoke(null, 2000);
            if (((Number) os.getMethod("getuid").invoke(null)).intValue() != 2000) { System.out.println("as_shell=failed"); return 70; }
            System.out.println("as_shell=2000");
            System.out.flush();
            Process p = new ProcessBuilder(java.util.Arrays.copyOfRange(args, 1, args.length)).redirectErrorStream(true).start();
            p.getOutputStream().close();
            java.io.InputStream in = p.getInputStream();
            byte[] buf = new byte[4096];
            for (int n; (n = in.read(buf)) > 0; ) System.out.write(buf, 0, n);
            System.out.flush();
            return p.waitFor();
        } catch (Throwable t) {
            System.out.println("as_shell=failed\nreason=" + reason(t));
            return 71;
        }
    }

    public static void main(String[] args) {
        if (args.length > 1 && "as-shell".equals(args[0])) { System.exit(asShell(args)); return; }
        try {
            mode = args.length > 0 ? args[0] : "status";
            want = args.length > 1 ? quality(args[1]) : -1;
            stateFile = args.length > 2 && !"-".equals(args[2]) ? args[2] : null;
            wantRate = args.length > 3 ? rate(args[3]) : 0;
            if (!"status".equals(mode) && (want < 0 || wantRate < 0 || (want == 0 && wantRate == 0))) {
                out("result=bad_request"); System.exit(2);
            }
            Looper.prepareMainLooper();
            handler = new Handler(Looper.getMainLooper());
            final Context ctx = systemContext();
            if (ctx == null) { state("failed", "reason=no_context"); out("result=unavailable\nreason=no_context"); System.exit(3); }
            if ("watch".equals(mode) && !lock()) { out("result=busy\nreason=another_watcher_holds_the_lock"); System.exit(8); }
            if (!"watch".equals(mode)) handler.postDelayed(() -> finish("result=timeout", 4), 20000);
            start(ctx);
            Looper.loop();
        } catch (Throwable t) {
            String why = reason(t);
            state("failed", "reason=" + why);
            out("result=failed\nreason=" + why);
            System.exit(5);
        }
    }

    /* One watcher per state file: a second instance (a stale pid file, a start racing another)
     * exits instead of writing the codec preference alongside the first. */
    private static boolean lock() {
        if (stateFile == null) return true;
        try {
            lockChannel = new java.io.RandomAccessFile(stateFile + ".lock", "rw").getChannel();
            return lockChannel.tryLock() != null;
        } catch (Throwable t) { return false; }
    }

    private static String reason(Throwable t) {
        Throwable c = t;
        while (c instanceof java.lang.reflect.InvocationTargetException && c.getCause() != null) c = c.getCause();
        String m = c.getMessage();
        if (m != null) m = m.replace('\n', ' ');
        if (m != null && m.length() > 120) m = m.substring(0, 120);
        return c.getClass().getSimpleName() + (m == null || m.isEmpty() ? "" : ":" + m);
    }

    /* The ROM's LDAC codec type: its own constant if it has one, the AOSP number otherwise. */
    private static int ldacType() {
        if (ldacType != -2) return ldacType;
        try {
            ldacType = Class.forName("android.bluetooth.BluetoothCodecConfig").getField("SOURCE_CODEC_TYPE_LDAC").getInt(null);
        } catch (Throwable t) {
            ldacType = AOSP_SOURCE_CODEC_TYPE_LDAC;
        }
        return ldacType;
    }

    /* The name the framework itself gives a codec type ("LDAC", "LHDC V5", ...), or "" if none. */
    private static String codecName(Object cfg) {
        try {
            Object n = cfg.getClass().getMethod("getCodecName").invoke(cfg);
            if (n != null) return n.toString();
        } catch (Throwable ignored) { }
        try {
            Object n = Class.forName("android.bluetooth.BluetoothCodecConfig").getMethod("getCodecName", int.class)
                .invoke(null, (int) num(cfg, "getCodecType"));
            if (n != null) return n.toString();
        } catch (Throwable ignored) { }
        return "";
    }

    /* LDAC by name when the framework names it, by type otherwise. */
    private static boolean isLdac(Object cfg) {
        String n = codecName(cfg).toUpperCase(java.util.Locale.ROOT);
        if (!n.isEmpty()) return n.contains("LDAC");
        return num(cfg, "getCodecType") == ldacType();
    }

    private static boolean isLhdc(Object cfg) {
        return codecName(cfg).toUpperCase(java.util.Locale.ROOT).contains("LHDC");
    }

    /* The LDAC choice (1000 high, 1001 standard, 1002 connection, 1003 adaptive) as the LHDC mode
     * in the link's own codecSpecific1, its other bits kept; -1 when the link does not report its
     * quality in the 0x80xx format (then nothing is written). */
    private static final long LHDC_MAGIC = 0x8000L;
    private static long lhdcQuality(long ldacWant, long cur) {
        if (cur < 0 || (cur & 0xFF00L) != LHDC_MAGIC || (cur & 0xFFL) > 9) return -1;
        long idx = ldacWant == 1000 ? 7 : ldacWant == 1001 ? 6 : ldacWant == 1002 ? 5 : ldacWant == 1003 ? 9 : -1;
        return idx < 0 ? -1 : (cur & ~0xFFL) | idx;
    }

    /* The quality the link reports, in the AOSP LDAC numbering. Field 01.12 (ColorOS 17, LDAC): the
     * stack reported codecSpecific1=3 for its default adaptive mode, the 0-3 index of 1000-1003.
     * Compared raw, a written 1000 would never read back as kept and Maximum would rewrite the
     * codec (each write restarts the A2DP stream: an audible gap) until its budget ran out. 1-3
     * map to 1001-1003; 0 maps to 1000 only once this link has shown the index form. */
    static long readQuality(Object cfg) {
        long v = num(cfg, "getCodecSpecific1");
        if (!isLdac(cfg)) return v;
        if (v >= 1 && v <= 3) { ldacIndexEnc = true; return 1000 + v; }
        if (v == 0 && ldacIndexEnc) return 1000;
        return v;
    }

    /* Whether the link reads the top quality of its codec (LDAC 990 / LHDC High). */
    private static boolean isTop(Object cfg, long q) {
        if (isLdac(cfg)) return q == 1000;
        return isLhdc(cfg) && q >= 0 && (q & 0xFF00L) == LHDC_MAGIC && (q & 0xFFL) == 7;
    }

    private static String label(Object cfg) {
        String n = codecName(cfg);
        return (n.isEmpty() ? "type" : n.replace(' ', '_')) + "/" + num(cfg, "getCodecType");
    }

    private static long quality(String s) {
        if ("990".equals(s) || "hq".equals(s) || "1000".equals(s)) return 1000;
        if ("660".equals(s) || "sq".equals(s) || "1001".equals(s)) return 1001;
        if ("330".equals(s) || "mq".equals(s) || "1002".equals(s)) return 1002;
        if ("abr".equals(s) || "adaptive".equals(s) || "1003".equals(s)) return 1003;
        if ("max".equals(s)) return Q_MAX;
        if ("keep".equals(s) || "auto".equals(s)) return 0;
        return -1;
    }

    /* BluetoothCodecConfig sample-rate bits; 0 keeps the rate the link already uses. */
    private static int rate(String s) {
        if ("44".equals(s) || "44100".equals(s)) return 0x1;
        if ("48".equals(s) || "48000".equals(s)) return 0x2;
        if ("88".equals(s) || "88200".equals(s)) return 0x4;
        if ("96".equals(s) || "96000".equals(s)) return 0x8;
        if ("192".equals(s) || "192000".equals(s)) return 0x20;
        if ("max".equals(s)) return R_MAX;
        if ("keep".equals(s) || "auto".equals(s)) return 0;
        return -1;
    }

    private static String rateText(long bits) {
        if (bits == R_MAX) return "max";
        if (bits == 0x1) return "44100";
        if (bits == 0x2) return "48000";
        if (bits == 0x4) return "88200";
        if (bits == 0x8) return "96000";
        if (bits == 0x10) return "176400";
        if (bits == 0x20) return "192000";
        return bits < 0 ? "unknown" : String.valueOf(bits);
    }

    /* The rates the headset and the phone both accept for this codec type, as a bit mask; -1 when
     * not readable. */
    private static long selectableRates(Object dev, long type) {
        try {
            Object st = a2dp.getClass().getMethod("getCodecStatus", BluetoothDevice.class).invoke(a2dp, dev);
            if (st == null) return -1;
            Object caps = call(st, "getCodecsSelectableCapabilities");
            Iterable<?> list = null;
            if (caps instanceof Iterable) list = (Iterable<?>) caps;
            else if (caps instanceof Object[]) list = java.util.Arrays.asList((Object[]) caps);
            if (list == null) return -1;
            for (Object c : list) {
                if (c != null && num(c, "getCodecType") == type) return num(c, "getSampleRate");
            }
            return 0;
        } catch (Throwable t) { return -1; }
    }

    /* Bluetooth may still be off or starting when the helper runs (it is started 40 s after
     * boot): a watcher waits for it instead of exiting, and a one-shot call says why it could
     * not reach it. The adapter comes from the system context's BluetoothManager first:
     * BluetoothAdapter.getDefaultAdapter() is null in app_process on Android 16 and later,
     * where it looks for an Application this process never has. */
    private static int adapterTries = 0;

    private static void start(final Context ctx) {
        BluetoothAdapter adapter = adapter(ctx);
        String why = null;
        if (adapter == null) why = "no_adapter" + (adapterWhy.isEmpty() ? "" : ":" + adapterWhy);
        else {
            Object listener = java.lang.reflect.Proxy.newProxyInstance(BtCodec.class.getClassLoader(),
                new Class<?>[] { BluetoothProfile.ServiceListener.class }, (p, m, a) -> {
                    if ("onServiceConnected".equals(m.getName())) { a2dp = a[1]; connected(ctx); }
                    else if ("onServiceDisconnected".equals(m.getName())) {
                        if (!"watch".equals(mode)) { a2dp = null; finish("result=unavailable\nreason=profile_lost", 3); }
                        else profileLost();
                    }
                    return null;
                });
            try {
                if (!adapter.getProfileProxy(ctx, (BluetoothProfile.ServiceListener) listener, BluetoothProfile.A2DP)) why = "no_profile";
            } catch (Throwable t) {
                why = "profile_refused:" + reason(t);
            }
        }
        if (why == null) return;
        if (!"watch".equals(mode)) { finish("result=unavailable\nreason=" + why, 3); return; }
        adapterTries++;
        /* Bounded readiness: 10 tries 30 s apart, then 6 tries 5 min apart, then the watcher waits
         * for an Apply or a restart instead of retrying forever. */
        if (adapterTries > 16) { state("waiting", "reason=" + why + "\ntries=" + adapterTries + "\nschedule_mode=waiting\nnext_callback_reason=none\nfallback=adapter_retry_exhausted"); return; }
        state("waiting", "reason=" + why + "\ntries=" + adapterTries + "\nschedule_mode=degraded\nnext_callback_reason=adapter_retry");
        handler.postDelayed(() -> start(ctx), adapterTries < 10 ? 30000 : 300000);
    }

    private static String adapterWhy = "";

    /* Android 13+ resolves the Bluetooth binder through BluetoothFrameworkInitializer, which
     * ActivityThread fills in only for app and system_server processes. A bare app_process
     * never gets it, so BluetoothManager and getDefaultAdapter() both come back without an
     * adapter (asbdiag: reason=no_adapter on every try). Hand the initializer the same
     * BluetoothServiceManager the framework would, once, before asking for the adapter. */
    private static void ensureServiceManager() {
        try {
            Class<?> init = Class.forName("android.bluetooth.BluetoothFrameworkInitializer");
            Method get = init.getDeclaredMethod("getBluetoothServiceManager");
            get.setAccessible(true);
            if (get.invoke(null) != null) return;
            Class<?> bsm = Class.forName("android.os.BluetoothServiceManager");
            Constructor<?> c = bsm.getDeclaredConstructor();
            c.setAccessible(true);
            Method set = init.getDeclaredMethod("setBluetoothServiceManager", bsm);
            set.setAccessible(true);
            set.invoke(null, c.newInstance());
        } catch (Throwable ignored) { }
    }

    private static BluetoothAdapter adapter(Context ctx) {
        ensureServiceManager();
        adapterWhy = "";
        try {
            Object bm = ctx.getClass().getMethod("getSystemService", String.class).invoke(ctx, "bluetooth");
            if (bm != null) {
                Object a = bm.getClass().getMethod("getAdapter").invoke(bm);
                if (a instanceof BluetoothAdapter) return (BluetoothAdapter) a;
                adapterWhy = "manager_without_adapter";
            } else adapterWhy = "no_manager";
        } catch (Throwable t) { adapterWhy = reason(t); }
        try {
            BluetoothAdapter a = BluetoothAdapter.getDefaultAdapter();
            if (a != null) return a;
        } catch (Throwable t) { adapterWhy = adapterWhy + "/" + reason(t); }
        return null;
    }

    private static Context systemContext() throws Exception {
        Class<?> at = Class.forName("android.app.ActivityThread");
        Object thread;
        try {
            Method sm = at.getDeclaredMethod("systemMain");
            thread = sm.invoke(null);
        } catch (Throwable t) {
            Constructor<?> c = at.getDeclaredConstructor();
            c.setAccessible(true);
            thread = c.newInstance();
            Field f = at.getDeclaredField("sCurrentActivityThread");
            f.setAccessible(true);
            f.set(null, thread);
        }
        Method gc = at.getDeclaredMethod("getSystemContext");
        gc.setAccessible(true);
        return (Context) gc.invoke(thread);
    }

    private static void connected(Context ctx) {
        appCtx = ctx;
        if ("status".equals(mode)) { finish(describe(), 0); return; }
        if ("apply".equals(mode)) { evaluate(true); return; }
        /* Registered once per process: the profile proxy reconnects after Bluetooth off/on and
         * calls this again; a second registration would double every event. */
        if (!registered) {
            registered = true;
            try {
                IntentFilter f = new IntentFilter();
                f.addAction(CODEC_CHANGED); f.addAction(ACTIVE_CHANGED); f.addAction(CONN_CHANGED); f.addAction(ADAPTER_CHANGED);
                ctx.registerReceiver(new BroadcastReceiver() {
                    @Override public void onReceive(Context c, Intent i) {
                        eventsSeen = true;
                        String a = i == null ? null : i.getAction();
                        if (CONN_CHANGED.equals(a)) { evConn++; ctxLost = true; if (disconnected(i)) linkLost = true; event("connection", true, DEBOUNCE_MS); }
                        else if (ACTIVE_CHANGED.equals(a)) { evActive++; ctxLost = true; event("active_device", true, DEBOUNCE_MS); }
                        else if (ADAPTER_CHANGED.equals(a)) { evAdapter++; ctxLost = true; event("adapter", true, DEBOUNCE_MS); }
                        else if (announceAt >= 0 && SystemClock.uptimeMillis() - announceAt < ANNOUNCE_ECHO_MS) evOwnAnnounce++;
                        else { evCodec++; event("codec", true, DEBOUNCE_MS); }
                    }
                }, f, null, handler);
                events = true;
            } catch (Throwable t) {
                events = false;
            }
            audioCallbacks(ctx);
        }
        state("watch", "");
        /* Receivers first, then the state as it is now: a headset already connected does not
         * wait for a broadcast that will not come. */
        trigger = "profile_initial";
        schedule(500);
    }

    /* AudioManager callbacks come over the audio service's own binder, not the broadcast path that
     * never reached this process in the field: a Bluetooth A2DP output appearing or going away, and
     * playback starting (only whether something plays - no package, no track, no player). */
    private static void audioCallbacks(Context ctx) {
        Object am = null;
        try { am = ctx.getClass().getMethod("getSystemService", String.class).invoke(ctx, "audio"); } catch (Throwable ignored) { }
        if (!(am instanceof android.media.AudioManager)) return;
        final android.media.AudioManager m = (android.media.AudioManager) am;
        try {
            m.registerAudioDeviceCallback(new android.media.AudioDeviceCallback() {
                @Override public void onAudioDevicesAdded(android.media.AudioDeviceInfo[] d) { audioDevices(true, hasA2dp(d)); }
                @Override public void onAudioDevicesRemoved(android.media.AudioDeviceInfo[] d) { audioDevices(false, hasA2dp(d)); }
            }, handler);
            devCb = true;
        } catch (Throwable ignored) { devCb = false; }
        try {
            m.registerAudioPlaybackCallback(new android.media.AudioManager.AudioPlaybackCallback() {
                @Override public void onPlaybackConfigChanged(List<android.media.AudioPlaybackConfiguration> c) { playersChanged(startedPlayers(c)); playbackChanged(playing(c)); }
            }, handler);
            pbCb = true;
            try { playbackActive = playing(m.getActivePlaybackConfigurations()); } catch (Throwable ignored) { }
        } catch (Throwable ignored) { pbCb = false; }
        audioMgr = m;
        modeListener(m);
    }

    /* AudioManager mode (API 31 listener, by reflection so older ROMs and the host stubs do not need
     * it). Where the listener is missing, the mode is read at each playback change instead. */
    private static void modeListener(Object m) {
        try {
            final Class<?> l = Class.forName("android.media.AudioManager$OnModeChangedListener");
            Object proxy = java.lang.reflect.Proxy.newProxyInstance(l.getClassLoader(), new Class<?>[] { l }, (pr, md, args) -> {
                if (md.getDeclaringClass() == Object.class) {
                    if ("equals".equals(md.getName())) return pr == args[0];
                    if ("hashCode".equals(md.getName())) return System.identityHashCode(pr);
                    return "asb-mode-listener";
                }
                if ("onModeChanged".equals(md.getName()) && args != null && args.length == 1 && args[0] instanceof Integer) {
                    final int mode = (Integer) args[0];
                    handler.postDelayed(() -> modeChanged(mode), 0);
                }
                return null;
            });
            java.util.concurrent.Executor ex = r -> handler.postDelayed(r, 0);
            m.getClass().getMethod("addOnModeChangedListener", java.util.concurrent.Executor.class, l).invoke(m, ex, proxy);
            modeSource = "listener";
        } catch (Throwable t) {
            modeSource = "playback_poll";
        }
    }

    static int modeNow() {
        if (audioMgr == null) return -1;
        try { return ((Number) audioMgr.getClass().getMethod("getMode").invoke(audioMgr)).intValue(); } catch (Throwable t) { return -1; }
    }

    /* MODE_IN_CALL (2), MODE_IN_COMMUNICATION (3), MODE_CALL_SCREENING (4) and the redirect modes. */
    static boolean callMode(int mode) { return mode >= 2 && mode <= 6; }

    /* A call ended (mode back to NORMAL): if the requested 192 kHz pair was activated during
     * playback before the call, the next music start may rearm once more. Never during the call,
     * never by itself - only the next playback start evaluates. */
    static void modeChanged(int mode) {
        if (callMode(mode)) { callActive = true; return; }
        if (mode != 0 || !callActive) return;
        callActive = false;
        callsEnded++;
        if (activatedInPlayback && rearmCount < REARM_MAX && rearmAllowed <= rearmCount) {
            rearmAllowed = rearmCount + 1;
            activatedInPlayback = false;
            rearmCause = "after_call";
        }
        republish();
    }

    static boolean hasA2dp(android.media.AudioDeviceInfo[] d) {
        if (d == null) return false;
        for (android.media.AudioDeviceInfo x : d) {
            try { if (x != null && x.getType() == 8) return true; } catch (Throwable ignored) { }   /* TYPE_BLUETOOTH_A2DP */
        }
        return false;
    }

    /* A player counts as playing when its state says started (hidden accessor, read by reflection);
     * where that is not readable, any active configuration counts. */
    static boolean playing(List<?> c) {
        if (c == null || c.isEmpty()) return false;
        for (Object x : c) {
            try {
                Method g = x.getClass().getMethod("getPlayerState");
                if (((Number) g.invoke(x)).intValue() == 2) return true;            /* PLAYER_STATE_STARTED */
            } catch (Throwable t) { return true; }
        }
        return false;
    }

    /* A2DP CONNECTION_STATE_CHANGED to STATE_DISCONNECTED (0); a ROM without the extra counts as one. */
    static boolean disconnected(Intent i) {
        try {
            Object v = i.getClass().getMethod("getIntExtra", String.class, int.class).invoke(i, "android.bluetooth.profile.extra.STATE", -1);
            int st = ((Number) v).intValue();
            return st == 0 || st == -1;
        } catch (Throwable t) { return true; }
    }

    /* Field 03.12 (test42, OnePlus 15, LHDC V5): every codec write of ASB's own makes Android close
     * and re-open the A2DP output, and that removed/added pair was read as a new connection. The
     * attempt started over in the middle of the rearm (its 192 kHz step dropped as stale, the rearm
     * count and "activated during playback" reset), a plain 192 kHz write followed while the player
     * was paused by the re-open, and the next playback start rearmed again: 96 -> 192 -> 96 -> ...
     * for as long as music played (attempt 6 in 289 s, 11 device events, no Bluetooth broadcast),
     * heard as stuttering. 192 kHz reached the player only when a write happened to land during
     * playback. The output re-opening shortly after ASB's own write, with the same headset still
     * the active A2DP device, is the echo of that write - not a connection. A real disconnect has
     * no active device (or another one) and is still a new connection. */
    private static final long ECHO_MS = 8000;
    private static int evEcho = 0;
    private static boolean ownEcho() {
        if (ctxLost || ctxDev == null) return false;
        if (!(rearmBusy || awaiting || (sentAt > 0 && SystemClock.uptimeMillis() - sentAt < ECHO_MS))) return false;
        Object d = activeDevice();
        return d != null && d.equals(ctxDev);
    }

    /* The announce must never become a cause itself. If the platform answers it by re-opening the
     * A2DP output (same headset still active), that is not a connection - and a second time it
     * is the announce's doing: no more announces from this helper process. */
    private static int announceReopens = 0;
    private static boolean announceOff = false;
    private static boolean announceEcho(boolean added) {
        if (announceAt < 0 || SystemClock.uptimeMillis() - announceAt >= ANNOUNCE_REOPEN_MS || ctxLost || ctxDev == null) return false;
        Object d = activeDevice();
        if (d == null || !d.equals(ctxDev)) return false;
        if (!added && ++announceReopens >= 2) { announceOff = true; announceDue = false; announceState = "disabled:output_reopened"; handler.removeCallbacks(ANNOUNCE); }
        return true;
    }

    static void audioDevices(boolean added, boolean a2dpDevice) {
        if (!a2dpDevice) return;
        evDevice++;
        if (announceEcho(added)) { evEcho++; republish(); return; }
        if (ownEcho()) { evEcho++; event(added ? "a2dp_output_reopened" : "a2dp_output_reopening", false, DEBOUNCE_MS); return; }
        if (!added) linkLost = true;
        ctxLost = true;
        event(added ? "a2dp_output_added" : "a2dp_output_removed", true, DEBOUNCE_MS);
    }

    /* The started players, as numbers only (the client uid, or the player id where the uid is not
     * readable): kept in memory to tell a new player from one already told, never published. */
    static int[] startedPlayers(List<?> c) {
        if (c == null) return new int[0];
        int[] out = new int[c.size()]; int n = 0;
        for (Object x : c) {
            try {
                if (((Number) x.getClass().getMethod("getPlayerState").invoke(x)).intValue() != 2) continue;
            } catch (Throwable ignored) { }
            int id;
            try { id = ((Number) x.getClass().getMethod("getClientUid").invoke(x)).intValue(); }
            catch (Throwable t) {
                try { id = -2 - ((Number) x.getClass().getMethod("getPlayerInterfaceId").invoke(x)).intValue(); } catch (Throwable t2) { continue; }
            }
            out[n++] = id;
        }
        return java.util.Arrays.copyOf(out, n);
    }

    static void playersChanged(int[] started) {
        boolean fresh = false;
        for (int id : started) if (heardPlayers.add(id)) fresh = true;
        if (fresh) announceSoon(ANNOUNCE_DELAY_MS);
    }

    private static final Runnable ANNOUNCE = BtCodec::announce;
    private static void announceSoon(long ms) {
        if (announceOff) return;
        announceDue = true; announceTries = 0;
        handler.removeCallbacks(ANNOUNCE);
        handler.postDelayed(ANNOUNCE, ms);
    }

    /* Sends the stack's current codec status as its own broadcast. Waits (bounded) while a write or
     * a rearm of this helper is still being read back: the stack announces those itself. */
    private static void announce() {
        if (!announceDue) return;
        if (!playbackActive || callActive) { announceDue = false; return; }      /* the next start asks again */
        long now = SystemClock.uptimeMillis();
        boolean settled = !awaiting && !rearmBusy && !ctxLost && ctxDev != null && terminal != null && kept(terminal);
        long wait = !settled ? 2000 : announceAt >= 0 && now - announceAt < ANNOUNCE_GAP_MS ? ANNOUNCE_GAP_MS - (now - announceAt) : 0;
        if (wait > 0) {
            if (++announceTries > ANNOUNCE_RETRY_MAX) { announceDue = false; announceState = "skipped:not_settled"; republish(); return; }
            handler.removeCallbacks(ANNOUNCE);
            handler.postDelayed(ANNOUNCE, wait);
            return;
        }
        announceDue = false;
        Object st = null;
        try { st = a2dp.getClass().getMethod("getCodecStatus", BluetoothDevice.class).invoke(a2dp, ctxDev); } catch (Throwable ignored) { }
        if (!(st instanceof android.os.Parcelable) || !(ctxDev instanceof android.os.Parcelable)) announceState = "failed:status_unreadable";
        else {
            Intent i = new Intent(CODEC_CHANGED);
            i.putExtra("android.bluetooth.extra.CODEC_STATUS", (android.os.Parcelable) st);
            i.putExtra("android.bluetooth.device.extra.DEVICE", (android.os.Parcelable) ctxDev);
            i.addFlags(0x04000000 | 0x01000000);       /* REGISTERED_ONLY_BEFORE_BOOT | INCLUDE_BACKGROUND, as the stack sends it */
            announceAt = now;
            announceState = announceSend(i);
        }
        if (announceState.startsWith("sent")) announceCount++;
        else if (activatedInPlayback && rearmCount < REARM_MAX) {
            /* It cannot be told to the player: the rearm is the only thing left that reached one. */
            rearmAllowed = Math.max(rearmAllowed, rearmCount + 1); activatedInPlayback = false; rearmCause = "announce_failed";
            event("playback", false, DEBOUNCE_MS);
        }
        republish();
    }

    private static final String CONNECT_PERM = "android.permission.BLUETOOTH_CONNECT";
    private static String announceSend(Intent i) {
        Throwable first;
        try {
            if (appCtx == null) throw new IllegalStateException("no_context");
            appCtx.sendBroadcast(i, CONNECT_PERM);
            return "sent";
        } catch (Throwable t) { first = t; }
        /* A process the activity manager does not know as an application: the same call the shell's
         * "am broadcast" makes, with no caller. The parameter list differs between Android
         * versions, so it is filled by type: the intent, the first String[] as the receiver
         * permission, RESULT_OK, no app-op, user 0. */
        try {
            Object am = Class.forName("android.app.ActivityManager").getMethod("getService").invoke(null);
            for (Method m : am.getClass().getMethods()) {
                if (!"broadcastIntentWithFeature".equals(m.getName())) continue;
                Class<?>[] pt = m.getParameterTypes();
                Object[] a = new Object[pt.length];
                int nInt = 0, ints = 0, arrs = 0;
                for (Class<?> c : pt) if (c == int.class) nInt++;
                for (int k = 0; k < pt.length; k++) {
                    Class<?> c = pt[k];
                    if (c == Intent.class) a[k] = i;
                    else if (c == int.class) { ints++; a[k] = ints == nInt ? 0 : -1; }
                    else if (c == boolean.class) a[k] = Boolean.FALSE;
                    else if (c == String[].class) a[k] = arrs++ == 0 ? new String[] { CONNECT_PERM } : null;
                    else a[k] = null;
                }
                m.invoke(am, a);
                return "sent_direct";
            }
        } catch (Throwable ignored) { }
        return "failed:" + reason(first);
    }

    static void playbackChanged(boolean now) {
        if (!"listener".equals(modeSource)) { int md = modeNow(); if (md >= 0) modeChanged(md); }
        boolean was = playbackActive;
        playbackActive = now;
        if (now && !was) { evPlayback++; event("playback", false, DEBOUNCE_MS); announceSoon(ANNOUNCE_DELAY_MS); }   /* a start, not every track or pause */
        /* A stop changes nothing to evaluate, but the published state must say so: only a start
         * was written, so playback_active stayed 1 after the music stopped (field log 16729). */
        else if (!now && was) republish();
    }

    /* One relevant framework event: count it, then one coalesced evaluation after a short debounce
     * and the bounded 5/15/45 s follow-ups. Never a write by itself. */
    static void event(String what, boolean followUp, long ms) {
        lastEventAction = what; lastEventUptime = SystemClock.uptimeMillis() / 1000;
        if (followUp) followups = 3;
        trigger = what;
        schedule(ms);
    }

    /* Only the tick is replaced on an event: a readback already posted for a write stays due
     * (removing every callback used to drop it, leaving the write without a verdict). */
    private static final Runnable TICK = BtCodec::tick;
    private static void schedule(long ms) {
        handler.removeCallbacks(TICK);
        handler.postDelayed(TICK, ms);
        tickPending = true;
        nextReason = "debounce";
    }

    private static void tick() {
        tickPending = false;
        lastEvalTrigger = trigger; lastEvalUptime = SystemClock.uptimeMillis() / 1000; trigger = "followup";
        evaluate(false);
        plan(true);
    }

    /* The only place a later check is planned; nothing here repeats by itself. */
    private static boolean noEventSource() { return !events && !devCb && !pbCb; }
    private static void plan(boolean fromTick) {
        if (tickPending) { republish(); return; }
        long next = -1; String why = "none";
        if (fromTick && followups > 0) { next = followups == 3 ? 5000 : (followups == 2 ? 15000 : 45000); followups--; why = "followup"; }
        else if (awaiting || rearmBusy) why = "readback";
        else if (terminal != null && checks == 0 && !verifyArmed
                 && ("applied".equals(terminal) || "applied_lower".equals(terminal) || "reapplied".equals(terminal))) {
            next = VERIFY_MS; why = "verify"; verifyArmed = true;               /* one "is it kept" check per write */
        }
        else if (fallbackCount < FALLBACK_MAX && (noEventSource() || (noDevice && !devCb))) {
            next = FALLBACK_MS; why = "fallback"; fallbackCount++;               /* bounded, per connection generation */
        }
        if (next >= 0) { handler.removeCallbacks(TICK); handler.postDelayed(TICK, next); tickPending = true; trigger = why; }
        nextReason = why;
        republish();
    }

    private static String scheduleMode() {
        if (awaiting || rearmBusy) return rearmBusy ? "rearm" : "one_shot";
        if (tickPending) return "fallback".equals(nextReason) ? "degraded" : "one_shot";
        if ("conflict".equals(terminal) || "not_kept".equals(terminal)) return "terminal";
        if (noDevice) return "waiting";
        return noEventSource() ? "degraded" : "event_idle";
    }

    private static void republish() {
        if (!"watch".equals(mode) || stateFile == null) return;
        publish(false, lastSt, lastWhy, -1);
    }

    private static Object activeDevice() {
        try {
            Object d = call(a2dp, "getActiveDevice");
            if (d != null) return d;
        } catch (Throwable ignored) { }
        try {
            List<?> l = (List<?>) call(a2dp, "getConnectedDevices");
            return l != null && l.size() == 1 ? l.get(0) : null;
        } catch (Throwable t) { return null; }
    }

    private static Object codecConfig(Object dev) {
        try {
            Object st = a2dp.getClass().getMethod("getCodecStatus", BluetoothDevice.class).invoke(a2dp, dev);
            return st == null ? null : call(st, "getCodecConfig");
        } catch (Throwable t) { return null; }
    }

    private static Object activeCodec() {
        Object dev = activeDevice();
        return dev == null ? null : codecConfig(dev);
    }

    private static String describe() {
        Object dev = activeDevice();
        if (dev == null) return "result=no_device";
        Object cfg = codecConfig(dev);
        if (cfg == null) return "result=no_codec";
        long type = num(cfg, "getCodecType");
        boolean ldac = isLdac(cfg);
        long sel = selectableRates(dev, type);
        return "result=ok\ncodec=" + (ldac ? "ldac" : String.valueOf(type))
            + "\ncodec_name=" + label(cfg) + "\nldac_type=" + ldacType()
            + "\nbits=" + num(cfg, "getBitsPerSample")
            + "\nquality=" + (ldac || isLhdc(cfg) ? String.valueOf(num(cfg, "getCodecSpecific1")) : "none")
            + "\nrate=" + rateText(num(cfg, "getSampleRate"))
            + "\nrates_selectable=" + (sel < 0 ? "unknown" : String.valueOf(sel))
            + "\nrates_selectable_list=" + rateList(sel)
            + "\nmax_rate_candidate=" + (rateCandidates(sel).isEmpty() ? "unknown" : rateText(rateCandidates(sel).get(0)))
            + "\nlhdc_quality_format=" + (!isLhdc(cfg) ? "not_lhdc" : lhdcQuality(1000, num(cfg, "getCodecSpecific1")) >= 0 ? "known_0x80xx" : "unknown");
    }

    /* ---- one attempt: the profiles to try on this device + codec + capabilities ----
     *
     * V66 test31. An attempt belongs to one context (the active device, its codec type and the
     * selectable rates it lists); a context change - another device, a codec change, new
     * capabilities, a (re)connection - cancels it and starts a new one, so a late readback of
     * the old link never closes the new attempt and an old success is never carried over.
     * Quality and rate are two axes with their own requested / candidate / sent / readback /
     * verdict. They are written together (setCodecConfigPreference takes one config), so a pair
     * that is not kept is reported as not kept on the pair: which axis the stack refused is not
     * known from one combined write. Each profile gets a bounded number of writes; then the
     * next profile (Maximum only), then a terminal outcome. Nothing is written again in the same
     * context after that, except once if a kept value later changes; a second change is a
     * conflict (Developer options or the stack itself - not told apart) and ASB stops there.
     * "applied" needs a readback equal to what was sent; "retained" needs a later check too. */
    private static final int WRITES_PER_PROFILE_MANUAL = 3;
    private static final int WRITES_PER_PROFILE_MAX = 2;
    /* V66 test30r: no cap on the number of profiles. The old MAX_PROFILES=4 dropped candidates
     * (48 kHz with three offered rates) before the attempt began; MAX_WRITES alone bounds the
     * work, and the profiles a fallback never reached are reported as untested. */
    private static final int MAX_WRITES = 6;
    private static final long READBACK_MS = 1500, RETRY_MS = 3000, REARM_DWELL_MS = 4000;

    static final class Profile { final long q; final long r; Profile(long q, long r) { this.q = q; this.r = r; } }

    private static int attempt = 0;
    private static Object ctxDev = null;
    private static String ctxKey = null;
    private static boolean ctxLost = true;        /* no device seen since the last context, or a (re)connection */
    private static java.util.List<Profile> profiles = new java.util.ArrayList<>();
    private static int prof = 0, profWrites = 0, writes = 0, writeSeq = 0, stale = 0, drifts = 0, checks = 0;
    private static boolean awaiting = false;
    private static long sentAt = 0;
    private static String terminal = null, reason = "", prevOutcome = "";
    private static long sentQ = -1, sentR = -1, readQ = -1, readR = -1, startQ = -1, startR = -1;
    private static String qVerdict = "", rVerdict = "", qPre = "", rPre = "", qReq = "", rReq = "", caps = "";
    private static String codecLabel = "";
    private static String ctxWhy = "";
    private static java.util.BitSet tried = new java.util.BitSet();   /* profiles written in this attempt */

    private static boolean isMaxQ() { return want == Q_MAX; }
    private static boolean isMaxR() { return wantRate == R_MAX; }

    /* Known sample-rate bits, best first. */
    private static final long[] RATE_ORDER = { 0x20, 0x10, 0x8, 0x4, 0x2, 0x1 };

    static java.util.List<Long> rateCandidates(long sel) {
        java.util.List<Long> l = new java.util.ArrayList<>();
        if (sel <= 0) return l;
        for (long b : RATE_ORDER) if ((sel & b) != 0) l.add(b);
        return l;
    }

    static String rateList(long sel) {
        if (sel < 0) return "unknown";
        StringBuilder b = new StringBuilder();
        for (long x : rateCandidates(sel)) b.append(b.length() == 0 ? "" : ",").append(rateText(x));
        return b.length() == 0 ? "none" : b.toString();
    }

    private static String qName(long w) {
        if (w == Q_MAX) return "max";
        if (w == 1000) return "high";
        if (w == 1001) return "standard";
        if (w == 1002) return "connection";
        if (w == 1003) return "adaptive";
        return w == 0 ? "keep" : "invalid";
    }

    /* The quality candidates for this codec, best first; the current value stands for "leave the
     * quality as the link has it". */
    /* test43 (owner: "32777 is a bit above what was asked"): under Maximum an LHDC link that keeps
     * ABR (index 9) is not a degraded Maximum. LHDC ABR adapts up to the codec's top bitrate (1000
     * kbps on LHDC V5, above High 900) and drops only when the radio link needs it; High 900 is
     * still tried first. LDAC's adaptive (1003) tops out at 990, so it stays below the maximum. */
    private static boolean qLhdcMax = false;
    static boolean lhdcAbrAtMax(long read) {
        return qLhdcMax && want == Q_MAX && read >= 0 && (read & 0xFF00L) == LHDC_MAGIC && (read & 0xFFL) == 9;
    }

    private static java.util.List<Long> qualityCandidates(boolean ldac, boolean lhdc, long cur) {
        java.util.List<Long> l = new java.util.ArrayList<>();
        qLhdcMax = false;
        if (want == 0) { qPre = "not_requested"; l.add(cur); return l; }
        long best = want == Q_MAX ? (linkGuard ? 1003 : 1000) : want;
        if (ldac) { l.add(best); qPre = ""; }
        else if (lhdc) {
            long lq = lhdcQuality(best, cur);
            if (lq >= 0) { l.add(lq); qPre = ""; qLhdcMax = want == Q_MAX; }
            else qPre = "encoding_unknown";
        } else qPre = "not_applicable";
        if (l.isEmpty()) l.add(cur);
        else if (want == Q_MAX && l.get(0) != cur) l.add(cur);   /* Maximum may fall back to the link's own quality */
        return l;
    }

    private static java.util.List<Long> rateTargets(long sel, long cur, boolean hiRes) {
        java.util.List<Long> l = new java.util.ArrayList<>();
        if (wantRate == 0) { rPre = "not_requested"; l.add(cur); return l; }
        /* Maximum is for LDAC/LHDC only; a fixed rate still goes to any codec that lists it. */
        if (wantRate == R_MAX && !hiRes) { rPre = "not_applicable"; l.add(cur); return l; }
        if (sel < 0) { rPre = "caps_unknown"; l.add(cur); return l; }      /* not exposed: nothing forced */
        if (wantRate == R_MAX) {
            l.addAll(rateCandidates(sel));
            if (l.isEmpty()) { rPre = "caps_none"; l.add(cur); }
            else rPre = "";
            return l;
        }
        if ((sel & wantRate) == 0) { rPre = "unsupported"; l.add(cur); return l; }
        rPre = ""; l.add((long) wantRate);
        return l;
    }

    /* test33 field (OnePlus Ace 6, FiiO EH11, LDAC): the Bluetooth process restarted about a minute
     * after playback started at 990 kbps (A2DP service PID changed, "Enter Disconnected: -2"), and
     * at boot its audio HAL had aborted before. A stack that dies while the top quality is active is
     * treated like a dropped link: Maximum goes adaptive for this device, so the helper does not
     * put 990 back on a stack that just fell over with it. Counted for asbdiag. */
    static int stackRestarts = 0;
    static void profileLost() {
        a2dp = null; ctxLost = true; stackRestarts++;
        if (topActive) linkLost = true;
        event("profile_lost", true, DEBOUNCE_MS);
    }

    private static void newAttempt(String why, Object dev, Object cfg, long sel, String key) {
        /* A lost-and-back link of the same device while it had the top quality is a drop. */
        if (linkLost && topActive && ctxDev != null && dev.equals(ctxDev)) {
            linkDrops++;
            if (want == Q_MAX && linkDrops >= LINK_GUARD_DROPS) linkGuard = true;
        }
        linkLost = false; topActive = false;
        if (attempt > 0 && terminal == null) prevOutcome = "cancelled:" + why;
        else if (attempt > 0) prevOutcome = terminal;
        attempt++;
        ctxDev = dev; ctxKey = key; ctxLost = false; ctxWhy = why;
        rearmBusy = false; rearmCount = 0; rearmState = "not_needed"; activatedInPlayback = false; lastWriteInPlayback = false;
        rearmAllowed = rearmOnStart ? 1 : 0; rearmCause = "none";
        /* A new link: the stack announces its codec itself, and the players are new to it again. */
        heardPlayers.clear(); announceCount = 0; announceAt = -1;
        if (!announceOff) announceState = "none";
        verifyArmed = false; fallbackCount = 0;
        prof = 0; profWrites = 0; writes = 0; drifts = 0; checks = 0; tried = new java.util.BitSet();
        awaiting = false; terminal = null; reason = "";
        sentQ = -1; sentR = -1; qVerdict = ""; rVerdict = "";
        final boolean ldac = isLdac(cfg), lhdc = !ldac && isLhdc(cfg);
        startQ = readQuality(cfg); startR = num(cfg, "getSampleRate");
        readQ = startQ; readR = startR;
        codecLabel = label(cfg);
        caps = sel < 0 ? "unknown" : String.valueOf(sel);
        qReq = qName(want);
        rReq = wantRate == R_MAX ? "max" : wantRate == 0 ? "keep" : rateText(wantRate);
        java.util.List<Long> qs = qualityCandidates(ldac, lhdc, startQ);
        java.util.List<Long> rs = rateTargets(sel, startR, ldac || lhdc);
        profiles = new java.util.ArrayList<>();
        /* Rate outer, quality inner: for Maximum the highest rate is kept and the quality steps down
         * first (rate_first). Quality and rate go to the stack as ONE config, so a pair is judged as
         * a pair; the selectable capabilities list each axis on its own (joint_caps=not_exposed). */
        for (long r : rs) for (long q : qs) profiles.add(new Profile(q, r));
        if (!ldac && !lhdc && rs.size() == 1 && rs.get(0) == startR) {
            terminal = "not_applicable"; reason = "codec_not_ldac_or_lhdc";
            qVerdict = qPre.isEmpty() ? "not_applicable" : qPre; rVerdict = rPre.isEmpty() ? "not_applicable" : rPre;
        }
    }

    private static void evaluate(boolean exit) {
        Object dev = activeDevice();
        Object cfg = dev == null ? null : codecConfig(dev);
        if (dev == null || cfg == null) {
            if (!ctxLost && terminal == null) prevOutcome = "cancelled:device_lost";
            ctxLost = true; awaiting = false; noDevice = true; rearmBusy = false; linkLost = true;
            publish(exit, "waiting_device", "no_active_a2dp_device", 0);
            return;
        }
        long type = num(cfg, "getCodecType");
        long sel = selectableRates(dev, type);
        String key = type + "|" + sel;
        String why = null;
        if (ctxLost || ctxDev == null) why = "connection";
        else if (!dev.equals(ctxDev)) why = "device_changed";
        else if (!key.equals(ctxKey)) why = ctxKey.startsWith(type + "|") ? "caps_changed" : "codec_changed";
        noDevice = false;
        if (why != null) newAttempt(why, dev, cfg, sel, key);
        if (rearmBusy) return;                                          /* its own readbacks are due */
        long q = readQuality(cfg), r = num(cfg, "getSampleRate");
        readQ = q; readR = r; topActive = isTop(cfg, q);
        if (awaiting) {
            if (SystemClock.uptimeMillis() - sentAt < 10000) return;   /* its readback is still due */
            awaiting = false; stale++;
        }
        if (terminal != null) {
            if (!kept(terminal)) { publish(exit, terminal, reason, rcFor(terminal)); return; }
            Profile p = profiles.get(Math.min(prof, profiles.size() - 1));
            if (q == p.q && r == p.r) {
                if (maybeRearm(exit, dev, cfg, p, sel)) return;
                checks++;
                if ("applied".equals(terminal) || "reapplied".equals(terminal)) terminal = "retained";
                else if ("applied_lower".equals(terminal)) terminal = "retained_lower";
                publish(exit, terminal, reason, 0);
                return;
            }
            drifts++;
            if (drifts >= 2) { terminal = "conflict"; reason = "changed_outside_asb_twice"; publish(exit, terminal, reason, 9); return; }
            terminal = null; reason = "changed_outside_asb"; profWrites = 0; checks = 0;
            if (writes >= MAX_WRITES) writes = MAX_WRITES - 1;   /* exactly one re-apply */
        }
        Profile p = profiles.get(prof);
        if (q == p.q && r == p.r) {
            if (writes == 0) {
                /* Nothing to write - but a requested axis that could not be targeted is said so. */
                if ("unsupported".equals(rPre)) { terminal = "unsupported"; reason = "rate_not_selectable"; }
                else if ("caps_unknown".equals(rPre) || "caps_none".equals(rPre)) { terminal = "not_exposed"; reason = "selectable_rates_" + ("caps_none".equals(rPre) ? "missing_for_codec" : "unreadable"); }
                else if ("encoding_unknown".equals(qPre)) { terminal = "unknown"; reason = "lhdc_quality_format_unknown"; }
                else if ("not_applicable".equals(qPre) && "not_applicable".equals(rPre)) { terminal = "not_applicable"; reason = "codec_not_ldac_or_lhdc"; }
                else { terminal = "already_active"; reason = "no_write_needed"; }
            }
            else { terminal = drifts > 0 ? "reapplied" : prof == 0 ? "applied" : "applied_lower"; activatedInPlayback = lastWriteInPlayback; }
            setAxisVerdicts(p, q, r);
            if (kept(terminal) && maybeRearm(exit, dev, cfg, p, sel)) return;
            publish(exit, terminal, reason, 0);
            return;
        }
        int perProfile = isMaxQ() || isMaxR() ? WRITES_PER_PROFILE_MAX : WRITES_PER_PROFILE_MANUAL;
        if (profWrites >= perProfile) {
            if (prof + 1 < profiles.size() && writes < MAX_WRITES) { prof++; profWrites = 0; p = profiles.get(prof); }
            else {
                terminal = "not_kept"; reason = "pair_not_kept_cause_unknown";
                setAxisVerdicts(p, q, r);
                publish(exit, terminal, reason, 7);
                return;
            }
        }
        if (writes >= MAX_WRITES) {
            terminal = "not_kept"; reason = "write_budget_spent";
            setAxisVerdicts(p, q, r);
            publish(exit, terminal, reason, 7);
            return;
        }
        write(exit, dev, cfg, p);
    }

    /* Outcomes where the link holds what ASB targeted (or already had it). */
    private static boolean kept(String t) {
        return "applied".equals(t) || "applied_lower".equals(t) || "already_active".equals(t) || "retained".equals(t)
            || "retained_lower".equals(t) || "reapplied".equals(t);
    }

    private static int rcFor(String t) {
        if ("not_kept".equals(t)) return 7;
        if ("refused".equals(t) || "not_exposed".equals(t)) return 6;
        if ("conflict".equals(t)) return 9;
        return 0;
    }

    /* An axis verdict from facts only: what was targeted, what the link had before, what it reads. */
    static String axisVerdict(String preset, long target, long best, long start, long read, boolean pairKept) {
        if (!preset.isEmpty()) return preset;               /* not requested / not applicable / unknown caps */
        if (read != target) return "not_kept";
        if (target == start) return target == best ? "already_active" : "kept_current";
        if (!pairKept) return "matched_in_unkept_pair";
        return target == best ? "applied" : "lower_than_max";
    }

    private static void setAxisVerdicts(Profile p, long q, long r) {
        Profile best = profiles.get(0);
        boolean kept = q == p.q && r == p.r;
        qVerdict = axisVerdict(qPre, p.q, best.q, startQ, q, kept);
        if (("kept_current".equals(qVerdict) || "lower_than_max".equals(qVerdict)) && lhdcAbrAtMax(q)) qVerdict = "adaptive_max";
        rVerdict = axisVerdict(rPre, p.r, best.r, startR, r, kept);
    }

    private static void write(final boolean exit, final Object dev, Object cfg, final Profile p) {
        final int myAttempt = attempt, mySeq = ++writeSeq;
        try {
            Object next = build(cfg, p.q, (int) p.r);
            Method m;
            try { m = a2dp.getClass().getMethod("setCodecConfigPreference", BluetoothDevice.class, next.getClass()); }
            catch (NoSuchMethodException e) {
                terminal = "not_exposed"; reason = "api_not_exposed";
                publish(exit, terminal, reason, 6);
                return;
            }
            m.invoke(a2dp, dev, next);
        } catch (Throwable t) {
            terminal = "refused"; reason = reason(t);
            publish(exit, terminal, reason, 6);
            return;
        }
        writes++; profWrites++; tried.set(prof); lastWriteInPlayback = playbackActive; verifyArmed = false;
        sentQ = p.q; sentR = p.r; awaiting = true; sentAt = SystemClock.uptimeMillis();
        publish(exit, "sent", "awaiting_readback", -1);
        handler.postDelayed(() -> readback(exit, myAttempt, mySeq), READBACK_MS);
    }

    private static void readback(boolean exit, int myAttempt, int mySeq) {
        if (myAttempt != attempt || mySeq != writeSeq) { stale++; return; }   /* an older link or write */
        awaiting = false;
        Object after = ctxDev == null ? null : codecConfig(ctxDev);
        /* Gone, or another codec by now: that is a new context, not a verdict on this write. */
        if (after == null || ctxKey == null || !ctxKey.startsWith(num(after, "getCodecType") + "|")) { evaluate(exit); return; }
        readQ = readQuality(after); readR = num(after, "getSampleRate");
        if (readQ == sentQ && readR == sentR) { evaluate(exit); if (!exit) plan(false); return; }
        publish(exit, "pending", "readback_mismatch", -1);
        handler.postDelayed(() -> { if (myAttempt == attempt && !awaiting) { evaluate(exit); if (!exit) plan(false); } }, RETRY_MS);
    }

    /* ---- activation rearm (V66 test31) ----
     * Field 30.11, LHDC V5 192 kHz: a watcher whose link already READ 192 kHz wrote nothing
     * (already_active - "Maximum" did nothing), and a 192 kHz write made at connection time, before
     * any playback, was not what the player's chain showed later. A 96 kHz and then a 192 kHz write
     * while music played gave the chain "48 -> Android -> 48 -> 192" and LHDC V5 192. So: when
     * playback starts on a link that reads the requested 192 kHz but has had no value-changing
     * write during playback in this connection, one bounded rearm - 96 kHz (only when the headset
     * offers it), then the requested pair - counted in the write budget, once per
     * connection generation, never on every track. The final A2DP rate is not readable here
     * (final_a2dp_rate=not_exposed); a rearm is reported as final_a2dp_unverified.
     * Since test47 (field 03.12 fade log) not on a plain first start: see rearmOnStart. */
    static boolean maybeRearm(boolean exit, Object dev, Object cfg, Profile p, long sel) {
        if (exit || !playbackActive || activatedInPlayback || rearmCount >= rearmAllowed || p.r != 0x20) return false;
        if (callActive) return false;                                   /* the call's own audio, not music */
        /* test40 field: Maximum where the headset keeps ABR, not High 900, at 192 kHz (profile 2/6,
         * applied_lower). The rate is the requested 192 kHz all the same, and the player's chain
         * stayed at 48 kHz because this rearm was kept for the top pair only. Any kept pair at
         * 192 kHz under "192" or "max" rearms; p.r == 0x20 is checked above. */
        if (!(wantRate == 0x20 || wantRate == R_MAX)) return false;
        if ("conflict".equals(terminal)) return false;
        if (writes + 2 > MAX_WRITES) { rearmState = "skipped_write_budget"; return false; }
        if (sel < 0 || (sel & 0x8) == 0) { rearmState = "not_possible_96_not_exposed"; return false; }
        final long inter = 0x8;                                         /* 96 kHz, the field's working step */
        if (rearmCount == 0 && "none".equals(rearmCause)) rearmCause = "first_playback";
        rearmCount++; rearmState = "pending"; rearmBusy = true;
        sendRearm(exit, dev, cfg, p, inter, 1);
        return true;
    }

    private static void sendRearm(final boolean exit, final Object dev, Object cfg, final Profile p, final long inter, final int stage) {
        final int myAttempt = attempt, mySeq = ++writeSeq;
        final long r = stage == 1 ? inter : p.r;
        try {
            Object next = build(cfg, p.q, (int) r);
            a2dp.getClass().getMethod("setCodecConfigPreference", BluetoothDevice.class, next.getClass()).invoke(a2dp, dev, next);
        } catch (Throwable t) {
            rearmBusy = false; rearmState = "failed:" + (t instanceof NoSuchMethodException ? "api_not_exposed" : "refused");
            evaluate(exit); plan(false);
            return;
        }
        writes++; lastWriteInPlayback = playbackActive;
        sentQ = p.q; sentR = r; sentAt = SystemClock.uptimeMillis();
        publish(exit, "rearm", stage == 1 ? "intermediate_sent" : "requested_sent", -1);
        handler.postDelayed(() -> rearmReadback(exit, myAttempt, mySeq, p, inter, stage), READBACK_MS);
    }

    private static void rearmReadback(boolean exit, int myAttempt, int mySeq, Profile p, long inter, int stage) {
        if (myAttempt != attempt || mySeq != writeSeq) { stale++; return; }       /* another link or write since */
        Object after = ctxDev == null ? null : codecConfig(ctxDev);
        if (after == null || ctxKey == null || !ctxKey.startsWith(num(after, "getCodecType") + "|")) {
            rearmBusy = false; rearmState = "failed:context_changed"; evaluate(exit); plan(false); return;
        }
        readQ = readQuality(after); readR = num(after, "getSampleRate");
        if (stage == 1) {
            rearmState = readR == inter ? "intermediate_applied" : "failed:intermediate_not_kept";
            if (readQ == p.q && readR == p.r) { rearmBusy = false; evaluate(exit); plan(false); return; }   /* nothing moved */
            if (writes < MAX_WRITES) {
                /* V66 test35: dwell at the intermediate rate before restoring it. Field 02.12
                 * (test34): 96 kHz held ~1.5 s, then 192 kHz was written; the stack read 192 yet the
                 * player's chain did not. The manual 96 -> 192 that worked on 30.11 had seconds
                 * between the steps: give the platform time to re-open the A2DP output at 96 kHz,
                 * so the second change is a real change for it, not one merged with the first. */
                final String stage1 = rearmState;
                rearmState = "intermediate_dwell";
                republish();
                final Object cfgNow = after;
                handler.postDelayed(() -> {
                    if (myAttempt != attempt || mySeq != writeSeq || !rearmBusy) { stale++; return; }
                    /* the requested pair is restored even if the music stopped meanwhile: the link
                     * must never be left at the intermediate rate */
                    rearmState = stage1;
                    sendRearm(exit, ctxDev, cfgNow, p, inter, 2);
                }, REARM_DWELL_MS);
                return;
            }
            rearmBusy = false; evaluate(exit); plan(false); return;
        }
        rearmBusy = false;
        if (readQ == p.q && readR == p.r) {
            if ("intermediate_applied".equals(rearmState)) rearmState = "success";
            else rearmState = "requested_restored";
            activatedInPlayback = true;
            terminal = "applied"; reason = "activated_during_playback"; checks = 0; verifyArmed = false;
            setAxisVerdicts(p, readQ, readR);
            publish(exit, terminal, reason, 0);
        } else {
            rearmState = "failed:requested_not_restored";
            terminal = null; reason = "rearm_not_restored";
            evaluate(exit);
        }
        plan(false);
    }

    /* V66 test30r: the quality+rate pairs of this attempt, as facts: requested, the best candidate,
     * the pair kept (none until one is), the pairs written and not kept, and the pairs a fallback
     * never wrote. A fallback (rate_first) is reported as one, never as "the maximum pair". */
    static String pairText(Profile p) { return p.q + "@" + rateText(p.r); }
    private static String wantText() {
        if (want == Q_MAX) return "max";
        if (want == 0) return "keep";
        if (want == 1000) return "990";
        if (want == 1001) return "660";
        if (want == 1002) return "330";
        if (want == 1003) return "abr";
        return "invalid";
    }
    private static String pairs() {
        if (profiles.isEmpty()) return "";
        boolean keptNow = terminal != null && kept(terminal);
        java.util.List<String> failed = new java.util.ArrayList<>(), untested = new java.util.ArrayList<>();
        for (int i = 0; i < profiles.size(); i++) {
            if (keptNow && i == prof) continue;
            String t = pairText(profiles.get(i));
            if (tried.get(i)) { if (terminal != null || i < prof) failed.add(t); }
            /* Untested only means something once a fallback was used or nothing was kept: the best
             * pair kept at once leaves nothing that a fallback skipped. */
            else if (terminal != null && i >= prof && !(keptNow && prof == 0)) untested.add(t);
        }
        return "\npair_requested=" + wantText() + "@" + rReq
            + "\npair_best=" + pairText(profiles.get(0))
            + "\npair_final=" + (keptNow ? pairText(profiles.get(Math.min(prof, profiles.size() - 1))) : "none")
            + "\npairs_failed=" + (failed.isEmpty() ? "none" : String.join(",", failed))
            + "\npairs_untested=" + (untested.isEmpty() ? "none" : String.join(",", untested))
            + "\nfallback_policy=" + ((isMaxQ() || isMaxR()) && profiles.size() > 1 ? "rate_first" : "none")
            + "\njoint_caps=not_exposed";
    }

    /* V66 test31: one aggregate for the whole request, kept apart from the per-axis verdicts.
     *   full     every requested axis reads back its BEST candidate (the max, or the fixed value;
     *            LHDC ABR counts as the quality maximum, test43)
     *   partial  something was kept, but at least one requested axis is below its best candidate
     *            (bounded fallback, kept_current, lower_than_max) or could not be targeted
     *            (unknown LHDC encoding, unreadable or missing rate list, unsupported rate)
     *   failed   not_kept, refused or conflict
     *   skipped  nothing could be written at all (not_exposed, unknown, unsupported, not_applicable)
     *   pending  a write is out, or no terminal outcome yet
     * A sent value that reads back (q_match=matched) is not a candidate match: the candidate
     * match compares the readback with the best candidate of the axis. */
    static String grade() {
        if (terminal == null) return attempt == 0 ? "none" : "pending";
        if ("not_kept".equals(terminal) || "refused".equals(terminal) || "conflict".equals(terminal)) return "failed";
        if (!kept(terminal)) return "skipped";
        String q = candMatch(qReq, qPre, readQ, true), r = candMatch(rReq, rPre, readR, false);
        if ("0".equals(q) || "0".equals(r)) return "partial";
        return "full";
    }

    /* 1 = the axis reads back its best candidate, 0 = it does not (or could not be targeted),
     * n/a = the axis was not requested. */
    static String candMatch(String req, String pre, long read, boolean quality) {
        if ("keep".equals(req) || "not_requested".equals(pre) || profiles.isEmpty()) return "n/a";
        if (!pre.isEmpty()) return "0";                       /* requested but not targetable */
        long best = quality ? profiles.get(0).q : profiles.get(0).r;
        if (quality && read != best && lhdcAbrAtMax(read)) return "1";   /* LHDC ABR under Maximum */
        return read == best ? "1" : "0";
    }

    /* Where "retained" was proven: session = rechecked later on the link that was written;
     * reconnect = proven on a link that came up again (a new attempt after a connection
     * event); otherwise unchecked, or no after a conflict. Nothing carries over a reboot. */
    private static String retainedScope() {
        if ("conflict".equals(terminal)) return "no";
        if (!"retained".equals(terminal) && !"retained_lower".equals(terminal)) return "unchecked";
        return attempt > 1 && "connection".equals(ctxWhy) ? "reconnect" : "session";
    }

    private static String axis(String name, String req, long sent, long read, String verdict, boolean isRate) {
        String sentText = sent < 0 ? "none" : isRate ? rateText(sent) : String.valueOf(sent);
        String readText = read < 0 ? "unknown" : isRate ? rateText(read) : String.valueOf(read);
        String match = sent < 0 ? "not_written" : sent == read ? "matched" : "mismatched";
        Profile c = profiles.isEmpty() ? null : profiles.get(0);
        String cand = c == null ? "none" : isRate ? rateText(c.r) : String.valueOf(c.q);
        return "\n" + name + "_requested=" + req + "\n" + name + "_candidate=" + cand + "\n" + name + "_sent=" + sentText
            + "\n" + name + "_readback=" + readText + "\n" + name + "_match=" + match
            + "\n" + name + "_verdict=" + (!verdict.isEmpty() ? verdict : terminal == null ? "pending" : "unknown")
            + "\n" + name + "_candidate_match=" + (terminal == null ? "pending" : candMatch(req, isRate ? rPre : qPre, read, !isRate));
    }

    private static void publish(boolean exit, String st, String why, int rc) {
        String body = "outcome=" + (terminal == null ? "none" : terminal) + "\nreason=" + why
            + "\nattempt=" + attempt + "\ncodec=" + (codecLabel.isEmpty() ? "none" : codecLabel)
            + "\ncaps_rates=" + caps + "\ncaps_rates_list=" + (caps.isEmpty() || "unknown".equals(caps) ? "unknown" : rateList(Long.parseLong(caps)))
            + "\nprofile=" + (profiles.isEmpty() ? 0 : prof + 1) + "/" + profiles.size()
            + axis("q", qReq, sentQ, readQ, terminal == null && qVerdict.isEmpty() ? qPre : qVerdict, false)
            + axis("r", rReq, sentR, readR, terminal == null && rVerdict.isEmpty() ? rPre : rVerdict, true)
            + "\nretained=" + retainedScope()
            + "\ngrade=" + grade()
            + pairs()
            + "\nwrites=" + writes + "\ndrifts=" + drifts + "\nstale_readbacks=" + stale
            + (prevOutcome.isEmpty() ? "" : "\nprev_outcome=" + prevOutcome)
            + "\nquality=" + readQ + "\nrate=" + rateText(readR)
            + "\nuptime_s=" + (SystemClock.uptimeMillis() / 1000)
            + diagFields();
        if (exit && rc >= 0) { finish("result=" + st + "\n" + body, rc); return; }
        lastSt = st; lastWhy = why;
        state(st, body);
        ledger(st);
    }

    /* V66 test38: the audio framework's own view of the Bluetooth output (field 02.12: the stack
     * read LHDC V5 192 kHz while the A2DP output thread and the player's "audio device" were at
     * 48 kHz). AudioManager.getDevices(OUTPUTS): the A2DP device's sample rates are what the
     * audio side opens its output with, i.e. what a player such as Poweramp shows. Reflection, so
     * the host stubs need nothing; an empty list means "any" in the API. No name, no address. */
    static String finalA2dp() {
        String rates = "not_exposed";
        long max = -1;
        try {
            if (audioMgr != null) {
                Object[] devs = (Object[]) audioMgr.getClass().getMethod("getDevices", int.class).invoke(audioMgr, 2);
                for (Object d : devs) {
                    if (((Number) d.getClass().getMethod("getType").invoke(d)).intValue() != 8) continue;
                    int[] sr = (int[]) d.getClass().getMethod("getSampleRates").invoke(d);
                    StringBuilder b = new StringBuilder();
                    for (int r : sr) { if (b.length() > 0) b.append(','); b.append(r); if (r > max) max = r; }
                    rates = sr.length == 0 ? "any" : b.toString();
                    break;
                }
            }
        } catch (Throwable ignored) { }
        long nominal = -1;
        try { nominal = Long.parseLong(rateText(readR)); } catch (NumberFormatException ignored) { }
        String match = max < 0 || nominal < 0 ? "unknown" : (max >= nominal ? "1" : "0");
        return "\nfinal_a2dp_rate=" + (max > 0 ? Long.toString(max) : rates)
            + "\nfinal_a2dp_evidence=" + ("not_exposed".equals(rates) ? "not_exposed" : "audio_device_rates:" + rates)
            + "\nfinal_a2dp_match=" + match;
    }

    /* Additive, sanitized: counters, enums and monotonic seconds only - no device name or address,
     * no package, no track. Uptime values are seconds (as uptime_s). */
    private static String diagFields() {
        String scope = activatedInPlayback ? "final_a2dp_unverified" : "nominal_bluetooth_codec_pair";
        return "\nevent_registration=" + (registered ? (events ? "registered" : "failed") : "not_registered")
            + "\naudio_device_callback=" + (devCb ? "registered" : "not_registered")
            + "\nplayback_callback=" + (pbCb ? "available" : "not_exposed")
            + "\nplayback_active=" + (playbackActive ? 1 : 0)
            + "\nevents_connection_count=" + evConn + "\nevents_active_device_count=" + evActive
            + "\nevents_codec_count=" + evCodec + "\nevents_adapter_count=" + evAdapter
            + "\nevents_audio_device_count=" + evDevice + "\nevents_own_reopen_count=" + evEcho + "\nevents_playback_count=" + evPlayback
            + "\nlast_event_action=" + lastEventAction + "\nlast_event_uptime=" + lastEventUptime
            + "\nlast_eval_trigger=" + lastEvalTrigger + "\nlast_eval_uptime=" + lastEvalUptime
            + "\nfallback_count=" + fallbackCount + "\nfallback=" + (fallbackCount >= FALLBACK_MAX ? "exhausted" : "available")
            + "\nfollowups_remaining=" + followups
            + "\nschedule_mode=" + scheduleMode() + "\nnext_callback_reason=" + (tickPending || awaiting || rearmBusy ? nextReason : "none")
            + "\nrecurring_tick_scheduled=no"
            + "\nresult_scope=" + (terminal != null && kept(terminal) ? scope : "none")
            + "\nnominal_codec_rate=" + rateText(readR)
            + finalA2dp()
            + "\nsame_value_apply=skipped"
            + "\nactivated_during_playback=" + (activatedInPlayback ? 1 : 0)
            + "\nrearm_state=" + rearmState + "\nrearm_count=" + rearmCount
            + "\nrearm_allowed=" + rearmAllowed + "\nrearm_cause=" + rearmCause + "\ncalls_ended=" + callsEnded + "\nmode_source=" + modeSource
            + "\nannounce_state=" + announceState + "\nannounce_count=" + announceCount
            + "\nannounce_uptime=" + (announceAt < 0 ? -1 : announceAt / 1000) + "\nannounce_own_echo_count=" + evOwnAnnounce
            + "\nannounce_output_reopens=" + announceReopens
            + "\nlink_drops=" + linkDrops + "\nlink_guard=" + (linkGuard ? "adaptive" : "off") + "\nstack_restarts=" + stackRestarts
            + "\nq_encoding=" + (ldacIndexEnc ? "index" : "aosp");
    }

    /* The last 8 outcomes survive a watcher restart (a new max / 96 / 192 choice restarts it), so a
     * final green state no longer hides why the previous choice did nothing. One line per change. */
    private static void ledger(String st) {
        if (stateFile == null || !"watch".equals(mode)) return;
        if (!"rearm".equals(st) && (terminal == null || "sent".equals(st) || "pending".equals(st))) return;
        String key = attempt + "|" + st + "|" + terminal + "|" + rearmState + "|" + writes;
        if (key.equals(ledgerKey)) return;
        ledgerKey = key;
        String line = "u=" + (SystemClock.uptimeMillis() / 1000) + " t=" + lastEvalTrigger + " req=" + wantText() + "@" + rReq
            + " out=" + (terminal == null ? st : terminal) + " sent=" + (sentQ < 0 ? "none" : sentQ + "@" + rateText(sentR))
            + " read=" + readQ + "@" + rateText(readR) + " w=" + writes + " rearm=" + rearmState + " pb=" + (playbackActive ? 1 : 0);
        java.io.File f = new java.io.File(stateFile + ".ledger");
        java.util.List<String> lines = new java.util.ArrayList<>();
        try { if (f.exists()) lines.addAll(java.nio.file.Files.readAllLines(f.toPath())); } catch (Throwable ignored) { }
        lines.add(line);
        while (lines.size() > 8) lines.remove(0);
        java.io.File tmp = new java.io.File(stateFile + ".ledger.tmp");
        try (FileOutputStream o = new FileOutputStream(tmp)) {
            o.write((String.join("\n", lines) + "\n").getBytes("UTF-8"));
        } catch (Throwable t) { tmp.delete(); return; }
        if (!tmp.renameTo(f)) tmp.delete();
    }

    private static Object build(Object cfg, long cs1, int rate) throws Exception {
        Class<?> cc = cfg.getClass();
        int type = (int) num(cfg, "getCodecType");
        int bits = (int) num(cfg, "getBitsPerSample");
        int ch = (int) num(cfg, "getChannelMode");
        long c2 = num(cfg, "getCodecSpecific2"), c3 = num(cfg, "getCodecSpecific3"), c4 = num(cfg, "getCodecSpecific4");
        try {
            Class<?> bc = Class.forName("android.bluetooth.BluetoothCodecConfig$Builder");
            Object b = bc.getConstructor().newInstance();
            bc.getMethod("setCodecType", int.class).invoke(b, type);
            bc.getMethod("setCodecPriority", int.class).invoke(b, (int) PRIORITY_HIGHEST);
            bc.getMethod("setSampleRate", int.class).invoke(b, rate);
            bc.getMethod("setBitsPerSample", int.class).invoke(b, bits);
            bc.getMethod("setChannelMode", int.class).invoke(b, ch);
            bc.getMethod("setCodecSpecific1", long.class).invoke(b, cs1);
            bc.getMethod("setCodecSpecific2", long.class).invoke(b, c2);
            bc.getMethod("setCodecSpecific3", long.class).invoke(b, c3);
            bc.getMethod("setCodecSpecific4", long.class).invoke(b, c4);
            return bc.getMethod("build").invoke(b);
        } catch (ClassNotFoundException | NoSuchMethodException e) {
            Constructor<?> k = cc.getDeclaredConstructor(int.class, int.class, int.class, int.class, int.class,
                long.class, long.class, long.class, long.class);
            k.setAccessible(true);
            return k.newInstance(type, (int) PRIORITY_HIGHEST, rate, bits, ch, cs1, c2, c3, c4);
        }
    }

    private static Object call(Object o, String name) throws Exception {
        Method m = o.getClass().getMethod(name);
        return m.invoke(o);
    }

    private static long num(Object o, String name) {
        try { return ((Number) call(o, name)).longValue(); } catch (Throwable t) { return -1; }
    }

    private static void done(boolean exit, String msg, int rc) {
        if (exit) { finish(msg, rc); return; }
        int nl = msg.indexOf('\n');
        state(msg.substring(7, nl < 0 ? msg.length() : nl), nl < 0 ? "" : msg.substring(nl + 1));
    }

    private static void state(String s, String extra) {
        if (stateFile == null) return;
        java.io.File tmp = new java.io.File(stateFile + ".tmp");
        try (FileOutputStream f = new FileOutputStream(tmp)) {
            f.write(("state=" + s + "\nwant=" + (want == Q_MAX ? "max" : String.valueOf(want)) + "\nwant_rate=" + rateText(wantRate) + "\nevents=" + (events ? (eventsSeen ? "broadcast" : "broadcast_unverified") : "uptime")
                + (extra.isEmpty() ? "" : "\n" + extra) + "\nts=" + (System.currentTimeMillis() / 1000) + "\n").getBytes("UTF-8"));
            f.getFD().sync();
        } catch (Throwable ignored) { tmp.delete(); return; }
        if (!tmp.renameTo(new java.io.File(stateFile))) tmp.delete();
    }

    private static void finish(String msg, int rc) {
        out(msg);
        System.exit(rc);
    }

    private static void out(String s) {
        System.out.println(s);
        System.out.flush();
    }
}
