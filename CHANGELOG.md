# AutoSystemBoost — V67 Release Notes

<p align="center">
  <img src="https://img.shields.io/badge/Release-V67-16a34a?style=for-the-badge" alt="Release V67">
  <img src="https://img.shields.io/badge/Previous-V66-6b7280?style=for-the-badge" alt="Previous V66">
  <img src="https://img.shields.io/badge/versionCode-670-0ea5e9?style=for-the-badge" alt="versionCode 670">
</p>

<p align="center">
  <img src="https://img.shields.io/badge/OnePlus%2015%20%2F%2015R-canoe-ef4444?style=flat-square" alt="OnePlus 15 and 15R">
  <img src="https://img.shields.io/badge/OnePlus%2013%20%2F%2013R-sun-f59e0b?style=flat-square" alt="OnePlus 13 and 13R">
  <img src="https://img.shields.io/badge/OnePlus%2012-pineapple-eab308?style=flat-square" alt="OnePlus 12">
  <img src="https://img.shields.io/badge/Ace%205%20%2F%20Ace%206-SM8650%20%2F%20SM8750-14b8a6?style=flat-square" alt="Ace 5 and Ace 6">
  <img src="https://img.shields.io/badge/Every%20OnePlus-by%20model%20code-64748b?style=flat-square" alt="Every OnePlus by model code">
</p>

> **V66 taught ASB to act on what it measured. V67 makes it cheaper to run, fairer in its conclusions and safer for your apps.** Most changes come from the logs users sent to the bot: Smart learns the real night and morning, the lab stops judging a trial by noise, ASB's own background work starts far fewer processes, and apps see the phone's stock audio files again. The Infirmary gained a launch fix for banking apps, a one-tap SOTER repair and a rebuilt screenshot fix.

> Battery life still depends on screen time, signal, apps, Bluetooth and temperature. V67 shows what it measured, on which phone and for how long; it never turns a correlation into a battery percentage.

---

## V66 → V67 at a glance

| Area | V66 | V67 |
|---|---|---|
| Smart | V8 | **V9**: learns late sleepers and short mornings, only real games in the game table |
| Five-minute Smart authority check | about 280 processes | **about 45** |
| Infirmary | repairs in one screen | plus **launch fix**, **one-tap SOTER repair**, app picker with search |
| Audio files seen by apps | replaced by ASB | **stock**; only the system audio processes read ASB's |
| Kernels with FAIR | not known to ASB | Smart sets the cost of moving a task, with its own section on the Device page |
| Root managers | KernelSU family | plus **SukiSU Nova, SukiSU Ultra, ReSukiSU** |
| WebUI | plain wait screens and category icons | a scene for every wait, an engraved **seal** for every category |
| Host regression | 785 cases | **889 cases** |
| `versionCode` | 660 | **670** |

---

## 🧠 Smart V9

- 🌙 **Your night, not an average one.** Falling asleep between 5 and 9 in the morning counts as a night, a night with some phone use is judged by its longest quiet stretch, and a reboot no longer erases it. A phone lying on a desk in the morning is not a sleeping owner.
- ⏰ **The real morning.** If you pick the phone up in short visits, the first one counts as waking up. Evening glances are no longer recorded as night checks.
- 🎮 **Only games are games.** Messengers, browsers, shops and keyboards stay out of the game table, and old empty records are removed.
- 📅 **Unusual day, counted once.** A phone cooling down no longer makes a day unusual, and each day is counted a single time.
- 🧩 **LSPosed modules are left alone.** Apps that are LSPosed modules are never moved to a restricted bucket or trimmed from Doze exceptions; those limited earlier are given back.
- 🔥 **Cooling calibrated per model.** CPU sensors read differently on each phone, so the sustained-heat threshold follows the model. A phone that stays hot holds one ceiling instead of sinking step by step.
- ▶️ **Full-screen video.** A video without touches is no longer taken for an idle screen.

## 🧬 Evolution engine

