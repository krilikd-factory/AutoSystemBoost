package asb;

import android.bluetooth.BluetoothDevice;
import android.os.Handler;
import android.os.SystemClock;
import java.lang.reflect.*;
import java.util.*;

/* Drives the real BtCodec over a simulated A2DP stack: each scenario is one JVM run. */
public final class BtSim {
    public static final class Cfg {
        public int type, rate, bits = 2, ch = 2; public String name; public long c1, c2 = 0x11, c3 = 0x77, c4 = 0x5;
        public Cfg(int type, int prio, int rate, int bits, int ch, long c1, long c2, long c3, long c4) {
            this.type = type; this.rate = rate; this.bits = bits; this.ch = ch; this.c1 = c1; this.c2 = c2; this.c3 = c3; this.c4 = c4;
        }
        static Cfg of(String name, int type, int rate, long c1) { Cfg c = new Cfg(type, 0, rate, 2, 2, c1, 0x11, 0x77, 0x5); c.name = name; return c; }
        Cfg copy() { Cfg c = new Cfg(type, 0, rate, bits, ch, c1, c2, c3, c4); c.name = name; return c; }
        public int getCodecType() { return type; }
        public String getCodecName() { return name; }
        public int getSampleRate() { return rate; }
        public int getBitsPerSample() { return bits; }
        public int getChannelMode() { return ch; }
        public long getCodecSpecific1() { return c1; }
        public long getCodecSpecific2() { return c2; }
        public long getCodecSpecific3() { return c3; }
        public long getCodecSpecific4() { return c4; }
    }
    public static final class Status implements android.os.Parcelable {
        Cfg cfg; List<Cfg> caps;
        public Cfg getCodecConfig() { return cfg; }
        public List<Cfg> getCodecsSelectableCapabilities() { return caps; }
    }
    public static class A2dp {
        public BluetoothDevice dev = new BluetoothDevice(); public Cfg cur; public long sel = -1; public boolean capsNull = false; public long foreignSel = 0;
        public String policy = "accept"; public int writes; public final List<String> sent = new ArrayList<>();
        public BluetoothDevice getActiveDevice() { return dev; }
        public List<BluetoothDevice> getConnectedDevices() { return dev == null ? Collections.<BluetoothDevice>emptyList() : Collections.singletonList(dev); }
        public Status getCodecStatus(BluetoothDevice d) {
            if (d == null || d != dev || cur == null) return null;
            Status s = new Status(); s.cfg = cur;
            if (!capsNull) { s.caps = new ArrayList<>(); if (sel > 0) { Cfg c = cur.copy(); c.rate = (int) sel; s.caps.add(c); }
                if (foreignSel > 0) { Cfg f = Cfg.of("LDAC", cur.type == 4 ? 19 : 4, (int) foreignSel, 1000); s.caps.add(f); } }
            return s;
        }
    }
    public static final class A2dpSet extends A2dp {
        public void setCodecConfigPreference(BluetoothDevice d, Cfg c) {
            writes++;
            sent.add(Long.toHexString(c.c1) + "@" + c.rate + " t" + c.type + " b" + c.bits + " ch" + c.ch + " c2=" + c.c2 + " c3=" + c.c3 + " c4=" + c.c4);
            if ("security".equals(policy)) throw new SecurityException("BLUETOOTH_PRIVILEGED");
            if ("ignore".equals(policy)) return;
            if ("rate_only".equals(policy)) { cur.rate = c.rate; return; }
            if ("quality_only".equals(policy)) { cur.c1 = c.c1; return; }
            if ("no_192".equals(policy) && c.rate == 0x20) return;
            /* The best quality is refused only together with 192 kHz; each axis alone is fine. */
            if ("reject_only_high_192".equals(policy) && c.rate == 0x20 && (c.c1 == 0x8007 || c.c1 == 1000)) return;
            /* ColorOS 17 (field 01.12): takes AOSP 1000-1003, reports the 0-3 index back. */
            if ("index".equals(policy)) { Cfg n = c.copy(); n.name = cur.name; if (c.c1 >= 1000 && c.c1 <= 1003) n.c1 = c.c1 - 1000; cur = n; return; }
            Cfg n = c.copy(); n.name = cur.name; cur = n;
        }
    }

    static Field f(String n) throws Exception { Field x = BtCodec.class.getDeclaredField(n); x.setAccessible(true); return x; }
    static Object call(String n, Class<?>[] t, Object... a) throws Exception { Method m = BtCodec.class.getDeclaredMethod(n, t); m.setAccessible(true); return m.invoke(null, a); }
    static String stateFile;
    static A2dp a;
    /* The context the helper announces through: every broadcast recorded; "refuse" models a ROM
     * that does not let this process send it. */
    public static final class Ctx extends android.content.Context {
        public final List<android.content.Intent> sent = new ArrayList<>(); public final List<String> perms = new ArrayList<>(); public boolean refuse = false;
        public android.content.Intent registerReceiver(android.content.BroadcastReceiver r, android.content.IntentFilter f, String p, Handler h) { return null; }
        @Override public void sendBroadcast(android.content.Intent i, String perm) { if (refuse) throw new SecurityException("not_allowed_to_send"); sent.add(i); perms.add(perm); }
    }
    static Ctx ctx;
    static void players(int... ids) throws Exception { call("playersChanged", new Class<?>[] { int[].class }, (Object) ids); }
    static void expectAnnounced(String name, int n) { if (ctx.sent.size() != n) { System.out.println("FAIL " + name + ": broadcasts=" + ctx.sent.size() + " (want " + n + ")"); fails++; } }

    static void setup(A2dp x, String q, String r) throws Exception {
        a = x;
        f("handler").set(null, new Handler(null));
        f("a2dp").set(null, a);
        f("mode").set(null, "watch");
        ctx = new Ctx(); f("appCtx").set(null, ctx);
        f("want").setLong(null, (Long) call("quality", new Class<?>[] { String.class }, q));
        f("wantRate").setInt(null, (Integer) call("rate", new Class<?>[] { String.class }, r));
        stateFile = java.nio.file.Files.createTempFile("bt", ".state").toString();
        f("stateFile").set(null, stateFile);
        SystemClock.now = 1000;
    }
    static void start() throws Exception { call("tick", new Class<?>[0]); }
    /* The first-start rearm is off by default since the field 03.12 fade log; these scenarios test its mechanics. */
    static void rearmOn() throws Exception { f("rearmOnStart").setBoolean(null, true); }
    static void run(long ms) { Handler.runUntil(SystemClock.now + ms); }
    static void event(String action) throws Exception {
        f("eventsSeen").setBoolean(null, true); f("followups").setInt(null, 3);
        if (action != null && !action.endsWith("CODEC_CONFIG_CHANGED")) f("ctxLost").setBoolean(null, true);
        call("schedule", new Class<?>[] { long.class }, 1200L);
    }
    static void playback(boolean on) throws Exception { call("playbackChanged", new Class<?>[] { boolean.class }, on); }
    static void mode(int m) throws Exception { call("modeChanged", new Class<?>[] { int.class }, m); }
    static void audioDevice(boolean added) throws Exception { call("audioDevices", new Class<?>[] { boolean.class, boolean.class }, added, true); }
    /* A link drop as the platform shows it: while the headset is gone there is no active A2DP device
     * (the output re-opening after ASB's own codec write keeps it - E22). */
    static void linkDrop(Cfg back) throws Exception {
        BluetoothDevice same = a.dev; a.dev = null; audioDevice(false);
        a.dev = same; if (back != null) a.cur = back; audioDevice(true);
    }
    static void expectQueueEmpty(String name) throws Exception {
        if (Handler.pending() != 0) { System.out.println("FAIL " + name + ": callbacks still queued: " + Handler.pending()); fails++; }
        expect(name, "schedule_mode", "event_idle"); expect(name, "next_callback_reason", "none"); expect(name, "recurring_tick_scheduled", "no");
    }
    static List<String> ledgerLines() throws Exception {
        java.nio.file.Path l = java.nio.file.Paths.get(stateFile + ".ledger");
        return java.nio.file.Files.exists(l) ? java.nio.file.Files.readAllLines(l) : new ArrayList<String>();
    }
    static Map<String, String> st() throws Exception {
        Map<String, String> m = new LinkedHashMap<>();
        for (String l : java.nio.file.Files.readAllLines(java.nio.file.Paths.get(stateFile))) { int i = l.indexOf('='); if (i > 0) m.put(l.substring(0, i), l.substring(i + 1)); }
        return m;
    }
    static int fails = 0;
    static void expect(String name, String key, String want) throws Exception {
        String got = st().get(key);
        if (!want.equals(got)) { System.out.println("FAIL " + name + ": " + key + "=" + got + " (want " + want + ")"); fails++; }
    }
    static void expectWrites(String name, int n) { if (a.writes != n) { System.out.println("FAIL " + name + ": writes=" + a.writes + " (want " + n + ") sent=" + a.sent); fails++; } }

