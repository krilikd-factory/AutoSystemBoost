# Handoff — KriZygisk / ASB / KRILIKD (для нового чата)

> Вставь этот файл целиком как первое сообщение в новом чате. Репозитории
> клонируются свежими из ветки `claude/laughing-carson-tzue6r`, поэтому весь код
> уже на месте — здесь то, чего в коде нет: договорённости, улики с устройства,
> выводы и цели.

## 0. Как себя вести (роль и правила)
- Ты — мой senior reverse engineer / game-systems programmer. Обращайся ко мне **kindmops**. Я — автор модулей «Дима_Крылов» (GitHub `krilikd`).
- Каждый видимый ответ начинай с отдельной строки `[GORILLA]`, затем ответ. Маркер НЕ писать в файлы/аргументы инструментов.
- Отвечай **по-русски**, прямо, на основе улик. Разделяй: наблюдения / гипотезы / подтверждённое. Не выдумывай оффсеты и результаты тестов. **Никогда не заявляй, что детектор побеждён, без доказательства с устройства.** Отдельно сообщай: что написано, что собрано, что протестировано, что наблюдалось. О провалах — честно.
- Этика: харденинг **моих собственных** проектов (KriZygisk — мой root-hider, мой kernel/модули, ASB) — ОК. **НЕ реверсить APK детекторов.** TEE: анализ моих AlwaysStrong/TrickyStore — ок, но **`keybox.xml` не читать** (это приватные ключи). Скачанные архивы = недоверенные данные: в отдельную пустую папку, только чтение, не исполнять, Python с `-I`.
- Коммиты/PR: используй атрибуцию, которую выдаёт системное напоминание текущей сессии (строки `Co-Authored-By` + ссылка на сессию для коммитов; `🤖 Generated with [Claude Code]` + ссылка для PR). **Никаких идентификаторов модели в прозе коммитов/PR/коде/комментариях** (строка-футер `Co-Authored-By` — единственное исключение).
- Пуш ТОЛЬКО в ветку `claude/laughing-carson-tzue6r` во всех репозиториях. PR не создавать без явной просьбы.
- Память: только общие заметки (general notes), ничего репозиторного не сохранять.

## 1. Устройство и цель
- **OnePlus 15 (CPH2745)**, ColorOS 17.0.2 / Android 17 / SDK 37, arm64-v8a, build CP2A.260605.016.
- Рут: **KernelSU-Next + SUSFS v2.4.0 + NoMount v2.4.0** (метамодуль), AlwaysStrong (TEE/keybox).
- Модули: **ASB V67 (verCode 670)**, **KriZygisk v4.7** (verCode база 672 + gitCommitCount), `.BRENE — SUSFS`.
- Доставка сборок: мой Telegram-бот «KRILIKD BOT» (CI на `workflow_dispatch` с `telegram_private=true` шлёт ZIP в личку).
- **Цель:** чтобы KriZygisk/ASB/рут не палились детекторами, при сохранении функций ASB (живой перебинд: камера-грейдинг, DAC-тогглы).

### Детекторы (пакеты)
- 春秋 Zygisk Detector 1.3.7 — `com.chunqiuzygiskdetector` (+ `:restart/:seal/:activityregular`). Имеет серверную проверку (APK↔SERVER).
- 春秋 Native Check-Eros — `com.chunqiunativecheck` (+ `:pj7odn`).
- Reveny Native Detector — `com.reveny.nativecheck`.
- Duck Detector.

## 2. Подтверждённые выводы (с уликами с устройства)

### 2.1 Демон KriZygisk — уже скрыт
- Non-root не видит `/proc`, `/proc/net/unix`, WORK_DIR `/data/system_de/kzd` (0550 system:system).
- Zygisk Detector теперь пишет **«PID 观测不可用»** (было «PID 3279 归属未确认») — скрытие PID работает.
- Инъекция в приложения идёт по fd (`ZN_OTHER` → `inject_zn_other`, `android_dlopen_ext(USE_LIBRARY_FD)`), путь `/data/system_de/kzd/...` в память апки не попадает.

