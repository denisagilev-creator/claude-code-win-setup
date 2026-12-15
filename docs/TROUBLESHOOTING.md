# Типовые проблемы

## `claude : имя "claude" не распознано`

CLI установлен, но PowerShell его не видит.

```powershell
$env:Path += ";$env:USERPROFILE\.local\bin"   # текущая сессия
```

Постоянно — в пользовательский PATH добавь `%USERPROFILE%\.local\bin`
(установщик делает это сам, но если PATH был изменён после установки —
перезапусти терминал).

Проверить, где лежит бинарь:

```powershell
Get-Command claude
```

## Скрипт не запускается: «не удаётся загрузить файл … ExecutionPolicy»

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

Это действует только на текущий запуск и ничего не меняет в системе.
Постоянно (если хочется):

```powershell
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
```

## Команда `claude-ai` не найдена

Изменения в профиле применяются при старте оболочки. После установки:

```powershell
. $PROFILE          # перечитать профиль в текущем окне
```

или закрой и открой окно PowerShell заново.

Если не помогло — проверь, что блок вообще попал в профиль:

```powershell
Select-String -Path $PROFILE -Pattern 'claude-code-setup'
```

## `401 Unauthorized` / `User not found`

Ключ не принят. Проверь:

* ключ вставлен целиком, без пробелов и кавычек;
* ключ от того провайдера, чей base URL указан в конфиге
  (ключ OpenRouter не подойдёт к api.deepseek.com);
* для OpenRouter — что у аккаунта включён доступ к нужной модели.

Быстрая проверка: положить ключ в файл и посмотреть, что он вообще подхватился:

```powershell
Get-Content $HOME\.claude\cc-deepseek.env
```

## `404 Not Found`

Endpoint не на том пути. Claude Code ходит на `{ANTHROPIC_BASE_URL}/v1/messages`.

* Проверь base URL: для OpenRouter это `https://openrouter.ai/api`
  (не `.../api/v1` — получится `/api/v1/v1/messages`).
* Если провайдер отдаёт только OpenAI-диалект — он не подходит, нужен другой.

## `400 … unknown beta` / `invalid_request_error`

Провайдер не понимает экспериментальные бета-заголовки.

В конфиге уже стоит `CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1`. Если ошибка
осталась — попробуй убрать суффикс `[1m]` из имени модели
(см. [SETTINGS.md](SETTINGS.md)).

## Ошибки на длинной диалоге / «context length exceeded»

Слишком большой `CLAUDE_CODE_AUTO_COMPACT_WINDOW` для реального окна модели.
Снизь его до фактического (например `200000`) или сними суффикс `[1m]`.

## Установщик не смог поставить Claude Code

Проверь сеть до `https://claude.ai/install.ps1`. Если не проходит — поставь
вручную:

```powershell
winget install Anthropic.ClaudeCode
```

или

```powershell
npm install -g @anthropic-ai/claude-code
```

После этого запусти установщик снова — он увидит готовый CLI и пропустит этот шаг.

## Две версии PowerShell

Windows PowerShell 5.1 (`powershell.exe`) и PowerShell 7 (`pwsh`) используют
**разные** файлы профиля. Установщик правит оба — и из файла
(`.\install.ps1`, `install.cmd`), и через `scriptblock`.

Если профиль всё же не подхватился, команды работают и без него: установщик
кладёт запускатели `.cmd` в `~/.claude/bin` (этот каталог добавляется в PATH),
а политика выполнения относится только к `.ps1` — `.cmd` работают при любой.

Перечитать профиль вручную:

```powershell
. $PROFILE
```

## Ключ лежит в открытом файле

Файл `~/.claude/cc-<провайдер>.env` защищён через `icacls` (текущий
пользователь, SYSTEM, администраторы). Проверить:

```powershell
icacls $HOME\.claude\cc-deepseek.env
```

Если доступа к `icacls` нет — переустанови с `-AuthStyle`, ключ перезапишется,
но ACL может остаться прежним; в крайнем случае выставь права руками.