- ⚖️ **No verdict from noise.** A trial is rejected for cost, jank or heat only when the difference is larger than the spread of its own measurements; otherwise it goes on.
- 📼 **Works beside the Infinite Log.** Pairs are collected while the log records, and an accuracy check continues after a reboot from where it stopped.
- 💬 **Says why.** When a trial does not run, the page names the reason: no candidate, a short window, or not measurable on this phone.

## 🔋 Less work in the background

- 🪶 **Fewer processes.** Smart, background limits, the ART pass, touch refresh rate, bad Wi-Fi and "5G only when needed" read files in the shell itself and rest longer when there is nothing to do.
- 🎧 **Sound route and LTE watchers.** The route is read with one query instead of several, and rarely while the audio service reports changes itself. Mobile traffic is counted without starting a process.
- 💤 **Sleep.** "Quiet radio at night" recognises more wake sources and works before the sleep window is learned. "Put to sleep" also works for apps exempt from battery optimisation.
- 🔌 **Charging.** The charge limit works again from the next connection after another program switched charging.

## 🎛 Sound

- 🎬 **Apps read stock audio files.** Replaced files are visible to the system audio processes only. The replacement could make Netflix close.
- 🎚 **Sliders sound while they move.** Volume, bass, voice, width and clarity follow the finger, without notifications and without redrawing the page.
- 🔁 **DSP comes back after an update** if a protection had switched it off in an earlier version.
- 📳 **Vibration.** Your own ringtone, notification and alarm levels return after a reboot; "auto" no longer restores old ones.

## 🩺 Infirmary

- 🏦 **Launch fix.** For banking and other apps that close because of a keystore module's certificate. Works with Tricky Store, Tricky Store OSS, TEESimulator, AlwaysStrong and OhMyKeymint: ASB opens the app with different settings and keeps the one that worked. It does not hide root and does not replace a revoked keybox.
- 🔐 **SOTER repair in one tap.** The card shows whether the key works, and the repair after a reboot runs only when it broke.
- 📸 **Screenshot fix** works on current KernelSU and KernelSU Next. Hardware-protected video stays black.
- 🔔 **Notification fix** gives a messenger its incoming-call screen back and keeps your own Doze exceptions.

## 📡 Network

- 🌐 **Private DNS per network** looks at the real network under a VPN and restores the mode and server you had before the rule.
- 📶 **5G only when needed** starts after every reboot and decides that there is no 5G only from a real connection. A SIM waiting for its PIN keeps its original network mode.
- 🧵 **Queues on ColorOS.** ASB no longer fights the system's own queue tree.
- 🎚 **"Stock" means stock** for load distribution, download boost and TCP MTU recovery.

## ⚛️ Kernel, Zygisk and root

- ⚙️ **FAIR kernels.** Smart leads the cost of moving a task: 0 with the screen on, 1 ms asleep.
- 🧬 **KriZygisk V5** and its version numbers are recognised, launch classes work beside SukiSU managers, and an updated app is compiled again after a day instead of a week.
- 🛡 **Boot protection** also covers the LTPO table, and a firmware update no longer gets the table of the old one.
- 🙈 **SUSFS.** On kernels that can hide single mounts, apps do not see ASB's replaced files in the mount list.

## 📊 Infinite Log, report and asbdiag

- ✅ **Right numbers.** The last phase is no longer counted twice, night drain comes from the charge counter, and the cost of ASB is compared for the same time span. With the screen on most of the day, the cost is judged per hour of screen time.
- 🔍 **Did it help.** Drain, jank and temperature are compared day with day and night with night.
- 📼 **Recording survives a reboot** in the same folder, stops without a wait and weighs less on the CPU.
- 🕵️ **Private names hidden.** Bluetooth device names and your own DNS server are masked in new recordings.
- 🩻 **asbdiag** names the app that kept the phone awake and shows n/a instead of FAIL where the audio library does not exist for the phone.

## 🎨 WebUI

- 🏛 **Category seals.** The large icon at the top of every category is now an engraved plate: two columns, an arch, the eye, a graduated dial and a motif of its own category.
- ⏳ **A scene for every wait**: square and compasses, arch, plumb line, ladder, hive and others, at the pace of your phone.
- 📍 **The page stays where you left it** after a switch, a slider, a rotation or a theme change. A "To the top" button appears in long sections.
- 👆 **Two taps to change the profile**, so an accidental touch does nothing.
- 🖼 **SukiSU managers.** The page fits the screen, and the module cover is drawn for their cards.
- ☀️ **Light and glass themes**: readable icons and lighter work for the GPU.

