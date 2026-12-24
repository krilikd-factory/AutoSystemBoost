# 🛠️ Contributing · Как прислать правку

[🇬🇧 English](#-english) · [🇷🇺 Русский](#-русский)

## 🇬🇧 English

**Before you start.** For anything larger than a typo, open an
[issue](https://github.com/krilikd-factory/AutoSystemBoost/issues/new/choose) or write in the
[Offers topic](https://t.me/KRILIKD/51) first, so the change fits the project's plan. Bugs follow
[SUPPORT.md](SUPPORT.md): the log goes to the bot privately, the issue cites its number.

**A pull request.**

- One topic per pull request; target `main`.
- Describe what changes for the user and how you checked it on a phone (model, firmware, root
  manager), or say that it was not run on a phone.
- ASB changes only what it can prove: check that a node or setting exists before writing it, keep
  the value it found so it can be restored, and report *unknown* or *not exposed* instead of
  guessing.
- When you change a feature, update its counterparts: the English and Russian READMEs and advanced
  guides, WebUI texts in every locale, the config schema and `asbdiag`.
- Never add serial numbers, IMEI, account data, network identifiers or logs to the repository.
- The *One author* check marks a commit that carries a tool's name as author, committer or
  co-author: the maintainer applies accepted changes under the project's own name.

**Tests.** Run the source regression from the repository root **as an ordinary user, not root**
(several tests make a node read-only and expect the write to fail, which root would bypass):

```sh
bash tools/asb_source_regression.sh
```

The TEST and RELEASE workflows run the same suite; a pull request that fails it is not merged.
Details: [building and regression validation](../docs/README.advanced.md).

**Language.** Code, comments and commit messages in English; user texts in English and Russian
(the WebUI also in its other locales).

**License.** Contributions are accepted under the project's license, GPL-3.0-or-later
([LICENSE](../LICENSE)).

## 🇷🇺 Русский

**Прежде чем начать.** Для всего, что больше опечатки, сначала откройте
[задачу](https://github.com/krilikd-factory/AutoSystemBoost/issues/new/choose) или напишите в тему
[Offers/Предложения](https://t.me/KRILIKD/51), чтобы правка совпала с планом проекта. Ошибки — по
[SUPPORT.md](SUPPORT.md): лог боту в личку, в задаче — его номер.

**Pull request.**

- Одна тема на один pull request, в ветку `main`.
- Опишите, что меняется для пользователя и как вы проверили это на телефоне (модель, прошивка,
  root-менеджер), или честно напишите, что на телефоне не запускали.
- ASB меняет только то, что может подтвердить: проверьте, что узел или настройка есть, прежде чем
  писать в них, сохраните найденное значение для возврата и пишите *unknown* или *not exposed*
  вместо догадки.
- Меняя функцию, обновите её двойников: английский и русский README и подробные руководства,
  тексты WebUI во всех языках, схему настроек и `asbdiag`.
- Не добавляйте в репозиторий серийные номера, IMEI, данные аккаунтов, сетевые идентификаторы и логи.
- Проверка *One author* отмечает коммит, где автором, коммиттером или соавтором указан инструмент:
  принятые правки владелец вносит от имени проекта.

**Тесты.** Запустите регрессию исходников из корня репозитория **обычным пользователем, не root**
(часть тестов делает узел доступным только для чтения и ждёт отказа записи, а root его обходит):

```sh
bash tools/asb_source_regression.sh
```

Workflow TEST и RELEASE гоняют тот же набор; pull request, который его не проходит, не вливается.
Подробнее: [сборка и регрессия](../docs/README.advanced.ru.md).

**Язык.** Код, комментарии и сообщения коммитов — по-английски; тексты для пользователя — по-английски
и по-русски (WebUI — и на остальных своих языках).

**Лицензия.** Правки принимаются под лицензией проекта GPL-3.0-or-later ([LICENSE](../LICENSE)).
