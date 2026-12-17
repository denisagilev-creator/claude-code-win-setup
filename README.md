<div align="center">
  <img src="assets/banner.svg" alt="Claude Code for Windows — installer with your own API key" width="900">
</div>

<div align="center">

**English** · <a href="README.ru.md">Русский</a>

</div>

# Claude Code for Windows

Install [Claude Code](https://claude.ai/code) on Windows with **your own API key** —
DeepSeek, OpenRouter, RouterAI, or any Anthropic-compatible endpoint you control.

No Docker. No LiteLLM. No local models. **Node.js is not required.**

[![CI](https://github.com/denisagilev-creator/claude-code-win-setup/actions/workflows/validate.yml/badge.svg)](https://github.com/denisagilev-creator/claude-code-win-setup/actions/workflows/validate.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-3fb950.svg)](LICENSE)
[![Windows](https://img.shields.io/badge/Windows-10%20%7C%2011-0078d4.svg)](https://learn.microsoft.com/en-us/windows/)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B%20%7C%207%2B-539fe5.svg)](https://learn.microsoft.com/en-us/powershell/)

---

## Quick start

One command in PowerShell — paste it and press Enter:

```powershell
Invoke-RestMethod https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1 | ForEach-Object { $_.TrimStart([char]0xFEFF) } | Invoke-Expression
```

Why so long? The file is saved with a UTF-8 BOM (Windows PowerShell 5.1 needs it to
read the Russian text correctly), and a BOM is *not* whitespace for the parser — it
becomes a stray token and breaks the script. `TrimStart` removes it.
Full cmdlet names are used because some machines have their alias table trimmed:
`irm`, `iex` and even `ie` are not guaranteed to exist.

Then:

1. **Answer three questions** — provider, model, API key.
   The key is typed hidden, so nothing shows on screen while you paste it.
   *The installer's prompts and messages are in Russian.*
2. **The control panel opens in your browser.** It is the main entry point:
   profiles, model, key, a key check, and a button that launches Claude Code
   with exactly the settings you picked.

Nothing else to type. Later, the panel is one command away — `claude-panel`
(or the *Control panel* shortcut on the desktop).

### What the installer does on its own

You answer three questions; everything else is handled automatically:

| | |
|---|---|
| **Reads the system first** | Windows version and bitness, PowerShell version, execution policy, admin rights, missing aliases, free disk space, where the profile really lives — and adapts: warns that the profile will not load under `Restricted`, offers to switch the policy, picks the right install path |
| **Installs Claude Code** | native installer → winget → npm (with Node.js) — whichever works on your network |
| **Repairs a broken npm install** | if npm skipped its postinstall, the real binary (295 MB) is copied out of the platform npm package — no third-party code is executed |
| **Says what it is about to do** | a short plan before the questions: which install path it will take, whether the PowerShell profile will load, where the key will live |
| **Adds the folder to PATH** | so `claude-ai` works in any new terminal |
| **Creates launchers** | `claude-ai.cmd` and `claude-<profile>.cmd` in `~/.claude/bin` — these work even where the execution policy forbids running `.ps1` |
| **Creates desktop shortcuts** | *Claude Code* and *Control panel* |
| **Checks the key** | one real request to the provider, with a clear verdict |
| **Starts Claude Code** | on Enter, in a new window with the right profile |

### Diagnostics only

To look at a machine without installing anything — handy before installing on
someone else's PC:

```powershell
& ([scriptblock]::Create((Invoke-RestMethod https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1).TrimStart([char]0xFEFF))) -Doctor
```

```
  Диагностика окружения
  ─────────────────────
  Система       : Microsoft Windows 11 Pro 10.0.26300 (build 26300), 64-бит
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

Other forms, if you prefer them:

```powershell
# как файл — остаётся на диске, удобно для отладки
curl.exe -L -o "$env:TEMP\install.ps1" https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1
powershell -ExecutionPolicy Bypass -File "$env:TEMP\install.ps1"

# то же, но без загрузки: скрипт выполняется прямо из строки
& ([scriptblock]::Create((Invoke-RestMethod https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1).TrimStart([char]0xFEFF)))
```

### Every morning after that

The installer puts two shortcuts on your desktop and in the Start menu:

| Shortcut | What it does |
|---|---|
| **Claude Code** | opens a terminal with Claude Code already running on your last profile |
| **Control panel** | opens the panel in the browser: profiles, models, keys, launch |

Double-click **Claude Code** and you are working. Nothing starts on boot — no
background processes sitting in memory all day.

<img src="assets/terminal.svg" alt="Terminal transcript of the installation" width="900">

The installer checks the endpoint, pulls the provider's model catalogue, matches the
key against the provider, and confirms the key with one real request before it says
"done".

---

## What you get

| | |
|---|---|
| `claude-ai` | launches Claude Code with your profile; `claude-deepseek` etc. for a specific one |
| `~/.claude/settings.deepseek.json` | your config — **your existing `settings.json` is never touched** |
| `~/.claude/cc-deepseek.env` | your API key, in a separate file with permissions restricted to you |
| `450,000` tokens | context window before auto-compaction (adjustable) |

Nothing is sent anywhere except to the provider you chose. The key never lands in
the config file, so the config is safe to share or commit.

---

## Control panel

```powershell
claude-panel
```

Opens a local page in your browser: the list of profiles, editing of provider / model /
key / context window, a **key check** with a real request, and a button that launches
Claude Code with the profile you picked.

No Node.js, no Python, no admin rights — the server is written in plain PowerShell
and listens on `127.0.0.1` only, behind a random token.
Details: [docs/PANEL.md](docs/PANEL.md).

---

## Providers

| # | Provider | Base URL | Command | Notes |
|---|---|---|---|---|
| 1 | DeepSeek | `https://api.deepseek.com/anthropic` | `claude-deepseek` | direct, cheap |
| 2 | OpenRouter | `https://openrouter.ai/api` | `claude-openrouter` | one key, many models |
| 3 | RouterAI | `https://routerai.com/api` | `claude-routerai` | **pays in rubles** |
| 4 | Custom | you choose | `claude-custom` | any Anthropic-compatible endpoint |

Your endpoint must speak the **Anthropic Messages API** — `POST {base}/v1/messages`.
OpenAI-style `/v1/chat/completions` will not work; the installer warns you upfront
if the address does not answer like an Anthropic API.

---

## Requirements

* Windows 10 (1809+) or Windows 11
* Windows PowerShell 5.1+ (included with Windows) or PowerShell 7+
* An API key for the provider you pick

---

## Prefer to choose everything yourself?

One line, then answer four questions:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1)))
```

Or pin a provider and model, and get asked for the key only:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1))) -Preset deepseek
```

Presets: `deepseek` · `openrouter` · `routerai` · `custom`.

---

## Changing the key, model or context window

| What | Where |
|---|---|
| API key | `~/.claude/cc-<provider>.env` |
| Model, base URL, context window | `~/.claude/settings.<provider>.json` |

Edit them by hand, or run the installer again — it updates the files and the commands
and keeps backups of the previous versions.

---

## If something goes wrong

| Symptom | What it means |
|---|---|
| `claude-ai` not found | the profile was not re-read — run `. $PROFILE` or open a new window |
| `401` | the key was rejected, or it belongs to a different provider than the one selected |
| `403 Forbidden` from `downloads.claude.ai` | Anthropic's CDN is unreachable from your network — the installer falls back to **npm** on its own (installing Node.js if needed), because the Windows binary is published to the npm registry too |
| `404` during the endpoint check | wrong base URL — for OpenRouter it is `https://openrouter.ai/api`, **without** a trailing `/v1` |
| `Could not confirm the key automatically` | not necessarily a bad key — the request may not have reached the provider |
| "Unexpected attribute CmdletBinding" | the script was piped into `Invoke-Expression`; use the `scriptblock` form or run it from a file |

Full troubleshooting guide: [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) *(Russian)*

---

## Uninstall

1. Delete `~/.claude/settings.<provider>.json` and `~/.claude/cc-<provider>.env`.
2. In your PowerShell profile, delete the block between
   `# >>> claude-code-setup (managed) v1:<provider> >>>` and
   `# <<< claude-code-setup (managed) v1:<provider> <<<` (and the `v1:ai` block).
3. Optionally remove Claude Code itself.

---

## Repository layout

| Path | What it is |
|---|---|
| `install.ps1` | the installer — the only file you need |
| `install.cmd` | wrapper for running it from `cmd` |
| `panel/` | the local control panel: `server.ps1` + `index.html` |
| `templates/` | the config templates it deploys into `~/.claude/` |
| `tests/` | 123 automated checks, no external dependencies |
| `docs/` | detailed documentation |
| `.github/workflows/validate.yml` | CI: parsing, encoding check, tests, PSScriptAnalyzer, sandbox run |

---

## Documentation

Detailed documentation is in Russian:
[settings keys](docs/SETTINGS.md) · [providers](docs/PROVIDERS.md) ·
[troubleshooting](docs/TROUBLESHOOTING.md) ·
[push-to-talk plan](docs/PTT-ARCHITECTURE.md)

---

## License

MIT

**Unofficial tool.** Claude Code is a product of Anthropic; this installer only
configures it to talk to a third-party API provider.