## ⬆️ Upgrading

Flash V67 over V66 and reboot. Settings are kept. After the reboot start the Infinite Log again if it does not start by itself: earlier recordings hold the doubled last phase.

---

> **V66 научила ASB действовать по измеренному. V67 работает экономнее, честнее делает выводы и бережнее относится к приложениям.** Большинство правок сделано по логам, которые пользователи прислали боту: Смарт учит настоящую ночь и настоящее утро, лаборатория не судит опыт по шуму, фоновая работа ASB запускает намного меньше процессов, а приложения снова видят заводские аудиофайлы. В Лечебнице появились фикс запуска для банков, ремонт SOTER одним нажатием и переделанный фикс скриншотов.

## 🧠 Smart V9

- 🌙 **Ваша ночь, а не средняя.** Засыпание с 5 до 9 утра считается ночью, ночь с перерывами оценивается по самому длинному спокойному отрезку, перезагрузка её не стирает. Телефон, который утром лежит на столе, за сон не принимается.
- ⏰ **Настоящее утро.** Если брать телефон короткими заходами, подъёмом считается первый. Вечерние взгляды на экран больше не записываются ночными проверками.
- 🎮 **В играх только игры.** Мессенджеры, браузеры, магазины и клавиатуры не попадают в таблицу игр, старые пустые записи удаляются.
- 📅 **Необычный день считается один раз.** Остывающий телефон больше не делает день необычным.
- 🧩 **Модули LSPosed не трогаем.** Приложения-модули не ограничиваются в фоне и не убираются из исключений Doze; ограниченные раньше возвращаются.
- 🔥 **Нагрев по модели.** Датчики CPU у телефонов показывают разное, поэтому порог долгого нагрева свой у каждой модели. Долго горячий телефон держит один потолок, а не опускается шаг за шагом.
- ▶️ **Видео на весь экран** без касаний больше не принимается за простой.

## 🧬 Движок Эволюции

- ⚖️ **Без приговора по шуму.** Опыт отклоняется за расход, рывки или нагрев, только если разница больше разброса самих замеров. Иначе он продолжается.
- 📼 **Работает вместе с вечным логом.** Пары набираются во время записи, проверка точности после перезагрузки идёт с того же места.
- 💬 **Говорит почему.** Если опыт не идёт, страница называет причину: нет претендента, короткое окно или на этом телефоне не измерить.

## 🔋 Меньше фоновой работы

- 🪶 **Меньше процессов.** Смарт, сдерживание фона, ART-компиляция, частота экрана при касании, плохой Wi-Fi и «5G только при необходимости» читают файлы самой оболочкой и дольше отдыхают, когда делать нечего. Пятиминутная проверка полномочий Смарта запускает около 45 процессов вместо примерно 280.
- 🎧 **Слежение за звуком и LTE.** Маршрут звука читается одним запросом вместо нескольких и редко, если об изменениях сообщает сама аудиосистема. Мобильный трафик считается без запуска процессов.
- 💤 **Сон.** «Тихое радио ночью» узнаёт больше источников пробуждений и работает до того, как выучено окно сна. «Усыпить» действует и на приложения, исключённые из оптимизации батареи.
- 🔌 **Зарядка.** Если зарядку переключила другая программа, лимит снова действует со следующего подключения.

## 🎛 Звук

- 🎬 **Приложения читают заводские аудиофайлы.** Подменённые видят только системные процессы звука. Из-за подмены мог закрываться Netflix.
- 🎚 **Ползунки звучат на ходу.** Громкость, басы, голос, ширина и чёткость идут за пальцем, без уведомлений и без перерисовки страницы.
- 🔁 **DSP возвращается после обновления**, если в прежней версии его выключила защита.
- 📳 **Вибрация.** Свои уровни звонка, уведомлений и будильника возвращаются после перезагрузки, «авто» больше не ставит старые.

