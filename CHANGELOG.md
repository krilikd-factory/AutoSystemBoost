# AutoSystemBoost — V68 (test build; on-device validation pending)

> V68 acts on the bot-collected fleet logs: six perf-per-watt fixes aimed at autonomy, heat and responsiveness. Every change is functional or power-related — none alters detector behaviour — and each is a measured hypothesis, pending A/B confirmation on real devices before it is promoted to a release.

| Area | Fix |
| --- | --- |
| DSP | A unit left silent by the old effects-registration regression now recovers its DSP on the upgrade flash: the safety fuse is cleared once per versionCode upgrade (recorded so a same-version reinstall never wipes a fuse the fixed build re-tripped), while the crash guard still re-arms on a real audioserver crash-loop. |
| DSP | The `/vendor/etc/audio/sku_<sku>` effects file AOSP resolves first on pineapple is now covered by the reliable runtime bind, not only the `/odm` twin. |
| Autonomy | Smart no longer trusts the fuel gauge as high-confidence where `current_now` under-reads ~3× (SM8850 / SM8750): confidence is capped to medium so autonomy tuning does not chase a ~3×-amplified drain signal. It only lowers confidence; it inverts no decision. |
| Thermal | The control temperature zone is pinned per build and kept across boots behind a validity guard; asbdiag reports a notch lower confidence while a boot's autoselect disagrees with the pinned zone, instead of a false 2/2 on instant peer agreement. |
| Wi-Fi | Screen-off Wi-Fi power-save is now Smart-owned: engaged automatically only on nights the screen-off classifier reports a wakelock storm, with games, calls and VoIP still exempt and the shipped `wifi_powersave` default left off. |
| Wi-Fi | An all-night Wi-Fi multicast lock held by Google Play services is now reached by the existing limiter (grace, discovery window, restore-on-use) instead of being spared as a system holder. |
| Recommendations | A VPN app that carries other apps' traffic is no longer offered "restrict background data" / "restrict background" (that would break the tunnel); its row opens the app's own settings instead. The VPN owner is read on-device (always-on VPN + any VpnService), fail-closed. |
| Notifications | Messengers (MAX included) are kept on Android's Doze exemption list even under aggressive / night Doze trimming, so their pushes and calls are not delayed; ASB still never restricts their background. |

> Battery life still depends on screen time, signal, apps, Bluetooth and temperature. V68 shows what it measured and proves each change on the phone before it keeps it.

---

# AutoSystemBoost — V66 Release Notes

<p align="center">
  <img src="https://img.shields.io/badge/Release-V66-16a34a?style=for-the-badge" alt="Release V66">
  <img src="https://img.shields.io/badge/Previous-V65-6b7280?style=for-the-badge" alt="Previous V65">
  <img src="https://img.shields.io/badge/versionCode-660-0ea5e9?style=for-the-badge" alt="versionCode 660">
</p>

<p align="center">
  <img src="https://img.shields.io/badge/OnePlus%2015%20%2F%2015R-canoe-ef4444?style=flat-square" alt="OnePlus 15 and 15R">
  <img src="https://img.shields.io/badge/OnePlus%2013%20%2F%2013R-sun-f59e0b?style=flat-square" alt="OnePlus 13 and 13R">
  <img src="https://img.shields.io/badge/OnePlus%2012-pineapple-eab308?style=flat-square" alt="OnePlus 12">
  <img src="https://img.shields.io/badge/Ace%205%20%2F%20Ace%206-SM8650%20%2F%20SM8750-14b8a6?style=flat-square" alt="Ace 5 and Ace 6">
  <img src="https://img.shields.io/badge/Every%20OnePlus-by%20model%20code-64748b?style=flat-square" alt="Every OnePlus by model code">
</p>

> **V65 measured what each tweak is worth on *this* phone. V66 lets ASB act on what it measured, and check itself before it keeps anything.** Smart V8 decides by situation and by app, asks or acts per lever class, and proves its benefit against sessions run on the defaults. A new Evolution engine re-checks every experiment with honest statistics and survives reboots. The DSP follows the output by audio events, ringtones get their own EQ, and Bluetooth keeps LDAC/LHDC quality and 192 kHz through calls and reconnects. The Infinite Log report now says what kept the phone awake and whether its advice helped, asbdiag names causes instead of counting them, and the WebUI gained an Infirmary, a thermal map, goal presets and twice as many tweak cards. After 65 test builds, V66 also updates without a reboot where the change allows it.

> Battery life still depends on screen time, signal, apps, Bluetooth and temperature. V66 shows what it measured, on which phone and for how long; it never turns a correlation into a battery percentage.

---

## V65 → V66 at a glance

| Area | V65 | V66 |
|---|---|---|
| WebUI tweaks (Config cards with a user control) | 89 | **182** |
| Config keys under the ownership registry | 218 | **332** |
| WebUI strings (English locale keys) | 2 416 | **6 050**, every one in all **13** languages |
| Runtime scripts in the module | 79 | **135** |
| Smart | engine badge V6, measured records | **V8**: situations and per-app recipes, authority per lever class, proof of benefit |
| Checking experiments | inside Smart | **Evolution engine**: independent re-check, accuracy check, canary with rollback |
| Updating ASB | reboot after every update | **live update** on KernelSU / KernelSU Next hot install when only scripts, service, governor or WebUI change |
| Repairs | scattered cards | **Infirmary** screen with its own tools |
| Host regression | 317 cases in 6 suites | **785 cases** in 6 suites, plus browser tests in CI |
| `versionCode` | 650 | **660** |

---

## 🧠 Smart V8 and profiles

- 🧠 **Situations and recipes.** Smart now decides per situation (kind of use × app in front × conditions) from recipes that remember where every value came from. The eight costliest apps get their own lean, and what the lab and the records already learned in V65 is carried over at the first start.
- 🩺 **Jank diagnosed by cause.** Late frames are sorted into CPU, render, memory, wake, heat or the app itself. Extra CPU headroom is only tried where the CPU is the cause; render-bound apps can get their own GPU floor after a report-only week.
- 🎯 **Goal slider and proof of benefit.** One slider from responsiveness to autonomy replaces the old battery bias, and you can set the time the battery should last until. About every 20th screen-on session runs on the default recipes, so Smart can show what learning gives on this phone, or say "no difference" or "needs device data" when it cannot tell.
- 🛂 **Authority per lever class.** Refresh rate, background apps, Doze, charging, quiet night, memory, unusual day and morning prep each run in Report, Ask or Autopilot. V66 starts every class on Autopilot with **Full trust** (no 14 report-only days, up to 10 changes a day); an update turns Ask into Autopilot and keeps a manual Off or Report only. Your own settings and Safe mode always win.
- 📶 **Wi-Fi and radio may act.** The radio class is no longer report-only: on Ask or Autopilot it can turn Wi-Fi power save on with the screen off, never during a call or tethering, and your own Wi-Fi power-save choice takes it back.
- 📜 **Smart log page.** Every Smart change is journaled with what, when, why and what was measured after, with Undo and "don't touch this app". The page is reached from the Smart profile card, can be saved, and the Smart sheet opens with the same hero and one lever count.
- 🧮 **Multitasking and memory.** Smart measures warm returns and keeps a working set of the apps you are likely to open next (with pin buttons). On the KRILIKD kernel it can compress cold cached apps instead of letting them be killed; memory policy (swappiness, watermark, MGLRU TTL) is chosen by per-phone A/B days. Split screen, freeform and picture-in-picture are recognised, background restart loops are listed. All of it reports first and asks before acting.
- 🌙 **Night, charging and morning.** Doze follows the learned night and ends 30 minutes before the next alarm; charging can finish at the learned wake time; a new quiet-night lever charges with a lower current inside the learned night window (your own night setting wins; hidden on phones without the node). Morning prep warms the file cache of the launcher and up to three morning apps on the charger, without starting a process.
- 🖥 **Refresh-rate ceiling per app.** Full rate and a lower ceiling are compared in alternating windows by power and late frames; the result is kept per app and kind of use, or marked "no difference".
- 🎮 **Games and heat.** Each game gets a sustainable point (ceilings only stepped down, the thermal veto wins). A battery that is merely cooling after play or charging no longer marks a "hot day", and the mark clears itself when the heat is gone. AI chats, music players and text-to-speech are never games, known non-games stay out of game mode, app stores and root managers no longer latch GAMING from GPU load, and games are recognised by any capitalisation and by more publishers.
- 👆 **Smoother Smart and Balanced.** A user log showed Smart holding the main cores near 56 % and the prime core near 45 % of maximum between short lifts. Now the 80 % lift lasts while your finger is on the screen, a new touch lifts again after 5 s instead of 30 s, a hot CPU in a cool body no longer cancels the lift, and on long holds the prime core is aligned with the main cores. The battery-reserve guess now leans Smart toward saving by at most 30 % (was up to 60 %), which removed small stutters below 50 % charge.
- ✋ **Touch and wake lifts.** Routine touches arm one lift per 30 s, while wakes, first touch, app switches, cold starts and the lock key keep their immediate lift; the warm-phone veto for a wake sits 6 °C higher. A UI-thread/RenderThread boost and a lower 2 s lift for predicted glances act only after a report period.
- 🧪 **Smart lab.** Paired experiments now cover 5G-only-when-needed, the unlock lift, memory-bus votes with the screen on and off, and a lean for the three costliest apps. A trial that can no longer win closes early, one no-experiment gate pauses tests during calls, navigation, camera, recording, tethering, low battery, heat or a firmware change, and a ROM or kernel update keeps learned verdicts.
- 🔋 **Background budgets and modem wakers (opt-in).** A rarely opened app that keeps starting in the background goes to Android's "rare" bucket; an unopened app moving mobile data in the background loses background data on metered networks. Protected classes (messengers, mail, 2FA, wearables, alarms, navigation) are never touched, and every change can be undone.
- 📈 **Learning that checks itself.** A new champion is measured once more against the setting it beat, a first trial starts from what the sibling situation already won, and cost per app and per kind of use is computed from the phone's own battery gauge. Balanced replays the screen-off setting Smart confirmed.
- 📶 **5G only when needed.** Feed bursts no longer bring 5G back; a real download still gets it within 40 s. On a SIM without 5G or with no NR cell the mode rests, so the lab no longer loops on its 5G trial.
- ⚡ **Performance profile.** CPU and GPU go to their maximum with the screen on, ASB's own thermal limits start later, the GPU ceiling no longer sticks lower across profile switches, and the memory bus is not capped under load. Vendor thermal limits stay untouched.
- 🔓 **Vendor CPU ceiling (new card).** Off, Performance profile or Always: lifts the ROM's CPU ceiling to each core's own maximum and gives every original value back; another enabled ceiling module makes ASB step aside. Cards say when a profile-scoped tweak is idle under the current profile.
- 🌐 **Smart keeps network and settings honest.** A scenario-aware network queue under Smart, verified values next to chosen settings, no repeated uclamp writes, and Smart levels and trust are saved in configs and cleared by Reset.

