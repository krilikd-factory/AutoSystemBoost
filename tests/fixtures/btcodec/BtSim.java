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
    public static final class Status {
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
            Cfg n = c.copy(); n.name = cur.name; cur = n;
        }
    }

    static Field f(String n) throws Exception { Field x = BtCodec.class.getDeclaredField(n); x.setAccessible(true); return x; }
    static Object call(String n, Class<?>[] t, Object... a) throws Exception { Method m = BtCodec.class.getDeclaredMethod(n, t); m.setAccessible(true); return m.invoke(null, a); }
    static String stateFile;
    static A2dp a;

    static void setup(A2dp x, String q, String r) throws Exception {
        a = x;
        f("handler").set(null, new Handler(null));
        f("a2dp").set(null, a);
        f("mode").set(null, "watch");
        f("want").setLong(null, (Long) call("quality", new Class<?>[] { String.class }, q));
        f("wantRate").setInt(null, (Integer) call("rate", new Class<?>[] { String.class }, r));
        stateFile = java.nio.file.Files.createTempFile("bt", ".state").toString();
        f("stateFile").set(null, stateFile);
        SystemClock.now = 1000;
    }
    static void start() throws Exception { call("tick", new Class<?>[0]); }
    static void run(long ms) { Handler.runUntil(SystemClock.now + ms); }
    static void event(String action) throws Exception {
        f("eventsSeen").setBoolean(null, true); f("followups").setInt(null, 3);
        if (action != null && !action.endsWith("CODEC_CONFIG_CHANGED")) f("ctxLost").setBoolean(null, true);
        call("schedule", new Class<?>[] { long.class }, 1200L);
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
            setup(lhdc(0x2, 0x8009, 0x2A, "rate_only"), "max", "max"); start(); run(20000);
            expect(sc, "state", "applied_lower"); expect(sc, "profile", "2/6"); expectWrites(sc, 3);
            expect(sc, "q_requested", "max"); expect(sc, "q_candidate", "32775"); expect(sc, "q_sent", "32777"); expect(sc, "q_readback", "32777");
            expect(sc, "q_match", "matched"); expect(sc, "q_candidate_match", "0"); expect(sc, "q_verdict", "kept_current");
            expect(sc, "r_candidate", "192000"); expect(sc, "r_sent", "192000"); expect(sc, "r_readback", "192000"); expect(sc, "r_verdict", "applied"); expect(sc, "r_candidate_match", "1");
            expect(sc, "grade", "partial"); expect(sc, "drifts", "0"); expect(sc, "stale_readbacks", "0");
            run(130000); expect(sc, "state", "retained_lower"); expect(sc, "retained", "session"); expect(sc, "grade", "partial"); expectWrites(sc, 3);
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
            expect(sc, "state", "applied_lower"); expect(sc, "profile", "2/6"); expectWrites(sc, 3); expect(sc, "grade", "partial");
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
            expect(sc, "pairs_failed", "1000@192000"); expect(sc, "grade", "partial"); expectWrites(sc, 3);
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
}
