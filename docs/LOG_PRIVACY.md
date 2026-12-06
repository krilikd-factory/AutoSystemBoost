# 🔏 Log privacy · Приватность логов

[🇬🇧 English](#-english) · [🇷🇺 Русский](#-русский)

## 🇬🇧 English

**What a log contains.** An `asbdiag` report and an eternal (infinite) log describe the phone, not you: device model, firmware build, ASB settings, the state of the kernel and of root modules, and battery, charging and temperature timelines. Package names of apps appear where they matter for the measurement (for example, which app kept the phone awake). A log holds **no messages, contacts, photos or other media**, and ASB does not read serial numbers, IMEI, account data or network identifiers for reports.

**Where it goes.** Send the log to [@KRILIKD_AI](https://t.me/KRILIKD_AI) in a private chat (members of the [group](https://t.me/KRILIKD)) or to the group's [Bugs topic](https://t.me/KRILIKD/3). The bot stores it in a **private repository** that only the project owner can read, and answers with a **log number**. A file posted in the Bugs topic can also be downloaded by other group members, so the private chat is the more private path.

**How long it is kept.** Logs are removed automatically after **90 days**.

**Deleting it sooner.** Write `/forget <log number>` to the bot in a private chat.

**On GitHub.** Issues are public: describe the bug there and give the log number, but never paste or attach the log itself.

## 🇷🇺 Русский

**Что внутри лога.** Отчёт `asbdiag` и Вечный лог описывают телефон, а не вас: модель устройства, сборку прошивки, настройки ASB, состояние ядра и root-модулей, ленты батареи, зарядки и температуры. Имена пакетов приложений встречаются там, где они нужны для замера (например, какое приложение не давало телефону уснуть). В логе **нет сообщений, контактов, фото и других медиафайлов**, а серийный номер, IMEI, данные аккаунтов и сетевые идентификаторы ASB для отчётов не читает.

**Куда он попадает.** Отправьте лог боту [@KRILIKD_AI](https://t.me/KRILIKD_AI) в личку (для участников [группы](https://t.me/KRILIKD)) или в тему группы [Bugs](https://t.me/KRILIKD/3). Бот сохраняет его в **закрытом репозитории**, который читает только владелец проекта, и отвечает **номером лога**. Файл в теме Bugs могут скачать и другие участники группы, поэтому личка надёжнее.

**Сколько хранится.** Логи удаляются автоматически через **90 дней**.

**Удалить раньше.** Напишите боту в личку `/forget <номер лога>`.

**На GitHub.** Issues открыты всем: опишите там ошибку и укажите номер лога, но сам лог не вставляйте и не прикладывайте.