## 🩺 Лечебница

- 🏦 **Фикс запуска.** Для банков и других приложений, которые закрываются из-за сертификата от модуля хранилища ключей. Работает с Tricky Store, Tricky Store OSS, TEESimulator, AlwaysStrong и OhMyKeymint: ASB открывает приложение с разными настройками и сохраняет рабочую. Root он не скрывает и отозванный keybox не заменяет.
- 🔐 **Ремонт SOTER одним нажатием.** Карточка показывает, работает ли ключ. Ремонт после перезагрузки идёт, только если ключ сломался.
- 📸 **Фикс скриншотов** работает на свежих KernelSU и KernelSU Next. Видео с аппаратной защитой останется чёрным.
- 🔔 **Фикс уведомлений** возвращает мессенджеру экран входящего звонка и не убирает ваши исключения Doze.

## 📡 Сеть

- 🌐 **Частный DNS по сетям** смотрит на настоящую сеть под VPN и возвращает режим и сервер, которые были до правила.
- 📶 **5G только при необходимости** запускается после каждой перезагрузки и решает, что 5G нет, только по реальному подключению. SIM-карта, которая ждёт PIN, сохраняет исходный режим сети.
- 🧵 **Очереди на ColorOS.** ASB больше не спорит с деревом очередей системы.
- 🎚 **«Сток» значит сток** у распределения нагрузки, разгона загрузок и восстановления TCP MTU.

## ⚛️ Ядро, Zygisk и root

- ⚙️ **Ядра с FAIR.** Смарт сам ведёт цену переноса задач: 0 при включённом экране, 1 мс во сне. На странице «Диагностика устройства» есть раздел FAIR.
- 🧬 **KriZygisk V5** и его нумерация узнаются, классы запуска работают рядом с менеджерами SukiSU, обновлённое приложение компилируется снова через сутки, а не через неделю.
- 🛡 **Менеджеры SukiSU Nova, SukiSU Ultra и ReSukiSU** внесены в защитные списки. Защита от бутлупа следит и за таблицей LTPO, а новая прошивка не получает таблицу от старой.
- 🙈 **SUSFS.** На ядрах, которые скрывают отдельные монтирования, приложения не видят файлы ASB в списке монтирований.

## 📊 Вечный лог, отчёт и asbdiag

- ✅ **Верные цифры.** Последняя фаза не считается дважды, ночной расход берётся по счётчику заряда, цена ASB считается за одно и то же время. Если экран был включён почти весь день, она оценивается на час экрана.
- 🔍 **Помогло ли.** Расход, рывки и температура сравниваются день с днём и ночь с ночью.
- 📼 **Запись переживает перезагрузку** в той же папке, останавливается без ожидания и меньше нагружает процессор.
- 🕵️ **Личные имена скрыты.** В новых записях не видно имён Bluetooth-устройств и своего DNS-сервера.
- 🩻 **asbdiag** называет приложение, которое не давало телефону спать, и пишет n/a вместо FAIL там, где для телефона нет аудиобиблиотеки.

## 🎨 WebUI

- 🏛 **Печати категорий.** Большая иконка наверху каждой категории стала гравированной плашкой: две колонны, арка, око, шкала с делениями и свой мотив у каждой категории.
- ⏳ **Своя сцена у каждого ожидания**: циркуль и наугольник, арка, отвес, лестница, улей и другие, в темпе вашего телефона.
- 📍 **Страница остаётся на месте** после переключателя, ползунка, поворота или смены темы. В длинных разделах появляется кнопка «Наверх».
- 👆 **Профиль меняется вторым нажатием**, случайное касание ничего не делает.
- 🖼 **Менеджеры SukiSU.** Страница правильно встаёт на экран, обложка модуля сделана под их карточки.
- ☀️ **Светлая тема и «Стекло»**: читаемые значки и меньше работы для видеочипа.

## ⬆️ Обновление

Установите V67 поверх V66 и перезагрузите телефон. Настройки сохраняются. Если вечный лог после перезагрузки не запустился сам, включите его заново: в прежних записях последняя фаза удвоена.