## «Не удалось подтвердить ключ автоматически»

Это не значит, что ключ плохой. Сообщение появляется, когда проверочный запрос
не дал однозначного ответа: сеть не дошла до провайдера, Claude Code ещё не
прошёл первичную настройку, или провайдер вернул что-то нестандартное.

Проверь ключ вручную: запусти команду `claude-ai`. Если и так не работает —
смотри разделы про 401 и 404 выше.

## «Endpoint отвечает кодом 404 — похоже, это не Anthropic Messages API»

Значит адрес указывает не туда. Claude Code отправляет запросы на
`{base}/v1/messages`, то есть:

| Провайдер | Правильный base URL |
|---|---|
| DeepSeek | `https://api.deepseek.com/anthropic` |
| OpenRouter | `https://openrouter.ai/api` |
| RouterAI | `https://routerai.com/api` |
| Anthropic | `https://api.anthropic.com` |

Лишний `/v1` в конце даст `/api/v1/v1/messages` — такой путь не существует.

## «Окно модели меньше лимита автокомпакта»

Установщик нашёл в каталоге провайдера реальное контекстное окно модели и увидел,
что оно меньше `CLAUDE_CODE_AUTO_COMPACT_WINDOW`. На длинных диалогах запросы
начнут падать. Снизь лимит — переустанови с флагом `-ContextWindow 128000`
(или поправь значение руками в `~/.claude/settings.<провайдер>.json`).

## Проверка ключа тратит один запрос

По умолчанию установщик делает один короткий запрос к провайдеру, чтобы
проверить ключ. Это почти ничего не стоит, но если запросы нежелательны —
переустанови с флагом `-NoSmokeTest`.

## «Непредвиденный атрибут "CmdletBinding"» / «Непредвиденная лексема "param"»

Ошибка парсера при запуске через `Invoke-Expression`:

```powershell
irm https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1 | Invoke-Expression
```

`Invoke-Expression` выполняет текст как **список команд**, а не как скрипт с
блоком `param()` — атрибут `[CmdletBinding()]` в таком контексте недопустим.

Рабочие варианты:

```powershell
# 1. Через scriptblock — параметры работают
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1))) -Preset deepseek

# 2. Из файла — самый устойчивый
curl.exe -L -o "$env:TEMP\install.ps1" https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1
powershell -ExecutionPolicy Bypass -File "$env:TEMP\install.ps1"
```

## «Имя "ie" не распознано»

Алиас `ie` есть не во всех сборках PowerShell — на некоторых машинах таблица
алиасов урезана. Используйте полное имя `Invoke-Expression` (но смотрите
предыдущий раздел: для скрипта с параметрами нужен вариант через scriptblock
или запуск из файла).

## Установщик не может скачать Claude Code: 403 Forbidden

Обычно значит, что `downloads.claude.ai` недоступен из вашей сети — такое бывает
в некоторых странах и у部分 провайдеров. Установщик в этом случае **сам**
переключается на npm: бинарники Windows публикуются в реестре npm
(`@anthropic-ai/claude-code-win32-x64`), а Node.js доставляется через winget,
если его нет.

Если всё же не сработало — вручную:

```powershell
winget install OpenJS.NodeJS.LTS
npm install -g @anthropic-ai/claude-code
```

После этого запустите установщик заново — он найдёт уже установленный CLI.

## Полная отмена установки

1. Удалить `~/.claude/settings.<провайдер>.json` и `~/.claude/cc-<провайдер>.env`.
2. В профиле PowerShell удалить блоки между маркерами
   `# >>> claude-code-setup (managed) v1:<провайдер> >>>` /
   `# <<< claude-code-setup (managed) v1:<провайдер> <<<`
   и блок `v1:ai`.
3. При желании — удалить сам Claude Code.

Бэкапы (`*.bak-<дата>`) останутся рядом — их можно удалить вручную.