## 🧬 Evolution engine

- 🧬 **An independent check of Smart's experiments.** The engine recomputes each verdict from raw pair statistics, keeps a hash-chained journal tied to the exact build, and holds every promotion when its own self-check, the journal or a mixed build disagrees. Safe mode holds it too.
- 📊 **Honest statistics.** A permanent accuracy check (pairs of the same setting) measures the phone's own noise; the needed number of pairs is computed in advance and anything above that is "unmeasurable". Robust estimates, a holdout repeat before any win, a canary with automatic rollback, and a quick re-check after a build change.
- 🌙 **Night experiments, goals and registry.** Night runs in ABBA order with a 4-night canary; a goal (battery, balance, performance) sets how much the protected metrics may move; one registry describes every setting for the engine, the WebUI and asbdiag; app launch times come from Android's own log.
- 🕹 **One mode.** Reports only, Ask or Autopilot replaces two switches that could contradict each other. A manual, bounded A/B/A test is available from Settings → Menu behind a safety gate (identity, capability, heat, daily budget, restore state).
- 🔁 **It survives reboots.** The accuracy check stores its windows on disk, waits for the meter after boot and continues where it stopped, without the old three-reboot limit or a refusal for boot heat. A short window now says why it ended (it needs 20 min with the screen off, off the charger, not earlier than 20 min after unplugging).
- 🧭 **Readable progress.** Progress counts against the full plan (3 of 4, not 3 of 3), a failed accuracy check no longer blocks a new try for a day, runs without a single measurement do not spend the daily budget, Stop shows its progress and answer, and screen-off time used by the check is named instead of blamed on the gate. An experiment whose feature is switched off is shown as inactive.
- 🎨 **Evolution page.** Summary tiles, a segmented mode picker with a one-line explanation, plain names instead of A/A and A/B/A, a Details tab and a calmer blue in both themes.

## 🔋 Battery, sleep and charging

- 🌙 **Night sleep, measured properly.** ASB keeps the longest screen-off stretch of the night, gives a "sleep is failing" verdict from the kernel's suspend statistics (failed step, likeliest wakeup source) only after 60 minutes with the screen off, and records when the Doze level changed during the night.
- 💤 **Experimental Doze extreme and app freezer.** Deep Sleep can be set to extreme (shorter steps into deep idle, Android still needs a still phone) and the Cached Apps Freezer can be forced on or off. Both are opt-in and off by default.
- 🔌 **Charging.** Charge-limit modes with a one-time full charge, a charge pause during games or heat on the standard kernel node, quiet night charging, a night limit in percent and the learned unplug time, each only after a live test on the phone. A battery passport shows cycles, capacity, time hot and time at 90 % or more.
- 🏃 **Fitness apps and wakelocks.** A new strict mode restricts the background of exactly the apps whose locks the ROM ignores; watch and band companions are never limited, and only a lock taken after the limit counts as "ignored".
- 🛰 **Quieter background watchers.** 5G-on-demand, the weak-Wi-Fi fallback (every 30 s instead of 8 s while Wi-Fi is off), LTPO-for-video and touch watchers poll less when nothing can change; the DSP route watcher starts no process in an idle minute; the LSPosed log sweep and the six-hour background check ride the existing five-minute pass, one resident shell fewer.
- 🌅 **A lighter first hour after boot.** Fewer probe processes, LTE kept at boot, SOTER verified only when there is something to repair, and the Infinite Log polls less in the first hour.
- 🧠 **Background memory guard on Android 15+.** Memory protection for background apps now works on memcg v2, not only on older kernels.
- 🌡 **Heat readings.** Google Tensor thermal zones are recognised, a winter phone (skin at 20 °C or less) no longer triggers a trend trim, and the right temperature sensor is used in the first minute after boot.

## 🎛 DSP and audio

- 🎚 **Advanced DSP core.** A 4× oversampled true-peak limiter, look-ahead up to 10 ms, a three-band parametric EQ for each output (speaker, wired, Bluetooth), a 20 Hz DC/infrasonic high-pass and a +30 dB source ceiling. The EQ is one compact console with a live response curve and seven editing targets (All, Speaker, Wired, BT and their pairs), written in one atomic step.
- 🔀 **EQ follows the output.** The equaliser switches together with speaker, headphones and Bluetooth, on the route event, in every DSP mode.
- ⚡ **The effect lands faster.** The attach daemon wakes on the audio service's own events (outputs opening, patches, audioserver restarts) within about a second instead of timed looks, and turns hardware offload off ahead of the music only for the selected outputs. With the DSP limited to some outputs (for example Bluetooth only), it now asks the audio policy where music plays at the audio event itself, so the effect lands about 0.15 s after Bluetooth connects or music starts instead of up to 6 s (host test with a simulated audio service). No new timer or polling: one binder call per audio event, and the published route is used if the policy does not answer.
- 🌊 **No clicks.** Processing fades in over 250 ms and gain changes glide in even dB steps; a new volume boost reaches the effect first, before the rest of the audio settings, so it applies almost at once.
- 🔁 **A stranded effect is re-attached.** When Bluetooth plays on its own output while the effect sits on a silent mixer, ASB re-attaches it (at most four times an hour). A direct or bit-perfect output is left alone, and Action says "NOT processed" with the reason instead of "processed".
- 🤖 **Android 17.** The attach daemon starts on Android 17 again (it failed to link there, which left +30 dB silent), and clarity and the sub-bass filter work both from the WebUI and after boot.
- 🔔 **DSP for ringtones and notifications (new).** Off, +3 dB, +6 dB, EQ, EQ + density or Full. The effect is registered as the default effect of the ringtone and notification streams, so Android applies it to every ringtone and leaves music alone; ringtones use the loudspeaker's own EQ even while music plays on headphones or a DAC. "EQ + density" adds gentle 3:1 compression above −18 dB with +6 dB make-up and is dropped when the phone is hot. Works on the 13R too, and is re-checked at boot after a live update.
- 🧪 **Maker's effect on ringtones (experimental, off).** Puts the phone's own music sound effect on ringtones and notifications where the firmware has it; switching it off removes it at once.
- 🎛 **Hi-Fi DAC: class H or class AB.** The amplifier class is now really applied at every boot (before, it was saved but stock ran after a reboot); if audio crashes right after boot, ASB removes the mode itself and says so in asbdiag. The WebUI no longer shows stock when the config read fails.
- 🔊 **Volume steps.** OxygenOS's ten fine steps per slider step are recognised, so a live maximum of ten times the setting counts as in force.
- 💡 **Small DSP touches.** The compressor is lit in the WebUI while it works, DSP output changes apply live, a tripped DSP safety guard is reported as HELD instead of an install failure, and false "registration error" messages are gone.

## 🎧 Bluetooth, 192 kHz and codecs

- 🎧 **LDAC/LHDC quality and sample rate (new).** Quality Auto / 990 / 660 / 330 / ABR and a fixed rate (44 to 192 kHz) are set the way Developer options set them, on LDAC and on LHDC builds whose ROM numbers codecs differently, kept after a reboot and judged as one pair. No rate is written when the headset's rates cannot be read.
- 🏆 **"Maximum" that behaves.** After a drop at 990 kbit/s LDAC goes adaptive and keeps the highest rate; LHDC ABR counts as the adaptive maximum (it climbs to 1000 kbit/s), High 900 is still tried first; a Bluetooth stack restart at 990 counts as a drop.
- 🎵 **192 kHz that holds.** No codec switch during music (no fades on video apps), a player started later sees 192 kHz at once, 192 kHz is restored after a headset call (at most three times per connection, never during the call), a 4 s pause at 96 kHz lets the system rebuild the stream, and ASB's own codec write is no longer mistaken for a new connection.
- 📻 **Android's real output rate.** ASB reads the rate the audio system really gets, shows it in the Bluetooth card, and asbdiag warns when Bluetooth runs at 192 kHz while Android outputs 48 kHz, with the hint that Bluetooth audio offload off plus a reboot is needed. "Bluetooth hardware codec Off" takes effect from boot; a rate chosen as "System" is no longer flagged.
- 📡 **Event-first codec watcher.** Codec changes are caught by event, the wait for a headset shows the last and next check, LDAC/LHDC cards have a status pill with short details, and the link watcher counts each drop once, not the normal end of a call.
- 🎚 **Action → Audio.** Bluetooth and output parameters are shown without changing the track's own format.

## 📡 Network

- 🌐 **Pick the best network.** One button measures congestion-control and queue chains on Wi-Fi or mobile data (mobile only after a confirmation) and applies only a clear winner; under Smart the winner per transport is applied on route events. A busy writer is retried, a refusal shows its reason in all 13 languages, and it now works with Android's own awk.
- 📏 **Line check and per-network choice.** On request ASB measures idle and loaded latency and download rate, then picks the ramp and queue that measured best on that network; a connection passport shows link fields without names or addresses.
- 📶 **Live Wi-Fi power save.** Power save stays on and is turned off while a game is in front or during a phone or app voice/video call.
- 🔐 **Private DNS per network** and a Wi-Fi leave-level probe with the live signal strength.
- ☎️ **Calls without 3G (Network → Mobile network, off by default).** Where a ColorOS build blocks 2G and 3G is gone, ASB allows the 2G class for calls VoLTE cannot carry, saves the original mask and gives it back on Off or uninstall.
- 🚗 **Android Auto over Wi-Fi.** Wi-Fi scan throttling is turned off only while car mode is on and given back afterwards.
- 🔧 **Network fixes.** BBR3 congestion control per route, background Wi-Fi downloads are no longer taken for idle, network settings are not re-applied when nothing changed, and settings waiting for a link read "waiting for a connection" instead of "after reboot".

