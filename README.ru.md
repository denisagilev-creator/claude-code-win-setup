<div align="center">

<a href="README.md"><b>English</b></a> · <b>Русский</b>

</div>

# Установщик Claude Code для Windows

Быстрая установка [Claude Code](https://claude.ai/code) на Windows с **твоим** API-ключом:
DeepSeek, OpenRouter, RouterAI или любой свой Anthropic-совместимый endpoint.

Установщик **не поднимает ничего локального**: ни LiteLLM, ни Docker, ни локальный Whisper,
ни прокси. Только сам Claude Code, один файл настроек и одна команда запуска.

## Запуск

**Одна команда** — вставь в PowerShell и нажми Enter:

```powershell
Invoke-RestMethod https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1 | ForEach-Object { $_.TrimStart([char]0xFEFF) } | Invoke-Expression
```

Установщик спросит провайдера, модель и API-ключ — и всё. Node.js, Python и Docker
не нужны.

Почему так длинно: файл сохранён с UTF-8 BOM (Windows PowerShell 5.1 иначе не
прочитает русский текст), а BOM для парсера — **не пробел, а отдельный токен**,
и скрипт на нём ломается. `TrimStart` его убирает. И везде используются полные
имена командлетов: `irm`, `iex` и даже `ie` на части машин отсутствуют.

Другие формы:

```powershell
# как файл — остаётся на диске, удобно для отладки
curl.exe -L -o "$env:TEMP\install.ps1" https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1
powershell -ExecutionPolicy Bypass -File "$env:TEMP\install.ps1"

# то же, но без загрузки: скрипт выполняется прямо из строки
& ([scriptblock]::Create((Invoke-RestMethod https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1).TrimStart([char]0xFEFF)))
```

### Что установщик делает сам

Ты отвечаешь на три вопроса, остальное — автоматически:

| | |
|---|---|
| **Сначала смотрит на систему** | версия и разрядность Windows, версия PowerShell, политика выполнения, права, отсутствующие алиасы, свободное место, где на самом деле лежит профиль — и подстраивается: предупредит, что при `Restricted` профиль не загрузится, предложит сменить политику, выберет подходящий способ установки |
| **Ставит Claude Code** | нативный установщик → winget → npm (с Node.js) — что сработает в твоей сети |
| **Чинит сломанный npm-инсталл** | если npm пропустил postinstall, настоящий бинарник (295 МБ) копируется из платформенного npm-пакета — сторонний код при этом не выполняется |
| **Говорит, что собирается делать** | короткий план до вопросов: какой путь установки выберет, загрузится ли профиль PowerShell, где будет лежать ключ |
| **Добавляет каталог в PATH** | чтобы `claude-ai` работал в любом новом окне |
| **Создаёт запускатели** | `claude-ai.cmd` и `claude-<профиль>.cmd` в `~/.claude/bin` — работают даже там, где политика запрещает .ps1 |
| **Создаёт ярлыки** | «Claude Code» и «Панель Claude Code» |
| **Проверяет ключ** | один реальный запрос провайдеру, с однозначным вердиктом |
| **Запускает Claude Code** | по кнопке в панели, в новом окне с нужным профилем |

### Только диагностика

Посмотреть на машину, ничего не ставя — удобно перед установкой на чужом ПК:

```powershell
& ([scriptblock]::Create((Invoke-RestMethod https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1).TrimStart([char]0xFEFF))) -Doctor
```

```
  Диагностика окружения
  ─────────────────────
  Система       : Майкрософт Windows 11 Pro 10.0.26300 (build 26300), 64-бит
  PowerShell     : Desktop 5.1.26100.10248
  Права          : обычный пользователь
  Политика       : Restricted (профиль НЕ загрузится)
  Claude Code    : npm 2.1.348 (⚠ бинарник — заглушка, будет восстановлен)
  Инструменты    : нет: winget
  Алиасы        : нет ie — используем полные имена командлетов
  Документы     : обычная папка
  Свободно      : 118.4 ГБ
  Консоль       : utf-8 (кодовая страница 866)
  Сеть:
    https://claude.ai/install.ps1                     доступен (200)
    https://downloads.claude.ai/.../bootstrap.ps1     НЕДОСТУПЕН
```

**Дальше:**

1. **Ответь на три вопроса** — провайдер, модель, API-ключ.
   Ключ вводится с маской, на экране ничего не видно.
2. **Откроется панель управления в браузере.** Это главный вход: профили,
   модель, ключ, проверка ключа и кнопка запуска Claude Code с теми
   настройками, которые ты выбрал.

Больше ничего вводить не надо. Потом панель — одна команда: `claude-panel`
(или ярлык «Панель Claude Code» на рабочем столе).

Другие формы — на выбор:

```powershell
# как файл — остаётся на диске, удобно для отладки
curl.exe -L -o "$env:TEMP\install.ps1" https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1
powershell -ExecutionPolicy Bypass -File "$env:TEMP\install.ps1"

# то же, но без загрузки: скрипт выполняется прямо из строки
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1)))
```

### Каждое утро потом

Установщик кладёт **два ярлыка** на рабочий стол и в меню «Пуск»:

| Ярлык | Что делает |
|---|---|
| **Claude Code** | открывает окно, где сразу работает Claude Code с последним профилем |
| **Панель Claude Code** | открывает панель в браузере: профили, модели, ключи, запуск |

Двойной клик по **«Claude Code»** — и ты работаешь. При старте компьютера
ничего не запускается: никаких фоновых процессов, висящих в памяти весь день.

Подробности, другие варианты и все флаги — ниже.

## Панель управления

```powershell
claude-panel
```

Открывает локальную страницу в браузере: список профилей, правка провайдера / модели /
ключа / окна контекста, **проверка ключа** реальным запросом и кнопка «Запустить
Claude Code» с выбранным профилем.

Ни Node.js, ни Python, ни прав администратора: сервер написан на голом PowerShell,
слушает только `127.0.0.1` и закрыт случайным токеном.
Подробности — в [docs/PANEL.md](docs/PANEL.md).

<details>
<summary><b>Одна строка</b> — если провайдер и модель известны заранее (спросится только ключ)</summary>

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1))) -Preset deepseek
```

Пресеты: `deepseek` · `openrouter` · `routerai` · `custom`.
Модель и лимит контекста — как в пресете (`deepseek-flash`, 450000 токенов).

Почему не `irm ... | Invoke-Expression`: команда выполняет текст как список
команд, и скрипт с блоком `param()` в этом виде не парсится («Непредвиденный
атрибут "CmdletBinding"»). `& ([scriptblock]::Create(...))` создаёт полноценный
блок, где параметры работают, и заодно не зависит от наличия алиаса `ie`.

</details>

## Как это выглядит

<details>
<summary>Полный транскрипт установки</summary>

```text