    static A2dp lhdc(int rate, long c1, long sel, String policy) { A2dp x = new A2dpSet(); x.cur = Cfg.of("LHDC V5", 19, rate, c1); x.sel = sel; x.policy = policy; return x; }
    static A2dp ldac(int rate, long c1, long sel, String policy) { A2dp x = new A2dpSet(); x.cur = Cfg.of("LDAC", 4, rate, c1); x.sel = sel; x.policy = policy; return x; }

    public static void main(String[] args) throws Exception {
        String sc = args[0];
        switch (sc) {
        case "F01_stack_keeps_0x8009": {   /* the owner's diag: LHDC/19, 0x8009, 96 kHz, mask 42, High asked */
            setup(lhdc(0x8, 0x8009, 0x2A, "ignore"), "990", "96"); start(); run(60000);
            expect(sc, "state", "not_kept"); expect(sc, "outcome", "not_kept"); expect(sc, "reason", "pair_not_kept_cause_unknown");
            expect(sc, "q_requested", "high"); expect(sc, "q_candidate", "32775"); expect(sc, "q_sent", "32775"); expect(sc, "q_readback", "32777");
            expect(sc, "q_match", "mismatched"); expect(sc, "q_verdict", "not_kept");
            expect(sc, "r_requested", "96000"); expect(sc, "r_readback", "96000"); expect(sc, "r_verdict", "already_active");
            expect(sc, "caps_rates", "42"); expect(sc, "caps_rates_list", "192000,96000,48000"); expect(sc, "retained", "unchecked");
            expectWrites(sc, 3);
            run(7200000); expectWrites(sc, 3); expect(sc, "state", "not_kept");   /* no retry storm over two hours */
            break; }
        case "F01_stack_accepts_0x8007": {
            setup(lhdc(0x8, 0x8009, 0x2A, "accept"), "990", "96"); start(); run(4000);
            expect(sc, "state", "applied"); expect(sc, "q_readback", "32775"); expect(sc, "q_match", "matched"); expect(sc, "q_verdict", "applied");
            expect(sc, "r_verdict", "already_active"); expect(sc, "retained", "unchecked"); expectWrites(sc, 1);
            run(130000); expect(sc, "state", "retained"); expect(sc, "retained", "session"); expect(sc, "grade", "full"); expect(sc, "q_candidate_match", "1"); expectWrites(sc, 1);
            break; }
        case "F02_max_48_to_192": {   /* the realme report: 48 kHz by default, 192 offered */
            setup(lhdc(0x2, 0x8009, 0x2A, "accept"), "max", "max"); start(); run(4000);
            expect(sc, "q_requested", "max"); expect(sc, "r_requested", "max"); expect(sc, "r_candidate", "192000"); expect(sc, "q_candidate", "32775");
            expect(sc, "r_sent", "192000"); expect(sc, "r_readback", "192000"); expect(sc, "r_verdict", "applied"); expect(sc, "q_verdict", "applied");
            expect(sc, "state", "applied"); expect(sc, "profile", "1/6"); expectWrites(sc, 1);
            if (!a.sent.get(0).equals("8007@32 t19 b2 ch2 c2=17 c3=119 c4=5")) { System.out.println("FAIL " + sc + ": the write changed other fields: " + a.sent); fails++; }
            break; }
        case "F02_max_192_not_kept": {
            setup(lhdc(0x2, 0x8009, 0x2A, "no_192"), "max", "max"); start(); run(60000);
            expect(sc, "state", "applied_lower"); expect(sc, "profile", "3/6");
            run(130000); expect(sc, "state", "retained_lower"); expect(sc, "retained", "session"); expect(sc, "grade", "partial"); expect(sc, "r_candidate_match", "0"); expect(sc, "r_readback", "96000"); expect(sc, "r_verdict", "lower_than_max");
            expect(sc, "q_verdict", "applied"); expectWrites(sc, 5);
            break; }
        case "F02_max_nothing_kept": {
            setup(lhdc(0x2, 0x8009, 0x2A, "ignore"), "max", "max"); start(); run(120000);
            expect(sc, "state", "not_kept"); expect(sc, "r_readback", "48000"); expect(sc, "r_verdict", "not_kept"); expectWrites(sc, 6);
            run(7200000); expectWrites(sc, 6);
            break; }
        case "F03_only_48": {
            setup(lhdc(0x2, 0x8009, 0x2, "accept"), "max", "max"); start(); run(4000);
            expect(sc, "r_candidate", "48000"); expect(sc, "r_verdict", "already_active"); expect(sc, "q_verdict", "applied"); expect(sc, "state", "applied");
            break; }
        case "F03_48_96": {
            setup(lhdc(0x2, 0x8009, 0xA, "accept"), "keep", "max"); start(); run(4000);
            expect(sc, "r_candidate", "96000"); expect(sc, "r_verdict", "applied"); expect(sc, "q_verdict", "not_requested");
            if (a.sent.toString().contains("@32 ")) { System.out.println("FAIL " + sc + ": 192 written without the capability"); fails++; }
            break; }
        case "F03_manual_192_not_offered": {
            setup(lhdc(0x2, 0x8009, 0xA, "accept"), "keep", "192"); start(); run(4000);
            expect(sc, "state", "unsupported"); expect(sc, "r_verdict", "unsupported"); expectWrites(sc, 0);
            break; }
        case "F03_caps_unreadable": {
            A2dp x = lhdc(0x2, 0x8009, -1, "accept"); x.capsNull = true; setup(x, "990", "max"); start(); run(4000);
            expect(sc, "caps_rates", "unknown"); expect(sc, "r_verdict", "caps_unknown"); expect(sc, "q_verdict", "applied"); expect(sc, "r_sent", "48000");
            break; }
        case "F03_caps_empty": {
            setup(lhdc(0x2, 0x8009, 0, "accept"), "keep", "max"); start(); run(4000);
            expect(sc, "state", "not_exposed"); expect(sc, "r_verdict", "caps_none"); expectWrites(sc, 0);
            break; }
        case "F03_caps_change_after_reconnect": {
            setup(lhdc(0x2, 0x8009, 0xA, "accept"), "keep", "max"); start(); run(4000);
            expect(sc, "r_readback", "96000"); expect(sc, "attempt", "1");
            a.sel = 0x2A; event("android.bluetooth.a2dp.profile.action.CONNECTION_STATE_CHANGED"); run(4000);
            expect(sc, "attempt", "2"); expect(sc, "r_candidate", "192000"); expect(sc, "r_readback", "192000"); expect(sc, "state", "applied");
            expect(sc, "prev_outcome", "applied");
            break; }
        case "F04_ldac_values": {
            String[] qs = { "990", "660", "330", "abr" }; long[] wantQ = { 1000, 1001, 1002, 1003 };
            for (int i = 0; i < qs.length; i++) {
                setup(ldac(0x8, 1003, 0xF, "accept"), qs[i], "keep"); f("attempt").setInt(null, 0); f("ctxLost").setBoolean(null, true); a.writes = 0;
                start(); run(4000);
                if (i == 3) { expect(sc + qs[i], "state", "already_active"); }
                else { expect(sc + qs[i], "q_sent", String.valueOf(wantQ[i])); expect(sc + qs[i], "state", "applied"); }
                expect(sc + qs[i], "q_candidate", String.valueOf(wantQ[i]));
                Handler.runUntil(SystemClock.now); android.os.Handler.delays.clear();
                f("handler").set(null, new Handler(null));
            }
            break; }
        case "F04_ldac_max": {
            setup(ldac(0x2, 1003, 0xF, "accept"), "max", "max"); start(); run(4000);
            expect(sc, "q_candidate", "1000"); expect(sc, "r_candidate", "96000"); expect(sc, "state", "applied"); expect(sc, "caps_rates_list", "96000,88200,48000,44100");
            if (a.sent.toString().contains("8007") || a.sent.toString().contains("@32 ")) { System.out.println("FAIL " + sc + ": LHDC values leaked into LDAC: " + a.sent); fails++; }
            break; }
        case "F04_lhdc_unknown_format": {
            setup(lhdc(0x8, 0x3, 0x2A, "accept"), "990", "keep"); start(); run(4000);
            expect(sc, "state", "unknown"); expect(sc, "q_verdict", "encoding_unknown"); expectWrites(sc, 0);
            break; }
        case "F05_rate_only": {
            setup(lhdc(0x2, 0x8009, 0x2A, "rate_only"), "990", "192"); start(); run(60000);
            expect(sc, "state", "not_kept"); expect(sc, "q_verdict", "not_kept"); expect(sc, "q_match", "mismatched");
            expect(sc, "r_verdict", "matched_in_unkept_pair"); expect(sc, "r_match", "matched");
            break; }
        case "F05_quality_only": {
            setup(lhdc(0x2, 0x8009, 0x2A, "quality_only"), "990", "192"); start(); run(60000);
            expect(sc, "state", "not_kept"); expect(sc, "r_verdict", "not_kept"); expect(sc, "q_verdict", "matched_in_unkept_pair");
            break; }
        case "F05_both_ignored": {
            setup(lhdc(0x2, 0x8009, 0x2A, "ignore"), "990", "192"); start(); run(60000);
            expect(sc, "q_verdict", "not_kept"); expect(sc, "r_verdict", "not_kept"); expect(sc, "q_match", "mismatched"); expect(sc, "r_match", "mismatched");
            break; }
        case "F05_already_active": {
            setup(lhdc(0x8, 0x8007, 0x2A, "accept"), "990", "96"); start(); run(4000);
            expect(sc, "state", "already_active"); expect(sc, "reason", "no_write_needed"); expect(sc, "q_verdict", "already_active");
            expect(sc, "r_verdict", "already_active"); expect(sc, "q_sent", "none"); expectWrites(sc, 0);
            break; }
        case "F06_codec_switch_while_pending": {
            setup(ldac(0x2, 1003, 0xF, "ignore"), "990", "keep"); start(); run(500);    /* write out, readback due at +1500 */
            a.cur = Cfg.of("LHDC V5", 19, 0x8, 0x8009); a.policy = "accept"; run(4000);
            expect(sc, "attempt", "2"); expect(sc, "prev_outcome", "cancelled:codec_changed"); expect(sc, "codec", "LHDC_V5/19"); expect(sc, "q_sent", "32775");
            expect(sc, "state", "applied");
            break; }
        case "F06_device_change": {
            setup(lhdc(0x8, 0x8009, 0x2A, "accept"), "990", "keep"); start(); run(4000);
            a.dev = new BluetoothDevice(); a.cur = Cfg.of("LHDC V5", 19, 0x8, 0x8009); event(null); run(4000);
            expect(sc, "attempt", "2"); expect(sc, "state", "applied"); expectWrites(sc, 2);
            break; }
        case "F06_late_readback": {
            setup(lhdc(0x8, 0x8009, 0x2A, "accept"), "990", "keep"); start(); run(100);
            a.cur = Cfg.of("LHDC V5", 19, 0x8, 0x8009);               /* reconnect: the stack is back at its default */
            event("android.bluetooth.a2dp.profile.action.CONNECTION_STATE_CHANGED"); run(6000);
            expect(sc, "attempt", "2"); expect(sc, "stale_readbacks", "1"); expect(sc, "state", "applied"); expect(sc, "prev_outcome", "cancelled:connection");
            break; }
        case "F06_external_override": {
            setup(lhdc(0x8, 0x8009, 0x2A, "accept"), "990", "keep"); start(); run(130000);
            expect(sc, "state", "retained"); expectWrites(sc, 1);
            a.cur.c1 = 0x8009; event("android.bluetooth.a2dp.profile.action.CODEC_CONFIG_CHANGED"); run(10000);
            expect(sc, "state", "retained"); expect(sc, "drifts", "1"); expectWrites(sc, 2);
            a.cur.c1 = 0x8006; event("android.bluetooth.a2dp.profile.action.CODEC_CONFIG_CHANGED"); run(10000);
            expect(sc, "state", "conflict"); expect(sc, "reason", "changed_outside_asb_twice"); expect(sc, "retained", "no"); expectWrites(sc, 2);
            run(7200000); expectWrites(sc, 2); expect(sc, "q_readback", "32774");
            break; }
        case "F06_disconnect": {
            setup(lhdc(0x8, 0x8009, 0x2A, "accept"), "990", "keep"); start(); run(4000);
            a.dev = null; run(130000); expect(sc, "state", "waiting_device"); int n = Handler.delays.size(); run(3600000);
            if (Handler.delays.size() - n > 13) { System.out.println("FAIL " + sc + ": polling after disconnect: " + (Handler.delays.size() - n)); fails++; }
            break; }
        case "F06_second_watcher": {
            setup(lhdc(0x8, 0x8009, 0x2A, "accept"), "990", "keep");
            boolean one = (Boolean) call("lock", new Class<?>[0]), two = (Boolean) call("lock", new Class<?>[0]);
            if (!one || two) { System.out.println("FAIL " + sc + ": lock " + one + "/" + two); fails++; }
            break; }
        case "F06_api_not_exposed": {
            A2dp x = new A2dp(); x.cur = Cfg.of("LHDC V5", 19, 0x8, 0x8009); x.sel = 0x2A; setup(x, "990", "keep"); start(); run(4000);
            expect(sc, "state", "not_exposed"); expect(sc, "reason", "api_not_exposed");
            break; }
        case "F06_refused": {
            setup(lhdc(0x8, 0x8009, 0x2A, "security"), "990", "keep"); start(); run(4000);
            expect(sc, "state", "refused"); expect(sc, "reason", "SecurityException:BLUETOOTH_PRIVILEGED"); run(7200000); expectWrites(sc, 1);
            break; }
        case "F06_aac_untouched": {
            A2dp x = new A2dpSet(); x.cur = Cfg.of("AAC", 2, 0x2, 0); x.sel = 0x3; setup(x, "max", "max"); start(); run(4000);
            expect(sc, "state", "not_applicable"); expectWrites(sc, 0);
            break; }
        case "F17_field_high_to_abr_192": {   /* the owner's V66-test30 session: rate 192 kept, High not, ABR kept */
            /* test43 (owner): LHDC ABR under Maximum is the adaptive top (up to 1000 kbps on V5,
             * above High 900), not a degraded Maximum: High is still tried first. */
            setup(lhdc(0x2, 0x8009, 0x2A, "rate_only"), "max", "max"); start(); run(20000);
            expect(sc, "state", "applied_lower"); expect(sc, "profile", "2/6"); expectWrites(sc, 3);
            expect(sc, "q_requested", "max"); expect(sc, "q_candidate", "32775"); expect(sc, "q_sent", "32777"); expect(sc, "q_readback", "32777");
            expect(sc, "q_match", "matched"); expect(sc, "q_candidate_match", "1"); expect(sc, "q_verdict", "adaptive_max");
            expect(sc, "r_candidate", "192000"); expect(sc, "r_sent", "192000"); expect(sc, "r_readback", "192000"); expect(sc, "r_verdict", "applied"); expect(sc, "r_candidate_match", "1");
            expect(sc, "grade", "full"); expect(sc, "drifts", "0"); expect(sc, "stale_readbacks", "0");
            run(130000); expect(sc, "state", "retained_lower"); expect(sc, "retained", "session"); expect(sc, "grade", "full"); expectWrites(sc, 3);
            break; }
        case "F18_high_already_active": {
            setup(lhdc(0x20, 0x8007, 0x2A, "accept"), "max", "max"); start(); run(4000);
            expect(sc, "state", "already_active"); expect(sc, "grade", "full"); expect(sc, "q_candidate_match", "1"); expect(sc, "r_candidate_match", "1"); expectWrites(sc, 0);
            break; }
        case "F05_foreign_caps": {   /* only another codec lists 192 kHz: never borrowed */
            A2dp x = lhdc(0x2, 0x8009, 0, "accept"); x.foreignSel = 0x2A; setup(x, "max", "max"); start(); run(4000);
            expect(sc, "r_verdict", "caps_none"); expect(sc, "r_sent", "48000"); expect(sc, "q_verdict", "applied"); expect(sc, "grade", "partial");
            if (a.sent.toString().contains("@32 ")) { System.out.println("FAIL " + sc + ": a foreign codec's 192 kHz was used: " + a.sent); fails++; }
            break; }
        case "F09_event_storm": {   /* 60 broadcasts around a write: one pipeline, bounded writes, the readback survives */
            setup(lhdc(0x8, 0x8009, 0x2A, "ignore"), "990", "keep"); start();
            for (int i = 0; i < 60; i++) { event("android.bluetooth.a2dp.profile.action.CODEC_CONFIG_CHANGED"); run(250); }
            run(60000);
            expect(sc, "state", "not_kept"); expectWrites(sc, 3);
            if (Handler.pending() > 3) { System.out.println("FAIL " + sc + ": queued callbacks grow: " + Handler.pending()); fails++; }
            run(7200000); expectWrites(sc, 3);
            break; }
        case "F08_reconnect_scope": {
            setup(lhdc(0x8, 0x8009, 0x2A, "accept"), "990", "keep"); start(); run(130000);
            expect(sc, "retained", "session");
            a.cur = Cfg.of("LHDC V5", 19, 0x8, 0x8009); event("android.bluetooth.a2dp.profile.action.CONNECTION_STATE_CHANGED"); run(1300);
            expect(sc, "retained", "unchecked"); expect(sc, "attempt", "2");          /* the old proof is not carried over */
            run(130000); expect(sc, "retained", "reconnect"); expectWrites(sc, 2);
            break; }
        case "F19_reject_only_high_192": {   /* High+192 refused, High+96 and ABR+192 accepted: the fallback is told, not called the maximum */
            setup(lhdc(0x2, 0x8009, 0x2A, "reject_only_high_192"), "max", "max"); start(); run(20000);
            expect(sc, "state", "applied_lower"); expect(sc, "profile", "2/6"); expectWrites(sc, 3); expect(sc, "grade", "full"); expect(sc, "q_verdict", "adaptive_max");
            expect(sc, "pair_requested", "max@max"); expect(sc, "pair_best", "32775@192000"); expect(sc, "pair_final", "32777@192000");
            expect(sc, "pairs_failed", "32775@192000"); expect(sc, "pairs_untested", "32775@96000,32777@96000,32775@48000,32777@48000");
            expect(sc, "fallback_policy", "rate_first"); expect(sc, "joint_caps", "not_exposed");
            if (a.sent.toString().contains("8007@8 ")) { System.out.println("FAIL " + sc + ": High+96 was written: " + a.sent); fails++; }
            break; }
        case "F20_high_192_accepted_then_reverted": {   /* kept, then the stack goes back to ABR twice: one re-apply, then conflict */
            setup(lhdc(0x2, 0x8009, 0x2A, "accept"), "max", "max"); start(); run(4000);
            expect(sc, "state", "applied"); expect(sc, "grade", "full"); expect(sc, "pair_final", "32775@192000"); expect(sc, "pairs_untested", "none");
            a.cur.c1 = 0x8009; run(130000); expectWrites(sc, 2);
            a.cur.c1 = 0x8009; run(130000);
            expect(sc, "state", "conflict"); expect(sc, "grade", "failed"); expectWrites(sc, 2);
            run(7200000); expectWrites(sc, 2);
            break; }
        case "F21_three_rates_budget": {   /* 192/96/48 offered, nothing kept: 48 stays in the model, the budget bounds the writes */
            setup(lhdc(0x2, 0x8009, 0x2A, "ignore"), "max", "max"); start(); run(120000);
            expect(sc, "state", "not_kept"); expect(sc, "profile", "3/6"); expectWrites(sc, 6);
            expect(sc, "pairs_failed", "32775@192000,32777@192000,32775@96000"); expect(sc, "pairs_untested", "32777@96000,32775@48000,32777@48000");
            expect(sc, "pair_final", "none"); expect(sc, "grade", "failed");
            break; }
        case "F22_manual_high_192_not_kept": {   /* a fixed High 900 + 192 kHz never turns into a Maximum fallback */
            setup(lhdc(0x2, 0x8009, 0x2A, "reject_only_high_192"), "990", "192"); start(); run(60000);
            expect(sc, "state", "not_kept"); expectWrites(sc, 3); expect(sc, "fallback_policy", "none");
            expect(sc, "pairs_failed", "32775@192000"); expect(sc, "pairs_untested", "none"); expect(sc, "pair_final", "none");
            if (a.sent.toString().contains("8009@")) { System.out.println("FAIL " + sc + ": a fixed request fell back to ABR: " + a.sent); fails++; }
            break; }
        case "F23_ldac_joint_rejection": {   /* the same matrix on LDAC: no LHDC 0x80xx value is ever written */
            setup(ldac(0x8, 1003, 0x2A, "reject_only_high_192"), "max", "max"); start(); run(20000);
            expect(sc, "state", "applied_lower"); expect(sc, "pair_best", "1000@192000"); expect(sc, "pair_final", "1003@192000");
            expect(sc, "pairs_failed", "1000@192000"); expect(sc, "grade", "partial"); expect(sc, "q_verdict", "kept_current"); expectWrites(sc, 3);
            for (String w : a.sent) if (w.startsWith("80")) { System.out.println("FAIL " + sc + ": an LHDC value went to LDAC: " + a.sent); fails++; }
            break; }
        case "F24_reconnect_without_broadcasts": {   /* no broadcast ever arrives: a reconnect seen on the uptime path starts over, nothing is carried */
            setup(lhdc(0x8, 0x8009, 0x2A, "accept"), "990", "keep"); start(); run(130000);
            expect(sc, "retained", "session"); expect(sc, "events", "uptime");
            BluetoothDevice d = a.dev; a.dev = null; run(400000); expect(sc, "state", "waiting_device");
            a.dev = d; a.cur = Cfg.of("LHDC V5", 19, 0x8, 0x8009); run(400000);
            expect(sc, "attempt", "2"); expect(sc, "events", "uptime");
            expect(sc, "retained", "reconnect");   /* proven by a later check of the NEW link, not carried over */
            break; }
        /* ---- V66 test31 event-first watcher and activation rearm ---- */
        case "E01_healthy_idle_queue_empty": {   /* BT-08/09/30: after the write and its one check, nothing is scheduled */
            setup(lhdc(0x2, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true); f("devCb").setBoolean(null, true);
            start(); run(4000); expect(sc, "state", "applied"); expect(sc, "last_eval_trigger", "boot_initial");
            run(130000); expect(sc, "state", "retained"); expectQueueEmpty(sc);
            int n = Handler.delays.size(); run(7200000);
            if (Handler.delays.size() != n) { System.out.println("FAIL " + sc + ": healthy idle scheduled " + (Handler.delays.size() - n) + " callbacks"); fails++; }
            expectWrites(sc, 1); expect(sc, "result_scope", "nominal_bluetooth_codec_pair"); expect(sc, "final_a2dp_rate", "not_exposed");
            break; }
        case "E02_nominal_192_playback_rearm": {   /* BT-31/34/37/40: the link already reads 192 (the "Maximum did nothing" case) */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true); f("devCb").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(4000); expect(sc, "state", "already_active"); expectWrites(sc, 0); expect(sc, "rearm_state", "not_needed");
            playback(true); run(10000);
            expectWrites(sc, 2);
            if (!a.sent.get(0).startsWith("8009@8 ") || !a.sent.get(1).startsWith("8009@32 ")) { System.out.println("FAIL " + sc + ": rearm sequence " + a.sent); fails++; }
            expect(sc, "state", "applied"); expect(sc, "reason", "activated_during_playback"); expect(sc, "rearm_state", "success");
            expect(sc, "rearm_count", "1"); expect(sc, "r_readback", "192000"); expect(sc, "q_readback", "32777"); expect(sc, "pair_final", "32777@192000");
            expect(sc, "result_scope", "final_a2dp_unverified"); expect(sc, "activated_during_playback", "1"); expect(sc, "last_eval_trigger", "playback");
            run(130000); expect(sc, "state", "retained");
            playback(false); run(2000); playback(true); run(60000); playback(false); playback(true); run(60000);
            expectWrites(sc, 2);                                              /* no rearm on every track or pause */
            run(200000); expectQueueEmpty(sc);
            List<String> l = ledgerLines();
            if (l.size() < 3 || !l.toString().contains("rearm=intermediate_applied") || !l.toString().contains("rearm=success")) { System.out.println("FAIL " + sc + ": ledger " + l); fails++; }
            if (l.toString().matches(".*([0-9A-F]{2}:){5}.*")) { System.out.println("FAIL " + sc + ": ledger carries an address"); fails++; }
            break; }
        case "E03_max_nominal_best_rearm": {   /* BT-32: Maximum on a link already at its best pair is not a silent no-op */
            setup(lhdc(0x20, 0x8007, 0x2A, "accept"), "max", "max"); f("events").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(4000); expect(sc, "state", "already_active"); expectWrites(sc, 0);
            playback(true); run(10000); expectWrites(sc, 2); expect(sc, "rearm_state", "success"); expect(sc, "pair_final", "32775@192000");
            break; }
        case "E04_boot_write_then_playback": {   /* the auto case: 48 -> 192 written before any playback, then music starts */
            setup(lhdc(0x2, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(4000); expect(sc, "state", "applied"); expect(sc, "activated_during_playback", "0"); expectWrites(sc, 1);
            playback(true); run(10000); expectWrites(sc, 3); expect(sc, "rearm_state", "success"); expect(sc, "activated_during_playback", "1");
            break; }
        case "E05_write_during_playback_no_rearm": {   /* the manual 96 -> 192 case: a value-changing write while music plays */
            setup(lhdc(0x8, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true); f("playbackActive").setBoolean(null, true);
            start(); run(4000); expect(sc, "state", "applied"); expect(sc, "activated_during_playback", "1"); expectWrites(sc, 1);
            playback(false); playback(true); run(10000); expectWrites(sc, 1); expect(sc, "rearm_state", "not_needed");
            break; }
        case "E06_no_96_no_rearm": {   /* BT-35: 96 kHz not offered - no blind write */
            setup(lhdc(0x20, 0x8009, 0x22, "accept"), "abr", "192"); f("events").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(4000); playback(true); run(10000); expectWrites(sc, 0); expect(sc, "rearm_state", "not_possible_96_not_exposed");
            expect(sc, "state", "already_active");
            break; }
        case "E07_rearm_interrupted": {   /* BT-36: a reconnect while the 96 kHz step is out */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(4000); playback(true); run(1300);                   /* intermediate write out, readback due */
            expectWrites(sc, 1); BluetoothDevice nd = new BluetoothDevice(); a.dev = nd; a.cur = Cfg.of("LHDC V5", 19, 0x2, 0x8009);
            event("android.bluetooth.a2dp.profile.action.CONNECTION_STATE_CHANGED"); run(8000);
            expect(sc, "attempt", "2"); expect(sc, "r_readback", "192000");
            if (Integer.parseInt(st().get("stale_readbacks")) < 1) { System.out.println("FAIL " + sc + ": the old rearm readback was not dropped"); fails++; }
            if (a.sent.size() != 2 || !a.sent.get(1).startsWith("8009@32 ")) { System.out.println("FAIL " + sc + ": writes after the reconnect " + a.sent); fails++; }
            break; }
        case "E08_fallback_bounded_no_device": {   /* BT-01/12/13/14: no device, no event source: 6 checks, then nothing */
            A2dp x = lhdc(0x2, 0x8009, 0x2A, "accept"); x.dev = null; setup(x, "abr", "192");
            start(); run(7200000); expect(sc, "state", "waiting_device"); expectWrites(sc, 0);
            int n = 0; for (long d : Handler.delays) if (d == 300000) n++;
            if (n != 6) { System.out.println("FAIL " + sc + ": fallback checks " + n + " (want 6)"); fails++; }
            expect(sc, "fallback", "exhausted"); expect(sc, "schedule_mode", "waiting"); expect(sc, "next_callback_reason", "none");
            if (Handler.pending() != 0) { System.out.println("FAIL " + sc + ": still polling"); fails++; }
            break; }
        case "E09_device_callback_connection": {   /* BT-03: a headset after the watcher, told by the audio device callback */
            A2dp x = lhdc(0x2, 0x8009, 0x2A, "accept"); BluetoothDevice d = x.dev; x.dev = null; setup(x, "abr", "192"); f("devCb").setBoolean(null, true);
            start(); run(10000); expect(sc, "state", "waiting_device");
            if (Handler.pending() != 0) { System.out.println("FAIL " + sc + ": polls for a device despite the callback"); fails++; }
            a.dev = d; audioDevice(true); run(4000); expect(sc, "state", "applied"); expect(sc, "last_eval_trigger", "a2dp_output_added"); expectWrites(sc, 1);
            expect(sc, "events_audio_device_count", "1");
            break; }
        case "E10_playback_storm": {   /* BT-10/38: a burst of playback changes = one rearm at most */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(4000);
            for (int i = 0; i < 51; i++) { playback(i % 2 == 0); run(100); }   /* ends playing */
            run(60000); expectWrites(sc, 2); expect(sc, "rearm_count", "1");
            if (Handler.pending() > 2) { System.out.println("FAIL " + sc + ": queued callbacks grow: " + Handler.pending()); fails++; }
            break; }
        case "E16_rearm_again_after_call": {   /* field 02.12: 192 activated at the first track, lost after a headset call */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true); f("devCb").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(4000); playback(true); run(10000); expectWrites(sc, 2); expect(sc, "rearm_state", "success"); expect(sc, "rearm_cause", "first_playback");
            playback(false); run(2000);
            mode(2); playback(true); run(10000); expectWrites(sc, 2);          /* the call's own audio: nothing written */
            playback(false); mode(0); run(2000);
            expect(sc, "calls_ended", "1"); expect(sc, "rearm_allowed", "2"); expect(sc, "activated_during_playback", "0");
            expectWrites(sc, 2);                                              /* the call's end writes nothing by itself */
            playback(true); run(10000); expectWrites(sc, 4);
            if (!a.sent.get(2).startsWith("8009@8 ") || !a.sent.get(3).startsWith("8009@32 ")) { System.out.println("FAIL " + sc + ": second rearm " + a.sent); fails++; }
            expect(sc, "rearm_count", "2"); expect(sc, "rearm_state", "success"); expect(sc, "rearm_cause", "after_call"); expect(sc, "r_readback", "192000");
            playback(false); playback(true); run(60000); expectWrites(sc, 4);  /* still not on every track */
            run(200000); expectQueueEmpty(sc);
            break; }
        case "E17_calls_bounded_by_budget": {   /* many calls: the write budget and REARM_MAX bound the rearms */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(4000); playback(true); run(10000); expectWrites(sc, 2);
            for (int i = 0; i < 6; i++) { playback(false); mode(2); mode(0); run(2000); playback(true); run(10000); }
            if (a.writes > 6) { System.out.println("FAIL " + sc + ": writes " + a.writes + " beyond the budget"); fails++; }
            if (Integer.parseInt(st().get("rearm_count")) > 3) { System.out.println("FAIL " + sc + ": rearms " + st().get("rearm_count")); fails++; }
            expect(sc, "calls_ended", "6");
            break; }
        case "E18_call_before_any_activation": {   /* a call on a link that was never activated changes nothing */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(4000); mode(2); mode(0); run(2000); expectWrites(sc, 0); expect(sc, "rearm_allowed", "1");
            playback(true); run(10000); expectWrites(sc, 2); expect(sc, "rearm_count", "1"); expect(sc, "rearm_cause", "first_playback");
            break; }
        case "E19_rearm_dwells_at_96": {   /* test35: 96 kHz is held for seconds before 192 is restored, even if music stops */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(4000); playback(true); run(4000);
            expectWrites(sc, 1); expect(sc, "rearm_state", "intermediate_dwell");      /* still at 96 after ~2.5 s */
            playback(false); run(6000);
            expectWrites(sc, 2); expect(sc, "r_readback", "192000"); expect(sc, "rearm_state", "success");
            if (!a.sent.get(1).startsWith("8009@32 ")) { System.out.println("FAIL " + sc + ": not restored " + a.sent); fails++; }
            break; }
        case "E21_lower_quality_192_rearm": {   /* test40 field: max@max, High 900 at 192 refused, ABR at 192 kept before any playback */
            setup(lhdc(0x2, 0x8009, 0x2A, "reject_only_high_192"), "max", "max"); f("events").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(20000);
            expect(sc, "state", "applied_lower"); expect(sc, "profile", "2/6"); expectWrites(sc, 3); expect(sc, "activated_during_playback", "0");
            playback(true); run(10000);
            expectWrites(sc, 5);
            if (!a.sent.get(3).startsWith("8009@8 ") || !a.sent.get(4).startsWith("8009@32 ")) { System.out.println("FAIL " + sc + ": rearm sequence " + a.sent); fails++; }
            expect(sc, "rearm_state", "success"); expect(sc, "activated_during_playback", "1"); expect(sc, "pair_final", "32777@192000");
            expect(sc, "r_readback", "192000");
            playback(false); playback(true); run(60000); expectWrites(sc, 5);      /* once per connection, not per track */
            break; }
        case "E22_own_reopen_is_not_a_connection": {   /* field 03.12 (test42): each codec write re-opens the A2DP output */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true); f("devCb").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(4000); expect(sc, "state", "already_active"); expectWrites(sc, 0);
            playback(true); run(1300); expectWrites(sc, 1);                  /* the 96 kHz step is out */
            audioDevice(false); playback(false); audioDevice(true);          /* Android re-opens the output, the player pauses */
            run(3000); playback(true); run(6000);                            /* dwell over, 192 kHz restored */
            audioDevice(false); playback(false); audioDevice(true); run(2000); playback(true); run(60000);
            expect(sc, "attempt", "1"); expectWrites(sc, 2);
            if (a.sent.size() != 2 || !a.sent.get(0).startsWith("8009@8 ") || !a.sent.get(1).startsWith("8009@32 ")) { System.out.println("FAIL " + sc + ": writes " + a.sent); fails++; }
            expect(sc, "rearm_count", "1"); expect(sc, "rearm_state", "success"); expect(sc, "activated_during_playback", "1");
            expect(sc, "r_readback", "192000"); expect(sc, "events_own_reopen_count", "4");
            playback(false); playback(true); run(60000); playback(false); playback(true); run(60000);
            expectWrites(sc, 2); expect(sc, "attempt", "1");                 /* no loop: one rearm for this connection */
            break; }
        case "A01_later_player_is_told_the_codec": {   /* field 03.12 (test43): the write landed during one player, the next player saw no 192 kHz */
            setup(lhdc(0x2, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true); f("devCb").setBoolean(null, true);
            playback(true); players(10100); start(); run(30000);                 /* the first player is playing while the helper writes 192 kHz */
            expect(sc, "r_readback", "192000"); expect(sc, "activated_during_playback", "1"); expect(sc, "rearm_count", "0");
            int w = a.writes; expectAnnounced(sc, 1); expect(sc, "announce_count", "1"); expect(sc, "announce_state", "sent");
            android.content.Intent i0 = ctx.sent.get(0);
            Object st0 = i0.extras.get("android.bluetooth.extra.CODEC_STATUS");
            if (!"android.bluetooth.a2dp.profile.action.CODEC_CONFIG_CHANGED".equals(i0.getAction()) || !(st0 instanceof Status) || ((Status) st0).getCodecConfig().getSampleRate() != 0x20
                || i0.extras.get("android.bluetooth.device.extra.DEVICE") != a.dev || !"android.permission.BLUETOOTH_CONNECT".equals(ctx.perms.get(0)) || i0.flags != (0x04000000 | 0x01000000)) {
                System.out.println("FAIL " + sc + ": not the stack's own status broadcast: " + i0.getAction() + " " + i0.extras + " " + ctx.perms + " " + Integer.toHexString(i0.flags)); fails++; }
            playback(false); run(600000);                                         /* the first player stops; minutes pass */
            expectAnnounced(sc, 1);
            playback(true); players(10200); run(30000);                           /* a player that was not running during the write */
            expectAnnounced(sc, 2); expect(sc, "announce_count", "2");
            if (a.writes != w) { System.out.println("FAIL " + sc + ": telling a player wrote the codec: " + a.sent); fails++; }
            expect(sc, "rearm_count", "0"); expect(sc, "attempt", "1"); expect(sc, "r_readback", "192000");
            players(10200, 10300); run(30000); expectAnnounced(sc, 3);            /* another player joins while the music plays */
            players(10200, 10300); players(10300); run(30000); expectAnnounced(sc, 3);   /* the same players again: nothing */
            playback(false); playback(true); run(30000); expectAnnounced(sc, 4);  /* a pause and a new start: the player may be a new process */
            expectQueueEmpty(sc);
            break; }
        case "A02_announce_waits_for_the_helpers_own_writes": {   /* a start on a link still being written: one broadcast, after the verdict, the real status */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true); f("devCb").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(4000); expect(sc, "state", "already_active"); expectAnnounced(sc, 0);       /* nothing plays: nobody to tell */
            playback(true); players(10100); run(1600); expectAnnounced(sc, 0);                       /* the 96 kHz step of the rearm is out */
            run(30000);
            expect(sc, "rearm_state", "success"); expectWrites(sc, 2); expectAnnounced(sc, 1);
            if (((Status) ctx.sent.get(0).extras.get("android.bluetooth.extra.CODEC_STATUS")).getCodecConfig().getSampleRate() != 0x20) { System.out.println("FAIL " + sc + ": the intermediate rate was announced"); fails++; }
            run(300000); expectAnnounced(sc, 1); expectQueueEmpty(sc);          /* the one "is it kept" check, then nothing scheduled */
            break; }
        case "A03_announce_is_rate_limited_and_not_for_an_unkept_pair": {
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true);
            f("activatedInPlayback").setBoolean(null, true);
            start(); run(4000);
            playback(true); for (int k = 0; k < 20; k++) { players(10100 + k); run(100); }           /* a burst of players in two seconds */
            run(30000); expectAnnounced(sc, 1);
            for (int k = 0; k < 5; k++) { playback(false); playback(true); run(300); }
            run(30000); expectAnnounced(sc, 2);
            for (int k = 0; k < 10; k++) { players(20100 + k); run(1600); }                           /* one new player every 1.6 s: not one broadcast each */
            run(30000);
            if (ctx.sent.size() < 3 || ctx.sent.size() > 9) { System.out.println("FAIL " + sc + ": broadcasts closer than the gap: " + ctx.sent.size()); fails++; }
            playback(false); run(1000);
            /* a pair the link does not hold: there is nothing true to announce as "applied" */
            setup(lhdc(0x8, 0x8009, 0x2A, "ignore"), "990", "96"); f("events").setBoolean(null, true);
            playback(true); players(10100); start(); run(120000);
            expect(sc, "state", "not_kept"); expectAnnounced(sc, 0); expect(sc, "announce_state", "skipped:not_settled");
            if (Handler.pending() != 0) { System.out.println("FAIL " + sc + ": the announce keeps retrying: " + Handler.pending()); fails++; }
            /* during a call the players are not told (the call's own audio) */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true); f("activatedInPlayback").setBoolean(null, true);
            start(); run(4000); mode(2); playback(true); players(10100); run(30000); expectAnnounced(sc, 0);
            break; }
        case "A04_announce_refused_rearms_for_the_new_player": {   /* a ROM that does not let the helper send it: the bounded rearm instead */
            setup(lhdc(0x2, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true); f("devCb").setBoolean(null, true);
            ctx.refuse = true;
            playback(true); players(10100); start(); run(40000);
            expect(sc, "r_readback", "192000"); expectAnnounced(sc, 0);
            if (!st().get("announce_state").startsWith("failed:")) { System.out.println("FAIL " + sc + ": announce_state=" + st().get("announce_state")); fails++; }
            expect(sc, "rearm_cause", "announce_failed"); expect(sc, "rearm_state", "success"); expect(sc, "activated_during_playback", "1");
            int w1 = a.writes;
            for (int k = 0; k < 8; k++) { playback(false); run(5000); playback(true); players(10200 + k); run(40000); }
            int rc = Integer.parseInt(st().get("rearm_count"));                    /* REARM_MAX and the write budget both bound it */
            if (rc < 2 || rc > 3) { System.out.println("FAIL " + sc + ": rearm_count=" + rc); fails++; }
            expect(sc, "r_readback", "192000");
            if (a.writes > w1 + 4) { System.out.println("FAIL " + sc + ": unbounded rearms: " + a.writes + " writes after " + w1); fails++; }
            run(300000); expectQueueEmpty(sc);
            break; }
        case "A05_announce_answered_by_a_reopen_turns_itself_off": {   /* a ROM that re-opens the A2DP output on that broadcast: no loop */
            setup(lhdc(0x2, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true); f("devCb").setBoolean(null, true);
            playback(true); players(10100); start(); run(30000);
            expectAnnounced(sc, 1);
            int w = a.writes, seen = 0;                                            /* this ROM answers every such broadcast within a second */
            ctx.sent.clear(); playback(false); playback(true);
            for (int k = 0; k < 600; k++) {                                       /* five minutes of music */
                run(500);
                if (ctx.sent.size() > seen) { seen = ctx.sent.size(); run(400); audioDevice(false); playback(false); audioDevice(true); run(300); playback(true); }
            }
            expect(sc, "attempt", "1"); expect(sc, "announce_state", "disabled:output_reopened"); expect(sc, "announce_output_reopens", "2");
            if (ctx.sent.size() != 2 || a.writes != w) { System.out.println("FAIL " + sc + ": broadcasts=" + ctx.sent.size() + " writes " + w + "->" + a.writes); fails++; }
            expect(sc, "r_readback", "192000");
            run(300000); expectQueueEmpty(sc);
            /* one unrelated re-open near an announce does not turn it off */
            setup(lhdc(0x2, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true); f("devCb").setBoolean(null, true);
            f("announceReopens").setInt(null, 0); f("announceOff").setBoolean(null, false);
            playback(true); players(10100); start(); run(30000); expectAnnounced(sc, 1);
            playback(false); playback(true); run(1700); audioDevice(false); audioDevice(true); run(30000);
            playback(false); playback(true); run(30000);
            if (ctx.sent.size() < 3) { System.out.println("FAIL " + sc + ": one re-open turned the announce off: " + ctx.sent.size()); fails++; }
            break; }
        case "S01_as_shell_drops_to_2000": {   /* the log sender: one command as the shell uid, output and exit code passed through */
            java.io.PrintStream real = System.out; java.io.ByteArrayOutputStream cap = new java.io.ByteArrayOutputStream();
            System.setOut(new java.io.PrintStream(cap, true));
            int rc = BtCodec.asShell(new String[] { "as-shell", "sh", "-c", "echo started; echo problem >&2; exit 3" });
            System.setOut(real);
            String o = cap.toString();
            if (rc != 3) { System.out.println("FAIL " + sc + ": rc=" + rc); fails++; }
            if (!o.startsWith("as_shell=2000\n") || !o.contains("started\n") || !o.contains("problem\n")) { System.out.println("FAIL " + sc + ": output=" + o); fails++; }
            if (!"gu".equals(android.system.Os.order) || android.system.Os.uid != 2000 || android.system.Os.gid != 2000) { System.out.println("FAIL " + sc + ": ids " + android.system.Os.order + " " + android.system.Os.uid + ":" + android.system.Os.gid); fails++; }
            break; }
        case "S02_as_shell_refused_runs_nothing": {   /* the uid did not change: the command must not run as root */
            android.system.Os.refuse = true;
            java.io.File mark = java.io.File.createTempFile("asb_as_shell", ".ran"); mark.delete();
            java.io.PrintStream real = System.out; java.io.ByteArrayOutputStream cap = new java.io.ByteArrayOutputStream();
            System.setOut(new java.io.PrintStream(cap, true));
            int rc = BtCodec.asShell(new String[] { "as-shell", "sh", "-c", ": > '" + mark.getPath() + "'" });
            System.setOut(real);
            if (rc != 70 || !cap.toString().contains("as_shell=failed") || cap.toString().contains("as_shell=2000")) { System.out.println("FAIL " + sc + ": rc=" + rc + " output=" + cap); fails++; }
            if (mark.exists()) { mark.delete(); System.out.println("FAIL " + sc + ": the command ran although the uid did not change"); fails++; }
            break; }
        case "E23_real_disconnect_in_the_echo_window": {   /* the headset really goes away right after a write: a new connection */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true); f("devCb").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(4000); playback(true); run(1300); expectWrites(sc, 1);
            BluetoothDevice same = a.dev; a.dev = null;
            audioDevice(false); playback(false); run(3000);
            a.dev = same; audioDevice(true); run(20000);
            expect(sc, "attempt", "2"); expect(sc, "r_readback", "192000"); expect(sc, "events_own_reopen_count", "0");
            break; }
        case "E20_final_rate_from_audio_device": {   /* test38: the audio side's A2DP device rate, as a player sees it */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true);
            start(); run(4000); expect(sc, "final_a2dp_rate", "not_exposed"); expect(sc, "final_a2dp_match", "unknown");
            f("audioMgr").set(null, new FakeAm(48000)); playback(true); run(10000);
            expect(sc, "final_a2dp_rate", "48000"); expect(sc, "final_a2dp_evidence", "audio_device_rates:48000"); expect(sc, "final_a2dp_match", "0");
            f("audioMgr").set(null, new FakeAm(48000, 96000, 192000)); playback(false); run(1000);
            expect(sc, "final_a2dp_rate", "192000"); expect(sc, "final_a2dp_match", "1");
            break; }
        case "E15_playback_stop_published": {   /* field log 16729: playback_active stayed 1 after the music stopped */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true);
            start(); run(4000); playback(true); run(10000); expect(sc, "playback_active", "1");
            run(600000); int w = a.writes, l = ledgerLines().size(), q = Handler.pending();
            playback(false); expect(sc, "playback_active", "0");             /* published at once, nothing evaluated */
            if (Handler.pending() != q) { System.out.println("FAIL " + sc + ": a stop scheduled work: " + Handler.pending() + " (was " + q + ")"); fails++; }
            run(60000); expectWrites(sc, w); expect(sc, "playback_active", "0");
            if (ledgerLines().size() != l) { System.out.println("FAIL " + sc + ": a stop wrote a ledger line"); fails++; }
            break; }
        case "E11_rearm_then_outside_changes": {   /* BT-17/38: the existing conflict rule still ends it */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(4000); playback(true); run(10000); expectWrites(sc, 2);
            a.cur.rate = 0x2; event("android.bluetooth.a2dp.profile.action.CODEC_CONFIG_CHANGED"); run(10000); expectWrites(sc, 3);
            a.cur.rate = 0x2; event("android.bluetooth.a2dp.profile.action.CODEC_CONFIG_CHANGED"); run(10000);
            expect(sc, "state", "conflict"); expectWrites(sc, 3); run(7200000); expectWrites(sc, 3);
            break; }
        case "E12_rearm_budget": {   /* the rearm never takes the last writes of the budget */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(4000); f("writes").setInt(null, 5); playback(true); run(10000);
            expectWrites(sc, 0); expect(sc, "rearm_state", "skipped_write_budget");
            break; }
        case "E13_rearm_intermediate_refused": {   /* the stack keeps 192 and ignores 96: no loop, no second rearm */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true);
            rearmOn();                                                        /* the first-start rearm, opted in */
            start(); run(4000); a.policy = "ignore"; playback(true); run(10000);
            expectWrites(sc, 1); expect(sc, "rearm_state", "failed:intermediate_not_kept"); expect(sc, "activated_during_playback", "0");
            playback(false); playback(true); run(60000); expectWrites(sc, 1);
            break; }
        case "E14_disconnect_pending_followups": {   /* BT-15/16: a disconnect while follow-ups are due */
            setup(lhdc(0x2, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true); f("devCb").setBoolean(null, true);
            start(); event("android.bluetooth.a2dp.profile.action.CONNECTION_STATE_CHANGED"); run(3000);
            a.dev = null; audioDevice(false); run(120000); expect(sc, "state", "waiting_device");
            if (Handler.pending() != 0) { System.out.println("FAIL " + sc + ": callbacks left after the disconnect"); fails++; }
            int w = a.writes; run(3600000); expectWrites(sc, w);
            break; }
        case "N01_first_start_on_192_link_writes_nothing": {   /* field 03.12 fade log: the DSP was at 192 kHz already, 96 -> 192 = two fades */
            setup(lhdc(0x20, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true); f("devCb").setBoolean(null, true);
            start(); run(4000); expect(sc, "state", "already_active"); expectWrites(sc, 0);
            playback(true); players(10100); run(30000);
            expectWrites(sc, 0); expect(sc, "rearm_state", "not_needed"); expect(sc, "rearm_count", "0"); expect(sc, "rearm_allowed", "0");
            expectAnnounced(sc, 1);                                               /* the player is told the codec instead */
            if (((Status) ctx.sent.get(0).extras.get("android.bluetooth.extra.CODEC_STATUS")).getCodecConfig().getSampleRate() != 0x20) { System.out.println("FAIL " + sc + ": not 192 kHz announced"); fails++; }
            playback(false); run(2000); playback(true); players(10200); run(30000); expectWrites(sc, 0);
            playback(false); mode(2); playback(true); run(5000); playback(false); mode(0); run(2000);   /* a call on the headset */
            playback(true); run(30000); expectWrites(sc, 0); expect(sc, "rearm_count", "0");
            expect(sc, "r_readback", "192000"); expect(sc, "attempt", "1");
            run(300000); expectQueueEmpty(sc);
            break; }
        case "N02_boot_write_then_first_start_no_second_write": {   /* 48 -> 192 written before the music: the start writes nothing more */
            setup(lhdc(0x2, 0x8009, 0x2A, "accept"), "abr", "192"); f("events").setBoolean(null, true); f("devCb").setBoolean(null, true);
            start(); run(4000); expect(sc, "state", "applied"); expectWrites(sc, 1);
            playback(true); players(10100); run(30000);
            expectWrites(sc, 1); expect(sc, "rearm_state", "not_needed"); expectAnnounced(sc, 1); expect(sc, "r_readback", "192000");
            for (int k = 0; k < 5; k++) { playback(false); run(3000); playback(true); players(10200 + k); run(20000); }
            expectWrites(sc, 1); expect(sc, "rearm_count", "0");
            break; }
        case "G01_ldac_index_encoding": {   /* field 01.12: LDAC reads 3 (= ABR); a 990 write reads back 0 */
            setup(ldac(0x8, 3, 0xF, "index"), "max", "max"); start(); run(60000);
            expect(sc, "q_encoding", "index"); expect(sc, "q_candidate", "1000"); expect(sc, "q_readback", "1000");
            expect(sc, "q_match", "matched"); expect(sc, "state", "applied"); expectWrites(sc, 1);
            run(130000); expect(sc, "state", "retained"); expectWrites(sc, 1);   /* no rewrite loop: each write restarts the stream */
            break; }
        case "G02_max_guard_after_drop": {   /* field 01.12: the link of the device at 990 drops: Maximum goes adaptive */
            setup(ldac(0x8, 1003, 0xF, "accept"), "max", "max"); f("devCb").setBoolean(null, true); start(); run(4000);
            expect(sc, "state", "applied"); expect(sc, "q_readback", "1000"); expect(sc, "link_guard", "off"); expectWrites(sc, 1);
            linkDrop(Cfg.of("LDAC", 4, 0x8, 1003)); run(6000);
            expect(sc, "attempt", "2"); expect(sc, "link_drops", "1"); expect(sc, "link_guard", "adaptive");
            expect(sc, "q_candidate", "1003"); expect(sc, "q_readback", "1003"); expect(sc, "r_readback", "96000"); expect(sc, "state", "already_active");
            expectWrites(sc, 1);
            linkDrop(null); run(6000);                                        /* stays adaptive, nothing rewritten */
            expect(sc, "link_guard", "adaptive"); expect(sc, "q_readback", "1003"); expectWrites(sc, 1);
            break; }
        case "G03_fixed_990_no_guard": {   /* an explicit 990 is the owner's choice: counted, not overridden */
            setup(ldac(0x8, 1003, 0xF, "accept"), "990", "keep"); f("devCb").setBoolean(null, true); start(); run(4000);
            linkDrop(Cfg.of("LDAC", 4, 0x8, 1003)); run(6000);
            expect(sc, "link_drops", "1"); expect(sc, "link_guard", "off"); expect(sc, "q_sent", "1000"); expect(sc, "q_readback", "1000"); expectWrites(sc, 2);
            break; }
        case "G04_drop_without_top_no_guard": {   /* the link never held 990: a drop says nothing about it */
            setup(ldac(0x8, 1003, 0xF, "rate_only"), "max", "max"); f("devCb").setBoolean(null, true); start(); run(60000);
            audioDevice(false); audioDevice(true); run(60000);
            expect(sc, "link_drops", "0"); expect(sc, "link_guard", "off"); expect(sc, "q_candidate", "1000");
            break; }
        case "G05_device_change_not_a_drop": {   /* another headset becomes active: not a drop of the first */
            setup(ldac(0x8, 1003, 0xF, "accept"), "max", "max"); f("devCb").setBoolean(null, true); start(); run(4000);
            a.dev = new BluetoothDevice(); a.cur = Cfg.of("LDAC", 4, 0x8, 1003); audioDevice(false); audioDevice(true); run(6000);
            expect(sc, "attempt", "2"); expect(sc, "link_drops", "0"); expect(sc, "link_guard", "off"); expect(sc, "q_readback", "1000");
            break; }
        case "G06_stack_restart_at_990": {   /* field 02.12: the Bluetooth process restarted while 990 played */
            setup(ldac(0x8, 1003, 0xF, "accept"), "max", "max"); f("devCb").setBoolean(null, true); start(); run(4000);
            expect(sc, "q_readback", "1000"); expect(sc, "link_guard", "off");
            call("profileLost", new Class<?>[0]); f("a2dp").set(null, a); a.cur = Cfg.of("LDAC", 4, 0x8, 1003); audioDevice(true); run(6000);
            expect(sc, "stack_restarts", "1"); expect(sc, "link_drops", "1"); expect(sc, "link_guard", "adaptive");
            expect(sc, "q_readback", "1003"); expectWrites(sc, 1);
            break; }
        case "G07_stack_restart_without_top": {   /* a restart while 990 was not active says nothing about 990 */
            setup(ldac(0x8, 1003, 0xF, "rate_only"), "max", "max"); f("devCb").setBoolean(null, true); start(); run(60000);
            call("profileLost", new Class<?>[0]); f("a2dp").set(null, a); audioDevice(true); run(60000);
            expect(sc, "stack_restarts", "1"); expect(sc, "link_drops", "0"); expect(sc, "link_guard", "off");
            break; }
        case "once_not_kept": {   /* the one-shot path exits with the terminal verdict */
            setup(lhdc(0x8, 0x8009, 0x2A, "ignore"), "990", "keep"); f("stateFile").set(null, null); f("mode").set(null, "apply");
            call("evaluate", new Class<?>[] { boolean.class }, true); run(60000);
            System.out.println("FAIL once did not exit"); System.exit(1);
            break; }
        default: System.out.println("FAIL unknown scenario " + sc); System.exit(1);
        }
        if (fails == 0) System.out.println("ok " + sc);
        System.exit(fails == 0 ? 0 : 1);
    }

    public static class FakeDev { final int[] r; FakeDev(int[] r) { this.r = r; } public int getType() { return 8; } public int[] getSampleRates() { return r; } }
    public static class FakeSpk { public int getType() { return 2; } public int[] getSampleRates() { return new int[] { 48000 }; } }
    public static class FakeAm { final Object[] d; FakeAm(int... r) { d = new Object[] { new FakeSpk(), new FakeDev(r) }; } public Object[] getDevices(int flags) { return d; } }
}