## 📱 Display, touch and interface tweaks

- 🧱 **Probe-first tweaks.** A new tweak appears only after its check passed on this phone; one that failed is hidden and listed with the reason and a Check again button.
- ✨ **New cards.** Animation presets with a press preview and split animation scales, per-kind haptics, automatic DC dimming, a screen-size try that reverts by itself after 15 s, back-gesture width per edge, a quieter status bar, extra dim in the quiet night hours and a memory profile (More apps / Balance / Fast).
- 🎨 **ColorOS interface controls.** Recents memory indicator, Recents corner radius, smooth screen corners, navigation-handle auto-hide, pointer speed, gesture mistouch prevention, game MEMC and the DC-dimming switch, each with exact Stock restore.
- 🖥 **LTPO.** Idle descent speed (fast / balanced / gentle), an optional panel maximum on touch, a daily record of time per refresh rate with "helped / no difference / worse" marks, and video lowering that counts only real changes.
- 👆 **Touch report rate (experimental, off by default).** Game, Extreme and Save levels through the phone's own touch service: ASB writes only the driver's game switch, remembers the level that was set before and gives it back on Off or uninstall. The phone's game assistant can change the same switch; higher rates use more battery.
- 🔘 **Action button tasks.** The module's Action button can re-apply the profile, restart the system interface, put the camera on stock for 90 s or write the asbdiag report (the default).
- 🧾 **Clearer cards.** Twenty tweaks carry short battery / speed / feel lines, and 53 battery, performance, display, network and system settings were rewritten to say what they do and which value to pick.

## 📷 Camera

- 📷 **Styles.** Six ready styles and up to eight of your own set the five photo sliders in one step and apply live once the camera is closed; "stock for 90 s" lets you compare; a camera passport shows which modules and values each slider reaches on this firmware.
- 🎥 **Camera Tools first.** USB webcam through Android's own service, fast camera start with before/after cold-start times, a shooting mode with the thermal headroom to the first throttling step, and a preview noise-reduction choice. The background trim waits while the camera is open.
- 🤝 **Plays well with other modules.** If another enabled module ships the same camera files, ASB parks its own copies (also under MagicMount) and brings them back when that module is gone. On the 13R and Ace 5 the camera files stay stock, a phone without a tone table says "Not on this phone", and ASB's own overlay keeps the files from falling back to stock.

## 🐧 Kernel controls and KRILIKD

- 🐧 **Kernel section in System.** MGLRU mode and TTL, timer migration, migration batch, scheduler statistics, LPM idle prediction (also on qcom-cpu-lpm kernels), a real-time boost floor, Autogroup evidence and a conservative opt-in BORE Auto. Each control shows the live kernel value or why it is unavailable, follows the profile, and its baseline belongs to one kernel build.
- 💽 **I/O scheduler per queue.** Auto picks from what each physical queue exposes (none, mq-deadline, Kyber, ADIOS) by Smart scenario and profile, with transactional rollback; BFQ stays manual. A one-shot I/O A/B tool restores each original scheduler.
- ⏰ **Wakeup rules by exact name.** On kernels with a wakeup blocker you keep Always and Screen-off lists (up to 16 rules) with a confirmation before Block, a transactional save with exact read-back, rule impact from nights before and after, and the rules survive module updates with a backup. On a stock kernel the card says this is a custom-kernel feature.
- 🏷 **Wakeup sources explained.** Eleven new categories (touch, proximity, charging, Bluetooth, sensors, GNSS, camera, secure storage, netlink, I2C chips, aborted suspend) say who owns a source, what it does and what blocking it would break.
- 🧾 **KRILIKD integration.** ASB recognises KRILIKD by its capability file instead of the kernel name, uses its energy counter for Smart, night and Evolution measurements, shows the exec-gate verdict, and enables kernel-only levers (zram recompression, compress instead of kill) only there. On another kernel the Kernel page lists what KRILIKD would add, with a link to its releases.
- 🔍 **Kernel facts in diagnostics.** Device diagnostics reads the kernel configuration, asbdiag prints the automatic device checks, vendor-module symbols (also on OnePlus 6.1 kernels of the 13R and Ace 5) and the dmesg lines for vendor modules that did not load, and kernel companion modules are listed.

## 🧩 Zygisk and KriZygisk integration