```text
  Установщик Claude Code для Windows
  ────────────────────────────────────
✓ Claude Code уже установлен: 2.1.346 (Claude Code)

  Провайдер API:
   1) DeepSeek напрямую   https://api.deepseek.com/anthropic
   2) OpenRouter          https://openrouter.ai/api
   3) RouterAI            https://routerai.com/api   (оплата в рублях)
   4) Свой Base URL       Anthropic-совместимый endpoint

  Для официального Anthropic выбери 4 и укажи base URL https://api.anthropic.com
  Выбери провайдера (1-4): 1
✓ Провайдер: DeepSeek

▸ Проверяю адрес endpoint-а…
✓ Endpoint отвечает как Anthropic API (HTTP 401)

  Модель по умолчанию: deepseek-flash
  Известные варианты: deepseek-flash, deepseek-v4-pro
  Список моделей: https://api-docs.deepseek.com/
  Модель (Enter — по умолчанию): deepseek-flash

  Суффикс [1m] включает контекстное окно 1M токенов.
  Нужен, если это поддерживают модель и endpoint; при лимите 450000 — запас прочности.
  Дефолт для этого провайдера: Y
  Использовать [1m]? (Y/n): y

  Ключ: https://platform.deepseek.com/api_keys
  API-ключ (ввод скрыт): ********************************

✓ Создан файл настроек: C:\Users\alex\.claude\settings.deepseek.json
✓ Создан файл ключа: C:\Users\alex\.claude\cc-deepseek.env
▸ Проверяю ключ запросом к провайдеру…
✓ Ключ принят провайдером (ok)

  ┌──────────────────────────────────────────────────────────────┐
  │  Готово                                                    │
  └──────────────────────────────────────────────────────────────┘

  Провайдер : DeepSeek
  Модель    : deepseek-flash[1m]
  Base URL  : https://api.deepseek.com/anthropic
  Контекст  : 450000 токенов
  Конфиг    : C:\Users\alex\.claude\settings.deepseek.json
  Ключ      : C:\Users\alex\.claude\cc-deepseek.env
  Проверка  : ключ принят провайдером

  Запуск:
    claude-ai              # последний установленный профиль
    claude-deepseek        # конкретный профиль

  ✓ Команда добавлена в профили: текущая оболочка, PowerShell 7
  Перезапусти окно PowerShell (или выполни . $PROFILE), чтобы команда появилась.

  ⚠ Ключ хранится в отдельном файле открытым текстом — не коммить его и не пересылай.

  🎤 Голосовой ввод: нажми Win + H в любом поле ввода.
  Это встроенная диктовка Windows — устанавливать ничего не нужно.
```

