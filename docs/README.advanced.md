<p align="center">
  <a href="README.advanced.md"><img src="https://img.shields.io/badge/🇬🇧%20English-16a34a?style=flat-square" alt="English"></a>
  <a href="README.advanced.ru.md"><img src="https://img.shields.io/badge/🇷🇺%20Русский-1f2937?style=flat-square" alt="Русский"></a>
</p>

<h1 align="center">AutoSystemBoost — Advanced Guide</h1>

<p align="center">
  <img src="https://raw.githubusercontent.com/krilikd-factory/AutoSystemBoost/main/docs/assets/banner.png" alt="AutoSystemBoost" width="82%">
</p>

<p align="center"><strong>Architecture, policy ownership, Smart evidence, complete controls, diagnostics and source validation.</strong></p>
<p align="center">For advanced users, testers, reviewers and developers who need to know not only what ASB changes, but also when it refuses to change anything.</p>

<p align="center">
  <img src="https://img.shields.io/badge/GOVERNOR-6%20STATES-0f766e?style=for-the-badge" alt="Six governor states">
  <img src="https://img.shields.io/badge/BOUNDS-SCHEMA%203-0ea5e9?style=for-the-badge" alt="Bounds schema 3">
  <img src="https://img.shields.io/badge/WEBUI-85%20CONTROLS-dc2626?style=for-the-badge" alt="Eighty-five WebUI controls">
  <img src="https://img.shields.io/badge/EVIDENCE-FIRST-16a34a?style=for-the-badge" alt="Evidence first">
</p>

<p align="center">
  <img src="https://img.shields.io/badge/SMART-12%20SCENARIO%20BUCKETS-7c3aed?style=for-the-badge" alt="Twelve Smart scenario buckets">
  <img src="https://img.shields.io/badge/FALLBACK-5%20LEVELS-2563eb?style=for-the-badge" alt="Five fallback levels">
  <img src="https://img.shields.io/badge/LEARNING-BOUNDED-475569?style=for-the-badge" alt="Bounded learning">
</p>

<p align="center">
  <a href="../README.md"><img src="https://img.shields.io/badge/🚀_Quick_Start-16a34a?style=for-the-badge&logo=github&logoColor=white" alt="Quick start"></a>
  <a href="README.advanced.md"><img src="https://img.shields.io/badge/🧠_Advanced_Guide-0f766e?style=for-the-badge&logo=github&logoColor=white" alt="Advanced guide"></a>
  <a href="README.ru.md"><img src="https://img.shields.io/badge/🇷🇺_Быстрый_старт-1f2937?style=for-the-badge&logo=github&logoColor=white" alt="Быстрый старт"></a>
  <a href="README.advanced.ru.md"><img src="https://img.shields.io/badge/🇷🇺_Подробное_руководство-334155?style=for-the-badge&logo=github&logoColor=white" alt="Подробное руководство"></a>
</p>

## 📖 1. Purpose and reading contract

This guide describes the current architecture and operational model of ASB. It is intentionally not a release history: implementation details belong here when they help someone configure, test, diagnose or review the module safely.

The short [README.md](../README.md) is the normal entry point. This document assumes that the reader understands root modules, Android system properties, sysfs, basic shell commands and the difference between a requested value and an observed value.

| Term | Meaning in this guide |
|:---|:---|
| **Requested** | What a profile, user setting or native governor asked the system to use. |
| **Effective / observed** | What the relevant interface reports after the request. A successful write syscall alone is not sufficient proof. |
| **Owned** | A setting for which ASB has a defined writer, baseline and restore path. |
| **Vendor-limited** | The firmware, PowerHAL, thermal engine or another platform owner currently imposes a different value. |
| **Not exposed** | The expected evidence or interface was not available through the paths ASB can inspect. It does not prove that the hardware lacks the capability. |
| **Unknown** | There is not enough reliable evidence to make a claim. Unknown is a valid diagnostic result. |
| **Not runtime-discoverable** | The capability cannot be established reliably from the current runtime interfaces. It must not be replaced with a guessed value. |
| **Baseline** | The pre-ASB value saved so an owned setting can be restored rather than left modified. |

> **Central rule:** absence of read-only evidence is not evidence of absence. ASB must not turn an unreadable interface into a confident “unsupported”, “active” or “stock” claim.

## 🧭 2. Design principles

ASB combines a native performance governor, shell runtime appliers, a WebUI, optional audio components and on-demand diagnostics. These pieces share configuration and evidence, but they are not interchangeable owners of the same setting.

| Principle | Practical consequence |
|:---|:---|
| 🧭 **One defined owner per policy path** | Shell and native code do not continuously fight over the same node. Ownership and handover are explicit. |
| 🌡 **Platform thermal protection outranks tuning** | ASB does not disable vendor thermal protection to obtain a benchmark result. A stricter platform clamp can win. |
| 🔍 **Device-derived capabilities** | Frequency bounds and exposed interfaces are discovered on the running device, not copied from an unrelated SoC. |
| 🧪 **Evidence before success** | Diagnostics distinguish selected, written, observed, refused, unavailable and unknown states. |
| 🧠 **Bounded learning** | Smart uses validated windows and gates; a log hint does not become a second settings writer. |
| 🔋 **Profiles remain different** | Battery has its own efficiency policy. It is not silently converted into Smart, and Performance is not a universal literal-kHz recipe. |
| 🕵 **On-demand detailed collection** | Extended captures start when the user asks. Device inventory is read-only and does not gain a permanent polling collector. |
| 🔐 **Data minimisation** | Serial numbers, IMEI, account data and network identifiers are not needed for diagnostics and are not collected for reports. |
| ↩️ **Reversibility** | Baselines, apply records and restore logic are part of the feature, not an afterthought. |
| 📦 **Patch-based module delivery** | The module patches or overlays exposed behaviour through root-module mechanisms; it does not need to embed arbitrary APK files to implement these policies. |

## 🏗️ 3. High-level architecture

| Layer | Main responsibility | Representative sources |
|:---|:---|:---|
| **Module lifecycle** | Installation, boot sequencing, update handover, stock restoration and uninstall. | `customize.sh`, `common/install.sh`, `post-fs-data.sh`, `service.sh`, `uninstall.sh` |
| **Profile policy** | Profile selection, range generation, manual appliers and Stock handover. | `apply_profile.sh`, `profiles/`, `runtime/profile_core.sh`, `runtime/asb_stock_policy.sh` |
| **Device-adaptive bounds** | Read-only discovery, topology identity, OPP-aware synthesis and stale-evidence rejection. | `tools/asb_discover.sh`, `tools/asb_synthesize_bounds.sh`, `runtime/asb_device_bounds.sh` |
| **Native governor** | Metric sampling, finite-state selection, thermal response, Smart evaluation and owned writes. | `src/asb_governor.c`, `src/asb_fsm.h`, `src/asb_writer.h`, `src/asb_smart.h` |
| **Zygisk observer + lifecycle refresh** | Opt-in process start/disconnect telemetry; separately enabled, rate-limited requests make only the existing governor refresh evidence. | `src/zygisk/`, `runtime/asb_zygisk.sh`, `runtime/asb_zygisk_info.sh` |
| **Runtime feature appliers** | Audio, network, Doze, interface, camera, background and vendor-facing controls. | `runtime/asb_*.sh` |
| **WebUI and action interface** | User controls, live monitor, named configurations, device facts, reports and apply feedback. | `webroot/index.html`, `action.sh`, `webroot/config.json` |
| **Audio DSP** | Optional processing chain, route selection, live parameters and audio-effect integration. | `src/DSP/`, `src/DSP_AIDL/`, `runtime/asb_dsp_*.sh` |
| **Diagnostics** | Effective-state inspection, support reports, field captures and comparison tools. | `tools/asb_diag.sh`, `system/bin/asbdiag`, `tools/logkit/`, `tools/*report*.py` |
| **Regression and delivery checks** | Native, shell, WebUI, source-tree and packaging verification. | `tests/`, `tools/asb_full_regression.sh`, `tools/asb_source_regression.sh`, `tools/asb_tree_check.sh` |

The native governor is a running policy component. That must not be confused with the diagnostic collection model: a persistent governor does not imply a persistent extended-log recorder or device-inventory worker.

## 📦 4. Installation, update and removal model

### 🚀 4.1. Normal installation

1. Install the regular release ZIP with Magisk, KernelSU, APatch or a supported derivative.
2. Reboot so boot-time mounts, native components, audio integration and generated device policy can be initialised in the intended order.
3. Open the WebUI and select a profile.
4. Leave optional controls at their defaults until a baseline has been observed.
5. Use **Action**, **Monitor** or `asbdiag` if a requested setting does not appear to take effect.

Do not install several ASB packages in parallel. A test build replaces the existing module through the manager's normal update mechanism.

### 🗄️ 4.2. Settings and learning are different state

ASB keeps user configuration, active-profile information, native learning, generated device bounds, baselines and diagnostic state as separate concepts. This separation matters:

- resetting configuration should not silently become a request to erase every learned observation;
- resetting Smart learning should not be necessary to change an ordinary audio or network option;
- an update can migrate compatible configuration while rejecting stale device evidence;
- a saved configuration is not proof that every option will be supported on another phone;
- a profile selection does not automatically undo unrelated explicit tweaks.

The WebUI provides named configurations, backup/export and separate reset actions. Use a backup before broad experiments, and record the firmware and root environment alongside a test capture.

**ROM-owned optional Settings (buildfix28).** ASB no longer writes the optional DNS Happy Eyeballs priority, assisted-GPS switch, XTRA download endpoints or NTP server list. Current ColorOS builds can reject these vendor/network-policy keys, and replacing endpoint choices is not a verified universal GNSS or battery repair. Historical apply-ledger rows are retained for audit, but a retired unmanaged refusal does not remain an outstanding Action item. Refusals for Settings that ASB still actively manages remain visible and retain read-back and ROM-scoped retry handling.

### ↩️ 4.3. Stock and uninstall are not identical operations

**Stock** withdraws ASB's active profile policy and returns the relevant performance decisions to the ROM. It is useful for A/B comparisons, but a user-selected DSP, camera, network or interface option may still be an independent configuration choice.

**Uninstall** runs the module's restoration path for settings ASB owns. Baselines and ownership records are used to avoid restoring a value over a newer unrelated change blindly. After removal, a reboot is the cleanest way to return mount- and boot-integrated behaviour to the stock environment.

## 🎯 5. Profiles and policy composition

A profile is more than a single CPU maximum. Depending on the exposed device interfaces and user configuration, policy can involve per-policy CPU ranges, GPU behaviour, scheduler utilisation clamps, memory/VM behaviour, thermal response, background policy and other owned controls.

| Profile | Policy intent | Important boundary |
|:---|:---|:---|
| **Smart** | Select and refine behaviour using current workload, scenario history, smoothness, battery and thermal evidence. | Learning never outranks thermal safety, stale-evidence rejection or platform ownership. |
| **Performance** | Preserve high responsiveness and headroom for demanding work. | It does not disable thermal protection or guarantee the hardware maximum in every state. |
| **Balanced** | Provide predictable daily responsiveness with moderate efficiency. | It is not simply Smart with learning disabled; its policy ranges and behaviour are defined separately. |
| **Battery** | Reduce unnecessary peaks and prefer endurance and lower heat. | Its jank guard is bounded insurance, not a second Smart learner. Heavy work may be slower by design. |
| **Stock** | Restore the ROM-controlled policy baseline for comparison or troubleshooting. | It does not mean that every independent optional tweak has been reset to its default. |

### 📉 5.1. Performance ceiling

`perf_ceiling_pct` provides a user-level upper bound on the selected performance policy. It is an additional constraint, not a demand that every cluster always run at that percentage.

The final effective value can be lower because of:

- the profile's own state-dependent range;
- thermal budget or sustained-state policy;
- a vendor clamp;
- a missing or read-only interface;
- an OPP table that does not contain the exact requested frequency;
- another explicit safety gate.

When a value must be snapped to a real OPP table, ASB uses a conservative ceiling rule rather than rounding upward beyond the requested cap.

### 🔀 5.2. Profile switches and transient state

A profile switch can involve several ordered operations: stop or hand over native policy, apply the new ranges, reconcile runtime appliers, publish state and verify effective values. A diagnostic snapshot taken during this interval can be transient.

If `asbdiag` indicates that switching is still in progress, wait for the operation to settle and capture again. Do not infer a permanent ownership conflict from one intermediate sample.

## ⚙️ 6. Native governor

### 🎚️ 6.1. Six states

The governor uses a finite-state model. A state describes the current operating situation; it is not another user-facing profile.

| State | Operating meaning | Typical policy direction |
|:---|:---|:---|
| `DEEP_IDLE` | Screen-off idle or another situation satisfying the deep-idle gates. | Minimise unnecessary performance and background cost without misclassifying active audio, navigation, charging or VPN work as sleep. |
| `LIGHT_IDLE` | Low-intensity screen-on activity or light background work. | Preserve basic responsiveness while avoiding an unnecessary high rail. |
| `MODERATE` | Ordinary interactive work, application activity or moderate sustained load. | Provide useful headroom without treating every burst as gaming. |
| `HEAVY` | Significant CPU/GPU-backed work that does not satisfy the full gaming contract. | Raise available performance while retaining thermal and vendor limits. |
| `SUSTAINED` | Prolonged demanding work or a thermal condition that calls for a sustainable rail. | Trade short-lived peaks for stable performance and controlled heat. |
| `GAMING` | A game/application hint plus corroborating workload evidence. | Prioritise interactive performance; Battery can deliberately suppress this state. |

A high GPU reading alone is not necessarily enough to declare gaming. Likewise, a game hint without sufficient load can be promoted to a heavy state rather than receiving an unconditional maximum-performance policy.

### 🛰️ 6.2. Inputs and corroboration

The governor can combine several classes of metrics:

- per-policy CPU frequency and utilisation-related information;
- system load and core-pressure signals;
- GPU activity where the platform exposes a meaningful interface;
- screen state, touch/launch activity and application hints;
- battery level, charging state and drain-related evidence;
- thermal zones, vendor clamp evidence and sensor-confidence metadata;
- camera/media state and other scenario gates;
- native frame/smoothness records and bounded feedback from the existing log path.

Inputs are validated before arithmetic or policy use. Missing counters, implausible deltas, stale samples and unsupported interfaces must not be converted into a fictitious load value.

### ⏱️ 6.3. Hysteresis, dwell and escalation

Immediate reaction to every sample would cause oscillation and unnecessary writes. The governor therefore uses different concepts for entering, leaving and holding states:

- **dwell time** prevents immediate back-and-forth transitions;
- **separate enter/exit thresholds** provide hysteresis;
- **corroboration** prevents one weak signal from selecting an expensive state;
- **pending-state logic** allows a transition to qualify over more than one observation;
- **thermal and emergency paths** can bypass ordinary performance preferences when safety requires it;
- **write suppression** avoids rewriting a node when the requested value has not changed.

This means that “the load fell for one sample” is not a valid expectation of an immediate state exit. Conversely, touch, launch or a properly corroborated heavy workload can justify faster escalation than ordinary load averaging.

### 🏋️ 6.4. Sustained operation and cool gaming

`SUSTAINED` is not a failure state. Its purpose is to find a performance level the device can maintain without repeatedly hitting severe thermal correction.

`cool_gaming` and the sustained-temperature controls influence how early ASB prefers that sustainable behaviour. They do not turn the phone's thermal sensors off, and they do not guarantee a fixed surface temperature across games, ambient conditions and firmware releases.

`bat_suppress_gaming` keeps the Battery profile out of the gaming policy even when a game is detected. This is intentional: Battery's own performance contract remains meaningful.

### ✍️ 6.5. Writer behaviour and vendor coexistence

The writer compares requested and observed values and records disagreement rather than entering an endless write loop. Important cases include:

| Observation | Interpretation and response |
|:---|:---|
| Observed value equals the request | The request is effective at that moment; no repeated write is needed. |
| Vendor imposes a stricter ceiling | ASB must not fight thermal or platform protection to reclaim a higher cap. |
| Vendor temporarily raises a floor | A touch/launch/QoS boost is not automatically an ASB error or a new permanent baseline. |
| Repeated disagreement persists | Backoff and capability handling reduce pointless writes; diagnostics expose the condition. |
| Interface is absent or read-only | The feature is skipped or reported as unavailable/not exposed; no fake success is emitted. |
| A lease or handover is active | Another defined owner temporarily controls the path, preventing competing writers. |

Writer leases and explicit handover are ownership tools, not a claim that ASB controls every system frequency at all times. Vendor thermal and PowerHAL decisions remain authoritative where the platform enforces them.

## 🧬 7. Device-adaptive CPU bounds

### 🔍 7.1. Why synthesis exists

Fixed frequency values copied from another device are unsafe and often meaningless. ASB discovers the current CPU policy topology and hardware ceilings, then synthesises profile ranges from that evidence.

The discovery path is read-only. Synthesis writes generated configuration data, not new hardware capabilities. If discovery cannot establish identity reliably, import must fail closed rather than reuse an incompatible generated file.

### 🧾 7.2. Bounds schema 3 identity

Schema 3 validates three complementary pieces of provenance:

| Field | What it proves |
|:---|:---|
| `cluster_signature_full` | The complete physical policy/cluster signature, including policies that are not little/mid/big representatives. |
| `logical_roles` | Which discovered policy currently fills each logical role. |
| `policy_map` | Every physical policy's numeric ID, native writer slot, hardware maximum and exposed OPP shape. |

This prevents a fourth policy, changed role, different OPP table or altered writer mapping from passing unnoticed merely because the main three clusters still look familiar.

### 🧩 7.3. `policy_map` format

Each entry uses:

```text
id:slot:hw_max:opp_count:opp_min:opp_max
```

Entries are comma-separated in canonical order.

| Element | Meaning |
|:---|:---|
| `id` | Numeric `cpufreq/policyN` identifier. |
| `slot` | Native logical writer slot, not necessarily the same number as the physical policy ID. |
| `hw_max` | Exposed hardware maximum for that physical policy. |
| `opp_count` | Number of exposed OPP entries, or zero when no usable table is exposed. |
| `opp_min` | Lowest exposed OPP, or zero when the table is not exposed. |
| `opp_max` | Highest exposed OPP, or zero when the table is not exposed. |

The `0/0/0` OPP triplet is a valid evidence shape: **missing `scaling_available_frequencies` does not automatically make the policy unsupported**. Hardware ceilings and other validated interfaces can still permit bounded operation, while the absence of an OPP list remains explicit.

### 🗺️ 7.4. Logical writer slots

| Topology | Slot 0 | Slot 1 | Slot 2 |
|:---|:---|:---|:---|
| **2-policy** | Little | Big | Not used |
| **3-policy** | Little | Mid / big-class middle policy | Prime |
| **4-policy** | Little | Mid / extra-class policy | Prime |

On a 2-policy device, the second physical policy must not be mislabeled as an `extra` role simply because a 3/4-policy parser has such a field. Physical IDs and logical writer slots are deliberately separate.

### 📐 7.5. OPP-aware synthesis

For each generated MIN/CAP/MAX range, ASB uses the policy's measured hardware ceiling and defined profile ratios or policy logic. When an OPP table is exposed, ceiling values snap down to a real entry.

If every exposed OPP is above a requested target, the lowest real OPP is the only valid non-zero ceiling choice. Rounding to the nearest entry would be wrong when it rounds upward, and independent shell/native rounding would create policy disagreement.

Shell import and native import validate the same identity. A schema-2 or otherwise stale file must not be silently reinterpreted as schema 3.

## 🧠 8. Smart learning, decision layers and evidence gates

### 🎓 8.1. What Smart is allowed to learn

Smart is a native, multi-layer policy engine rather than a profile-name switch. It can build scenario-specific evidence from comparable operating windows, estimate the reliability of that evidence and use it to refine performance/efficiency decisions. The goal is to answer questions such as whether additional headroom improves smoothness, whether a lower rail is sufficient, or whether previous thermal/battery behaviour makes a candidate unattractive.

Smart does not learn by blindly writing a new value after every frame spike. A candidate passes through scenario selection, freshness, validity, comparison and cooldown rules before it can influence future policy. Learning supplies a bounded starting point; live workload, thermal, charging and vendor evidence still decide what is acceptable now.

### 🗂️ 8.2. Scenario identity: 12 buckets and hierarchical fallback

Smart distinguishes six dayparts — `SLEEP`, `WAKE`, `MORN`, `DAY`, `EVE` and `LATE` — and separates weekdays from weekends. This produces **12 scenario buckets**: six dayparts × two day classes. The model can therefore reuse a genuinely similar evening or weekend scenario without assuming that every use of the phone at the same hour is equivalent.

| Fallback level | Evidence used | Meaning |
|:---|:---|:---|
| `EXACT` | The matching daypart + weekday/weekend bucket | The most specific learned context available. |
| `DAYPART_ONLY` | The same daypart across the broader day class | Used when the exact bucket is not reliable enough. |
| `CLASS` | Weekday/weekend-class history | A broader behavioural reference, not an exact-scenario claim. |
| `GLOBAL` | Cross-scenario learned history | A conservative general starting point when local evidence is sparse. |
| `SAFE` | Neutral safe baseline | Prevents insufficient evidence from becoming a fabricated precise preference. |

This hierarchy is part of the intelligence, not an error path. A broader fallback can be more truthful than an exact but weakly supported answer.

### 📈 8.3. Confidence, freshness and bounded influence

Each bucket tracks raw observations, effective observations, last-seen time and confidence. Learned outputs are scaled towards a neutral baseline when confidence is low, rather than being applied at full strength merely because a record exists.

| Mechanism | Implementation meaning |
|:---|:---|
| **Effective observations** | Measure how much useful evidence supports the bucket, rather than counting every encounter equally. |
| **Low/high confidence tiers** | The native model defines separate confidence tiers (`350` and `650` on a per-mille scale) and a bounded maximum. |
| **Fresh period** | Evidence up to seven days old is treated as fresh by the decay model. |
| **Stale boundary** | Time decay reaches the stale boundary at 37 days; old behaviour must not dominate indefinitely. |
| **Neutral blending** | Weak confidence pulls learned biases back towards neutral instead of amplifying a guess. |
| **Bounded outputs** | Final alpha and bias values remain inside native limits and cannot override hard safety gates. |

Freshness is not the same as relevance. A fresh observation from an unsuitable charging, thermal or workload scenario can still be ineligible.

### 🎛️ 8.4. What Smart actually controls

Smart can blend Battery-like and Balanced-like CPU bounds and then apply separate, bounded adjustments. It does not randomly toggle the complete WebUI control set.

| Learned bucket value | Policy role |
|:---|:---|
| `alpha_battery_x1000` | Position of the Battery ↔ Balanced performance/efficiency blend. |
| `interactive_bonus_x1000` | Additional bounded allowance for suitable interactive scenarios, separate from idle policy. |
| `idle_bias_x1000` | Preference for restraint versus readiness during idle-related decisions. |
| `sleep_bias_x1000` | Efficiency preference for eligible sleep/night behaviour. |
| `net_conservative_x1000` | Conservatism of related runtime network policy; it is not permission to rewrite every explicit network setting. |

The bucket also retains history for idle quality, wake activity, drain and maximum temperature: `avg_idle_q_x10`, `avg_wph_x10`, `avg_drain_pctph_x10` and `avg_max_temp_x10`. Camera/profile transitions invalidate unsuitable cached decisions rather than carrying a conclusion into a different operating context.

Explicit DSP, camera and other user settings remain user choices. Smart owns its performance/efficiency policy and related native runtime decisions, not an unrestricted licence to change all 85 controls.

### 🌡️ 8.5. Device-relative thermal and drain history

Smart does not apply one absolute “normal temperature” to every OnePlus model. It uses the median thermal history of sufficiently populated buckets to establish a device-relative reference and derive bounded warm/cool adjustments.

| History signal | Possible bounded effect |
|:---|:---|
| Device is warmer than its own relevant norm | Start from a more conservative performance/efficiency position. |
| Device is cooler than its relevant norm | Permit a less defensive starting point when live gates agree. |
| Repeated high drain in comparable history | Add a bounded efficiency nudge instead of waiting for low battery alone. |
| Sparse or stale thermal history | Reduce reliance on the learned norm and retain neutral/live evidence. |

These nudges alter a starting point, not the final authority. The live thermal loop, vendor clamps and safety vetoes have the last word.

### 🌙 8.6. Screen-off, night and low-battery decision layers

Screen-off is not a single scenario. The native override distinguishes an approximate short pause window of **30–120 seconds**, an intermediate window of **120–1800 seconds**, and longer screen-off operation. This helps preserve a sensible return from a brief pause without preventing deeper restraint during a genuinely long idle period.

The night-safe override combines several conditions rather than trusting a clock alone:

- night daypart or learned night context;
- screen-off state;
- not charging;
- no heavy application scenario;
- battery-level eligibility.

The low-battery override uses hysteresis. Entry and exit therefore do not flap around one percentage, and this native efficiency response remains distinct from the separate `auto_battery_enable` profile-switch feature.

Active audio, navigation, VPN, charging, camera and heavy-work evidence can disqualify an otherwise tempting deep-idle conclusion.

### 🔌 8.7. Charge-aware performance and hot-charge protection

Charge-aware policy is a constrained decision matrix, not “plugged in equals maximum speed”. It can consider charging state, screen state, charge power class, battery temperature, SoC temperature and existing safety overrides.

| Condition | Policy consequence |
|:---|:---|
| Cool device, eligible charging scenario | Bounded charge assist may provide additional headroom. |
| Hot battery or hot SoC | Hot-charging protection can suppress the extra allowance. |
| Plugged in with screen off and heat present | The cool guard can favour cooling over unnecessary performance. |
| Existing safety floor or thermal veto | Charge assist does not cancel the floor or override the veto. |
| Charging evidence missing or unsuitable | Do not infer a high-power, cool and safe scenario from the cable alone. |

This is why `charge_aware_enable=1` is permission to evaluate an opportunity, not a guarantee of higher clocks in every charging session.

### 🔥 8.8. App heat, thermal trends and session context

Smart retains bounded per-app heat/drain history using an application hash, heat score, drain score and time decay. Entries are bounded and saved atomically through a temporary file plus `rename()`. This memory can inform later restraint without turning one bad session into a permanent verdict or collecting account/network identifiers.

The thermal path also reacts before a fixed limit is reached:

- a soft thermal pre-lean can reduce avoidable heat build-up;
- a thermal-trend bump considers the rate of heating;
- current temperature and trend remain separate from stale scenario preference;
- session planning can classify the environment as `ENV_QUIET`, noisy or `ENV_HOSTILE`;
- thermal debt and clamp debt from previous sessions can influence the next plan.

| `thermal_veto_reason` | Veto source |
|:---:|:---|
| `1` | Skin/surface thermal constraint. |
| `2` | Junction hard limit. |
| `3` | Junction fallback when skin evidence is unavailable. |
| `4` | Vendor clamps. |
| `5` | Recovery. |

A veto reason explains why extra performance was refused. It is not an error code and must not be “fixed” by fighting the platform owner.

### 🧪 8.9. Evidence pipeline

| Stage | Purpose |
|:---|:---|
| **Scenario selection** | Compare observations from sufficiently similar workload and device conditions. |
| **Freshness check** | Reject data that is too old to describe the current window. |
| **Deduplication** | Prevent repeated delivery of the same hint from counting as independent evidence. |
| **Eligibility gates** | Exclude unsuitable charging, thermal, camera, plateau or scenario conditions. |
| **Bounded A/B window** | Compare alternatives for a limited period rather than making an open-ended change. |
| **Native frame re-evaluation** | Re-read real graphics/smoothness evidence and count each evaluation window once. |
| **Plateau handling** | Stop repeating a comparison that no longer produces useful differentiation. |
| **Cooldown and recheck** | Avoid immediate oscillation while still allowing a concluded result to be revisited later. |
| **Persisted learning** | Save validated results separately from transient hints and user configuration. |

A concluded plateau is not an instruction to test the same alternative continuously. Freshness and recheck rules exist so old decisions do not become unquestionable permanent truth either.

### 🎞️ 8.10. Log-assisted smoothness feedback

The existing log path can provide bounded jank hints that schedule an earlier native smoothness comparison. The log is an input channel, not a policy owner:

1. a hint must be fresh, bounded and deduplicated;
2. the governor checks scenario, charging, thermal, cooldown and plateau gates;
3. the native engine re-reads real `GraphicsStats` evidence;
4. each window is counted once;
5. only the governor's normal decision path can change policy.

This separation is essential. A shell log parser that directly wrote CPU settings would bypass native ownership and could fight the governor.

### 🔍 8.11. Checked feedback parsing and bounded I/O

Feedback numbers are parsed as checked 64-bit values. Parsing uses `strtoull`-style validation with `ERANGE` and overflow checks **before** arithmetic. An enormous counter must be rejected, not wrapped into a plausible small delta.

The governor retains its normal feedback gate and caches file metadata to avoid re-reading an unchanged body. The cache identity includes:

- device ID;
- inode;
- file size;
- modification time with nanoseconds;
- status-change time with nanoseconds.

Atomic replacement is significant: a temp-file write followed by `rename()` must be detected as a new body even when the visible content length happens to match. Directly overwriting a fixture is not an equivalent test of that behaviour.

| Counter | Meaning |
|:---|:---|
| `smooth_log_checks` | Feedback eligibility/cache checks performed. |
| `smooth_log_reads` | Times the feedback body was actually read. |
| `smooth_log_changes` | Observed new or changed feedback bodies. |
| `smooth_log_unchanged` | Checks where the cached body remained unchanged. |

These counters support cost measurement. They do not themselves prove a battery saving.

### 🔋 8.12. Battery, charging and media gates

- `smart_goal` (stage 5) is the explicit user goal from responsiveness (−100) to autonomy (+100); its autonomy half is the former `smart_battery_bias` lean. It is not a learned temperature value.
- `auto_battery_enable` handles low-charge profile switching and previous-profile restoration, independently of ordinary scenario learning.
- `charge_aware_enable` permits the charge-aware decision layer described above only when other gates allow it.
- `smart_media_guard` prevents media-oriented behaviour from being mistaken for an ordinary interactive performance problem.
- Screen-off audio, navigation, VPN and charging can disqualify deep-idle conclusions.

### 🚀 8.13. Prime-core escape

`heavy_prime_escape`, `prime_escape_burst_s` and `prime_escape_rest_s` provide bounded prime-core relief for suitable heavy scenarios. The burst/rest pair is deliberate: a permanent prime lift would defeat the efficiency purpose and increase heat.

The escape is a temporary relaxation within other safety constraints, not an unconditional hardware maximum or an SoC-specific writer.

## 🌡️ 9. Thermal evidence and protection

### 🌡️ 9.1. Multiple temperatures, multiple meanings

CPU, junction, board, skin and battery temperatures answer different questions. ASB can cross-check available thermal zones and attach confidence to a selected source. A derived or disputed source should be shown with lower confidence rather than presented as equally authoritative.

A missing skin/board zone can limit surface-based policy even when CPU temperature remains readable. Conversely, a hot battery is not interchangeable with a CPU die reading.

An isolated upward CPU candidate at least 25 °C above the hottest available independent CPU peer is deferred for one reading. The selected zone cannot corroborate itself, and normally at least two independent peers are required; the legacy single-fallback path remains compatible. A repeated high reading is accepted on the next tick, shared CPU heat is accepted immediately, and insufficient peer evidence does not suppress heat evidence. A first extreme candidate without a cached baseline is marked invalid rather than exposing a fictitious valid 0 °C. The diagnostic hold counters are session-local and do not prove a faulty sensor or a false original reading. Vendor thermal protection remains authoritative.

### 📉 9.2. Adaptive thermal budget

The governor can reduce performance before the platform reaches a severe clamp. This proactive budget is intended to avoid inefficient peak-and-throttle oscillation and make sustained behaviour more predictable.

The budget does not replace the vendor thermal engine. If the platform imposes a stricter limit, that limit wins. ASB must not repeatedly raise a ceiling against an active vendor clamp.

### 🎚️ 9.3. User thermal controls

| Control | Role | Caution |
|:---|:---|:---|
| `sustained_temp_mode` | Chooses stock, Smart-managed or manual sustained-throttling behaviour. | Manual selection changes when ASB starts holding back; it does not move the hardware's physical limits. |
| `sustained_temp_enter` | Sets the manual entry point used by the applicable policy. | A higher value can mean more heat and later restraint; a lower value can reduce peak performance earlier. |
| `perf_ceiling_pct` | Adds an overall performance ceiling. | It is not a temperature target and cannot guarantee a resulting temperature. |
| `cool_gaming` | Biases gaming toward sustainable, cooler behaviour. | Frame-rate results depend on the game and device; no universal gain is promised. |
| `bat_suppress_gaming` | Prevents Battery from entering its gaming state. | Lower game performance in Battery is expected. |

### 🔬 9.4. Thermal diagnostics

A useful thermal report should identify the source, confidence, current limit owner and recent vendor evidence. “ASB requested a higher value” and “the phone is allowed to use it now” are separate statements.

Do not infer that thermal protection is broken just because a current clock is below a profile ceiling. Check for `SUSTAINED`, a thermal cap, vendor ownership, sensor confidence and transient profile-switch state first.

## 🎛️ 10. Complete WebUI control index

The following tables mirror the WebUI's seven configuration groups. Defaults describe the normal initial policy, not a recommendation to reset a working setup. Availability and apply timing remain device-dependent.

Settings marked **Probe-first (X4)** appear in the WebUI only after `runtime/asb_probe.sh` has checked them on the phone (the setting or node exists, keeps a written value and reads it back, and the check leaves the original). A setting that fails is hidden and listed with its reason; asbdiag section 8b2 shows each verdict. `runtime/asb_tweak_passport.tsv` names the probe, the revert owner and the test of each one.

Read-only cards (plan stage 4, `runtime/asb_readouts.sh`, each behind its own probe; they change nothing on the phone):
- **Time at each refresh rate** (Display & Haptics): Android's own SurfaceFlinger running time per rate for today; a closed day is kept with the LTPO settings of that day (28 days). Read when the screen opens and once a day from the half-hourly pass.
- **Line check** (Network → Download Speed): idle latency, latency while downloading and the download rate on the current link, saved with the ramp and queue in use (20 checks, no network names). Only from its button; up to 25 MB from speed.cloudflare.com, a second tap on mobile data.
- **This connection** (top of Network): Wi-Fi band, width, standard, signal and link rates; the mobile data network's type, band and signal; and the ASB settings of this section acting on the link.
- **Battery passport** (Battery → Charging): cycles and capacity as the driver states them (an estimate), a weekly capacity record, time at 40 °C or more and time at 90 % or more, counted in the five-minute pass.
- **Evidence marks (X2)** on the Download Speed rows (from line checks) and on Force LTPO / LTPO idle speed (from the refresh-rate days): helped / no difference / worse / not checked, from at least two measurements on each side.
- **Changed (X3)** in the Configs menu: every setting that differs from stock, its stock value and a button back to it.
- **Kernel**: each wakeup rule shows the night drain before and after it (Y1; "not enough data" under three nights a side); on another kernel the page lists what the KRILIKD kernel would add, from the tokens its caps file announces, with a link to its releases (Y2).
All of them answer in asbdiag section 8b2.

Goal presets and stage 5 (plan X1, S1, S2, S4, Z1):
- **Goals** (Configs menu → Goal presets): twelve presets (incl. Balance and Stock) built only from existing settings that already have their own apply, read-back and tests. Each opens a preview that lists every change as old → new. A value the user set by hand is marked and left as it is unless "Also change the settings I changed myself" is on; a card hidden on this phone is listed as not available and never written. The settings are saved one by one through the normal save path; the first value before any preset is kept in `/data/adb/asb/goal_presets/goals.tsv` (`runtime/asb_goal_presets.sh`), so one button gives back exactly what the user had, and only where the value is still the one the preset set. Why each value:
  - `battery`: Smart leans to battery, the prime lift rests, Wi-Fi sleeps with the screen off, Doze "moderate" (strict levels can delay messages), light GPS/Google trims, LTPO at rest, LTE with the screen off, Auto Battery on. Left out: strict trims, freezing Google services, a CPU cap.
  - `smooth`: the Smooth animation preset, Smart leans to responsiveness, MGLRU with one second of protection for the apps just used, LTPO peak on touch, the media guard off.
  - `games`: game cooling and the game guard step back, no CPU ceiling, heat stays on Smart (vendor thermal protection always stays), Wi-Fi power save Live, charging pauses in games.
  - `sound`: LDAC at its best quality and rate, the high-quality resampler, true-peak and DC guards.
  - `night`: Doze "night", the quiet night window with charging, LTE and Wi-Fi sleep with the screen off, GPS trimmed; nothing that delays alarms.
  - `care`: night charging with the 80 percent limit at night and the heat pause; slower wear, the battery is still full by the alarm.
  - `online`: Wi-Fi power save Live (Off where not offered), smart TX queue, MTU probing, leave a weak Wi-Fi, per-network settings, RPS on all cores; steadier calls and streams.
  - `video`: LTPO matches the video rate, the media guard holds the GPU, the high-quality resampler and the true-peak limiter.
  - `swift`: 0.5x animations, no blur, LTPO peak on touch, the prime lift; snappier, a bit more power.
  - `geek`: everything at its maximum for those who want it: Smart fully on speed, the vendor CPU ceiling always lifted, no ASB caps or game cooling, 0.5x animations, touch rate extreme (experimental, skipped where the probe failed), best audio and network. Vendor thermal protection always stays; costs battery and warmth.
  - `balance`: every key the presets touch back to ASB's default.
  - `stock`: every row of the Changed page back to its stock value (X3).

