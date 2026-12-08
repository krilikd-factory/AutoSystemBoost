# 🔏 Log privacy · Приватность логов

[🇬🇧 English](#-english) · [🇷🇺 Русский](#-русский)

## 🇬🇧 English

**What a log contains.** An `asbdiag` report and an eternal (infinite) log describe the phone, not you: device model, firmware build, ASB settings, the state of the kernel and of root modules, and battery, charging and temperature timelines. Package names of apps appear where they matter for the measurement (for example, which app kept the phone awake). A log holds **no messages, contacts, photos or other media**, and ASB does not read serial numbers, IMEI, account data or network identifiers for reports.

**Settings and sensors in an eternal log.** Each epoch records which ASB settings differed from stock and which sensors the phone offers (temperature zones, battery current, GPU load). Lists of apps are stored only as their length, never as names.

**Private report.** On the eternal log report page, the **No app names** button (it stays on until you switch it off) replaces every app package name and app label in the saved report, text or HTML, with "App 1", "App 2"…; the report says so at the top. Use it when you share a report in a public place. The numbers stay the same, so the report is still useful; only which app it was is hidden.

**Where it goes.** Send the log to [@KRILIKD_AI](https://t.me/KRILIKD_AI) in a private chat (members of the [group](https://t.me/KRILIKD)) or to the group's [Bugs topic](https://t.me/KRILIKD/3). The bot stores it in a **private repository** that only the project owner can read, and answers with a **log number**. A file posted in the Bugs topic can also be downloaded by other group members, so the private chat is the more private path.

**How long it is kept.** Logs are removed automatically after **90 days**.

**Deleting it sooner.** Write `/forget <log number>` to the bot in a private chat.

**On GitHub.** Issues are public: describe the bug there and give the log number, but never paste or attach the log itself.

## 🇷🇺 Русский

**Что внутри лога.** Отчёт `asbdiag` и Вечный лог описывают телефон, а не вас: модель устройства, сборку прошивки, настройки ASB, состояние ядра и root-модулей, ленты батареи, зарядки и температуры. Имена пакетов приложений встречаются там, где они нужны для замера (например, какое приложение не давало телефону уснуть). В логе **нет сообщений, контактов, фото и других медиафайлов**, а серийный номер, IMEI, данные аккаунтов и сетевые идентификаторы ASB для отчётов не читает.

**Настройки и датчики в Вечном логе.** Каждая эпоха записывает, какие настройки ASB отличались от стоковых и какие датчики есть у телефона (зоны температуры, ток батареи, загрузка GPU). Списки приложений хранятся только как их длина, без названий.

**Приватный отчёт.** На странице отчёта Вечного лога кнопка **Без названий** (остаётся включённой, пока её не выключить) заменяет в сохранённом отчёте, текстовом или HTML, все имена пакетов и названия приложений на «Приложение 1», «Приложение 2»…; в начале отчёта об этом есть пометка. Включайте её, если выкладываете отчёт в открытом месте. Цифры остаются прежними, так что отчёт по-прежнему полезен; скрыто только то, какое это было приложение.

**Куда он попадает.** Отправьте лог боту [@KRILIKD_AI](https://t.me/KRILIKD_AI) в личку (для участников [группы](https://t.me/KRILIKD)) или в тему группы [Bugs](https://t.me/KRILIKD/3). Бот сохраняет его в **закрытом репозитории**, который читает только владелец проекта, и отвечает **номером лога**. Файл в теме Bugs могут скачать и другие участники группы, поэтому личка надёжнее.

**Сколько хранится.** Логи удаляются автоматически через **90 дней**.

**Удалить раньше.** Напишите боту в личку `/forget <номер лога>`.

**На GitHub.** Issues открыты всем: опишите там ошибку и укажите номер лога, но сам лог не вставляйте и не прикладывайте.

**Анонимный номер установки.** С V66-test38 запись и комплект логов несут случайный номер из 16 знаков. Он создаётся на телефоне один раз, не выводится из серийного номера, IMEI, аккаунтов или других данных телефона и нужен только для того, чтобы сводка считала телефоны, а не логи. Сбросить его: меню «Логи» → строка с номером, два нажатия.