</details>

Четыре вопроса: провайдер, модель, контекстное окно, ключ. Остальное установщик
решает сам — проверяет адрес, подтягивает каталог моделей, сверяет вид ключа
и подтверждает его запросом к провайдеру.

---

## Что нужно

* Windows 10 (1809+) или Windows 11
* Windows PowerShell 5.1+ (входит в состав Windows) или PowerShell 7+
* Интернет
* API-ключ выбранного провайдера

Node.js, Python, Docker и прочее **не требуются** — Claude Code ставится нативным
установщиком, это один бинарник.

---

## Установка

Команда из раздела «Запуск» — основная. Ниже варианты и подробности.

### Из файла в текущей папке

```powershell
curl.exe -L -o install.ps1 https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1
powershell -ExecutionPolicy Bypass -File install.ps1
```

`-ExecutionPolicy Bypass` действует только на этот один запуск и ничего в системе
не меняет. Все варианты прописывают команду во **все** установленные PowerShell (5.1 и 7).

### Через cmd

```cmd
install.cmd
```

### Неинтерактивно (CI)

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1 `
    -Provider DeepSeek -Model deepseek-flash -ApiKey $env:DEEPSEEK_KEY -NonInteractive
```

### Флаги

| Флаг | Что делает |
|---|---|
| `-Provider` | `DeepSeek` \| `OpenRouter` \| `RouterAI` \| `Custom` |
| `-Preset` | `deepseek` \| `openrouter` \| `routerai` \| `custom` — готовая связка провайдер + модель, вопрос остаётся только про ключ |
| `-AskKeyOnly` | спросить только ключ, остальное взять из параметров |
| `-Model` | id модели; если задан, каталог моделей не показывается |
| `-ApiKey` | ключ; в интерактиве вводится с маской |
| `-BaseUrl` | адрес endpoint-а (для `Custom` и `RouterAI`) |
| `-AuthStyle` | `bearer` (по умолчанию) или `x-api-key` |
| `-ContextWindow` | лимит автокомпакта, по умолчанию `450000` |
| `-Use1MContext` | `$true`/`$false` — принудительно включить или выключить суффикс `[1m]` |
| `-NonInteractive` | без вопросов: всё берётся из параметров |
| `-NoSmokeTest` | не делать проверочный запрос к провайдеру (экономит один запрос) |
| `-NoLaunch` | не открывать новое окно с Claude Code после установки |
| `-SkipClaudeInstall` | не ставить Claude Code (уже установлен) |

---

## Если Claude Code не скачивается (403 Forbidden)