| Preset | Sets | Why |
|:---|:---|:---|
| Battery life | `smart_goal`=50, `heavy_prime_escape`=0, `smart_media_guard`=1, `cpu_vendor_unlock`=off, `wifi_powersave`=screen_off, `wifi_scan_throttle`=1, `doze_level`=moderate, `gnss_trim`=1, `gms_trim`=lite, `ltpo_video`=1, `ltpo_force`=1, `ltpo_peak_force`=0, `net_screen_off_lte`=1, `auto_battery_enable`=1, `auto_battery_saver`=1, `cool_gaming`=1, `bat_suppress_gaming`=1 | Smart leans to battery, no prime-core lift or vendor ceiling lift; Wi-Fi saves power with the screen off and scans less; Doze moderate; background GPS and Google services trimmed; LTPO may drop the refresh rate (video included) and no forced peak on touch; LTE with the screen off; Auto Battery with Android's saver; games stay cool. |
| Smoothness | `anim_window`=7, `anim_transition`=7, `anim_animator`=6 (the existing Smooth animation preset: 1.25× window and transition, 1× animator), `smart_goal`=−50, `heavy_prime_escape`=1, `mglru_mode`=on, `kernel_mglru_min_ttl`=1000, `ltpo_force`=1, `ltpo_peak_force`=1, `smart_media_guard`=0 | Animations as the existing Smooth preset, Smart leans to responsiveness with the prime-core lift, full MGLRU with one second of protection for apps just used (fewer reload freezes), the panel maximum on touch, the media guard off so long videos are not held back. |
| Sound | `bt_ldac_quality`=max, `bt_ldac_rate`=max, `audio_resampler`=high, `dsp_true_peak`=1, `dsp_dc_protect`=1 | LDAC at its highest quality and sample rate, the high-quality resampler, the DSP true-peak limiter and DC protection. Not touched: the DAC Hi-Fi path (no headphone jack), volume steps and the audio profile (taste, not quality). |
| Games | `cool_gaming`=0, `bat_suppress_gaming`=0, `perf_ceiling_pct`=100, `sustained_temp_mode`=smart, `heavy_prime_escape`=1, `smart_goal`=−50, `wifi_powersave`=live (off where Live is hidden), `charge_pause`=game (only where its probe passed) | Game cooling and the Battery-profile game guard step back, no CPU ceiling, heat handling stays on Smart (the vendor's thermal protection always stays), Smart leans to responsiveness, Wi-Fi power save off while a game is in front, charging pauses in games. |
| Night | `doze_level`=night, `night_quiet_enable`=1, `night_quiet_charge`=1, `net_screen_off_lte`=1, `wifi_powersave`=screen_off, `gnss_trim`=1 | Deep sleep only in the learned night window, night quiet (sensors polled less, quiet charging), LTE and Wi-Fi power saving with the screen off, GPS trimmed. |
| Battery care | `night_charge_enable`=1, `charge_limit_mode`=night, `charge_limit_pct`=80, `night_quiet_charge`=1, `charge_pause`=heat | Night charging that finishes by morning, the 80 % limit at night, quiet charging, charging pauses when the battery is hot (only where the probe passed). |
| Online | `wifi_powersave`=live (off where Live is hidden), `net_txqueue`=smart, `net_mtu_probing`=on, `net_wifi_leave`=weak, `net_per_network`=1, `net_rps`=all | Steady connection: Wi-Fi power saving only when idle, smart transmit queue, MTU probing, leave a weak Wi-Fi early, per-network tuning, receive work on all cores. |
| Video | `ltpo_force`=1, `ltpo_video`=1, `smart_media_guard`=1, `audio_resampler`=high, `dsp_true_peak`=1 | Lower refresh for video, media guard so playback is not cut by the governor, high-quality resampler and the true-peak limiter. |
| Swift | `anim_window`=2, `anim_transition`=2, `anim_animator`=6, `disable_blur`=1, `ltpo_force`=1, `ltpo_peak_force`=1, `heavy_prime_escape`=1 | Short animations, no blur, peak refresh on touch, the prime-core lift for heavy apps. |
| Maximum (for geeks) | Games + Smoothness + Sound + Online together, plus `smart_goal`=−100, `cpu_vendor_unlock`=always, `touch_report_rate`=extreme, `app_freezer`=on (27 values, see `X1_SETS`) | Everything at full: Smart leans fully to speed, the vendor CPU limit stays unlocked, experimental touch rate and freezer on. Costs battery and heat; the vendor's thermal protection always stays. |
| Balance | every value the presets above can set, back to ASB's default | A way back to ASB's own middle without touching unrelated settings. |
| Stock | every row of Configs → Changed (X3) back to its stock value | The same list and values as the Changed page. |

- **Memory profile** (S4, Interface → Services, behind the `mem_profile` probe): More apps (`mglru_mode`=on, `kernel_mglru_min_ttl`=stock, `app_freezer`=on, `phantom_procs`=relaxed: full MGLRU keeps background apps most consistently, no protection window, the freezer keeps cached apps off the CPU), Balance (ASB defaults of the four keys), Fast (`mglru_mode`=on, `kernel_mglru_min_ttl`=1000, `app_freezer`=on, `phantom_procs`=strict: one second of protection for the apps just used, Android's limit of 32 extra child processes). Same preview, own-value marks and one-button revert; the card shows the apps in memory now so the user can compare. Not measured on a phone here.
- **My Android tweaks** (S1, Infirmary, first section, behind the `own_tweaks` probe): the user's own Settings keys in the system, secure and global tables only. Protected keys (setup, ADB, lock screen, accessibility, input method, location, ASB's own keys and anything in the ASB baseline) are refused. The original is stored before the first write and a refused write is undone at once. Two starts in a row without a finished boot while own tweaks are held trip a fuse (counted in post-fs-data): the next service start gives every original back before anything else and switches own tweaks off; Safe mode does the same. The settings catcher takes a snapshot and lists which keys changed since then.
- **App card** (S2/Z1, from the Zygisk app lists): standby bucket, background run mode, Doze whitelist and ASB lists of one user app in one read. "Like a messenger" adds it to the existing notification fix; "Put to sleep" sets the restricted bucket and denies background run, keeping what it found; "Undo" gives back only what still reads as ASB left it.
- New live keys: `wifi_powersave`=live (N4), `net_per_network` (N2), `charge_pause` (B2), `night_quiet_charge` (B6), `feel_night_dim` (E4), `ui_back_left`/`ui_back_right`/`ui_statusbar_icons` (I4); each is probe-first (X4) with its revert tested.
- Readouts only, no switch (research items): camera files per sensor or video mode (K4), shutter sound, torch steps and extra-lens access lists (K7), emoji and font locations (I3), per-app refresh rate (E1: the governor owns `peak_refresh_rate` already, a second owner would need a governor rebuild), touch report rate (E6: no standard touch node; the vendor node of either oplus tree, /proc/touchscreen or /proc/touchpanel, is named and the entry names of both are listed, never a value, never written; E6b names the multi-touch input device, its driver and attribute names, and touch-like names under /proc, /sys/kernel and /dev; E6c gives that device's sysfs path, touch-like loaded modules and spi/i2c/platform drivers, and the entry names of a touch directory under /proc; E6d lists devices actually bound to touch-related spi/i2c/platform drivers, their attribute names including one level of touch-specific groups, and touch-related vendor VINTF manifest filenames and HAL names from their static declarations. E6d lists up to eight devices, 24 attribute names per device, eight manifests and eight HAL names. It does not read or write attribute values or query HAL services). `runtime/asb_readouts.sh stage5` prints them; asbdiag section 8b2 shows them with the stage 5 state.

  `E6e` also reports bound driver names when their device aliases contain rejected characters, looks for named touch interfaces under `/sys/class`, `/sys/kernel` and `/sys/devices/virtual`, and extracts HAL declaration names from the main vendor and ODM VINTF manifests. It lists up to eight bound drivers, six sysfs interfaces with up to 24 names each, and eight HAL names.

  `E6f` goes one step further for drivers that expose a control device (OnePlus 15: `syna_tcm2` with `synaptics_tcm_hbp/tcm0`). It lists the entry names inside each child device of a named touch interface (once per real directory), the entry names inside every device bound to a touch driver (a name with rejected characters is shown as `dev0`, `dev1`…), one level into their real subdirectories (a subdirectory with no names is marked `~link` when it points at another device, `~denied` when this shell may not list it, `~empty` otherwise), and touch-family names in `/dev` (`tcm`, `syna`, `touch`, `tp`). It lists up to four child devices, four bound devices with 40 names each, and eight `/dev` names. Nothing is opened for reading or writing.
  `E6g` follows the `/dev` door when the driver offers no setting in sysfs (OnePlus 15: an empty `sysfs/` group under `syna_tcm2`). For each touch `/dev` node it shows the node type, owner and SELinux type; the names of up to six processes that hold it open (read from `/proc/<pid>/fd` links); vendor and odm init files that mention touch or the node, and their touch services; and touch-named programs in `vendor/bin` and `odm/bin`. The node itself is never opened.
  `E6h` names what the vendor touch HAL offers when nothing holds the `/dev` node open (OnePlus 15: `touchDaemon`, `vendor.touch-aidl-2`): the binder interfaces its init files declare, the touch services registered right now and method-like names inside its binaries (for example a report-rate or node-write call). Names only; nothing is called. A report-rate switch would go through that HAL call, never raw writes to the chip, and only after the owner's decision.
  `audio path (A1)` (asbdiag, DSP section) lists every output AudioFlinger is playing on at that moment, one line each: thread name and type, output flags (deep buffer, offload, low latency, spatializer), device, HAL buffer size, sample rate and format, the usages of the active tracks with their gain, and every effect on that output with its on/off state. Collect asbdiag once while a song plays and once while the same file rings to see which output and which vendor effects each one gets. Read only; usages, never package names or client ids; `none` when nothing plays.

### 🔋 10.1. Battery

| Key | WebUI name | Default | Advanced behaviour / test focus |
|:---|:---|:---:|:---|
| `auto_battery_enable` | Auto Battery Profile | `1` | Low-charge Battery switch and previous-profile restoration; test across charge thresholds and manual profile changes. |
| `auto_battery_low_pct` | Battery Profile At | `20` | Charge level at which Auto Battery switches to Battery; the writer and the WebUI keep it below the return level. |
| `auto_battery_high_pct` | Return At | `21` | Charge level at which the previous profile comes back; a wider gap prevents switching back and forth. |
| `auto_battery_saver` | Battery Saver With Battery Profile | `0` | Also turns Android battery saver on when Auto Battery enters Battery and off on the way back, through a ledger; a saver the user turned on is never turned off. Probe-first (X4). |
| `charge_limit_mode` | Charge Limit Mode | `night` | `night` keeps the limit inside the night window, `always` whenever a charger is connected and resumes 3 points below the limit. Needs `night_charge_enable`; only standard power-supply nodes. "Charge to 100 % once" lifts the hold until unplug. Probe-first (X4). |
| `charge_limit_pct` | Charge Limit | `80` | 70/80/85/90 %. ASB never discharges a battery that is already above it. |
| `smart_goal` | Smart Goal | `0` | −100 responsiveness … +100 autonomy; replaces `smart_battery_bias` (600 = +100). Verify that thermal and scenario gates still apply. |
| `heavy_prime_escape` | Prime Core Lift | `1` | Enables bounded prime relief in eligible heavy scenarios. |
| `prime_escape_burst_s` | Prime Lift Length | `20` | Duration of each permitted prime-core lift; not a permanent maximum-frequency request. |
| `prime_escape_rest_s` | Pause Between Lifts | `40` | Cooling/rest interval between lifts; test burst-plus-rest behaviour rather than one sample. |
| `smart_media_guard` | Smart Media Guard | `0` | Separates suitable media scenarios from ordinary interactive escalation. |
| `charge_aware_enable` | Charge-Aware Mode | `1` | Allows additional headroom on a charger when temperature and other evidence permit. |
| `doze_level` | Deep Sleep | `stock` | Stock/night/moderate/aggressive idle timing; aggressive modes can delay notifications. |
| `doze_trim_whitelist` | Trim Doze Exemptions | `0` | Trims exemptions only for eligible user applications; verify messaging and automation behaviour. |
| `wakelock_action` | Act on Wakelocks | `0` | Enables optional action beyond observation; a wakelock name alone is not proof of a faulty app. |
| `wakelock_fitness` | Fitness Apps & Wakelocks | `protect` | `protect`/`limit`/`strict`: limit = WAKE_LOCK app-op ignore for step/fitness apps; strict also applies Android's "Restricted" background setting to an app the ROM is seen ignoring that limit for. Watch and band companions are never touched. Every mode is handed back. |
| `gnss_trim` | Trim Background GPS | `0` | Restrains background location work without treating foreground navigation as unnecessary. |
| `night_quiet_enable` | Quiet Night | `1` | Reduces optional ASB activity in the night window; does not disable the native safety path. |
| `night_quiet_hour_start` | Quiet Night From | `23` | Fallback start hour until the sleep window is learned. |
| `night_quiet_hour_end` | Quiet Night Until | `6` | Fallback end hour; the window may cross midnight. |
| `charge_pause` | Pause Charging | `off` | Off/game/heat/both: on the charger the battery stops taking charge (standard `charge_behaviour` = inhibit-charge) in a game, at 40 °C or more (released at 38 °C), or both. Shown only after a 10-second test on this phone showed the battery holds without draining; a drop while paused releases it and hides the card. The night charge limit comes first. Probe-first (X4). |
| `night_quiet_charge` | Gentle Night Charging | `0` | In the quiet night hours the standard `constant_charge_current` goes to half of the phone's own maximum (never below 1 A, never above what the phone chose); full speed in the last hour. A value changed by someone else is left. Probe-first (X4). |
| `sustained_temp_mode` | Throttling Point | `smart` | Selects stock, Smart or manual sustained-temperature policy. |
| `sustained_temp_enter` | Throttling Temperature | `65` | Manual entry value for the applicable sustained policy; not a vendor thermal-limit override. |
| `perf_ceiling_pct` | Performance Ceiling | `100` | Additional profile-level cap; final clocks can be lower because of state, OPPs or vendor limits. |
| `cpu_vendor_unlock` | Vendor CPU Ceiling | `perf` | `off`/`perf`/`always`: lifts the ROM's own msm_performance ceiling and the OPlus game-scene ceiling to each CPU's hardware maximum (Performance profile only by default), locks the node against vendor rewrites and hands the original values back. Qualcomm only; stays out of the way when another ceiling module is enabled. ASB's thermal rails still apply. |
| `cool_gaming` | Cool Gaming | `1` | Prefers sustainable game behaviour over unrestrained peaks. |
| `bat_suppress_gaming` | No Game Mode on Battery Profile | `1` | Preserves Battery's distinct efficiency policy under game load. |
| `BG_TRIM_LEVEL` | Background Trim Level | `safe` | Controls background trimming intensity; aggressive trimming can reload apps. The pass at boot follows the same setting. |
| `mglru_hold` | Keep Apps In Memory (legacy) | `stock` | Retired key kept only so old snapshots import. It writes nothing; an update carries Hold into `kernel_mglru_min_ttl=1000` and Aggressive into `2000` once, then resets this key to `stock`. |
| `gms_trim` | Google Services Trim | `stock` | Lite/strict background trimming for selected Google Services behaviour. |
| `gms_freeze` | Freeze Google Components | `off` | Safe/more/max component restraint; test push, location, casting and account-dependent functions. |

### 🌐 10.2. Network

| Key | WebUI name | Default | Advanced behaviour / test focus |
|:---|:---|:---:|:---|
| `radio_policy_enable` | Cellular / radio controls | `0` | Explicit master choice for ASB cellular/radio policy; off leaves the relevant Android behaviour alone. |
| `night_modem_idle` | Quiet Radio at Night | `0` | Optional night-time radio restraint; test message delivery and connectivity. |
| `net_screen_off_lte` | LTE While Screen Off | `0` | Controls screen-off cellular policy where supported. |
| `net_lte_light` | 5G Only When Needed | `0` | Need-based 5G policy; signal and carrier behaviour can dominate results. |
| `net_congestion` | Download Ramp · other links | `auto` | Runtime-discovered TCP algorithms, including BBR/CUBIC and exposed BIC/Westwood/custom variants; availability and readback are checked per route. |
| `net_congestion_wifi` | Download Ramp · WiFi | `auto` | Per-Wi-Fi congestion control, applied only when the route and algorithm are available. No universal battery or throughput winner is inferred from a name. |
| `net_congestion_mobile` | Download Ramp · mobile | `auto` | Per-mobile congestion control; verify the live interface. Behaviour depends on the algorithm, RTT, loss, buffers and qdisc. |
| `net_qdisc` | Packet Queue · other links | `auto` | Auto/`fq`/`fq_codel`/`cake` for other links. |
| `net_qdisc_wifi` | Packet Queue · WiFi | `auto` | Queue discipline for Wi-Fi when supported by the kernel and interface. |
| `net_qdisc_mobile` | Packet Queue · mobile | `auto` | Queue discipline for mobile routes; do not infer success from a configuration value. |
| `net_rps` | Spread Network Load | `stock` | Stock/little/all receive-packet distribution across eligible CPUs. |
| `net_txqueue` | Transmit Queue | `stock` | Stock/short/shorter transmit-queue policy; shorter is not universally lower latency under every driver. |
| `net_route_tune` | Network Buffers | `auto` | Auto/off/conservative/aggressive buffer policy; aggressive values can increase memory use and bufferbloat. |
| `net_mtu_probing` | TCP MTU Recovery | `stock` | Optional TCP MTU recovery; test path-MTU problems separately from bandwidth. |
| `wifi_country` | WiFi Region | `auto` | Automatic or selected regulatory region; use only the legally correct region for the device location. |
| `wifi_scan_throttle` | WiFi Scan Rate | `2` | Scan restraint level; stronger restraint can delay new-network discovery and roaming decisions. |
| `net_wifi_leave` | Leave Bad Wi-Fi | `off` | Off/weak/unusable/aggressive fallback policy; can increase mobile-data use. |
| `net_wifi_leave_dbm` | Leave Wi-Fi Below | `-80` | −95…−60 dBm signal level for the weak/unusable/aggressive rungs; the WebUI shows the live signal of the current link. Probe-first (X4). |
| `pdns_wifi` | Private DNS on Wi-Fi | `stock` | `stock`/`off`/`auto`/`host` for Android private DNS while on Wi-Fi; re-applied when the default route changes; one Wi-Fi can be kept on plain DNS (stored as a hash, not by name). A network on Stock, or both, gets back the mode and server you had before the rule, or set since. Probe-first (X4). |
| `pdns_wifi_host` | Wi-Fi DNS Server | `none` | DNS-over-TLS hostname for `host`; anything that is not a hostname falls back to `auto`. |
| `pdns_mobile` | Private DNS on Mobile Data | `stock` | The same modes while on mobile data. |
| `pdns_mobile_host` | Mobile DNS Server | `none` | DNS-over-TLS hostname for mobile `host`. |
| `wifi_powersave` | WiFi Power Save | `off` | Off/screen-off/always/live power saving; latency and throughput can change. Live: on, off while a game is in front (seen at once), during a phone call or a voice/video call in an app (noticed within two minutes); no worker of its own. Live is probe-first (X4). |
| `net_per_network` | Best Setting Per Network | `0` | Per Wi-Fi network or mobile operator, the download ramp and queue that measured best there in the Line check (two variants, two checks each, a clear lead); otherwise the Download Speed settings apply. A network is a checksum of its name, the name is not stored. Probe-first (X4). |

#### 🔎 Network verification rules

A valid network test identifies the exact route and interface. Wi-Fi results must not be collected while traffic actually uses a mobile interface, and a VPN can change the observable path. Compare the same server, signal conditions, time window and workload.

`auto` is a deliberate non-write/hand-back choice where defined, not a hidden promise that ASB selected the fastest algorithm. Kernel support for BBR, `cake` or another option must be established from live evidence.

### 🎵 10.3. Audio

| Key | WebUI name | Default | Advanced behaviour / test focus |
|:---|:---|:---:|:---|
| `audio_profile` | Audio Profile | `stock` | Stock/base, `eq_compat` for an external processor, or Hi-Fi. `eq_compat` intentionally disables ASB DSP on the shared stream. |
| `audio_dac_hifi` | Hi-Fi DAC (mixer) | `0` | `0` off, `1` class H amplifier (`CLS_H_HIFI`), `2` class AB amplifier (`CLS_AB_HIFI`: fixed rail, more power and heat); headphone companders off in both. Codec mixer configuration where exposed; reboot-dependent and not proof of a particular audible improvement. |
| `media_loudness` | Media Loudness | `stock` | System media-volume curves, separate from DSP sample processing; reboot-dependent. |
| `media_vol_steps` | Media Volume Steps | `stock` | Number of media-volume steps; verify the live Android value after apply. |
| `audio_resampler` | Resampler Quality | `stock` | Stock/high/max conversion filters; relevant only when sample-rate conversion actually occurs. |
| `bt_absvol_mode` | Bluetooth Volume Control | `stock` | Shared headset/phone scale or independent phone gain; lowest-step behaviour varies by headset. |
| `bt_link_stability` | Bluetooth Link Stability | `stock` | Stable mode suppresses Wi-Fi scans during audio on affected links; new networks can appear more slowly. |
| `bt_a2dp_offload` | Bluetooth Audio Offload | `auto` | Auto/on/off hardware encoding route; off can help some external EQs but moves work to the CPU. |
| `bt_ldac_quality` | LDAC/LHDC Playback Quality | `auto` | `auto` = system default (no helper). `max` = the best the link takes (LDAC 990/909, LHDC High 900 in its 0x80xx format), falling back to the link's own quality if not kept. A fixed 990/660/330/adaptive is held after every reconnect; for LHDC the same buttons mean High 900 / Mid 500 / Low 400 / ABR and are written only in the 0x80xx format. Every write is read back; bounded tries, then a terminal outcome (applied, retained, not_kept, conflict, ...) shown per axis under the card. AAC/aptX/SBC are not touched. |
| `bt_ldac_rate` | LDAC/LHDC Sample Rate | `auto` | `auto` = system default (no helper). `max` = the highest rate the headset lists as selectable for the active LDAC/LHDC codec (e.g. 192 kHz when offered), then the next one down if not kept (shown as lower than max). A fixed 44.1/48/88.2/96/192 kHz is written only when the headset lists it (else `unsupported`); an unreadable list writes nothing (`not_exposed`). Read back, bounded, per-axis result under the card. |
| `dsp_outputs` | DSP Outputs | `all` | Selects speaker/wired/Bluetooth combinations or disables DSP while preserving its parameter values. |
| `dsp_loudness` | DSP Loudness | `0` | Main DSP enable/gain control, 0–30 dB in current source; values above 25 dB require newly rebuilt DSP libraries. First effect enable can require reboot. |
| `dsp_bass` | DSP Bass Boost | `0` | Low-shelf boost; consumes headroom and causes the limiter to engage sooner. |
| `dsp_voice` | DSP Voice Tone | `0` | Broad voice-body and presence-edge adjustment, especially useful on small speakers. |
| `dsp_width` | DSP Stereo Width | `0` | Enhances stereo side information above the protected bass region; mono/centre content is not widened in the same way. |
| `dsp_clarity` | DSP Clarity | `0` | Gentle high-shelf adjustment before dynamics and final limiting. |
| `dsp_rumble` | DSP Sub-bass Filter | `off` | Off/35/50/70 Hz high-pass choice; higher cutoffs are intentionally aggressive. |
| `dsp_headroom` | DSP Output Headroom | `15` | Final sample-peak ceiling: `-0.15`, `-0.30`, `-0.50` or `-1.00` dB from the corresponding values. |
| `dsp_compressor` | DSP Compressor | `on` | Soft dynamics control for higher gain; the final peak limiter remains when the compressor is off. |
| `dsp_ring` | DSP Ringtone & Notifications | `off` | `eq`/`full`/`3`/`6`: ringtones, notifications and system sounds on the loudspeaker get the loudspeaker's own EQ, plus 0, +3 or +6 dB; `full` is that EQ plus density (a gentle 3:1 compressor above −18 dBFS with +6 dB make-up, `ring_body`, dropped while hot). Needs the rebuilt DSP library for the speaker EQ; `eq` and `full` are offered only once the probe finds it. |
| `dsp_ring_vendor` | Maker Effect on Ringtone (experimental) | `off` | `on`: the phone maker's own music effect (OplusAudioX on OnePlus/OPPO/realme) is registered as the ringtone and notification streams' default effect too. Published only when the phone's audio effects configuration lists it; the maker's library runs with its own defaults, so the result depends on the phone. Calls and music are not touched; `off` removes the registration at once. State in `/dev/.asb/dsp_ring_vendor`, shown by asbdiag. |
| `audio_remove_volume_limit` | Headphone Volume Limit | `0` | Explicit hearing-safety choice; ASB does not silently remove this system safeguard. |

#### 🎚️ DSP chain and route semantics

The processing order is meaningful:

```text
sub-bass filter → bass → voice tone → clarity → stereo width
→ dynamics / compression → final sample-peak limiting
```

Gain, bass and width cannot be assessed independently of headroom. A large bass boost before the limiter can reduce overall loudness even though its numeric level increased. The headroom control is a sample-peak ceiling, not an oversampled true-peak detector.

The shared source ceiling is now 3000 mB (+30 dB), and current wrappers embed `gain_cap_mb=3000`. Previously shipped prebuilt `.so` files do not gain that ceiling from a shell/UI edit: rebuild them through the DSP workflow and replace the prebuilts. `asbdiag` reports a missing marker instead of treating a 3000 mB property as native capability proof. More gain still means more compression/saturation, not a guaranteed clean loudness increase.

For Android 17 / ColorOS 17, retain the branch-matched AOSP AIDL build and the existing V2/V3 interface variants. The vendor audio-HAL interface, not the Android marketing version alone, selects the loadable variant. No Android 17 / ColorOS 17 runtime compatibility is claimed from host compilation or source inspection.

`dsp_outputs=off` releases ASB processing from the selected path without erasing tone and dynamics settings. Selecting only the actual listening route avoids applying speaker-oriented gain to headphones or vice versa.

On the built-in loudspeaker, an additional thermal policy can reduce DSP gain when the battery becomes hot and restore it after cooling. Wired and Bluetooth routes are not governed by that speaker-specific reduction in the same way.

Ringtones, notifications and system sounds play on the primary output, where the attach daemon holds a second instance when `dsp_ring` is set. With a library that has the ringtone role (`asb_role_v1=ring_speaker_eq`, implementor `AutoSystemBoost ring-eq`) that instance takes the loudspeaker's own EQ bands (`spk_eq_*`) whatever output the music uses, so a USB DAC or Bluetooth preset never reaches the phone's loudspeaker; the music instance keeps its own output's preset. It processes only while every device of that output is the built-in loudspeaker and the audio mode is not a call or VoIP, adds only the ringtone's extra gain behind the sample-peak limiter (no compressor make-up, no saturation, none of the music's tone stages), and drops that extra gain at any thermal step while keeping the EQ. With `dsp_ring=full` the role also runs the compressor at 3:1 above −18 dBFS with its +6 dB automatic make-up (`ring_body=1`, marker `asb_ring_body_v1`): on OnePlus 15 music on the loudspeaker plays through the vendor's own media effect (asbdiag A1 shows `OplusAudioX:on` on the deep-buffer output) and a ringtone on the fast primary output does not, and density is the part of that difference ASB can give a ringtone; it cannot make the loudspeaker reproduce lower notes, and a heat step removes it together with the extra gain. ASB does not change routing or audio focus; after a call (A2DP → SCO → A2DP, LE Audio) the route watcher looks at the media route again on the attach daemon's audio events. An older library gets the plain gain as before (with the music's EQ), and `eq` alone is left off with `state=eq_needs_rebuild`.

Experimental (`dsp_ring_vendor=on`): on the OnePlus 15 the music on the loudspeaker plays through the maker's OplusAudioX (asbdiag A1, the deep-buffer output) and a ringtone on the fast primary output does not, which is part of why a ringtone sounds thinner than the same song. The option asks the audio policy to put an instance of that effect on each ringtone and notification session, the same way the ASB ringtone role gets there. ASB never sets that effect's parameters.

Bluetooth DSP processing can remove playback from a low-power offload path and keep the CPU awake with the screen off. A battery comparison must therefore record the selected DSP outputs, codec/offload state and audio route.

#### 🔌 External processors and effect interfaces

`eq_compat` is the appropriate choice when ViPER, JamesDSP or another external processor should receive the stream without ASB's effect occupying the same processing path. Do not troubleshoot two processors as though they were one effect.

ASB's audio integration can involve legacy effect interfaces and AOSP/AIDL components. These workflows are separate:

- the native governor build does not rebuild the DSP;
- an AOSP/AIDL effect build is not evidence that every delivered DSP binary was rebuilt locally;
- reference/prebuilt DSP files must be described honestly as such;
- ABI selection and attach evidence belong in diagnostics, not inferred from a filename.

### 📷 10.4. Camera

| Key | WebUI name | Default | Advanced behaviour / test focus |
|:---|:---|:---:|:---|
| `CAMERA_LEVEL` | Camera Grade | `0` | Overall grading strength generated from the device's own stock camera data. |
| `CAMERA_CONTRAST` | Contrast & Colour Depth | `3` | Tone/colour intensity; compare skin, highlights and shadow banding. |
| `CAMERA_GRAIN` | Film Grain | `3` | Restores texture after denoising; high values can look noisy or artificial. |
| `CAMERA_PORTRAIT` | Portrait AI | `0` | Portrait-processing intensity; inspect edges, faces and background transitions. |
| `CAMERA_LOWLIGHT` | Macro & Low-light Sharpening | `0` | Separate macro/low-light sharpening; inspect halos and fine texture. |
| `CAMERA_PREVIEW_TNR` | Preview Noise Reduction | `stock` | Off/On writes 0/1 only to the existing `persist.camera.tnr.preview` and `persist.vendor.camera.tnr.preview` properties through one live owner, with read-back and exact per-property baselines. Stock and uninstall restore even an originally unset property. Off may trade preview noise for less preview processing; a property write does not prove HAL adoption or any recorded-video quality/smoothness change. |
| `camera_hold_enable` | Hold Performance While Camera Runs | `1` | Temporary capture responsiveness without making the camera scenario ordinary idle. |

**Camera Tools** are two opt-in cards owned by `runtime/asb_camera_tools.sh`; their state lives in `/data/adb/asb/camera_tools`, not in `governor.conf`.

- **USB Webcam.** Android 14+ ships a webcam service (`com.android.DeviceAsWebcam`) that streams the phone camera through the kernel's UVC gadget function. Switching the card on (only when the ROM includes that service) enables the service if the ROM had it disabled, sets `ro.usb.uvc.enabled=true` from post-fs-data on every boot, and creates `uvc.0` in the USB gadget after `boot_completed` with MJPEG 1080p/720p/480p at 30 fps (format and frames first, header links last). *Start* runs `svc usb setFunctions uvc` and checks that the USB functions really changed; *Stop* restores the previous functions. Rows show the service app, the kernel probe (a `uvc.*` function created and removed once per boot), the function, the switch and the USB mode. The ROM's USB gadget HAL decides whether it accepts `uvc`; a refusal is reported as such. Off and uninstall hand back the ROM state (switch, disabled service app).
- **Fast Camera Start.** Compiles the app the camera intent resolves to with `cmd package compile -m speed -f` in a background worker (status polled every 4 s, at most 75 times, only while it runs); off runs `compile --reset`. About ten minutes after boot ASB checks the compile state again and recompiles after an app update. *Measure launch* runs `am start -W -S` on that component and keeps the last eight `TotalTime` values with the compile state, so the effect is a number from this phone, not a claim. Storage cost is usually 100-300 MB.

asbdiag section 6a prints both status lines, the USB gadget HAL version, the gadget functions, the switch, the service app, the camera-tools log and the camera service proxy open/close lines.

Camera tone tables are regenerated from stock files and integrated through the module's mount path. Changing a slider saves the request, but an already mounted file may require reboot before the camera HAL sees the new content.

A valid camera comparison uses the same phone, firmware, camera application, lens, scene, lighting and capture mode. Processing strength does not replace hardware optics and cannot be validated from one preferred photograph.

### ✨ 10.5. Interface

| Key | WebUI name | Default | Advanced behaviour / test focus |
|:---|:---|:---:|:---|
| `UX_MANAGE_TIMEOUTS` | Manage UI Speed (anim + touch) | `0` | Explicit ownership gate for animation and touch timing controls. |
| `anim_speed` | Animation Speed | `-1` | Stock/default sentinel plus configurable animation-speed levels; check live system scales. |
| `anim_window` | Window Animation | `-1` | Window scale on its own (−1 = as Animation Speed); back on −1 the scale gets its pre-ASB value. Probe-first (X4). |
| `anim_transition` | Transition Animation | `-1` | Transition scale on its own, same rules. |
| `anim_animator` | Animator Duration | `-1` | Animator scale on its own; Off can break progress indicators in some apps. |
| `UX_ANIM_FORCE_RESTART` | Force Animation Restart | `0` | Optional restart path for animation changes; can interrupt current UI activity. |
| `disable_blur` | Disable Blur | `0` | Disables supported blur effects without writing known-dangerous display values. |
| `ui_effects_level` | System Animations | `auto` | Auto/stock/flat visual-effects policy. |
| `ui_back_left` / `ui_back_right` | Back Gesture Area, Left / Right | `stock` | Stock/narrow/normal/wide/wider: Android's back sensitivity per edge (`secure/back_gesture_inset_scale_left` / `_right`); the original is saved first and comes back with Stock. Probe-first (X4). |
| `ui_statusbar_icons` | Quieter Status Bar | `stock` | Quiet hides the rotation, headset and NFC icons through `secure/icon_blacklist`, joined with icons the user already hid; Stock gives the exact list back. Probe-first (X4). |

Animation speed changes perceived responsiveness; it does not make application computation faster. UI benchmarks should separate animation duration from actual launch and frame-production time.

### 🧩 10.6. System

| Key | WebUI name | Default | Advanced behaviour / test focus |
|:---|:---|:---:|:---|
| `UX_MANAGE_OEM_TOGGLES` | Manage OEM Toggles (RAM/Battery/Heat) | `0` | Explicit ownership gate for supported OEM controls; ASB does not assume every ROM exposes them. |
| `athena_service` | Athena Background Killer | `stock` | Stock/off vendor background-killer policy; test app reloads and background delivery. |
| `heytap_mcs` | HeyTap MCS / OPPO Push | `stock` | Off reversibly disables `com.heytap.mcs` without a `.replace` overlay, with package-state read-back and force-stop. Push notifications can stop or be delayed. Stock/uninstall restores only ASB-owned state. No ART compilation request is part of this repair. |
| `documentsui_fix` | DocumentsUI / DSU Picker Fix | `0` | One-time user-0 package/component repair with readback and rollback; disables ColorOS File Manager until Off. No ART request and no boot reapply. |
| `phantom_procs` | Background Process Limit | `relaxed` | Stock/relaxed/strict process-limit policy; strict can affect legitimate background work. |
| `mmfeed_off` | Multimedia Telemetry Off | `0` | Disables supported multimedia telemetry paths without claiming to remove all ROM telemetry. |
| `bind_scope` | — (config only) | `0` | 1: after boot the `ltpo_force` and `mmfeed_off` payloads are served by a NoMount rule to uids below 10000 instead of a bind, so apps read the genuine files; the bind returns if NoMount refuses. Off by default: a reader with an app uid would get the stock file. Not tested on a phone. |
| `ltpo_force` | Force LTPO Refresh | `0` | Patches the device's own VRR table and opens Android's refresh range; a matching bind/payload does not prove an actual 1 Hz panel mode. An external bind on the same file keeps ownership: ASB neither stacks over nor unmounts it. An originally unset min is deleted on handback even if another writer added one meanwhile. |
| `ltpo_video` | Lowest Refresh for Video | `0` | Requests low refresh for suitable video playback; not every player/route is eligible. |
| `haptic_strength` | Vibration | `-1` | Stock/default sentinel plus vibration-strength levels. |
| `haptic_touch_strength` | Touch Feedback | `-1` | Separate touch-haptic intensity where the device exposes control. |
| `haptic_ring_strength` | Ring Vibration | `-1` | Incoming-call vibration on its own 0–10 scale (−1 = as alerts); OEM stepless key where present. Probe-first (X4). |
| `haptic_notif_strength` | Notification Vibration | `-1` | Notification vibration on its own 0–10 scale. |
| `haptic_alarm_strength` | Alarm Vibration | `-1` | Android has four alarm levels: 1–3/4–6/7–10 map to low/medium/high, 0 is off. |
| `feel_dc_auto_below` | Auto DC Below | `25` | With DC dimming on Auto: on at or below this share of the kernel backlight range, off 8 points above; checked every 2 minutes with the screen on. The kernel level is not the slider position. Probe-first (X4). |
| `touch_report_rate` | Touch Report Rate (experimental) | `off` | OnePlus/OPPO/realme with the maker's touch HAL: `save` writes 0 to every supported node (the normal rate; the stub offers nothing below it), `game` turns the touch driver's game switch on (node 26, level 1, the switch LineageOS uses for its high touch polling rate), `extreme` sets the driver's extreme game level (0xc; a higher rate only where the phone's device tree defines one). Where node 26 is not supported (OnePlus 15, hbp5 touch service) it uses the newer nodes LineageOS-based trees use: `game` = node 184 high frame on, `extreme` = node 182 report-rate mode 3 plus node 184 on. Only through the HAL's own Java stub found on the phone (isTouchNodeSupport / touchReadNodeFile / touchWriteNodeFile), only touch IC 0, only node 26 (0/1/b/c), 184 (0/1) and 182 (mode 0..15); without the stub nothing is sent, and the chip's raw node is never written. The level the phone had is kept in a ledger and written back on Off, uninstall or restore. Applied at boot and on change, no polling; leaving a game can switch the driver's game mode off again (asbdiag shows the live level); costs battery. |
| `feel_night_dim` | Extra Dim at Night | `off` | Android's Extra dim on in the quiet night hours and off in the morning, only when ASB switched it on; switched off by the user at night: left off until the next night. Probe-first (X4). |
| `log_level` | Log Detail | `1` | ASB diagnostic verbosity; higher detail increases I/O and log volume. |
| `lsposed_verbose` | LSPosed Verbose Log | `keep` | Keeps or disables verbose LSPosed logging; does not imply LSPosed itself is installed. |
| `night_maint_enable` | Night Maintenance | `0` | At most every 3 days, 01–05 h, screen off, charging, ≥50 %: storage trim request, cleanup without the recycle bin and screenshots, pending app compilation. Stops when the screen turns on or the charger is unplugged. One-shot from the hourly service tick, no worker. Probe-first (X4). |
| `action_button` | Action Button | `report` | What the root manager's Action button does: report, re-apply the profile, restart the system interface, camera stock for 90 s, or write the asbdiag report. |
| `zygisk_enabled` | Zygisk Process Observer | `0` | Opt-in selection for newly started allowlisted app processes; empty allowlist and safe-mode disable. Observation alone sends no governor request. |
| `zygisk_hints` | Zygisk Lifecycle Refresh | `0` | Accepted lifecycle edges request fresh evidence from the existing governor only while the screen is on; 2-second spacing and 8 requests/minute per companion. No cap, profile or LSPosed policy. |
| `zygisk_launch` | Zygisk Cold-Start Lift | `0` | A new top-app process (cold start) carries the running unlock lift over the start or arms one inside the 5 s anti-chatter gap; package-free, at most 1/s and 20/min; profile/thermal/warm gates unchanged. |
| `zygisk_ledger` | Zygisk Process-Start Ledger | `0` | Per-package process starts with the screen off/on for this boot (tmpfs); diagnostics only, nothing restricted. |

Vendor-service and process controls require particular care. “More aggressive” is not synonymous with “more efficient”: repeated process restart can cost more energy and degrade notifications, widgets, media, sync and location.

HeyTap package-state control records the original package state once, disables only the fixed package for user 0, verifies the resulting state and restores that exact baseline on Stock/uninstall. It neither schedules ART work nor reports a compilation result; a successful package-state change is not evidence that push delivery will work for every ROM or app.

### 🧠 10.7. Kernel

| Key | WebUI name | Default | Advanced behaviour / test focus |
|:---|:---|:---:|:---|
| `mglru_mode` | MGLRU Mode | `smart` | Stock/off/on/smart through one baseline/readback owner. Manual on/off/stock remains manual even in the Smart profile; only `smart` transfers ownership to the dynamic tuner. No battery gain is guaranteed. |
| `io_scheduler` | Block I/O Scheduler | `stock` | Runtime discovery per bounded block device. In active Smart, Auto follows the scenario: ADIOS first for gaming/heavy, Kyber first for ordinary screen-on work, the live scheduler is kept while idle or with the screen off (a change drains every queue); only exposed fallbacks are used. BFQ is manual-only. Explicit custom names fail without fallback, and Stock restores the captured per-device baseline for the same kernel. |
| `kernel_mglru_min_ttl` | MGLRU Generation Protection | `stock` | `min_ttl_ms` through the same baseline/readback owner: Stock restores the captured kernel value, 1000/2000 ms keep the newest page generation in memory for that long. A nonzero value lets the kernel invoke the OOM killer when the protected working set cannot stay resident, so background apps can be closed earlier; the kernel documentation recommends 1000 ms. The former 5000 ms option is read as 2000. |
| `kernel_timer_migration` | Timer Migration | `auto` | Controls timer placement between CPUs. 1 (the kernel default) lets a busy CPU handle the timers of idle ones so they can stay idle longer; 0 keeps every timer on its own CPU. Auto writes 0 only in Performance and restores the captured value in every other profile. Either mode can help or hurt latency and power depending on load and CPU idle behavior. |
| `kernel_sched_nr_migrate` | Scheduler Migration Batch | `auto` | `/sys/kernel/debug/sched/nr_migrate`; lower values reduce work per balancing pass but can prolong imbalance, higher values balance sooner with more migration/cache cost. Auto follows the profile: Battery 2, Balanced/Smart 4 (the former default), Performance 8 — starting points, not proven optima. |
| `kernel_sched_stats` | Scheduler Debug Accounting | `auto` | `/proc/sys/kernel/sched_schedstats`; Off removes the small debug-accounting overhead and its diagnostics, not scheduler policy. Auto disables that accounting only in Smart and restores the exact captured baseline in other profiles. No unmeasured performance/battery gain is claimed. |
| `kernel_sched_autogroup` | Scheduler Autogroup | `stock` | Changes session-group fairness and background CPU share, not a direct performance or power mode. Absence remains `not exposed`; no kernel option is forced for the card. GKI kernels are built without `CONFIG_SCHED_AUTOGROUP` (it changes `signal_struct`, which vendor modules are compiled against), and even where it exists it regroups only tasks left in the root CPU cgroup, while Android places app tasks in its own CPU groups. The card is hidden when the kernel does not expose the switch, and the Kernel management help card names it with that reason. |
| `kernel_lpm_prediction` | Idle Prediction (LPM) | `auto` | Idle-state prediction of the Snapdragon cpuidle driver: `/sys/module/lpm_levels/parameters/lpm_prediction` on older kernels, otherwise the qcom-cpu-lpm governor's `/sys/devices/system/cpu/qcom_lpm/parameters/prediction_disabled`, which ASB writes inverted and reports in the card's terms (1 = prediction on). Besides the next timer, prediction uses the recent wake-up history, so a core that interrupts keep waking early gets a lighter state instead of a deep one it would leave at once. Snapdragon kernels ship it on (`prediction_disabled=0`); the card says so from the read status, because there Stock, Auto and On give the same result and only Off (diagnosis) changes anything. Auto turns prediction on in Battery; Stock restores the captured raw value. No measured gain is claimed. |
| `kernel_sched_child_runs_first` | Child Task Runs First | `stock` | Changes post-fork parent/child order; workload-specific startup/COW effects are possible, but no general FPS, performance or battery benefit is promised. |
| `kernel_rt_boost` | Real-time Boost (Audio · Camera · Display) | `auto` | `/proc/sys/kernel/sched_util_clamp_min_rt_default` (CONFIG_UCLAMP_TASK, 0–1024): the minimum utilisation every real-time thread requests unless it set its own — audio mixers and HAL threads, display composition, some camera HAL threads and threaded interrupts. Options stock/auto/0/128/256/512; Auto writes 0 in Battery and 256 in Performance and restores the captured value in Balanced/Smart. Snapdragon post-boot scripts usually lower the kernel's 1024 to 0, so the baseline is captured only after `sys.boot_completed`, the vendor post-boot service and 60 s of uptime (`deferred` until then). ASB's per-group `cpu.uclamp.max` and the global `sched_util_clamp_min` still cap the effective value. A higher floor may reduce audio crackle or dropped frames at low CPU frequency and costs power while those threads run; no gain is measured here. |
| `kernel_bore` | BORE Scheduler | `stock` | Uses only `/proc/sys/kernel/sched_bore` when it exposes binary 0/1 and is writable. Stock/Off/On retain exact baseline/readback semantics. Performance Auto keeps its fresh native thermal/activity gates; Smart Auto instead selects 1 for light/heavy and 0 for idle/conserve. The card shows the current kernel-read Smart value. Missing interfaces remain `not exposed`; no gain is promised. |

**Profile-linked Auto.** Auto on Timer migration, the migration batch, the RT boost floor, LPM prediction and the separate hrtimer switch is resolved against the active profile. `apply_profile.sh` re-applies every registered control in one `asb_kernel_controls.sh follow <profile>` pass after a profile switch (including the automatic low-battery switch and leaving Stock, which had restored them), so a change no longer waits for the next boot; Smart with Smart MGLRU leaves the MGLRU mode to the governor. A release under Auto reports the `auto` mode (`kernel|restored|auto|…`), and the WebUI words it as the kernel's own value for this profile. An upgrade from schema 3 turns only the former shipped defaults (Timer migration `off`, batch `4`) into `auto`; any other stored choice is kept.

**Smart kernel scenarios (buildfix11/buildfix12).** While Smart is active, Auto on seven existing controls is scenario-driven rather than a static Smart value: timer/hrtimer migration, scheduler migration batch, scheduler debug accounting, LPM prediction, RT boost and BORE. Idle/conserve select timer/hrtimer `1`, migration batch `2`, schedstats `0`, LPM prediction `1`, RT boost `0` and BORE `0`; light selects `1/4/0/1/128/1`; heavy selects `0/8/0/0/256/1`. Warm heavy work is derated to light, while hot or screen-off work selects conserve. The existing bounded `smart_dynamic_tune.sh` pass invokes only `asb_kernel_controls.sh smart HINT THERM SCREEN`; it accepts no kernel path, key or value from the browser. `smart.plan` lets a later reinforcement reapply the current scenario, and is removed on profile handoff/full restore. Manual settings are never overwritten by this scenario owner. Every write still uses the registered node, kernel-bound baseline, read-back and exact restore; missing or failed interfaces produce a degraded result rather than success. Safe mode, recovery disable, thermal ownership and RT post-boot readiness remain gates, and no polling worker was added. BORE Auto outside Smart retains its separate conservative Performance-only evidence gates.

**Smart I/O scenarios (buildfix15).** With the Smart profile active, `io_scheduler=auto` and a non-manual tuner pass, the same bounded `HINT`/`SCREEN` signature also drives the registered I/O owner. Gaming/heavy (`HINT=4/3`) uses `adios → kyber → mq-deadline → none`; ordinary light/medium screen-on work uses `kyber → mq-deadline → adios → none`; idle (`HINT=0`) or any screen-off scenario uses `mq-deadline → kyber → none → adios`, so screen-off takes precedence even over a gaming hint. Every name is checked against each queue's runtime exposure before any write. The last validated scenario is stored in `/data/adb/asb/io_scheduler/smart.plan`, so a generic Smart apply does not reset it to a static default; Stock removes the plan and restores each original queue value. BFQ is absent from every automatic order in every profile: explicit `bfq` remains available, while BFQ-only Auto returns `not_exposed`. Outside Smart the existing static profile orders remain, also without BFQ. No arbitrary path/value writer or polling worker was added. A live `Доступно · adios`/available-ADIOS row is only a readback fact, not proof of a battery-drain cause; no FPS, latency, throughput or battery improvement is claimed without controlled on-device A/B evidence.

**Multi-device I/O rollback and Interface evidence (buildfix16).** Smart Auto continues to resolve the fallback independently for every discovered queue: a phone with ADIOS on one queue and only none/mq-deadline on another gets a bounded per-queue result and a `mixed` live summary, not a failure merely because no single preferred scheduler fits both. None-only and ADIOS-only exposure are covered, while custom-only Auto remains fail-closed and BFQ remains manual-only. After preflight and baseline capture, the owner records every queue's pre-attempt active value. A later write or readback failure rolls earlier queues back to that snapshot; persistent first-ASB baselines remain for explicit Stock. If rollback itself cannot be verified, the verdict is `rollback_failed`, never success.

**Mainline I/O choices and idle split (buildfix24).** The matching OnePlus 15 kernel source now requires built-in BFQ, Kyber and mq-deadline in its final resolved config without forcing a default elevator. ASB keeps BFQ manual-only because its interactive fairness is not evidence of lower phone power draw. Smart screen-off and Battery Auto try `none` first; Smart screen-on idle and Balanced Auto start with `mq-deadline`; gaming/heavy and Performance retain their ADIOS/Kyber policy. Screen-off fallback is `none → mq-deadline → kyber → adios`, and every queue still requires runtime exposure, write/readback and exact Stock restore. No BFQ private tunables, arbitrary sysfs writer, default-kernel override or polling worker was added. This is a bounded workload policy, not a measured UFS battery/performance improvement.

**Zygisk hot path, hygiene and actual profile evidence (buildfix25).** The long-lived companion caches the parsed policy by inode, size and nanosecond `st_mtim`: an unchanged file costs one bounded `stat` plus a small structure copy, not another open/read/parse on every spawn/exit. Missing, malformed or replaced policy remains fail closed with an empty allowlist. The governor client uses an abstract Unix datagram socket with no filesystem node or `unlink`; one spawn reads published screen state at most once, and the extra `onLoad` probe is gone. `sync` compares a tmpfs semantic candidate and leaves unchanged policy and generation untouched. `policy_reads` and `policy_cache_hits` are exposed in diagnostics; no persistent polling worker was added.

Active Smart, Performance, Balanced and Battery cards open a read-only sheet with 74 profile values and device-specific bounds, Smart's Balanced baseline and live FSM, policy owners, thermal/writer/network state, per-block-device I/O schedulers, and requested/previous/readback/result ledger evidence. `apply_begin`/`apply_end` bound the current transaction; old history is explicitly `legacy_recent`, and an absent ledger is `unavailable`. Open and Refresh invoke only `asb_profile_details.sh` and `asb_effective_policy.sh`; dynamic values use `textContent`. Enter/Space, result filters and focus restoration are covered. `webroot/icon.png` uses the same UFO artwork as the splash/header. Host and 360/440 px Chromium checks are not physical ColorOS WebView validation and establish no energy-saving or smoothness percentage.

**Profile evidence, wakeup transactions and capability reporting (buildfix26).** Buildfix26 supersedes the card entry point above: cards only switch profiles, while the active-profile header pill opens evidence. Long blueprint/ledger sections start collapsed and mount rows on demand; filtering preserves disclosure state. Only the latest domain/key outcome is displayed, and user-view filtering omits `unsupported`/`not_writable` without hiding mismatches, lease denials, safety vetoes or raw diagnostics. I/O evidence includes physical block devices only and separates the active scheduler from the raw capability list.

Wakeup Save is now one `set && status` transaction. It succeeds only when both ordered saved lists match the submitted Always/Screen-off lists; busy, failed or mismatched attempts retain the draft. A bounded live-PID lock prevents concurrent replacement and recovers stale locks, while panel sequence tickets reject stale source responses. Fresh Monitor meter data repaints a visible Home from the shared snapshot. The icon is full-bleed RGB and leaves corner masking to Android. After three persistent zero-readback uclamp mismatches, the governor records `unsupported_readback` with long capability backoff rather than success; asbdiag exposes those `UNSUPPORTED` events separately. No persistent worker, broad blocklist, universal frequency change or measured energy/performance percentage was added.

**Buildfix27 UI/evidence follow-up.** HeyTap and DocumentsUI repairs are again visible as reversible System Fixes cards. Connection/controls, Automatic setup and Activity/cost share one Zygisk card with one Explanation disclosure and retained jump anchors. Every page's active-profile value is the same evidence button, with opener-specific focus return and one marker-framed shell for both collectors. A zero runtime epoch is saved history, not Transaction 0. The retired `network_recommendations_enabled` write is absent from both active service paths; historical rows remain diagnostic evidence while Action still reports other current refusals. The first successful wakeup status replaces the empty pre-load draft without overwriting real edits. Kernel/wakeup cards are more compact, GPU pressure is percent-only, unrelated Zygisk header probes and duplicate delayed navigation syncs are removed. Host and 360/440 px Chromium checks are not physical ColorOS WebView validation.

The eight bounded display/UI Settings controls now have a read-only `asb_display_ui_apply.sh diagnose [key]` command, also included in **asbdiag → 8b. INTERFACE / SYSTEM TWEAKS**. It covers Recents Memory, Recents Corner Radius (both linked targets), Smooth Corners, Navigation Handle Auto-hide, Pointer Speed, Gesture Mistouch, Game MEMC and DC Dimming. The report separates configured, expected, live and first-ASB baseline values, baseline ownership, Settings transport and the resolved default Home component/version. `write_verified_visual_unverified` means only that Settings retained the requested values; it does not prove launcher/SystemUI consumption or visible rendering. `readback_mismatch_visual_unverified` identifies a later overwrite/non-retained value, while `settings_unavailable` identifies the transport instead. Missing read-only evidence remains unknown rather than proof of unsupported hardware. The WebUI success toast now says **Settings saved; visible effect not verified** in all 13 locales. No Interface tweak has been removed in this diagnostic release. For a field report, reproduce the issue once, export asbdiag through the existing WebUI diagnostics action into `ASB/logs`, or run `su -c asbdiag`; the standalone read-only probe is `su -c 'sh /data/adb/modules/AutoSystemBoost/runtime/asb_display_ui_apply.sh diagnose'`.

**Settings → System → Kernel management** loads these controls on demand and marks an unavailable, read-only, unreadable or mismatched interface explicitly instead of displaying a successful apply. Refresh rereads the owner after an apply or on demand. A saved configuration value is not runtime proof. Legacy unconditional `sched_schedstats=0` writes were removed: Stock is genuinely inert when ASB has no baseline, while Off explicitly captures and later restores the original 0/1. Correcting the migration path can make the existing `4` request effective on devices that expose debugfs; an earlier `not exposed` result was not evidence that this request had been applied. Each captured baseline is bound to the kernel build it was read from: release and version from `/proc/version`, plus the KRILIKD `stack_id` where the kernel publishes one, on the second line of `<key>.prev`. `uname` is only the fallback, because a SUSFS spoof keeps it constant across kernel flashes. After a kernel flash the old value is never written into the new kernel: the next apply captures the new kernel's own value, and Stock with only a foreign baseline is reported as `stock_unowned` without a write. A baseline an older ASB saved under the `uname` text is kept and renamed at the next apply.

The **Wakeup sources** card manages only the optional exact-name KRILIKD ABI. Always and Screen-off rules have separate files, lists and confirmation text; their deduplicated union accepts at most 16 unique printable-ASCII names of 1–63 bytes. Screen on or unknown applies only Always rules; screen off applies Always + Screen-off. This is a screen-state window, not proof of CPU suspend or deep sleep. Saved policies and current kernel rules are shown separately, and the blocked-event counter is read when exposed. Empty is the default. Saving on a kernel without the ABI can preserve the requested policy for later, but the UI reports `not exposed`, not success. Writes use exact readback and fail-closed rollback; the existing five-minute service pass reconciles state without adding a worker. Blocking a source can affect suspend, modem, Wi-Fi, alarms, calls or charging and requires an on-device test.

Dev51 adds an explicit observation window without a background worker: **Start idle window** saves `/sys/class/wakeup/*/active_count`, `event_count` and `total_time_ms`; **Update sources** reports only start/current deltas. A lifetime total alone is not presented as idle activity; new sources, reset counters and names shared by several sources are labelled. Source names are not unique (for example several epoll sources are all called `eventpoll`), so the window keys each source by its sysfs entry and sums the deltas per name. Because a kernel rule matches the name, **Block always** or **Block when screen is off** first opens an inline confirmation that says how many sources the rule will cover and warns for alarm, power-manager, charging, input, key, RTC, thermal and watchdog sources; nothing is saved before the chosen action is confirmed. A manually typed name of that kind gets the same warning. Screen-on activity inside the window is included, so ASB does not claim a suspend-only measurement. Each action adds the exact name to its own policy through the existing transactional owner and verifies kernel readback; no rules are created automatically. Everyday source cards use short explanations with full details on demand; `asb_logkit_<pid>` is identified as ASB's own Infinite Log collector rather than an unknown source. ABI 2 additionally exposes `abi_version` and read-only `rule_stats` with blocked-event counts for each active rule.

Read-only kernel build, feature and runtime evidence is not duplicated in Config: **Open Device Diagnostics** leads to the existing Device sections, including custom kernel features. CAKE remains configurable under Network when its runtime prerequisites pass. Re-Kernel is an event source for a compatible external freezer, not an ASB freezer. SDP 900 mA remains `not exposed` until a confirmed OPlus control/readback ABI exists. `vm.block_dump` deliberately has no second WebUI owner because the Battery profile already writes it.

**Card layout, facts and counts.** The help card and the wakeup-rules card show a one-line summary; the full text, the limits and the warning open under *Details*, which keeps its state across re-renders. *Refresh status* answers at once (sound, *Checking…*) and ends with a toast naming how many of the visible controls the kernel lets ASB change; *Open Device Diagnostics* scrolls to the Kernel group. A control the running kernel does not have as its own switch is hidden with its reason in the help card: Autogroup when not exposed, the high-resolution timer switch when Timer Migration already moves those timers (`covered_by_timer_migration`). Search does not find hidden rows; kernel rows it finds carry the same state badge and are disabled when unavailable. A card states when the shipped kernel value makes several options equal (*This kernel ships 2: Stock, On give the same result here*). MGLRU: a kernel that does not keep the `0x0004` flag (non-leaf young) reads `0x0003` after On (7) and `0x0001` after Smart's light step (5, no page-table walk); that is the kernel dropping an unsupported flag, not a failed write. The Config hub tile counts the complete structural scope shown by the category screen: hidden kernel controls are left out, and cards that are not settings rows count - Camera Tools (two cards, from `asb_camera_tools.sh flags`, which reads only the two state files), the wakeup rules and the notification fix. Since buildfix15 every hub footer contains only its centred `{n} controls` total, before and after Config load; it no longer becomes an active/total count and has no activity bar.

**Explanations.** Kernel cards and 53 battery, performance, display, network and system settings share one layout: a short description, three goal lines (🔋 battery life, ⚡ performance or the trade-off that matters for that setting, ✋ not sure) and a per-option table; switches get *On* / *Off* rows. The goal lines are starting points, not measured optima for every phone.

## 📊 11. WebUI, monitor and effective-state semantics

### 📑 11.1. Pages

| Page | Operational role |
|:---|:---|
| **Profiles** | Select Smart, Performance, Balanced, Battery or Stock and inspect current high-level state. |
| **Monitor** | Inspect live workload, clocks, thermal/battery state, Smart evidence, smoothness and limit ownership. |
| **Config** | Change the controls indexed above, with availability and reboot/apply feedback; System contains kernel management and wakeup policy, with a link to Device Diagnostics for read-only evidence. |
| **Device** | Request read-only hardware, kernel, root and capability facts. |
| **Zygisk** | Opened from the Zygisk pill in every header or from Settings → System: connection verdict, Mode, the complete four-switch ASB panel, Automatic setup, activity and cost, observed apps and safe mode. One read (`asb_zygisk.sh link-status`). |
| **Reports** | Generate support diagnostics and user-triggered extended reports. |

The WebUI supports English, Russian, German, Spanish, French, Italian, Portuguese, Turkish, Ukrainian, Chinese, Indonesian, Arabic and Armenian. It provides dark, light and Liquid Glass presentation, with layouts intended for narrow phone viewports as well as larger screens.

**Settings hub and navigation (buildfix15).** All nine category totals are structural metadata, painted centred as `{n} controls` without waiting for `_cfgVals`, `cfgLoadFresh()` or activation calculation. The hub signature therefore no longer repaints on every Config value change, and no `.cfg-tile-bar` node is created. The shared page slide is shortened from 320 to 220 ms; its bounded navigation/fit extra is 24 ms, the Settings entrance guard uses 32 ms and deferred Config refresh uses 16 ms. Tap handlers still do not call the root bridge directly, paint-before-motion and coalesced fitting remain, and no polling worker was introduced. Host timing assertions establish these code contracts, not a measured responsiveness percentage or physical ColorOS WebView result.

**Settings hub, navigation and rendering cost (buildfix17).** The visible page entrance and deferred-work scheduler now share one 220 ms contract: 180 ms of opacity/transform motion plus a 40 ms delay, followed by the existing bounded 24 ms navigation/fit margin. Home uses the same WAAPI timing. Previously the CSS entrance could continue for 320 ms while deferred root reads and layout measurement became eligible at 244 ms. An expired or missing Monitor snapshot still requires a fresh read, now after a 240 ms settle; the 1200 ms snapshot-reuse window is unchanged. Category rows retain a readable stagger but finish within a bounded 400 ms guard instead of the former 650 ms guard. After a Config read, an unchanged hub preserves its existing nine-tile DOM when its structural signature matches; category and search screens still repaint because they display live values. Tap handlers still avoid direct root calls, batched reads, freshness gates and coalesced post-transition fitting remain, and no polling worker was added.

**Current navigation contract (buildfix26).** The shared page-slide variable and fallback are now 160 ms, Config waits for one presentation frame rather than two, and modal backdrop blur is disabled. Existing bounded deferred work, freshness gates and no-worker behavior remain. These timing contracts do not assert a measured responsiveness improvement on ColorOS.

**Navigation refinement (buildfix27).** The shared tab handler no longer invokes the unrelated lazy Zygisk header collector, and its final chrome synchronization uses the existing coalesced frame scheduler rather than another 60 ms timer. The buildfix26 160 ms transition, cached Monitor restoration, unchanged-Config-hub reuse, deferred fresh reads and post-animation layout measurements remain unchanged. Browser transition loops establish state consistency, not a measured ColorOS responsiveness improvement.

**Category icon and total balance (buildfix17).** Base category containers/glyphs are 40/25 px, with 38/24 px and 36/22 px steps in `asb-fit-c1`/`asb-fit-c2`. The centred structural count pill keeps its complete localized `{n} controls` text while using a 30 px minimum width and smaller padding/radius. All nine totals, descriptions, controls and category/search behavior remain. These are source timing and layout contracts, not a measured responsiveness percentage or physical ColorOS WebView result.

The full-day report presents evidence coverage per domain rather than treating a global confidence badge as a health score. Mobile bytes are context, not per-UID radio-energy attribution: traffic volume alone does not create a priority action or establish that mobile data caused screen-on drain. The automatic Zygisk card reports its selected profile separately from the four independent feature switches. A denylist/unmount spawn flag can accompany a one-shot pre-specialization cold-start record even when no resident observer remains; it is not a failed-injection count.

The Zygisk page has one primary **Mode** control above the complete ASB panel and Automatic setup, ordered **Auto**, **Battery**, **Performance**. Auto has a dedicated adaptation-loop/sparkle icon and Performance a speedometer. Section identity is explicit: Mode uses layered profiles, Controls uses sliders, Connection keeps the Z cell, master/Off use power, Cold-start keeps its launch arrow and ART has a separate code-compilation glyph. Auto combines cold-start assistance, lifecycle hints and the evidence-gated guard; it balances existing mechanisms rather than promising maximum speed and battery life simultaneously. Battery keeps the observer and ledger with the evidence-gated `wakers` guard, but turns cold-start and lifecycle requests off. Performance uses cold-start assistance without the background guard. ART remains a separate manual choice. Settings → System → Zygisk contains only the connection indicator, the `zygisk_enabled` master switch and navigation to ZYGISK; the three feature switches no longer appear in category or search views. In dark and light Liquid Glass these elements share one parent glass material: the evidence row and master switch do not become nested opaque or separately blurred cards. On ZYGISK, all four switches use the existing transactional config writer and Zygisk sync. A manual switch or guard deviation becomes **Custom**; ASB neither silently rolls it back nor keeps displaying the old preset. Pending guard evidence produces **Unknown** for an otherwise exact match instead of prematurely confirming a preset. When the master is Off, the page replaces inactive controls with an explanation, **Enable ASB Zygisk** and **Settings → System**. Off applies to newly started/restarted app processes, does not kill existing apps and preserves the mode, automatic app list, feature switches, guard and ART. Re-enabling writes only the master and does not silently choose a new preset.

In Device diagnostics, `loaded_processes=0` in a current, enabled, non-safe snapshot gains a bounded explanation: no validated observed app process is resident at that instant. It is not an injection-failure count; channel confirmation, cold-start requests and resident processes remain separate evidence. Stale, disabled, safe-mode and nonzero snapshots do not receive this note.

### 🔍 11.2. Requested versus effective

A configuration card answers “what did the user select?” It cannot by itself answer “what is live?” Monitor, Action and diagnostics therefore use additional evidence:

- current sysfs/property/service values;
- writer status and observed disagreement;
- active vendor or lease ownership;
- capability manifests and exposed interfaces;
- pending reboot/apply state;
- confidence and freshness metadata.

A missing denominator must hide a normalised scale rather than produce an arbitrary percentage. Unknown or warming-up values remain neutral. Reverse scales are used where a larger number is not automatically better — for example, available headroom versus consumed resource.

### 👑 11.3. Limit ownership

“Who set the limit?” is a diagnostic attribution, not a moral judgement. The source can be ASB policy, shell/runtime policy, vendor/platform policy, thermal protection or an unknown state.

A vendor clamp can be protective and expected. An ASB cap can be deliberate because of Battery or a user ceiling. The correct response depends on the source and current scenario, not on always removing the lowest visible limit.

*Vendor ↑* means the vendor raised the ceiling above ASB's for a moment — a launch or touch boost. It is shown in the neutral colour, does not mark the status chip as an issue and is not counted as a firmware limit; only a vendor clamp below ASB's value is. A clamp or thermal overlay on either cluster is shown before a boost on the other.

### 💾 11.4. Named configurations and backup

Named configurations are useful for repeatable testing, but they are not universal device images. Before importing a setup on different hardware or firmware:

1. export the current known-good configuration;
2. record model, firmware, kernel and root manager;
3. import without assuming unsupported values applied;
4. inspect capability and not-applied feedback;
5. regenerate or validate device-specific bounds where required;
6. test each affected subsystem independently.

### ⚡ 11.5. Why page switches do not wait for root shells

KernelSU-family managers run `ksu.exec` synchronously on the WebView's JavaScript thread and start a new root shell for every call, so each call freezes taps, scrolling and the page slide for one shell start plus the command. The WebUI therefore follows four rules:

- **No root call on a tap.** Opening Monitor, Settings, the Zygisk page or Device starts its slide first; the reads run after the slide (the page's transition time + 30 ms).
- **One shell per screen read.** Reads that belong to one screen share one shell, with a per-session marker line between parts (`runBatch`): Settings (config, ledger, trials, LTPO, multimedia, LSPosed, package tweaks, device class) and every Monitor poll (state, learner, native status, recovery, LPM).
- **Fresh data is reused.** A Settings load younger than 30 s is not repeated, and a refresh that returns exactly what the page was drawn from repaints nothing; writes force a fresh read. The config is read once in the background 4 s after start-up, so the first visit draws real values. The Zygisk header pill is refreshed by Zygisk actions and otherwise at most every two minutes.
- **Layout is measured once, after motion.** The page-fit pass coalesces into one run after the slide; the tab-indicator boxes are measured once and re-measured only on resize, scale, language or fit-tier change.

Browser bench with the bridge modelled as blocking (60 ms per call), before → after: Home → Monitor 7 → 1 root calls, Monitor → Settings 16 → 2, Home → Settings 11 → 0, Settings → Home 1 → 0, Zygisk pill 13 → 1, Monitor open for 9 s 19 → 3. These are call counts on a desktop host; the time each call costs depends on the phone and the manager.

The once-per-boot WebUI splash performs bounded metric preloading behind one ordinary progress
bar and the text “Preloading ASB metrics…”. It does not display LIVE/CONFIG/DEVICE/LOG stage labels
or a second ZYGISK line. Device and Infinite Log can reuse their bounded snapshots and explicit
Refresh actions. Zygisk is different: every opening clears old evidence and performs a fresh read;
there is no Refresh button, Save is retained, and a failed read shows an empty error state rather
than stale content. Live/Monitor retain their fresh-read rules, and no persistent polling worker is
involved.

On Device diagnostics the LSPosed hook evidence (logs, crash records, package and process lists) is collected from its own card on request (`asb_device_info.sh --lsposed`); asbdiag still collects it in full.

**WebUI speed work (stages 0-2 of the WebUI plan, 06.12.2026).**

- **Reads that do not hold the page.** Where the manager offers `ksu.spawn` (KernelSU, KernelSU Next, APatch, KsuWebUIStandalone), the Device collector, the log digest and every detached status read (Zygisk header, camera, kernel, profile, evolution) run through it: only the shell start holds the page, the output arrives as events, Back and the tab bar answer during the read, and Device draws its groups as they arrive. `ksu.exec` stays the path on every other manager. A spawned read has a deadline (5 s quick, 30 s diagnostics; at most three at once); past it the page says the root bridge is not answering and offers Retry.
- **Start-up.** At most six root calls in the first 2.3 s (was 12): the Zygisk status is read once (it was read twice), and the update status, the `dumpsys audio` look and the hub's kernel/camera counts wait until the page has been open for 4 s and is idle. Result files of detached reads left in `/dev/.asb_ui_*` by a closed WebUI are removed by the first start-up shell once they are a minute old.
- **Calm when idle.** The wordmark sweep is one 2.5 s pass every 10 s on the visible header only, moved by the compositor (it used to restyle the page 60 times a second forever). Header decoration runs only on the page in front and nothing animates while the manager is in the background.
- **Reduced look only on a really slow phone.** The jank fallback now measures consecutive frames (8 slow of 30, bridge calls not counted) and returns to the full look after 20 s without a slow frame; ordinary taps no longer switch it on.
- **Measured on the phone.** The WebUI times every root bridge call, records long tasks and tap latency per page and keeps a journal of its own errors (place and message only, last 50). Starting asbdiag from the WebUI writes these to `/data/adb/asb/webui_health.txt`; asbdiag prints them in section 0a5 (WEBUI HEALTH).

**WebUI speed work, stages 3-5, and the active-profile window (06.12.2026).**

- **Monitor as a stream.** With `ksu.spawn` the open Monitor keeps one shell running for up to 60 s that prints a fresh state frame every 5 s after a change and every 10/15/20 s when nothing moves; each frame repaints the page without another root read. The drain meter is read every 30 s and the ROM view every 10 s (refreshed every 60 s), not at all on Smart and Stock. Closing Monitor, hiding the manager or switching the profile removes the stream's flag file (`/dev/.asb_ui_live_*`) with one call. A stream that sends nothing for 25 s falls back to the timed reads; with `ksu.exec` only, Monitor works as before. asbdiag 0a5: `monitor_stream=`.
- **The report opens in slices.** The night/infinite-log report is built off the page in pieces of at most 12 ms and moved in one shown section per frame, so the page keeps answering while it opens; the result is the same report. Save waits for the build to finish.
- **Look switch.** Settings → System → This interface: **Auto** (the slow-frame detector decides, the reason is shown under the switch), **Full** or **Simplified**. A fixed choice is kept and applied before the first paint on the next start; the detector does not override it.
- **Fewer layers at rest.** A page keeps its own compositor layer only while it is open or moving.
- **A profile takes a second tap.** The first tap on a card only arms it: the card glows in its colour and its mark becomes a ring that runs out in 5 seconds. A second tap on the same card within that time changes the profile. The second half of a double tap is not an answer; one card waits at a time, and a tap on another card moves the question there. The active Smart card still opens its sheet. `apply_profile.sh` runs through `ksu.spawn` in its own session: the page does not freeze during the switch and closing the manager does not cut it short.
- **A turn of the phone no longer leads back to Profiles.** KernelSU Next rebuilds the WebUI window when the phone turns, folds or changes its theme, so the page loads from nothing. ASB keeps the open page, the category, the search and the top row in `localStorage` and opens them again when the page loads on another screen within 30 minutes. On the same screen it is an ordinary opening and starts on Profiles. Windows over the page are not restored.
- **The app that keeps the phone awake is named.** A noisy screen-off stretch used to read "nothing explaining it" even when one app held the CPU for most of it. The hourly classifier and asbdiag 5a4 now name an app that held 40 % or more of the awake time, from the watcher's own history (`wakelock_hist`). A messenger whose notifications are switched off in Android gets the verdict `muted`: it wakes the phone for messages nobody sees. ASB still never restricts it by itself; the row in "App wakelock blocking" opens its card. The kernel's own `tunl0` and a tunnel that is down no longer count as a VPN.
- **"Put to sleep" works outside battery optimisation.** Android keeps such an app in standby bucket 5, ignores `set-standby-bucket` without an error and does not apply the background restriction, so the button ended in "Android did not keep it". ASB now lifts the user's exemption first, waits for Android to leave bucket 5, reads the result back, and gives the exemption back on undo or on failure.
- **Evolution measures while the full-day log runs.** The capture held every experiment for as long as it ran, and an endless log runs for days: a phone with it on collected no pair at all, while the page said the screen had never been off for long. The capture is a steady load, the same under both settings of a pair, so it now closes the gate only for the ten minutes after it starts or ends. At each of the two, blocks still waiting for a partner are dropped, so no pair has the capture on one side only; finished pairs stay. A gain measured with the log on can read slightly smaller than it is. Screen-off time held by the gate is counted (`held=` in the `offg` line, asbdiag and the page).
- **The accuracy check is asked for again.** With the autopilot on it was requested once, a minute after boot; a refusal then (a warm phone, a busy recorder) or a reboot in the middle left it undone until the next boot. The five-minute pass asks again every two hours of awake time while no check is running and none has passed. The Safety Gate decides as before. The Evolution page reads itself again when you come back to it after a minute or more.
- **LTPO touch wait without processes.** With forced LTPO and peak on touch the controller started about two `getevent` a second during a scroll, 43-61 s of CPU an hour in field logs. The wait is now a command of the ASB binary (`asb --touch-wait`): one process for a whole gesture, two looks a second while a finger moves, asleep between touches. A binary without the command keeps the old wait. The saving on a phone has not been measured yet.
- **A sleeping phone is not a stalled log.** Between samples the recorder waits with `sleep`, which stands still while the phone is suspended. The age of the last sample was taken from `/proc/uptime`, which goes on: after a night the menu offered to stop a healthy recording and the report withheld every verdict ("0 of 5 areas"). The awake clock is now written before the wait (`awake=` in `recorder_heartbeat.env`), and the menu and the report compare with it. A recorder that does not go on while the phone is awake is still reported as stalled. Not checked on a phone yet.
- **The infinite log paces its long jobs by their cost.** On a OnePlus 13R each report took 25 s and each hourly snapshot 53 s: 953 of the 3351 s of CPU the recorder used in 19 h. The next report now waits at least 200 times its own length (30 to 90 min) and the next snapshot 120 times (1 to 2 h); a phone that does them quickly keeps the usual pace, and a stop still writes both. The frame row reads the processes in front without starting two programs for each.
- **The last phase of a full-day log is counted once.** The final report adds the phase still open to the ledger, and took the one it had just closed again. A capture stopped after the night printed 430 minutes of sleep as 860 and the night row at half its drain (0.28 %/h instead of 0.56). Reports made before this fix double their last phase; `phase_ledger.tsv` itself is right.
- **Background restraint remembers across a reboot.** An app is offered for restriction after the same evidence in two screen sessions, but the first session was kept in memory only. On a phone restarted every day the second never came, and one app was "seen once" eight times in a week. The evidence now lives in `/data/adb/asb/zygisk_guard_pending` for seven days. Nothing is restricted without your confirmation, as before.
- **Cheaper at rest.** In the Glass theme the cards, the header and the status row no longer blur what is behind them: that is the plain canvas, so the look is the same, while the moving logo made the WebView compute up to 28 blurs again for every frame. The tab bar, windows and toasts keep their blur. While a window is open, the logo and the status dots under it stand still. On the bench (Chromium, software renderer) the renderer's work fell from 777 to 85 ms per second on Home and from 916 to 76 in Settings.
- **Home at once.** After each fresh read Home keeps a small snapshot (profile, the Smart line's state values, the drain figures on the cards) in the WebView's storage. The next start paints it immediately, slightly dimmed, with the profile cards and the profile button inactive until the first fresh read replaces it. A snapshot older than a day, from another module version or another WebUI build is not shown; the card figures only in the language they were written in.
- **Built, not hand-trimmed.** The module zip carries a built WebUI (`tools/asb_build_webui.py`, esbuild 0.25.0): the main script is minified into `webroot/app.js` and loaded with `defer`, the other scripts and the styles are minified, comments go. The readable `index.html` stays in the repository. The settings registry stays line by line in the page (not executed) for asbdiag and the installer. The page, `app.js` and every translation carry one build tag; when a WebView mixes two builds right after an update, the WebUI asks to be closed and reopened instead of running half old. asbdiag 0a5: `webui_build=<tag> check=ok`.
- **The active-profile window** (tap the profile name in the header) starts with what the profile does now in plain words. Smart: the situation (kind of use, the app in front, charging, battery, network, heat), where its settings come from (this app's recipe, the kind of use, the general one or safe defaults), what the phone is doing, heat saving, charging, how many of Smart's levers only report, ask first or run on autopilot, how many proposals wait for an answer, and a link to "What Smart changed". Other profiles: who sets the CPU limits, the lowest CPU speed, the heat limit and the writes. The explanation shows two lines with More; the four counters open the log filtered to that view (or the profile settings); only a count above zero is red; the pill names the application number when there is one, otherwise when the profile was last applied. Everything the window showed before is still there.

**Evolution, night experiments and the audit (24.12.2026).**

- **The lab gets its share of the screen-off windows.** The window queue split them between the Smart records and the lab on paper only: in 73 of 74 reports the lab was given no window at all, and "the records are busy" was the first reason an experiment did not begin. A records block still open from the screen-on time counted as a held window; "the lab could use it" was read from the previous tick and always said no on the first tick of a stretch; the records and the lab each end a block and begin the next inside one tick, so there was never a moment to hand the window over. Now a block that has run its time no longer holds the window (the block itself is still never cut), a new stretch is offered to the lab first, and a lab with nothing to learn there gets none. Time asleep inside a block counts as block time.
- **A night experiment no longer loses the night after a gap.** The window for the next night was written when the past night was closed. A night without a record (the phone on the charger, under 3 h with the screen off) closed nothing, the window stayed yesterday's, and the following night ran without its setting and could not count: on one phone every night after a gap was lost that way. Now the same window repeats each night until the planner writes the next.
- **A setting you changed stays yours.** An experiment compares the new value against your own. If you change it during the experiment (by hand or with a preset), your choice is in force at night, the experiment ends as "you changed the setting" and starts over from the new value.
- **Why a night did not count is shown.** The Evolution page and asbdiag show how many nights of the experiment did not count and why the last one did not: the setting was not in force the whole time, under 3 h, playback, the battery counter gave no reading. A running experiment reports its own nights and pairs (the line used to read "0 nights, 0 pairs" until the verdict).
- **The autopilot does not spend every window on the accuracy check.** The check was asked for every two hours until it passed and held the sleep windows for up to 36 h: two phones gave it every window for two weeks. After a check that did not pass, the next automatic one waits 6 h, a day, three days, then a week; a check cut short by a reboot or stopped by you is not counted. The button on the page is not held by this, and the page says when the autopilot tries again.
- **Results on the Evolution page.** The "Results" row counts the settings: decided, being tested, rejected, too noisy to measure on this phone. The lab's and the records' summaries are rewritten every 15 minutes even without a decision (on a phone with every experiment held they used to show the first minutes for days).
- **A trial with no chance of a verdict is not run to the end.** The lab does not start a trial where the phone's noise would take more than 150 pairs, but a trial already running went on to all 150: the challenger was in force for half of the blocks for weeks and no verdict came. Now, from three times the old pair count on (36-48), a trial goes on only while the difference seen so far, kept up to 150 pairs, would reach at least t 1.0. In the simulation on the real verdict code a setting with no effect ends after about half the blocks (150-160 instead of 290-300), and a real 10 % saving is found as often as before (97 % at 20 % pair noise, 98 % before).
- **A memory stall: what the phone is waiting for.** On a screen-on stall swappiness was raised by 20. When the phone is waiting for app pages to come back out of zram (twice as many of them as file pages), the raise would only push more of the same into zram: the profile's value stays. On file pages, and where the kernel keeps no separate counts, the rule is as before.
- **Small audit fixes.** Turning blur off no longer pokes the window manager on every profile apply or in the first 3 minutes after boot. Wi-Fi power save switched on by a profile returns to its earlier state when the profile goes back to "auto". The night app pause and night Doze are also released when Smart no longer knows the sleep window. `sched_util_clamp_min` stays the firmware's value under a live governor after a profile switch too. The "5G only when needed" watcher reads the traffic counters with one process instead of a dozen.
- **Icon plates.** The icon of a category, a profile, an enabled tweak, a page emblem and the pill of the bottom bar are one plate: a gradient from a bright corner to a deep one, a soft light and a dark glyph on it, without the neon outline and glow (a hundred filters less on a long page). A plate has one hue: a tweak takes its category's, a profile its own, everything else the ASB emerald; audio is burgundy. A tweak at stock keeps a quiet neutral icon, so a filled plate means "on".
- **The light theme and the glass look are checked by pixels.** A test cuts every icon out of a screenshot in the four looks and requires the glyph to stand out from what is under it. Found and fixed: the Infirmary's green cross on a green plate, pale section icons of the Zygisk page and of the three buttons beside the search in the light theme, near-white text on the wide buttons of the Battery category and a pale kicker of the profile sheet there too, and in the glass look over the light base the Monitor's tiles and the Smart banner were near-black with dark text - the rule of the dark glass held there too.
- **Softer sounds.** Every cue goes through one soft low-pass filter: the same level, edges half as sharp, the error cue a quarter.

### 🔔 11.6. Notification fix and one battery-drain figure

**Notification fix** (Config → Battery → Sleep & Background) is a per-app repair for notifications that arrive late — only once the app is opened, or only when the screen turns on. The user ticks the affected apps and taps *Fix notifications*; `runtime/asb_notif_fix.sh` then, for exactly those user apps:

- adds a user Doze exemption (`deviceidle whitelist +pkg`) where the app had none;
- sets `RUN_ANY_IN_BACKGROUND`, `RUN_IN_BACKGROUND` and `WAKE_LOCK` back to `allow` where a package or uid mode restricted them;
- sets `USE_FULL_SCREEN_INTENT` back to `allow` where it was switched off: without it Android 14+ shows a messenger's incoming call as an ordinary notification instead of the call screen. The previous mode is kept in fields 15–16 of the record (added to older records on the first pass). How long the app rings or vibrates, what it does in silent mode and what reaches a watch is decided by the app's own notification; ASB does not change that;
- removes the uid from the background-data denylist and, while Data Saver is on, adds it to the Data Saver allowlist;
- puts the app on ASB's own keep list, so Doze trimming, the wakelock watcher and background trim leave it alone, and lifts an ASB per-app wakelock limit on it.

Every original package mode, uid mode, exemption and list membership is recorded first (`/data/adb/asb/notif_fix`) and read back after the change; unticking an app, removing every app or uninstalling the module restores exactly what was there. The two early service ticks and the half-hourly tick re-apply a selection that the ROM's boot sweep reset. The notification permission itself and the ROM's own per-app switches (background activity, auto-launch) are reported, never changed. ASB settings that delay push for every app (strict Google services trim, HeyTap push off, the ROM's Athena killer) are listed with a one-tap change through the normal Settings path; savers are listed as information.

**Latest night evidence, without an invented single cause (buildfix14).** In the supplied 977-minute capture, `night(longest)` covered 410.0 minutes with a 6% SOC drop, 0.88%/h and 8.8% awake; the separately defined `sleep` row covered 391.2 minutes with 7%, 1.07%/h and 9.9% awake. Android's separate screen-off/CPU window and the recorder's `idle` row are not interchangeable windows. The recorder's own awake periods bias sampled sleep/idle current, so SOC-based `%/h` is stronger evidence than those current samples. WhatsApp contacts sync, YouTube AudioMix, SystemUI AOD, Samsung Health PedometerLib, Facebook WorkManager, GMS and radio/RTC/Bluetooth kernel causes are candidates in overlapping observation windows, not an allocation of those six nightly percent. Two asbdiag snapshots retain the same relevant settings, and their unnormalised session counters do not prove an ASB regression. No verbose-logging, ASB-timer, kernel-tweak or wakelock-collection single cause was established; no automatic app block or kernel change was made from this evidence.

**Battery drain (profile-scoped in buildfix21; shared Home/Monitor rules in buildfix22).** The profile selected as active in WebUI and its time-to-empty basis use SOC-derived screen-on `%/h` accumulated since this boot, plus the latest qualifying night. Selection does not depend on the meter's lagging or empty runtime `current` line. An inactive profile uses only its own latest completed continuous screen-on session (at least ten minutes) and its own latest night; if no completed session exists, its own valid aggregate is allowed with exact scope in the tooltip and detail sheet. The active profile's global night or current screen-on window is never presented as another profile's history. Visible *history*/*window* labels are removed from cards, and Home and Monitor call the same evidence-selection functions. The drain sheet retains the governor's live window as a separate *Right now* line, and the Infinite Log keeps its own capture window. Charging, battery resets, implausible steps and long unconfirmed screen-on gaps are excluded; a window without a positive SOC step is shown as an upper bound `<x`, not as a proven zero. The current-sensor scale is still reported separately (“reads about N× low”), never substituted for SOC evidence.

**Compact WebUI (buildfix22).** Kernel badges show the actual readable value instead of a redundant *On* prefix. Monitor tiles use short localized labels without ellipsis. Long Zygisk notes are grouped into one native disclosure per section; Junk Cleanup categories and secondary SOTER diagnostics share that treatment. Battery Fix details follow its operational steps and actions. Repeated generic *Application* keys are omitted from report package rows while the exact action, package identity and clean text export remain. Visible Monitor refresh starts at five seconds and backs off through 10/15/20 seconds for unchanged snapshots; no second polling owner or persistent worker is added.

**Flat live-info sheets, categorical graphics and latest-night ownership (buildfix23).** Current, history, raw-source and pressure regions override Glass's nested `!important` material: transparent background, no shadow/backdrop filter/lateral border/radius, and only quiet dividers beneath one sheet-level surface. Explanations use readable wrapping and normal sans source text. Categorical history becomes a small proportional colour strip plus legend with an accessible textual distribution; numeric temperature history keeps its sparkline and insufficient history stays a wait message. The existing renderer creates plain DOM/CSS only—no canvas, animation, timer, polling owner or extra root read. For active and inactive profiles, a newer per-profile night takes precedence over an older global record; only evidence from the most recent local 04:00-11:59 morning qualifies as *last night*, so an old saved window cannot remain under that meaning indefinitely.

### 🧷 11.7. Hook-module crash detail and the restart-loop guard

**Crash detail.** For every native crash (tombstone) asbdiag, the infinite-log report and Device diagnostics print the crashing thread, the `Cause:` line, the failing function inside an injected library (an installed app's code loaded into another process — typically a hook module), the module's own Java classes on the crashing stack nearest first, and whether a hooked method was running. asbdiag then summarises per module: processes taken down and how often, failing function, classes on the stack and, when the hook framework's database is readable, the apps the module is enabled for. Device diagnostics counts native crashes per module (`tombstone_hooked`); two or more become a finding. This is attribution from the stack, not a verdict on the module: confirm by disabling the module for the named app.

**Restart-loop guard** (Zygisk page, off by default). `runtime/asb_zygisk_guard.sh` samples the Zygisk start ledger on the five-minute service tick while the screen is off. A user app whose screen-off starts grow by 6 or more per 5 minutes first becomes a dry-run proposal: AppOps is unchanged until the same kind of evidence appears in at least two separate screen sessions and the user approves that package. Only then can it receive `RUN_ANY_IN_BACKGROUND=ignore`, with its previous package/UID modes recorded and the write read back; **Give back now**, screen-on, guard off and uninstall restore the recorded state. Protected classes (messaging, mail, alarms, navigation, wearables, VPN, authenticators), the Doze keep list, notification-fix apps, user-exempted apps, apps the user already restricted and system apps are never touched. Immediately before an automatic write, positive exact-alarm, foreground-service and notification listener/policy-access evidence also vetoes the restriction. Empty or unavailable runtime output is not treated as proof that such protection is absent. Every decision is kept in a bounded event log shown on the page. The guard needs the start ledger (Battery or Auto, or equivalent Custom settings).

**Link state "quiet".** The Zygisk companion writes its state only when an app process starts. When it has confirmed the current policy and recorded starts, but nothing has started for more than 5 minutes, the link reads `quiet` ("Channel confirmed · quiet", with the minutes since the last start) instead of `stale`. `stale` remains for a companion that never confirmed the current policy.

**Self-push card.** The infinite-log report names an app that restarts its own notification service on a wakeup alarm 30 times or more in Android's battery history, and points to the app's own keep-alive switch. With Google services trim on strict the card names that setting first, because it removes the Doze exemption push relies on.

### ⚡ 11.8. Faster app starts from the Zygisk start ledger

**What it does** (Zygisk page, off by default). `runtime/asb_zygisk_aot.sh` ranks the apps you open by their top-app process starts in the Zygisk start ledger, summed across boots and halved every 14 days, so the ranking follows what you use now (without the ledger, by the launches in Android's launch log), and reads each app's ART state. An app among the eight most opened that runs without ahead-of-time code (`verify`, `quicken`, `run-from-apk` …) is compiled with `pm compile -r bg-dexopt` — the reason Android's nightly maintenance uses, speed-profile at background priority.

**When.** Only while charging, with the screen off and a **known** battery temperature below 40 °C; missing or malformed temperature data fails closed. There is at most one package batch per charging session, at most four apps per batch, one batch at a time and 15 minutes per app at most. The conditions are checked again before every app. Apps that already have compiled code are never recompiled; an app whose compile changes nothing (no usage profile yet) is retried after 7 days, and even an expired retry waits for a new charging session after the session's batch was used.

**Measurement.** The five-minute service tick reads `wm_activity_launch_time` and `am_proc_start` from the events buffer (the ActivityTaskManager "Displayed" lines as fallback) and keeps the last 400 launches; a launch is cold when Android started the app's process for it. The card and asbdiag (`launch_art`) show each app's cold-start median and, for an app ASB compiled, the median before and after. Compiled code is the state Android's own maintenance produces, so disabling or uninstalling has nothing to restore; the feature's files are removed.

**Excluding an app**. Every listed app has an **Exclude** button. An excluded app is never ranked or compiled by ASB again, and a running batch skips it. The same owner exclusion is also a compatibility boundary for **new** ASB Zygisk processes: observation, the start ledger and cold-start assistance return before companion connection, including for `:worker` process names. Already running processes must be restarted; exclusion does not manage the app's other Zygisk modules or undo unrelated ASB restrictions. If ASB compiled the app, its compile state is reset in the background to the one Android installed it with (`pm compile --reset`); the event list shows `reset` with the filter before and after, or that Android refused. An app that Android compiled itself is not reset. **Allow again** takes the app off the list. Exclude/include immediately synchronizes `zygisk/policy`; a failed or unavailable sync returns `result=partial reason=observer_policy`, never a false success, and can be retried. Android's own nightly maintenance may still compile the app. If the problem persists with the ASB Zygisk master switch off as well, its cause is outside this ART/Zygisk path and needs separate device evidence.

### 🌙 11.9. Night wakers and screen-off period summaries

The restart-loop guard (11.7) has a second level, **Loops + night wakers**. An app whose process starts 8 or more times during one screen-off period, at any pace, is restricted the same way as a loop until the screen turns on; the count runs from the first screen-off sample of the period. The same protections apply, and "Restrain loops" is unchanged.

Each restriction records the start-ledger count when it began, so the page, the lift event and asbdiag show how many process starts still happened while it held. Every screen-off period of 15 minutes or more leaves a summary — process starts of all apps between the first and the last screen-off sample, apps restricted, the top three — and the last seven are kept. Compare periods with and without the level to see what it changes on a given phone; no saving is assumed.

### ☀️ 11.10. The guard with the screen on and apps you never open

**Screen-on loops.** While the screen is on the guard counts each app's *background* process starts (screen-on starts minus top-app starts in the ledger). A user app whose background starts grow by 6 or more in 5 minutes while none of its processes is visible (`dumpsys activity lru`) is restricted for 30 minutes and given back as soon as it is in use; screen edges do not end the hold.

**Start history.** With the guard on, start counts are summed across reboots. The page and asbdiag list the apps with the most background starts and how often each was opened.

**Apps you never open.** After 3 days, a user app with 30+ background starts, no top-app start, `am get-inactive` = idle and none of the guard's protections is suggested. One tap sets `RUN_ANY_IN_BACKGROUND=ignore` (Android's "Restricted" battery setting); opening the app, "Give back", guard off or uninstall restores the recorded mode. Each restricted app shows its background starts per day before and after.

### 🤖 11.11. Automatic setup and Actions placement

**Automatic setup** follows the single Mode choice instead of offering a competing set of profile buttons. It ranks `pm list packages -3` candidates by existing top-app start counts (persistent ART counts plus the current native ledger), then by package name, validates every name again and keeps at most 64 for observation. **Auto** (`auto`) enables all four observer switches plus guard `wakers`. **Battery** (`battery`) enables observer + ledger + guard `wakers`, with cold-start and lifecycle requests off. **Performance** (`launch`) enables observer + ledger + cold-start assist, with guard off. The legacy **Observe** profile remains accepted by the runtime for compatibility, but is not a fourth WebUI preset. No preset enables ART. The observation list is not an AppOps restriction list; only the two-session, per-package-confirmed guard can automatically restrict an eligible app. An empty Package Manager answer preserves the last good list.

Before the first automatic enable ASB saves the previous package list, four observer switches, guard level and ART ownership. Disable restores that state exactly instead of blindly turning features off. Safe mode refuses automatic enable and is never cleared. Existing boot/hourly service passes refresh membership; unchanged refreshes do not rewrite policy. Commands: `auto-enable observe|launch|battery|auto`, `auto-refresh`, `auto-disable`; `status` exposes `automatic_profile=observe|launch|battery|auto|legacy|off`. In Actions, the Zygisk evidence block follows Sleep and precedes System.

### 🔗 11.12. One engine: launch classes, LSPosed and other Zygisk modules

**Launch classes.** `runtime/asb_zygisk_link.sh classes` joins Android's launch log (cold-start times, the same data as 11.8) with LSPosed's scope (read-only through `asb --lspd modules`). An app with 3 or more measured cold starts and a median of 1000 ms or more is *slow*, 400 ms or less *fast*; before 3 starts are measured, an app with an enabled LSPosed module scoped to it is *slow* once the median of its measured starts is a second or more; the earlier implementation classed every hooked app, 27 on the owner's phone, most of them never opened. Measured data always wins. Protected names (SystemUI, the framework, root managers…) are never classed. At most 64 apps per class go to `zygisk/classes` (`v=1`, `slow=`, `fast=`), written only when the set changes, removed when the cold-start lift, the observer or safe mode is off. The policy sync builds it (without reading logs, so the boot-time sync stays fast) and the half-hourly service pass refreshes it.

**Companion and governor.** For a top-app cold start the zygote side now names the package to the root companion; the companion looks up the class (re-reading the file only when it changes) and sends a fixed opcode: `zygisk-launch-long`, `zygisk-launch-short` or the usual `zygisk-launch`. No package reaches the governor. A slow app's cold start carries the lift to twice `unlock_lift_s` (10 s at most) or arms one that long; a fast app's arms half (1 s at least) and ends early only the lift its own tap armed — never a wake's, a first touch's or a lock press's. Profile, thermal and warm-die gates are unchanged. A governor that does not answer the new opcodes gets the plain one. The classes file is separate from the policy, so a Zygisk library without launch-class support never sees an unknown key; it simply keeps the usual lift.

**LSPosed and other modules.** The guard (11.7–11.10) never restricts an app that is an enabled LSPosed module (`/data/adb/asb/zygisk_lsposed_modules`, refreshed with the classes). The root manager's unmount flag (`PROCESS_ON_DENYLIST`) is only counted: KernelSU sets it for every app without root by default, so the earlier rule to keep the observer out of flagged apps silenced the whole allowlist and was later withdrawn. Other Zygisk modules are listed (name, on/off) and never changed. ART (11.8) compiles slow-starting apps first. With the screen off (as the governor published it) the companion does not send a lifecycle refresh the governor would only wake up to veto (`hints_screen_off`).

**What you see.** The Zygisk page card "One engine" and asbdiag (`link_class`, `link_gov`, `link_hooks`) show the classes, the governor's class counters, the LSPosed inventory, other Zygisk modules, the cold-start median of hooked against unhooked apps (different apps — a comparison, not the cost of hooks) and one row per app: class and why, LSPosed modules, opens, background starts, guard, ART and protection lists. No saving or speed-up is assumed; the counters and medians are there to measure it.

### ⏱️ 11.13. Pages that paint before they wait, a one-tap log stop and a wakelock history

**Synchronous root calls.** KernelSU-family managers run `ksu.exec` on the page's thread. Every place that shows a loading or busy state now awaits `asbPaintYield()` before its root call, so the state reaches the screen. The Device page and the Monitor's battery card also start from the last reading kept in this WebView's storage (Device 7 days, Monitor 30 minutes). Device snapshots remain fully readable: their timestamp/status communicates freshness without dimming the content, and a failed explicit Refresh preserves the cached content. Monitor's separate stale-snapshot presentation is unchanged. The Monitor reads the drain meter and the ROM snapshot in the governor's batch.

**Stopping the infinite log.** `full-day-stop` answers `status=stopping` and records it; `status` keeps answering `stopping` (with `since=`) until the recorder exits, and a repeated stop sends no second signal. The recorder ignores TERM/INT/HUP while it finalises; the helper still forces the end after 240 s.

**Concurrent Infinite Log starts (buildfix18).** A launcher that finds its child exited no longer reports failure merely because another request replaced its token. Only when the replacement token is different **and** the current recorder/launcher handoff is verified live does that request join the winner with `status=already_running` and its PID. A same-token recorder failure still returns `error=recorder_exited`; a changed token without a verified live owner remains a failure too. The bounded three-read handoff check adds no polling worker, no second recorder is launched from this branch, and a foreign lock is never removed.

**Wakelock history.** `wakelock_hist` (`epoch|package|seconds`, 7 days, 3000 lines at most) grows on the hourly screen-off pass and on every opening of the picker from the change of Android's since-unplug counters; a counter that went backwards (a charge, a restart) counts whole. The picker ranks by the larger of the two windows and lists every other user app for an explicit choice.

**Comparable active drawing and phase share (buildfix20).** Infinite Log separately aggregates ordinary intervals drawing at least 20 FPS, excluding near-still scenes and wake-spanning rows. A high deadline-miss share on a few waiting frames is therefore not used as proof of scrolling stutter or a reason to raise a ceiling. The phase table adds each phase's share of all positive battery-percent steps in the capture; this is not causal energy allocation. A zero LTPO Video capture delta stays visible, and watching is not presented as an active lower rate. A missing decision reason remains unknown rather than inferred.

**Repaired I/O read-back (buildfix20).** The two exact `asbdiag` `sed` rules for `io_scheduler|` and `io_scheduler_options|` no longer use a delimiter that collides with the key's literal pipe. Diagnostics print the current scheduler and exposed options instead of `bad pattern`; `tools/asb_diag.sh` and `system/bin/asbdiag` remain synchronized.

**Actionable Infinite Log report (buildfix19).** Screen-on drain values explicitly name their own windows: long-term profile history, the current Smart window or the whole report capture. They are not forced to match. Package rows for the main night holder, screen-off starts and wakelock evidence open the existing component manager for that exact package; kernel tags and alarms remain evidence, not app actions. Thermal severity uses the longest continuous warm run, not accumulated minutes alone: a 45 °C peak or many short episodes is context rather than automatic danger. Recommendations do not invent games, calls or charging activity that the capture did not identify.

**Exact Activity/Service limits (buildfix12, expanded in buildfix19 and buildfix21).** Open **Settings → Battery/wakelock controls → Act on Wakelocks → an installed user app → Services**, then use **Activities and services**. Discovery is on demand through `dumpsys activity activities PKG`, `dumpsys activity services PKG`, `dumpsys package PKG` and exact component evidence in `dumpsys batterystats` job tags, merged with ASB's restoration ledger. Installed system packages are accepted by these explicit component APIs, including modern `Activity/Service Resolver Table` declarations; package-wide WAKE_LOCK controls remain third-party-only. Current, declared, job-history and saved origins remain distinct; declared-only components are read only. A WorkManager Worker name is never fabricated into a Service class. The modal searches the full `PACKAGE/CLASS`, puts components already disabled through ASB first, then running components, and never treats absence from the current records as proof that a manifest component does not exist.

After a second-tap warning, Disable targets exactly `pm disable --user 0 PACKAGE/CLASS`; `dumpsys package` read-back must confirm the state or ASB rolls back to the recorded `default`/`enabled` state. The ledger is `/data/adb/asb/wakelock_services` and stores package, exact component, original state and kind; a component disabled outside ASB is not adopted. Restore uses `pm default-state --user 0 PACKAGE/CLASS` for an originally default component or `pm enable --user 0 PACKAGE/CLASS` for an originally enabled one and verifies read-back. Legacy three-field service entries remain Service-compatible. **Disable persists until Restore; there is no automatic screen-off component mode.** This is not process freezing or whole-package disabling, and no polling worker was added. Android's generic `androidx.work.impl.background.systemjob.SystemJobService` is package-wide WorkManager infrastructure, not a single named worker: the UI warns that disabling it can affect all of that app's WorkManager jobs. Runtime discovery can be incomplete on a ROM, and energy cost is not inferred from presence in this list.

### 🎞️ 11.14. Why a frame was late, the Battery lift and the GPU, one battery-statistics read

**Why frames were late.** `jank_trace.tsv` says how many frames missed their deadline; it cannot say why. From the same `dumpsys graphicsstats` the recorder already reads each screen-on poll, `jank_detail.tsv` keeps two rows per interval - the app with the most janky frames and SystemUI: frames, janky, slow UI thread, slow draw commands, slow bitmap uploads, deadline missed, the interval's frame-time and GPU-time p50/p90/p99 (deltas of Android's own histograms), frames whose GPU work alone took 8 or 16 ms or more, and the GPU ceiling in force (kgsl `max_pwrlevel` and its MHz; `-` and the MHz where devfreq `max_freq` is the lower one, whoever set it - captures of older builds read level 0 there). The report groups them by app and ASB state and names a cause: GPU (GPU work over a 60 Hz frame in at least 40 % of the late frames), UI thread, RenderThread, GPU at 120 Hz only, or none of these (the app or the compositor pacing its own frames - no ceiling changes that). An app seen in two states gets its GPU-over-a-frame share under each GPU ceiling; that comparison is what decides whether Battery's light-idle GPU step (`bat_light_idle_gpu`) costs frames. The per-poll package file keeps histograms only for apps that drew since the previous poll (`?` for the rest).

**The Battery lift and the GPU.** Every lift - wake, first touch, tap, app switch, lock press, cold start and the recorder-only jank guard - raises the CPU ceilings and the top-app uclamp. On Battery it now also lifts a GPU ceiling below Battery's own light-idle envelope (`ASB_BATTERY_FLOOR_GPU_MAX_PCT`, 40 %) to that envelope for the length of the lift; a higher ceiling is never lowered and an unmanaged GPU stays unmanaged. `unlock_gpu` / `unlock_gpu_lifts` in the state file and asbdiag.

**GPU evidence reviewed for buildfix12 — no universal change.** The supplied captures had `smart_media_guard=0` and late YouTube/Instagram frames at ceilings including 646, 589, 578, 500, 461, 422 and 382 MHz. Thus the observations do not isolate one ceiling that can be raised or lowered as a general fix. A high busy percentage at a low clock also does not measure GPU energy: clock, work duration, voltage and the actual workload are needed. Buildfix12 therefore adds no OnePlus frequency table, universal GPU cap/floor or cross-device media rule. Existing activity, thermal, vendor and profile guards remain; a future change needs comparable on-device evidence that isolates one variable.

**One battery-statistics read per pass.** The hourly screen-off wakelock pass takes `dumpsys batterystats --charged` once (a plain dump where the option is refused) and every parser - kernel wakelocks, the app ranking, the 7-day history, Wi-Fi multicast - reads that copy. It used to dump the full statistics, history included, up to four times per pass.

### ⚡ 11.15. Complete Monitor and report views before the fresh read

**Monitor's display snapshot.** The 30-minute WebView snapshot now includes all nine live cells: their painted text, metric class, dynamic label and tooltip. It is accepted only for the same selected profile and UI language and is painted immediately without a one-to-two-second dimmed opening; freshness is communicated by the following read rather than by obscuring the page. Raw between-read state (`cpustat`, thermal-trend history and similar counters) is deliberately excluded, so restoring a view cannot alter the next delta. The single scheduled start-up poll begins after 250 ms rather than 1.5 s; when the view needs priming, learner data rides that existing `runBatch` shell. There is no additional poll, worker or root shell.

**Per-tweak evidence, not invented attribution.** The infinite-log report's **Tweak evidence** card projects existing capture facts without another collector: cap-readback observations, at-cap/below-cap jank associations with both frame populations, Zygisk/Governor action deltas, LTPO lowered time, Wi-Fi Leave counters, Smart learner decisions and ASB overhead. Direct actions prove only that an action/readback occurred; at-cap figures remain associations across different workloads; Smart counters retain governor-session scope. Battery, temperature and smoothness benefits require a comparable on-device A/B with one changed variable. A missing row means the capture exposes no evidence for that tweak, not that it is unsupported or had zero effect.

**Infinite-log report snapshot.** A non-empty digest below 600,000 characters is kept in this WebView for up to 7 days. Opening the page parses and paints it immediately with its timestamp and stale styling, then refreshes through one coalesced digest call. With no snapshot, `asbPaintYield()` lets the animated loading card reach the screen before the synchronous root bridge. A failed refresh keeps the complete last good report; `no_capture` clears it. A completion after page close can update the cache but cannot repaint the closed page.

### 🪶 11.16. A lighter LSPosed

**What ASB reads.** The ZYGISK page has an **LSPosed** card. It reads LSPosed's own module and scope database (`asb --lspd modules`) and joins it with several sources:
- Android's usage history (when each hooked app was last opened);
- the Zygisk start ledger (background starts per day);
- crash and ANR records whose stack runs through a module's code.

Each module gets its reach (the Android framework, SystemUI or apps only), a verdict (**costly**, **worth checking**, **light**, **off**) and the reasons for it. LSPosed reports no energy per hook, so a verdict is an evidence-based estimate. The evidence is read in the background, at most every 6 hours while the card is in use.

**Lighten, by tap.** **Lighten** removes a module's scope only from the apps listed under it:
- apps not opened for 21 days that still start in the background;
- apps whose crashes run through that module.

The framework, SystemUI and the module itself are never touched. **Switch off** clears LSPosed's own enabled flag. Every change needs a second tap within 5 s. Every change is journaled with **Undo** and **Undo all**, and uninstalling ASB undoes them. LSPosed reads its database when it starts, so changes take effect after a reboot.

**Automatic (opt-in).** Once a day ASB applies the same scope removals by itself, with narrower conditions:
- an unused app with at least 4 background starts a day;
- a crash loop of at least 5 crashes through the module.

These apps are never touched: messengers, mail, authenticators, wearables, alarms, navigation, the Doze keep list and notification-fixed apps. No module is ever switched off automatically.

**A/B test.** For one module ASB measures:
- a day with the module (at least 6 h with the screen off and 1 h on);
- then switches it off and waits for your reboot;
- then measures a day without it, and switches the module back on.

The comparison covers the screen-off and screen-on drain (%/h) and the CPU time of the apps it hooks. A difference counts only above 15 % and a fixed floor: 0.10 %/h with the screen off, 0.5 %/h on, 20 s/h of CPU. Two days still differ in usage, signal and temperature, and the card says so.

### 🧠 11.17. Smart V9

**What V9 adds.**
- **Only games in the game table.** The guess "this is a game" from heat and a busy GPU is made only once the app has been in front for 45 seconds (the heat may be left from the app before it), and a slot is given after two minutes in a row. The system's own apps never become a game by a guess. An entry without a single session is not shown and does not survive a restart.
- **The warm-return guard knows the scatter.** A drop in the warm-return share is a breach only when it is larger than the scatter of that many returns. Ten points over eight returns used to be enough, and the cached-process lever stopped by chance.
- **The memory and background levers have their yes.** Compressing cold apps instead of closing them (KRILIKD kernel), room before a heavy start, the memory policy trials and the smaller background share under a heavy app act once the class "Cached processes by RAM" or "Background apps" is on Autopilot. The 14 report days and every guard stay.
- **The page "What Smart changed".** Three counters on top, answers first, the levers as a short grouped list, and the section dock at the bottom.

**The V8 base.**
- **A screen-off window queue.** While the records try a screen-off setting, the lab does not have to wait: the two share the windows. The records keep at most half of the screen-off block time, or a quarter after four trials without a win. The lab gets the rest when it can use it. A running block is never cut. A turn the lab does not take within three ticks goes back to the records. It appears as `queue|…` in asbdiag and `smart_records.txt`.
- **Early "no difference".** A trial closes as soon as even the most favourable end of its interval (mean − 2.5 standard errors) is not 3 % cheaper. More pairs could not make it a win and would only spend windows. Such closures are counted as `futile=` on the same line.
- **The KRILIKD kernel energy counter in the lab's screen-off blocks.** When the kernel exposes `/sys/kernel/krilikd/energy`, a block records it beside the charge counter: the share spent asleep and the sleeping current. When the charge counter file does not move, the block is measured with the kernel counter. The kernel reads the same battery gauge, so blocks are not shorter. It appears as `kmeter|…` in the lab summary.
- **The glance predictor.** At every screen-on Smart predicts from the half hour of the day whether the session will be a glance (under 90 s), and scores itself at screen-off. Until its "glance" calls have 40 scored cases at 85 % precision or better, it runs in shadow and changes nothing. After that, a wake it calls a glance gets a lift 20 points lower and 2 s long. The first touch, an app switch, a cold start or the lock key bring the full lift back at once. If precision falls under the bar, it returns to shadow. This applies to Smart only. asbdiag shows it as the "glance predictor" line.
- **The next-app predictor (shadow).** Smart counts the switches between the 32 apps used most and corrects them by the hour of day. At every switch it writes down the three likeliest next apps and scores itself at the next one (hit@3). It acts on nothing in this stage. Later stages (working set, file-cache prefetch) may ask it only once 100 scored switches have the next app in the top 3 at least 60 % of the time. It never starts a process. asbdiag: the "next-app predictor" line; state `next_mode`, `next_scored`, `next_hit3_pct`.
- **FAIR kernels get their own table.** On a KRILIKD kernel with FAIR (its own `migration_cost_ns` is 0, or the caps file says `FAIR`) Smart keeps the author's 0 whenever the screen is on; before, a calm screen got mainline's 500000 and a hot one 1000000. With the screen off it still writes 1000000. The Smart lab has a knob for it, `krilikd_fair`: with the screen on it compares 0 and 500000 in pairs of blocks and keeps the wait only if it costs less on this phone without more time at the ceiling or more warming. Never in a game, never under the performance goal, and only with `kernel_fair=auto`. Other kernels keep the old table and never see the knob.
- **A Smart pass costs less.** The tuner, the kernel controls and the I/O helper read files with the shell's own means, write only what differs, and mount debugfs only when the choice changed or ten minutes passed. A calm screen keeps the I/O scheduler of the last app instead of draining every queue to change it.
- **Experiments survive updates.** Each lab knob now stores the version of its measuring code with its evidence. A knob is reopened only when that version changes (reason `retest_measure_version`). A new ROM or kernel keeps the verdicts and the pairs; only a half-pair from the old build is dropped, and a best setting that became dearer is still caught by its cost (`retest_cost`). An older store adopts the current versions once, without a reopen. asbdiag names the reopen reason (measure_version, or "build kept"); the lab summary has a `kver|…` line.
- **Multitasking metrics (measured only).** Smart V8's later stages are judged by four numbers, in the "MULTITASKING" section of asbdiag and as `mt_*` state keys:
  - warm returns after more than 30 min, 4 h and 24 h away: the app's process is older than the switch (warm) or started in the last 45 s (cold);
  - why apps ended: Android's `dumpsys activity exit-info` read once two minutes into a screen-off, at most every 6 h, counted as low memory, too many cached (Android's own cached and empty process limits), freezer, other system kills, user, crash/ANR and own exit, by Android's reason and subreason numbers (counts only, no app names);
  - jank after a return: the app's frame counters read about 2 s apart right after the governor sees the return, at most every 10 min. This is a sample, not an exact first-2-s window: the governor sees a switch up to one tick late;
  - switch time: Android's activity launch times from the same screen-off pass, median, warm and cold apart.
  `runtime/asb_multitask.sh status` prints them for scripts.
- **Lever contracts.** `runtime/asb_lever_contract.tsv` lists every lever Smart may move, the planned ones included, with six fields: bounds, the one owner that writes it, the read-back check, the rollback, the measure of benefit and the guards. A test fails when a field is missing. asbdiag prints the summary ("Lever contracts").
- **Frame-thread boost (report only first).** During the wake lift, the UI thread and RenderThread of SystemUI and the launcher get a `uclamp.min` floor (`smart_frame_boost`, default 512, 0..1024, 0 = off), and during the app-switch and cold-start lift those of the app in front. It is set with `sched_setattr` (util clamp only, the policy and its parameters kept), read back, and the old value comes back at the end of the window, on a profile change, under a thermal cap and when the governor stops. A value someone else wrote is left to them. The kernel's support is probed once; without it the boost turns itself off. It first only counts the lifts it would boost, and acts after 7 days and 50 such lifts. Smart only. asbdiag: the "frame-thread boost" line; state `frame_boost_*`.
- **App-switch lift.** It already takes its length from this phone's cold-start medians (long or short lift); nothing new was needed.
- **No experiments when the day is unusual.** One gate stops the records, the lab and new experiments during a call or microphone use, navigation in front, the camera, screen recording, tethering, battery under 10 % off the charger, a thermal veto and the first 24 h after a firmware change (a place for "unusual day" is kept for a later stage). The lever keeps its decided value. A microphone stream that runs for more than 3 h without a break is taken for an always-on one and ignored. The Evolution night sampler is not gated yet: it is measuring code, and changing it would start a new measurement generation and set aside the pairs already collected. asbdiag: `no_experiment=<reason>` in the Experiments gate line.
- **Situations and recipes.** A situation is the kind of use (glance, light, feed or video, heavy, game, camera, call, navigation, audio with the screen off, sleep, standby by day) × the app in front when it is one of the 8 top apps × the conditions (charging, battery band, Wi-Fi or mobile, thermal band). A recipe holds the values Smart already controls for a situation: the lean, the wake lift's height and length, the GPU floor, the frame-thread boost, the screen-off ceilings and the memory bus. Each value records what confirmed it (lab, records, GPU test, jank diagnosis, a trusted predictor or the configuration), when, and on how much evidence. Smart looks a value up in the app's recipe, then the kind of use, then the general one (the twelve cells), then falls back to the profile's own value. When no recipe answers, Smart decides as before. Every value is still written by the lever's usual owner. asbdiag: "Recipes and situations"; `/dev/.asb/smart_recipes.txt`; state `rcp_*`.
- **Recipes from what was already learned.** At the first start the lab's wins (wake lift, app leans, memory bus) and the records' verdicts become recipes marked "migrated". `smart_lab.bin` and `smart_records.bin` are read and never rewritten, and every conclusion is recomputed from them at each start. Only what recipes add is stored in `smart_recipes.bin`: apps that left a lab slot, the jank diagnosis, GPU tests and report counts.
- **Eight apps with their own lean.** The lab keeps its three experiment slots. When an app's lean is decided, it becomes that app's recipe, and the slot moves on to the next of the 8 top apps without one. A decided app keeps its lean from the recipe, within the same bounds. After 21 days it comes back to a lab slot for a re-check, starting from that lean.
- **Jank by cause.** Each janky frame window (5 % or more of its frames) is put down to a cause. The causes are: the cores at their ceiling (cpu), the GPU busy, or a fifth of the frames with 8 ms or more of GPU work (render), memory stalls in PSI (memory), jank only right after a wake or a return (wake), a vendor thermal cap (thermal), an LSPosed-hooked app or jank that more headroom did not fix (app), or unclear. An app's verdict needs at least 3 janky windows and follows the last 60 or so. The smoothness check spends no headroom where the verdict is not cpu. The app-switch frame boost skips an app whose jank is its own. asbdiag: "Jank by cause", per app and in total.
- **GPU floor per app (report only first, `smart_gpu_floor`).** This applies only to a top app whose verdict is render. For the first 7 days and 20 render windows it only counts. After that, windows alternate between the profile's GPU floor and Performance's ceiling-state floor. The floor is kept only when it cuts the janky share by a quarter and by 1.5 points, without 15 % more power or 1.5 °C/h faster warming. It never applies under a thermal cap, the cooldown, a vendor GPU cap or below 20 % battery. It only raises `gpu_min`, never above the ceiling in force, and the writer applies it with the other caps. It is re-checked after 21 days. asbdiag: "GPU floor per app"; state `gpu_floor_*`.
- **Recipes for Battery and Balanced (report only first, `smart_recipe_transfer`).** Like the screen-off setting Balanced replays, Battery and Balanced take the confirmed glance and lift recipes: the lab's won lower wake lift, and the trusted glance predictor's shorter, lower lift. They take a value only where it is below their own, and never run an experiment. Acts after 7 days and 50 wakes it would change. asbdiag: "Recipe transfer"; state `recipe_transfer_*`.
- **Memory as one lever (stage 3, `smart_memory`, class memory: report, then ask).** For its first 14 days it only counts what it would do. After that it acts once the class "Cached processes by RAM" is on Autopilot on the page "What Smart changed" (`smart_memory=2` is the same yes by hand), `0` turns it off. Its guards (shared table, asbdiag "guards (G3)"): warm returns must not drop, jank right after a switch must not rise, memory stalls must not grow. A breach stops the lever for 14 days and the reason is kept. Nothing is ever killed.
- **Working set.** The apps you are likely to come back to: the trusted next-app prediction and the apps you return to most (decaying 10 % a day), 2 to 6 by RAM size, plus up to 6 apps you pin (`smart_ws_pins`, package names separated by `:`; the WebUI's Smart sheet has Pin/Unpin buttons). The set in force (your pins always, Smart's picks once it acts) is in `/data/adb/asb/smart_working_set`: background trimming and the restart guard leave those apps alone, and the stage-4 background restrictions will ask the governor before they touch one.
- **Compress instead of kill (KRILIKD kernel only).** Ten minutes into a quiet screen-off, at most every 30 minutes, the anonymous memory of up to 4 cold cached apps outside the working set (not in front for 30 minutes, 256 MiB per pass at most) is paged out to zram with `process_madvise(MADV_PAGEOUT)`. `pidfd_open` and `process_madvise` are probed first; on a stock kernel the lever is hidden. The same pass with 3 apps and 128 MiB runs when a game or the camera starts, at most every 15 minutes. Report only first: the summary shows how many apps and pages it would have paged out.
- **Memory policy by RAM size.** Swappiness (a nudge of at most 20 on a calm screen-on phone), the screen-on `watermark_scale_factor` and the MGLRU `min_ttl` become trials, one knob at a time: day-long blocks of the owner's value and the candidate for this RAM size, judged by warm returns and post-switch jank. The candidate is kept only with 5 points more warm returns and no more jank; otherwise "no difference" keeps the owner's value. Smart only chooses (`/dev/.asb/smart_mem_choice`): `smart_dynamic_tune.sh` applies swappiness and the watermark, `asb_kernel_controls.sh` applies `min_ttl` only while `kernel_mglru_min_ttl=stock`; both read back and restore. A knob whose node is missing is hidden.
- **Acceptance.** asbdiag compares the 4-hour warm-return share since the memory levers act with everything counted before (stage 0), and the post-switch jank the same way. It says "needs device data" until both sides have 20 returns (240 frames).
- **Two apps on screen.** When the top-app group holds two apps, one bounded `dumpsys activity activities` read on that switch (at most every 10 minutes, within the fork budget) tells split screen, a floating window or picture in picture apart. The situation layer gets a kind of its own, `multi_window`, with the more demanding app; an app's own recipe (measured alone) is not used then. A navigation app on screen next to another counts as navigation for the no-experiment gate; music with two apps on screen is shown. Device check pending: a picture-in-picture app that is not in the top-app group is not seen.
- **Background windows (`smart_background`, class background: report, then ask).** With a game, the camera or a sustained load in front, the background CPU tier would be held at 20 %. On the charger with the screen off while an app-compile (dexopt) job runs, the deep-idle clamp would open to 25 % so the job finishes there. Nothing is started, nothing is raised under a thermal cap, and the writer applies it with the other caps. Report only for 14 days, then The class "Background apps" on Autopilot lets it act (`smart_background=2` is the same yes by hand). A drop in warm returns stops it for 14 days.
- **Restart loops.** The apps that start themselves in the background most, from the Zygisk guard's own history (or its ledger), are listed in the screen-off pass (`asb_multitask.sh loops`). User apps outside the working set become candidates for the stage-4 restrictions (`/dev/.asb/smart_r5_candidates`); system apps are only shown. Nothing is restricted here.
- **How far Smart may go (stage 4).** Each new lever class has its own key: `smart_refresh`, `smart_bg_apps`, `smart_doze`, `smart_radio`, `smart_charge_wake`, `smart_quiet_night` (0 off, 1 report only, 2 ask, 3 autopilot). The shipped config sets every class to autopilot except Wi-Fi/radio, which stays report only (it cannot be set higher yet), and Full trust (`smart_trust=1`) is on by default: it skips the 14 report days for Ask and Autopilot classes and raises the daily limit to 10. Without Full trust, a class only reports for its first 14 days. The installer migration (config schema 6) turns a former default Ask into Autopilot and keeps a class the user set to Off or Report only. Setting a class back to report only or off withdraws its changes. "Ask" is an Accept/Decline list on the WebUI page **What Smart changed**; nothing nags and no timer runs for it. A user setting always wins: your own Doze level, Night Charge or a refresh rate you pick by hand removes Smart's change. The desk is `runtime/asb_smart_authority.sh`, run on the service's five-minute pass.
- **One change at a time, and a daily limit (`smart_daily_changes`, default 2).** At most one new automatic change per pass, none while the same class is still measuring a change from the last 24 h, and no more than the limit in 24 h, counted from the journal like Evolution's daily budget.
- **What Smart changed.** Every change, proposal, answer, verdict, rollback and undo goes into a hash-chained journal in the Evolution format (`/data/adb/asb/smart_auth/journal`, `… verify`). The WebUI page shows what, when, why and what was measured after; it has an Undo button per change and a "don't touch this app" switch. Both run the desk's own commands.
- **Refresh ceiling per app (R1, `smart_refresh`).** For an app used for reading, or for video with sound, the governor tries one LTPO mode below the panel maximum (never under 60 Hz). Windows alternate between the panel's peak and the lower ceiling and are compared by power and late frames. The lower ceiling is kept only when it is at least 3 % cheaper with no more late frames; otherwise the verdict is "no difference" and the ceiling goes. More late frames, a thermal cap or a refresh rate you change by hand ends the test at once. Smart only chooses (`/dev/.asb/smart_refresh_choice`); `asb_ltpo_touch.sh` applies the cap and restores the peak when the file goes, and a video hold by `asb_ltpo_video.sh` stays its own. This needs the touch refresh controller (`ltpo_force=1`) with a lower mode; without it asbdiag says R1 has no owner and nothing happens. A kept ceiling is re-checked after 21 days.
- **Background apps (R5, `smart_bg_apps`).** Candidates are the restart loops (`smart_r5_candidates`) and the apps that held wakelocks for 5 minutes or more in the eternal log's wakelock report. Only user apps qualify: never the working set, system apps, the Doze keep list, the notification list, messengers, mail, alarms, maps, wearables, keyboards or launchers. `asb_smart7.sh` applies the restriction and restores it. The budget starts at 4 apps. It grows by one after 7 days at full budget without a rollback, up to 8. When you open a restricted app, its restriction is lifted, the budget is halved and the app is left alone for 14 days. Notification delay has no local signal and is shown as not measured.
- **Doze by the learned night (R6, `smart_doze`).** Only while `doze_level=stock`. From 15 minutes after the learned sleep to 20 minutes before the learned wake, `asb_doze_apply.sh` applies the deep-idle constants of its aggressive level. AOD and the whitelist are not touched. The night ends 30 minutes before the next alarm. Nights are measured with the KRILIKD kernel energy counter where it exists, otherwise with the charge counter. A night counts only when it is unplugged and at least 3 hours long.
- **The next alarm, read rarely.** `dumpsys alarm` is read only when the screen goes off or the charger goes in, at most every 30 minutes and with a 5-second timeout.
- **Quiet night (A4, `smart_quiet_night`).** Smart's night Doze, plus the three worst background offenders, restricted at the start of the night and released at its end. Always-On Display is never switched off. The page shows what it cost per night, with AOD on and off.
- **Charge to the wake time (R9, `smart_charge_wake`).** It is offered only when you have not turned Night Charge on yourself and a charge-control interface exists. `asb_night_charge.sh` holds the charge and finishes by the learned wake, minus the lead it measured for 80 → 100 % (30 to 150 minutes). It finishes earlier for an earlier alarm. Status shows `source=smart`. If you unplug below 97 % in the night or within two hours of waking, the change is rolled back and held for 14 days.
- **Hours at full charge (A8).** The desk counts the time plugged in at 100 % per day, and the battery temperature on the charger in the night, before and with R9. The page and asbdiag show them per week.
- **Wi-Fi and radio (R8), report only.** On screen-off passes on Wi-Fi it counts where Wi-Fi power save or LTE would apply, and where a call or tethering would hold them back. Weak signal is not measured. Nothing is written, and the radio lab knob is not widened.
- **Goal instead of the battery bias (stage 5, U9, `smart_goal`).** One slider from −100 (responsiveness) through 0 (neutral) to +100 (autonomy) replaced `smart_battery_bias`. Its autonomy half is the old lean: +100 is the old 600. An old config that still has `smart_battery_bias` is read as the goal (600 → 100, 0 → 0); the installer converts it once (config schema 5). The responsiveness half sets an exchange rate for new lab verdicts only. A setting that opens apps faster, janks less, warms slower or keeps the cores off their ceiling may win even when it is not cheaper. It may cost at most 2 % more power at −100 (1 % neutral, 0 at +100, where only power counts as before). The guards, the second check on fresh pairs and the canary still apply, and no stored verdict is re-judged. Warm returns are priced too, but the lab has no per-arm measurement of them, so asbdiag says "needs device data".
- **Proof of benefit (U10, `smart_proof`, default 1).** About every 20th screen-on session (at most 4 a day) runs on the default recipes: the seeded values of a fresh install, with no learned lean, records, app recipe, lab test or GPU floor, and no experiment. Its measured power (the energy table's own figure) is paired with the learned sessions of the same kind of use within 6 hours. asbdiag and the Smart pages show "learned gives N % ± M a day", the 95 % interval of the share of screen-on energy. With fewer than 6 pairs it says "needs device data". When the interval holds zero it says "no difference from zero". Never on an unusual day, on the charger, in a no-experiment state or under a thermal limit; a limit that appears ends the holdout and the session is not counted.
- **Hints from other phones (U11).** `runtime/asb_evolution_fleet.tsv` only reorders the lab's trials: a knob that won here or in the fleet is tried first, one that won nowhere in five or more reports is tried last. A hint is never applied without the lab's own check here.
- **Habits by the half hour (U4).** Three habits are learned per half hour, weekdays and weekends apart: a heavy session or game, the commute (mobile data with the screen on away from home Wi-Fi; weak signal is not measured), and long days away from a charger. Each stays in shadow until it predicts well. Then: background work finishes before a heavy half hour and the memory room is made ahead (`asb_mem_heavy_ahead`); no experiment starts in a commute half hour (a no-experiment state of its own; a commute is a stretch of at most two hours on mobile data, six hours of them a day - mobile data all day is where the phone lives and holds nothing); a long day away starts saving earlier.
- **Unusual day (U12, `smart_unusual`, class unusual: report, then ask).** The day is unusual when a user app keeps a core 25 % busy for two hours, the screen-off drain is twice its norm (after 5 days of norm), or the phone stays hot at rest (40 °C, or 8 °C over its norm, for 20 minutes without cooling by 1 °C; ten minutes of rest 2 °C under that limit take the hot day back). On such a day no experiment and no proof holdout runs. With your yes Smart leans 0.3 further toward battery for that day only. The grant ends with the day, and a jank guard rolls it back. The class reports for its first 14 days.
- **Smooth battery budget and "last until" (A3, `smart_last_until`).** The 4 h / 2 h steps became one check every half hour against how long the charge must last. That is your time (`smart_last_until=HH:MM`, set on the "What Smart changed" page), else a trusted long day plus an hour, else the usual charge, else a 4 h reserve. Short of it, the lean grows by 0.1 (0.2 when short by a quarter), up to 0.6. With half as much again in hand it gives a step back. The emergency floor, the thermal layers and the night still decide over it.
- **Morning prep (A10, `smart_morning`, class morning: report, then ask).** On the charger with the screen off, 20 to 5 minutes before the learned wake (or an earlier alarm), after Smart's quiet night has ended: background work is let finish (T9). With your yes, `runtime/asb_morning_prefetch.sh` reads the launcher's and up to three trusted morning apps' package files into the file cache (192 MiB at most). No app is started. It runs once a day and never during the night window. The first launch of the day then does not meet the night's maintenance.
- **Sustainable point per game (stage 6, A6/R10, `smart_thermal_point`, class thermal: report for 14 days, then by itself).** For each game (one from the game table, or two minutes in the GAMING state) Smart learns how long you usually play and, per point, how often the thermal veto cut the session, the share of frame-rate drops in the first and the second half (a sample under 85 % of the session's own 90th percentile, from the panel's measured frame rate every 5 s), the mean frame rate and the peak temperature. A session the veto cut before the usual length asks for one step (8 %) under the profile's own CPU and GPU ceilings from the start; three cool sessions in a row step back up. The point only ever lowers the ceilings, never under a floor in force, never above the profile's own ceiling, and the thermal veto always wins. Once a game is granted the point moves inside 0..3 by itself and every move is journaled. It is kept in the game's own recipe. The verdict needs three sessions at the point and three at the profile's own ceiling: "fewer drops in the second half at the same average", "lower average" (the point steps back), "no difference" or "needs sessions". Guard: more drops in the second half or a hotter peak put the game back on the profile's ceiling for 14 days.
- **Heat and the thermal budget (A7).** The resting battery temperature (screen off for 10 minutes, not charging) tells the room the phone is in: cool, normal, warm (3 °C above its norm) or hot (5 °C above, or 38 °C). In a warm or hot room the soft pre-lean band starts 2 or 4 °C earlier (the veto line never moves), the learner does not blame the setting for a hot session, no game point relaxes, and 20 minutes of a hot room make the day unusual: no experiment counts that day. The thermal budget is how many minutes the current level can be held before the veto, from the veto sensor's rise over the last five minutes; during a game or heavy use it is set against the rest of the usual session ("short" when the budget ends first). asbdiag and the WebUI show both.
- **Night zram recompression (T6, `smart_zram_recomp`, class zram: report, then ask).** Only on the KRILIKD kernel, and only when zram has a secondary (denser) algorithm set up at boot and the recompress and idle nodes exist; on any other kernel the lever is hidden. With your yes, inside the learned night window, on the charger or with the screen off: all zram pages are marked idle 30 minutes after the learned sleep, and two hours later the ones still idle (the cold ones) are recompressed, at most 65536 pages, once a night, ending 45 minutes before the wake. `runtime/asb_zram_recomp.sh` records the KiB the pass saved. Guard: warm returns and jank after a switch.
- **Cached processes by RAM (T7, `smart_cached_procs`, class cached: report, then ask).** Android keeps 32 cached processes by default. Smart proposes 48 on 12 GB phones and 64 on 16 GB; at 8 GB and under nothing changes. `runtime/asb_cached_procs.sh` writes `device_config activity_manager max_cached_processes`, keeps the original value, reads the new one back and checks on every pass that it holds. If the system puts its own value back twice, the original returns, the lever is hidden and asbdiag says "does not hold", with the value the system put back and when. The record names the ROM build: on the same build the lever stays hidden, after an update to another build it is offered once more. Undo, a rollback, restore-all and uninstall put the original back.
- **Warm start by prediction (T10, `smart_warm_start`, class warm: report for 14 days, then by itself).** When the screen comes on or the charger is plugged in, the 2-3 apps the trusted next-app prediction names have their package files read into the file cache by the morning prefetch's own routine (`asb_morning_prefetch.sh apps`), 96 MiB at most, at most every 20 minutes, an app at most once an hour, never the app in front, never hot or on a low battery. No app is ever started. The effect is measured on the cold-start times already recorded: cold starts within 30 minutes after a prefetch against the same apps' other cold starts; five of each before a verdict. Guard: launch time.
- **Quiet night charging by Smart (B6, `smart_quiet_charge`, class quiet_charge_night: report for 14 days, then by itself).** Inside the learned night, from the learned sleep time to the charge-to-wake top-up (or the learned wake minus the charge lead minus 60 min), the desk writes `smart_auth/quiet_charge` (`start=HHMM`, `end=HHMM`) and `asb_charge_extra.sh` lowers `constant_charge_current` to half of its maximum (never below 1 A, never raised), only on the charger and only after the B6 live test passed. `night_quiet_charge=1` wins (its own hours). Without a writable B6 node or with a failed live test the class is unsupported and never granted. The journal records only what is measured: the window and the written limit against its readback; night battery temperature and hours at full are not claimed.


**Second check and rollback.** When a records trial finds a cheaper setting, the new best is measured once more against the setting it beat, under the same pairing rules. If the old one now comes out significantly cheaper (for example after a ROM update), it is put back, the win is withdrawn and the trials turn to the other side. Otherwise the new best is confirmed and the search goes on in the same direction. Every verdict keeps an interval: the mean of the pairs ± 2.5 standard errors. The counts live in a side file (`smart_records_v7.bin`), so an older records store loads unchanged.

**Priors from the phone itself.** A situation's first trial starts on the side its sibling has already won on this phone: night and day with the screen off, dim and bright of the same kind of use. Only the order of the trials changes. No per-SoC table ships: two OnePlus 15 (SM8850) in the captures disagree (screen-off night plateau ×1.0 on one, ×1.25 on the other).

**Balanced without exploring.** With `smart_records_balanced=1`, Balanced applies the screen-off setting Smart won on this phone and kept through its check, on quiet deep idle only. Nothing is measured or tried under Balanced. Only a setting below ×1 is used: Balanced's own ceilings (set by the profile script) are multiplied by it and given back when the phone wakes. ASB never raises Balanced's ceilings this way. The setting was measured under Smart's deep-idle ceilings and is applied to Balanced's as the same scale.

**Cost per app and per kind of use (`smart_energy=1`).** With the screen on and off the charger, battery current × voltage is credited to the app in front, the screen included. A screen-on stretch under 90 s is a glance; a longer one takes the kind of app it spent most of its time in: light, media and feeds, heavy work or a game. The current reading is corrected by this phone's own gauge ratio (the one asbdiag reports as "battery current gauge"); until that ratio is on record nothing is credited. The figures fade by 3 % a day. They are what an hour in an app costs on this phone, not what the app alone draws.

**The usual charge.** The governor learns when the charger usually goes in, by half hour, weekdays and weekends apart. Smart's battery budget asks whether the battery lasts until then, at a drain mixed from the screen-on rate for the share of time the screen is usually on and the screen-off rate for the rest:
- every half hour, short of the usual charge (or your "last until" time), the lean grows a step, even with more than 4 h left (stage 5, A3);
- with half as much again in hand, it gives a step back;
- the emergency level is never relaxed.

**Heat, two minutes ahead.** Smart's soft pre-lean is judged on the reading projected from the die's slope (the skin at a third of the rise, at most +6 °C). The veto still fires only on a measured reading. On Performance the SUSTAINED trip point moves down by the projected rise when the die heats at 1.5 °C/min or faster and is within 6 °C of it, by at most 4 °C. That is the same lead a known-hot app gets, and the two do not add up.

**Profiles by kind of use (`profile_class_auto=1`).**
- Performance holds the CPU ceilings at 80 % of the hardware maximum while a light app runs at ordinary load.
- Battery lifts them to at least 70 % while a game runs, where its own ceilings are lower, and gives its own back afterwards.

Heavy work, app launches, a fresh touch, the camera, the unlock lift, a thermal cap and the cooldown are untouched. The energy and smoothness effect of this has not been measured on a phone yet.

**LSPosed link.** Apps scoped by a module the LSPosed card rates costly (crashes or heavy background starts) are written to `/dev/.asb/lsp_heavy_apps`. Smart skips its smoothness test there: their stutter comes from the hook, which more CPU headroom does not remove.

**Memory bus, measured only.** On quiet screen-off deep idle the governor reads the DDR clock (Qualcomm `bus_dcvs`, or a DDR devfreq device) at most every 30 s and reports how often it sits at its lowest step. Nothing is written to the bus: its voters differ by SoC and kernel, and a wrong floor stalls the phone.

The ZYGISK page shows all of this under **What Smart learned**. asbdiag and the full-day report print the same figures.

### 🧪 11.18. Smart lab

The Smart records learn the screen-off CPU ceilings and the screen-on lean of six situations. The lab (`smart_lab=1`, Smart profile only) runs the same kind of side-by-side experiment for more settings, one at a time:

| Knob | What is compared | When it runs |
|---|---|---|
| `radio` | "5G Only When Needed" (LTE on light traffic) against 5G allowed | screen on, mobile data, `net_lte_light=1` |
| `wake_lift` | the unlock lift at `unlock_lift_pct` against 15 points less | glances (screen-on stretches of 90 s or less), with SystemUI's frame counts |
| `membus_on` | the CPU's memory-bus votes free, at 75 % or at 55 % of the bus maximum | screen on, applied only while calm: no touch for 10 s, no lift, no burst, nothing heavy, no camera |
| `membus_off` | the same votes free, at 50 % or at the lowest step | quiet deep idle |
| `app1`..`app3` | the situation's lean, 0.1 toward economy, 0.1 toward headroom | while one of the three apps that cost the most with the screen on is in front |

How a setting wins: blocks alternate the best setting so far and one challenger, and each challenger block is compared with the champion block next to it (within 4 hours - 12 for glances -, 2.5 C of battery temperature, 25 points of charge, the same brightness band, and for the radio a mobile traffic volume within a factor of two). The challenger takes over at 3 % cheaper or more with t >= 2.5, but only when it does not keep the cores at their ceiling more often (+8 points), make the counted frames jankier (+1 point) or warm the battery faster (+1.5 C an hour). A challenger 15 % dearer after three pairs is dropped; no verdict after 16 pairs (12 screen off) keeps the champion.

One screen-on experiment runs at a time, and none while the records are still trying a setting for the same situation. An app with its own slot is left out of the records' situations.

Dynamics: after a verdict the best setting keeps being measured in the blocks no experiment needs. When it costs 15 % more than when it won, four blocks running, the knob is tested again at once instead of waiting for the 21-day re-check.

Memory bus (`smart_lab_mem=1`): the voters are each directory under `/sys/devices/system/cpu/bus_dcvs/DDR` and `.../LLCC` with a writable `max_freq` (else a DDR devfreq device). The display, GPU, video and modem vote through their own interconnect paths, which are never touched. A cap is the lowest listed step at or above its share, written only under the voter's own value, read back, and given back when the cap ends and at shutdown. A voter whose value someone else changed, or that refused three writes, is left alone until the next boot.

Screen-off records blocks drop from 40 to 20 minutes once three pairs or more sit within 4 % and the drain is at least 75 mA - a drain the 1 mAh gauge can still resolve in 20 minutes; a quiet night keeps its 40-minute blocks. "Panel maximum on touch" (`ltpo_peak_force=1`, with Force LTPO) asks SurfaceFlinger for the panel's highest reported mode at the resolution in use while the screen is touched (165 Hz on panels that list it) and releases it when the touch watcher goes idle.

Files: `/data/adb/asb/smart_lab.bin` (store), `/dev/.asb/smart_lab.txt` (summary: `knob|...`, `mem|...`, `now|...`), `/dev/.asb/lab_radio` (`nr` while 5G is allowed by the lab). Results are shown under "What Smart learned" and in asbdiag.

### 🧹 11.19. Infirmary: Junk Cleanup

**Settings → Infirmary → Cleanup → Junk Cleanup** is a manual scan-and-confirm repair, not a background cleaner. The WebUI calls only `sh runtime/asb_junk_cleanup.sh status` and `... run`; it accepts no path, filename or arbitrary shell argument. Scanning reads file metadata (`stat -c '%s'`), not file contents. Ten result rows cover DropBox records in `/data/system/dropbox`, `tombstone_*` files in `/data/tombstones`, ANR traces, `/cache/environment`, the package installer cache in `/data/system/package_cache`, the fixed Gaia/Magisk log paths, backup journals older than 24 hours, Linux trash, `.trashed-*` screenshots and ColorOS `*crash@*.txt[.gz]` records. ASB temporary reports are not a cleanup category: all seven former report names and the entire `/data/local/tmp` mapping are outside both scan and delete scope.

Fixed roots are not accepted from the browser. `find` does not follow symlinks and uses `-xdev`; no parent-directory or broad-glob rule can reach the protected ASB reports. Ordinary screenshots, recent tasks, unknown temporary files, OOST flags, controller settings, module state and working files are preserved. Trashed screenshots are permanently deleted only after a second tap within five seconds. A run lock rejects concurrent deletion; unreadable, busy, lock, empty, cleaned and partial outcomes remain distinct. No service, boot task or polling worker is added.

Cleanup can recover the displayed number of bytes and remove diagnostic clutter. It is **not** evidence of a universal anti-lag repair: no FPS, responsiveness, battery or performance improvement is claimed without a comparable on-device A/B measurement. Host fixtures and browser tests do not establish physical ColorOS WebView behaviour.

**Battery Fix (buildfix12; complete ART flow restored in buildfix21).** At 100% on charge the action starts a bounded package worker and arms a separate one-shot reboot statistics reset. Compilation is package-scoped through `cmd package compile -m speed-profile -f PKG`, with `pm compile` as the compatibility fallback; Android `cmd package bg-dexopt-job` is used for recovery/finishing. The UI exposes progress and Stop and distinguishes done, partial, refused, scheduled, stopped and interrupted states. Binder refusal streaks terminate instead of producing a false success. Direct `dex2oat`, ART/Dalvik wipe and an aggregate all-package compile command are not used. On the next boot after the explicit pending flag, post-fs-data removes only the existing `batterystats.bin`, `batterystats-checkin.bin` and `batterystats-daily.xml` records and reports removed/absent/failed evidence. Status publishes live level/charging and compile evidence, and Cancel is idempotent. Recompilation and resetting statistics do not add capacity or prove improved battery life.

**Activities & Services (buildfix28).** The Infirmary Battery card reads the same exact-component ledger as Infinite Log, so either entry point can review and restore the other's saved changes. Manual addition accepts only a full `package.name/full.ClassName` and an Activity/Service kind. The shell owner must independently prove Package Manager declaration and the original state; disable requires a second tap within five seconds and exact read-back. Restore returns the recorded default/enabled state rather than blindly enabling every component. Declared-only rows in the ordinary report flow remain non-writable, and unproven manual names are rejected. Presence in this list is not proof of battery cost; no package-wide freezing, Worker aliases, automatic screen-off component restrictions or polling worker are added.

### 🔏 11.20. Infirmary: SOTER Repair

**Settings → Infirmary → Battery → SOTER Repair** (immediately below Battery Fix, before the unrelated package repairs) is a manual reset of the SOTER key server (`com.tencent.soter.soterserver`), the system service behind fingerprint payments in some payment apps. The WebUI calls only `sh runtime/asb_soter_fix.sh status` and `... run`; no package name, service name or other argument comes from the browser. Status reads `/data/system/packages.list` (falling back to `pm path`) and the states of the ROM's own `init.svc.*soter*` services; it changes nothing.

The first tap starts the run, which takes an atomic lock (`/data/adb/asb/soter_fix/run.lock`, removed by post-fs-data after a reboot). One pass is: force-stop the server, stop only the declared SOTER services and wait for stopped, run `pm clear com.tencent.soter.soterserver`, start them again and wait for running. The service must then stay running for four consecutive samples 0.5 seconds apart; a transient running state followed by a crash returns `service_down`, not a false `done`. done, done without a declared service, service down, clear refused, not installed, busy and lock error stay separate outcomes; the last outcome and its time are kept in `/data/adb/asb/soter_fix/last`. A separate opt-in switch permits the same repair after every boot. Fingerprint payment has to be switched on again in the payment apps after a reset. No persistent polling worker is added.

The repair clears locally generated SOTER keys so the server can create fresh ones. It does **not** hide root, Zygisk or an unlocked bootloader. `done` means only that the clear/service workflow completed; a successful `pm clear` or running service is not physical key attestation. The card says *works* only after the key check below has passed; without an answer it directs the user to **CommercialEngineerMode → Others → Key Status → SOTER key**. The service name and the payment-app behaviour after a reset are ROM-specific; host fixtures do not establish them on a phone. The button on the card goes through the whole sequence by itself (`guide`): it opens Key Status (`com.oplus.engineermode/.security.RPMBStatusActivity`), waits 2 seconds, leaves CommercialEngineerMode, runs the repair and opens Key Status again. If that screen does not open, the AfterSale menu is shown; without CommercialEngineerMode only the repair runs. The automatic repair after a reboot opens no screens.

**Key check without a window.** `asb_soter_fix.sh key` asks the phone the question the Key Status page asks. `asb.Soter` (`src/btcodec/asb/Soter.java`, started through `app_process`) loads `com.oplus.engineermode.security.SecurityInterface` from the CommercialEngineerMode installed on the phone and calls `isSoterKeySupport()` and `verifyAttkKeyPair()`; both only read. `true` or `0` is a pass, another boolean or number is a fail, anything else is *unknown*. The answer is kept per boot in `/data/adb/asb/soter_fix/key`. A fail counts only on a phone where the check has passed at least once (`key_seen`), so an answer that means something else on some ROM cannot start repairs. A repair stops as soon as the check passes, makes up to three passes while it fails, and two passes where there is no answer.

**Automatic repair.** `asb_soter_fix.sh boot` waits for `boot_completed` and the first unlock (`sys.user.0.ce_available=true` or, once a minute, `RUNNING_UNLOCKED`), then 20 s, and checks the key. A working key is left alone, so fingerprint payment stays enrolled. A fail is asked again after 20 s; if it stands, the repair runs until the check passes, at most three rounds. A passing key is looked at again after 2 minutes and after 10 more, because keys made in the first minutes after a reboot once turned out unusable. No screen is opened. A notification comes only after a repair, or when the key still fails. The boot run also repairs when the SOTER server holds no files. The switch is shown only where the check gives an answer. Every phase is appended to `/data/adb/asb/soter_fix/log` (120 lines), the per-boot record is keyed by `boot_id`, and asbdiag section 8c prints both. The meaning of the answer is confirmed on host stand-ins only until a phone's log shows it next to Key Status.

### 🗝️ 11.21. Infirmary: Launch fix

**Settings → Infirmary → Launch fix** is for an app that closes at once or shows a refusal because of the attestation certificate a keystore module hands it. `runtime/asb_keystore_fix.sh` supports the enabled module in this order: TEESimulator (`/data/adb/teesim/config.json`), Tricky Store with `config.ini`, Tricky Store and its forks with `target.txt` (Tricky Store OSS, TEESimulator-RS, AlwaysStrong), OhMyKeymint (`injector.toml`, only on or off).

| Mode | `target.txt` / `config.ini` | TEESimulator | OhMyKeymint |
|---|---|---|---|
| own certificate, edited (`edit`) | `package?` | profile `asb_edit`, `patch` | — |
| new certificate (`gen`) | `package!` | profile `asb_gen`, `generation` | in `scoop` |
| without the module (`off`) | not in the list | in no profile (impossible with `autoIncludeNewApps`) | not in `scoop` |

A search sets each mode except the current one, stops and opens the app, and watches it for 10 seconds. A main process that dies twice in a row, or a logged crash, counts as a refusal and the next mode follows. Everything else is asked in the card: a running app that shows a refusal screen looks the same to a script. If nothing helps, the original setting is back. The kept choice is checked at boot, every half hour and when the card opens, because some modules rebuild their list; a replaced module gets the same choice in its own format. **Remove** and uninstalling ASB restore the setting the app had before.

With `edit` and `gen`, Tricky Store OSS, TEESimulator-RS and AlwaysStrong also get `[package]` / `all=device_default` in `security_patch.txt`, so the certificate carries the phone's own patch dates. ASB adds it only while `ro.build.version.security_patch` equals the value in `/system/build.prop`, never over the owner's own section, and not for the original Tricky Store, which does not know per-app sections.

The keybox is never opened. Limits: the fix does not hide root and does not repair a revoked keybox; the app may ask to sign in again, because keys made in one mode are not always usable in another. The formats are covered by host fixtures; on a phone the `?` setting with the phone's own dates is confirmed for one banking app with Tricky Store OSS on Android 17, the other modules are not confirmed yet.

### 📲 11.22. Network: Wi-Fi for chosen apps

**Settings → Network → Wi-Fi.** Experimental; Android 15–17 and ASB Zygisk. Some apps download only over Wi-Fi. In the apps you choose, while the phone is on mobile data with internet, the network answers of Android read as a connected, validated, unmetered Wi-Fi: `ConnectivityManager`, `WifiManager` and the network conditions of the app's own scheduled jobs. Requests for a Wi-Fi network are answered with the mobile one. On a real Wi-Fi or Ethernet the answers are not changed; only waiting for an unmetered network may then also end on a metered hotspot.

The list is `/data/adb/asb/wifi_view/selection.policy`; `runtime/asb_wifi_view.sh` publishes it as `zygisk/wifi_view.policy`. When a chosen app starts, the Zygisk library loads `zygisk/wifi_view.dex` into it and unloads itself: no native hook stays. If a framework member the helper needs is missing, the app is left untouched.

Limits: the traffic goes over the SIM and counts there; access to a home network and Wi-Fi scanning still need a real Wi-Fi; downloads handed to the system Download Manager follow its own rule; a helper app or plugin that does the download has to be chosen too.

## 🔐 12. Device information, privacy and evidence quality

### 🕵️ 12.1. Read-only, on-demand collection

Device discovery reads public runtime interfaces needed to describe capabilities and compatibility. It does not require a persistent inventory worker and must not modify the device while collecting facts.

Read-only collection can still produce an incomplete answer. SELinux, kernel configuration, mount namespaces, missing nodes and firmware abstractions can hide information from the current process.

### 🚫 12.2. Data excluded from reports

ASB diagnostics do not need and must not read:

- device serial numbers;
- IMEI or equivalent subscriber/device identifiers;
- account names or account contents;
- network identifiers such as MAC addresses or similar unique link identifiers.

Before sharing a report, the user should still review it. Environment details, installed package names or personally meaningful filenames can be sensitive in a particular support context even when they are not universal hardware identifiers.

### 🏷️ 12.3. Evidence labels

Use precise wording when extending diagnostics:

| Situation | Appropriate result |
|:---|:---|
| Interface absent after defined discovery | `not exposed` or `not runtime-discoverable`, with context. |
| Evidence contradictory or too old | `unknown` / low confidence, not a preferred guess. |
| Kernel config suggests a feature | Configuration evidence only; not proof of active runtime behaviour. |
| Standard BPF/FUSE interface exists | Does not prove a specialised feature such as FUSE-BPF. |
| A write request returned success | Request accepted; still verify effective state where possible. |
| No stock baseline readable | Unknown baseline; do not invent a “stock” value from another device. |

Kernel-origin classification is also indicative, not provenance proof. A stock-like configuration cannot establish who built the kernel.

### 🛰️ 12.4. Zygisk Process Observer and bounded lifecycle refresh

The observer is a native Zygisk module plus a root companion, not a Zygisk-detection label and not another governor. Its shipped defaults are:

```sh
zygisk_enabled=0
zygisk_mode=observer
zygisk_hints=0
```

The allowlist is empty. Enabling the setting without adding packages therefore selects no application processes. Only newly started, explicitly allowlisted ordinary apps are eligible; configuration changes do not kill or restart existing apps. Native validation rejects malformed names, process-suffix entries such as `:remote`, duplicates and more than 64 packages. `system_server`, SystemUI, package/permission/settings/phone components, root and LSPosed managers, and protected Qualcomm/vendor/safety-center families are excluded independently of the shell helper.

The implemented event path is deliberately narrow:

```text
preAppSpecialize: uid/app-zygote filter + generated zygisk/policy (allowlist/exclusion checks)
  → owner exclusion returns before companion connection
  → companion connection, one nonblocking SPAWN frame, socket close, DLCLOSE_MODULE_LIBRARY
  → peer credential + /proc/<pid>/stat start_ticks validation
  → bounded aggregate state + a process fd (pidfd) watched by the companion
pidfd readable (or legacy peer socket disconnect) → process exit (counted once)
```

There are no JNI or PLT hooks. The app-side library retains no package or socket field, calls no `exemptFd()` and asks the loader to unload after its one-shot frame. The optional `SPAWN` send uses `MSG_DONTWAIT`: a full companion queue drops that small diagnostic frame instead of blocking `preAppSpecialize()`; a partial send is closed and rejected as a truncated stream. Losing one frame is preferable to delaying application startup. The start is recorded from the SPAWN frame and the exit from a process fd held by the companion. Legacy `PROCESS_START` is accepted only for rolling-update compatibility. One companion thread waits in `poll()` without a timeout on at most 64 process fds plus an eventfd; on a kernel without `pidfd_open` (before 5.3) the start is counted as `observe_untracked` and the legacy socket path remains the only exit signal. The fixed-size versioned frame has no policy opcode. Shared aggregation is mutex-protected; live state is capped at 64 processes, package history at 64 events per minute with a 60-second TTL, duplicate starts are suppressed, and same-package starts are rate-limited. Invalid, duplicate, rate-limited and capacity drops are counted separately. State publication uses a temporary file and atomic rename; arm64 and arm32 companions have separate state files. No per-app daemon, timer or polling loop exists.

With `zygisk_hints=1`, an accepted start/exit may additionally open a short datagram round trip to `/dev/.asb/ctl.sock`. Its only opcode is `zygisk-refresh`, with a 100 ms receive timeout and no package, PID, profile or tuning payload. A per-companion budget enforces 2-second spacing and 8 requests per rolling minute. The governor independently checks both opt-in keys, safe mode and screen-on state, then invalidates the foreground cache and schedules fresh metrics. It does not force a write, clear reassert dwell, select a profile or override thermal/vendor ownership. Screen-off requests are vetoed without a metrics probe; missing/old governors time out fail-open.

Lifecycle coverage is **process start and process exit only** (exit through the process fd or the app socket closing; `exits_pidfd` and `exits_peer` count which one saw it first). `is_top_app` is not persistent foreground tracking. Foreground/background, media, camera, audio and navigation events are `not exposed` in this stage. The safe-disable file is `/data/adb/asb/zygisk_observer/disable`; it is checked before companion connection. Failure to connect or publish state leaves application execution and governor policy unaffected.

Management is available in Device diagnostics or through the source-shipped helper:

```bash
su -c 'sh /data/adb/modules/AutoSystemBoost/runtime/asb_zygisk.sh list'
su -c 'sh /data/adb/modules/AutoSystemBoost/runtime/asb_zygisk.sh set-packages com.example.app org.example.game'
su -c 'sh /data/adb/modules/AutoSystemBoost/runtime/asb_zygisk.sh enable'
su -c 'sh /data/adb/modules/AutoSystemBoost/runtime/asb_zygisk.sh disable'
su -c 'sh /data/adb/modules/AutoSystemBoost/runtime/asb_zygisk.sh safe-mode on'
su -c 'sh /data/adb/modules/AutoSystemBoost/runtime/asb_zygisk.sh safe-mode off'
su -c 'sh /data/adb/modules/AutoSystemBoost/runtime/asb_zygisk.sh status'
```

`set-packages` with no names clears the list. Rejected updates preserve the previous list. Safe mode also sets `zygisk_enabled=0`; clearing safe mode does not re-enable observation automatically. The helper never manages applications, Zygisk, LSPosed or other modules.

Observer diagnostics keep configuration, installed ABI, runtime event state and actual validated live PIDs separate. `memory_kb` is the sum of current application VmRSS for those PIDs, **not pure observer overhead**. `ipc_cpu_ms` and `ipc_wakeups` describe companion receive/validation/state-write/hint-round-trip handling, not whole-app CPU. Event state older than five minutes with no validated live process is `stale_over_5_minutes`. Crash and ANR counts are `unknown` because attribution evidence is `not exposed`. `policy_hints` counts attempted refresh round trips; `hints_accepted` counts the governor's `ok`, while vetoed, unavailable and locally throttled requests have separate counters. Acceptance means only that fresh evidence will be evaluated, never that a cap changed or energy was saved.

#### 12.4.1. Dormant policy, cold-start lift and process-start ledger

App processes no longer read `governor.conf`, the allowlist or anything under `/data/adb/asb`. `runtime/asb_zygisk.sh sync` (run by every helper command, by every WebUI Zygisk switch and in post-fs-data before zygote starts) writes one small file, `zygisk/policy`, inside the module directory:

```text
v=2  gen=<epoch>  observer=0|1  hints=0|1  launch=0|1  ledger=0|1
pkg=<allowlisted package>…  xpkg=<owner-excluded package>…
```

There are at most 64 `pkg=` and 64 `xpkg=` rows. Exclusion wins over the allowlist and covers observation, ledger and launch assistance on both app and companion sides. Malformed, protected or duplicate package rows reject the whole policy. An older native library rejects the unknown `xpkg=` key and becomes dormant rather than partially applying a new policy. `excluded_spawns` counts companion-side rejected new/legacy frames and is summed across ABI diagnostics; it is not a root-hiding or application-attestation result.

The file is **absent** whenever the master switch is off, safe mode is on or nothing is selected. The hot path is then: reject isolated, SDK-sandbox, system and app-zygote processes by uid before any syscall; one `open()` of the policy (ENOENT = dormant → `DLCLOSE`). If zygote may not traverse `/data/adb` (EACCES at `onLoad`), the loader's `getModuleDir()` fd is used instead of repeating a denied open. A malformed policy observes nothing. On the build host the dormant check measured ≈0.8 µs per fork against ≈70 µs for the previous parse of the 40 KB `governor.conf` (x86-64, not a phone figure). Policy and launch classes form one native input contract: synchronization snapshots both, and if classes generation fails after policy replacement it restores both previous files byte-for-byte and returns failure instead of leaving a partial pair.

The companion keeps its state in `/dev/.asb/zygisk/state.<abi>.tsv` (tmpfs, this boot only) and no longer `fsync`s to flash on every event. Governor round trips run outside the state lock.

`zygisk_launch=1` (opt-in): when zygote starts a new process flagged `is_top_app` for an ordinary app, one frame names the package to the companion for its local launch-class lookup; only the fixed opcode `zygisk-launch` (or a documented class opcode) reaches the governor, never the package (≥1 s apart, ≤20/min). The governor checks `zygisk_enabled`, `zygisk_launch`, safe mode and the screen, then feeds the existing unlock lift: a running lift is carried `unlock_lift_s` past the start; with none running a new one is armed even inside the 5 s anti-chatter gap. Profile, thermal and warm-die gates are unchanged. State keys: `zygisk_launch_accepted`, `zygisk_launch_vetoed`, `unlock_cold_lifts`, `unlock_cold_extends`.

`zygisk_ledger=1` (opt-in): every ordinary app process start sends its base package; the companion counts starts per package with the screen off/on (from the governor's published `screen=`), bounded to 128 packages. Device diagnostics shows the top screen-off starters (`ledger_top_screen_off`). Nothing is restricted automatically.

Repeatable A/B for the cold-start lift (same profile, same app, phone cool, 10 runs each):

```bash
su -c 'am force-stop com.example.app; sleep 2; am start -W -n "$(cmd package resolve-activity --brief com.example.app | tail -n 1)"' | grep TotalTime
```

Device check that app processes can read the policy: after enabling a feature and opening one app, Device diagnostics should show `policy_seen_generation` equal to `policy_generation`. If it stays 0, look for denials with `su -c 'logcat -d | grep -i "avc.*zygote"'`.

#### 12.4.2. Restart loops and LSPosed hook evidence

**Restart loops.** With `zygisk_ledger=1` the companion also keeps, per package, the screen-off start times of the last 5 minutes in a fixed 32-slot ring (256 bytes per package, at most 128 packages; no growing container). The `L` state row gains a sixth column, `burst_off`: the most screen-off starts seen inside any 5-minute window this boot. Device diagnostics shows packages with ≥6 as `ledger_restart_loops` (`pkg 9/5min`), and the Device page raises an insight. A user rarely opens an app with the screen off, so a high value points to a crash-restart loop, a sync storm or a wake chain — the case a whole-boot total hides. Nothing is restricted automatically.

**Companion overhead.** The companion rewrites its tmpfs state on every accepted frame. It used to re-read `/proc/<pid>/status` of every observed process for each rewrite, so a burst of process starts multiplied those reads; RSS is now cached per PID and process start time for 30 s (`rss_reads` in the companion state file counts the real reads). The Device page reads live RSS itself and uses the companion's value only as a fallback.

**LSPosed hooks: problems and battery evidence.** LSPosed does not count individual hook calls or their energy, and ASB adds no hook of its own to measure them (that would mean hooking ART inside every app — exactly the cost being looked for). The new read-only card joins evidence per hooked app instead:

| Key | Source |
|---|---|
| `modules`, `hooked_apps`, `system_scope`, `multi_hooked` | `asb --lspd modules` — read-only SQLite query of LSPosed's own `modules` + `scope` tables (disabled modules and malformed names skipped; `system`/`android`/`com.android.systemui` scope is listed apart because those hooks run in always-on processes) |
| `log_window_min`, `log_rate_kb_h`, `log_top`, `error_modules` | last 1 MB of the newest `modules_*.log` and `verbose_*.log`: bytes and E/F lines per app uid, rate per hour over each file's own time span, module packages seen in error stack frames |
| `crash_hooked` | `dumpsys dropbox` (`data_app_crash`, `system_app_crash`, `data_app_anr`, 4 s timeout each, last 600 KB): only entries whose stack passes through `LSPHooker_`/XposedBridge/LSPlant frames, with the module package named in the frames |
| `cpu_hooked_top` | `ps -A -o UID,TIME,NAME`: cumulative CPU time of hooked apps since their process start |
| `churn_hooked_top` | the Zygisk ledger (screen-off/on starts and bursts) of hooked apps |

`findings` counts what crosses a threshold: a hooked app with a hook-stacked crash/ANR, a module in ≥20 error stacks, an app writing ≥512 KB/h to LSPosed's logs, a hooked app with a ≥6/5 min screen-off burst. `findings_detail` names them (`crash:pkg errors:module log_spam:pkg loop:pkg`). asbdiag prints the same block with a verdict. A finding is a correlation: confirm it by disabling one module for that one app and comparing. The collector runs only when the Device page or asbdiag is opened; it writes nothing to LSPosed's directory or database.

### 📊 12.5. System-pressure scale

Device schema 5 added an on-demand pressure heuristic. Schema 6 separately reports ADIOS config/symbol/queue exposure and actual `[adios]` selection, plus static, validated managed and conditional safe-media ASB properties with configured/live/readback values. Missing ADIOS evidence remains unknown, and no property mismatch is rewritten by this read-only page. It reads procfs/sysfs only when the Device collector or the informational `asbdiag` section is requested; there is no background pressure sampler. Every available component is shown with its measured source value and actual weight:

| Component | Base weight | Component calculation |
|:---|:---:|:---|
| Load | 35 | `load_per_core = loadavg_1m / online_cpu_count`; `load_component = clamp(load_per_core × 50, 0, 100)` |
| Memory | 30 | `memory_used_pct = clamp((MemTotal − MemAvailable) × 100 / MemTotal, 0, 100)`; `memory_component = clamp((memory_used_pct − 40) × 2, 0, 100)` |
| CPU | 25 | Two `/proc/stat` reads around a 0.20-second sample; `busy = (Δtotal − Δ(idle+iowait)) × 100 / Δtotal` |
| GPU | 10 | A valid 0–100 percentage or numerator/denominator from a supported readable `gpu_busy` interface. Where the current clock and the frequency table are readable (kgsl devfreq or `/sys/kernel/gpu`), the component is `gpu_work_pct = busy × min(clock, top) / top`: 60 % busy at the lowest clock is light work |

When the kernel exposes pressure stall information (`/proc/pressure/cpu` and `/proc/pressure/memory` with a readable `some avg10`), Load and Memory get weight zero and these components are used instead (`basis = pressure stall information (PSI)`):

| Component | Base weight | Component calculation |
|:---|:---:|:---|
| CPU wait | 30 | `clamp(psi_cpu_some_avg10 × 2, 0, 100)` |
| Memory stall | 25 | `clamp(psi_memory_some_avg10 × 5, 0, 100)` |
| Storage stall | 10 | `clamp(psi_io_some_avg10 × 4, 0, 100)`, when `/proc/pressure/io` is readable |

Load average counts tasks asleep on storage and Android keeps apps cached in memory on purpose, so both read *moderate* on a phone doing nothing; PSI is the time tasks actually waited. Without PSI, or with a partial one, the formula above is unchanged (`basis = loadavg and memory share`) and the Load sheet says so.

For available components only:

```text
score = Σ(component_i × base_weight_i) / Σ(base_weight_i)
coverage_pct = Σ(base_weight_i)
```

A missing or invalid component is `not exposed`, receives weight zero and is not replaced with an estimate. Coverage below 40 produces `score=unknown` and `band=unknown`; no marker is drawn for an unknown score. Valid bands are **0–24 light**, **25–49 moderate**, **50–74 high** and **75–100 very high**.

`loadavg` includes running/runnable and uninterruptible wait and is not CPU usage. Swap/zRAM occupancy is a supporting signal only: it is not scored and does not prove a problem by itself. Confidence is explicitly a **single on-demand snapshot** with no trend, baseline or A/B inference. The scale is not a device-health score and not an estimated battery or performance saving.

Host regressions exercise native aggregation and malformed/spoofed frames, exclusions, bounds, rate limits, safe mode, formula/coverage, stale state, PID reuse and WebUI command validation. They do not establish real Zygisk injection compatibility on OnePlus/ColorOS or another physical device; that requires an on-device test with the exact root/Zygisk implementation.

## 🩺 13. Diagnostics and command-line workflow

### ⌨️ 13.1. Everyday commands

```bash
su -c 'asb status'
su -c 'asb reload'
su -c 'asbdiag'
```

| Command | Use |
|:---|:---|
| `asb status` | Quick live status and native state information. |
| `asb reload` | Request a controlled configuration/policy reload; it is not a substitute for a required reboot. |
| `asbdiag` | Detailed support report covering configuration, effective values, capabilities, governor, thermal, audio, camera, network and apply evidence. |

The module card in the root manager shows the profile and the Zygisk state: `[Smart Mode 🤖 active ✅]   [Zygisk 🧩 connected ✅]`. The Zygisk part is `off ⏸️`, `not installed ⛔`, `safe mode 🛟`, `connected ✅` (the companion wrote its state file this boot), `idle 💤` (nothing selected) or `waiting ⏳`. `runtime/asb_module_desc.sh` writes the whole line from `current_profile`; the profile writer uses the same words. After boot it re-checks every 10 seconds while the state is still `waiting` (at most 10 minutes), then 5, 20 and 50 minutes later; the WebUI refreshes it once per session and after a Zygisk change. The install-time line has only the profile part. A root manager may keep showing the old text until its module list is reloaded.

**Device → Root and modules → Kernel companion modules** (and asbdiag) lists the userspace modules that belong to kernel features: NoMount (metamodule) with its kernel driver version and the VPN Hide built-in module with its `/proc/vpnhide_ctl` interface, each with version and versionCode, enabled/disabled/removal state and an update waiting for the next reboot.

The module card's **Action** screen is often the fastest first check. The WebUI support controls can generate diagnostics without manually typing shell commands. Direct and asynchronous exports both save one `asbdiag_*.txt` report in `/sdcard/ASB/logs`, beside Infinite Log; there is no fallback copy in Download or the storage root. If the destination cannot be created or used, the helper returns `error=diag_outdir_failed` and does not claim `status=saved`.

**Page Save destinations (buildfix14).** Zygisk, Infinite Log report and Device Diagnostics save respectively as `asb_zygisk_YYYYMMDD_HHMMSS.txt`, `asb_report_YYYYMMDD_HHMMSS.txt` and `asb_device_YYYYMMDD_HHMMSS.txt` in `/sdcard/ASB/logs`; the Infinite Log report can also be saved as one `asb_report_YYYYMMDD_HHMMSS.html` file (kind `report_html`). The browser supplies only the known page kind, timestamp and bounded base64 chunks to `runtime/asb_page_export.sh`; it no longer supplies an arbitrary filesystem path. The helper decodes to a temporary file in the same fixed directory and atomically publishes the final report, with explicit abort/decode cleanup and no fallback directory or worker. A direct terminal `asbdiag` also writes its non-timestamped `asb_diag_report.txt` in `ASB/logs`; WebUI collection suppresses that side copy because the timestamped wrapper output is the single report. Repeating collection after a terminal `saved` state is supported, while a real nonzero collector exit remains `status=failed`.

For lift and writer analysis, `unlock_touch_lifts`/`unlock_touch_defers` distinguish accepted and deferred ordinary-touch requests. Routine touches can arm at most one new lift per 20 seconds after expiry, while app switches and lock presses retain their independent five-second path and wakes, first touch, cold starts, Battery touch hold and safety gates are unchanged. `governor_write_attempts` counts requests, `governor_writes` counts actual `sysfs_write_int()` calls, and `governor_already_set`, `governor_precheck_reads` and `governor_readbacks` expose no-op confirmations and read I/O separately. These are activity counters, not a measurement of battery drain or proof of an energy saving.

### 🔧 13.2. Useful source-side inspection tools

The source archive contains focused tools for discovery, effective policy, device verification, state audit, report generation and capture comparison. Their exact arguments can evolve, so inspect the tool header or `--help` where implemented rather than assuming a stable scripting API.

Important files in a typical review include:

| Path | Purpose |
|:---|:---|
| `tools/asb_diag.sh` | Source of the installed `asbdiag`; the two delivered copies must match. |
| `tools/asb_discover.sh` | Read-only device capability and topology discovery. |
| `tools/asb_synthesize_bounds.sh` | Generates validated device-specific profile bounds. |
| `tools/asb_effective_policy.sh` | Helps compare requested and effective policy. |
| `tools/asb_audit_state.sh` | Audits runtime state and ownership evidence. |
| `tools/asb_verify_device.sh` | Device-side verification workflow. |
| `tools/asb_field_report.sh` / `tools/asb_field_report.py` | Field-report orchestration and analysis. |
| `tools/asb_capture_compare.py` | Comparable-capture analysis rather than single-log intuition. |

### 🧯 13.3. Reading a failure

A practical order is:

1. **Reproduce** the issue and note the exact scenario.
2. **Check profile state** and whether a profile switch is still running.
3. **Compare requested and effective** values.
4. **Check ownership** for vendor clamps, leases and another applier.
5. **Check capability evidence** without converting missing evidence into unsupported hardware.
6. **Check pending reboot** for mount-, mixer- or boot-integrated changes.
7. **Inspect logs at appropriate verbosity**, then restore ordinary log detail after testing.
8. **Return to Stock or defaults selectively** to isolate the responsible subsystem.

Do not publish secrets, credentials, private configuration files or personal identifiers with a support report.

## 🧪 14. Extended captures and defensible A/B testing

### 🧾 14.1. Facts, hypotheses, recommendations

Extended reports separate three layers:

- **Facts:** sampled values, counters, transitions and observed events.
- **Hypotheses:** plausible explanations consistent with those facts.
- **Recommendations:** a next experiment or mitigation, not a guaranteed result.

An application appearing near a drain event is not sufficient to prove causation. A wakelock can be legitimate work; a process restart can be the result of another constraint; a network radio can be responding to poor signal rather than an app defect. CPU temperature and average brightness are contextual measurements: alone they identify neither a responsible app nor the panel's share of drain. Likewise, multicast held time is not an energy measurement; with Wi-Fi currently off it establishes neither present radio cost nor past cost.

The cap digest treats `ok`, `ok (shell-applied)` and `ok_asb_*` as successful readbacks, known vendor/shell overrides as external overrides, and unfamiliar future verdicts as residual `other`. The asbdiag settings verdict preserves `REFUSED=n` even when live `FAIL=0`; zero, missing or malformed thermal learning is **not learned**, not an active zero threshold. In the WebUI a fixed status-bar scrim prevents scrolled page text from showing through system icons, and the ART list explicitly combines waiting, compiled and unknown app states instead of presenting every row as a compilation candidate.

### ⚖️ 14.2. Comparable capture design

For a meaningful A/B comparison:

| Dimension | Required control |
|:---|:---|
| **Device state** | Same phone, firmware, kernel and root environment. |
| **Configuration** | Change one policy or a clearly defined group; record all other relevant settings. |
| **Workload** | Same app, activity, duration and user sequence as closely as practical. |
| **Network** | Same route, comparable signal, server and VPN state. |
| **Audio** | Same output, codec/offload state, DSP route and volume. |
| **Thermal** | Comparable starting temperature and ambient conditions; allow cooldown between runs. |
| **Battery** | Comparable starting charge, charging state and battery condition. |
| **Display** | Comparable brightness, refresh behaviour and screen-on time. |
| **Background** | Avoid updates, restores, backups and other unrelated heavy activity. |
| **Duration** | Long enough to include representative idle and active phases, not just a favourable burst. |

Repeat runs. Report spread and anomalies rather than selecting the best-looking capture. For screen-off drain, ensure the compared windows really have similar audio, navigation, VPN, charging and network activity.

### 🚫 14.3. What not to claim

Do not derive a universal battery-saving percentage from one before/after log. Do not call a lower average clock proof of better efficiency when work completed more slowly. Do not call higher benchmark throughput proof of better sustained user experience without heat and frame stability.

A good result names its scope: device, firmware, scenario, configuration, sample count and uncertainty.


### ♻️ 14.4. Infinite log across an Android framework restart

A field capture stopped at the moment the Android framework restarted (SystemUI, the launcher and Bluetooth all came back within two seconds, the kernel kept running): the recorder shared the root manager's process session and died with the app processes without finalising, and the reboot-only resume never ran because the boot id had not changed. The recorder now starts in its own session (`setsid`, recorded as `session=` in `_recorder_cgroup.txt`). A recorder lost within the same boot reads `status=resuming reason=restart`; the five-minute service tick or the next opening of the log menu continues it on the same folder (`full-day-revive`), and the report lists such restarts separately from reboots, with the gap counted in no phase. While running, the SystemUI watch tells a whole-framework restart (`sys.system_server.start_count` changed) from a SystemUI crash. asbdiag prints the framework start count and time and counts `SYSTEM_RESTART`, `system_server_native_crash`, `system_app_crash` and `system_app_native_crash`, with the newest app crashes and their first non-platform frame.

## 🗂️ 15. Source-tree guide

```text
AutoSystemBoost/
├── action.sh                  Module action/status interface
├── apply_profile.sh           Profile application entry point
├── service.sh                 Late-start service and runtime orchestration
├── post-fs-data.sh            Early boot integration
├── uninstall.sh               Owned-setting restoration
├── common/                    Installer logic and localisation
├── config/                    Governor, ownership and generated bounds
├── profiles/                  Static profile policy definitions
├── runtime/                   Feature appliers, arbitration and state helpers
├── system/bin/                Installed command launchers and diagnostics
├── src/                       Native governor and DSP source
│   ├── asb_governor.c
│   ├── asb_fsm.h
│   ├── asb_smart.h
│   ├── asb_writer.h
│   ├── zygisk/                  Observer-only Zygisk module and bounded protocol
│   ├── DSP/
│   └── DSP_AIDL/
├── tests/                     Shell, Smart, system, WebUI and Zygisk regressions
├── tools/                     Discovery, diagnostics, reports and validation
├── webroot/                   WebUI and capability/configuration manifests
├── docs/                      Focused technical references, guides and release manifest
│   ├── README.ru.md             Russian quick start
│   ├── README.advanced.md       This guide
│   ├── README.advanced.ru.md    Russian advanced guide
│   ├── RELEASE_MANIFEST.json
│   └── assets/banner.png        Banner image
├── CHANGELOG.md
└── README.md                  English quick start
```

When changing a feature, update every copy or counterpart owned by the delivery contract. For example, `tools/asb_diag.sh` and `system/bin/asbdiag` must remain identical. Generated bounds, WebUI manifests, localisation and runtime schemas may have explicit consistency tests.

## 🛠️ 16. Building and regression validation

### 📦 16.1. Source-only archive

Run the complete source-only entry point from the repository root:

```sh
bash tools/asb_source_regression.sh
```

This wrapper enables `ASB_DSP_REFERENCE_OPTIONAL=1` for the full runner. Only absent DSP reference prebuilts become optional. Native governor checks, shell tests, WebUI tests, schema checks, runtime checks and the warning policy remain mandatory.

Source-only mode is not a “skip failures” mode and does not claim that DSP reference binaries were rebuilt.

### 🧱 16.2. Strict tree with DSP references

For a complete tree containing the DSP reference prebuilts:

```sh
bash tools/asb_full_regression.sh
sh tools/asb_tree_check.sh check --strict
```

The full runner prints its validation mode and DSP-reference strictness. Native warnings are checked against a warning budget/baseline so new warnings cannot be hidden casually.

The TEST and RELEASE workflows run the canonical regression with eight workers in an isolated copy, concurrently with independent NDK/native work. Schema generation/synchronization, DSP syntax and config lint remain inside that canonical run rather than being repeated as serial preflight steps; the standalone strict native warning-budget step remains. Packaging waits for an atomic regression result file and fails on a missing, malformed or nonzero result. TEST retains source-only DSP handling only when reference prebuilts are absent; RELEASE remains strict. This changes scheduling, not the required test set, and does not guarantee a particular hosted-runner wall time.

### 🧼 16.3. Clean-archive verification

A final archive should be tested after restoring it into a clean directory, not only in the working tree:

```sh
unzip -tq AutoSystemBoost-source.zip
unzip -q AutoSystemBoost-source.zip -d clean-tree
cd clean-tree/AutoSystemBoost-main
sh tools/asb_tree_check.sh check --strict
bash tools/asb_source_regression.sh
```

Preserve executable permissions when constructing the source ZIP. Verify the file set, hashes and executable modes against the tested tree. A successful regression in another directory does not validate an archive that is missing files.

### ⚙️ 16.4. Native and DSP workflows

The governor and DSP have different build requirements:

- governor build/test workflows use the native sources under `src/`;
- the NDK release build compiles the observer/lifecycle `zygisk/arm64-v8a.so` and `zygisk/armeabi-v7a.so` from `src/zygisk/` and verifies both entry exports;
- DSP legacy/AIDL components use their own sources and build integration;
- AOSP/AIDL builds are separate from ordinary governor validation;
- do not label reference DSP binaries as locally rebuilt when they were not;
- do not weaken native warning checks to make a delivery pass.

### 🌐 16.5. WebUI checks

WebUI validation should cover real controls and visible pages, not hidden offscreen containers. At minimum, exercise:

- all five profiles;
- dark, light and their Liquid Glass variants;
- 320, 360 and 412 CSS-pixel phone widths;
- actual Config OFF/ON cards and switches;
- no horizontal overflow on visible content;
- no JavaScript runtime errors;
- settled computed styles after transitions, not intermediate animation frames.

A selector that does not exist or a page that was never made visible can produce a deceptively green harness. Tests must prove that they interacted with the intended element.

## ✅ 17. Contribution and regression checklist

Before submitting a behavioural change:

1. **State the contract.** What should happen, under which evidence, and what must remain unchanged?
2. **Identify the owner.** Avoid adding a second writer to an existing native, vendor or shell-owned path.
3. **Preserve profile identity.** Do not turn Battery, Balanced and Performance into aliases of Smart.
4. **Validate all input.** Check range and overflow before arithmetic; handle stale and duplicated samples.
5. **Handle missing evidence honestly.** Use unknown/not exposed semantics instead of confident guesses.
6. **Avoid universal device assumptions.** Do not introduce an SoC-specific writer or app-specific policy from one capture without sufficient evidence.
7. **Keep collection bounded.** No new persistent polling worker for device inventory or extended diagnostics.
8. **Protect privacy.** Never add serial, IMEI, account or network-identifier collection.
9. **Test success and refusal.** Include supported, missing, read-only, vendor-limited, overflow and stale-identity cases.
10. **Test atomic state changes.** Where publication uses temp-write plus rename, test replacement rather than only direct overwrite.
11. **Run the full regression.** Focused tests are useful during development, not a final substitute.
12. **Verify the exact archive.** Strict manifest, clean extraction, hashes, executable modes and regression must all agree.

Documentation changes should also preserve language parity, working cross-links, simple quick-start language and a clear separation between stable architecture and release history.

## 🔬 18. Field-test playbooks

A focused playbook turns a vague impression into a falsifiable result. Each test below starts with a known-good backup and ends by restoring ordinary log verbosity and any temporary experimental setting.

### 🧠 18.1. Smart and smoothness

1. Select Smart and allow enough ordinary use to establish a stable baseline.
2. Choose one repeatable interactive scenario, such as a fixed feed scroll or application launch sequence.
3. Record the native state, scenario, thermal condition, charge state and relevant feedback counters.
4. Produce a bounded jank condition if the scenario permits it; do not inject random settings writes to simulate learning.
5. Verify whether the hint was fresh and eligible, whether a native A/B window ran, and whether real frame evidence was re-read.
6. Repeat the same hint delivery to test deduplication and confirm that one window is not counted multiple times.
7. Test an atomically replaced feedback body and an unchanged body separately; compare checks, reads, changes and unchanged counters.
8. Attempt a fresh comparison during an ineligible thermal/charging/plateau condition and verify refusal rather than forcing a transition.

Pass criteria are not “Smart always boosts”. A correct result can be no change when evidence is insufficient, duplicated, stale or unsafe.

### 🧬 18.2. Topology and generated bounds

Test the discovery/synthesis/import path on 2-, 3- and 4-policy fixtures as well as a real device. Check every physical policy, not only the three familiar roles. A 2-policy big cluster must remain big, not become `extra`.

Change one provenance element at a time: full cluster signature, logical role, physical policy ID, writer slot, hardware maximum, OPP count and OPP endpoints. Both shell and native import must reject stale identity. Also test an absent OPP table represented by `0/0/0`; the result must remain explicit rather than becoming automatic unsupported hardware.

For synthesis, verify that ceilings never snap above the requested target and that inverted or malformed ranges fail closed. Do not use a production device as the first place to test malformed fixtures.

### 🌡️ 18.3. Thermal and writer ownership

Start at a comparable cool temperature and apply a repeatable sustained workload. Record state transitions, requested ceilings, effective ceilings, thermal source/confidence and vendor-owner evidence.

A useful test includes three phases: initial ramp, sustained operation and cooldown. Verify that `SUSTAINED` produces stable behaviour rather than continuous oscillation, that a stricter vendor clamp is not fought, and that ordinary policy resumes only when its gates permit.

If a lease or vendor backoff is active, do not interpret the lack of an ASB rewrite as a crashed governor. Capture the ownership state and wait for the defined handover/recheck path.

### 🔋 18.4. Battery and night behaviour

Compare equivalent screen-off windows with the same audio, navigation, VPN, charging and network conditions. Record starting/ending charge, temperature and duration, then inspect deep-idle classification and wake activity before changing Doze or wakelock policy.

Enable one aggressive control at a time. Test notifications, fitness tracking, background media, navigation and Google-dependent functions that matter to the user. Lower drain accompanied by broken required behaviour is not a successful universal recommendation.

For Auto Battery, cross the low-charge condition, charge again and verify previous-profile restoration without creating a profile-switch loop. For Charge-Aware, repeat while warm to ensure the thermal gate still wins.

### 🎵 18.5. DSP and audio routes

Test speaker, wired and Bluetooth independently. For each route, record `audio_profile`, `dsp_outputs`, loudness, tone settings, compressor/headroom, offload state and attach/ABI evidence.

Use the same audio material and comparable system/headset volume. Verify that `dsp_outputs=off` releases processing while preserving parameters, and that `eq_compat` leaves the stream to the external processor. Test first-enable reboot requirements separately from live parameter updates.

A screen-off Bluetooth battery test must be compared against the same Bluetooth route without ASB DSP. Otherwise a change in offload/CPU wake behaviour can be misattributed to the headphone, codec or music application.

### 🌐 18.6. Network and camera

For networking, select one route, disable unrelated background transfers and compare the same server and workload. Confirm the effective congestion control/qdisc on the actual interface. Include signal changes and VPN use as explicit variables, not footnotes.

For camera grading, reboot when required and capture a fixed scene set: daylight detail, portrait edges, macro texture, low light and high-contrast highlights. Look for halos, banding and unnatural colour as well as preferred sharpness. Camera performance hold should be evaluated during bursts/video without confusing image quality with capture responsiveness.

### 🔄 18.7. Update, Stock and uninstall

Before an update, export configuration and record learning/state expectations. Update through the normal manager path, reboot and verify compatible configuration migration, generated-bounds identity and pending-reboot indicators.

Switch to Stock and verify withdrawal of profile policy without assuming unrelated explicit tweaks were reset. Finally, test uninstall restoration in a controlled environment: owned baselines should be restored, mount-integrated behaviour should return after reboot, and no background diagnostic collector should remain.

### 🛰️ 18.8. Zygisk observer and pressure evidence

Start with `zygisk_enabled=0`, an empty allowlist and safe mode off. Add one non-critical test app, enable the observer, then start that app newly and inspect Device diagnostics: installed ABI, event state, validated live PID, start/disconnect counters and freshness must be described independently. Close the app and verify exit through peer disconnect; do not treat an immediately vanished process as an error in the collector. Repeat with safe mode on, an empty allowlist, a protected package and a stopped companion to verify fail-open behaviour without app or governor changes.

To evaluate the performance/energy role, keep the observer enabled in both arms and compare `zygisk_hints=0` against `1` on the same build, profile, app set and repeatable workload. Alternate A/B order, allow comparable thermal/battery starting conditions, and record launch/exit responsiveness, jank, temperatures, drain, `hints_accepted`, probe misses and ASB wakeups. Use repeated runs and medians rather than one attractive result; include the extra refresh/probe cost. Stop on worse smoothness, heat, drain or background behaviour. No universal saving percentage follows from the host tests or a single before/after capture.

For pressure, capture idle and repeatable busy states without leaving a collector running. Check the raw values, available weights, coverage and formula rather than only the colour. Hide or invalidate CPU/GPU fixtures in host tests to confirm renormalisation and the below-40 unknown result. A higher snapshot is not proof of poor device health, and before/after scores are not an A/B battery or performance measurement.

Host success is not sufficient for injection sign-off. Record the physical device, firmware, root/Zygisk implementation, ABI and reproducible result; use `unknown` or `not exposed` when those facts cannot be established.

## 🧯 19. Troubleshooting by subsystem

| Symptom | First checks |
|:---|:---|
| Selected cap is not the live clock | Governor state, thermal cap, vendor owner, OPP snapping, active lease and profile-switch settling. |
| Smart does not react to one jank event | Freshness, deduplication, scenario/charging/thermal gates, cooldown, plateau and native frame-window eligibility. |
| Battery feels slow in games | `bat_suppress_gaming`, Battery's own ranges, performance ceiling and thermal policy — this can be intended behaviour. |
| DSP setting has no audible effect | `dsp_loudness`, selected `dsp_outputs`, current route, `audio_profile=eq_compat`, attach/ABI evidence and required reboot. |
| Bluetooth playback drains more with DSP | Selected Bluetooth DSP route and A2DP offload/CPU processing state. |
| Camera change is saved but not visible | Pending reboot, mount namespace, generated tone table and camera-HAL effective file. |
| Network option does nothing | Actual route/interface, kernel algorithm/qdisc support, effective value and VPN state. |
| Notifications arrive late | Doze level/exemptions, wakelock/GPS action, background trimming, GMS and process-limit settings. |
| Device page lacks a capability fact | Treat as not exposed/not runtime-discoverable until stronger read-only evidence exists. |
| Report identifies a correlation only | Keep it a hypothesis; design a controlled repeat capture instead of assigning blame. |

## 🤝 20. Support and responsible disclosure

- 💬 [Telegram](https://t.me/KRILIKD)
- 🐛 [GitHub issues](https://github.com/krilikd-factory/AutoSystemBoost/issues)
- ⭐ [Project repository](https://github.com/krilikd-factory/AutoSystemBoost)

For a useful report, include the model, firmware, kernel, root manager, selected profile, changed settings, reproduction steps and `asbdiag`. For a performance or battery claim, include comparable captures and environmental conditions.

Never include passwords, authentication tokens, private keys, account data or personal hardware/network identifiers. Review generated reports before sharing them publicly.

<p align="center">
  <a href="https://paypal.me/lugaru46"><img src="https://img.shields.io/badge/PayPal-Support-00457C?style=for-the-badge&logo=paypal&logoColor=white" alt="PayPal"></a>
  <a href="https://revolut.me/dmytroa6f7"><img src="https://img.shields.io/badge/Revolut-Support-191C1F?style=for-the-badge&logo=revolut&logoColor=white" alt="Revolut"></a>
</p>

<details>
<summary><b>🪙 Crypto</b> — BTC · ETH · USDT · USDC · SOL · GRAM</summary>

| Asset | Network | Address |
|:--|:--|:--|
| <img src="https://img.shields.io/badge/BTC-F7931A?style=flat-square&logo=bitcoin&logoColor=white" alt="BTC"> | Bitcoin | `3FFogzCGvtJJN4dpxE9QVh1LXJmfFW76ij` |
| <img src="https://img.shields.io/badge/ETH-627EEA?style=flat-square&logo=ethereum&logoColor=white" alt="ETH"> | Ethereum | `0x7ecB66B9F29919D05f602Ba849AB7fAacbe8787e` |
| <img src="https://img.shields.io/badge/USDT-26A17B?style=flat-square&logo=tether&logoColor=white" alt="USDT"> | TRON · TRC-20 | `TWfAxWvU5MRjm87Qsy8uXep7Z3AFAiATuo` |
| <img src="https://img.shields.io/badge/USDC-2775CA?style=flat-square&logo=circle&logoColor=white" alt="USDC"> | Solana | `Epvu3PZR3AVqKYpJeHzQm1WUnn22uM2bEkgmqePMX6tN` |
| <img src="https://img.shields.io/badge/SOL-9945FF?style=flat-square&logo=solana&logoColor=white" alt="SOL"> | Solana | `Epvu3PZR3AVqKYpJeHzQm1WUnn22uM2bEkgmqePMX6tN` |
| <img src="https://img.shields.io/badge/GRAM-0098EA?style=flat-square&logo=ton&logoColor=white" alt="GRAM"> | TON | `UQBj9WmZLqZA7kVU3prBM9gxrbr8d569RrrFD7qLe6FblONc` |

<sub>Send only the listed asset on the listed network — a transfer on another network will not arrive.</sub>
</details>

## 🛡️ 21. Final boundary

ASB changes system behaviour on a rooted device. No adaptive policy can guarantee identical performance, temperature or battery results across devices and workloads. The module's serious features are not only its appliers: they are also its ownership rules, evidence gates, restore paths, diagnostics and willingness to report **unknown**.

<p align="center"><i>Measure the device. Own the change. Verify the result. Preserve the way back.</i></p>
