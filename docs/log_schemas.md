# ASB Log Schemas

This document describes every file the ASB governor and logkit produce, what fields each schema version contains, and how the fields are derived. It exists so that:

1. Old session_history files can still be parsed after schema bumps.
2. Anyone (Claude, ChatGPT, you in six months) can understand what `bat_trust=2` or `limiter=vendor_clamp` actually means without reading the C source.
3. When a new field is added, this doc is the single place that records the schema delta.

## Files Produced

| File | Format | Producer | When |
|:--|:--|:--|:--|
| `/dev/.asb/state` | key=value text | C governor, every tick | Always while daemon running |
| `/dev/.asb/governor.log` | freeform text, ringbuffered | C governor | On significant events |
| `/dev/.asb/auto_battery_state` | `<active> <restore_idx>` | C governor | On auto-battery state change |
| `/data/adb/asb/session_history.jsonl` | JSON Lines, one session per line | C governor | On session end / profile change |
| `/data/adb/modules/AutoSystemBoost/runtime/session_stats.json` and `pstats_*.json` | JSON aggregate outcomes | C governor | Profile change, daemon shutdown |
| `/data/adb/asb/vendor_boot_counter` | one number | post-fs-data.sh, reset by service.sh | Boot fuse: boots that did not finish while a bind (LTPO, multimedia feedback) or the generated overlay was in place; 0 after every finished boot |
| `/data/adb/asb/vendor_overlay_blocked` | flag, or `boot_fuse counter=N fuse_max=N active=<ltpo,mmfeed,overlay>` | post-fs-data.sh when the boot fuse trips, `asb_overlay_guard.sh` (empty) | Present = no overlay and no binds until the next install. `vendor_mounts.log` has `action=boot counter=N fuse_max=N active=...` per counted boot and `action=skip reason=bootloop_protection` for the trip |
| `/data/adb/asb/ltpo_bind.base`, `mmfeed_bind.base` | `rom=<build properties>`, `sum=<cksum>-<size>` of the stock file | installer, bind owners | The ROM file the patched copy was made from. On a different ROM file the copy is not bound: `vendor_mounts.log` gets `action=ltpo_bind` / `mmfeed_bind` with `result=skipped reason=rom_changed` (`rom_unknown` for a copy without this record), then `result=restaged` after boot; the new copy is bound from the next boot |
| `/data/adb/asb/update_base.conf` | `#keys ...` line, then the settings snapshot as the installer left it | `asb_update_apply.sh prepare` | From an update until the first boot of the new version: `boot-carry` writes the settings changed in between to the new config, puts their number (or `failed`) into `carried_keys=` of `update_apply.state` and removes the file |
| `/data/adb/.asb_uninstall_boot` | boot id | uninstall.sh | The boot in which uninstall.sh last ran; its service.d copy uses it to leave that run's pending restores alone. Removed once everything is restored |
| `<logkit_dir>/perf_trace.txt` | pipe-delimited CSV | logkit shell | 1s sampling during capture |
| `<logkit_dir>/battery_trace.txt` | pipe-delimited CSV | logkit shell | 5s sampling during battery captures |
| `<logkit_dir>/status_watch.txt` | concatenated state JSON | logkit shell | 5s sampling |
| `<logkit_dir>/cap_verify.txt` | freeform text report | logkit shell | At capture finalize |
| `<logkit_dir>/cap_source_summary.txt` | text histogram | logkit shell | At capture finalize |
| `<logkit_dir>/phase_ledger.tsv` | tab-delimited phase intervals | full-day logkit shell | On phase transition and finalization |
| `<logkit_dir>/phase_summary.txt` | text table | full-day logkit shell | Hourly and final report |
| `<logkit_dir>/sampled_current_distribution.txt` | text table | full-day logkit shell | Hourly and final report |
| `<logkit_dir>/mobile_traffic_context.txt` | text table | full-day logkit shell | Hourly and final report |
| `<logkit_dir>/energy_model.txt` | `domain\|khz\|power\|cost`, or `unavailable` (fix179) | logkit shell, read-only from debugfs `energy_model` | Once at capture start |
| `<logkit_dir>/wake_sources.txt` → `# --- Wi-Fi multicast by app` | `uid (package): <batterystats line>` (fix179) | full-day logkit shell | Hourly with the batterystats snapshot |

---

## `session_history.jsonl` — current schema **v9**

One JSON object per line, appended on every session end (profile change, daemon restart, or session-ended event). File is capped at `SESSION_HISTORY_MAX` lines (oldest dropped first) and a 5 MiB hard limit.

It is not only an exported diagnostic: at governor startup, bounded battery-session history is read to derive conservative `bat_fast_idle_s` feedback. Schema-3 named profile backups therefore include it, together with `session_stats.json` and the per-profile `pstats_*.json` aggregate outcomes. Older schema-1/2 backups remain valid; they simply lack these optional files.

The `v` field declares the schema version. **Any consumer must read `v` first and reject lines with unknown versions** rather than assume field set.

### v9 fields

| Field | Type | Range / Domain | Meaning |
|:--|:--|:--|:--|
| `v` | int | `9` | Schema version. Bumped whenever any field is added, removed, or its meaning changes. |
| `ts` | string | `"YYYY-MM-DD HH:MM"` | Local-time session-end timestamp, minute resolution. |
| `profile` | string | `battery` \| `balanced` \| `performance` | Profile active for the session. |
| `mode` | string | `default` \| `burst` \| `stable` \| `auto` | `highload_mode` config setting at session end. |
| `end` | string | session-end reason | `new_session`, `profile_change`, `profile_drift_resync`, etc. The C call site for `session_history_append_ex()` passes this string. |
| `gaming` | int | ≥0 | Count of FSM `GAMING` state entries during session. |
| `sustained` | int | ≥0 | Count of `SUSTAINED` state entries. |
| `thermal` | int | ≥0 | Count of state transitions caused by thermal triggers. |
| `unreachable` | int | ≥0 | Count of ticks where the FSM target cap was not reached on sysfs (vendor clamp suspected). |
| `t_heavy` | long, seconds | ≥0 | Cumulative time in `HEAVY` state. |
| `t_gaming` | long, seconds | ≥0 | Cumulative time in `GAMING` state. |
| `t_sustained` | long, seconds | ≥0 | Cumulative time in `SUSTAINED` state. |
| `avg_gap` | int, kHz | ≥0 | Average gap between FSM-desired cap and sysfs-actual `scaling_max_freq` for policy0. Used to compute `cap_eff`. |
| `max_temp` | int, °C | typically 20-100 | Peak `cpu_max_c` reported by thermal subsystem during session. |
| `skin_max_temp` | int, °C | typically 20-50 | Peak skin temp (`sys_therm_X` exterior sensor). |
| `surface_max_temp` | int, °C | typically 20-55 | Peak `surface_hotspot = max(skin, board)`. |
| `board_max_temp` | int, °C | typically 20-55 | Peak board temperature. |
| `degraded` | int | 0 or 1 | Whether session ended with `ses_auto_degraded=1` (FSM forced degraded mode). |
| `temp_invalid_n` | int | ≥0 | Count of ticks where temp read returned a sentinel/invalid. |
| `temp_last_reason` | string | `ok`, `no_iface`, `out_of_range`, etc. | Last `temp_invalid_reason` observed. `ok` if all reads valid. |
| `t2s` | long, seconds | -1 if not reached, else ≥0 | Time-to-first-sustained from session start. |
| `t2th` | long, seconds | -1 or ≥0 | Time-to-first-thermal-trigger. |
| `t2g` | long, seconds | -1 or ≥0 | Time-to-first-gaming-state. |
| `eff` | int, 0-100 | Sustained efficiency score. Higher = stayed productive longer before SUSTAINED. |
| `recovery` | int | ≥0 | Count of recoveries from SUSTAINED back to active. |
| `sus_pct` | int, 0-100 | % of active time (heavy+gaming+sustained) spent in SUSTAINED. |
| `bat_deep` | long, seconds | ≥0 | Battery-profile-only: time in `DEEP_IDLE` state. |
| `bat_light` | long, seconds | ≥0 | Time in `LIGHT_IDLE` state. |
| `bat_mod` | long, seconds | ≥0 | Time in `MODERATE` state. |
| `bat_wake` | int | ≥0 | Number of `bat_wake_cycles` during session. |
| `bat_ttd` | long, seconds | -1 or ≥0 | Battery time-to-first-`DEEP_IDLE`. |
| `wake_screen` | int | ≥0 | Wake-ups while screen was on. |
| `wake_bg` | int | ≥0 | Wake-ups while screen was off (background). |
| `radio_ticks` | int | ≥0 | Ticks where cellular radio was active. |
| `idle_q` | int, 0-100 or -1 | Battery-profile-only **Idle Quality**: `bat_deep_pct - wake_penalty`. -1 if too-short session to compute. |
| `cap_eff` | int, 0-100 or -1 | Cap efficiency: `((target - avg_gap) / target) * 100`. -1 if no gaming entries. |
| `dur` | long, seconds | ≥0 | Session duration (now - ses_start_ts). |
| `intent` | string | `unknown`, `benchmark`, `idle`, `mixed`, `sleep_idle` | Inferred session intent. |
| `deg_age` | long, seconds | ≥0 | Age at which session was degraded (if it was). |
| `asb` | string | e.g. `V42`, `V41` | Module version writing this entry. |
| `learn_exempt` | int | 0 or 1 | 1 if session is BENCHMARK and should not feed into learning. |
| `hr_avg` | int, 0-100 or -1 | Average headroom % over session. |
| `hr_min` | int, 0-100 or -1 | Minimum headroom % observed. |
| `hr_b70` | int | ≥0 | Sample count where headroom < 70%. |
| `hr_b50` | int | ≥0 | Sample count where headroom < 50%. |
| `hr_n` | int | ≥0 | Total headroom samples taken. |
| `limiter` | string | `none`, `reachable`, `vendor_clamp`, `thermal`, `mixed` | What limited the session — classifier verdict. |
| `reach` | int, 0-100 or -1 | Reachability score = `(cap_eff + hr_avg) / 2`. |
| `bat_reason` | string | `none`, `wake_noise`, `screen_on`, `no_settle` | Battery-profile failure cause when `idle_q` is low. |
| `conf` | string | `low`, `medium`, `high`, `learn_exempt` | Confidence in classification. Affects whether session is allowed to influence learning. |
| `sig` | string | session "signature" classification | Composite class derived from `sus_pct`, `limiter`, `reach`, `bat_reason`, `conf`, `idle_q`. |
| `mid_tune` | string | `none`, `light`, `heavy` | Whether mid-session self-tune fired. |
| `mid_n` | int | ≥0 | Count of mid-session tunings. |
| `anomaly` | string | classification e.g. `extreme_temp`, `none` | Anomaly flag. |
| `clamp_hold` | int | 0 or 1 | Whether vendor clamp was "held" at session end. |
| `had_clamp_hold` | int | 0 or 1 | Whether clamp_hold was ever true during session. |
| `had_futility` | int | 0 or 1 | Whether FSM detected futile cap-write attempts. |
| `bat_trust` | int | -1, 0, 1, 2 | Battery-only trust tier. `-1`=N/A, `0`=DIRTY (rejected from learning), `1`=PARTIAL (weight 0.25), `2`=CLEAN (full weight). |
| `bat_outcome` | string | `none`, classification | Battery-profile outcome label. |
| `perf_outcome` | string | `none`, classification | Performance-profile outcome label. |
| `env` | string | `quiet`, `noisy`, `hostile` | Environment classification from `classify_environment()`. |

### Schema version history

| Version | When | Changes from previous |
|:--|:--|:--|
| v7 | early V38 | Added `temp_invalid_n`, `temp_last_reason`. |
| v8 | V38 RC | Added `skin_max_temp`, `surface_max_temp`, `board_max_temp`. |
| **v9** | V40 | Added `bat_trust`, `bat_outcome`, `perf_outcome`, `env`. |

Older versions are read-only — V42 still includes legacy lines with `v<9` but does not generate them.

---

## `/dev/.asb/state` — current state file (no version field)

Plain `key=value\n` text. Read by WebUI, `asb_doctor.sh`, `lk_status_json()`, and `runtime/asb_reconcile.sh`. Rewritten every FSM tick (atomic via `.tmp` + rename).

This is **not** JSON despite logkit's `lk_status_json()` parsing it. Each line is one field. Lines may appear in any order between releases — consumers must search by key, not position.

### Key categories