- 🧭 **One provider registry.** Built-in and module providers (including YukiSU's built-in YukiZygisk and KriZygisk) are recognised from exact evidence. ASB sets its Zygisk libraries aside only when a complete scan proves there is no provider, so the WebUI stays reachable without one and nothing is renamed on doubt.
- 🔗 **One link verdict.** The module card, WebUI, Action and asbdiag show the same Zygisk state, refusals carry their reason, the YukiZygisk companion is authenticated by kernel-checked credentials, a YukiZygisk beside YukiSU is no longer a "provider conflict", and the header indicator refreshes as soon as the WebUI opens.
- 🛡 **KriZygisk status.** ASB reads KriZygisk's guard, a rival provider, leftovers of removed Zygisk implementations, how Zygote is caught and its event journal (failed module loads, crash suspensions, trial starts, the culprit search). asbdiag shows the last ten events, the Infinite Log records new ones, and app names stay hidden.
- 😴 **ASB's library sleeps when unused.** With KriZygisk v4.1, while no ASB Zygisk feature is on, ASB asks KriZygisk not to load its library into apps, without a reboot; the Zygisk page shows "sleeping", the exec-gate verdict and the app-launch cost.
- ⏱ **Provider tester (new).** One button measures your Zygisk provider's memory and CPU and the cold start of Settings (8 runs, median and spread), keeps the last 30 runs and says "no visible difference" when the gap is within the spread. It refuses to run with the screen off or locked, on a hot phone, in battery saver or within 5 minutes of boot.
- 🧹 **A lighter observer.** The app-side observer really unloads where it is not needed, one exclusion covers all optional ASB Zygisk work for that app, the policy is not re-read for every app start, app zygotes are not counted as apps, and 32-bit Zygisk and DSP libraries are not installed on phones without a 32-bit ABI.
- 🚀 **Faster app starts (ART).** An app can be excluded from ASB's launch compile, and if ASB compiled it, the compile is undone. The switch answers at once and explains a failure.
- 🧩 **LSPosed card.** Per module: reach, cost verdict and reasons, lightening by tap or automatically (unused apps only, protected classes never), an A/B test of one module, and the CPU of system apps that share one UID is no longer billed to them.
- 🗂 **Zygisk page.** A hero with link status, live apps and features, compact switches, mode buttons, lists that open after three rows, and a hint that names the "Refresh automatic app selection" button.

## 🩺 Infirmary

- 🩺 **A screen for repairs.** The pharmacy button next to Reset opens the Infirmary: tool tiles in a thermal-map-style hero, search that finds its tools, and status reads that run after the page is on screen.
- 🔋 **Battery Fix.** Battery statistics reset plus app recompilation that you can follow; recompiling no longer stops with "Failed transaction" while the phone charges with the screen off, the reset waits for the recompile, and an interrupted run continues.
- 🔑 **SOTER repair.** A checked sequence (AfterSale first, then a key re-check) completes after one tap, and an optional boot repair runs after the first unlock.
- 🗑 **Junk Cleanup.** Eleven bounded categories with a size preview and explicit deletion; ASB's own reports are protected.
- 🧱 **Activities and services.** Disable one declared component of an app picked from the list, with a second tap and exact read-back; core system packages are refused, and restore gives back the recorded state.
- 📷 **Screenshot fix (experimental).** Lets you take screenshots in 64-bit apps you choose on Android 15–17 (ASB Zygisk on, app restarted). Hardware-protected video may stay black, and the status no longer calls a published choice "working".
- 🛠 **New fixes.** Push without Doze for Google services in one tap with Undo, GPS XTRA certificate path fix as an experiment, Android Auto over Wi-Fi, Google features on Chinese ColorOS, a read-only catalogue of checked LSPosed fixes, Wi-Fi 7 MLO diagnostics, "My Android tweaks" with a settings catcher, and the HeyTap push and DocumentsUI/DSU repair cards.

## 🔔 Notifications

- 🔔 **Late pushes from rarely opened apps.** The notification fix now lifts an app out of Android's rare or restricted standby bucket and reads it back, so "fixed" means the push is no longer held.
- 📨 **Messenger-like apps.** The app card can make an app behave "like a messenger" through the notification fix, add chosen apps to the vendor's no-freeze list where it exists, or "put it to sleep" with Undo.

## ♾ Infinite Log and report

- 📋 **A report that explains.** Eight tappable overview tiles, a fact registry that catches contradictions, "what changed and did the advice work", who woke the phone with the screen off, wake causes in percent (modem, alarms, Wi-Fi, Bluetooth), the normal range for your model next to each figure, key figures, epochs by build and what was enabled.
- 🔋 **Advice that tracks itself.** Recommendations are ranked to save battery and heat first and marked 🔋 / ⚡ / 🌡️; a speed tip is not offered after a night with high drain. ASB remembers what you applied, shows in the next report whether night, screen-off and screen-on drain got better, and offers "Restore the previous value" when it got worse. Each tip has a fix button, and night-sleep tips open the ASB report first.
- 🌡 **Truer figures.** When the surface sensor is stuck, body temperature comes from the frame sensor (on a OnePlus 15 the board read 40–53 °C while the body was at 33–39 °C, and the old report wrongly warned about a hot body). One-off big downloads are kept apart from background traffic, LTE time with the screen off cannot exceed the capture, screen-off heat is flagged only when drain is high, the stability figure counts only real SystemUI crashes, and screen-on drain above 8 %/h reads "above the goal".
- 💾 **Saving and privacy.** The report saves as one HTML file that looks like the WebUI page, a private mode hides app names, and logs carry an anonymous random install number that can be reset.
- 🎞 **More recorded.** Each recording has an ID in the menu and the report header; codec and sample-rate timeline, KRILIKD + KriZygisk stack snapshots, KriZygisk events, ringtone DSP state, I/O schedulers, kernel sleep, new crashes and the apply logs with their drift summary are included.
- 🪫 **Cheaper to record.** Heavy hourly snapshots and the report no longer run right after the screen turns on: the report waits at least 2 minutes and the snapshot 10 minutes (at once on the charger); in the logs of 9 December one such snapshot kept the phone busy about 3.5 minutes at the morning unlock. Nothing heavy starts when the screen goes off, report and snapshot take turns, and with the screen off the wakelock is held only for sensor reads.
- ⏹ **Reliable stop.** Stopping no longer hangs for 4 minutes and the final report is written completely; a Doze night is no longer recorded as "screen on" when Android does not answer, and a multi-day capture is not split by a module status change.
- 📤 **Send logs.** One archive with the recording, asbdiag and the report, highlighted after a stop; it reaches Telegram for every tester (proper share with a read grant, indexed file), can be sent by hand from Download, skips logs older than three days, and a short recorder journal shows why a recording stopped.

## 🔎 asbdiag and Action

- ⏩ **Faster asbdiag.** Shared system dumps, one-pass reads, a time estimate that follows real progress, per-section timing, no hang on a stuck read, and a compact splash with a countdown.
- 😴 **It names what keeps the phone awake.** Modem signalling, timer wake-ups, Wi-Fi- or data-led nights, the driver of the device that aborted suspend, failed attempts and the delay Android waited after them as two separate numbers, and no false "sleep is failing" from a previous boot.
- 🧪 **Apply truth.** Network keys are compared with the values really applied, cellular RPS masks are not attributed to ASB, the CPU ceiling above the request is shown for both clusters, the audio path in use right now (line A1) is printed, and system app freezes (ANR) are named with their reason.
- 🎛 **Audio and Bluetooth lines.** A2DP ports and device profile, the final audio-HAL rate, the forced Bluetooth settings to undo first when the audio HAL crashed, why a DSP that is on in the WebUI does not work (library missing or not mounted), ringtone DSP state and the Hi-Fi DAC class.
- 🧭 **Status lines.** "last update" (how the last update took effect and why), WebUI health, Zygisk in the summary, a wakelock table with counts, read-only touch-controller discovery, CPU time of each ASB script and night-charge status on KRILIKD, and Smart's trust level.
- ✅ **Action window.** "Checked on the device": enabled in the WebUI against actually working, a parameters block and a stack section, memory in MB with zram ratio and memory pressure, the learned night window, the newest DSP start latencies and "not processing" when the effect is missing.

## 🎨 WebUI and design

- ⚡ **Faster WebUI.** One language file loaded from the start, background reads after the first frame, an async root bridge, at most six bridge calls in the first 2.3 s (was twelve), Home painted from a saved snapshot, a minified build, instant tabs and Load sheet, the report built in slices, and a live Monitor stream. Settings → This interface: Auto, Full or Simplified.
- 🖼 **Kinder to the GPU.** Decorative animations run while the page is visible, pause while you scroll and stop when the manager is in the background; header decoration runs only on the page in front, and the Monitor under another page refreshes every 30 s.
- 🗂 **Categories.** Nine clearly different category colours, a hero for every category with counts (tweaks, changed, stock) and a tile per section, every section as a console, tweak icons in tiles, grey icons for stock or off tweaks and compact change meters.
- 🌡 **Thermal map.** Tap the CPU temperature in the header for a phone silhouette with hotspots per zone, the hottest point, the spread, Android's thermal status and the 12 h CPU trend (read-only).
- 🧩 **Configs.** A Configs menu above Settings with goal presets (Battery life, Smoothness, Sound, Games, Stock, Maximum for geeks) that preview every change and keep your manual values, a "Changed" list against stock with a button back, numbered saves and cleaner dialogs.
- 🪪 **Profile window.** The active-profile window says in plain words what the profile does now, its counters open the matching log filter, and the header pill shows the last apply.
- 🪟 **Look and feel.** Liquid Glass retuned (darker and denser in the dark theme), new header fonts centred exactly, toasts in the new style, a notes icon for Audio, a cleaner Smart icon, larger hero emblems and the shared saucer artwork on every page and the module icon.
- 👆 **Safer touch.** Sliders move only on a deliberate sideways drag, a touch during a fling never changes a setting, and the back gesture closes the thermal map, app card and sheets instead of leaving the WebUI.
- 📊 **Monitor and Device.** A 12 h Trend sheet, a Load sheet that separates the app's class from whole-phone load, honest drain figures (latest session, since boot or profile average, charging does not lower the rate), and a Device page that keeps its snapshot and shows loading on Refresh. Telegram and Bugs buttons lead to the new group.

## 🔄 Installer, updates and settings safety

- 🔄 **Update without a reboot.** On KernelSU / KernelSU Next with hot install, an update that changes only scripts, the service, the governor or the WebUI applies at once: ASB stops its old service and starts the new one with your settings. Changes to mounted system/vendor files (DSP library, audio XML), the Zygisk library or vendor binds still need a reboot, and boot-stage-only changes suggest a quick userspace restart (about 20 s). A status line under the header says which, in 13 languages.
- 🛡 **Settings guard.** If settings suddenly read as factory after an update or reboot while the saved snapshot holds yours, ASB restores them at boot; a copy is kept before each update (last five) and the Reset window has "Restore my settings". A deliberate reset is never undone.
- 📦 **Installer.** Six sections in WebUI category order, an install timer, cleaner output, no 60 empty lines and no "asb_log: not found"; every OnePlus model is recognised by its model code (the 13R no longer shows as Ace 5, the Chinese OnePlus 13 no longer selects the OnePlus 15 overlay), and YukiSU is accepted in its own version series.
- 🪶 **Lighter module.** Phones without a 32-bit ABI skip the 32-bit libraries (1.16 MB less), and the package is smaller (ZIP −370 KB and −37 KB, about −0.57 MB on the phone); these figures are host build measurements and install simulations, not phone readings.
- ↩️ **Clean uninstall.** LSPosed changes, calls without 3G, touch rate, screen size, private DNS and the battery saver are given back, and uninstall stages run even when they were deferred.

## 🛠 Fixes

- 🧰 **Profile switches.** Memory, storage, EAS and network settings follow every profile change, a profile no longer resets night-sleep, keepalive and Bluetooth-stability settings, locks of a crashed holder are taken over, stale locks are cleared at boot, and a failed governor start is restarted.
- 🐚 **Android's shell and awk.** Locks under Android mksh, large dumps that mksh could not pass, the ART script that the phone's shell refused, and four places Android's awk silently broke (weekly wakelock history, LSPosed CPU line, live-update state, LTPO for multi-rate video) all work now.
- 🔙 **Restores.** Doze and SIM network mode values ASB did not set are left alone, GMS freeze and trim give each component and AppOps mode back as found, GMS services disabled before ASB are not touched at boot, the GNSS trim keeps the record of a failed restore, and sleep settings restore reliably.
- 🧾 **Honest statuses.** Strict GMS trim, calls without 3G, Wi-Fi scan interval and "5G parked" show the right verdict; intentionally cleared properties read as matching; a refused uclamp read-back backs off instead of claiming success.
- 📱 **WebUI fixes.** Settings no longer open empty after the back gesture, pages no longer scroll into empty space, animations no longer freeze during a long asbdiag, the Hi-Fi DAC no longer reads stock on a slow config read, and an update banner no longer lingers on Home.
- 🔇 **Retired writers.** ROM-owned settings that the firmware refuses (network recommendations, happy-eyeballs DNS, assisted-GPS and NTP policy) are no longer written, so they stop showing up as failures.

## ⚙️ Under the hood

- 🧪 **Tests.** Host regression grew from 317 to 785 cases in six suites, and the WebUI is tested in a real browser in CI.
- 🏗 **Build.** The shipped WebUI is built and minified with a pinned toolchain, shell scripts ship without comments and indentation (checked by a parser to be unchanged for bash and mksh), every awk program is checked the way Android parses it, and install size has a budget.
- 📜 **License.** AutoSystemBoost moves from MIT to GPL-3.0-or-later; releases published before 6 December 2026 keep the MIT License they came with.

## ⬆️ Upgrading

Flash V66 over V65 and reboot. The Infinite Log starts a new period after the update; if it does not start by itself, switch recording on again.

---

## 🧠 Smart V8 и профили

- 🧠 **Ситуации и рецепты.** Smart теперь решает по ситуации (вид использования × приложение на экране × условия) по рецептам, которые помнят, откуда взялось каждое значение. Восемь самых затратных приложений получают свой режим, а то, что лаборатория и записи выучили в V65, переносится при первом запуске.
- 🩺 **Рывки по причинам.** Поздние кадры делятся на CPU, отрисовку, память, пробуждение, нагрев и само приложение. Запас по CPU пробуется только там, где виноват CPU; приложениям, упирающимся в отрисовку, после недели наблюдения может достаться свой нижний порог GPU.
- 🎯 **Ползунок цели и проверка пользы.** Один ползунок от отзывчивости к автономности заменил прежний сдвиг к батарее, а ещё можно задать, до какого времени должен дожить заряд. Примерно каждая 20-я сессия с включённым экраном идёт на стандартных рецептах, поэтому Smart может показать, что даёт обучение на этом телефоне, или честно написать «разницы нет» / «нужны данные с устройства».
- 🛂 **Полномочия по классам рычагов.** Частота экрана, фоновые приложения, Doze, зарядка, тихая ночь, память, необычный день и утренняя подготовка работают в режиме «Только отчёт», «Спрашивать» или «Автопилот». В V66 все классы по умолчанию на «Автопилоте» с **«Полным доверием»** (без 14 дней только отчёта, до 10 изменений в день); при обновлении «Спрашивать» становится «Автопилотом», а вручную выбранные «Выкл» и «Только отчёт» сохраняются. Ваши настройки и безопасный режим всегда главнее.
- 📶 **Wi-Fi и радио могут действовать.** Класс радио больше не только наблюдает: на «Спрашивать» и «Автопилоте» он включает энергосбережение Wi-Fi при выключенном экране — никогда во время звонка и раздачи интернета, а ваш собственный выбор энергосбережения Wi-Fi отменяет это.
- 📜 **Журнал Смарта.** Каждое изменение Smart записывается: что, когда, почему и что намерили после, с кнопками «Отменить» и «Не трогать это приложение». Страница открывается с карточки профиля Smart, её можно сохранить, а лист Смарта открывается тем же героем с единым числом рычагов.
- 🧮 **Многозадачность и память.** Smart считает тёплые возвраты и держит рабочий набор приложений, которые вы скорее всего откроете следующими (их можно закрепить). На ядре KRILIKD он может сжимать холодные приложения из кэша вместо их выгрузки; параметры памяти (swappiness, watermark, MGLRU TTL) выбираются A/B-днями на самом телефоне. Разделённый экран, плавающие окна и «картинка в картинке» распознаются, циклы фоновых перезапусков попадают в список. Всё это сначала только отчитывается и спрашивает, прежде чем действовать.
- 🌙 **Ночь, зарядка и утро.** Doze следует выученной ночи и заканчивается за 30 минут до ближайшего будильника; зарядка может завершаться к выученному времени подъёма; новый рычаг «тихая ночная зарядка» заряжает меньшим током в выученное окно сна (ваша собственная ночная настройка главнее; на телефонах без нужного узла рычаг скрыт). Утренняя подготовка на зарядке прогревает файловый кэш лаунчера и до трёх утренних приложений, не запуская процессов.
- 🖥 **Потолок частоты экрана для приложения.** Полная частота и пониженный потолок сравниваются в чередующихся окнах по расходу и поздним кадрам; итог сохраняется для приложения и вида использования либо помечается «разницы нет».
- 🎮 **Игры и нагрев.** Для каждой игры ищется устойчивая точка (потолки только снижаются, тепловой запрет главнее). Батарея, которая просто остывает после игры или зарядки, больше не делает день «жарким», и пометка снимается сама, когда нагрев прошёл. ИИ-чаты, музыкальные плееры и синтез речи никогда не считаются играми, известные «не-игры» не попадают в игровой режим, магазины приложений и root-менеджеры не включают GAMING по нагрузке GPU, а игры распознаются при любом регистре имени и по большему числу издателей.
- 👆 **Плавнее Smart и Balanced.** По логу пользователя Smart между короткими подъёмами держал основные ядра около 56 %, а prime — около 45 % от максимума. Теперь подъём до 80 % держится, пока палец на экране, новое касание поднимает частоты снова уже через 5 с, а не через 30 с, горячий процессор при прохладном корпусе больше не отменяет подъём, а при долгом удержании prime выравнивается по основным ядрам. Оценка запаса батареи сдвигает Smart к экономии не больше чем на 30 % (было до 60 %) — мелкие подлаги при заряде ниже 50 % ушли.
- ✋ **Подъёмы при касании и пробуждении.** Обычные касания дают не больше одного подъёма за 30 с, а пробуждение, первое касание, смена приложения, холодный старт и кнопка блокировки сохраняют мгновенный подъём; порог «тёплого телефона» для пробуждения поднят на 6 °C. Ускорение UI-потока и RenderThread и укороченный 2-секундный подъём для предсказанного «взгляда» включаются только после периода наблюдения.
- 🧪 **Smart-лаборатория.** Парные опыты охватывают «5G только когда нужен», подъём при разблокировке, голоса шины памяти при включённом и выключенном экране и режим для трёх самых затратных приложений. Опыт, который уже не может победить, закрывается раньше; единый запрет приостанавливает опыты во время звонка, навигации, съёмки, записи экрана, раздачи, при низком заряде, нагреве и после обновления прошивки; обновление ROM или ядра сохраняет выученные вердикты.
- 🔋 **Фоновые бюджеты и «будильщики» модема (по желанию).** Редко открываемое приложение, которое постоянно стартует в фоне, переводится в корзину Android «rare»; неоткрываемое приложение, гоняющее мобильные данные в фоне, теряет фоновые данные в лимитных сетях. Защищённые классы (мессенджеры, почта, 2FA, часы и браслеты, будильники, навигация) не трогаются никогда, любое изменение можно отменить.
- 📈 **Обучение, которое перепроверяет себя.** Новый чемпион ещё раз сравнивается с настройкой, которую он обошёл, первый опыт начинается с того, что уже выиграла соседняя ситуация, а расход по приложениям и видам использования считается по собственному датчику заряда телефона. Balanced повторяет подтверждённую Smart настройку для выключенного экрана.
- 📶 **5G только когда нужен.** Порции ленты больше не возвращают 5G; настоящая загрузка получает его в течение 40 с. На SIM без 5G или без NR-соты режим отдыхает, и лаборатория больше не зацикливается на опыте с 5G.
- ⚡ **Профиль Performance.** При включённом экране CPU и GPU идут до максимума, собственные тепловые ограничения ASB включаются позже, потолок GPU больше не «залипает» при смене профиля, шина памяти не режется под нагрузкой. Тепловые ограничения производителя не трогаются.
- 🔓 **Заводской потолок CPU (новая карточка).** «Выкл», «Профиль Performance» или «Всегда»: поднимает потолок частот прошивки до максимума каждого ядра и возвращает все исходные значения; если включён другой модуль с тем же назначением, ASB отходит в сторону. Карточки пишут, когда твик, привязанный к профилю, бездействует в текущем профиле.
- 🌐 **Smart и честные настройки.** Очередь сети по сценарию под Smart, проверенные значения рядом с выбранными настройками, никаких повторных записей uclamp, а уровни рычагов и доверие Smart входят в сохранённые конфиги и сбрасываются «Сбросом».

## 🧬 Движок Эволюции

- 🧬 **Независимая проверка опытов Smart.** Движок пересчитывает каждый вердикт по исходной статистике пар, ведёт журнал с цепочкой хешей, привязанный к точной сборке, и задерживает любое «повышение», если не сходится самопроверка, журнал или сборки перемешаны. Безопасный режим тоже его останавливает.
- 📊 **Честная статистика.** Постоянная проверка точности (пары одной и той же настройки) измеряет шум самого телефона; нужное число пар считается заранее, а всё, что выше, — «неизмеримо». Устойчивые оценки, повтор на отложенной выборке перед любой победой, «канарейка» с автооткатом и быстрая перепроверка после смены сборки.
- 🌙 **Ночные опыты, цели и реестр.** Ночные прогоны идут в порядке ABBA с 4-ночной «канарейкой»; цель (батарея, баланс, производительность) задаёт, насколько могут сдвинуться защищённые показатели; единый реестр описывает каждую настройку для движка, WebUI и asbdiag; время запуска приложений берётся из журнала самого Android.
- 🕹 **Один режим.** «Только отчёты», «Спрашивать» или «Автопилот» вместо двух переключателей, которые могли противоречить друг другу. Ручной ограниченный A/B/A-тест доступен из Настройки → Меню за проверкой безопасности (сборка, возможности, нагрев, дневной лимит, состояние восстановления).
- 🔁 **Переживает перезагрузки.** Проверка точности хранит окна на диске, после загрузки дожидается измерителя и продолжает с того же места — без прежнего лимита в три перезагрузки и без отказа из-за нагрева сразу после загрузки. Короткое окно теперь объясняется (нужно 20 мин с выключенным экраном, без зарядки и не раньше 20 мин после её отключения).
- 🧭 **Понятный прогресс.** Прогресс считается от полного плана (3 из 4, а не 3 из 3), неудачная проверка точности не блокирует новую попытку на сутки, прогон без единого замера не тратит дневной лимит, «Остановить» показывает прогресс и ответ, а время с выключенным экраном, ушедшее на проверку, называется прямо, а не списывается на ограничение. Опыт, чья функция выключена, показывается неактивным.
- 🎨 **Страница Эволюции.** Плитки сводки, переключатель режима с пояснением в одну строку, понятные названия вместо A/A и A/B/A, вкладка «Подробно» и спокойный синий в обеих темах.

## 🔋 Батарея, сон и зарядка

- 🌙 **Ночной сон измеряется как надо.** ASB хранит самый длинный отрезок ночи с выключенным экраном, выносит вердикт «сон срывается» по статистике засыпания ядра (неудачный шаг, вероятный источник пробуждения) только после 60 минут с выключенным экраном и отмечает, когда за ночь менялся уровень Doze.
- 💤 **Экспериментальные Doze extreme и заморозка приложений.** Глубокий сон можно поставить в «extreme» (короче шаги к глубокому простою, телефону всё равно нужно лежать неподвижно), а заморозку кэшированных приложений — принудительно включить или выключить. Оба режима по желанию и выключены по умолчанию.
- 🔌 **Зарядка.** Режимы лимита заряда с разовой полной зарядкой, пауза зарядки в играх и при нагреве через стандартный узел ядра, тихая ночная зарядка, ночной лимит в процентах и выученное время отключения — каждое только после живой проверки на телефоне. Паспорт батареи показывает циклы, ёмкость, время в нагреве и время на 90 % и выше.
- 🏃 **Фитнес-приложения и вейклоки.** Новый строгий режим ограничивает фон именно тех приложений, чьи блокировки прошивка игнорирует; приложения-компаньоны часов и браслетов не ограничиваются никогда, а «игнорируется» засчитывается только блокировке, взятой после ограничения.
- 🛰 **Тише фоновые наблюдатели.** «5G по необходимости», уход со слабого Wi-Fi (раз в 30 с вместо 8 с при выключенном Wi-Fi), LTPO для видео и касания опрашивают реже, когда это ничего не меняет; наблюдатель маршрута DSP в минуту простоя не запускает ни одного процесса; чистка логов LSPosed и шестичасовая проверка фона идут внутри существующего пятиминутного прохода — на один постоянный процесс оболочки меньше.
- 🌅 **Легче первый час после загрузки.** Меньше пробных процессов, LTE сохраняется при загрузке, SOTER проверяется только когда есть что чинить, вечный лог в первый час опрашивает реже.
- 🧠 **Защита памяти фона на Android 15+.** Защита памяти фоновых приложений работает и на memcg v2, а не только на старых ядрах.
- 🌡 **Показания нагрева.** Распознаются тепловые зоны Google Tensor, «зимний» телефон (корпус 20 °C и ниже) больше не вызывает урезание по тренду, а в первую минуту после загрузки берётся правильный датчик температуры.

## 🎛 DSP и звук

- 🎚 **Продвинутое ядро DSP.** Лимитер истинных пиков с 4-кратной передискретизацией, упреждение до 10 мс, трёхполосный параметрический эквалайзер для каждого выхода (динамик, проводные, Bluetooth), фильтр постоянной составляющей и инфранизких частот на 20 Гц и потолок усиления +30 дБ. Эквалайзер — одна компактная консоль с живой кривой АЧХ и семью целями редактирования («Все», «Динамик», «Проводные», «BT» и их пары), запись одним атомарным шагом.
- 🔀 **Эквалайзер следует за выходом.** EQ переключается вместе с динамиком, наушниками и Bluetooth по событию смены маршрута, во всех режимах DSP.
- ⚡ **Эффект подключается быстрее.** Демон подключения просыпается по событиям самой аудиослужбы (открытие выходов, патчи, перезапуск audioserver) примерно за секунду вместо проверок по таймеру и выключает аппаратный offload перед музыкой только для выбранных выходов. Если DSP ограничен частью выходов (например, только Bluetooth), демон теперь спрашивает у аудиополитики, где играет музыка, прямо в момент аудиособытия — эффект включается примерно через 0,15 с после подключения Bluetooth или старта музыки, а не через 6 с, как было (замер в хостовом тесте с имитацией аудиослужбы). Никаких новых таймеров и опроса: один вызов binder на аудиособытие, а если политика не ответила, используется опубликованный маршрут.
- 🌊 **Без щелчков.** Обработка плавно нарастает за 250 мс, усиление меняется ровными шагами в дБ; новое значение усиления уходит в эффект первым, раньше остальных настроек звука, и срабатывает почти сразу.
- 🔁 **Потерянный эффект переподключается.** Если Bluetooth играет на своём выходе, а эффект остался на беззвучном микшере, ASB переподключает его (не чаще четырёх раз в час). Прямой или bit-perfect выход не трогается, а Action пишет «НЕ обрабатывается» с причиной вместо «обрабатывается».
- 🤖 **Android 17.** Демон подключения снова запускается на Android 17 (там он не линковался, и +30 дБ молчали), а «Чёткость» и фильтр сабвуфера работают и из WebUI, и после загрузки.
- 🔔 **DSP для мелодии звонка и уведомлений (новое).** «Выкл», +3 дБ, +6 дБ, «EQ», «EQ + плотность» или «Полный». Эффект регистрируется как эффект по умолчанию для потоков звонка и уведомлений, поэтому Android сам ставит его на каждую мелодию и не трогает музыку; звонок получает эквалайзер динамика, даже когда музыка играет в наушниках или через ЦАП. «EQ + плотность» добавляет мягкое сжатие 3:1 выше −18 дБ с компенсацией +6 дБ и снимается при нагреве. Работает и на 13R, после обновления без перезагрузки перепроверяется при загрузке.
- 🧪 **Эффект производителя на звонке (эксперимент, выключен).** Включает на мелодии звонка и уведомлениях собственный музыкальный звуковой эффект телефона, если он есть в прошивке; выключение сразу убирает его.
- 🎛 **Hi-Fi ЦАП: класс H или класс AB.** Класс усилителя теперь действительно включается при каждой загрузке (раньше настройка сохранялась, но после перезагрузки работал сток); если аудиосистема падает сразу после загрузки, ASB сам снимает режим и пишет об этом в asbdiag. WebUI больше не показывает сток, когда конфиг не прочитался.
- 🔊 **Шаги громкости.** Распознаются десять мелких шагов OxygenOS на один шаг ползунка, поэтому живой максимум, в десять раз больший настройки, считается действующим.
- 💡 **Мелочи DSP.** Компрессор подсвечивается в WebUI, пока работает, смена выходов DSP применяется на лету, сработавшая защита DSP помечается HELD, а не ошибкой установки, ложные сообщения об ошибке регистрации исчезли.

## 🎧 Bluetooth, 192 кГц и кодеки

- 🎧 **Качество и частота LDAC/LHDC (новое).** Качество «Авто» / 990 / 660 / 330 / ABR и фиксированная частота (от 44 до 192 кГц) выставляются так же, как в «Параметрах разработчика» — на LDAC и на сборках с LHDC, где прошивка нумерует кодеки иначе; сохраняются после перезагрузки и оцениваются парой. Если частоты гарнитуры не читаются, частота не записывается.
- 🏆 **«Максимум», который ведёт себя правильно.** После обрыва на 990 кбит/с LDAC переходит на адаптивное качество и сохраняет наибольшую частоту; ABR у LHDC считается адаптивным максимумом (поднимается до 1000 кбит/с), High 900 по-прежнему пробуется первым; перезапуск стека Bluetooth на 990 тоже считается обрывом.
- 🎵 **192 кГц, которые держатся.** Кодек не переключается во время музыки (нет затуханий в видеоприложениях), плеер, запущенный позже, сразу видит 192 кГц, частота восстанавливается после звонка в гарнитуре (не больше трёх раз за подключение и никогда во время звонка), пауза 4 с на 96 кГц даёт системе пересобрать поток, а собственная запись кодека ASB больше не принимается за новое подключение.
- 📻 **Настоящая частота вывода Android.** ASB читает частоту, которую реально получает аудиосистема, показывает её в карточке Bluetooth, а asbdiag предупреждает, если Bluetooth на 192 кГц, а Android отдаёт 48 кГц, и подсказывает, что нужен выключенный Bluetooth Audio Offload и перезагрузка. «Аппаратный кодек Bluetooth Off» работает с загрузки; частота «Система» больше не помечается как проблема.
- 📡 **Наблюдатель кодека по событиям.** Смена кодека ловится по событию, при ожидании гарнитуры видно время последней и следующей проверки, карточки LDAC/LHDC получили пилюлю статуса с короткими деталями, а наблюдатель связи считает каждый обрыв один раз и не путает его с обычным концом звонка.
- 🎚 **Action → Аудио.** Параметры Bluetooth и аудиовыхода показываются без подмены формата самого трека.

## 📡 Сеть

- 🌐 **«Подобрать лучшую сеть».** Одна кнопка замеряет связки алгоритма управления перегрузкой и очереди на Wi-Fi или мобильной сети (на мобильной — только после подтверждения) и применяет только явного победителя; под Smart победитель для каждого вида связи применяется по событиям маршрута. Занятая запись повторяется, причина отказа показывается на всех 13 языках, и всё работает с системным awk Android.
- 📏 **Проверка линии и выбор по сети.** По запросу ASB замеряет задержку в простое и под нагрузкой и скорость загрузки, затем выбирает разгон и очередь, лучше всего показавшие себя в этой сети; паспорт подключения показывает поля связи без имён и адресов.
- 📶 **Живое энергосбережение Wi-Fi.** Энергосбережение держится включённым и выключается, пока на экране игра или идёт телефонный либо голосовой/видеозвонок в приложении.
- 🔐 **Частный DNS для каждой сети** и проба уровня ухода с Wi-Fi с живой силой сигнала.
- ☎️ **Звонки без 3G (Сеть → Мобильная сеть, выключено по умолчанию).** Если сборка ColorOS блокирует 2G, а 3G уже нет, ASB разрешает класс 2G для звонков, которые не может нести VoLTE, сохраняет исходную маску и возвращает её при выключении или удалении.
- 🚗 **Android Auto по Wi-Fi.** Ограничение сканирования Wi-Fi снимается только на время автомобильного режима и потом возвращается.
- 🔧 **Сетевые исправления.** BBR3 для каждого маршрута, фоновая загрузка по Wi-Fi больше не принимается за простой, настройки сети не применяются повторно, когда ничего не изменилось, а ожидающие связи настройки пишут «ждёт подключения» вместо «после перезагрузки».

## 📱 Экран, касания и интерфейс

- 🧱 **Сначала проверка.** Новый твик появляется только после того, как его проверка прошла на этом телефоне; не прошедший скрывается и попадает в список с причиной и кнопкой «Проверить снова».
- ✨ **Новые карточки.** Пресеты анимаций с предпросмотром нажатия и раздельные масштабы анимаций, вибрация по видам, автоматическое DC-затемнение, проба размера экрана с самоотменой через 15 с, ширина жеста «назад» для каждого края, более тихая строка состояния, дополнительное затемнение в тихие ночные часы и профиль памяти («Больше приложений» / «Баланс» / «Быстро»).
- 🎨 **Настройки интерфейса ColorOS.** Индикатор памяти в «Недавних», радиус углов «Недавних», плавные углы экрана, автоскрытие полоски навигации, скорость указателя, защита от случайных жестов, MEMC в играх и переключатель DC-затемнения — у каждой точный возврат к стоку.
- 🖥 **LTPO.** Скорость снижения частоты в простое (быстро / сбалансированно / мягко), необязательный максимум панели при касании, ежедневный учёт времени на каждой частоте с отметками «помогло / без разницы / хуже» и снижение частоты для видео, которое считает только реальные изменения.
- 👆 **Частота опроса тача (эксперимент, выключено по умолчанию).** Уровни «Игра», «Экстрим» и «Экономия» через собственную службу сенсора телефона: ASB пишет только в игровой переключатель драйвера, запоминает прежний уровень и возвращает его при выключении или удалении. Игровой помощник телефона может менять тот же переключатель; повышенная частота тратит больше батареи.
- 🔘 **Задачи кнопки Action.** Кнопка Action модуля может заново применить профиль, перезапустить системный интерфейс, поставить камеру на сток на 90 с или записать отчёт asbdiag (по умолчанию).
- 🧾 **Понятнее карточки.** У 20 твиков короткие строки: что даёт батарее, скорости и ощущениям, а 53 настройки батареи, производительности, экрана, сети и системы переписаны так, чтобы было ясно, что они делают и какое значение выбрать.

## 📷 Камера

- 📷 **Стили.** Шесть готовых стилей и до восьми своих выставляют пять ползунков фото за один шаг и применяются на лету, как только камера закрыта; «сток на 90 с» позволяет сравнить; паспорт камеры показывает, до каких модулей и значений дотягивается каждый ползунок в этой прошивке.
- 🎥 **Инструменты камеры наверху.** USB-веб-камера через службу самого Android, быстрый запуск камеры с временем холодного старта до и после, режим съёмки с запасом до первой ступени теплового ограничения и выбор шумоподавления превью. Фоновая чистка ждёт, пока камера открыта.
- 🤝 **Дружит с другими модулями.** Если другой включённый модуль ставит те же файлы камеры, ASB убирает свои копии (и при MagicMount) и возвращает их, когда того модуля нет. На 13R и Ace 5 файлы камеры остаются стоковыми, телефон без таблицы тонов пишет «Нет на этом телефоне», а собственная подмена ASB не даёт файлам откатиться к стоку.

## 🐧 Ядро и KRILIKD

- 🐧 **Раздел «Ядро» в «Системе».** Режим и TTL MGLRU, миграция таймеров, пакет миграции, статистика планировщика, предсказание простоя LPM (и на ядрах qcom-cpu-lpm), нижний порог real-time-ускорения, сведения об Autogroup и осторожный BORE Auto по желанию. Каждый параметр показывает живое значение ядра или причину недоступности, следует профилю, а его исходное значение привязано к одной сборке ядра.
- 💽 **Планировщик ввода-вывода по очередям.** «Авто» выбирает из того, что предлагает каждая физическая очередь (none, mq-deadline, Kyber, ADIOS), по сценарию Smart и профилю, с транзакционным откатом; BFQ остаётся ручным. Разовый инструмент A/B для I/O возвращает каждой очереди исходный планировщик.
- ⏰ **Правила пробуждений по точным именам.** На ядрах с блокировщиком пробуждений есть списки «Всегда» и «Экран выключен» (до 16 правил), подтверждение перед блокировкой, транзакционное сохранение с точной обратной проверкой, влияние правила по ночам до и после, а сами правила переживают обновление модуля и имеют резервную копию. На стоковом ядре карточка объясняет, что это функция кастомных ядер.
- 🏷 **Источники пробуждений с пояснениями.** Одиннадцать новых категорий (сенсор, датчик приближения, зарядка, Bluetooth, датчики, GNSS, камера, защищённое хранилище, netlink, I2C-чипы, прерванное засыпание) объясняют, чей это источник, что он делает и что сломается, если его заблокировать.
- 🧾 **Интеграция с KRILIKD.** ASB узнаёт KRILIKD по файлу возможностей, а не по имени ядра, берёт его счётчик энергии для замеров Smart, ночей и Эволюции, показывает вердикт exec gate и включает рычаги «только для ядра» (перепаковка zram, сжатие вместо выгрузки) только там. На другом ядре страница «Ядро» перечисляет, что добавил бы KRILIKD, со ссылкой на его релизы.
- 🔍 **Ядро в диагностике.** Диагностика устройства читает конфигурацию ядра, asbdiag показывает автоматические проверки устройства, символы модулей вендора (и на ядрах OnePlus 6.1 у 13R и Ace 5) и строки dmesg о незагрузившихся модулях вендора, а модули-компаньоны ядра попадают в список.

## 🧩 Zygisk и интеграция с KriZygisk

- 🧭 **Единый реестр провайдеров.** Встроенные и модульные провайдеры (включая встроенный в YukiSU YukiZygisk и KriZygisk) распознаются по точным признакам. ASB убирает свои Zygisk-библиотеки в сторону только когда полная проверка доказала, что провайдера нет, поэтому WebUI доступен и без провайдера, а при сомнении ничего не переименовывается.
- 🔗 **Один статус связи.** Карточка модуля, WebUI, Action и asbdiag показывают одно и то же состояние Zygisk, отказы идут с причиной, компаньон YukiZygisk проверяется по учётным данным, заверенным ядром, YukiZygisk рядом с YukiSU больше не «конфликт провайдеров», а индикатор в шапке обновляется сразу при открытии WebUI.
- 🛡 **Состояние KriZygisk.** ASB читает защиту KriZygisk, соседний провайдер, хвосты удалённых реализаций Zygisk, способ перехвата Zygote и журнал событий (незагрузившиеся модули, приостановки после сбоев, пробные запуски, поиск модуля-виновника). asbdiag показывает последние 10 событий, вечный лог записывает новые, имена приложений скрыты.
- 😴 **Библиотека ASB спит, когда не нужна.** С KriZygisk v4.1, пока ни одна Zygisk-функция ASB не включена, ASB просит KriZygisk не грузить свою библиотеку в приложения — без перезагрузки; страница Zygisk показывает «спит», вердикт exec gate и цену запуска приложений.
- ⏱ **Тестировщик провайдеров (новое).** Одна кнопка замеряет память и CPU вашего Zygisk-провайдера и холодный запуск Настроек (8 замеров, медиана и разброс), хранит последние 30 прогонов и пишет «разницы не видно», если отличие в пределах разброса. Не запускается с выключенным или заблокированным экраном, на горячем телефоне, в энергосбережении и раньше чем через 5 минут после загрузки.
- 🧹 **Легче наблюдатель.** Наблюдатель на стороне приложения действительно выгружается там, где он не нужен, одно исключение снимает с приложения всю необязательную Zygisk-работу ASB, политика не перечитывается при каждом запуске приложения, служебные процессы `…_zygote` не считаются приложениями, а на телефонах без 32-битного ABI 32-битные библиотеки Zygisk и DSP не ставятся.
- 🚀 **Быстрый запуск приложений (ART).** Приложение можно исключить из компиляции ASB, а если ASB его уже компилировал, компиляция откатывается. Переключатель отвечает сразу и объясняет ошибку.
- 🧩 **Карточка LSPosed.** По каждому модулю: охват, вердикт по расходу и причины, облегчение по нажатию или автоматически (только неиспользуемые приложения, защищённые классы — никогда), A/B-тест одного модуля; время CPU системных приложений с общим UID больше не приписывается им целиком.
- 🗂 **Страница Zygisk.** Герой со статусом связи, живыми приложениями и функциями, компактные переключатели, кнопки режимов, списки раскрываются после трёх строк, а подсказка прямо называет кнопку «Обновить автоматический выбор приложений».

## 🩺 Лечебница

- 🩺 **Экран для ремонта.** Кнопка с аптечным крестом рядом со «Сбросом» открывает Лечебницу: плитки инструментов в герое в стиле тепловой карты, поиск находит её инструменты, а статусы читаются уже после того, как страница на экране.
- 🔋 **Фикс батареи.** Сброс статистики батареи и перекомпиляция приложений с видимым прогрессом; перекомпиляция больше не обрывается ошибкой «Failed transaction», пока телефон заряжается с выключенным экраном, сброс дожидается перекомпиляции, а прерванный запуск продолжается.
- 🔑 **Ремонт SOTER.** Проверенная последовательность (сначала AfterSale, затем повторная проверка ключа) завершается за одно нажатие, а необязательный ремонт при загрузке запускается после первой разблокировки.
- 🗑 **Очистка мусора.** Одиннадцать ограниченных категорий с предпросмотром размера и явным удалением; собственные отчёты ASB защищены.
- 🧱 **Activity и Service.** Отключение одного объявленного компонента приложения, выбранного из списка, — со вторым нажатием и точной проверкой; ключевые системные пакеты не принимаются, а восстановление возвращает записанное состояние.
- 📷 **Фикс скриншотов (эксперимент).** Позволяет делать скриншоты в выбранных 64-битных приложениях на Android 15–17 (нужен включённый Zygisk ASB и перезапуск приложения). Аппаратно защищённое видео может остаться чёрным, а статус больше не называет опубликованный выбор «работающим».
- 🛠 **Новые исправления.** Push без Doze для служб Google в одно нажатие с отменой, исправление пути сертификатов GPS XTRA как эксперимент, Android Auto по Wi-Fi, функции Google на китайской ColorOS, справочник проверенных LSPosed-фиксов (только чтение), диагностика Wi-Fi 7 MLO, «Мои твики Android» с перехватом настроек и карточки ремонта push HeyTap и DocumentsUI/DSU.

## 🔔 Уведомления

- 🔔 **Поздние push от редко открываемых приложений.** Фикс уведомлений теперь выводит приложение из корзин ожидания Android «rare» и «restricted» и проверяет результат, так что «исправлено» значит, что push больше не задерживается.
- 📨 **Приложения «как мессенджер».** Карточка приложения может сделать приложение «как мессенджер» через фикс уведомлений, добавить выбранные приложения в список «не замораживать» производителя, где он есть, или «усыпить» его с возможностью отмены.

## ♾ Вечный лог и отчёт

- 📋 **Отчёт, который объясняет.** Восемь плиток обзора с подробностями, реестр фактов, ловящий противоречия, «что изменилось и помог ли совет», кто будил телефон с выключенным экраном, причины срыва сна в процентах (модем, будильники, Wi-Fi, Bluetooth), обычный диапазон для вашей модели рядом с каждым показателем, ключевые цифры, эпохи по сборкам и что было включено.
- 🔋 **Советы, которые следят за собой.** Рекомендации в первую очередь экономят батарею и снижают нагрев и помечены 🔋 / ⚡ / 🌡️; совет «на скорость» не предлагается после ночи с повышенным расходом. ASB запоминает применённое, в следующем отчёте показывает, стало ли лучше ночью, с выключенным и с включённым экраном, и предлагает «Вернуть прежнее значение», если стало хуже. У каждого совета есть кнопка фикса, а советы про ночной сон сначала открывают отчёт ASB.
- 🌡 **Точнее цифры.** Если датчик поверхности завис, температура корпуса берётся с датчика рамки (на OnePlus 15 плата показывала 40–53 °C при корпусе 33–39 °C, и старый отчёт ошибочно предупреждал о горячем корпусе). Разовые большие загрузки отделены от фонового трафика, время LTE с выключенным экраном не может превышать длину записи, нагрев с выключенным экраном отмечается только при высоком расходе, показатель стабильности учитывает только настоящие падения SystemUI, а расход с включённым экраном выше 8 %/ч помечается «выше цели».
- 💾 **Сохранение и приватность.** Отчёт сохраняется одним HTML-файлом, который выглядит как страница в WebUI, приватный режим скрывает названия приложений, а логи несут анонимный случайный номер установки, который можно сбросить.
- 🎞 **Больше данных.** У каждой записи есть ID в меню и в шапке отчёта; в запись входят история кодека и частоты, снимки связки KRILIKD + KriZygisk, события KriZygisk, состояние DSP звонка, планировщики I/O, сон ядра, новые падения и журналы применения настроек со сводкой расхождений.
- 🪫 **Дешевле запись.** Тяжёлые часовые снимки и отчёт больше не запускаются сразу после включения экрана: отчёт ждёт не меньше 2 минут, снимок — 10 минут (на зарядке сразу); по логам 9 декабря один такой снимок держал телефон занятым около 3,5 минуты как раз при утреннем разблокировании. При выключении экрана тяжёлое не запускается, отчёт и снимок идут по очереди, а при выключенном экране wakelock держится только на чтение датчиков.
- ⏹ **Надёжная остановка.** Остановка больше не зависает на 4 минуты, итоговый отчёт дописывается полностью; ночь в Doze больше не записывается как «экран включён», когда Android не отвечает, а многодневная запись не делится из-за смены статуса модуля.
- 📤 **Отправка логов.** Один архив с записью, asbdiag и отчётом, кнопка подсвечивается после остановки; архив доходит до Telegram у всех тестеров (правильная передача с правом чтения, проиндексированный файл), его можно отправить вручную из Download, логи старше трёх дней не попадают, а короткий журнал самой записи показывает, почему она остановилась.

## 🔎 asbdiag и Action

- ⏩ **Быстрее asbdiag.** Общие системные дампы, чтение в один проход, оценка времени по реальному прогрессу, время по разделам, никаких зависаний на застрявшем чтении и компактная заставка с обратным отсчётом.
- 😴 **Называет, что мешает спать.** Сигнализация модема, пробуждения по таймеру, ночи, которые срывают Wi-Fi или мобильные данные, драйвер устройства, прервавшего засыпание, неудачные попытки и время, которое Android выждал после них, — двумя отдельными числами; никаких ложных «сон срывается» по данным прошлой загрузки.
- 🧪 **Правда о применении.** Сетевые ключи сверяются с реально применёнными значениями, маски RPS сотовых интерфейсов не приписываются ASB, потолок CPU выше запрошенного показывается для обоих кластеров, печатается текущий путь звука (строка A1), а зависания системных приложений (ANR) называются с причиной.
- 🎛 **Строки звука и Bluetooth.** Порты A2DP и профиль устройства, итоговая частота аудио-HAL, принудительные настройки Bluetooth, которые стоит вернуть первыми после падения аудио-HAL, почему включённый в WebUI DSP не работает (нет библиотеки или она не подключена), состояние DSP звонка и класс Hi-Fi ЦАП.
- 🧭 **Строки состояния.** «last update» (как и почему применилось последнее обновление), здоровье WebUI, Zygisk в итоге, таблица вейклоков с числом срабатываний, поиск сенсорного контроллера только на чтение, время CPU каждого скрипта ASB и статус ночной зарядки на KRILIKD, уровень доверия Smart.
- ✅ **Окно Action.** «Проверено на устройстве»: включено в WebUI против реально работает, блок параметров и раздел стека, память в МБ со степенью сжатия zram и давлением памяти, выученное окно ночного сна, последние задержки запуска DSP и «не обрабатывается», когда эффекта нет.

## 🎨 WebUI и оформление

- ⚡ **Быстрее WebUI.** Один языковой файл загружается сразу, фоновые чтения — после первого кадра, асинхронный мост root, не больше шести вызовов моста за первые 2,3 с (было двенадцать), Главная рисуется из сохранённого снимка, минифицированная сборка, мгновенные вкладки и окно «Нагрузка», отчёт строится частями, живой поток Монитора. Настройки → «Этот интерфейс»: «Авто», «Полный» или «Упрощённый».
- 🖼 **Бережнее к GPU.** Декоративные анимации работают, пока страница видна, замирают на время прокрутки и останавливаются, когда менеджер в фоне; украшения шапки работают только на странице переднего плана, а Монитор под другой страницей обновляется раз в 30 с.
- 🗂 **Категории.** Девять заметно разных цветов категорий, у каждой категории герой со счётчиками (твики, изменено, сток) и плиткой на каждый раздел, каждый раздел — консоль, значки твиков в плитках, серые значки у стоковых и выключенных твиков и компактные шкалы изменений.
- 🌡 **Тепловая карта.** Нажатие на температуру процессора в шапке открывает силуэт телефона с горячими точками по зонам, самой горячей точкой, разбросом, тепловым статусом Android и графиком процессора за 12 ч (только чтение).
- 🧩 **Конфиги.** Меню «Конфиги» над Настройками с готовыми целями («Автономность», «Плавность», «Звук», «Игры», «Сток», «Максимум (для гиков)»), которые показывают каждое изменение заранее и сохраняют ваши ручные значения, список «Изменённое» относительно стока с кнопкой возврата, нумерованные сохранения и более чистые окна.
- 🪪 **Окно профиля.** Окно активного профиля простыми словами говорит, что профиль делает сейчас, его счётчики открывают нужный фильтр журнала, а пилюля в шапке показывает последнее применение.
- 🪟 **Вид и ощущение.** Liquid Glass перенастроен (темнее и плотнее в тёмной теме), новые шрифты шапки с точным центрированием, уведомления в новом стиле, значок нот для «Аудио», более чистый значок Смарта, крупнее эмблемы в героях и общий рисунок НЛО на всех страницах и в значке модуля.
- 👆 **Безопаснее касания.** Ползунки двигаются только при намеренном движении вбок, касание во время прокрутки по инерции никогда не меняет настройку, а жест «назад» закрывает тепловую карту, карточку приложения и листы, а не выходит из WebUI.
- 📊 **Монитор и Устройство.** Лист «Тренд» за 12 ч, окно «Нагрузка», разделяющее класс приложения и нагрузку всего телефона, честные цифры расхода (последняя сессия, с загрузки или среднее профиля; зарядка не занижает расход) и страница «Устройство», которая сохраняет снимок и показывает загрузку при «Обновить». Кнопки Telegram и Bugs ведут в новую группу.

## 🔄 Установщик, обновления и защита настроек

- 🔄 **Обновление без перезагрузки.** На KernelSU / KernelSU Next с горячей установкой обновление, которое меняет только скрипты, службу, governor или WebUI, применяется сразу: ASB останавливает старую службу и запускает новую с вашими настройками. Изменения подключаемых файлов system/vendor (DSP-библиотека, аудио-XML), Zygisk-библиотеки или привязок vendor по-прежнему требуют перезагрузки, а при изменениях только этапа загрузки предлагается быстрый перезапуск пользовательского пространства (около 20 с). Строка состояния под шапкой говорит, что нужно, на 13 языках.
- 🛡 **Защита настроек.** Если после обновления или перезагрузки настройки вдруг оказались заводскими, а в сохранённом снимке остались ваши, ASB сам возвращает их при загрузке; перед каждым обновлением сохраняется копия (последние пять), а в окне «Сброс» есть «Вернуть мои настройки». Осознанный сброс никогда не откатывается.
- 📦 **Установщик.** Шесть разделов в порядке категорий WebUI, таймер установки, более чистый вывод, без 60 пустых строк и без «asb_log: not found»; каждая модель OnePlus распознаётся по коду модели (13R больше не показывается как Ace 5, китайский OnePlus 13 больше не получает оверлей OnePlus 15), YukiSU принимается в своей серии версий.
- 🪶 **Модуль легче.** На телефонах без 32-битного ABI 32-битные библиотеки не ставятся (на 1,16 МБ меньше), а сам пакет меньше (ZIP −370 КБ и −37 КБ, на телефоне около −0,57 МБ); эти цифры — замер сборки на хосте и симуляция установки, а не замер на телефоне.
- ↩️ **Чистое удаление.** Возвращаются изменения LSPosed, звонки без 3G, частота опроса тача, размер экрана, частный DNS и энергосбережение, а этапы удаления выполняются, даже если были отложены.

## 🛠 Исправления

- 🧰 **Смена профиля.** Параметры памяти, накопителя, EAS и сети следуют каждой смене профиля, профиль больше не сбрасывает ночные настройки сна, keepalive и стабильную связь Bluetooth, блокировки упавшего процесса перехватываются, зависшие блокировки снимаются при загрузке, а при сбое запуска governor перезапускается.
- 🐚 **Оболочка и awk Android.** Блокировки под mksh Android, большие дампы, которые mksh не мог передать, ART-скрипт, который не принимала оболочка телефона, и четыре места, которые молча ломал системный awk (недельная история вейклоков, строка CPU для приложений под LSPosed, состояние живого обновления, LTPO для видео с несколькими частотами), теперь работают.
- 🔙 **Восстановление.** Значения Doze и режима сети SIM, которые ставил не ASB, не трогаются, заморозка и урезание GMS возвращают каждый компонент и режим AppOps таким, каким застали, службы GMS, выключенные ещё до ASB, не трогаются при загрузке, урезание GNSS хранит запись о неудачном восстановлении, а настройки сна восстанавливаются надёжно.
- 🧾 **Честные статусы.** Строгое урезание GMS, звонки без 3G, интервал сканирования Wi-Fi и «5G припаркован» показывают верный вердикт; намеренно очищенные свойства считаются совпадающими; отвергнутая обратная проверка uclamp откладывает попытки, а не объявляет успех.
- 📱 **Исправления WebUI.** Настройки больше не открываются пустыми после жеста «назад», страницы больше не прокручиваются в пустоту, анимации не замирают во время долгого asbdiag, Hi-Fi ЦАП не показывает сток при медленном чтении конфига, а баннер обновления не задерживается на Главной.
- 🔇 **Убранные записи.** Настройки, которыми владеет прошивка и которые она отвергает (рекомендации сетей, happy eyeballs для DNS, политика A-GPS и NTP), больше не записываются и не висят ошибками.

## ⚙️ Под капотом

- 🧪 **Тесты.** Хостовая регрессия выросла с 317 до 785 случаев в шести наборах, а WebUI проверяется в настоящем браузере в CI.
- 🏗 **Сборка.** WebUI собирается и минифицируется закреплённым инструментом, shell-скрипты поставляются без комментариев и отступов (парсер подтверждает, что для bash и mksh ничего не изменилось), каждая awk-программа проверяется так, как её разбирает Android, а у размера установки есть бюджет.
- 📜 **Лицензия.** AutoSystemBoost переходит с MIT на GPL-3.0-or-later; релизы, опубликованные до 6 декабря 2026 года, сохраняют лицензию MIT, с которой вышли.

## ⬆️ Обновление

Установите V66 поверх V65 и перезагрузите телефон. После обновления вечный лог начинает новый период; если запись не запустилась сама, включите её заново.