Бывает, что `downloads.claude.ai` недоступен из вашей сети. Установщик в этом
случае **сам** переключается на npm — бинарники Windows публикуются в реестре
npm, а Node.js доставляется через winget, если его нет. Ничего делать не нужно,
просто дождись конца. Подробности — в
[docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

---

## Что спрашивает установщик

1. **Провайдера**

   | # | Провайдер | Base URL | Команда запуска |
   |---|---|---|---|
   | 1 | DeepSeek напрямую | `https://api.deepseek.com/anthropic` | `claude-deepseek` |
   | 2 | OpenRouter | `https://openrouter.ai/api` | `claude-openrouter` |
   | 3 | RouterAI (оплата в рублях) | `https://routerai.com/api` | `claude-routerai` |
   | 4 | Свой Base URL | спрашивается | `claude-custom` |

   Для официального Anthropic выбери 4 и укажи `https://api.anthropic.com`.

2. **Модель** — с дефолтом под провайдера (`deepseek-flash` для DeepSeek,
   `deepseek/deepseek-v4.1-flash` для OpenRouter и RouterAI), дальше можно ввести любую.

3. **API-ключ** — вводится без отображения.

Плюс необязательные вопросы: суффикс `[1m]` (обычно решается автоматически, см. ниже).

### Что установщик проверяет сам — без вопросов

* **Адрес endpoint-а.** Отправляет тестовый запрос на `{base}/v1/messages` без ключа.
  Если в ответе 401/403/400 — путь верный. Если 404 — адрес указывает не туда,
  и установщик об этом скажет, пока ты ещё не вставил ключ.
* **Каталог моделей.** Если у провайдера есть `/v1/models` (OpenRouter, RouterAI),
  показывается живой список с размером контекста вместо ссылки на сайт.
* **Контекстное окно.** По каталогу моделей известно реальное окно модели:
  если она ≥ 1M — суффикс `[1m]` включается сам; если окно меньше лимита
  автокомпакта — выводится предупреждение.
* **Вид ключа.** По префиксу (`sk-or-`, `sk-ant-`, `sk-cp-`, 32 hex) определяется
  провайдер: если ключ от DeepSeek, а адрес от OpenRouter — предупреждение сразу.
* **Ключ.** После создания файлов делается один короткий запрос к провайдеру.
  Если ключ отклонён (401) — установщик предложит ввести его заново, не заставляя
  перезапускать всё с нуля.

---

## Что получается

```
%USERPROFILE%\.claude\settings.<провайдер>.json   ← конфиг, без секретов
%USERPROFILE%\.claude\cc-<провайдер>.env          ← ключ, доступ закрыт
```

В профиле PowerShell появляются команды:

```powershell
claude-ai            # последний установленный профиль
claude-deepseek      # конкретный профиль
```

Основной `~/.claude/settings.json` **не трогается** — установщик создаёт отдельный
файл и подключает его флагом `--settings`.

После установки перезапусти окно PowerShell (или выполни `. $PROFILE`), чтобы
команды появились.

---

## Сменить ключ, модель или лимит контекста

| Что | Где |
|---|---|
| Ключ | `~/.claude/cc-<провайдер>.env` |
| Модель, base URL, лимит контекста | `~/.claude/settings.<провайдер>.json` |

Правь руками — или снова запусти `install.ps1`: файлы и команды обновятся,
прежние версии останутся в бэкапах `*.bak-<дата>`.

Подробно про каждый ключ — [docs/SETTINGS.md](docs/SETTINGS.md).

---

## 🎤 Голосовой ввод

**Win + H** в любом поле ввода — встроенная диктовка Windows. Ничего ставить не нужно.

Для русского языка нужен установленный языковой пакет распознавания речи:
*Параметры → Время и язык → Язык и регион → Голоса → Русский (Россия) → Загрузить*.

План «зажал клавишу — говоришь» поверх Win+H, без локального Whisper, — в
[docs/PTT-ARCHITECTURE.md](docs/PTT-ARCHITECTURE.md).

---

## Безопасность

* Ключ лежит **в отдельном файле** `cc-<провайдер>.env`, а не в конфиге:
  конфиг можно свободно показывать и коммитить.
* Доступ к файлу ключа ограничен на текущего пользователя, SYSTEM и
  администраторов (через ACL, без внешних утилит).
* Ключ вводится через `Read-Host -AsSecureString` и не попадает в вывод.
* Сам `install.ps1` не содержит никаких ключей.

Ключ всё равно лежит на диске открытым текстом — не пересылай файл
`cc-*.env` и не добавляй его в репозитории.

---

## Удаление

1. Удали `~/.claude/settings.<провайдер>.json` и `~/.claude/cc-<провайдер>.env`.
2. В профиле PowerShell удали блок между маркерами
   `# >>> claude-code-setup (managed) v1:<провайдер> >>>` и
   `# <<< claude-code-setup (managed) v1:<провайдер> <<<`
   (там же удали блок `v1:ai`).
3. При желании — удали сам Claude Code.

---

## Документация

* [docs/SETTINGS.md](docs/SETTINGS.md) — ключи конфига и что они делают
* [docs/PROVIDERS.md](docs/PROVIDERS.md) — совместимость endpoint-ов, добавление своего
* [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) — типовые ошибки и что делать
* [docs/PTT-ARCHITECTURE.md](docs/PTT-ARCHITECTURE.md) — план push-to-talk поверх Win+H (v2)

## Что в репозитории

Пользователю ничего из этого трогать не нужно — достаточно команды из раздела
«Запуск». Файлы нужны тем, кто хочет доработать установщик.

| Файл | Зачем |
|---|---|
| `install.ps1` | сам установщик: ставит Claude Code, настраивает провайдера, создаёт конфиг и команду запуска |
| `install.cmd` | обёртка для запуска из `cmd` |
| `templates/settings.template.json` | шаблон конфига, который создаётся в `~/.claude/` (секретов нет) |
| `templates/cc.env.example` | пример формата файла с API-ключом |
| `tests/Test-Install.ps1` | 83 автопроверки без внешних зависимостей — запускаются в CI и локально |
| `docs/` | подробности: ключи конфига, совместимость провайдеров, решение проблем, план push-to-talk |
| `.github/workflows/validate.yml` | CI: парсинг, проверка кодировки, тесты, PSScriptAnalyzer, прогон в песочнице |
| `.editorconfig`, `.gitignore` | служебное |

## Лицензия

MIT

## Вопросы и баги

[Issues](https://github.com/denisagilev-creator/claude-code-win-setup/issues) — сюда.

---

**Это неофициальный инструмент.** Claude Code — продукт Anthropic; установщик
просто настраивает его работу со сторонними API-провайдерами. Никаких ключей
никуда не отправляется, кроме выбранного тобой провайдера.