**Identity / state**
- `state` — FSM state (`DEEP_IDLE`/`LIGHT_IDLE`/`MODERATE`/`HEAVY`/`SUSTAINED`/`GAMING`)
- Thermal trend: `trend_trim_held_cool` (ticks a trend trim of the budget was held back because the skin was more than 8 C under `thermal_skin_c`) and `sustained_trend_held_cool` (ticks the early, trend-based entry into SUSTAINED was held back for the same reason with the die still under the entry temperature). Both count since the governor started. In the governor log `enter_sustained: thermal_trend` means the entry was made by the trend path: early on a warm body, or on the first reading at the threshold when the die got there fast (the skin has no say there). An entry confirmed by a second reading at the threshold reads `thermal_floor`, whatever `trend=` says.
- `clock_step: the wall clock went back <n>s, interval timers restarted` in the governor log: the date or time was set back. The governor's intervals restart and its holds keep the time they had left; `sustained_*`, session and uptime figures around that line can be short.
- Smart records (fix184): `rec_enabled` (smart_records), `rec_counter` (charge counter: 1 ok, -1 unreadable, -2 did not move over 10 min, 0 not tried yet), `rec_on_offset` (the economy lean x1000 the records put on Smart with the screen on, 0 = none), `rec_off_scale` (x1000 on the screen-off deep-idle ceilings, 1000 = as before), `rec_block` / `rec_block_arm` (the situation being measured and the setting it runs on), `rec_blocks_ok` / `rec_blocks_rejected`; `microwake_active` (this screen-on is treated as a night check), `microwake_holds` (screen-ons kept in the night radio mode since the governor started), `microwake_learned`.
- `/dev/.asb/smart_records.txt` (fix184; Smart V5 layout since fix185, rewritten on every save) — `counter=ok|unavailable|not_moving|waiting blocks_ok= blocks_rejected=`, `rejected|meter=|charge=|radio=|busy=|climate=|other=` (why blocks were set aside: charge = charging or charge came in, climate = the battery warmed or cooled by 3 C in the block - in from the cold, out into it, or cooling in use), then one line per situation `ctx|status|best|record_mW|record_mA|record_n|gain_pct|testing|pairs|pair_diff_pct|trials|wins|blocks|first_mW`: ctx `off_night`, `off_day`, `on_light_dim`, `on_light_bright`, `on_medium_dim`, `on_medium_bright`; status `measuring` (no figure yet), `testing` (a neighbour is being alternated with the best), `holding`, `plateau` (neither neighbour beat it - re-checked after 21 days); best/testing `x0.750`..`x1.500` screen off, `-200`..`+200` screen on; record_mW = power of the best setting's blocks (charge counter x mean battery voltage, suspend included; record_mA the same blocks in mA); gain_pct = how much cheaper than the original setting, as the product of the side-by-side wins; pairs / pair_diff_pct = the paired comparisons of the trial running now (challenger block against the champion block next to it, within 4 h, 2.5 C and 25 points of charge) and their mean difference; first_mW = the original setting as first measured (information only). Blocks are not started while charging, in the 20 minutes after it or under 10 %. Then `microwake|learned=|nights=|per_night=|typical_s=|usual=HH:MM-HH:MM`, `smooth|watching=|testing=|helped=|not_helped=` (apps in the smoothness check), `last=` (the latest records decision) and `last_smooth=` (the latest smoothness decision; the app is named by its hash `app <16 hex>` unless the build is a debug build or `smart_pkg_plaintext=1`). The learning itself is `/data/adb/asb/smart_records.bin` (binary, cleared by the Smart learning reset; a fix184 store keeps its night checks and re-measures the situations).
- `/dev/.asb/log_smart_feedback.env` (fix258) — the opt-in Infinite Log's bounded schema-1 evidence record: capture/sequence/epoch, foreground hash and scenario, two comparable rows and their frame/jank counters. It is published only while Smart is genuinely active. The native governor validates freshness and scenario, deduplicates sequence, applies plateau/cooldown gates, re-reads GraphicsStats and owns every A/B decision. It neither parses prose recommendations nor accepts a frequency/setting command.
- Digest row `smartlive` (fix321) separates that live channel from the stored `smart` record summary. `state=manual|disabled|active|adapting|unknown` comes from the running capture's live state, or a saved capture's own `after.txt`, latest `snapshot_*.txt` or `before.txt`; current device state never leaks into a saved report. `accepted/rejected/suppressed/checks/reads` deltas require start and latest snapshots and monotonic counters. A single snapshot or counter restart leaves them `unknown`; `adapting` additionally requires a positive accepted delta in this capture. The WebUI labels stored records as historical on a manual-profile capture and never executes report text as a setting.
- `/dev/.asb/gfx.txt` (fix185) — written by `runtime/asb_gfx_probe.sh <package>` for the governor's smoothness check: one line `package frames janky [gpu_frames gpu_ge8]`, the app's rendered and janky frame totals (and, with a GPU histogram, its frames and those with 8 ms or more of GPU work) summed over the entries `dumpsys graphicsstats` lists for it (the live buffer and the last days' files), or empty when the app has none. Asked at most every 3 minutes of screen-on time, Smart only, for the app in front (not games, the camera or the system UI); the difference between two answers is one window.
- Records situation now (fix186, the WebUI's Basis tile) in `/dev/.asb/state`: `rec_ctx` (the situation in force, `-` none), `rec_ctx_status` (`measuring`/`testing`/`holding`/`plateau`), `rec_ctx_best` / `rec_ctx_test` (champion / challenger setting: x1000 ceiling scale screen off, lean x1000 screen on; equal when no trial), `rec_ctx_trial` (1 = the block running now measures the challenger), `rec_ctx_pairs` / `rec_ctx_need` / `rec_ctx_max` (pairs done, minimum, maximum), `rec_ctx_n` (champion blocks in this trial), `rec_ctx_gain_x10` (cheaper than the original setting, tenths of a percent, side by side).
- Smoothness / climate (fix185) in `/dev/.asb/state`: `smooth_lean` (x1000 on Smart's lean for the app in front, -150 = more headroom: a test window or a kept verdict), `smooth_testing` (the app in front is in a test - the records leave that time out), `smooth_probes` / `smooth_windows` (frame reads and complete windows since the governor started), `smart_cold_guard` (1 = battery under 5 C and under 40 %: Smart's lean held at 0.8 or more), `ses_climate` (last banked session: 0 normal, 1 battery under 5 C, 2 a cold battery warming or cooling by 3 C, 3 the battery cooled 3 C below its start and 3 C below the level this phone rests at (under 20 C while that level is not learned), 4 right after the charger - 1..4 = its drain was not learned from), `unplug_age_s` (seconds since the charger came off; 1000000 = not seen). `smart_engine_ver` is 5 since fix185, 6 since fix258 and 7 since V66 dev5 (Smart V7; V4-V6 stores carry over unchanged).
- GPU-bound rendering (V66 dev13) in `/dev/.asb/state`: `gpu_bound_streak` (consecutive ticks with the GPU 90 % or more busy, held while it stays above `gaming_gpu_exit`; at `gpu_bound_need` or more = GAMING without the package table), `gpu_bound_entries` (times that latch was reached since the governor started); since V66 dev15 `gpu_bound_need` (3, doubled up to 24 after a latch that cleared within two ticks, back to 3 after one that held or after 10 minutes without one), `gpu_bound_backoffs` (latches that cleared within two ticks) and `gpu_bound_pkg` (the app in front when the latch last fired, `-` unknown). Also since dev15: `lab_cpu_ms` and `energy_cpu_ms` (the governor thread's own CPU time spent in the Smart lab and the energy table since it started). Next to them, the rest of the main thread's CPU time by section of the loop: `metrics_cpu_ms` (the sensor read of a tick), `fsm_cpu_ms` (classification, the FSM, the Smart tick and the composition of the caps, without the lab and the energy table), `writer_cpu_ms` (the cap writer), `publish_cpu_ms` (the state file and the two JSON files), `sock_cpu_ms` (socket commands), `other_cpu_ms` (everything else in the loop) and `startup_cpu_ms` (before the loop). The nine `*_cpu_ms` figures are disjoint and add up to the main thread's CPU time; `governor_cpu_ms` is the whole process, so it also holds the display waiter thread. `wake_by_src` lists ready descriptors per source - the three timers and `touch`, `display`, `wakekey`, `uevent`, `socket` - and one wake can carry several of them; `governor_nontimer_wakeups` counts the wakes that carried at least one descriptor other than a timer. `touch_holdouts` counts the active ticks that found the newest touch in their own second and left the touch watch out of epoll until the next tick (2 s cadence only; the queue is read at that tick and the touch keeps its own event time), i.e. `touch` wakes that did not happen.
- Surface sensor (V66 dev12) in `/dev/.asb/state`: `surface_source` (`zone`, `zone_pinned` = the dedicated zone does not move and the surface follows `board_temp`, `board`, `skin`, `none`), `surface_pinned` (1/0), `surface_pin_c` (the value the zone sits at), `surface_pin_boot` (1 = known from an earlier boot through `/data/adb/asb/surface_pinned`, which holds `<zone type> <value> <thermal zone count> <kernel release hash>`; since V66 dev13 a verdict for another kernel or thermal map, or in dev12's two-field form, is learned again), `surface_pin_revived` (times a pinned zone moved 3 C and counts again), `surface_zone_type`.
- Smart V7 (V66) in `/dev/.asb/state`: `smooth_lsp_skips` (smoothness-test ticks skipped because the app in front is on `/dev/.asb/lsp_heavy_apps`, the list `runtime/asb_lsposed_lite.sh` writes: apps scoped by an LSPosed module it rates costly), `therm_proj_c` (Smart's sensor two minutes ahead at the die's current slope, the reading the soft pre-lean is judged on), `perf_proj_lead_c` / `perf_proj_early_ticks` (Performance: degrees the SUSTAINED trip point moved down for a fast-heating die, at most 4, and ticks spent in that early band), `rec_replay` (1 = Balanced applies the screen-off setting Smart won, `smart_records_balanced`), `class_auto` (0 none, 1 Performance holding a light app at 80 % of the CPU maximum, 2 Battery lifting a game to 70 %; `profile_class_auto`), `en_class` (the kind of use of this screen-on stretch so far: `glance`, `light`, `media`, `heavy`, `game`, `-`), `en_plug_eta_min` (minutes until the usual charge, -1 unknown), `en_mix_rate_x10` (the drain until then, %/h x10, screen on for its usual share of the time and off for the rest), `en_budget_plug` (1 the battery will not last until the usual charge: the budget's warning lean; -1 it lasts with half as much again: the warning is not used; 0 neither), `ddr_node` (`bus_dcvs`, `devfreq` or `-`), `ddr_min_mhz`, `ddr_idle_samples`, `ddr_idle_at_min_pct`, `ddr_idle_avg_mhz` (the memory bus on quiet screen-off deep idle, read at most every 30 s: measured only, nothing is written to it; each read happens at the governor's own wake, so the bus is often still up from it - an upper bound, not a residency).
- `/dev/.asb/smart_records.txt` (V66) adds `# conf|ctx|confirming|confirms|rollbacks|last|gain_lo_pct|gain_hi_pct|decided|sibling_start` and one `conf|` line per situation: `confirming` 1 while a new best setting is measured once more against the one it beat (the situation's status is then `confirming`), `confirms` / `rollbacks` how often such a check kept it or put the old one back, `last` the latest verdict (`promoted`, `held`, `plateau`, `rolled_back`, `confirmed`, `-`), `gain_lo_pct` / `gain_hi_pct` the interval of that verdict (mean of the pairs plus and minus 2.5 standard errors, read as "the setting in force is this much cheaper than the other one"), `decided` its time, `sibling_start` 1 when the first trial went the way the sibling situation (night/day, dim/bright) had won. The counts live in `/data/adb/asb/smart_records_v7.bin`, beside the records file; a missing or broken side file costs only them. Both are cleared by the Smart learning reset.
- `/dev/.asb/smart_lab.txt` (V66 dev8, `smart_lab=1`, rewritten on each decision and every 15 minutes) - the Smart lab: `knob|name|state|best|trying|pairs|diff_pct_x10|press_x1000|jank_x10000|heat_dch|gain_pct_x10|wins|trials|reopen|blocks|now_mw|ref_mw|pkg|last|recheck_days` (the last two since V66 dev14: `last` is the reason for the knob's last decision - `won_energy`, `lost_dearer`, `lost_jank`, `lost_ceiling`, `lost_heat`, `no_clear_saving`, `retest_cost`, `retest_age`, `retest_build`, `-`; `recheck_days` the days to the 21-day re-test of a decided knob, -1 while undecided; readers accept 18 or 20 fields) for radio, wake_lift, membus_on, membus_off and app1..app3 (state: off, free, testing, best, watching; diff = challenger against champion over the pairs; press = share of ticks at a ceiling; jank = janky share of counted frames; heat = battery warming in tenths of a degree per hour), `mem|kind|voters=|active=|doms=|cap_now=|writes=|restores=|yields=|fails=`, one `voter|DOMAIN|name|free|capped|yielded` line per bus voter the lab may cap (since V66 dev15) and `now|radio_arm=|lift_pct=|mem_on=|mem_off=|app_front=|on_block=|off_block=|glances=|kept=|short=|rejected=|wins=|reopened=|radio_set_aside=|early_stops=|short_on=|short_app=|short_off=|short_lift=|pauses=|resumes=|followups=` (`followups` since V66 dev16: screen-on blocks given to the knob that ran last because its half-pair was waiting for the other arm; otherwise the unconverged knob that started longest ago runs next; the per-kind short counts and the pause counts since V66 dev13: a screen-on block pauses for up to 60 s when its conditions lapse with the screen on, and its pause is not measured; the two before them since V66 dev11: screen-off bus blocks set aside because the phone moved 15 KiB/s or more of mobile data during them, and trials ended early because the challenger was plainly worse to use). Store `/data/adb/asb/smart_lab.bin` (version 2 since V66 dev11; since V66 dev14 the header's spare word holds a hash of the kernel release and the ROM fingerprint - another build re-tests every decided knob and restarts trials under way, a store without it adopts the current build - and each knob's spare byte holds the `last` reason; a version-1 store is loaded with its membus_off knob started again, because its pairs may include busy-radio blocks - the other knobs keep what they learned). The meter line of `smart_energy.txt` gains `|windows=N|confidence=low|medium|high|basis=gauge_corrected|current_raw` the same build. State keys: `lab_on`, `lab_radio_arm`, `lab_lift_pct`, `lab_mem_on_pct`, `lab_mem_off_pct`, `lab_mem_cap_now`, `lab_mem_kind`, `lab_mem_voters`, `lab_app_front`, `lab_calm`, `lab_wins`, `lab_gfx_asks`, `fork_budget_hour`, `fork_budget_skips`, `fork_budget_total`, `probe_topapp_keyboard_only`, `fork_early_probes`, `fork_early_skips` (test39: frame/launch/multitasking probes forked in the first hour of uptime, capped at 60 unless a game, a benchmark or GAMING needs them, and the probes that cap skipped; also counted in `fork_budget_skips`).
- Smart V8 stage 0/1 in `/dev/.asb/state`: the next-app predictor `next_mode` (`shadow`/`trusted`), `next_scored`, `next_hit1`, `next_hit3`, `next_hit3_pct` (-1 before a scored switch), `next_nopred`, `next_switches`, `next_apps`, `next_evicted`, `next_pred_now` (store `/data/adb/asb/smart_next.bin`, at most 32 apps); the multitasking metrics `mt_ret_|mt_warm_|mt_cold_|mt_unknown_|mt_warm_pct_` + `30m`/`4h`/`24h`, `mt_jank_samples`, `mt_jank_frames`, `mt_jank_janky`, `mt_jank_pct_x10`, `mt_jank_win_ms`, `mt_jank_probes`, `mt_jank_dropped`, `mt_exit_lowmem|system|user|crash|self|scans|cached|freezer` (`cached` and `freezer` are -1 until a screen-off pass has counted them), `mt_switch_n`, `mt_switch_med_ms`, `mt_switch_warm_n`, `mt_switch_warm_med_ms`, `mt_switch_cold_n`, `mt_switch_cold_med_ms`, `mt_scan_at` (store `/data/adb/asb/smart_multitask.bin`; the screen-off pass of `runtime/asb_multitask.sh scan` writes `/data/adb/asb/multitask_scan.txt` with counts and milliseconds only); the frame-thread boost `frame_boost_mode` (`off`, `unsupported`, `report`, `auto`), `frame_boost_value`, `frame_boost_supported`, `frame_boost_probe_errno`, `frame_boost_days`, `frame_boost_would`, `frame_boost_boosts`, `frame_boost_restores`, `frame_boost_yielded`, `frame_boost_failures`, `frame_boost_gone`, `frame_boost_now`, `frame_boost_last_restore`, `frame_boost_auto_since` (store `/data/adb/asb/smart_frameboost.bin`); the shared no-experiment gate `no_experiment` (`-`, `call`, `microphone`, `navigation`, `camera`, `screen_recording`, `tethering`, `battery_low`, `thermal`, `unusual_day`, `new_firmware`), `no_experiment_ticks`, `no_experiment_free_ticks`, `no_experiment_firmware_hold_s` (firmware seen in `/data/adb/asb/smart_firmware.txt`, a hash and the time it was first seen). The lab summary gains `kver|radio=N|...|app3=N|reopened_measure_version=N|migrated=N|build_changed_kept=0|1`: since Smart V8 a knob is reopened when its measurement version changes (`last` = `retest_measure_version`), no longer on a ROM/kernel change (a spare field of the knob holds the version). `runtime/asb_lever_contract.tsv`: `name|class|authority|bounds|owner|readback|rollback|benefit|guards|status`, one line per lever.
- Smart V8 stage 2 in `/dev/.asb/state`: the situation `rcp_kind` (`glance`, `light`, `feed`, `heavy`, `game`, `camera`, `call`, `navigation`, `audio_off`, `sleep`, `standby`), `rcp_app` (recipe slot of the app in front, -1 none), `rcp_cond` (`charging=0|1,battery=low|mid|high,net=none|wifi|mobile,thermal=cool|warm|hot`), `rcp_level` (`app`, `kind`, `general`, `safe`), `rcp_apps_own`, `rcp_apps_confirmed`, `rcp_kinds`, `rcp_app_front`, `rcp_app_offset`, `rcp_migrated_ts`, `rcp_load` (0 loaded, 1 built from the lab and records, 2 unreadable store rebuilt); the jank diagnosis `jd_total` (`cpu:N,render:N,memory:N,wake:N,thermal:N,app:N,unclear:N`), `jd_smooth_held`, `jd_fb_skipped`; the GPU floor `gpu_floor_mode` (`off`, `report`, `auto`), `gpu_floor_days`, `gpu_floor_would`, `gpu_floor_tests`, `gpu_floor_kept`, `gpu_floor_now` (%); the recipe transfer `recipe_transfer_mode`, `recipe_transfer_days`, `recipe_transfer_would`, `recipe_transfer_acted`. Store `/data/adb/asb/smart_recipes.bin` (8 apps, 16 diagnosed apps; the lab and records stores are only read). Summary `/dev/.asb/smart_recipes.txt`: `situation|kind=…|app=N|<cond>|level=…`, `rsum|apps_own=N|apps_confirmed=N|kinds=N|migrated_ts=N|migrated_lab=N|migrated_records=N|load=N|rotated=N|rechecks=N|smooth_held=N|fb_skipped=N`, `recipe|app|<pkg>#<rank>#<kind>|<lever>=<value>:<source>:confirmed|open[+migrated][+lab_live]:<ts>:<evidence>…` (also `recipe|kind|<kind>|…` and `recipe|general|cells|…`; levers `lean`, `lift_pct`, `lift_ms`, `gpu_floor`, `frame_boost`, `refresh_hz`, `off_scale`, `bus`; sources `lab`, `records`, `gpu_test`, `diagnosis`, `rule`, `config`), `jdiag|<pkg>|windows=N|janky=N|cpu=N|render=N|memory=N|wake=N|thermal=N|app=N|unclear=N|early=J/N|lsposed=0|1|verdict=<cause>|-|gpu=-|testing|kept|not_helped|guard`, `jdtotal|…`, `r4|mode=…|days=N|would=N|tests=N|kept=N|not_helped=N|guard_power=N|guard_heat=N|floor_pct=N|now=N`, `r11|mode=…|days=N|would=N|acted=N|lift=N|glance=N`, `last=<event>`. Config: `smart_gpu_floor=0|1`, `smart_recipe_transfer=0|1`.
- Smart V8 stage 3 in `/dev/.asb/state`: memory (R7) `mem_mode` (`off`, `report`, `ask`, `acting`), `mem_days`, `mem_act_since`, `ws_size`, `ws_n`, `ws_pins`, `mem_accept` / `mem_accept_jank` (`needs_device_data`, `higher`, `not_higher`), `mem_s0_warm_pct_4h`, `mem_now_warm_pct_4h`, `cmp_gate` (`stock_kernel`, `not_probed`, `no_pidfd_open`, `no_process_madvise`, `ok`), `cmp_passes`, `cmp_would_apps`, `cmp_apps`, `cmp_hold_until`, `t5_knob` (`swappiness`, `watermark_scale_factor`, `mglru_min_ttl_ms`, `done`), `t5_arm` (0 owner's value, 1 candidate); two apps on screen `cp_kind` (`none`, `split`, `freeform`, `pip`, `multi`), `cp_apps`, `cp_demanding`, `cp_audio`, `cp_nav`, `cp_asks`; background windows `bw_mode`, `bw_days`, `bw_now` / `bw_apply` (`none`, `heavy_foreground`, `let_finish`), `bw_value`, `bw_would_s`, `bw_acted_s`, `bw_hold_until`; restart loops `bl_src` (`history`, `ledger`, `none`), `bl_loops`, `bl_candidates`; the guards `g3_levers`, `g3_<lever>=<class>:<checks>:<judged>:<breaches>:<last guard>:<ts>`; the recipes add `rcp_multi` and the kind `multi_window`. Stores `/data/adb/asb/smart_memory.bin`, `/data/adb/asb/smart_background.bin`; `smart_recipes.bin` is version 2 (a version-1 store gains the empty `multi_window` kind on load). Summaries: `/dev/.asb/smart_memory.txt` - `mem|mode=|cfg=|days=|need_days=|ram_gb=|ws_size=|act_since=`, `accept|s0_warm_pct_4h=|s0_n_4h=|now_warm_pct_4h=|now_n_4h=|verdict=|s0_jank_x10=|now_jank_x10=|jank_verdict=`, `ws|<pkg>|pinned|next_app|returns|<returns>|<warm>|<cold>|protected|would_protect`, `pins|n=N|<pkg>…`, `ret|<pkg>|<returns>|<warm>|<cold>`, `cmp|gate=|krilikd=0|1|syscall=-1|0|1|passes=|would_apps=|would_kb=|apps=|kb=|swap_kb=|errors=|guard=|guard_ts=|hold_until=`, `heavy|events=|passes=|would_apps=|would_kb=|apps=|kb=|swap_kb=|skip_room=` (`apps`, `kb`, `swap_kb`: what the passes before a heavy start paged out themselves; `cmp|…|apps=|kb=|swap_kb=` are the screen-off passes alone; `skip_room`: heavy starts with no pass made because a quarter of the RAM was already available), `cmplast|screen_off|heavy_start|would|acted|at=|apps=|kb=|pages=|done_kb=|swap_kb=|pkgs=`, `t5|<knob>|state=hidden|waiting|trial|won|no_difference|guard|cand=|now=|blocks=A/B|warm_a=|warm_b=|n=A/B|guard=`, `g3table|<class>=<guard>,…`; `/dev/.asb/smart_background.txt` - `compound|now=|apps=|demanding=|audio=|nav=|asks=|events=split:N,…|secs=none:N,…|audio_s=|nav_s=`, `bw|mode=|cfg=|days=|need_days=|now=|apply=|value=|cap=|lift=|jobs=|guard=|guard_ts=|hold_until=`, `bwsec|<state>|events=|would_s=|acted_s=`, `loops|src=|at=|n=|candidates=|min=|per_day=`, `loop|<pkg>|<background starts>|<days x10>|<system 0|1>|candidate|system_app|working_set|below_threshold`. Files for the owners: `/data/adb/asb/smart_working_set` (one package per line), `/dev/.asb/smart_mem_choice` (`swappiness_delta=`, `watermark_on=`, `min_ttl_ms=`), `/dev/.asb/smart_r5_candidates` (`pkg|bg_starts|per_day_x10`), `/dev/.asb/mt_win.txt` (`at=`, `task|full|split|freeform|pip|<pkg>`), `/data/adb/asb/smart_bg_loops.txt` (`at=`, `src=`, `days10=`, `loop|<pkg>|<bg starts>|<system>`). Config: `smart_memory=0|1|2`, `smart_background=0|1|2`, `smart_ws_pins=none|<pkg>[:<pkg>…]`.
- Smart V8 stage 4 in `/dev/.asb/state`: refresh ceiling per app (R1) `au_refresh_cfg`, `au_refresh_owner` (`off`, `no_owner`, `no_lower_mode`, `live`), `au_refresh_candidate` (Hz, 0 none), `au_refresh_choice` (Hz in force, 0 none), `au_r1_waiting`, `au_r1_testing`, `au_r1_kept`, `au_r1_no_difference`, `au_r1_guard`, `au_r1_undone`, `au_r1_manual`; R5 `au_r5_watched`, `au_r5_opened`; the recipe source `refresh_pairs`. Store `/data/adb/asb/smart_authority.bin` (magic 0x41535541, version 1). Summary `/dev/.asb/smart_authority.txt`: `au|version=1|refresh_cfg=|owner=|max=|candidate=|choice=|choice_app=|video_owner_holds=|tests=|kept=|no_difference=|guards=|undone=|manual=`, `r1|<pkg>|reading|video|-|waiting|testing|kept|no_difference|guard|undone|cap=|qual=|win=<peak>/<cap>|frames=a/b|late_x10=a/b|mw=a/b|since=|grant=|guard=`, `want|refresh|<pkg>|<class>|<cap>`, `verdict|refresh|<pkg>|kept|no_difference|guard|<ts>|cap=,mw=a/b,late_x10=a/b,windows=a/b[,guard=]`, `opened|<pkg>|<ts>`, `g3table|…`, `updated=`. Files for the owners: `/dev/.asb/smart_refresh_choice` (`cap=`, `pkg=`, `ts=`; read by `asb_ltpo_touch.sh`), `/dev/.asb/smart_refresh_manual` (count of refresh rates changed by hand while a cap was in force), `/data/adb/asb/ltpo_touch.modes` (`max=`, `modes=<Hz,…>`), `/data/adb/asb/smart_auth/doze_night` (`since=`; read by `asb_doze_apply.sh` at `doze_level=stock`), `/data/adb/asb/smart_auth/charge_wake` (`start=`, `end=` minutes of day, `lead=` minutes; read by `asb_night_charge.sh`, whose status then says `source=smart`, otherwise `source=user`). The desk `/data/adb/asb/smart_auth/` (`runtime/asb_smart_authority.sh status|tick|accept|decline|undo|notouch|verify|restore-all`): `ladder` (`class|report days|last day`), `proposals` (`id|class|target|value|why|ts|pending|accepted|declined|expired`), `granted` (`class|target|value|smart|user|ts|journal seq`), `notouch` (one package per line, at most 32), `undo` (`refresh|<pkg>|ts`), `held` (`class|target|ts|seconds`), `would` (`class|target|count|why|ts`), `last` (`key|value`; `lead` = measured minutes from 80 to 100 % plus ten, 30..150, `top` = `level|time|last pass` of the top-up being timed, `lead_by|top` = the lead comes from whole top-ups), `nights` (`day|base|smart|uah_per_h|aod 0|1|-|krilikd|charge_counter`), `a8` (`day|full seconds|temp sum|temp n|r9 0|1`), `r8` (`day|passes|would powersave|would lte|call|tethering`), `qn_active` (`pkg|smart7 id`), `user_apps` (epoch, then packages), and `journal` in the Evolution format (`seq|ts|note:<kind>|payload|prev|hash`, kinds `proposal`, `consent`, `apply`, `restore`, `rollback`, `verdict`, `window`; payload `class=;target=;value=;why=;by=smart|user;ref=<seq>;result=`). The desk's `status` prints `version=1`, `safe=`, `daily_limit=`, `daily_used=`, `night_ready=`, `night=HH:MM-HH:MM`, `class|<class>|<set>|<effective>|<days>|14|<would>`, `budget=`, `doze_level=`, `night_charge_enable=`, `doze_night=`, `next_alarm=`, `lead=`, `charge_end=`, `p|…`, `g|…`, `n|…`, `w|…`, `j|seq|ts|kind|payload`, the `au|`/`r1|` lines, `a8|days_before=|days_after=|full_h_week_before=|full_h_week_after=|night_temp_before=|night_temp_after=`, `r6|nights_base=|nights_smart=|uah_h_base=|uah_h_smart=|source=`, `aod|nights_on=|nights_off=|uah_h_on=|uah_h_off=`, `r8|days=|screen_off_wifi_passes=|would_wifi_powersave=|would_lte=|blocked_call=|blocked_tethering=|weak_signal=unmeasured`, `shorts=`, `q|<pkg>|<id>`. `asb_smart7.sh apply budget|data <pkg> [user|smart]` now prints `id=<journal id>` before `result=ok`. Config: `smart_refresh=0..3` (3), `smart_bg_apps`, `smart_doze`, `smart_charge_wake`, `smart_quiet_night` `=0..3` (2), `smart_radio=0|1` (1), `smart_daily_changes=0..10` (2).
- Smart V8 stage 5 in `/dev/.asb/state`: the goal (U9) `goal` (-100..100), `goal_lean_x1000`, `goal_r_x100`, `goal_score_candidates`, `goal_score_wins`; the fleet's order (U11) `fleet_hints`, `fleet_match`, `fleet_moved_first`, `fleet_moved_later`; the proof (U10) `proof_hold` (1 while a session runs on the default recipes), `proof_armed`, `proof_since`, `proof_pairs`, `proof_holds`, `proof_invalid`, `proof_unpaired`, `proof_verdict` (`needs_device_data`, `saves`, `costs`, `no_difference`), `proof_pct_x10`, `proof_ci_x10`; habits (U4) `habit_heavy|habit_commute|habit_away=<shadow|trusted>:<scored>:<precision %>`, `habit_heavy_ahead`, `habit_commute`, `habit_away_min`, `habit_morning=<shadow|trusted>:<scored>:<hit3 %>`; the unusual day (U12) `unusual_today`, `unusual_why` (`cpu_hog`, `offdrain_x2`, `hot`, comma-joined, `-`), `unusual_held`, `unusual_guard`, `unusual_days`; the budget (A3) `budget_source` (`none`, `reserve_4h`, `usual_charge`, `long_day`, `user_goal`), `budget_lean_x1000`, `budget_need_min`, `budget_left_min`; `morning_window`. The no-experiment reason list gains `commute`, and `unusual` is now filled. Stores (magic, version 1, size; tmp+rename): `/data/adb/asb/smart_proof.bin` ("ASPF"), `/data/adb/asb/smart_habits.bin` ("ASHB"), `/data/adb/asb/smart_unusual.bin` ("ASUN"). Summary `/dev/.asb/smart_goal.txt` (rewritten on change, at most every 60 s): `at=`, `proof|state=off|collecting|armed|holdout|verdict=|pct_x10=|ci_x10=|pairs=|need_pairs=|holds=|pending=|invalid=|unpaired=|since=|every=|hold_now=|unit=screen_on_energy_per_day[|<glance|light|media|heavy|game>=<n>:<mean x1000>]`, `goal|value=|lean_x1000=|rate_launch_x100=|rate_jank_x100=|rate_heat_x100=|rate_press_x100=|rate_warm_x100=|power_allow_x1000=|score_candidates=|score_wins=|last=|warm_returns=needs_device_data`, `fleet|hints=|match=|first=|later=|moved_first=|moved_later=|rule=order_only_never_applied`, `habit|kind=heavy|commute|away|state=shadow|trusted|scored=|precision=|need_scored=|need_pct=|slots=|next=HH:MM|-` (heavy adds `ahead=|ahead_n=`, commute `now=|n=|weak_signal=unmeasured`, away `long_day_min=|n=`), `morning|ready=|wake=HH:MM|-|window=|trusted=|scored=|hit3=|apps=<pkg>[:<pkg>…]|-`, `morning_cfg|level=`, `unusual|today=|why=|hog=<pkg>|-|offdrain_x100=|norm_x100=|norm_days=|rest_norm_dc=|held=|guard=|days=|held_days=|level=|day=<local day number>`, `want|unusual|<day>|<why>` (for the desk), `guard|unusual|<day>|jank`, `budget|source=|need_min=|left_min=|lean_x1000=|steps_up=|steps_down=|until=HH:MM|off|long_day_min=|check_s=1800`. The desk (stage 4) gains the classes `unusual` (target the local day number, value `hold`; revoked with `day_over` when the day changes, rolled back by the jank guard) and `morning` (target `day`, value `prefetch`; once per UTC day, `last` key `morning_day`; a `window` journal entry `class=morning;target=day;state=prefetched;result=ok;…`); its `status` adds the `proof|`, `goal|`, `budget|`, `unusual|`, `morning|`, `habit|`, `fleet|` lines. `runtime/asb_morning_prefetch.sh run|status` writes `/dev/.asb/smart_morning_prefetch.txt`: `result=ok|at=|launcher=<pkg>|-|apps=|files=|kib=|skipped=|started_processes=0`; the launcher is cached a day in `/data/adb/asb/smart_auth/launcher` (`<UTC day>|<pkg>`). Config: `smart_goal=-100..100` (0; replaces `smart_battery_bias`, schema 5 converts 600 -> 100), `smart_proof=0|1` (1), `smart_unusual=0..3` (2), `smart_morning=0..3` (2), `smart_last_until=off|HH:MM` (off).
- Smart V8 stage 6 in `/dev/.asb/state`: the environment and the budget (A7) `th_env` (`unknown`, `cool`, `normal`, `warm`, `hot`), `th_rest_dc` (resting battery EWMA, -1 none), `th_shift_c` (0, 2, 4: the soft pre-lean band starts this much earlier), `th_heat_day`, `th_budget_min` (minutes to the veto line; -1 holds, -2 unknown), `th_left_min` (rest of the usual session, -1 no long session), `th_short`; the game point (A6/R10) `th_lower` (steps in force now), `th_game`, `th_games`, `th_points`; the memory levers `mn_zram` (`supported` or why hidden: `stock_kernel`, `no_recomp_node`, `no_secondary_algorithm`, `no_recompress_or_idle_node`), `mn_zram_algo`, `mn_cached_choice` (0 none), `mn_warm_runs`, `mn_warm_would`, `mn_warm_verdict`. `unusual_why` gains `hot_env` (a hot environment for 20 minutes). G3 levers `g3_thermal_point`, `g3_zram_recomp`, `g3_cached_procs`, `g3_warm_start`. Stores (magic, version 1, size; tmp+rename): `/data/adb/asb/smart_thermal.bin` ("ASTH"), `/data/adb/asb/smart_memnight.bin` ("ASMN"); a game's decided point is also its recipe's `tpoint` (the former pad byte of the app recipe, no layout change; `/dev/.asb/smart_recipes.txt` adds `tpoint|<pkg>|<steps>`). Summary `/dev/.asb/smart_heat.txt` (rewritten on change, at most every 60 s): `at=`, `thermal|level=|env=|rest_dc=|norm_dc=|shift_c=|heat_day=|heat_days=|sensor=skin|die|-|now_dc=|line_dc=|rise_x10=<hundredths of a C a minute>|budget_min=<n>|holds|unknown|left_min=|short=|game=<pkg>|-|len_min=|len_src=game|habit|default|-|lower=|fps_x10=|sessions=|vetoes=|guards=|points=|would=`, `game|<pkg>|applied=|want=|granted=|len_min=|len_src=|sessions=|l0=..l3=<n>:<vetoes>:<drops 1st half x1000>:<drops 2nd half x1000>:<mean fps x10>:<peak dC>|0|verdict=needs_sessions|fewer_drops_same_average|lower_average|no_difference|vs=<point compared>|guard=<g3 guard>|-|why=`, `want|thermal|<pkg>|<steps>|<why>`, `point|thermal|<pkg>|<steps>|<why>|<ts>` (journaled once by the desk), `guard|thermal|<pkg>|<guard>`, `zram|supported=|why=|algo=|kernel=krilikd|stock|level=|granted=|guard=`, `want|zram|night|recompress|secondary_<algo>`, `guard|zram|night|<guard>`, `cached|ram_kb=|choice=|why=|level=|granted=|guard=`, `want|cached|procs|<n>|<why>`, `guard|cached|procs|<guard>`, `warm|level=|trusted=|runs=|would=|apps=|failed=|granted=|guard=|last_at=|last=<pkg>[:<pkg>…]|-|after_n=|after_ms=|other_n=|other_ms=|verdict=`, `want|warm|apps|prefetch|trusted_next_app`, `guard|warm|apps|<guard>`. The desk gains the classes `thermal` (target the package, value the steps), `zram` (target `night`, value `recompress`; `last` keys `zram_mark`, `zram_mark_ts`, `zram_run`; `window` journal entries `state=marked|recompressed`), `cached` (target `procs`, value the limit; verified every pass, revoked with `does_not_hold`) and `warm` (target `apps`, value `prefetch`; `last` key `warm_effect`); its `status` adds the `thermal|`, `game|`, `zram|`, `cached|`, `warm|` lines, `cached_hidden=does_not_hold`, `zram_last|<result line>` and `cached_state|<value=|at=|checks=|overrides=>`; the stage-6 verdicts it journaled once are kept in `smart_auth/seen6` (200 lines). `runtime/asb_zram_recomp.sh probe|mark|run|status` writes `/dev/.asb/smart_zram_recomp.txt` and `/data/adb/asb/smart_auth/zram_hist` (30 lines): `result=marked|at=` or `result=ok|failed|at=|algo=|max_pages=|used_kib_before=|used_kib_after=|saved_kib=`. `runtime/asb_cached_procs.sh apply <n>|verify|restore|status` keeps `smart_auth/cached_orig` (the value before, `null` when unset), `smart_auth/cached_state` (`value=|at=|checks=|overrides=`) and `smart_auth/cached_hidden` (`does_not_hold|<ts>|value=|seen=`); its results are `result=ok|failed|holds|overridden|does_not_hold|restored|nothing|hidden`. `runtime/asb_morning_prefetch.sh apps <a:b:c>` writes `/dev/.asb/smart_warm_prefetch.txt` (`result=ok|at=|mode=warm|apps=|files=|kib=|skipped=|list=|started_processes=0`) and appends `<ts>|<pkg>` to `smart_auth/warm_log` (200 lines); `effect` writes `/dev/.asb/smart_warm_effect.txt`: `effect|at=|apps=|after_n=|after_ms=|other_n=|other_ms=|verdict=needs_launch_data|faster|slower|no_difference` and up to 8 `app|<pkg>|after_n=|after_ms=|other_n=|other_ms=` (medians of the cold starts in `/data/adb/asb/zygisk_aot_launch`). Config: `smart_thermal_point=0..3` (3), `smart_zram_recomp=0..3` (2), `smart_cached_procs=0..3` (2), `smart_warm_start=0..3` (3).
- `/dev/.asb/smart_energy.txt` (V66, `smart_energy=1`, rewritten every 30 minutes and on a new charge) - screen on and off the charger, battery current x voltage credited to the app in front (the screen at the brightness used included), fading by 3 % a day: `app|pkg|minutes|avg_mW|share_pct` (the top 12 with a minute or more), `class|glance|light|media|heavy|game|sessions|minutes|avg_mW` (a stretch under 90 s is a glance, else the kind of app it spent most of its time in), `plug|charges=|weekday=HH:MM|weekend=HH:MM|eta_min=|mix_x10=|budget=|on_pct=` (on_pct: since dev6 the whole gap between ticks counts, in the screen state it was in; the busiest half hour the charger went in, weekdays and weekends apart - `-` before about three charges there -, minutes until the next usual one, the mixed drain, the budget's verdict and the screen-on share). Since dev5 the current is on the real scale (the reading divided by this phone's gauge ratio; nothing is credited before that ratio is on record), the first line is `meter|gauge_x100=N` (-1 = not checked yet), and `weekday=` / `weekend=` print `-` until a half hour holds about three charges. Its store is `/data/adb/asb/smart_energy.bin` (version 2; dev4's version-1 figures are dropped). A zero `class|game|0.0|0|0` row is an empty category total, not gameplay detection; dev46 states this explicitly beside the copied report row.
- `/data/adb/asb/haptics_owned` - the vibration keys of Android's `system` settings that ASB itself has set, one per line; `haptics_baseline.conf` beside it holds `key|value before ASB` for exactly those. A key that goes back to stock is handed its value and leaves both files. The list stays when it is empty; a missing one means the state of an older build, and is filled once from the config.
- `/data/adb/asb/lte_screenoff.offneed` - how many 90 s windows with mobile data the screen-off LTE switch waits for, one number 2..8; no file = one window. Doubled when the screen ends a stay on LTE after less than 120 s, halved by a longer stay, removed by one of 600 s or more. `asb_lte_screenoff.sh status` prints it as `offneed=`; its log `lte_screenoff.log` says `off: LTE lasted <s>s - the next screen-off switch waits for <n> windows with data`.
- `sustained_repeat` — 0-3: quick SUSTAINED re-entries (within 5 min of the last exit) the current SUSTAINED dwell is doubled for (24/48/96/180 s); `sustained_reentry_left_s` — seconds re-entry is still blocked after the last exit (fix181)
- `profile` — current profile name
- `mA` — current battery draw (positive=discharging)
- `gpu_pct` — GPU load %
- `load1` — 1-min CPU load average
- `cpu_max=a,b,c` — FSM-desired cpu_max for policy0, policy6, policy_2 (third often 0)
- `thermal` — thermal cap kHz applied if any (0 if no thermal clamp)
- `cap_temp` — current `cpu_max_c` from active thermal source
- `headroom_pct` — current headroom 0-100 or -1 if invalid
- `offdrain_pctph_x100`, `offdrain_windows` — screen-off drain (%/h x100) over windows of 60+ min on battery that lost 2+ %, all profiles together, smoothed 3:1 (file `/data/adb/asb/offdrain_pctph_x100`: `rate windows 2`); `offdrain_by_profile` (fix189) — the same per profile, `name:rate:windows,...` for battery, balanced, performance, smart (rate -1 = none yet), counting only a window one profile held from screen-off to screen-on (file `/data/adb/asb/offdrain_profiles`: `name rate windows` per line). The profile cards show only the per-profile figures; the phone-wide one feeds time-to-empty estimates, marked "~".
- `offdrain_media_skipped` — screen-off windows left out of that figure since the governor started because audio played; `pcm_probe` — what told the governor so at the last look: `pcm` (the kernel's `/proc/asound/.../status`), `threads` (the kernel publishes none: run counts of audioserver's `AudioOut_*` threads, playback of about half a minute and more), `none` (neither answers, every window counts), `unasked` (no look yet since the governor started).
- `/data/adb/asb/drain_meter` (fix253) — per-profile `on_s on_x off_s off_x off_n off_last off_last_s off_last_at`; the first six fields keep the older aggregate format, while the last three are the just-finished qualifying screen-off window's rate (%/h x100), duration and end time. Six-field files remain valid. `/data/adb/asb/drain_meter.rej` (fix189) — windows not counted: `media short charge last` (sustained playback of 10+ min, windows under an hour, windows ended on the charger; `last` = `profile:reason:minutes`).
- `runtime/asb_rom_telemetry.sh` prints `cpus_online` (fix189), the online CPU count, for the Monitor's load share.
- `msm_asb_hold`, `msm_asb` (fix188) — 1 while ASB holds a HEAVY/GAMING registration in `/sys/kernel/msm_performance/parameters/cpu_max_freq`, and the per-slot kHz it last wrote there (`slot0,slot1,slot2`; the hardware maximum after a release, 0 = never written). asbdiag uses them to tell ASB's values in that node from the vendor's.
- `headroom_real_pct` (fix186) — the Monitor's "Headroom": the most limited cluster's live `scaling_max_freq` against its hardware maximum, 0-100, -1 unreadable (the action screen prints this one)
- `perf_cap_p0`, `perf_cap_p6` — what governor declared via msm_performance interface (0 if no_iface)
- `predict` — next-state prediction string
- `screen` — 1 if screen on, 0 off
- `capacity` — battery percentage 0-100
- `dwell_sec` — seconds in current state
- `boost` — 1 if msm_performance boost active

**Cap-source diagnostics** (V39 r2+)
- `cap_gap_p0`, `cap_gap_p1` — `desired - actual` per policy. Positive=vendor clamped down.
- `desired_cpu_max0`, `desired_cpu_maxp` / `effective_cpu_max0`, `effective_cpu_maxp` — the
  rail (snapped, floored, before the thermal budget) and the live ceiling for slot 0 and
  slot 1. Slot 1 is the prime on a two-cluster SoC but a middle cluster on 1+3+2+1 parts.
- `prime_slot`, `prime_policy_id`, `desired_cpu_max_prime`, `effective_cpu_max_prime` — the
  same for the prime itself, whatever the topology (fix126).
- `requested_cpu_max0`, `requested_cpu_max_prime` — what the writer last sent and kept, after
  the thermal budget and the race-to-idle floor; 0 until ASB has written (fix126). Live below
  this = a ceiling ASB did not write; live equal to it but below `desired_*` = ASB's own trim.
- `cap_writer` — `shell` in battery/balanced with no thermal cap and no screen-off cooldown
  (service.sh writes the CPU ceilings), `asb` otherwise - Smart, Performance, or the governor
  overriding a manual profile (fix183: then never above the shell's own ceilings); `shell_cpu_max0`,
  `shell_cpu_max_prime` — the ceilings the shell recorded for slot 0 and the prime, 0 when not
  the owner or no record yet. In `shell` mode `desired_*` is a rail the writer does not send:
  compare live ceilings with `shell_cpu_max*` (fix182).
- `/dev/.asb/dsp_follow_held` - written by `runtime/asb_dsp_follow.sh` after a restart of the
  attacher that left the effect on another output than the music: one line
  `route= eff= play= audioserver=<pid> fails=<n>`. From `fails=2` on the same pair is not
  restarted for any more (`result=stranded_policy` in `/dev/.asb/dsp_follow` and in the latency
  journal); removed once the effect is seen on `play=`, void after an audioserver restart.
- `/dev/.asb/housekeeping_cpu` - CPU of the service's five-minute pass by helper, rewritten by
  `service.sh` once a pass: `passes=<n> since=<uptime s> at=<uptime s>`, then `cpu|<helper>|<ms>`
  (user + system time of its processes since boot, 10 ms steps; `periodic` is the half-hourly and
  hourly work, `boot_and_governor` the first two passes' re-applies and the governor check).
  asbdiag prints it as ms per hour, the largest first.
- `/dev/.asb/route_watch_cpu` - CPU of service.sh's sound-route watcher, rewritten once a minute
  while the AUDIO feature is installed: `since=<uptime s> at=<uptime s> ms=<n>` (user + system time
  of the loop's shell and of the processes it started). asbdiag prints it as ms per hour.
- `/dev/.asb/ltpo_touch_stats` - what the LTPO touch watcher did since it started, rewritten when
  the panel reaches its idle rate: `since=<uptime s> touches=<n> writes=<n> holds=<n>` (touches
  after a pause, refresh-rate writes, looks at which the camera or a game held the rate). Removed
  when the watcher ends. asbdiag prints it with the hours it covers.
- `/dev/.asb/shell_cpu_caps` (fix182) — written by service.sh `apply_cpufreq_caps` with mv:
  `profile=`, `screen_on=` (the rung used), `ts=`, then `policyN=kHz` per policy written (the
  request, or the read-back when the kernel rounded it up). The governor trusts it only for
  the running profile while it is the cap owner; `cap_source_*` there is `shell_applied`
  (live == record), `vendor_clamp` (below) or `shell_overridden_up` (above).
- `/dev/.asb/shell_cpu_caps.battery`, `.balanced` (fix183) — the screen-on rung of each manual
  profile, computed by `apply_screen_aware_caps` on every pass whatever profile runs (Smart
  included) without writing a ceiling: `profile=`, `screen_on=1`, `ts=`, `precomputed=1`,
  `policyN=kHz`. The governor uses it when `shell_cpu_caps` names another profile: on a switch
  into Battery/Balanced it writes these values itself, and it hands back what it wrote under a
  thermal cap, the cooldown or the anti-clamp. The full-day logkit copies all three files.
- `prime_escape_skip_warm`, `prime_escape_skip_foreign` — prime bursts not opened: the die
  within 3 C of the sustained-exit mark that would end the burst, or the cores pinned at a
  lower ceiling ASB does not hold (fix126).
- `main_parity_khz`, `main_parity_lifts`, `main_parity_capacity="MAIN,PRIME"` — the main-core
  ceiling Smart raised to the prime's capacity in light idle / moderate on a two-cluster SoC
  (0 = not raised now), how many raises started this session, and the `cpu_capacity` values
  it used (-2 not read yet, -1 unreadable). `desired_cpu_max0` includes the raise (fix130).
- `main_parity_near`, `main_parity_over_khz` — 1 when the raise is the highest main step
  inside the 60% limit because the level step sat over it (taken only when it reaches 90% of
  the prime's capacity); the level step that was over the limit, 0 when none (fix132).
- `writer_hold_bypass` — CPU ceilings/floors sent while their node was backed off after a
  vendor hold: the held value waits out the five minutes, a NEW request is written at once
  (fix133). `writer_node_*` keeps the per-node status (`kernel_floor_higher` = a boost read
  back above ASB's request).

**Screen detection**
- `screen_on_detect="uevent:N,recheck:N,tick:N,display:N"` — which path noticed each wake.
- `screen_off_detect="uevent:N,display:N,tick:N"` — the same for screen-off (fix126).
- `last_sustained_reason` — string label for last SUSTAINED entry cause
- `highload_mode` — `default` | `burst` | `stable` | `auto`

**Session counters** — match `ses_*` family in session_history. `ses_gaming`, `ses_sustained`, `ses_thermal`, `ses_unreachable`, `ses_t_heavy`, `ses_t_gaming`, `ses_t_sustained`, `ses_avg_gap_p0`, `ses_max_gap_p0`, `ses_max_temp`, `ses_auto_degraded`, `ses_t2s`, `ses_t2thermal`, `ses_t2g`, `ses_efficiency`, `ses_recovery`.

**Battery telemetry** — `bat_deep_idle`, `bat_light_idle`, `bat_moderate`, `bat_wake_cycles`, `bat_screen_off`, `bat_ttd`. Seconds and counts.

**Persistent stats** (last N sessions, profile-wide) — `hist_sessions`, `hist_t2s`, `hist_temp`, `hist_gap`, `hist_eff`, `hist_deg`.

**Live derived**
- `sus_pct`, `idle_q`, `cap_eff` — same definitions as in session_history v9
- `intent` — `unknown`/`benchmark`/`idle`/`mixed`/`sleep_idle`
- `hot_fail`, `degrade_at_age`, `profile_deg` — failure counters

**Plan / scheduling**
- `plan_sensor`, `plan_hr`, `plan_ac`, `plan_deep`, `plan_thermal_div` — booleans/ints driving tick-loop work
- `plan_budget`, `plan_prearm`, `plan_used`, `plan_class` — AC budget tracking
- `plan_sensor_budget`, `plan_sensor_used` — sensor-read budget

**P0 control provenance **
- `thermal_control_source` — quoted resolved CPU thermal-zone type currently controlling the governor. It is a source label, not a temperature.
- `thermal_control_zone` — selected CPU thermal-zone number; `-1` means no usable CPU zone has been selected yet.
- `thermal_source_confidence` — integer `0..2`: `0` uninitialized/unavailable, `1` derived CPU fallback or otherwise unvalidated source, `2` primary source cross-checked against CPU peers.
- `thermal_rejected_type` — quoted type label of a rejected candidate such as `socd`; empty when no candidate was rejected.
- `thermal_rejected_raw` — raw integer from the rejected zone. It **must not** be interpreted as °C: Android thermal zones can use different scales. It is evidence for diagnosis only.
- `startup_quarantined` — cumulative number of early boot samples excluded from Smart learning during the settle window. It is a counter, not a current-mode boolean.
- `thermal_spike_holds` — session-local count of isolated upward CPU candidates deferred for exactly one reading. It is not a sensor-fault counter.
- `thermal_spike_last_c` — last deferred candidate in °C; `0` means none recorded since governor start.
- `thermal_spike_last_peer_hi` — hottest valid independent CPU peer in °C for that decision. The selected zone is excluded.
- `thermal_spike_last_peer_n` — number of valid independent CPU peers used for that decision. At least two are required, except for the legacy single-fallback path.
- `thermal_spike_last_epoch` — wall-clock epoch of the last deferral; `0` means none recorded since governor start.

The concurrent native status JSON uses the corresponding fields `thermal_cpu_type`, `thermal_cpu_zone`, `thermal_src_conf`, `thermal_rejected_type`, `thermal_rejected_raw`, and the five `thermal_spike_*` fields above. The shorter `thermal_src_conf` spelling is retained for status JSON compatibility; consumers must not assume that the two files share every key name.

For spike handling, an upward candidate at least 25 °C above the hottest independent peer is held once; a repeated high reading is accepted on the next tick. Shared heating and candidates without sufficient independent peer evidence are accepted immediately. On a first extreme candidate with no cached baseline, `temp_valid=0` and `temp_reason=spike` describe unavailable confirmed temperature, not a valid 0 °C sample. A hold never proves that firmware or the sensor is faulty.

**Battery measurement confidence **
- `battery_window_confidence` — `0` no usable window, `1` one SOC step or less, `2` short but usable window, `3` settled window with material SOC movement.
- `battery_window_reason` — human-readable reason for the current confidence. A live charging sample always has confidence `0` and is excluded from a discharge estimate.
- `battery_current_source` — source name selected for the current/battery estimator.

**Quarantine / user safety**
- `quarantine` — 1 if config-stale detection active
- `user_id`, `quarantine_left` — quarantine status

**Charge-aware (V50)**
- `charging` — 1 while the pack reports Charging
- `smart_charge_assist` — 1 when Smart leans toward performance because plugged + cool
- `smart_charge_cool` — 1 when the cool-charge guard is leaning toward battery (pack warm or screen off while plugged)
- `smart_charge_class` — 0 none, 1 slow (<12W), 2 fast (12–33W), 3 super (≥33W)
- `smart_charge_w_x10` — estimated charge power, W×10, observability only

**Night window learner (V50)**
- `night_auto` — config `night_quiet_auto` mirror
- `night_auto_ready` — 1 once enough nights observed and the learned window is in control
- `night_window_active` — 1 while current time is inside the learned window
- `night_sleep_min`, `night_wake_min` — learned minutes-of-day (-1 until first sample)
- `night_samples` — number of complete nights observed
- `night_samples_accepted`, `night_samples_rejected` — nights learned, and nights turned down because the wake was outside the plausible window (`night_reject_reason` = 1), since the governor started
- `night_drops` — every reason a dark stretch was not learned, with its count since the governor started: `wake_out_of_window` (the rejection above), `not_begun_at_night` (three dark hours that began by day), `late_too_long`, `late_first_held` (one late night against learned hours), `dark_under_3h` (one to three dark hours that began at bedtime)
- `night_chains` — the last four dark stretches, oldest first: `first_off:end:dark_minutes:verdict` with the first two as minutes of the day and the verdict `accepted` or a reason from `night_drops`

---

## `/data/adb/asb/config_last_txn` — config writer provenance 

Plain `key=value` sidecar written atomically by `runtime/asb_config_safe.sh` after every attempted config transaction. Its default directory follows `ASB_CONFIG_STATE`; production resolves that variable to `/data/adb/asb`, while host/staged tests can isolate it. The record is intentionally compact and never contains a config dump, shell stderr or arbitrary path.

| Field | Meaning |
|:--|:--|
| `timestamp` | Unix seconds when the outcome was recorded. |
| `result_class` | Stable outcome class: `success` for a completed transaction, or failure classes such as `validation`, `lock_live`, `lock_stale`, `permission`, `duplicate`, `snapshot`, and `reload`. |
| `reason` | Short human-readable outcome reason; a successful transaction records `applied`. |
| `key` | Optional config key for a single-key transaction. |
| `pre_epoch`, `post_epoch` | `governor.conf` mtime epochs immediately before script startup and at record write; they show that a transaction crossed the expected file-change boundary, but are not a daemon reload acknowledgement. |
| `reload_accepted` | `not_requested` for this writer. The writer is deliberately atomic-only; the governor runtime owns reload acknowledgement. |
| `recovery` | Optional stable label. `legacy_thermal_ceiling` means an unrelated transaction found an inherited, in-range inversion where `sustained_temp_ceiling < sustained_temp_enter`; writer raised the ceiling exactly to the existing `enter` value before normal full validation. It is absent for ordinary transactions and never authorizes an explicit invalid thermal edit. |

`tools/asb_effective_policy.sh`, `asbdiag`, and logkit snapshots expose this record read-only. Absence means no writer transaction was captured yet; it is not an error by itself.

`/data/adb/asb/thermal_manual_point` holds one number (°C): the last throttling point chosen in Manual
mode, or left behind with Stock by an older build. The writer keeps it while Smart or Stock own the point,
puts it back when Manual is chosen again, and removes it when an import (a reset, a restored file) names a point for another mode. The former
marker `thermal_user_set` is no longer written and is removed at boot.

---

## `/data/adb/asb/pdns.applied` and `pdns.prev` — Private DNS per network

`pdns.applied` is the rule in force, one line `transport|mode|server` (`server` empty unless the
mode is `hostname`); no file = no rule in force. `pdns.prev` is the user's own setting, one line
`mode|server`, taken when a rule takes the setting over and given back and removed when the current
network is on Stock, at Stock for both, and at uninstall. If the live setting is no longer the one
in `pdns.applied`, the user changed it: that choice stays, and is what `pdns.prev` holds from the
next rule on. An empty mode or server means the key was absent.

## `/data/adb/asb/net_offload_prev` — Spread Network Load and Transmit Queue

What the two settings give back, one record a line, written before a setting's first write:

| Line | Meaning |
|---|---|
| `V=2` | the file was checked for the mask `fc` that older builds wrote at every boot; without it `asb_net_offload.sh` corrects such records once |
| `RFS_ENTRIES=<n>` | `rps_sock_flow_entries` |
| `RPS:<queue dir>=<mask>` | receive mask; only while `net_rps` is not `stock` |
| `TXQ:<interface>=<n>` | the device's own queue length; only while `net_txqueue` is in force |

On `stock` a setting's lines are used and removed; for `wlan0` the active profile's queue length is
written instead of the recorded one. Uninstall writes the recorded values. No file = both on `stock`.

## `runtime/asb_lsposed.sh status` and `/data/adb/asb/lsposed_verbose_prev` — LSPosed's verbose log (fix187)

Read by the WebUI card *LSPosed Verbose Log* (`lsposed_verbose=keep|off`) and by asbdiag section 0f. `status` prints `key=value` lines:

| Field | Meaning |
|:--|:--|
| `present` | 1 when `/data/adb/lspd` and its `config/modules_config.db` exist. |
| `setting` | The card's value in `governor.conf`. |
| `verbose` | LSPosed's own setting, read from its database by `asb --lspd verbose-get`: `on`, `off`, `default_on` (no row - LSPosed's default, on) or `unknown` (then `reason=no_database|no_sqlite|open_failed|read_failed|unexpected_schema`). |
| `format` | `v1` after the expected Java Boolean/schema was read. |
| `sqlite_rc`, `read_from` | Optional SQLite result and `read_from=copy` when the original DB could not service the real query and the private DB+WAL copy was used. Status obtains these from the same single `verbose-get` output as `verbose`; it does not repeat the read for each field. |
| `log_kib`, `verbose_kib` | Size of LSPosed's log files on disk, all / `verbose_*.log` only. |
| `modules_kib`, `oldlog_kib` | (fix189) `modules_*.log` - what LSPosed modules write themselves (tag LSPosed-Bridge), with no switch in LSPosed - and the previous boot's logs in `log.old`. |
| `pending_reboot` | 1 when ASB wrote the setting after this boot began: the LSPosed daemon reads it only when it starts. |
| `asb_changed` | `asb_changed=1 prev=<value>` while ASB has switched the log off; `prev` is what LSPosed had before. |

On off, older `verbose_*.log` files of this boot are emptied in place (LSPosed deletes the eldest of its current list itself, and a file already gone stalls that until the next boot) and `log.old/verbose_*.log` is deleted. `apply` prints `result=off_after_reboot freed_kib=N`, `already_off freed_kib=N`, `restored prev=<value>`, `untouched`, `absent`, `unsupported reason=...` or `write_failed`. `restore` (uninstall) puts `prev` back whatever the card says.

fix197: off also empties the modules log, which has no switch in LSPosed - every `modules_*.log`, the newest included (truncated in place, like LSPosed's own "clear log"; the daemon appends, so the log grows again from empty), and `log.old/modules_*.log` deleted. `sweep` does only that emptying - no setting write, no record - printing `result=swept freed_kib=N`, `skip` (the card is not off) or `absent`; a loop in service.sh runs it every ten minutes while the card says off. The verbose files of this boot are ordered by the timestamp in their names, not by mtime: truncation sets mtime to now, which would dethrone the file the daemon holds open on the next pass.

`/data/adb/asb/lsposed_verbose_prev` holds LSPosed's value from before ASB's first change (`on` or `default_on`), written only when ASB actually switches the log off and removed when it is put back (a fix187 build also wrote `off` when the log was already off; that record is discarded); `/data/adb/asb/lsposed_verbose_prev_at` is the epoch second of ASB's last write, for `pending_reboot`. The write is the row (`lspd`, 0, `config`, `enable_verbose_log`) of LSPosed's `configs` table, a Java-serialised `java.lang.Boolean`; any other layout is reported as `unexpected_schema` and left alone. Nothing here runs at boot.

dev46: read-only probing executes the actual `configs` statement, or the actual `modules` plus `scope` statements for inventory, before data is emitted. A successful `sqlite_master` read alone is not evidence that those queries work. CANTOPEN/IOERR/READONLY/PERM retries through the private copy, while SQLite SQL/schema errors remain `unexpected_schema` and operational failures remain `read_failed`. A malformed Boolean is distinct from a statement error. Read fallback never intentionally writes LSPosed's directory, and write commands never use the private copy.

---

## `/dev/.asb/auto_battery_state` — V42 persistence

Plain text, exactly two integers space-separated on one line: `<active> <restore_idx>`.

- `active` — `0` or `1`. 1 means auto-battery has switched profile and is waiting for capacity to recover.
- `restore_idx` — profile index to restore on recovery. `-1` if not active. `0`=battery (invalid for restore), `1`=balanced, `2`=performance.

File written by `fsm_auto_battery_persist()` after every state change. Read by `fsm_init()` at daemon start to survive daemon restart/crash without losing the "restore on charge" promise.

`/dev/.asb` is tmpfs, so the file is gone after reboot — that's intentional. After reboot, `restore_idx` would be meaningless anyway (yesterday's session is over).

---

## `perf_trace.txt` — logkit 1s telemetry (V41+)

Pipe-delimited CSV. First non-comment line is the header (also starts with `#`). One row per second during `asb_log_perf.sh` capture.

```
# epoch|date|socd_raw|cpu_prime_raw|cpu_perf_raw|cpullc_raw|shell_f|shell_fr|shell_b|sys_t6|board|battery_tz|p0_cur|p0_max|p6_cur|p6_max|gpu_busy|gpu_clk|gpu_max|gpu_min|gpu_gov|batt_curr|batt_volt|load1|load5|load15|temp|temp_valid|temp_age_s|temp_reason|cpu_type|cpu_zone|skin_zone|surface_zone|skin_temp|surface_hotspot|ses_max_temp|ses_max_surface_temp|board_temp|headroom_valid|headroom_invalid_reason|fallback_type
```

42 columns. Each row is captured by `lk_capture_perf_trace_row` in `_asb_logkit_common.sh`.

**Raw thermal columns** (millidegree-C from `/sys/class/thermal/thermal_zone*/temp`):
- `socd_raw` — SoC die temperature (the master input)
- `cpu_prime_raw`, `cpu_perf_raw`, `cpullc_raw` — per-cluster thermal zones (oryon-prime, oryon-perf, cpu-lc — names vary by SKU)
- `shell_f`, `shell_fr`, `shell_b` — shell/skin sensors front/front-right/back
- `sys_t6` — `sys-therm-6` exterior sensor (V41 surface_hotspot input)
- `board` — board temp from `battery` or `board_thermal` zone
- `battery_tz` — battery thermal zone

**Live cap state**:
- `p0_cur`, `p0_max` — policy0 (LITTLE) scaling_cur_freq / scaling_max_freq
- `p6_cur`, `p6_max` — policy6 (BIG/prime) same

**GPU**:
- `gpu_busy` — % busy from devfreq
- `gpu_clk` — current clock
- `gpu_max`, `gpu_min` — devfreq min/max
- `gpu_gov` — devfreq governor name

**Battery**:
- `batt_curr` (mA, negative=discharging), `batt_volt` (mV)

**Load**:
- `load1`, `load5`, `load15` — Linux load averages

**ASB-derived** (from `/dev/.asb/state` snapshot at row time):
- `temp` — `cap_temp` ASB uses
- `temp_valid` — 1 if last read was OK
- `temp_age_s` — seconds since last successful read
- `temp_reason` — `ok`, another invalid reason string, or `spike` for the one-tick isolated-candidate deferral; `spike` is not a sensor-fault verdict
- `cpu_type` — `g_thermal_cpu_type` resolved name (cpu-1-1-0 etc.)
- `cpu_zone`, `skin_zone`, `surface_zone` — zone IDs ASB picked
- `skin_temp`, `surface_hotspot` — derived combined sensors
- `ses_max_temp`, `ses_max_surface_temp` — running session maxes
- `board_temp` — same as `board` column but from ASB cache
- `headroom_valid`, `headroom_invalid_reason` — headroom path status
- `fallback_type` — `g_thermal_cpu_fallback_type` if SoC die was rejected

---

### `audio_xrun.tsv` — sound lost to underruns, per playing track

`epoch  boot  phase  route  fsm_state  thread  type  track  track_rate  underrun_frames  mixer_underruns`, one row per track that plays at an audio snapshot (entry into an audio phase, hourly), from the `media.audio_flinger` dump that snapshot takes. `underrun_frames` is Android's running total for that track, in frames of `track_rate`; `not_exposed` where the dump has no such column. It also grows when an app stops feeding a stream it did not pause. `mixer_underruns` is the running count of the thread's fast mixer (`-` without one). `audio_trace.txt` carries the same per thread as `af_thread ...` lines.

---

### `codec_timeline.tsv` — Bluetooth codec, sample rate and playback

`epoch  iso  boot  uptime  route  playback  codec  quality  rate  caps_max  want_rate  outcome  rearm  rearm_count  watch  last_event  stack_codec  pb_src`, one row per change. `codec` … `caps_max`, `outcome` … `last_event` come from the codec helper's state file (`none` / `-` without it); `watch` = the helper runs. `playback` (0/1) is the helper's where it has one (`pb_src=helper`), else the recorder's own poll of the audio service (`pb_src=recorder`, exact to the poll interval). `stack_codec` is the Bluetooth stack's readout, "name rate bits"; a row for a start or stop only the recorder saw repeats the readout taken on that route. Files of older builds have no `pb_src` and `-` for playback without the helper.

The digest's `btcodec` row: `bt_s` seconds of playback over Bluetooth (calls not counted), `codec`, `rate`, `caps` of the codec that played the longest (without playback the last one seen), `codecs` how many played, `src` = `helper` or `stack`; `nowatch_s` counts only playback the helper was tracking and then stopped.

---

### `doze_trace.tsv` — time in light and deep Doze per screen-off stretch

`epoch  phase  dur_s  light_ms  deep_ms  light_n  deep_n`, one row when a screen-off phase closes. The figures are the steps of Android's own totals ("Idle mode light time" / "Idle mode full time" and their counts) in the `dumpsys batterystats` the recorder takes at that moment anyway for the wakelock holders. `-` = no figure for this stretch: the first one of the capture, totals that went back (Android resets them on a full charge) or a step longer than the stretch. Android prints no line for a total of zero, so 0 is "not reached" - or a ROM that never reports it. Maintenance windows are not counted.

---

### `wake_gpu_trace.tsv` — the GPU ceiling in the first 20 s after a wake

No header, one row a second: `seconds since the wake | max_pwrlevel | GPU load % | ASB state | thermal_cooldown | devfreq max_freq in MHz` (tab-separated). A phone is capped through one of the two ceiling nodes and leaves the other at the top, so both are kept: a level of 0 beside 450 MHz is a capped GPU. Older captures have four or five columns and only the level.

---

## `battery_trace.txt` — logkit 5s battery telemetry

Pipe-delimited CSV. 29 columns, sampled by `asb_log_battery_sleep.sh` and `asb_log_battery_mixed.sh`.

```
# epoch|date|state|profile|screen|bat_pct|bat_mA|bat_volt|bat_temp_10x|cpu_temp|skin|surface|board|idle_q|bat_deep|bat_light|bat_mod|bat_wake|headroom_pct|headroom_valid|headroom_invalid|thermal_cpu_type|fallback_type|wlan_rx|wlan_tx|rmnet_rx|rmnet_tx|load1|dwell_sec
```

Most columns are reads of /dev/.asb/state with explicit type. `bat_temp_10x` is battery temperature × 10 (147 = 14.7°C). `wlan_rx`/`wlan_tx`/`rmnet_rx`/`rmnet_tx` are total bytes from `/proc/net/dev`.

---

## Full-day derived report artifacts

`phase_ledger.tsv` columns, in order:

```
1  phase        phase label (sleep, idle, gap, active, gaming, audio_*, charging_*)
2  start_epoch  phase start, seconds
3  end_epoch    phase end, seconds
4  start_pct    battery percentage at start
5  end_pct      battery percentage at end
6  max_cpu_c    highest CPU temperature seen in the phase
7  max_surf_c   highest surface temperature seen
8  max_p6_khz   prime-cluster ceiling, duration-weighted mean (not the peak - see below)
9  gpu_avg_pct  mean GPU load
10 throttle     throttle events counted
11 wake_peak    peak wakeup rate
12 awake_pct    share of the phase the SoC was not suspended
13 ma_avg       mean of sampled current; biased high, see the caveats below
14 rmnet_rx     mobile bytes received during the phase
15 rmnet_tx     mobile bytes sent
16 cooldown     ticks the screen-off cooldown clamp was engaged
17 drain_ma     the phase's average drain in mA (0 = none: charging, or no source)
18 drain_src    where 17 came from: cc | soc | sampled | chg | -
```

Columns 17-18 (field log 16729): column 13 averages `current_now` samples, which exist only
while the recorder is awake, so a night at 0.75 %/h read 261 mA. `drain_ma` is the change of
the battery's `charge_counter` over the phase's BOOTTIME span (`cc`) when the gauge exposes a
sane counter - µAh on most devices, mAh on some, told apart by magnitude against
`charge_full`/`charge_full_design` and checked against the battery level - else the SOC drop x
capacity (`soc`), else the sampled mean (`sampled`). A counter that rose inside the phase is
`chg` with 0. The phase summary, the night chain, the digest and the CURRENT / SOC CONSISTENCY
check read column 17 (a ledger without it falls back to column 13); the consistency check
compares only counter drains, and sampled current only for phases awake >= 90 % of the time.

Columns 16-18 are appended rather than inserted for a reason: readers index this file
positionally, so a new field in the middle shifts every column after it and the shift is
silent - the file still parses, the numbers just mean something else.

`asb_log_full_day.sh` writes a tab-delimited `phase_ledger.tsv` with one concrete time interval per detected phase. Its phase summary is **not** a causal energy split: temperature and current fields are sampled observations, Android capacity is integer-quantised, and repeated phase labels may represent disjoint intervals.

Since dev46 the human `gaming` phase requires both `app_hint >= 4` and `app_hint_inferred=0` from the governor state. The native FSM may still enter `GAMING` for an unknown GPU-bound 3D workload; without package-table provenance the recorder leaves that workload `active` instead of claiming that the owner played a game. Missing provenance is not treated as confirmation.

`fsm_media_trace.tsv` retains its original 15 pipe-delimited columns and appends column 16, `app_hint_inferred`: 0 is package-table provenance, 1 is GPU/heat inference, and `-` is unavailable. This lets a report reader distinguish the native FSM state from the human phase without reinterpreting old column indexes.

`recorder_overhead.env` (full-day recorder) is the recorder's own cost: `wakelock` (its
`asb_logkit_<pid>` name), `node` (`ok` when `/sys/power/wake_lock` was writable), `held_cs`
(BOOTTIME centiseconds the recorder held it), `ticks`, `screen_off_ticks`,
`screen_off_held_cs` and `deferred` (`settings` rows, the interim report and the hourly
snapshot left for a screen-on tick). `off_cpu_cs` is the CPU of the screen-off ticks, children
included (centiseconds, part of `cpu_cs`), and `off_dumps` the `dumpsys power` / `dumpsys audio`
runs they made. A screen-off tick holds the lock only around its sysfs/proc rows;
`dumpsys power` is read once per tick. `dumpsys audio` is left out on a screen-off tick when
nothing can have started playing since the last one: no player in it, no running playback
stream (`runtime/asb_audio_activity.sh`), no audio wakelock in this tick's power dump, and at
most ten minutes since. With the screen off and nothing playing, the audio route may therefore
be up to ten minutes old. `_wakelock_report.txt` and the full-day report print it as a
"recorder overhead" line, with the kernel's `asb_logkit_*` total where `/sys/class/wakeup` is
readable; the holder rankings still leave the recorder's own lock out.

`wake_gpu_trace.tsv` (full-day recorder; columns in its own section above) is opt-in: with
`ASB_LK_WAKE_GPU_TRACE=1` in the recorder's environment every screen-on writes 20 rows, one a
second, from the background. Without it the file holds at most one row per wake, when an
ordinary tick happens to fall inside those 20 seconds.

`sampled_current_distribution.txt` maps each positive raw `battery_trace.txt` discharge-current sample to a concrete ledger interval, then groups the mapped samples by phase. It reports the number of samples, the mean sampled mA, and the **median sampled mA**. The median is intentionally resistant to brief outliers; neither figure is a physical whole-phase current average because suspend and gaps between recorder wake-ups are under-sampled. Charging/zero/invalid samples are excluded, and `current_now` values at or above 100000 are normalized from µA to mA for this derived report.

`jank_trace.tsv` (fix121) - UI smoothness, one row per interval between two consecutive
screen-on polls (a screen-off poll or a gap over 180 s starts a new baseline). A poll is
screen-on when Android is awake and its display state (`debug.tracing.screen_state`) is not
off or dozing: with the proximity sensor covered Android stays awake while the display is
off, and that poll is a screen-off one (`screen=0` in `display_trace.txt`), like the
governor's own screen-off state. An empty or unknown display state leaves wakefulness to decide.

```
1  epoch            end of the interval
2  iso_time
3  phase            recorder phase at the end
4  fsm_state        ASB state at both ends, or "mixed" when it changed inside the interval
5  interval_s
6  main_at_cap      lowest policy within 2% of its scaling_max_freq at the end (1/0/-)
7  prime_at_cap     highest policy, same test ("-" on a single-policy SoC)
8  touches          touch_starts delta from the governor's touch watch (fix117), "-" if absent
9  frames           HWUI frames rendered by every app (dumpsys graphicsstats, summed)
10 janky            frames that missed their deadline ("Janky frames", not the legacy count)
11 deadline_missed  "Number Frame deadline missed"
12 slow_ui          "Number Slow UI thread"
13 high_input       "Number High input latency" - a COUNT of input events (it can exceed
                    frames); the report shows it per screen-on minute, never as a share
14 main_cap_pct     share of the interval the lowest policy sat at its ceiling, from
                    cpufreq stats/time_in_state ("-" without kernel stats) - fix125
15 prime_cap_pct    the same for the highest policy
16 fg_pkg           the app in front (top-app cgroup, as the governor reads it since
                    fix124); "-" nothing app-like, "multi" for split screen - fix125
```

The counters are cumulative per package and day, so a delta is what was rendered in the
interval; a negative step (an old day pruned) writes no row. Games drawing on their own
GL/Vulkan surface are not HWUI frames. The report section "UI SMOOTHNESS" aggregates janky%
by phase, by ASB state and by the share of each interval a cluster spent at the ASB ceiling
(columns 14/15); the yes/no lines from columns 6/7 are one reading at the end of an interval.
The digest's `jcap_main` / `jcap_prime` rows split the frames the same way (at the ceiling =
a fifth of the interval or more), carry the interval count of each side (`yes_n`, `no_n`)
and name the measure: `src=tis` for the time share, `src=snap` for the end-of-interval
reading of a capture without it.

`throttle_trace.txt` - one row per recorder poll where a ceiling sat below ASB's profile
rail (`desired_*`):

```
epoch|phase|p0_max=LIVE/HWMAX|p6_max=LIVE/HWMAX|cpu_temp=C|surface=C|cap_owner=WORD|main_by=CAUSE|prime_by=CAUSE|writer=asb|shell
```

`writer=shell` (fix182): a manual profile - the reference was `shell_cpu_max*`, the ceiling
the shell wrote, so the row is a live ceiling under the profile's own cap. In the ownership
verdict `shell` counts as ASB's own, not as a foreign owner.

`p6_max` is the last (prime) policy, compared with `desired_cpu_max_prime` since fix126 (it
was slot 1, a middle cluster on 1+3+2+1 parts). `main_by` / `prime_by` (fix126): `-` at or
above the rail, `asb_trim` the live ceiling is ASB's own trimmed request, `vendor` it is
below what ASB wrote (PowerHAL or kernel thermal), `asb_msm` (fix186) it equals ASB's own
HEAVY/GAMING registration with msm_performance (the governor's headroom reason `own_cap`) - before
fix186 that registration carried the ceiling before the race-to-idle floor - `?` no request
published. They are appended, so readers that split on `cap_owner=` keep working.

`_full_day_report.txt` (fix130): **SCREEN-ON WORK BY CLUSTER** (two-cluster phones) - the
share of screen-on samples with each cluster above a quarter of its top clock, split by whether
the main ceiling's capacity (`cpu_capacity` x ceiling / hardware max) is at least the prime's.
**LIVE WAKELOCK HOLDERS** - partial wakelocks from the `wake_live.txt` power-manager samples
with the screen off: share of samples and the longest single hold, package from `uid_map.txt`
(system uids are named as such). Unlike batterystats it also works while charging.

`wifi_leave_events.log` (fix152) - the leave-bad-Wi-Fi watcher's own lines
(`/data/adb/asb/wifi_fallback.log`, which keeps only 80), copied on every poll from the start
of the capture, each line once: `YYYY-MM-DD HH:MM:SS wifi_fallback: <event>`. The report section
**WI-FI LEAVE** counts releases by reason (out of range, no internet), Wi-Fi given back after
the window and failed disables, the time from the first failing reading of a streak
(`pass 1/N`) to its release (median and longest), and streaks that recovered on their own.

`tools/asb_capture_compare.py` (fix152, host) reads captures and asbdiag reports from folders
or zips and prints these figures per phone model; `--json` saves them, `--baseline` compares a
new set with a saved one. `docs/field_baseline/fix150.json` is the set from the fix150 field
logs.

`mobile_traffic_context.txt` aggregates the existing ledger's selected-rmnet RX+TX counters by phase and lists only phases with at least **32 MiB**. It keeps the phase duration and screen context so a reviewer can identify a potentially material transfer window. It is a report-only context flag: observed bytes may contribute to radio energy in that phase, but they do not prove cause or assign a battery percentage.

---

## `asb_fullday_digest.sh` — the WebUI log-report feed (fix194, extended fix200)

`tools/logkit/asb_fullday_digest.sh [capture_dir]` prints the capture as TAB-separated
`tag\tkey=value\t…` lines on stdout; the WebUI "Log report" page is its only consumer.
With no argument it resolves the running capture from the logkit lock, else the newest
`asb_log_full_day_*` folder under the usual roots. Everything is awk/sed over files the
recorder already wrote - no dumpsys, so it costs nothing and works the same in every
profile, on running and saved captures alike. A missing input only means its line is
absent; consumers must treat every line as optional. Tags in emission order:

```
meta     elapsed_min, target_h, running (1 = capture live), started (YYYY-MM-DD HH:MM
         from the ledger's first phase, may be empty), profile (env.txt current_profile)
zygisk   coverage, state, policy and companion counters as *_start, *_latest, *_delta
zygov    coverage and Governor counters as *_start, *_latest, *_delta (from the state
         blocks of before.txt / after.txt; no additional device read)
cover    on_min, off_min, on_pct          (only with >= 10 min of battery_trace)
drain    pctph, total_drop, hours, ma     (discharging phases only)
phase    name, min, drop (signed), pctph, ma   (phases of 2 min or more, longest first; `ma` = the
                                           phase's current by the charge counter, only when the
                                           counter covered four fifths of it and the level did
                                           not rise in it)
night    dur_min, drop, pctph, awake      (longest idle/sleep chain >= 15 min)
doze     off_min, light, deep (% of off_min), n, deep_n (stretches that reached deep Doze);
         night_min, night_light, night_deep over the night above (from doze_trace.tsv)
idlemax  awake, phase, dur_min            (worst screen-off awake share)
thermal  cpu, surf                        (peak temperatures)
radio    mib                              (ledger rx+tx, >= 0.1 MiB)
wl       pkg, sec                         (top app wakelocks) or "wl  none=1"
crash    count, asb, latest               (tombstones inside the capture window)
sysui    count                            (SystemUI restarts)
throttle clamps, owner
jank     pct, jps, frames                 (screen-on jank headline, from the report)
japp     pkg, frames, pct                 (top four apps; the split-screen "multi"
                                           pseudo-row is dropped)
hz       mode, share, ma                  (per-refresh-rate rows)
asbcost  cpu_msh, writes_h, wakes_h       (ASB's own bill)
capcheck total, ok, vendor, other           (cap_verify readback observations; not unique
                                           writes or an energy outcome)
axrun    route, min, n, ms, lean_min, lean_n, lean_ms   (audio_xrun.tsv, per route: minutes
                                           between two readings of the same track, stretches
                                           with a loss, sound lost; lean_* = the stretches the
                                           governor spent in LIGHT_IDLE/DEEP_IDLE throughout)
                                           or not_exposed=1
audio    spk_min, pctph, ma               (speaker playback, from the phase table whose
                                           header carries pct/h - never the sampled-
                                           current table, which reuses the column for mA)
charge   types                            (e.g. "Fast(17) N/A(197)")
chgh     min, full_min, run_min,          (from charge_trace.txt: minutes on the charger, at 100 %
         peak_c, hot_min, cycles, limit    and the longest of them in one go; peak battery
                                           temperature, minutes at 40 C or more, cycle count, the
                                           night charge limit during the capture; `-` = not given)
wifileave releases, out_of_range, no_internet, returned, failed, recovered
                                           (Wi-Fi Leave action counters from the report)
smart    watching, testing, helped, nothelped, ctxlearn   (smooth| line of
                                           smart_records.txt plus learned contexts)
mwake    n, nights, per_night, typical_s   (night-check snapshot; nights=0 means
                                           no completed night, not a zero average)
cfg      key, value                       (ten advice-relevant switches, read from the
                                           CURRENT config, one line per key)
hist     started, night, drain, jank, cpu, clamps, device, rom, mod, elapsed, on_pct,
         off_min, dm [, cfg, stack, evo, gap]   (earlier finished captures, newest first,
                                           up to seven; see "Report history" below)
error    no_capture                       (nothing found - the only failure line)
```

### Lines the WebUI appends to a saved report's raw block

| Line | Keys | Meaning |
|:--|:--|:--|
| `rwatch` | `schema`, `rules`, `violations` | the contradiction watchdog (report plan I3): `good_vs_action`, `attention_count`, `trend_margin`, `phase_sum`, `screen_off_rate`, `idle_verdict_vs_kpi` |
| `rwatchv` | `rule`, `detail` | one line per violation |
| `rfired` | `report_schema`, `verdicts`, `actions` | report plan I13: the page's schema (1) and every verdict (`domain:state`, comma-separated) and priority action key it showed |
| `applabel` | `pkg`, `label` | the app labels the manager gave, so a re-render off the phone names apps the same way |

They are written by the page, not the digest; a re-render drops `rwatch`, `rwatchv` and `rfired`
and writes them anew. ASB-logs' `scripts/report_rerender.js` and `scripts/report_index.py` read them.

### Report history (`report_history.tsv`, `hist` rows; report plan stage 3)

A finished capture leaves one tab-separated line in `$ASB_LK_STATE_DIR/report_history.tsv`
(default `/data/adb/asb/logkit`), keyed by its start minute, the last 12 kept. The digest of the
next capture prints up to seven earlier lines, newest first, as `hist` rows. Columns:

| # | `hist` key | Meaning |
|:--|:--|:--|
| 1-13 | `started` ... `dm` | as before: start, night and day drain %/h, jank %, CPU peak °C, clamps, device, ROM, module version, minutes, screen-on %, screen-off minutes, drain method (3 = current) |
| 14 | `cfg` | settings fingerprint: the `cfg` keys above as `key:value,...` (values without `,` and `:`), read from the config when the capture's report was written; `-` without a config. A capture whose every network snapshot says Wi-Fi is disabled ends the list with `no_wifi:1` |
| 15 | `stack` | `krilikd_stack_id` from the capture's `stack_timeline.txt`, `-` when unknown |
| 16 | `evo` | `1` when `evo_lab.txt` in the capture has a `win` row whose wall time is at or after the capture start (an Evolution experiment ran inside it), else `0` |
| 17 | `gap` | minutes the recorder did not see: the sum of the down/gap seconds in `reboots.txt`, in minutes |

Lines written before stage 3 have 13 columns; their `hist` rows keep exactly the 13 old fields
and the four keys are absent. The WebUI then shows "What changed" without the "Did the advice
work?" part. The `stackx` row gains `sid` (the same stack id) and the `evo` row gains `in`
(windows inside this capture) for the current capture.

The WebUI compares a metric with the median of the comparable `hist` rows (same device, ROM and
scenario family, at least 30 minutes, no Evolution window in either capture, the same kernel stack
when both know it, gaps under 15 % of the length) and labels it better, worse or within the margin
(one battery-counter step over the window for a rate, 0.3 points of jank, 2 °C). "Did the advice
work?" compares the newest `hist` row's `cfg` with the current `cfg` rows. Which priority actions
were shown is computed by the page, not the digest, so it is kept in the WebView's local storage
(`asb_lr_tips`, keyed by the capture start, the last 12) rather than in the history line.

Buildfix9 adds `sustained_temp_enter` and `perf_ceiling_pct` to the closed `cfg` read whitelist so
existing thermal/jank evidence can name a current value and a bounded recommendation. This does not
make report text executable. Infirmary derives operations only from the existing evidence rules and
accepts only `night_modem_idle=1`, `doze_level=night`, `net_screen_off_lte=1`,
`perf_ceiling_pct=100`, `sustained_temp_mode=smart` or `sustained_temp_enter=65`. Screen-off LTE
additionally requires independently measured long-night drain. Apply requires preview, explicit
confirmation, a fresh pre-write config comparison and saved-config read-back. Traffic volume alone,
an unavailable capture or a value changed since preview cannot authorize a write.

The WebUI parser keys on the tag; unknown tags are kept in `sections` and unknown keys
are preserved, so older WebUIs tolerate newer digests and vice versa. In the `zygisk`
row, a decreasing counter marks a companion restart/reset. If the counter belongs to the
cold-start family, every `launch_*_delta` becomes `unknown`: the total and other outcomes
can look monotonic across the reset by coincidence and cannot be reconciled as one window.
Independent monotonic spawn/ledger counters retain their deltas.

`denylist_spawns` records the root manager's unmount/denylist launch flag. A one-shot cold-start record can be sent before specialization even for a package outside the resident-observer allowlist; no observer then remains in that process. The counter is neither a failed-injection count nor evidence that the allowlist should be changed. `launch_accepted` is only a Governor acknowledgement, not proof of an applied ceiling or an energy benefit.

`excluded_spawns` (dev46) counts companion-side `SPAWN` and legacy `PROCESS_START` frames rejected by the owner's `xpkg=` compatibility exclusion. The app side normally returns before connection, so a nonzero value is most useful during rolling updates or when checking the companion's independent enforcement. It is not a count of hidden mappings, other Zygisk modules, root detections or successful application launches. The standalone observer/asbdiag collector sums it across ABI state files; an older state file without the key contributes zero.

`launch_screen_off` (fix300) counts cold-start requests vetoed by the companion itself when
the Governor has already published `screen=0`. The process-start ledger entry is still
recorded, but no launch datagram is sent and the one-second/20-per-minute launch budget is
not consumed. This counter is a **subset** of `launch_vetoed`, not an additional outcome:
`launch_events = launch_accepted + launch_vetoed + launch_unavailable + launch_throttled`
still holds, subject to the existing snapshot/in-flight caveat. An unknown screen state still
uses the normal fixed-opcode Governor request path.

The `zygov` row projects only these whitelisted numeric keys from `--- state (key=value) ---`:
`zygisk_launch_accepted`, `zygisk_launch_vetoed`, `zygisk_refresh_accepted`,
`zygisk_refresh_vetoed`, `unlock_cold_lifts`, `unlock_cold_extends`, `unlock_cold_long` and
`unlock_cold_trims`. Text outside that block is ignored. A single snapshot yields cumulative
`latest`/`start` values but `delta=unknown`; if any included counter decreases, **all** `zygov`
deltas become `unknown` and `deltas=counter_reset_or_restart`. These are Governor-side request
and lift-window actions, not proof of a hardware ceiling write, continuous control of other
Zygisk modules, improved performance or reduced energy use.

The WebUI **Tweak evidence** card (fix301) combines only existing capture facts: `capcheck`
readback observations, at-cap/below-cap jank associations with both frame populations,
Zygisk/Governor action deltas, LTPO lowered time, Wi-Fi Leave actions, Smart learner decisions
and `asbcost`. The card labels direct observations, associations and snapshot scope separately.
It never converts them into a battery, temperature or smoothness benefit. A causal result needs
a comparable one-variable on-device A/B. An omitted tweak means **not exposed in this capture**,
not unsupported and not zero effect. No collection worker or device read was added for it.

---

### Eternal log plan: per-epoch files and the second digest pass (07.12)

Files the recorder writes once per epoch (a new module build closes an epoch, see `epoch_history.tsv`):

An update that is flashed but not yet restarted into does not close an epoch: the running epoch goes on while `version=` in `module.prop` differs from the version in `runtime/build_manifest.json` or `release-manifest.json`.

| File | Columns / keys | Notes |
|---|---|---|
| `settings_snapshot.tsv` | `file  key  value  stock`; `# schema=<config_schema>` header | Only values that differ from stock, plus `profile current_profile <name> -`. Package lists are written as `list:<n>`, values over 40 characters as `long:<n>`: the snapshot never holds app names. |
| `config_changes.txt` | `epoch\|datetime\|file\|key\|old\|new` | What the user changed during the capture, one row per key. A DNS server is written as `hostname`. The copy of `governor.conf` it is compared with stays in `/data/adb/asb/logkit/cfg_snapshot`, not in the capture folder. |
| `signal_passport.tsv` | `signal  state  source  note` | One row per signal: `cpu_temp`, `skin_temp`, `gpu_load`, `battery_current` (`unit=ua\|ma,sign=...`), `battery_voltage`, `charge_counter`, `full_capacity` (`mah=,design_mah=`), `cycles`, `refresh_rate`, `suspend_stats`, `kernel_energy`. `state` is `ok` or `missing`. |
| `capture_goal.txt` | `goal=night\|day\|game\|check` | The goal picked in the report (`asb_debug_support.sh goal <g>`); copied into each new epoch. |
| `tweak_events.tsv` | `time  tweak  event  value  result` | Rows of `/dev/.asb/tweak_events.tsv` (last 500) written while the capture ran: `dsp music_start_<path> <landed> ok\|fail\|skip`, `charge pause_start <temp_10x> <why>`, `charge pause_end <seconds> ok`, `maint night_run <seconds> <result>`. |
| `epochs/epoch-NNN/epoch_digest.tsv` | digest lines | The closed epoch's digest at closing time. The WebUI recounts a closed epoch with the current digest when opened. |
| `epochs/epoch-NNN/raw_traces_removed.txt` | one line of text | Written when the epoch's raw traces were removed to bound the capture folder. The digest script then answers with the kept `epoch_digest.tsv`. |

The size of the capture folder is bounded when an epoch closes: while it is over `max_mb`, the raw traces (`*_trace.*`, hourly and reboot snapshots, `netstats_uid_*`, `wake_live.txt`, `wake_sources.txt`, `kernel_params.txt`, `bt_lifecycle_snapshots.txt`, `asb_features.txt`, `jank_detail.tsv`, `audio_wakelock_attribution.tsv`) of the oldest closed epochs are removed, oldest first. The newest `keep_epochs` closed epochs, the running epoch, an epoch without a report or with a failed digest and every other file are left alone. The limits are read from `/data/adb/asb/logkit/retention` (`keep_epochs=6`, `max_mb=64` when the file or a key is missing; `max_mb=0` keeps everything).

A capture that has not been stopped is continued in its own folder after a reboot. With no ledger there yet (a reboot during the first minutes of a new epoch) the epoch starts again in the same folder; a reboot while a closed epoch was being moved to `epochs/` finishes that move first, and the history row then ends at the epoch's last battery row.

`epoch_history.tsv` gained `from_build  to_build  summary` (summary: `min=,on_min=,off_min=,on_pctph=,off_pctph=,night_pctph=,jank_pct=`).

Lines the digest's second pass adds (they combine several sections; the first pass is unchanged):

| Tag | Keys | Meaning |
|---|---|---|
| `units` | `cap_mah cap_src mv sign` | Capacity (`passport`, `charge_trace` or `none`) and voltage used for the mA/mW estimates: the average of the screen-on rows of `battery_trace.txt` off the charger, else of the whole trace, else the one reading of the passport. |
| `heat` | `p95 sensor` | Beside the peak: the temperature 95 % of the screen-on readings stay at or below, and the thermal zone the hottest of them came from. The zone sits elsewhere on every SoC, so compare models by `p95`, not by the peak. |
| `kpi` | `id v unit win_min q why ma mw src n` | One key figure per line. `id`: night, idle, screen_use, screen_media, kernel_sleep, sleep_wakes (successful suspends per screen-off hour on battery), sleep_awake (share of that time the CPU was awake, %), smooth, smooth_wake, heat, throttle, asb_cost, stability, bt; `smooth_wake_apps` beside `smooth_wake` when SystemUI can be told apart: late frames at the wakes without the lock screen, always-on display and shade that SystemUI draws, the part to compare across models (the `jwake` row carries the split as `sysui_pct sysui_share rest_pct rest_frames`). `q`: ok, short, nosignal, none. |
| `asbcoston` | `cpu_ms_onh on_min` | V67-test6: the governor's CPU time per screen-on hour. The clock-hour figure (`asb_cost`) also falls when the phone simply sleeps longer. |
| `reccost` | `held_msh off_held_msh off_min ticks_h deferred` | The recorder's own wakelock in ms per hour of the capture, and with the screen off in ms per recorded screen-off hour (`off_min` is that window; `-` without one), samples per hour. |
| `phys`, `physsum` | `rule a b`; `n rules` | Consistency checks between counters: drain_window, cover_sum, screen_counters, sleep_gt_off, phase_sum, temp_zero, current_zero. |
| `sig`, `blind` | `name state src note`; `sig why` | The signal passport; signals the phone does not give. |
| `set`, `setsum`, `setchg` | `file key value stock`; `n schema src`; `at key old new` | Settings that differed from stock; changes during the capture (up to 20). |
| `cfgrec` | `key value` | The capture's own value of each report setting (snapshot first, else the shipped default). |
| `cfgna` | `key reason` | A report setting that had nothing to act on in this capture: `wifi_powersave` with `reason=no_wifi` when every network snapshot says Wi-Fi is disabled. `setverdict` leaves the capture out for that key; its history line carries `no_wifi:1` after the settings in the fingerprint. |
| `jphase`, `jstate` | `phase`/`state intv frames pct jps`, `act_frames act_pct act_jps`, `still_frames still_pct` | Late frames by phase and by regulator state. The `act_*` fields count only the intervals that drew 20 frames a second or more, the `still_*` fields the rest; they are absent without `jank_trace.tsv`. |
| `epoch`, `epochcur` | `id start end reason from to min dir on_min off_min on_pctph off_pctph night_pctph jank_pct`; `id start` | Closed epochs of this capture with the key numbers of `epoch_history.tsv` (`-` when absent), and the current one. |
| `scen`, `nexttime` | `goal night screen charge media`; `do` | Which scenarios the capture covered; what to record next time (night, screen, longer, none). |
| `tl` | `t on pct cpu chg ph` | 15-minute steps for the day strip (at most 400). |
| `tev` | `tweak event n med max ok` | Tweak event journal aggregates. |
| `setverdict` | `key kpi value before after nb na verdict` | R4, "did the setting help": for each report setting (`cfgrec`) and figure (`night`, `drain` in %/h, `jank` in %, `cpu` in °C), the median of earlier captures that ran with another value (`before`, `nb` captures) and with the current one (`after`, `na`, this capture included once finished). Source: `report_history.tsv` lines that carry the settings fingerprint; captures with an Evolution window are left out. `drain`, `jank` and `cpu` compare only captures of the same kind as this one (screen on for half the time or more is a day, less is a night; from `cover` and the history `on_pct`) that ran 120 minutes or longer; `night` keeps every capture. A capture without Wi-Fi (`cfgna`, `no_wifi:1`) is on neither side for a `wifi_*` setting. Lower is better. `verdict`: `few` (fewer than 2 captures on a side), `same` (difference under 15 % of `before`, at least 0.1 / 0.3 / 0.5 / 2 for night / drain / jank / cpu), else `better` or `worse`. Emitted only when both sides have a capture. |

Fields the first pass gained in V67-test6:

| Tag | Field | Meaning |
|---|---|---|
| `jactive` | `out out_pct rest_pct rest_frames` | One app with 30 % or more of its own frames late that makes over half of all late frames. `kpi smooth` then uses `rest_pct` with `why=one_app_left_out`; `pct` still covers every app. |
| `throttle` | `on_batt` | Capped periods with the screen on, off the charger, not ASB's own and at least 8 % under the request (rows without `req=` count whatever the depth). `kpi throttle` uses it. |
| `sysui` | `fw` | Restarts of the whole framework. They enter `crash` only with a system_server crash or watchdog in the dropbox within ten minutes. |

`throttle_trace.txt` rows end with `req=<main>/<prime>`: the ceilings the governor asked for, kHz, 0 when unknown.

The first pass adds one line for it: `hcur  evo=<0|1>  final=<0|1>` (this capture ran an Evolution window; the recorder no longer runs).

`ASB_LK_DIGEST_NO_HISTORY=1` keeps the digest from writing `report_history.tsv` (used for closed epochs).

The report page saves through `runtime/asb_page_export.sh` with kind `report` (`asb_report_<time>.txt`) or
`report_html` (`asb_report_<time>.html`: the page's report blocks with their styles, and the whole text report,
raw block included, inside `<script type="text/plain" id="asb-report-text">`). With the page's private mode on
(`localStorage asb_lr_private=1`), package names (from `data-package` and the raw block) and app labels are
replaced by "App N" in both, longest first, and the text report says so under its title.

---

### Kernel sleep and stack checks (`kstate_trace.tsv`, `tombstones_new.tsv`; owner's Termux checks, 05.12)

`tools/logkit/asb_log_stack.sh` reads these at the recorder's existing tick, with shell built-ins
only (no process is started for them), and once more at the stop. `kstate_trace.tsv`, one row per
tick, tab-separated:

| # | Column | Source |
|:--|:--|:--|
| 1-3 | `epoch`, `boot`, `screen` | tick time, the boot id up to its first `-`, `on`/`off`/`-` from the previous tick's screen state |
| 4-8 | `suspends`, `sleep_ms`, `awake_ms`, `sleep_uah`, `awake_uah` | `/sys/kernel/krilikd/energy`; `-` unless the file follows the kernel's rules (`contract=1`, `source=battery`, the five counters as integers; `docs/fixtures/krilikd/index.json`) |
| 9-13 | `ss_success`, `ss_fail`, `ss_failed_suspend`, `ss_failed_freeze`, `ss_last_failed_dev` | `/sys/power/suspend_stats` |
| 14-16 | `psi_cpu`, `psi_mem`, `psi_io` | `avg10` of the first (`some`) line of `/proc/pressure/{cpu,memory,io}` |
| 17-18 | `sleep_valid_ms`, `awake_valid_ms` | the energy file; equal to `sleep_ms`/`awake_ms` for a first-contract file without them |

`tombstones_new.tsv` lists the files in `/data/tombstones` whose mtime is at or after the capture
start: `name`, `mtime`, `process` (the first word of the `Cmdline:` line) and the `signal` line;
nothing else of a tombstone is copied. A tick rewrites it when a tombstone is newer than the list
(`test -nt`); the boot, change and end snapshots rewrite it too.

`freezer_trace.tsv` counts the frozen app processes, one row an hour for each display state (a dark
one after ten minutes of darkness): `epoch`, `screen` (`on`/`off`), `processes`, `frozen` (by any of
the three signals below, each process once), `by_process` and `by_uid` (`cgroup.freeze` = 1 on the
process or on its uid), `by_events` (`frozen 1` in the process's `cgroup.events`). No file on a phone
without the per-app cgroups. asbdiag prints the same count on its `app_freezer` line.

The stack snapshot in `stack_timeline.txt` (start, every boot, every change, end) also carries
`sched_bore`, `sched_burst_*`, `io_scheduler.<sd*>` (the bracketed scheduler), `zram.<dev>=algo=<active>
mm_stat=<orig> <compr> <mem_used>`, `tcp_congestion`, `krizygisk_diag:` with only the `+`/`-` lines and
the `Result` line of `diagnostics.sh status`, and at start, boot and end `module_load_errors` (the
kernel-log lines with `Unknown symbol`, `disagrees about version` or `module verification failed`).
It names the other modules of the stack by their own `module.prop`: `stack_module.<id>=<version>
code=<versionCode> enabled|disabled` for `krisusfs` (`krisufs` up to its v0.1.3), `krintegrity`, `teesim`, `tricky_store` and
`playintegrityfork` (`krisusfs` and `krintegrity` also as `absent`), and `uname_spoof=yes|no`: `yes` when
`uname -r` differs from the release in `/proc/version`, so `kernel_release` is not the running kernel.
The change signature reads the caps file, `sched_bore`, the TCP algorithm, the I/O schedulers and
the zram algorithm with built-ins, so a change of any of them is snapshotted. With
`kernel_bore=auto` ASB switches `sched_bore` itself; each switch is then one row of
`bore_switches.tsv` (`epoch`, `old`, `new`) and no snapshot. `stackx bore=` is the newer of the last
snapshot and the last row.

`hmbird_switches.tsv` (`epoch`, `old`, `new`, `enable_seq`) has a row for every change of
`/sys/kernel/sched_ext/state` or its start counter, seen at the recorder's ticks; the first row
(`old` = `-`) is the state at the start. OnePlus's HMBird II uses sched_ext for games and the camera,
and while it is `enabled` BORE and FAIR do not place those tasks. Absent on kernels without sched_ext.
Digest row: `hmbird runs on_s last`.

Digest rows (appended; no existing row changes):

- `ksusp rows boots src susp sleep_s awake_s sleep_mah awake_mah svalid_s avalid_s ss_ok ss_fail
  ss_fsusp ss_ffreeze last_dev off_s off_susp nosusp_s nosusp_at psi_cpu psi_mem psi_io`: counter
  deltas summed inside each boot; `src=krilikd` when the energy counter was trusted, else `stats`
  and the energy keys are `-`; `off_s`/`off_susp` are the screen-off time between ticks and the
  suspends in it; `nosusp_s` the longest screen-off stretch without a suspend, starting at
  `nosusp_at` (HH:MM); the PSI values are the peaks.
- `ktomb n procs last lepoch sig ltime`: new tombstones, distinct processes, the latest one's
  process, time and signal name.
- `stackx` gains, after `sid`: `tokens` (caps tokens joined by `,`, `absent` without the file),
  `bore`, `io`, `zram`, `tcp`, `kzres` (the text after `Result`), `kzok`, `kzbad` (the latest
  diagnostics' `+` and `-` lines), `modfail0` and `modfail1` (module load errors at the first and
  the last snapshot).

The WebUI shows `ksusp` as the details section Kernel sleep (`lgr-ksleep`), the new `stackx`
fields in the stack section, and `ktomb` as an alert in Main points and a row in Errors & crashes.

## Zygisk automatic setup, guard and ART local state (fix301)

These files and status rows are local control state, not additional capture workers. They are
listed here because Device diagnostics, the WebUI and host fixtures consume them.

- KriZygisk v3.3 rows of `asb_zygisk_info.sh` (`zygisk_provider` lines): `krizygisk_monitor`
  shows `exec_gate` when `monitor_mode` says `exec_gate` and the monitor still reports
  `tracing` (the KRILIKD kernel reports Zygote execs, init is not traced);
  `krizygisk_monitor_mode=exec_gate|ptrace_init|ptrace_init_detached|ptrace_init_after_gate_safemode|unknown`;
  `krizygisk_zygote32=unsupported (32-bit apps run without modules)` is information only and
  does not mark the runtime partial.

- `/data/adb/asb/k4_probe.txt` keeps asbdiag's camera tuning-file probe (section 6a) for one firmware:
  a first line `# firmware=<build fingerprint> sum=<cksum over the file names, ASB's bind list and the
  keys looked for>`, then the lines as printed. Another firmware or sum reads the files again;
  deleting the file does the same.
- `/data/adb/asb/zygisk_observer/auto` is `version=2`, `mode=observe|launch|battery|auto` and
  `updated=<epoch>`. `asb_zygisk.sh status` exposes `automatic=on|off` and
  `automatic_profile=observe|launch|battery|auto`; an old marker without a recognized `mode` is
  honestly reported as `automatic_profile=legacy`, not as one of the current profiles. Observe
  remains a compatibility profile with observer + ledger only. The three WebUI presets are
  Battery (`battery`: observer + ledger + guard `wakers`, without cold-start or lifecycle
  requests), Performance (`launch`: observer + ledger + cold-start assist, guard off), and Auto
  (`auto`: observer + ledger + cold-start assist + lifecycle hints + guard `wakers`). None of
  them enables ART. `/data/adb/asb/zygisk_observer/auto.before` is the internal pre-automatic
  snapshot used to restore the package list, four observer settings, guard level and ART state;
  it is not telemetry.
- Policy synchronization treats `zygisk/policy` and `zygisk/classes` as one input contract.
  `.rollback.tmp` / `.restore.tmp` files are transient. If classes generation fails after a
  policy replacement, both previous files are restored byte-for-byte, the temporary files are
  removed and the command returns nonzero with `policy=rolled_back reason=classes_write_failed`.
  Policy version 2 accepts at most 64 `pkg=` and 64 `xpkg=` rows. `xpkg=` comes from
  `/data/adb/asb/zygisk_aot_exclude`, wins over the allowlist and suppresses ASB observation,
  ledger and launch assistance for new processes. Duplicate, malformed or protected rows reject
  the entire policy; older native libraries fail closed on the unknown key.
- Cold-start classes use the measured median of up to 15 valid cold launches. Since fix321,
  an enabled LSPosed scope is context only: a hooked app with fewer than `MIN_COLD` (normally
  three) samples keeps the normal bounded launch response even if its first launch was slow.
  It receives `slow` or `fast` only through the same measured threshold as an unhooked app.
  This avoids treating hook presence or one cold outlier as proof of an energy/performance
  cause; it does not manage LSPosed or remove the ordinary cold-start response.
- Guard status adds `sessions_required=2` and dry-run rows
  `pending|PKG|SESSIONS|STARTS|WHY|APPROVED`, where `WHY=loop|waker|loop_on`. Pending evidence is kept across
  reboots for 7 days in `/data/adb/asb/zygisk_guard_pending`; explicit package approvals are persistent in
  `/data/adb/asb/zygisk_guard_approved`. Approval alone and first-session evidence do not write
  AppOps. After the required evidence and approval, the existing active row, baseline, readback
  and exact-restore contract applies. `release PKG` restores that package immediately and removes
  its pending row and approval. Positive exact-alarm, foreground-service and notification
  listener/policy-access evidence produces `protected_alarm`, `protected_fgs` or
  `protected_notifications`; empty/unknown runtime output is not negative proof.
- `/data/adb/asb/zygisk_aot_count` ranks the apps for ART and the automatic observer list:
  `b BOOT_ID`, `h EPOCH` (when the totals were last halved), then `PKG TOTAL THIS_BOOT` for at most
  64 apps. Every 14 days each total is halved and one still above 200 is set to 200, so an app no
  longer used, or one that once restarted in a loop, gives its place to the apps used now. A file
  without the `h` line is halved at the first update.
- `/data/adb/asb/zygisk_aot_charge` contains `state=0|1`, `batch=0|1` and
  `boot=BOOT_ID|unknown`; `last_charge_batch=available|used|unknown` is exposed by ART status.
  `batch=1` prevents another package batch in the same charging session, including after the
  ordinary seven-day per-package retry expires. A missing or malformed battery temperature is
  unknown and blocks compilation; it is never treated as cool.
- `/data/adb/asb/lsp_lite/` (V66, runtime/asb_lsposed_lite.sh) exists once the LSPosed card has
  read its evidence. `evidence` holds `at=EPOCH`, `i|PKG|UID` (installed), `us=ok|none` with
  `u|PKG|LAST_USED_EPOCH` (dumpsys usagestats), `c|MODULE|APP|COUNT` (crash/ANR stacks through
  the module). `journal` lines are `ID|EPOCH|user|auto|ab|scope_del|module_off|module_on|MODULE|APP|USER|PREV|active|undone`
  (nine fields: id, time, kind, action, module, app or `-`, user, previous value, state).
  `written` is the epoch of the last write (`pending_reboot=1` while it is newer than the boot),
  `auto` switches the daily pass on, `auto_at` is its last run, `events` the last 40
  `EPOCH|KIND|WHAT|MODULE|APP` lines and `ab` the A/B state (`module phase t0 dm0 uids cpu_acc
  a_off a_on a_cpu b_off b_on b_cpu result reason profile_changed`, rates x100 %/h, CPU ms/h).
  Status rows: `mod|PKG|ENABLED|SCOPES|REACH|VERDICT|REASONS|BG_PER_DAY|UNUSED|CRASHES` and
  `cand|MODULE|APP|USER|unused|crash|BG_PER_DAY|DAYS_UNUSED|CRASHES|AUTO`.
  Since dev4 the status also prints `heavy_apps=N` (-1 before the first list) and the refresh
  writes `/dev/.asb/lsp_heavy_apps`: one package per line, the apps scoped by an enabled module
  rated `heavy` or `watch` for crashes or background starts (never `system`, `android`, SystemUI
  or the module itself). The governor's smoothness test skips them (`smooth_lsp_skips`).
- `/data/adb/asb/zygisk_aot_exclude` (V66) holds one owner-excluded package per line (at most
  64). ART status adds `exclude|PKG` rows. Commands: `exclude PKG` prints `reset=skipped|started`
  (or `ok|failed` with `ASB_ZA_SYNC=1`), then `observer_policy=synced` and `result=excluded`;
  `include PKG` prints the same sync status and `result=included`. A failed or missing policy
  writer instead prints `observer_policy=failed|unavailable` and
  `result=partial reason=observer_policy`, exits nonzero and leaves the saved owner-list change
  available for an explicit retry. An invalid name prints `result=bad_request` and exits 2. The
  reset writes `event|AT|PKG|reset|BEFORE>AFTER` or `reset_failed`. Only an app whose row says
  `compiled`, or whose compile is in the event log, is reset.

Host fixtures validate parsing, gating and rollback only. They do not prove Android framework
behavior, vendor AppOps semantics, real Zygisk loading, notification latency, thermal response or
battery/performance changes on a phone.

---

## `audio_trace.txt`, `network_trace.txt`, `kernel_params.txt` — provenance snapshots

These are human-readable snapshot streams, not positional CSV schemas. Each block begins with a UTC timestamp and a scenario tag. A missing property, route, sysfs node or PSI endpoint means **unavailable**, not a failed ASB write.

`audio_trace.txt` records the observed playback state and route, then the ASB-requested `bt_a2dp_offload` value, published `persist.asb.dsp.*` state, platform/vendor A2DP-offload blocks, codec hints, active players and the AudioFlinger threads that play (`af_thread`). Device names and app package names in it are written as `<name>` and `<app>`; route type, codec, rates and uid stay. It is evidence for a future offload A/B experiment; it does not enable or disable offload itself.

`offload.state` is deliberately conservative. It reports `offload thread present on an active BT route` only when three signals agree: AudioFlinger names an Offload or Compress thread, the active route is Bluetooth, and playback is running. A thread on its own is **not** treated as proof — it may serve a different output or outlive playback — so that case reports `unknown (thread seen, but route or playback did not corroborate)`. Where the platform or vendor property blocks offload outright the state is `off`. Anything else is `unknown`.

### Bluetooth lifecycle recorder

Every `asb_log_full_day.sh` capture now enables a **bounded, read-only** Bluetooth lifecycle recorder by default. It does not change a Bluetooth setting, profile, codec, route, power state, or audio policy. A tester may explicitly disable it with `ASB_BT_RECONNECT_TRACE=0`, but no extra flag is required for ordinary full-day logging.

The recorder writes two complementary artifacts:

| File | Meaning |
|---|---|
| `bt_lifecycle_events.tsv` | Timestamped lifecycle evidence from a narrow Bluetooth stack-tag allowlist: `connect`, `disconnect`, or `reconnect_literal`. The latter is emitted only when the stack log literally says reconnect; a connection event is never promoted to a guessed reconnect. |
| `bt_lifecycle_context.tsv` | Timestamped capture/phase/hourly/end context with `audio_playing` and `audio_route`. It helps correlate the nearest route/playback state, but is **not** itself an event. |

Event kinds (fix131/fix178): `hfp_audio_connect` / `hfp_audio_disconnect` (the call link, SCO - not a device loss), `a2dp_profile_connect` / `a2dp_profile_disconnect` (including the one-step `2->0` of a lost link and the `A2dpStateMachine` transition), `hfp_profile_disconnect`, `acl_connect` / `acl_disconnect` (the radio link itself; the source column carries only the HCI reason, `ACL reason=<n>` - 8 lost link/timeout, 19 ended by the headset, 22 ended by this phone), `acl_disconnect_le` (a low-energy link of a watch, a tag or a sensor, counted apart), `reconnect_literal`, and the generic fallbacks. The report prints the ACL drops by reason.

`bt_lifecycle_snapshots.txt` (fix178): hourly and phase snapshots of the Bluetooth service, at most 200 lines of 360 characters each, addresses, device names and app package names redacted (`<BT_ADDR> : <name> : <volume> : <state>`, `name:<name>`, `RouteClient: <uid>(<app>)`); the uid stays, `uid_map.txt` is the one place that names it. Each carries the last 20 state changes of every profile state machine on the phone's clock; the report reads them back as "media-profile drops in the Bluetooth service history" - deduplicated across snapshots, devices named A, B... in order of appearance, `what=101` (stack-reported: the headset or the radio link) told apart from `what=2` (asked for on the phone), and the call profile judged dropped / kept only where its own rows bracket the moment within 10 min in an unchanged state. Drops from before the capture started are left out. The digest `bt` row splits them: `interrupt=` came back within three minutes and was not asked for on the phone, `session_end=` is every other one (the case closed, the car left); the key figure `bt` is `interrupt` per hour of Bluetooth playback, and the `btdrop` rows list the first four drops only.

Addresses and device names are not written to either file. The event log has a conservative default cap of 240 records per UTC day (`ASB_BT_RECONNECT_MAX_EVENTS` may lower it). When it is spent the recorder writes `# budget_exhausted_epoch=<epoch>` and keeps only link and profile changes (`acl_*`, `a2dp_profile_*`, `hfp_profile_*`, `reconnect_literal`), up to 200 more that day; the report prints it as "lifecycle recorder limited from ...". Track starts and stops are not events: they go to `bt_lifecycle_stack_evidence.tsv` (second column `stream`; a repeat within 5 s has `dup` there), at most 2000 such lines a day, and `a2dp_session_config` has a row for every change of rate or bits, however soon after the last one, and for the first stream of a new connection, not for repeats. The narrow logcat tag list is intentional: an all-day unfiltered dump would be expensive and privacy-hostile, while the diagnostic question only needs Bluetooth lifecycle evidence. Absence of an event remains inconclusive because vendor builds may use unobserved tags.

Lifecycle: `lk_bt_reconnect_start` at capture start, `lk_bt_reconnect_snapshot` at `before`, at audio-phase entry, hourly, and at `end`, then `lk_bt_reconnect_stop`. `_full_day_report.txt` summarizes the three evidence counts and points to both files. `donor_telemetry_contract` in `tests/asb_system.sh` asserts the functions and call sites so this recorder cannot silently disappear in a merge.


The same rule runs in `tools/asb_diag.sh` and in `tools/logkit/_asb_logkit_common.sh`, and `donor_telemetry_contract` in `tests/asb_system.sh` asserts both. The two copies once diverged — the manual report was tightened while every full-day archive kept the weaker single-signal logic — which is why the assertions test for the *shape* of the verdict rather than its wording.

`network_trace.txt` records live route and TCP state followed by ASB network provenance. For every `net_congestion` and `net_qdisc` global/per-link key the snapshot reports the requested config and the last result from `net_apply_result` (`ok`, `pending`, `failed`, `unavailable`, `not_applied`, or `auto` when nothing is recorded for a key left on auto). A pending Wi-Fi key while the global Wi-Fi switch is off means there is no applicable link, not a failed apply; mobile pending keys retain their own link-waiting semantics. The current kernel qdisc/congestion values remain the live authority. Its `# wifi link` block (fix178) is one `link:` line - frequency and band, RSSI, link speed, Wi-Fi standard - from `cmd wifi status` or the wifi dump; the SSID and BSSID are not recorded. `route_v4:` / `route_v6:` in `# data path` are the default routes of each family, one row per link: `dev`, `congctl` (`global` when the route carries none), `initcwnd` (`-` when none) and, for IPv6, `expires=yes` when the route has a lifetime from the router; `none` when the family has no default route. These rows hold no address and no gateway. `active_queue:` is the root queue of the link in use, `wifi_power_save:` is `on`, `off` or `unreadable` from `iw`.

`/data/adb/asb/net_routes_watch.*` belong to the route watcher (`asb_net_routes.sh watch`): `.lock/pid` is the running watcher (`asb_net_routes.sh alive` answers from it), `.mode` is `monitor`, `poll` or `dormant`, `.exit` is the time and reason of the last end, `.err` the last error of `ip monitor`.

`kernel_params.txt` records ZRAM compression/size/stats where exported and `/proc/pressure/memory` lines. Memory PSI is read-only and must not be interpreted as a request to rebuild ZRAM or alter VM policy. This is specifically designed to distinguish a genuine memory-pressure hypothesis from an unrelated night-drain cause.

---

## `cap_verify.txt` — finalize-time report

Human-readable text report written by `lk_verify_caps()` at capture end. Per-policy line:

```
policy0 (LITTLE) cpus[first]=0 actual_max=1113600 hw_ceiling=3628800
                 profile_expected=614400 asb_declared=0
                 shell_source=shell_overridden_up gov_source=vendor_clamp
                 -> DESYNC_shell_overridden_up (...)
```

Two source verdicts:
- `shell_source` — shell-side independent classification (sees `scaling_max_freq` only)
- `gov_source` — pulled from `/dev/.asb/state`'s `cap_source_p0`/`cap_source_p6` (governor's own classifier)

When they disagree, one of them has a bug. When they agree, the verdict is high-confidence.

---

## `state_transitions.txt` — P0 source transition trace

Written by `lk_emit_state_transitions()` from `status_watch.txt`. A line is emitted for an FSM-state change **or** for a change in thermal CPU source, confidence, rejected type, or rejected raw value. The trace includes `cpu_src`, `conf`, and `rejected=<type>(raw=<raw>)`. Raw values retain their native scale and are not degrees Celsius. This makes a rejected `socd` scale mismatch visible even where the FSM remains in the same state.

---

## `cap_source_summary.txt` — time-in-state aggregate

Written by `lk_emit_cap_source_summary()`. Counts ticks of each `cap_source_*` value across the capture's `status_watch.txt`:

```
===== cap_source summary (tick counts from status_watch) =====
policy0 (LITTLE)  total_ticks=1044
  shell_applied      896  (85.8%)
  vendor_clamp       102  ( 9.8%)
  asb_dynamic         46  ( 4.4%)
```

Designed for the question *"who really controls the CPU caps during this session?"* If `vendor_clamp` dominates BIG, vendor thermal HAL is the real authority; if `asb`/`shell_applied` dominates, ASB writes are sticking.

---

## The WebUI archive: `asb_bundle.txt`

One `key=value` per line beside the logs of `ASB_logs_*.tar.gz`: `bundle_id`, `created`,
`asb_version`, `device`, `install_id`, `diag`, `log`, `log_kb`, `report`, `source_fingerprint`,
`recorder_active`, and what the logs were made on: `kernel_stack` (the `stack_id` of the KRILIKD
capability file, `absent` on another kernel), `zygisk_provider` and `zygisk_version` (from the
provider registry, `unknown` when nothing is identified), `diag_pass`, `diag_fail`, `diag_held`
(the totals of the diagnostic in the archive, empty without one).

---

## When a schema changes

1. **Bump `v` in the JSON producer** (currently `session_history_append_ex` in `asb_governor.c`).
2. **Update this doc** in the same commit. Add a row to the version-history table. Document every new/removed/changed field.
3. **Update consumer scripts** in `tools/logkit/` and `tools/asb_analyze.py` to handle both old and new versions.
4. **CHANGELOG entry** under the release that introduces the new schema.

The state file (`/dev/.asb/state`) has no version field by design — it is always "current" and consumers must search by key, not position. Adding a new key is non-breaking. Removing a key is breaking and requires CHANGELOG mention.