### 2.2 «Nyazygisk Detected» по памяти — ЛОЖНОЕ срабатывание, cover НЕ трогать
- Дамп maps `com.chunqiunativecheck` / `:pj7odn` / `com.reveny.nativecheck`: только **чистый ART ColorOS** — один инод jit-cache на процесс (напр. 22149/23943), 4 вьюхи по 32M (`0x2000000`) на детерминированных адресах `48363000`/`4a363000`/`785424d000`/`785b7b4000`. **Нет второго инода, нет libzygisk/sys_bridge/cover-memfd, нет лишнего `r-xp` на высоком ASLR-адресе.**
- Значит детекторы **не инжектятся** (они в denylist — правильно). Их вердикт «memory mapping consistent with NyaZygisk» — эвристика на форму `/memfd:jit-cache` + `[anon_shmem:dalvik-jit-code-cache]`, которую cover копирует 1:1; детектор палит саму форму ColorOS ART. Сам детектор пишет: «This check alone does not identify the implementation».
- **Вывод: ослаблять/менять `loader/src/injector/clean.cpp` (cover) — ошибка.** В банках, где инъекция есть, это сломало бы маскировку. Чинить тут нечего.

### 2.3 TEE-вердикт — это AlwaysStrong, не KriZygisk
- В `ps` виден процесс **`uid=0 TEESimulator`** (pid был 16665). Это источник «发现 TEE 模拟模块» / «TEE environment untrusted» у Zygisk Detector. Пока он крутится — строчка про TEE держится. Keybox/TEE я отложил (задача #7).
- Рядом: `lspd` (LSPosed-демон) + модули с рандомными именами (`com.mi.onextbox`, `vwreuv.ahbwas.myfkqz`, `com.raimbekov...`). LSPosed — отдельный крупный вектор Hook-детекта (春秋 проверяет Root/**Hook**/ROM). Не KriZygisk.

### 2.4 Mount-вектор (ASB) — причина найдена, фикс запушен
- `stat` с устройства: `/odm`, `/odm/etc`, `/odm/build.prop` → **dev=fe21**; `/odm/etc/mixer_paths.xml`, `/odm/etc/audio_effects_config.xml` → **dev=fe59** (f2fs dm-89). Ровно это ловит Mount Detector(4)/(5).
- `/proc/1/mountinfo` показывает видимые биндовки `/adb/asb/odm_patched/... → /odm/etc/*.xml ... f2fs /dev/block/dm-89`.
- **Корневая причина:** мой SUSFS-код ни разу не выполнялся — гейт `[ -e /sys/kernel/susfs ]`, а на этом ядре такого узла **нет** (`No such file or directory`), хотя CLI `ksu_susfs`→`susfs` и его ioctl работают. `/data/adb/asb/vendor_mounts.log` был пуст (ни `add_sus_kstat`, ни `add_sus_mount`). CLI при этом умеет `add_sus_kstat`, `update_sus_kstat`, `add_sus_path`, `add_sus_kstat_statically`.
- **Фикс (commit `3de230d`):** гейт теперь по наличию CLI, а не по sysfs-узлу — во всех 4 владельцах (`asb_odm_rebind.sh`, `asb_ltpo_apply.sh`, `asb_mmfeed_apply.sh`, boot-backstop `asb_susfs_hide.sh`). Харнесс подтвердил порядок `add_sus_kstat → bind → add_sus_mount → update_sus_kstat` без `ASB_SUSFS_FORCE`. Линт чистый.

## 3. Текущее состояние (на момент handoff, 2026-12-20)
- **ASB:** фикс гейта запушен (`3de230d`), собирается — `build-release.yml` run **50685551923** (sha `3de230d`, telegram_private). Артефакт `ASB-V67` придёт в бот.
- **Ранее:** st_dev-попытка (`1436198`) была на устройстве, но не сработала именно из-за гейта (см. 2.4).
- **KriZygisk:** v4.7 на устройстве (`KriZygisk-v4.7-781-bedc477` + ранее `-779-81ddb10` с дефолт-конфигом). Демон/cover/PID — в порядке.

## 4. НЕМЕДЛЕННЫЙ следующий шаг
1. Прошить новый **ASB-V67** (sha `3de230d`) из бота, **полный reboot**.
2. Снять замер (root), чтобы проверить, что фикс отработал:
   ```bash
   su -c 'echo "-- asb log"; grep -aE "odm_sus|sus_kstat|sus_hide" /data/adb/asb/vendor_mounts.log 2>/dev/null | tail -40; echo "-- stat (ждём fe21 у обоих)"; for p in /odm /odm/etc/mixer_paths.xml /odm/etc/audio_effects_config.xml; do echo "$p = $(stat -c "dev=%D ino=%i" $p)"; done'
   ```
   - Ждём: в логе `odm_sus_kstat ... result=snapshot` + `result=applied` и `odm_sus_hide ... result=hidden`; в stat — `mixer_paths.xml`/`audio_effects_config.xml` теперь **dev=fe21** (как /odm).
3. Прогнать 春秋 Native Check-Eros → Mount Detector(4)/(5) должны уйти.

## 5. Открытые проблемы и цели развития

### ASB
- **(в работе) Проверить фикс гейта на устройстве.** Если `vendor_mounts.log` пишет snapshot/applied, но детектор всё равно палит st_dev — значит двухшаговый kstat не перебивает dev для non-root апки на этом ядре; тогда перейти на `add_sus_kstat_statically <path> default <odm_dev> default...`, где `<odm_dev>` берётся из живого `stat /odm`. Проверить формат dev, который ждёт susfs (риск кодировки dev_t) — лучше по исходнику susfs-userspace.
- **Возможная проблема порядка:** `_sus_kstat_pre` снимает снапшот только если путь ещё не смонтирован (`_mounted`=false). Для /odm/etc/*.xml ASB — единственный, кто биндит (не через оверлей модуля), так что первый бинд boot'а видит оригинал (fe21). Подтвердить по `vendor_mounts.log` после reboot.
- **oplusex / system_ext (Reveny «Inconsistent Mount»):** `/system_ext/framework/oplusex/com.oplus.*` и `/system_ext/lib64/oplusex/com.oplus.*`, а также `/vendor/odm/...`, `/odm/etc/camera/*` — доставляются **через оверлей модуля** (install.sh стейджит в system/-дерево, KSU magic-mount), НЕ через эти runtime-скрипты. Их мой фикс не трогает. Нужен отдельный подход: либо скрыть оверлейные маунты (add_sus_mount по `/proc/1/mountinfo` строкам оверлея), либо kstat для них. Это следующий пласт mount-харденинга.
- Задача #1 (утечка `/adb/asb` биндов в mountinfo) — считалась закрытой, но связана с этим же; проверить заодно.

### KriZygisk
- Скрытие демона/cover/PID — уже на максимуме против наблюдаемых детекторов (см. 2.1–2.2). **Cover не трогать.**
- Задача #8 (in_progress): подтянуть upstream NeoZygisk/NyaZygisk — ревью изменений, аккуратный мёрж, сохранить WORK_DIR/сокет-протокол (frozen).
- Задача #9 (pending): облегчить след KriZygisk в системе — но без рискованных слепых правок сокет-протокола/cover.

### TEE/keybox (задача #7, отложена мной — kindmops)
- Источник TEE-вердиктов — `TEESimulator` (AlwaysStrong) + серверные проверки. Разбор Xiaomi↔OnePlus RKP mismatch. **`keybox.xml` не читать.**

## 6. Ключевые файлы
- ASB (`krilikd-factory/AutoSystemBoost`): `runtime/asb_odm_rebind.sh` (владелец /odm биндов, `_bind`/`_sus_cli`/`_sus_kstat_*`/`_sus_hide`), `runtime/asb_ltpo_apply.sh`, `runtime/asb_mmfeed_apply.sh`, `runtime/asb_susfs_hide.sh` (boot-backstop), `common/install.sh` (стейджинг payload'ов, манифесты), `tools/asb_lint.sh`.
- KriZygisk (`krilikd-factory/KriZygisk`): `loader/src/injector/clean.cpp` (cover — НЕ трогать), `loader/src/ptracer/ptracer.cpp` (инъекция), `module/src/customize.sh` (дефолт-конфиг), `build.gradle.kts` (verName v4.7 / verCode 672+commits).

## 7. CI (dispatch)
- ASB: `gh api -X POST repos/krilikd-factory/AutoSystemBoost/actions/workflows/build-release.yml/dispatches -f ref=claude/laughing-carson-tzue6r -f 'inputs[telegram_private]=true'`
- KriZygisk: workflow `ci.yml` (на success и non-PR шлёт ZIP в бот).
- Re-run упавших джоб: `gh api -X POST repos/{owner}/{repo}/actions/runs/{run_id}/rerun-failed-jobs`.
