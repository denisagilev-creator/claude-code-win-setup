# Директивы requires здесь быть не должно: она работает только в файле
# сценария, а этот скрипт часто выполняется как текст (irm | Invoke-Expression) —
# и там такая директива превратилась бы в команду. Проверка версии — ниже, в коде.
<#
.SYNOPSIS
    Установщик Claude Code для Windows: ставит сам Claude Code, спрашивает провайдера,
    модель и API-ключ, создаёт отдельный файл настроек и команду запуска в PowerShell.

.DESCRIPTION
    Скрипт ничего не ломает и не затирает: существующий ~/.claude/settings.json не
    трогается, вместо него создаётся ~/.claude/settings.<провайдер>.json, который
    подключается флагом --settings.

    Провайдеры:
      1) DeepSeek напрямую   https://api.deepseek.com/anthropic
      2) OpenRouter          https://openrouter.ai/api
      3) RouterAI            https://routerai.com/api   (оплата в рублях)
      4) Свой Base URL       любой endpoint с диалектом Anthropic Messages API
                             (POST {base}/v1/messages). Официальный Anthropic —
                             base URL https://api.anthropic.com

    Секреты отделены от конфига:
      ~/.claude/settings.<провайдер>.json  — без секретов, можно шарить
      ~/.claude/cc-<провайдер>.env         — ключ, доступ закрыт на текущего пользователя

    Что делает установщик помимо вопросов:
      * проверяет, что endpoint отвечает как Anthropic Messages API;
      * подтягивает каталог моделей провайдера и сам решает вопрос про [1m]
        и про достаточность контекстного окна;
      * проверяет ключ реальным запросом и при 401 предлагает ввести его заново.

.EXAMPLE
    irm https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main/install.ps1 | Invoke-Expression

.EXAMPLE
    .\install.ps1 -Provider DeepSeek -Model deepseek-flash -ApiKey $env:DEEPSEEK_KEY -NonInteractive

.NOTES
    Установщик НЕ поднимает локальных сервисов: ни LiteLLM, ни Docker, ни
    локального Whisper. Только Claude Code + два файла в ~/.claude.
#>

# ---------------------------------------------------------------------------
# Аргументы
#
# Блока param() здесь намеренно НЕТ. Скрипт должен запускаться и как файл, и как
# текст (`irm | Invoke-Expression`), и в обоих случаях перед скриптом может оказаться BOM-символ
# (U+FEFF). Блок param() обязан быть самым первым в блоке, поэтому с BOM он не
# парсится вовсе: «Непредвиденный атрибут "CmdletBinding"». Без param() скрипт
# остаётся обычным списком команд, а аргументы приходят в $args.
# ---------------------------------------------------------------------------

$Provider       = $null
$Model          = $null
$ApiKey         = $null
$BaseUrl        = $null
$AuthStyle      = 'bearer'
$ContextWindow  = 450000
$Use1MContext   = $null
$Preset         = $null
$ShortcutDirs   = @()
$NonInteractive = $false
$AskKeyOnly     = $false
$Doctor         = $false
$SkipClaudeInstall = $false
$NoSmokeTest    = $false
$NoLaunch       = $false
$NoPanel        = $false
$NoShortcuts    = $false
$NoShims        = $false
$SkipMain       = $false

# Разбор: -Имя значение | -Имя=значение | -Переключатель
$__argv = @{}
$__i = 0
while ($__i -lt $args.Count) {
    $__a = [string]$args[$__i]
    if ($__a.StartsWith('-')) {
        if ($__a -match '^-{1,2}([^=]+)=(.*)$') {
            $__argv[$matches[1]] = $matches[2]
            $__i++
            continue
        }
        $__name = $__a.TrimStart('-')
        $__next = if ($__i + 1 -lt $args.Count) { [string]$args[$__i + 1] } else { '' }
        if ($__next -eq '' -or $__next.StartsWith('-')) {
            $__argv[$__name] = $true
            $__i++
        } else {
            $__argv[$__name] = $__next
            $__i += 2
        }
    } else {
        $__i++
    }
}

if ($__argv.ContainsKey('Provider'))       { $Provider       = [string]$__argv['Provider'] }
if ($__argv.ContainsKey('Model'))          { $Model          = [string]$__argv['Model'] }
if ($__argv.ContainsKey('ApiKey'))         { $ApiKey         = [string]$__argv['ApiKey'] }
if ($__argv.ContainsKey('BaseUrl'))        { $BaseUrl        = [string]$__argv['BaseUrl'] }
if ($__argv.ContainsKey('AuthStyle'))      { $AuthStyle      = [string]$__argv['AuthStyle'] }
if ($__argv.ContainsKey('ContextWindow'))  { $ContextWindow  = [int]$__argv['ContextWindow'] }
if ($__argv.ContainsKey('Preset'))         { $Preset         = [string]$__argv['Preset'] }
if ($__argv.ContainsKey('ShortcutDirs'))   { $ShortcutDirs   = @(([string]$__argv['ShortcutDirs']) -split ',') }
if ($__argv.ContainsKey('Use1MContext'))   { $Use1MContext   = ([string]$__argv['Use1MContext'] -match '^(1|true|yes|y)$') }

if ($__argv.ContainsKey('NonInteractive'))    { $NonInteractive    = $true }
if ($__argv.ContainsKey('AskKeyOnly'))        { $AskKeyOnly        = $true }
if ($__argv.ContainsKey('Doctor'))            { $Doctor            = $true }
if ($__argv.ContainsKey('SkipClaudeInstall')) { $SkipClaudeInstall = $true }
if ($__argv.ContainsKey('NoSmokeTest'))       { $NoSmokeTest       = $true }
if ($__argv.ContainsKey('NoLaunch'))          { $NoLaunch          = $true }
if ($__argv.ContainsKey('NoPanel'))           { $NoPanel           = $true }
if ($__argv.ContainsKey('NoShortcuts'))       { $NoShortcuts       = $true }
if ($__argv.ContainsKey('NoShims'))           { $NoShims           = $true }
if ($__argv.ContainsKey('SkipMain'))          { $SkipMain          = $true }

if ($Provider -and $Provider -notin @('DeepSeek', 'OpenRouter', 'RouterAI', 'Custom')) {
    throw "Неизвестный провайдер: $Provider (DeepSeek, OpenRouter, RouterAI, Custom)"
}
if ($AuthStyle -and $AuthStyle -notin @('bearer', 'x-api-key')) {
    throw "Неизвестный стиль авторизации: $AuthStyle (bearer, x-api-key)"
}
if ($Preset -and $Preset -notin @('deepseek', 'openrouter', 'routerai', 'custom')) {
    throw "Неизвестный пресет: $Preset (deepseek, openrouter, routerai, custom)"
}

$ErrorActionPreference = 'Stop'

try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# ---------------------------------------------------------------------------
# Константы
# ---------------------------------------------------------------------------

$script:ClaudeDir  = Join-Path $env:USERPROFILE '.claude'
$script:ClaudeBin  = Join-Path $env:USERPROFILE '.local\bin'
$script:InstallUri = 'https://claude.ai/install.ps1'
$script:BootstrapUri = 'https://downloads.claude.ai/claude-code-releases/bootstrap.ps1'
# Тот же репозиторий, откуда пришёл этот скрипт: нужен, когда установщик
# запущен через `irm | Invoke-Expression` и рядом нет папки panel.
$script:RepoRaw = 'https://raw.githubusercontent.com/denisagilev-creator/claude-code-win-setup/main'

# На кривых машинах переменные вида %LOCALAPPDATA% могут быть пустыми — тогда
# Join-Path даёт относительный путь, и установщик начинает искать файлы в
# текущей папке. Подставляем осмысленные значения.
$script:LocalAppData = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { Join-Path $env:USERPROFILE 'AppData\Local' }
$script:RoamingAppData = if ($env:APPDATA) { $env:APPDATA } else { Join-Path $env:USERPROFILE 'AppData\Roaming' }
$script:ProgramFilesDir = if ($env:ProgramFiles) { $env:ProgramFiles } else { 'C:\Program Files' }

$script:ProviderCatalog = @(
    [pscustomobject]@{
        Name         = 'DeepSeek'
        Slug         = 'deepseek'
        BaseUrl      = 'https://api.deepseek.com/anthropic'
        DefaultModel = 'deepseek-flash'
        Models       = @('deepseek-flash', 'deepseek-v4-pro')
        KeyHint      = 'https://platform.deepseek.com/api_keys'
        ModelHint    = 'https://api-docs.deepseek.com/'
        Default1M    = $true
        AskBaseUrl   = $false
    },
    [pscustomobject]@{
        Name         = 'OpenRouter'
        Slug         = 'openrouter'
        BaseUrl      = 'https://openrouter.ai/api'
        DefaultModel = 'deepseek/deepseek-v4.1-flash'
        Models       = @('deepseek/deepseek-v4.1-flash', 'deepseek/deepseek-v4.1-flash-1017')
        KeyHint      = 'https://openrouter.ai/keys'
        ModelHint    = 'https://openrouter.ai/models'
        Default1M    = $true
        AskBaseUrl   = $false
    },
    [pscustomobject]@{
        Name         = 'RouterAI'
        Slug         = 'routerai'
        BaseUrl      = 'https://routerai.com/api'
        DefaultModel = 'deepseek/deepseek-v4.1-flash'
        Models       = @('deepseek/deepseek-v4.1-flash', 'deepseek/deepseek-v4.1-flash-1017')
        KeyHint      = 'https://routerai.com'
        ModelHint    = 'https://routerai.com/models'
        Default1M    = $false
        AskBaseUrl   = $true
    },
    [pscustomobject]@{
        Name         = 'Custom'
        Slug         = 'custom'
        BaseUrl      = ''
        DefaultModel = 'claude-sonnet-4-5'
        Models       = @()
        KeyHint      = 'ключ вашего endpoint-а'
        ModelHint    = 'имя модели в том же виде, в каком её отдаёт ваш endpoint'
        Default1M    = $false
        AskBaseUrl   = $true
    }
)

# Готовые связки «провайдер + модель» для параметра -Preset.
$script:Presets = @{
    'deepseek'   = @{ Provider = 'DeepSeek';   Model = 'deepseek-flash';                BaseUrl = '' }
    'openrouter' = @{ Provider = 'OpenRouter'; Model = 'deepseek/deepseek-v4.1-flash';   BaseUrl = '' }
    'routerai'   = @{ Provider = 'RouterAI';   Model = 'deepseek/deepseek-v4.1-flash';   BaseUrl = 'https://routerai.com/api' }
    'custom'     = @{ Provider = 'Custom';     Model = '';                                BaseUrl = '' }
}

# Признаки ключей по префиксу — чтобы предупредить о несовпадении ключа и endpoint-а.
$script:KeySignatures = @(
    [pscustomobject]@{ Pattern = '^sk-or-v1-'; Label = 'OpenRouter';    BaseUrl = 'https://openrouter.ai/api' }
    [pscustomobject]@{ Pattern = '^sk-ant-';   Label = 'Anthropic';    BaseUrl = 'https://api.anthropic.com' }
    [pscustomobject]@{ Pattern = '^sk-cp-';    Label = 'MiniMax';      BaseUrl = 'https://api.minimax.io/anthropic' }
    [pscustomobject]@{ Pattern = '^sk-[0-9a-f]{32}$'; Label = 'DeepSeek'; BaseUrl = 'https://api.deepseek.com/anthropic' }
)

# Шаблон альтернативного settings.json — БЕЗ СЕКРЕТОВ.
# Держится в двух местах: здесь (чтобы скрипт работал и через `irm | Invoke-Expression`, где нет
# доступа к файлам репозитория) и в templates/settings.template.json (чтобы его
# можно было прочитать глазами). Если файл рядом со скриптом есть — он и используется.
$script:EmbeddedTemplate = @'
{
  "env": {
    "ANTHROPIC_BASE_URL": "{{BASE_URL}}",
    "ANTHROPIC_MODEL": "{{MODEL}}",
    "ANTHROPIC_DEFAULT_SONNET_MODEL": "{{MODEL}}",
    "ANTHROPIC_DEFAULT_OPUS_MODEL": "{{MODEL}}",
    "ANTHROPIC_DEFAULT_HAIKU_MODEL": "{{MODEL}}",
    "CLAUDE_CODE_AUTO_COMPACT_WINDOW": "{{CONTEXT_WINDOW}}",
    "CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS": "1",
    "ENABLE_TOOL_SEARCH": "false"
  },
  "model": "sonnet",
  "effortLevel": "high",
  "permissions": {
    "allow": [
      "Bash(git status*)",
      "Bash(git diff*)",
      "Bash(git log*)"
    ]
  }
}
'@

# ---------------------------------------------------------------------------
# Вывод
# ---------------------------------------------------------------------------

function Write-Step { param([string]$Text) Write-Host "▸ $Text" -ForegroundColor Cyan }
function Write-Ok   { param([string]$Text) Write-Host "✓ $Text" -ForegroundColor Green }
function Write-Warn { param([string]$Text) Write-Host "! $Text" -ForegroundColor Yellow }
function Write-Fail { param([string]$Text) Write-Host "✗ $Text" -ForegroundColor Red }
function Write-Note { param([string]$Text) Write-Host "  $Text" -ForegroundColor DarkGray }

# ---------------------------------------------------------------------------
# Файловые помощники
# ---------------------------------------------------------------------------

function Get-SettingsTemplate {
    if ($PSScriptRoot) {
        $candidate = Join-Path $PSScriptRoot 'templates\settings.template.json'
        if (Test-Path -LiteralPath $candidate) {
            return (Get-Content -LiteralPath $candidate -Raw -Encoding UTF8)
        }
    }
    return $script:EmbeddedTemplate
}

function Set-FileContent {
    <# Пишет текст в файл с явной кодировкой — чтобы не словить сюрприз с BOM. #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Content,
        [ValidateSet('utf8', 'utf8bom', 'utf16le', 'ascii')][string]$Encoding = 'utf8'
    )

    switch ($Encoding) {
        'utf8'    { $enc = New-Object System.Text.UTF8Encoding($false) }
        'utf8bom' { $enc = New-Object System.Text.UTF8Encoding($true) }
        'utf16le' { $enc = New-Object System.Text.UnicodeEncoding($false, $true) }
        'ascii'   { $enc = [System.Text.Encoding]::ASCII }
    }

    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($Path, $Content, $enc)
}

function Get-FileWithEncoding {
    <# Читает файл и возвращает @{ Text; Encoding }, сохраняя исходную кодировку. #>
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return @{ Text = ''; Encoding = 'utf8' }
    }

    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        return @{ Text = [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3); Encoding = 'utf8bom' }
    }
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        return @{ Text = [System.Text.Encoding]::Unicode.GetString($bytes, 2, $bytes.Length - 2); Encoding = 'utf16le' }
    }
    return @{ Text = [System.Text.Encoding]::UTF8.GetString($bytes); Encoding = 'utf8' }
}

function Backup-File {
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $stamp  = Get-Date -Format 'yyyyMMdd-HHmmss'
    $target = "$Path.bak-$stamp"
    Copy-Item -LiteralPath $Path -Destination $target -Force
    return $target
}

function Protect-KeyFile {
    <# Закрывает доступ к файлу с ключом: только текущий пользователь, SYSTEM и
       администраторы. Используются SID, а не имена групп — чтобы работало и на
       нерусской Windows. #>
    param([Parameter(Mandatory)][string]$Path)

    try {
        $acl = Get-Acl -LiteralPath $Path
        $acl.SetAccessRuleProtection($true, $false)   # наследование выключить
        foreach ($rule in @($acl.Access)) { [void]$acl.RemoveAccessRule($rule) }

        $sids = @(
            [System.Security.Principal.WindowsIdentity]::GetCurrent().User,
            (New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')),
            (New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544'))
        )
        foreach ($sid in $sids) {
            $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
                $sid, [System.Security.AccessControl.FileSystemRights]::FullControl,
                [System.Security.AccessControl.AccessControlType]::Allow)
            [void]$acl.AddAccessRule($rule)
        }

        Set-Acl -LiteralPath $Path -AclObject $acl
        return $true
    } catch {
        Write-Warn "Не удалось закрыть доступ к файлу ключа: $($_.Exception.Message)"
        return $false
    }
}

# ---------------------------------------------------------------------------
# Профиль PowerShell
# ---------------------------------------------------------------------------

function Get-ShellProfilePath {
    <# Путь профиля текущей оболочки. Если $PROFILE недоступен (редкие
       окружения) — считаем путь вручную. #>
    $path = $null
    try { $path = $PROFILE.CurrentUserCurrentHost } catch { $path = $null }

    if ([string]::IsNullOrWhiteSpace($path)) {
        $dir = if ($PSVersionTable.PSEdition -eq 'Core') { 'Documents\PowerShell' } else { 'Documents\WindowsPowerShell' }
        $path = Join-Path $HOME ($dir + '\Microsoft.PowerShell_profile.ps1')
    }
    return $path
}

function Get-ProfilePathOfShell {
    <# Путь профиля другой оболочки: спрашиваем у неё самой. #>
    param([Parameter(Mandatory)][string]$Exe)

    # Внутри только одинарные кавычки: двойные не выживают при передаче
    # аргумента нативной команде — PowerShell переписывает их, и команда падает.
    $probeCmd = '$p=$PROFILE.CurrentUserCurrentHost; ' +
                'if([string]::IsNullOrWhiteSpace($p)){' +
                '$d=if($PSVersionTable.PSEdition -eq ''Core''){''Documents\PowerShell''}else{''Documents\WindowsPowerShell''};' +
                '$p=Join-Path $HOME ($d+''\Microsoft.PowerShell_profile.ps1'')}; $p'

    try {
        $probe = & $Exe -NoProfile -Command $probeCmd 2>$null
    } catch {
        return $null
    }

    if (-not $probe) { return $null }
    $first = ($probe | Select-Object -First 1)
    if (-not $first) { return $null }
    return $first.ToString().Trim()
}

function Get-ProviderBlock {
    <# Управляемый блок: команда запуска конкретного провайдера. #>
    param(
        [Parameter(Mandatory)][string]$Slug,
        [Parameter(Mandatory)][string]$SettingsFileName,
        [Parameter(Mandatory)][string]$KeyFileName
    )

    return @"
# >>> claude-code-setup (managed) v1:$Slug >>>
function claude-$Slug {
    `$keyFile = "`$HOME\.claude\$KeyFileName"
    if (Test-Path -LiteralPath `$keyFile) {
        foreach (`$line in Get-Content -LiteralPath `$keyFile) {
            if (`$line -match '^\s*([^#=\s]+)\s*=\s*(.*)$') {
                [Environment]::SetEnvironmentVariable(`$matches[1], `$matches[2].Trim(), 'Process')
            }
        }
    }
    claude --settings "`$HOME\.claude\$SettingsFileName" @args
}
# <<< claude-code-setup (managed) v1:$Slug <<<
"@
}

function Get-AliasBlock {
    <# Управляемый блок: универсальная команда на последний установленный профиль. #>
    param([Parameter(Mandatory)][string]$TargetSlug)

    return @"
# >>> claude-code-setup (managed) v1:ai >>>
function claude-ai {
    if (Get-Command 'claude-$TargetSlug' -ErrorAction SilentlyContinue) { claude-$TargetSlug @args } else { claude @args }
}
# <<< claude-code-setup (managed) v1:ai <<<
"@
}

function Install-ProfileBlock {
    <# Заменяет управляемые блоки в профиле, сохраняя остальное содержимое и кодировку. #>
    param(
        [Parameter(Mandatory)][string]$ProfilePath,
        [Parameter(Mandatory)][string[]]$Slugs,
        [Parameter(Mandatory)][string]$Block
    )

    if ([string]::IsNullOrWhiteSpace($ProfilePath)) {
        throw 'Путь к профилю определить не удалось.'
    }

    $existing = Get-FileWithEncoding -Path $ProfilePath
    $text     = $existing.Text

    foreach ($s in $Slugs) {
        $pattern = '(?ms)^[ \t]*# >>> claude-code-setup \(managed\) v1:' + [regex]::Escape($s) +
                   ' >>>.*?^[ \t]*# <<< claude-code-setup \(managed\) v1:' + [regex]::Escape($s) + ' <<<[ \t]*\r?\n?'
        $text = [regex]::Replace($text, $pattern, '')
    }

    if ($text.Length -gt 0 -and -not $text.EndsWith("`n")) { $text += "`r`n" }
    $text = $text.TrimEnd() + "`r`n`r`n" + $Block.Trim() + "`r`n"

    $backup = Backup-File -Path $ProfilePath
    Set-FileContent -Path $ProfilePath -Content $text -Encoding $existing.Encoding

    return $backup
}

function Get-TargetProfiles {
    <# Все профили PowerShell, которые стоит править: текущая оболочка,
       Windows PowerShell 5.1 и PowerShell 7 (если есть). #>
    $targets = New-Object System.Collections.Generic.List[object]

    try {
        $current = Get-ShellProfilePath
        if ($current) { $targets.Add(@{ Path = $current; Name = 'текущая оболочка' }) }
    } catch { }

    $ps51 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (Test-Path -LiteralPath $ps51) {
        $p = Get-ProfilePathOfShell -Exe $ps51
        if ($p) { $targets.Add(@{ Path = $p; Name = 'Windows PowerShell 5.1' }) }
    }

    $pwsh = Get-Command 'pwsh' -ErrorAction SilentlyContinue
    if ($pwsh) {
        $p = Get-ProfilePathOfShell -Exe $pwsh.Source
        if ($p) { $targets.Add(@{ Path = $p; Name = 'PowerShell 7' }) }
    }

    return $targets
}

function Update-ShellProfiles {
    <# Обновляет профиль текущей оболочки + Windows PowerShell 5.1 + PowerShell 7.
       Профили других оболочек правятся из этого процесса: их путь узнаётся
       запуском самой оболочки, без исполнения скриптов в ней. #>
    param(
        [Parameter(Mandatory)][string]$Slug,
        [Parameter(Mandatory)][string]$SettingsFileName,
        [Parameter(Mandatory)][string]$KeyFileName,
        [string[]]$ExtraBlocks = @(),
        [string[]]$ExtraSlugs  = @()
    )

    $providerBlock = Get-ProviderBlock -Slug $Slug -SettingsFileName $SettingsFileName -KeyFileName $KeyFileName
    $aliasBlock    = Get-AliasBlock -TargetSlug $Slug

    $parts = @($providerBlock.Trim(), $aliasBlock.Trim())
    $parts += $ExtraBlocks
    $combined = $parts -join "`r`n`r`n"

    $slugs = @($Slug, 'ai') + $ExtraSlugs
    $done  = @{}
    $updated = New-Object System.Collections.Generic.List[string]

    foreach ($target in (Get-TargetProfiles)) {
        if ($done.ContainsKey($target.Path.ToLower())) { continue }
        try {
            Install-ProfileBlock -ProfilePath $target.Path -Slugs $slugs -Block $combined | Out-Null
            $done[$target.Path.ToLower()] = $true
            $updated.Add($target.Name)
        } catch {
            Write-Warn "Не удалось обновить профиль $($target.Name): $($_.Exception.Message)"
        }
    }

    return $updated
}

# ---------------------------------------------------------------------------
# PATH
# ---------------------------------------------------------------------------

function Ensure-PathEntry {
    <# Добавляет каталог в пользовательский PATH и в PATH текущей сессии.
       -SessionOnly — только в текущий процесс (для тестов). #>
    param(
        [Parameter(Mandatory)][string]$Directory,
        [switch]$SessionOnly
    )

    if (-not $Directory) { return }
    if (-not (Test-Path -LiteralPath $Directory)) { return }

    if (-not $SessionOnly) {
        $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
        if ($null -eq $userPath) { $userPath = '' }
        $parts = $userPath -split ';' | Where-Object { $_ -ne '' }

        if (-not ($parts | Where-Object { $_.TrimEnd('\') -ieq $Directory.TrimEnd('\') })) {
            try {
                [Environment]::SetEnvironmentVariable('Path', (($parts + $Directory) -join ';'), 'User')
                Write-Ok "Добавлено в пользовательский PATH: $Directory"
            } catch {
                Write-Warn "Не удалось изменить пользовательский PATH: $($_.Exception.Message)"
            }
        }
    }

    $sessionParts = $env:Path -split ';' | Where-Object { $_ -ne '' }
    if (-not ($sessionParts | Where-Object { $_.TrimEnd('\') -ieq $Directory.TrimEnd('\') })) {
        $env:Path = (($sessionParts + $Directory) -join ';')
    }
}

function Ensure-BinOnPath {
    <# Добавляет %USERPROFILE%\.local\bin в PATH. #>
    Ensure-PathEntry -Directory $script:ClaudeBin
}

# ---------------------------------------------------------------------------
# Установка Claude Code
# ---------------------------------------------------------------------------

function Get-ClaudeCandidates {
    <# Каталоги, где может лежать CLI. Важно: после npm это %APPDATA%\npm,
       после winget — %LOCALAPPDATA%\Microsoft\WinGet\Links. #>
    return @(
        (Join-Path $script:ClaudeBin 'claude.exe'),
        (Join-Path $script:RoamingAppData 'npm\claude.cmd'),
        (Join-Path $script:LocalAppData 'Microsoft\WinGet\Links\claude.exe'),
        (Join-Path $script:ProgramFilesDir 'ClaudeCode\claude.exe')
    )
}

function Get-ClaudeCommand {
    <# Ищет CLI. ВАЖНО: .ps1-шим из npm (claude.ps1) не берём — при политике
       Restricted его нельзя выполнить, а рядом лежит claude.cmd, который
       запускается всегда. #>
    foreach ($c in (Get-ClaudeCandidates)) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }

    $cmd = Get-Command 'claude' -ErrorAction SilentlyContinue |
           Where-Object { $_.Source -and $_.Source -notlike '*.ps1' } |
           Select-Object -First 1
    if ($cmd) { return $cmd.Source }

    $wingetRoot = Join-Path $script:LocalAppData 'Microsoft\WinGet\Packages'
    if (Test-Path -LiteralPath $wingetRoot) {
        $hit = Get-ChildItem -LiteralPath $wingetRoot -Recurse -Depth 3 -Filter 'claude.exe' -ErrorAction SilentlyContinue |
               Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    return $null
}

function Test-IsPowerShellScript {
    <# Проверяет, что скачанное — именно PowerShell, а не HTML-страница.
       Без этой проверки установщик однажды выполнил HTML как код.
       Параметр без типа: массив байт должен дойти до проверки как есть. #>
    param($Content)

    # Ответ с application/octet-stream приходит массивом байт — декодируем.
    if ($Content -is [byte[]]) {
        $Content = [System.Text.Encoding]::UTF8.GetString($Content)
    }
    if (-not ($Content -is [string])) { return $false }
    if ([string]::IsNullOrWhiteSpace($Content)) { return $false }

    $head = $Content.Substring(0, [Math]::Min(500, $Content.Length))
    if ($head -match '^\s*<(?:!doctype|html|\?xml)') { return $false }
    if ($Content -match '(?i)<html[\s>]') { return $false }
    if ($Content -match '(?m)^\s*param\s*\(') { return $true }
    if ($Content -match '(?m)^\s*(function\s|Set-StrictMode|Invoke-WebRequest|Write-Host)') { return $true }
    return $false
}

function Refresh-Path {
    <# Пересобирает PATH процесса из реестра — чтобы найти только что
       установленное, чего в текущей сессии ещё нет. #>
    $parts = New-Object System.Collections.Generic.List[string]

    foreach ($scope in 'Machine', 'User') {
        $raw = [Environment]::GetEnvironmentVariable('Path', $scope)
        if (-not $raw) { continue }
        foreach ($p in ($raw -split ';')) {
            if ($p -and -not ($parts | Where-Object { $_.TrimEnd('\') -ieq $p.TrimEnd('\') })) { $parts.Add($p) }
        }
    }
    foreach ($p in ($env:Path -split ';')) {
        if ($p -and -not ($parts | Where-Object { $_.TrimEnd('\') -ieq $p.TrimEnd('\') })) { $parts.Add($p) }
    }

    $env:Path = ($parts -join ';')
}

function Protect-Diagnostic {
    <# Готовит текст ответа провайдера к показу: маскирует всё, что похоже
       на ключ, и обрезает длинные строки. Некоторые провайдеры echoes ключ
       в тексте ошибки — показывать его нельзя. #>
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) { return $Text }

    $masked = [regex]::Replace($Text, '(sk-[A-Za-z0-9._\-]{3})[A-Za-z0-9._\-]{3,}', '$1…')
    $masked = [regex]::Replace($masked, '(?i)(bearer\s+\S+|x-api-key[''":= ]+\S+)', '<скрыто>')
    $masked = [regex]::Replace($masked, '(?i)(api[-_]?key[''":= ]+)\S+', '$1<скрыто>')

    if ($masked.Length -gt 240) { $masked = $masked.Substring(0, 240) + '…' }
    return $masked
}

function Invoke-Native {
    <# Запускает нативную команду. Вывод в stderr не прерывает скрипт:
       npm и winget пишут туда предупреждения, а при ErrorActionPreference='Stop'
       такое предупреждение становится фатальной ошибкой. #>
    param(
        [Parameter(Mandatory)][string]$Exe,
        [string[]]$Arguments = @()
    )

    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $Exe @Arguments 2>&1
        return [pscustomobject]@{ Output = @($output); ExitCode = $LASTEXITCODE }
    } finally {
        $ErrorActionPreference = $prev
    }
}

function Install-ClaudeCodeViaNpm {
    <# Установка через npm. Бинарники Windows публикуются в самом npm
       (@anthropic-ai/claude-code-win32-x64), поэтому этот путь работает даже
       там, где downloads.claude.ai закрыт (403). #>
    Write-Step 'Пробую npm…'

    if (-not (Get-ToolCommand -Name 'npm')) {
        $winget = Get-Command 'winget' -ErrorAction SilentlyContinue
        if ($winget) {
            Write-Step 'Сначала ставлю Node.js…'
            $nodeRes = Invoke-Native -Exe $winget.Source -Arguments @(
                'install', '--id', 'OpenJS.NodeJS.LTS', '--exact',
                '--accept-package-agreements', '--accept-source-agreements')
            ($nodeRes.Output | Select-Object -Last 4) | ForEach-Object { Write-Note "  $_" }
            Refresh-Path
        }
    }

    $npm = Get-ToolCommand -Name 'npm'
    if (-not $npm) {
        Write-Warn 'npm недоступен, а Node.js не установился.'
        return $false
    }

    $res = Invoke-Native -Exe $npm -Arguments @('install', '-g', '@anthropic-ai/claude-code')
    if ($res.ExitCode -ne 0) {
        Write-Warn 'npm не справился:'
        ($res.Output | Select-Object -Last 8) | ForEach-Object { Write-Note "  $_" }
        return $false
    }

    # npm 11 может пропустить postinstall (политика allowScripts) — а он нужен:
    # именно он копирует нативный бинарник вместо заглушки в bin\claude.exe.
    $rootRes = Invoke-Native -Exe $npm -Arguments @('root', '-g')
    $npmRoot = ''
    if ($rootRes.ExitCode -eq 0 -and $rootRes.Output.Count -gt 0) {
        $npmRoot = ($rootRes.Output | Select-Object -Last 1).ToString().Trim()
    }
    if ($npmRoot) {
        $postInstall = Join-Path $npmRoot '@anthropic-ai\claude-code\install.cjs'
        if (Test-Path -LiteralPath $postInstall) {
            $node = Get-ToolCommand -Name 'node'
            if ($node) {
                $piRes = Invoke-Native -Exe $node -Arguments @($postInstall)
                if ($piRes.ExitCode -eq 0) {
                    Write-Ok 'postinstall выполнен: нативный бинарник подставлен'
                } else {
                    Write-Warn 'postinstall не отработал:'
                    ($piRes.Output | Select-Object -Last 6) | ForEach-Object { Write-Note "  $_" }
                }
            } else {
                Write-Warn 'Не найден node для запуска postinstall — команда claude может не заработать.'
            }
        }
    }

    Refresh-Path
    Ensure-PathEntry -Directory (Join-Path $script:RoamingAppData 'npm')
    return $true
}

function Install-ClaudeCode {
    <# Ставит Claude Code нативным установщиком; при неудаче — через winget,
       затем через npm (работает при закрытом downloads.claude.ai). #>
    Write-Step 'Устанавливаю Claude Code…'

    # 1. Нативный установщик. Адреса пробуем по очереди и выполняем только то,
    #    что действительно похоже на PowerShell-скрипт.
    foreach ($uri in @($script:InstallUri, $script:BootstrapUri)) {
        $content = $null
        try {
            $content = (Invoke-WebRequest -Uri $uri -UseBasicParsing -TimeoutSec 60).Content
        } catch {
            Write-Warn "Не удалось получить $uri : $($_.Exception.Message)"
            continue
        }

        if (-not (Test-IsPowerShellScript -Content $content)) {
            Write-Warn "По адресу $uri отдалось не приложение PowerShell (похоже на HTML) — не выполняю."
            continue
        }

        try {
            & ([scriptblock]::Create($content))
            break
        } catch {
            Write-Warn "Нативный установщик завершился с ошибкой: $($_.Exception.Message)"
        }
    }

    Refresh-Path
    Ensure-BinOnPath

    # 2. winget — запасной путь. Вывод не прячем: по нему видно, что именно сломалось.
    if (-not (Get-ClaudeCommand)) {
        $winget = Get-Command 'winget' -ErrorAction SilentlyContinue
        if ($winget) {
            Write-Step 'Пробую winget…'
            $wgRes = Invoke-Native -Exe $winget.Source -Arguments @(
                'install', '--id', 'Anthropic.ClaudeCode', '--exact',
                '--accept-package-agreements', '--accept-source-agreements')
            if ($wgRes.ExitCode -ne 0) {
                Write-Warn 'winget не справился:'
                ($wgRes.Output | Select-Object -Last 6) | ForEach-Object { Write-Note "  $_" }
            }
            Refresh-Path
            Ensure-BinOnPath
        }
    }

    # 3. npm — бинарники лежат в самом реестре npm, минуя downloads.claude.ai.
    if (-not (Get-ClaudeCommand)) {
        Write-Warn 'Канонические адреса Anthropic недоступны (обычно 403 в некоторых сетях) — ставлю через npm.'
        [void](Install-ClaudeCodeViaNpm)
        Refresh-Path
        Ensure-BinOnPath
    }

    $path = Get-ClaudeCommand
    if (-not $path) {
        Write-Fail 'Не удалось установить Claude Code.'
        Write-Note 'Установите вручную: npm install -g @anthropic-ai/claude-code'
        Write-Note 'или через winget: winget install Anthropic.ClaudeCode'
        Write-Note "или выполните: & ([scriptblock]::Create((irm $($script:BootstrapUri))))"
        return $false
    }

    Write-Ok "Claude Code: $path"
    return $true
}

# ---------------------------------------------------------------------------
# Проверки сети: endpoint и каталог моделей
# ---------------------------------------------------------------------------

function Get-HttpStatus {
    <# Достаёт HTTP-код из исключения Invoke-WebRequest (5.1 и 7 по-разному). #>
    param($Exception)

    $status = 0
    try {
        if ($Exception.Response -and $Exception.Response.StatusCode) {
            $status = [int]$Exception.Response.StatusCode
        } elseif ($Exception.StatusCode) {
            $status = [int]$Exception.StatusCode
        }
    } catch { }
    return $status
}

function Test-AnthropicEndpoint {
    <# Проверяет, что адрес отвечает как Anthropic Messages API.
       Ожидаем 401/403 (нужен ключ) или 400 (плохой запрос) — это признак,
       что путь верный. 404 — путь неверный, 0 — адрес недоступен. #>
    param([Parameter(Mandatory)][string]$BaseUrl)

    $uri  = "$($BaseUrl.TrimEnd('/'))/v1/messages"
    $body = '{"model":"probe","max_tokens":1,"messages":[{"role":"user","content":"ping"}]}'

    try {
        $resp = Invoke-WebRequest -Uri $uri -Method Post -Body $body -ContentType 'application/json' `
                                  -TimeoutSec 15 -UseBasicParsing -ErrorAction Stop
        return @{ Status = [int]$resp.StatusCode; Anthropic = $true; Detail = '' }
    } catch {
        $status = Get-HttpStatus -Exception $_.Exception
        if ($status -eq 0) {
            return @{ Status = 0; Anthropic = $false; Detail = $_.Exception.Message }
        }
        $anthropicLike = ($status -in 400, 401, 403, 422)
        return @{ Status = $status; Anthropic = $anthropicLike; Detail = $_.Exception.Message }
    }
}

function Get-ProviderModelCatalog {
    <# Каталог моделей провайдера. Работает там, где есть OpenAI-совместимый
       /v1/models (OpenRouter, RouterAI). Для остальных — $null, и используется
       статический список из пресета. #>
    param([Parameter(Mandatory)][string]$BaseUrl)

    $root = $BaseUrl.TrimEnd('/')
    $uris = @("$root/v1/models", "$root/models")

    foreach ($uri in $uris) {
        try {
            $resp = Invoke-RestMethod -Uri $uri -Method Get -TimeoutSec 15 -ErrorAction Stop

            $items = $null
            if ($resp -and ($resp.PSObject.Properties.Name -contains 'data')) {
                $items = $resp.data
            } elseif ($resp -is [System.Array]) {
                $items = $resp
            }
            if (-not $items -or $items.Count -eq 0) { continue }

            $list = @()
            foreach ($m in $items) {
                if (-not $m) { continue }
                $names = $m.PSObject.Properties.Name
                if (-not ($names -contains 'id')) { continue }

                $ctx = $null
                if ($names -contains 'context_length') {
                    $ctx = $m.context_length
                } elseif (($names -contains 'top_provider') -and $m.top_provider) {
                    $tpNames = $m.top_provider.PSObject.Properties.Name
                    if ($tpNames -contains 'max_completion_tokens') { $ctx = $m.top_provider.max_completion_tokens }
                }

                $list += [pscustomobject]@{ Id = [string]$m.id; Context = $ctx }
            }
            if ($list.Count -gt 0) { return $list }
        } catch { }
    }
    return $null
}

function Get-KeySignature {
    <# Пытается определить провайдера по виду ключа. #>
    param([Parameter(Mandatory)][string]$Key)

    foreach ($sig in $script:KeySignatures) {
        if ($Key -match $sig.Pattern) { return $sig }
    }
    return $null
}

# ---------------------------------------------------------------------------
# Ввод
# ---------------------------------------------------------------------------

function Read-Line {
    <# Вопрос пользователю. Если интерактивного ввода нет (перенаправленный
       stdin, CI) — понятная ошибка вместо зависания или NullReference. #>
    param([string]$Prompt)

    $answer = Read-Host -Prompt $Prompt
    if ($null -eq $answer) {
        throw "Нет интерактивного ввода ($Prompt). Запусти без перенаправления ввода или укажи всё параметрами."
    }
    return ([string]$answer).Trim()
}

function Read-Secret {
    param([string]$Prompt)
    $secure = Read-Host -Prompt $Prompt -AsSecureString
    if ($null -eq $secure) {
        throw "Нет интерактивного ввода ($Prompt). Укажи ключ параметром -ApiKey."
    }
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
    return $plain.Trim()
}

function Read-MaskedSecret {
    <# Ввод с маской: пользователь видит, что что-то вводит. Если консоль не
       умеет перехватывать клавиши (ISE, некоторые терминалы) — откат на
       Read-Host -AsSecureString. #>
    param([string]$Prompt)

    $sb = New-Object System.Text.StringBuilder
    $cancelled = $false
    $supported = $true

    try {
        Write-Host -NoNewline "$Prompt "
        while ($true) {
            $k = [Console]::ReadKey($true)
            if ($k.Key -eq 'Enter') { break }
            if ($k.Key -eq 'Escape') { $cancelled = $true; break }
            if ($k.Key -eq 'Backspace') {
                if ($sb.Length -gt 0) {
                    [void]$sb.Remove($sb.Length - 1, 1)
                    Write-Host "`b `b" -NoNewline
                }
                continue
            }
            if ([char]::IsControl($k.KeyChar)) { continue }
            [void]$sb.Append($k.KeyChar)
            Write-Host '*' -NoNewline
        }
        Write-Host ''
    } catch {
        $supported = $false
        Write-Host ''
    }

    if (-not $supported) { return (Read-Secret -Prompt $Prompt) }
    if ($cancelled) { throw 'Ввод отменён.' }
    return $sb.ToString().Trim()
}

function Select-Provider {
    if ($Provider) {
        return $script:ProviderCatalog | Where-Object { $_.Name -eq $Provider } | Select-Object -First 1
    }
    if ($NonInteractive) { throw 'Не указан -Provider (нужно для -NonInteractive).' }

    Write-Host ''
    Write-Host '  Провайдер API:' -ForegroundColor White
    Write-Host '   1) DeepSeek напрямую   https://api.deepseek.com/anthropic' -ForegroundColor Gray
    Write-Host '   2) OpenRouter          https://openrouter.ai/api' -ForegroundColor Gray
    Write-Host '   3) RouterAI            https://routerai.com/api   (оплата в рублях)' -ForegroundColor Gray
    Write-Host '   4) Свой Base URL       Anthropic-совместимый endpoint' -ForegroundColor Gray
    Write-Host ''
    Write-Note 'Для официального Anthropic выбери 4 и укажи base URL https://api.anthropic.com'

    while ($true) {
        $choice = Read-Line -Prompt '  Выбери провайдера (1-4)'
        switch ($choice) {
            '1' { return $script:ProviderCatalog[0] }
            '2' { return $script:ProviderCatalog[1] }
            '3' { return $script:ProviderCatalog[2] }
            '4' { return $script:ProviderCatalog[3] }
            default { Write-Warn 'Нужно число от 1 до 4.' }
        }
    }
}

function Select-BaseUrl {
    param([Parameter(Mandatory)]$Catalog)

    if ($BaseUrl) { return $BaseUrl.Trim().TrimEnd('/') }
    if (-not $Catalog.AskBaseUrl) { return $Catalog.BaseUrl }
    if ($AskKeyOnly) { throw "Для провайдера $($Catalog.Name) нужно указать -BaseUrl." }
    if ($NonInteractive) { throw 'Не указан -BaseUrl (нужно для -NonInteractive).' }

    Write-Host ''
    Write-Note 'Endpoint должен говорить на диалекте Anthropic Messages API: POST {base}/v1/messages'
    Write-Note 'OpenAI-совместимые /v1/chat/completions не подойдут.'
    Write-Note "По умолчанию для этого провайдера: $($Catalog.BaseUrl)"
    $answer = Read-Line -Prompt '  Base URL (Enter — по умолчанию)'
    if (-not $answer) { return $Catalog.BaseUrl }
    return $answer.TrimEnd('/')
}

function Select-Model {
    <# Возвращает @{ Id; Context }. Если у провайдера есть живой каталог моделей —
       показываем его и берём контекст оттуда. #>
    param(
        [Parameter(Mandatory)]$Catalog,
        [Parameter(Mandatory)][string]$BaseUrl
    )

    $live = $null
    try { $live = Get-ProviderModelCatalog -BaseUrl $BaseUrl } catch { $live = $null }

    if ($Model) {
        $known = $null
        if ($live) { $known = ($live | Where-Object { $_.Id -eq $Model } | Select-Object -First 1) }
        return [pscustomobject]@{ Id = $Model.Trim(); Context = $(if ($known) { $known.Context } else { $null }) }
    }
    if ($NonInteractive) { throw 'Не указан -Model (нужно для -NonInteractive).' }

    Write-Host ''
    if ($live -and $live.Count -gt 0) {
        $vendor = ''
        if ($Catalog.DefaultModel -match '^([^/]+)/') { $vendor = $matches[1] }

        $pool = $live
        if ($vendor) {
            $byVendor = @($live | Where-Object { $_.Id -like "$vendor/*" })
            if ($byVendor.Count -gt 0) { $pool = $byVendor }
        }

        $sorted = @($pool | Sort-Object -Property @{ Expression = { if ($_.Context) { $_.Context } else { 0 } }; Descending = $true })
        $show   = @($sorted | Select-Object -First 8)

        Write-Note "Каталог моделей провайдера (полный список — $($Catalog.ModelHint)):"
        $i = 1
        foreach ($m in $show) {
            $ctx = if ($m.Context) { "$($m.Context) токенов" } else { 'контекст неизвестен' }
            Write-Host ("   $i) " + $m.Id + "  ($ctx)") -ForegroundColor Gray
            $i++
        }
        Write-Note "По умолчанию: $($Catalog.DefaultModel)"

        $answer = Read-Line -Prompt '  Модель (Enter — по умолчанию, номер — из списка)'
        if (-not $answer) {
            $def = $live | Where-Object { $_.Id -eq $Catalog.DefaultModel } | Select-Object -First 1
            return [pscustomobject]@{ Id = $Catalog.DefaultModel; Context = $(if ($def) { $def.Context } else { $null }) }
        }
        if ($answer -match '^\d+$') {
            $idx = [int]$answer
            if ($idx -ge 1 -and $idx -le $show.Count) {
                return [pscustomobject]@{ Id = $show[$idx - 1].Id; Context = $show[$idx - 1].Context }
            }
            Write-Warn 'Нет модели с таким номером — беру модель по умолчанию.'
            return [pscustomobject]@{ Id = $Catalog.DefaultModel; Context = $null }
        }
        $custom = $live | Where-Object { $_.Id -eq $answer } | Select-Object -First 1
        return [pscustomobject]@{ Id = $answer; Context = $(if ($custom) { $custom.Context } else { $null }) }
    }

    Write-Note "Модель по умолчанию: $($Catalog.DefaultModel)"
    if ($Catalog.Models.Count -gt 0) {
        Write-Note "Известные варианты: $($Catalog.Models -join ', ')"
    }
    Write-Note "Список моделей: $($Catalog.ModelHint)"

    $answer = Read-Line -Prompt '  Модель (Enter — по умолчанию)'
    if (-not $answer) { return [pscustomobject]@{ Id = $Catalog.DefaultModel; Context = $null } }
    return [pscustomobject]@{ Id = $answer; Context = $null }
}

function Select-Use1M {
    param(
        [Parameter(Mandatory)]$Catalog,
        [AllowNull()][Nullable[int]]$KnownContext
    )

    if ($null -ne $Use1MContext) { return [bool]$Use1MContext }

    # Каталог провайдера знает реальное окно модели — решение принимаем сами.
    if ($null -ne $KnownContext -and $KnownContext -gt 0) {
        $use = ($KnownContext -ge 1000000)
        Write-Note "Провайдер указал окно модели: $KnownContext токенов."
        return $use
    }

    # Для известных пресетов ответ и так известен — не мучаем вопросом.
    if ($AskKeyOnly -or $Catalog.Name -ne 'Custom') { return [bool]$Catalog.Default1M }
    if ($NonInteractive) { return [bool]$Catalog.Default1M }

    Write-Host ''
    Write-Note 'Контекстное окно — сколько текста Claude Code держит в диалоге, прежде чем'
    Write-Note 'сжать историю. У большинства моделей доступно 1 000 000 токенов.'
    $answer = (Read-Line -Prompt '  Включить окно 1 000 000 токенов? (Y/n)').ToLower()
    if (-not $answer) { return [bool]$Catalog.Default1M }
    return ($answer -notlike 'n*')
}

function Select-ApiKey {
    param([Parameter(Mandatory)]$Catalog)

    if ($ApiKey) { return $ApiKey.Trim() }
    if ($NonInteractive) { throw 'Не указан -ApiKey (нужно для -NonInteractive).' }

    Write-Host ''
    Write-Note "Ключ: $($Catalog.KeyHint)"
    return (Read-MaskedSecret -Prompt '  API-ключ (ввод скрыт): ')
}

# ---------------------------------------------------------------------------
# Файлы в ~/.claude
# ---------------------------------------------------------------------------

function New-SettingsFile {
    <# Пишет settings.<slug>.json. Секретов в нём нет. #>
    param(
        [Parameter(Mandatory)]$Catalog,
        [Parameter(Mandatory)][string]$ModelId,
        [Parameter(Mandatory)][int]$Window
    )

    $template = Get-SettingsTemplate

    $map = @{
        '{{BASE_URL}}'       = $Catalog.BaseUrl
        '{{MODEL}}'          = $ModelId
        '{{CONTEXT_WINDOW}}' = [string]$Window
    }
    foreach ($k in $map.Keys) { $template = $template.Replace($k, $map[$k]) }

    $parsed = $template | ConvertFrom-Json -ErrorAction Stop   # валидация JSON

    $dir = $script:ClaudeDir
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $fileName = "settings.$($Catalog.Slug).json"
    $path     = Join-Path $dir $fileName

    $backup = Backup-File -Path $path
    $json   = $parsed | ConvertTo-Json -Depth 10
    Set-FileContent -Path $path -Content ($json + "`r`n") -Encoding 'utf8'

    Write-Ok "Создан файл настроек: $path"
    if ($backup) { Write-Note "Бэкап прежнего: $backup" }

    return $path
}

function New-KeyFile {
    <# Пишет cc-<slug>.env с ключом и закрывает доступ к файлу. #>
    param(
        [Parameter(Mandatory)][string]$Slug,
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][string]$AuthStyle
    )

    $dir = $script:ClaudeDir
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $varName  = if ($AuthStyle -eq 'x-api-key') { 'ANTHROPIC_API_KEY' } else { 'ANTHROPIC_AUTH_TOKEN' }
    $fileName = "cc-$Slug.env"
    $path     = Join-Path $dir $fileName

    $backup = Backup-File -Path $path
    Set-FileContent -Path $path -Content ("$varName=$Token`r`n") -Encoding 'utf8'

    [void](Protect-KeyFile -Path $path)

    Write-Ok "Создан файл ключа: $path"
    if ($backup) { Write-Note "Бэкап прежнего: $backup" }

    return $path
}

function Import-KeyFile {
    <# Кладёт переменные из cc-<slug>.env в окружение текущего процесса. #>
    param([Parameter(Mandatory)][string]$Path)

    foreach ($line in Get-Content -LiteralPath $Path) {
        if ($line -match '^\s*([^#=\s]+)\s*=\s*(.*)$') {
            [Environment]::SetEnvironmentVariable($matches[1], $matches[2].Trim(), 'Process')
        }
    }
}

# ---------------------------------------------------------------------------
# Проверка ключа реальным запросом
# ---------------------------------------------------------------------------

function Test-ProviderKey {
    <# Короткий запрос к провайдеру. Возвращает:
         Ok          — провайдер ответил;
         Unauthorized — ключ отклонён (401);
         Unknown     — не удалось понять (нет сети, не пройдена первичная настройка). #>
    param(
        [Parameter(Mandatory)][string]$ClaudePath,
        [Parameter(Mandatory)][string]$SettingsPath,
        [Parameter(Mandatory)][string]$KeyFile,
        [int]$TimeoutSec = 60
    )

    Import-KeyFile -Path $KeyFile

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    if ($ClaudePath -match '\.(cmd|bat)$') {
        # npm на Windows ставит шим claude.cmd — его нельзя запускать напрямую
        $psi.FileName  = $env:ComSpec
        $psi.Arguments = '/c "' + $ClaudePath + '" --settings "' + $SettingsPath + '" -p "ok"'
    } else {
        $psi.FileName  = $ClaudePath
        $psi.Arguments = '--settings "' + $SettingsPath + '" -p "ok"'
    }
    $psi.UseShellExecute  = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true
    $psi.CreateNoWindow = $true

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi

    try {
        [void]$proc.Start()
    } catch {
        return @{ Ok = $false; Unauthorized = $false; Output = $_.Exception.Message; Raw = '' }
    }

    # Асинхронное чтение — иначе буфер переполнится и процесс зависнет.
    $outTask = $proc.StandardOutput.ReadToEndAsync()
    $errTask = $proc.StandardError.ReadToEndAsync()

    if (-not $proc.WaitForExit($TimeoutSec * 1000)) {
        try { $proc.Kill() } catch { }
        return @{ Ok = $false; Unauthorized = $false; Output = "провайдер не ответил за $TimeoutSec с"; Raw = '' }
    }

    $stdout = $outTask.Result
    $stderr = $errTask.Result
    $raw    = $stdout + "`n" + $stderr

    # Ловим и ответ провайдера (401), и локальную проверку Claude Code —
    # «Invalid Authorization header value», «Invalid auth token» и т.п.
    $unauthorized = $raw -match '(?i)401|unauthoriz|authentication_error|invalid[_ ]api[_ ]key|invalid\s+authoriz|invalid\s+auth\s+token|fix external auth'
    $ok = ($proc.ExitCode -eq 0) -and ($stdout.Trim().Length -gt 0) -and (-not $unauthorized)

    return @{ Ok = $ok; Unauthorized = $unauthorized; Output = $stdout.Trim(); Raw = $raw }
}

# ---------------------------------------------------------------------------
# Финальная инструкция
# ---------------------------------------------------------------------------

function Wait-LaunchDecision {
    <# Ждём, пока человек прочитает итоговую информацию: Enter — запустить
       Claude Code в этом же окне, Esc — выйти без запуска. Если консоль не
       умеет перехватывать клавиши (перенаправленный ввод) — спрашиваем текстом. #>
    Write-Host '  Нажми Enter, чтобы запустить Claude Code с этими настройками.' -ForegroundColor Green
    Write-Host '  Esc — выйти без запуска.' -ForegroundColor DarkGray

    try {
        while ($true) {
            $key = [Console]::ReadKey($true)
            if ($key.Key -eq 'Enter') { return 'launch' }
            if ($key.Key -eq 'Escape') { return 'exit' }
        }
    } catch {
        $answer = (Read-Line -Prompt '  Enter — запустить, n — выйти').ToLower()
        if ($answer -eq 'n') { return 'exit' }
        return 'launch'
    }
}

function Test-ProfileWillLoad {
    <# При политике Restricted профиль PowerShell не выполняется — значит,
       функции claude-* в нём не появятся. #>
    $policy = 'Unknown'
    try { $policy = [string](Get-ExecutionPolicy -Scope CurrentUser -ErrorAction SilentlyContinue) } catch { }
    if ($policy -eq 'Restricted') { return $false }
    return $true
}

function New-LauncherShims {
    <# Запускатели .cmd в ~/.claude/bin. Работают при ЛЮБОЙ политике выполнения
       (политика относится только к .ps1), поэтому не зависят от профиля. #>
    param([Parameter(Mandatory)][string]$Slug)

    $binDir = Join-Path $script:ClaudeDir 'bin'
    if (-not (Test-Path -LiteralPath $binDir)) { New-Item -ItemType Directory -Path $binDir -Force | Out-Null }

    $cfgDir = $script:ClaudeDir

    $cli = ''
    if (Get-Command Get-ClaudeCommand -ErrorAction SilentlyContinue) { $cli = Get-ClaudeCommand }
    if (-not $cli) { $cli = 'claude' }

    $profileShim = @"
@echo off
REM Claude Code with the $Slug profile. Works under any execution policy.
setlocal
set "CLAUDE=$cli"
if not exist "%CLAUDE%" set "CLAUDE=claude"
if exist "$cfgDir\cc-$Slug.env" for /f "usebackq eol=# tokens=1,* delims==" %%K in ("$cfgDir\cc-$Slug.env") do set "%%K=%%*"
"%CLAUDE%" --settings "$cfgDir\settings.$Slug.json" %*
"@
    Set-FileContent -Path (Join-Path $binDir "claude-$Slug.cmd") -Content $profileShim -Encoding 'ascii'

    $lastShim = @"
@echo off
REM Claude Code with the most recently installed profile.
setlocal
set "SLUG="
if exist "$cfgDir\cc-last.txt" set /p SLUG=<"$cfgDir\cc-last.txt"
if not defined SLUG (
  echo No profile found - run install.ps1 again.
  exit /b 1
)
call "%~dp0claude-%%SLUG%%.cmd" %*
"@
    Set-FileContent -Path (Join-Path $binDir 'claude-ai.cmd') -Content $lastShim -Encoding 'ascii'

    $panelShim = @"
@echo off
REM Claude Code control panel.
start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "$cfgDir\panel\open-panel.ps1" %*
"@
    Set-FileContent -Path (Join-Path $binDir 'claude-panel.cmd') -Content $panelShim -Encoding 'ascii'

    Set-FileContent -Path (Join-Path $script:ClaudeDir 'cc-last.txt') -Content ($Slug + "`r`n") -Encoding 'ascii'

    Ensure-PathEntry -Directory $binDir
    Write-Ok "Запускатели .cmd: $binDir (работают при любой политике выполнения)"
}

function Get-NpmClaudeCodeInfo {
    <# Состояние нативного бинарника внутри npm-пакета Claude Code.
       Заглушка — около 1 КБ, настоящий бинарник — сотни мегабайт. #>
    $info = [pscustomobject]@{
        Root          = ''
        BinaryPath    = ''
        BinarySizeMB  = 0
        PlatformPath  = ''
        PlatformSizeMB = 0
        Broken        = $false
        PackageFound  = $false
    }

    $npm = Get-ToolCommand -Name 'npm'
    if (-not $npm) { return $info }

    $rootRes = Invoke-Native -Exe $npm -Arguments @('root', '-g')
    if ($rootRes.ExitCode -ne 0 -or -not $rootRes.Output) { return $info }
    $npmRoot = ($rootRes.Output | Select-Object -Last 1).ToString().Trim()
    if (-not $npmRoot) { return $info }
    $info.Root = $npmRoot

    $pkgDir = Join-Path $npmRoot '@anthropic-ai\claude-code'
    $info.PackageFound = (Test-Path -LiteralPath $pkgDir)

    $bin = Join-Path $pkgDir 'bin\claude.exe'
    if (Test-Path -LiteralPath $bin) {
        $info.BinaryPath   = $bin
        $info.BinarySizeMB = [math]::Round((Get-Item -LiteralPath $bin).Length / 1MB, 2)
        $info.Broken       = ($info.BinarySizeMB -lt 10)
    } else {
        $info.Broken = $true
    }

    # Настоящий бинарник лежит в отдельном платформенном пакете.
    foreach ($name in '@anthropic-ai\claude-code-win32-x64', '@anthropic-ai\claude-code-win32-arm64') {
        $dir = Join-Path $npmRoot $name
        if (Test-Path -LiteralPath (Join-Path $dir 'claude.exe')) {
            $info.PlatformPath   = Join-Path $dir 'claude.exe'
            $info.PlatformSizeMB = [math]::Round((Get-Item -LiteralPath $info.PlatformPath).Length / 1MB, 2)
            break
        }
    }
    return $info
}

function Test-NpmClaudeCodeBroken {
    <# npm 11 может не выполнить postinstall (новая политика allowScripts).
       Тогда в пакете остаётся 1-килобайтная заглушка вместо настоящего
       бинарника, и claude умеет только --print. Возвращает $true, если так. #>
    $info = Get-NpmClaudeCodeInfo
    if (-not $info.PackageFound) { return $false }
    return [bool]$info.Broken
}

function Repair-NpmClaudeCode {
    <# Восстанавливает нативный бинарник Claude Code в npm-пакете.

       Никакой сторонний код не выполняется: платформенный пакет
       (@anthropic-ai/claude-code-win32-x64) кладёт настоящий claude.exe (295 МБ)
       в node_modules, мы просто копируем его на место 1-килобайтной заглушки
       в bin\. #>

    $npm = Get-ToolCommand -Name 'npm'
    if (-not $npm) { return $false }

    $rootRes = Invoke-Native -Exe $npm -Arguments @('root', '-g')
    if ($rootRes.ExitCode -ne 0 -or -not $rootRes.Output) { return $false }
    $npmRoot = ($rootRes.Output | Select-Object -Last 1).ToString().Trim()
    if (-not $npmRoot) { return $false }

    # 1. Находим платформенный пакет с настоящим бинарником.
    $platformPkg = $null
    foreach ($name in '@anthropic-ai\claude-code-win32-x64', '@anthropic-ai\claude-code-win32-arm64') {
        $dir = Join-Path $npmRoot $name
        if (Test-Path -LiteralPath $dir) { $platformPkg = $dir; break }
    }

    # 2. Его нет — ставим явно (это обычный npm install, без запуска скриптов пакета).
    if (-not $platformPkg) {
        [void](Invoke-Native -Exe $npm -Arguments @('install', '-g', '@anthropic-ai/claude-code-win32-x64'))
        $platformPkg = Join-Path $npmRoot '@anthropic-ai\claude-code-win32-x64'
        if (-not (Test-Path -LiteralPath $platformPkg)) { return $false }
    }

    $source = Join-Path $platformPkg 'claude.exe'
    if (-not (Test-Path -LiteralPath $source)) { return $false }
    if ((Get-Item -LiteralPath $source).Length -lt 10MB) { return $false }

    # 3. Копируем настоящий бинарник на место заглушки.
    $target    = Join-Path $npmRoot '@anthropic-ai\claude-code\bin\claude.exe'
    $targetDir = Split-Path -Parent $target
    if (-not (Test-Path -LiteralPath $targetDir)) { New-Item -ItemType Directory -Path $targetDir -Force | Out-Null }
    Copy-Item -LiteralPath $source -Destination $target -Force

    return (Test-Path -LiteralPath $target)
}

function New-Shortcut {
    <# Создаёт .lnk. Только то, что уже лежит на диске — ничего не скачивает. #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Target,
        [string]$Arguments = '',
        [string]$WorkingDirectory = '',
        [string]$Description = '',
        [int]$WindowStyle = 1,
        [string]$IconLocation = ''
    )

    try {
        $shell = New-Object -ComObject WScript.Shell
        $link = $shell.CreateShortcut($Path)
        $link.TargetPath = $Target
        if ($Arguments)        { $link.Arguments = $Arguments }
        if ($WorkingDirectory) { $link.WorkingDirectory = $WorkingDirectory }
        if ($Description)      { $link.Description = $Description }
        $link.WindowStyle = $WindowStyle
        if ($IconLocation)     { $link.IconLocation = $IconLocation }
        $link.Save()
        [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
        return $true
    } catch {
        Write-Warn "Не удалось создать ярлык $(Split-Path -Leaf $Path) : $($_.Exception.Message)"
        return $false
    }
}

function Install-Shortcuts {
    <# Ярлыки на рабочем столе и в меню «Пуск»: запустить Claude Code и открыть
       панель управления. Автозапуска НЕТ — по клику, чтобы не держать фоновые
       процессы. #>

    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    # Не $home: это встроенная переменная PowerShell, ей нельзя присваивать.
    $homeDir = $env:USERPROFILE
    $binDir  = Join-Path $script:ClaudeDir 'bin'

    $icon = ''
    $cli = $null
    if (Get-Command Get-ClaudeCommand -ErrorAction SilentlyContinue) { $cli = Get-ClaudeCommand }
    if ($cli) { $icon = "$cli,0" }

    $desktop  = [Environment]::GetFolderPath('Desktop')
    $programs = [Environment]::GetFolderPath('Programs')

    # Куда кладём ярлыки. Пусто — рабочий стол и меню «Пуск».
    $dirs = @()
    if ($ShortcutDirs -and $ShortcutDirs.Count -gt 0) {
        $dirs = $ShortcutDirs
    } else {
        if ($desktop)   { $dirs += $desktop }
        if ($programs) { $dirs += $programs }
    }

    # Имена ярлыков: сначала русские, но на Windows с английской локалью
    # COM не может создать .lnk с нелатинским именем — тогда латинское.
    $panelNames = @('Панель Claude Code.lnk', 'Claude Code Panel.lnk')
    $claudeNames = @('Claude Code.lnk')

    $claudeLinks = @()
    $panelLinks  = @()
    foreach ($dir in $dirs) {
        if (-not $dir) { continue }
        foreach ($n in $claudeNames) { $claudeLinks += (Join-Path $dir $n) }
        foreach ($n in $panelNames)  { $panelLinks  += (Join-Path $dir $n) }
    }

    # Ярлык запускает .cmd-запускатель, а не функцию в профиле: при политике
    # Restricted профиль не грузится, а .cmd работает всегда.
    $claudeTarget = Join-Path $binDir 'claude-ai.cmd'
    foreach ($link in $claudeLinks) {
        [void](New-Shortcut -Path $link -Target $claudeTarget `
            -WorkingDirectory $homeDir `
            -Description 'Запустить Claude Code с последним установленным профилем' `
            -WindowStyle 1 -IconLocation $icon)
    }

    $panelTarget = Join-Path $binDir 'claude-panel.cmd'
    foreach ($dir in $dirs) {
        if (-not $dir) { continue }
        $made = $false
        foreach ($n in $panelNames) {
            $link = Join-Path $dir $n
            if (New-Shortcut -Path $link -Target $panelTarget `
                -WorkingDirectory $homeDir `
                -Description 'Панель управления Claude Code: профили, модели, запуск' `
                -WindowStyle 7 -IconLocation $icon) {
                $panelLinks += $link
                $made = $true
                break
            }
        }
        if (-not $made) { Write-Warn "Не удалось создать ярлык панели в $dir" }
    }

    return (@($claudeLinks) + @($panelLinks)).Count
}

function Install-Panel {
    <# Разворачивает локальную панель управления в ~/.claude/panel и возвращает
       блок с командой claude-panel для профиля PowerShell. #>

    $source = $null
    if ($PSScriptRoot) {
        $candidate = Join-Path $PSScriptRoot 'panel'
        if (Test-Path -LiteralPath $candidate) { $source = $candidate }
    }
    if (-not $source) {
        # Запуск через `irm | Invoke-Expression`: своих файлов рядом нет — забираем панель
        # из того же репозитория, откуда пришёл установщик. Только копируем,
        # ничего не выполняем.
        try {
            $source = Join-Path $env:TEMP ('cc-panel-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
            New-Item -ItemType Directory -Path $source -Force | Out-Null
            foreach ($name in 'server.ps1', 'index.html', 'open-panel.ps1') {
                Invoke-WebRequest -Uri "$($script:RepoRaw)/panel/$name" -UseBasicParsing -TimeoutSec 30 `
                                  -OutFile (Join-Path $source $name)
            }
            Write-Note 'Панель загружена из репозитория (установщик запущен без файла рядом).'
        } catch {
            Write-Warn "Не удалось получить панель управления: $($_.Exception.Message)"
            return $null
        }
    }

    $target = Join-Path $script:ClaudeDir 'panel'
    if (-not (Test-Path -LiteralPath $target)) { New-Item -ItemType Directory -Path $target -Force | Out-Null }

    foreach ($name in 'server.ps1', 'index.html', 'open-panel.ps1') {
        $src = Join-Path $source $name
        if (Test-Path -LiteralPath $src) {
            Copy-Item -LiteralPath $src -Destination (Join-Path $target $name) -Force
        }
    }
    # Сервер использует логику установщика — копируем и его.
    if ($PSCommandPath -and (Test-Path -LiteralPath $PSCommandPath)) {
        Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $target 'install.ps1') -Force
    }

    Write-Ok "Панель управления: $target"

    return @"
# >>> claude-code-setup (managed) v1:panel >>>
function claude-panel { & "`$HOME\.claude\panel\open-panel.ps1" }
# <<< claude-code-setup (managed) v1:panel <<<
"@
}

function Show-FinalInstructions {
    param(
        [Parameter(Mandatory)]$Catalog,
        [Parameter(Mandatory)][string]$ModelId,
        [Parameter(Mandatory)][string]$SettingsPath,
        [Parameter(Mandatory)][string]$KeyPath,
        [Parameter(Mandatory)][string[]]$ProfilesUpdated,
        [string]$KeyStatus = '',
        [switch]$HasPanel,
        [switch]$PanelOpened
    )

    Write-Host ''
    Write-Host '  ┌──────────────────────────────────────────────────────────────┐' -ForegroundColor Green
    Write-Host '  │  Готово                                                    │' -ForegroundColor Green
    Write-Host '  └──────────────────────────────────────────────────────────────┘' -ForegroundColor Green
    Write-Host ''
    Write-Note "Провайдер : $($Catalog.Name)"
    Write-Note "Модель    : $ModelId"
    Write-Note "Base URL  : $($Catalog.BaseUrl)"
    Write-Note "Контекст  : $ContextWindow токенов"
    Write-Note "Конфиг    : $SettingsPath"
    Write-Note "Ключ      : $KeyPath"
    if ($KeyStatus) { Write-Note "Проверка  : $KeyStatus" }
    Write-Host ''
    if ($HasPanel) {
        Write-Host '  Панель управления — главный вход:' -ForegroundColor White
        Write-Host ("    " + 'claude-panel'.PadRight(23) + '# профили, модель, ключ, проверка и запуск') -ForegroundColor Cyan
        if ($PanelOpened) {
            Write-Host ''
            Write-Host '  Панель уже открыта в браузере. Запусти Claude Code из неё —' -ForegroundColor Green
            Write-Host '  кнопкой «Запустить Claude Code».' -ForegroundColor Green
        }
        Write-Host ''
        Write-Host '  Можно и напрямую:' -ForegroundColor Gray
        Write-Host ("    " + 'claude-ai'.PadRight(23) + '# последний профиль') -ForegroundColor DarkGray
        Write-Host ("    " + ("claude-{0}" -f $Catalog.Slug).PadRight(23) + '# конкретный профиль') -ForegroundColor DarkGray
    } else {
        Write-Host '  Запуск:' -ForegroundColor White
        Write-Host ("    " + 'claude-ai'.PadRight(23) + '# последний установленный профиль') -ForegroundColor Cyan
        Write-Host ("    " + ("claude-{0}" -f $Catalog.Slug).PadRight(23) + '# конкретный профиль') -ForegroundColor Cyan
    }
    Write-Host ''

    if ($ProfilesUpdated -and $ProfilesUpdated.Count -gt 0) {
        Write-Host "  ✓ Команда добавлена в профили: $($ProfilesUpdated -join ', ')" -ForegroundColor Green
    }
    if ($HasPanel) {
        Write-Host ''
        Write-Host '  Ярлыки на рабочем столе:' -ForegroundColor White
        Write-Host '    Claude Code        — запустить сразу, с последним профилем' -ForegroundColor Cyan
        Write-Host '    Панель Claude Code — профили, модели, проверка ключа, запуск' -ForegroundColor Cyan
    }
    Write-Host '  Позже — в любом новом окне PowerShell просто набери claude-ai.' -ForegroundColor Gray
    Write-Host ''
    Write-Host '  Сменить ключ / модель / лимит контекста:' -ForegroundColor White
    Write-Note "  ключ     → правь $KeyPath"
    Write-Note "  модель   → правь $SettingsPath"
    Write-Note '  или снова запусти install.ps1 — файлы и команды обновятся,'
    Write-Note '  основной ~/.claude/settings.json не тронут'
    Write-Host ''
    Write-Host '  ⚠ Ключ хранится в отдельном файле открытым текстом — не коммить его и не пересылай.' -ForegroundColor Yellow
    Write-Host ''
    Write-Host '  🎤 Голосовой ввод: нажми Win + H в любом поле ввода.' -ForegroundColor Cyan
    Write-Note 'Это встроенная диктовка Windows — устанавливать ничего не нужно.'
    Write-Host ''
}

# ---------------------------------------------------------------------------
# Основной сценарий
# ---------------------------------------------------------------------------

function Get-ToolCommand {
    <# Ищет ИСПОЛНЯЕМЫЙ файл инструмента, а не .ps1-шим.
       npm в PowerShell — это npm.ps1, а при политике Restricted запуск .ps1
       запрещён. Есть npm.cmd рядом — он работает всегда. #>
    param([Parameter(Mandatory)][string]$Name)

    $cmd = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue |
           Where-Object { $_.Source -notlike '*.ps1' } | Select-Object -First 1
    if ($cmd) { return $cmd.Source }

    $cmd = Get-Command $Name -ErrorAction SilentlyContinue |
           Where-Object { $_.Source -and $_.Source -notlike '*.ps1' } | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    return $null
}

function Test-InstallerAvailability {
    <# Доступен ли НАСТОЯЩИЙ установщик Claude Code (а не просто хост).
       Хост может отвечать 200, а сам файл — отдавать 403 (гео-блокировка). #>
    foreach ($uri in @($script:InstallUri, $script:BootstrapUri)) {
        try {
            $resp = Invoke-WebRequest -Uri $uri -UseBasicParsing -TimeoutSec 12
            if (Test-IsPowerShellScript -Content $resp.Content) {
                return [pscustomobject]@{ Ok = $true; Uri = $uri; Detail = 'файл установщика отдаётся' }
            }
            return [pscustomobject]@{ Ok = $false; Uri = $uri; Detail = 'по адресу отдаётся не скрипт' }
        } catch {
            $status = Get-HttpStatus -Exception $_.Exception
            $detail = if ($status -gt 0) { "сервер ответил $status" } else { 'нет связи' }
            $last = $detail
        }
    }
    return [pscustomobject]@{ Ok = $false; Uri = ''; Detail = $last }
}

function Get-InstallPlan {
    <# Что установщик собирается сделать — с учётом того, что показала
       диагностика. Печатается ДО вопросов: человек видит план и понимает,
       что будет происходить. #>
    param([Parameter(Mandatory)]$Diag)

    $plan = [ordered]@{}

    $installerOk = ($null -ne $Diag.Installer -and $Diag.Installer.Ok)
    $installerDetail = $(if ($null -ne $Diag.Installer) { $Diag.Installer.Detail } else { 'не проверялось' })

    if ($Diag.ClaudeCode.Found) {
        $line = "уже установлен ($($Diag.ClaudeCode.Method))"
        if ($Diag.ClaudeCode.Method -eq 'npm' -and $Diag.ClaudeCode.NpmBinaryBroken) {
            $line += ' — вместо бинарника заглушка, восстановлю'
        }
        $plan.ClaudeCode = $line
    } elseif ($installerOk) {
        $plan.ClaudeCode = 'нативный установщик (bootstrap.ps1)'
    } elseif ($Diag.Tools.winget) {
        $plan.ClaudeCode = "winget (нативный установщик недоступен: $installerDetail)"
    } elseif ($Diag.Tools.npm) {
        $plan.ClaudeCode = "npm (нативный установщик недоступен: $installerDetail)"
    } else {
        $plan.ClaudeCode = "НЕЧЕГО УСТАНОВИТЬ: нет ни winget, ни npm, и установщик недоступен ($installerDetail)"
    }

    $plan.Profile = $(if ($Diag.ExecutionPolicy.ProfileLoads) {
        'функции claude-* появятся в профиле PowerShell'
    } else {
        "профиль НЕ загрузится (политика $($Diag.ExecutionPolicy.Effective)) — команды через .cmd и ярлыки"
    })
    $plan.Launchers = 'claude-ai.cmd и claude-<профиль>.cmd в ~/.claude/bin (+ в PATH)'
    $plan.Key        = 'cc-<профиль>.env, доступ закрыт на текущего пользователя'
    $plan.Config     = 'settings.<профиль>.json, основной settings.json не трогаем'
    $plan.Panel      = 'панель в браузере на 127.0.0.1'

    return [pscustomobject]$plan
}

function Get-Blockers {
    <# Что реально мешает поставить. Пустой список — установка пройдёт. #>
    param([Parameter(Mandatory)]$Diag)

    $b = @()

    if ($Diag.Environment.FreeSpaceGB -lt 2) {
        $b += "Мало места: $($Diag.Environment.FreeSpaceGB) ГБ, а Claude Code и Node.js нужно около 2 ГБ"
    }

    $canInstall = $Diag.Installer.Ok -or $Diag.Tools.winget -or $Diag.Tools.npm
    if (-not $canInstall) {
        $b += 'Нечем ставить Claude Code: установщик недоступен, нет winget и нет npm'
    } elseif (-not $Diag.Installer.Ok -and -not $Diag.Tools.winget -and -not $Diag.Tools.npm) {
        $b += 'Установщик недоступен, но есть winget или npm — установка пойдёт через них'
    }

    if ($Diag.System.Arch -eq '32-бит') {
        $b += 'Система 32-битная: нативного бинарника Claude Code для неё нет, только npm-путь'
    }

    if (-not $Diag.ExecutionPolicy.ProfileLoads) {
        $b += "Политика $($Diag.ExecutionPolicy.Effective): профиль не загрузится — функции в нём не появятся (команды и ярлыки работают)"
    }

    return $b
}

function Show-InstallPlan {
    param([Parameter(Mandatory)]$Plan)

    Write-Host ''
    Write-Host '  План установки' -ForegroundColor White
    Write-Host '  ─────────────' -ForegroundColor DarkGray
    $width = 0
    foreach ($k in $Plan.PSObject.Properties.Name) { if ($k.Length -gt $width) { $width = $k.Length } }
    foreach ($k in $Plan.PSObject.Properties.Name) {
        Write-Host ("  {0} : {1}" -f $k.PadRight($width + 2), $Plan.$k) -ForegroundColor Gray
    }
    Write-Host ''
}

function Test-UrlReachability {
    <# Достучались до хоста или нет. 403/401 — значит ДОСТУЧЕН (значит, ответ
       придёт, просто с отказом по правам). Ноль — сеть недоступна. #>
    param([Parameter(Mandatory)][string]$Url, [int]$TimeoutSec = 6)

    try {
        $resp = Invoke-WebRequest -Uri $Url -Method Get -UseBasicParsing -TimeoutSec $TimeoutSec -ErrorAction Stop
        return [pscustomobject]@{ Url = $Url; Reachable = $true; Status = [int]$resp.StatusCode }
    } catch {
        $status = Get-HttpStatus -Exception $_.Exception
        return [pscustomobject]@{ Url = $Url; Reachable = ($status -gt 0); Status = $status }
    }
}

function Get-SystemDiagnostics {
    <# Снимок окружения перед установкой: что важно и что может помешать.
       -IncludeNetwork добавляет проверку доступности адресов (медленно). #>
    param([switch]$IncludeNetwork)

    $os = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue

    $d = [ordered]@{}

    $d.System = [pscustomobject]@{
        Name    = $os.Caption
        Version = [string]$os.Version
        Build   = $os.BuildNumber
        Arch    = $(if ([Environment]::Is64BitOperatingSystem) { '64-бит' } else { '32-бит' })
        OsArch  = $env:PROCESSOR_ARCHITECTURE
    }

    $d.PowerShell = [pscustomobject]@{
        Version = $PSVersionTable.PSVersion.ToString()
        Edition = $PSVersionTable.PSEdition
        Path    = (Get-Process -Id $PID -ErrorAction SilentlyContinue).Path
    }

    $scopes = @{}
    foreach ($s in 'MachinePolicy', 'UserPolicy', 'Process', 'CurrentUser', 'LocalMachine') {
        try { $scopes[$s] = [string](Get-ExecutionPolicy -Scope $s -ErrorAction SilentlyContinue) } catch { $scopes[$s] = '?' }
    }
    $effective = [string](Get-ExecutionPolicy)
    $d.ExecutionPolicy = [pscustomobject]@{
        Effective    = $effective
        Scopes       = $scopes
        ProfileLoads = ($effective -ne 'Restricted')
    }

    $d.IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)

    $tools = [ordered]@{}
    foreach ($t in 'winget', 'node', 'npm', 'curl', 'git', 'pwsh') {
        $tools[$t] = [bool](Get-ToolCommand -Name $t)
    }
    $d.Tools = [pscustomobject]$tools

    $aliases = [ordered]@{}
    foreach ($a in 'ie', 'iex', 'irm') {
        $aliases[$a] = [bool](Get-Alias $a -ErrorAction SilentlyContinue)
    }
    $d.Aliases = [pscustomobject]$aliases

    $cli = Get-ClaudeCommand
    $version = ''
    if ($cli) { try { $version = [string](& $cli --version 2>$null | Select-Object -First 1) } catch { } }
    $npmInfo = Get-NpmClaudeCodeInfo
    $d.ClaudeCode = [pscustomobject]@{
        Found            = [bool]$cli
        Path             = [string]$cli
        Version          = $version
        Method           = $(if (-not $cli) { 'не установлен' }
                            elseif ($cli -like '*\npm\claude.cmd') { 'npm' }
                            elseif ($cli -like '*WinGet*') { 'winget' }
                            else { 'нативный установщик' })
        NpmBinaryBroken  = [bool]$npmInfo.Broken
        NpmBinarySizeMB  = $npmInfo.BinarySizeMB
        NpmBinaryPath    = $npmInfo.BinaryPath
    }

    $docs = [Environment]::GetFolderPath('MyDocuments')
    $free = 0
    try { $free = [math]::Round(([System.IO.DriveInfo]::new($env:USERPROFILE)).AvailableFreeSpace / 1GB, 1) } catch { }

    $d.Environment = [pscustomobject]@{
        UserProfile          = $env:USERPROFILE
        ClaudeDir           = $script:ClaudeDir
        ProfilePath         = (Get-ShellProfilePath)
        DocumentsRedirected = (($docs -like '*OneDrive*') -or ($docs -notlike "$env:USERPROFILE*"))
        FreeSpaceGB         = $free
        ConsoleOutputEncoding = [Console]::OutputEncoding.WebName
        ConsoleCodePage     = [string]((chcp) -replace '.*?:\s*', '')
        PathHasClaudeBin    = (($env:Path -split ';') | Where-Object { $_.TrimEnd('\') -ieq $script:ClaudeBin }).Count -gt 0
    }

    if ($IncludeNetwork) {
        # Главное: доступен ли сам установщик (файл), а не просто хост.
        $d.Installer = Test-InstallerAvailability

        $urls = @(
            'https://registry.npmjs.org/',
            'https://api.deepseek.com/anthropic',
            'https://openrouter.ai/api',
            'https://routerai.com/api'
        )
        $net = [ordered]@{}
        foreach ($u in $urls) {
            $r = Test-UrlReachability -Url $u
            $net[$u] = $(if ($r.Reachable) { "доступен ($($r.Status))" } else { 'НЕДОСТУПЕН' })
        }
        $d.Network = [pscustomobject]$net
    }

    return [pscustomobject]$d
}

function Show-Diagnostics {
    param([Parameter(Mandatory)]$Diag)

    Write-Host ''
    Write-Host '  Диагностика окружения' -ForegroundColor White
    Write-Host '  ─────────────────────' -ForegroundColor DarkGray

    Write-Host ("  Система       : {0} {1} (build {2}), {3}" -f $Diag.System.Name, $Diag.System.Version, $Diag.System.Build, $Diag.System.Arch) -ForegroundColor Gray
    Write-Host ("  PowerShell     : {0} {1} ({2})" -f $Diag.PowerShell.Edition, $Diag.PowerShell.Version, $Diag.PowerShell.Path) -ForegroundColor Gray
    Write-Host ("  Права          : {0}" -f $(if ($Diag.IsAdmin) { 'администратор' } else { 'обычный пользователь' })) -ForegroundColor Gray

    $policyColor = 'Gray'
    if ($Diag.ExecutionPolicy.Effective -eq 'Restricted') { $policyColor = 'Yellow' }
    Write-Host ("  Политика       : {0} (профиль {1})" -f $Diag.ExecutionPolicy.Effective, $(if ($Diag.ExecutionPolicy.ProfileLoads) { 'загрузится' } else { 'НЕ загрузится' })) -ForegroundColor $policyColor

    Write-Host ("  Claude Code    : {0} {1}" -f $Diag.ClaudeCode.Method, $Diag.ClaudeCode.Version) -ForegroundColor Gray
    if ($Diag.ClaudeCode.Method -eq 'npm') {
        if ($Diag.ClaudeCode.NpmBinaryBroken) {
            Write-Host ("                  ⚠ бинарник npm — заглушка ({0} МБ вместо ~300), будет восстановлен" -f $Diag.ClaudeCode.NpmBinarySizeMB) -ForegroundColor Yellow
        } elseif ($Diag.ClaudeCode.NpmBinarySizeMB -gt 0) {
            Write-Host ("                  бинарник npm: {0} МБ" -f $Diag.ClaudeCode.NpmBinarySizeMB) -ForegroundColor DarkGray
        }
    }

    $missing = @($Diag.Tools.PSObject.Properties | Where-Object { -not $_.Value } | ForEach-Object { $_.Name })
    Write-Host ("  Инструменты    : {0}" -f $(if ($missing.Count) { "нет: $($missing -join ', ')" } else { 'все на месте' })) -ForegroundColor Gray

    $noAliases = @($Diag.Aliases.PSObject.Properties | Where-Object { -not $_.Value } | ForEach-Object { $_.Name })
    if ($noAliases.Count) {
        Write-Host ("  Алиасы        : нет {0} — используем полные имена командлетов" -f ($noAliases -join ', ')) -ForegroundColor Yellow
    }

    Write-Host ("  Документы     : {0}" -f $(if ($Diag.Environment.DocumentsRedirected) { 'перенаправлены (OneDrive и т.п.)' } else { 'обычная папка' })) -ForegroundColor Gray
    Write-Host ("  Место          : {0}" -f $Diag.Environment.UserProfile) -ForegroundColor Gray
    Write-Host ("  Свободно      : {0} ГБ" -f $Diag.Environment.FreeSpaceGB) -ForegroundColor $(if ($Diag.Environment.FreeSpaceGB -lt 2) { 'Yellow' } else { 'Gray' })
    if ($Diag.Environment.FreeSpaceGB -lt 2) {
        Write-Host '                  ⚠ мало места: Claude Code и Node.js нужно ~2 ГБ' -ForegroundColor Yellow
    }
    Write-Host ("  Консоль       : {0} (кодовая страница {1})" -f $Diag.Environment.ConsoleOutputEncoding, $Diag.Environment.ConsoleCodePage.Trim()) -ForegroundColor Gray

    if ($Diag.PSObject.Properties.Name -contains 'Installer') {
        $ok = $Diag.Installer.Ok
        Write-Host ("  Установщик    : {0}" -f $(if ($ok) { "доступен ($($Diag.Installer.Detail))" } else { "НЕДОСТУПЕН ($($Diag.Installer.Detail))" })) -ForegroundColor $(if ($ok) { 'Gray' } else { 'Yellow' })
    }

    if ($Diag.PSObject.Properties.Name -contains 'Network') {
        Write-Host '  Сеть:' -ForegroundColor Gray
        foreach ($p in $Diag.Network.PSObject.Properties) {
            $c = 'Gray'
            if ($p.Value -like '*НЕДОСТУПЕН*') { $c = 'Yellow' }
            Write-Host ("    {0,-58} {1}" -f $p.Name, $p.Value) -ForegroundColor $c
        }
    }

    if ($Diag.PSObject.Properties.Name -contains 'Installer') {
        $blockers = Get-Blockers -Diag $Diag
        if ($blockers.Count -eq 0) {
            Write-Host '  Препятствий нет — установка пройдёт.' -ForegroundColor Green
        } else {
            Write-Host '  Что мешает:' -ForegroundColor Yellow
            foreach ($b in $blockers) { Write-Host ("    - {0}" -f $b) -ForegroundColor Yellow }
        }
        Show-InstallPlan -Plan (Get-InstallPlan -Diag $Diag)
    }
    Write-Host ''
}

function Invoke-Setup {
    Write-Host ''
    Write-Host '  Установщик Claude Code для Windows' -ForegroundColor White
    Write-Host '  ────────────────────────────────────' -ForegroundColor DarkGray

    # 1. Предусловия
    if ($PSVersionTable.PSVersion -lt [version]'5.1') {
        throw 'Нужен Windows PowerShell 5.1 или новее.'
    }
    # Явные противоречия в флагах — проверяем до применения пресета.
    if ($NonInteractive -and $AskKeyOnly) {
        throw 'Флаги -NonInteractive и -AskKeyOnly несовместимы: первый вообще без вопросов, второй — только про ключ.'
    }

    # Пресет: провайдер, модель и адрес уже известны — остаётся спросить ключ.
    # Присваиваем локально (без $script:): при запуске через scriptblock параметры
    # живут в области самого блока, а не в script-scope, и $script: имён не
    # коснётся. Функции ниже читают переменные по цепочке областей, поэтому
    # локальное значение их тоже увидит.
    if ($Preset) {
        $preset = $script:Presets[$Preset]
        if (-not $Provider) { $Provider = $preset.Provider }
        if (-not $Model -and $preset.Model) { $Model = $preset.Model }
        if (-not $BaseUrl -and $preset.BaseUrl) { $BaseUrl = $preset.BaseUrl }
        if ($preset.Model -and -not $AskKeyOnly) { $AskKeyOnly = $true }
        Write-Note "Пресет: $($preset.Provider), модель $($preset.Model)"
    }

    if ($AskKeyOnly -and -not $Provider) {
        throw 'В режиме -AskKeyOnly нужно указать -Provider.'
    }
    if ($AskKeyOnly -and -not $Model) {
        throw 'В режиме -AskKeyOnly нужно указать -Model.'
    }
    if (-not (Test-Path -LiteralPath $script:ClaudeDir)) {
        New-Item -ItemType Directory -Path $script:ClaudeDir -Force | Out-Null
    }

    # 1a. Диагностика окружения: короткая сводка и подстройка под нюансы.
    #     Сетевые проверки провайдеров — только в режиме -Doctor: при установке
    #     они заметно замедляли процесс.
    $diag = Get-SystemDiagnostics
    $diag | Add-Member -NotePropertyName Installer -NotePropertyValue (Test-InstallerAvailability) -Force
    Write-Note ("Окружение: {0} {1} · PowerShell {2} · политика {3} · {4}" -f `
                $diag.System.Name, $diag.System.Arch, $diag.PowerShell.Version, `
                $diag.ExecutionPolicy.Effective, $diag.ClaudeCode.Method)

    Show-InstallPlan -Plan (Get-InstallPlan -Diag $diag)

    if ($diag.Environment.FreeSpaceGB -lt 2) {
        Write-Warn ("Мало места: {0} ГБ, а Claude Code и Node.js нужно около 2 ГБ." -f $diag.Environment.FreeSpaceGB)
    }

    if (-not $diag.ExecutionPolicy.ProfileLoads) {
        Write-Warn 'Политика выполнения PowerShell запрещает скрипты для твоей учётной записи.'
        Write-Note 'Из-за этого профиль не загрузится и команды claude-* в нём не появятся.'
        Write-Note 'Запускатели .cmd (claude-ai.cmd) и ярлыки работают в любом случае.'
        if (-not $NonInteractive) {
            $answer = (Read-Line -Prompt '  Разрешить локальные скрипты (RemoteSigned) для твоей учётной записи? (y/N)').ToLower()
            if ($answer -like 'y*') {
                try {
                    Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned -Force | Out-Null
                    Write-Ok 'Политика для твоей учётной записи: RemoteSigned.'
                } catch {
                    Write-Warn "Не удалось изменить политику: $($_.Exception.Message)"
                }
            }
        }
    }

    if ($diag.System.Arch -eq '32-бит') {
        Write-Warn 'Система 32-битная: нативный бинарник Claude Code для неё может не собираться.'
        Write-Note 'Если установка не удастся — попробуй вариант через npm.'
    }

    $noAlias = @($diag.Aliases.PSObject.Properties | Where-Object { -not $_.Value } | ForEach-Object { $_.Name })
    if ($noAlias.Count) {
        Write-Note ("Алиасов PowerShell нет: {0} — использую полные имена командлетов." -f ($noAlias -join ', '))
    }

    # 2. Claude Code
    $claude = Get-ClaudeCommand
    if ($claude) {
        $version = (& $claude --version 2>$null | Select-Object -First 1)
        Write-Ok "Claude Code уже установлен: $version"
        Ensure-BinOnPath
    } elseif ($SkipClaudeInstall) {
        Write-Warn 'Установка Claude Code пропущена (-SkipClaudeInstall).'
    } else {
        if (-not (Install-ClaudeCode)) { throw 'Claude Code не установлен — дальнейшая настройка невозможна.' }
        $claude = Get-ClaudeCommand
        if ($claude) {
            $version = (& $claude --version 2>$null | Select-Object -First 1)
            Write-Ok "Готово: $version"
        }
    }

    # CLI должен лежать в каталоге, который есть в PATH: без этого новое окно
    # не найдёт «claude» (актуально для установки через npm — шим в %APPDATA%\npm).
    if ($claude) {
        Ensure-PathEntry -Directory (Split-Path -Parent $claude)
    }

    # npm мог пропустить postinstall — тогда вместо бинарника заглушка,
    # и claude работает только в режиме --print. Восстанавливаем сами: копируем
    # настоящий бинарник из платформенного npm-пакета (295 МБ) на место
    # заглушки. Сторонний код при этом не выполняется.
    if ($claude -and $claude -like '*\npm\claude.cmd') {
        if (Test-NpmClaudeCodeBroken) {
            Write-Note 'npm пропустил postinstall: вместо настоящего бинарника стоит заглушка — восстанавливаю.'
            if (Repair-NpmClaudeCode) {
                Write-Ok 'Бинарник Claude Code восстановлен.'
            } else {
                Write-Warn 'Восстановить бинарник не удалось — Claude Code будет работать неправильно.'
            }
        }
    }

    # 3. Провайдер
    $catalog = Select-Provider
    Write-Ok "Провайдер: $($catalog.Name)"

    $baseUrl = Select-BaseUrl -Catalog $catalog
    if (-not $baseUrl) { throw 'Base URL не указан.' }
    if ($baseUrl -notmatch '^https?://') { throw "Base URL должен начинаться с http:// или https:// (получено: $baseUrl)" }
    if ($baseUrl -match 'api\.openai\.com') {
        Write-Warn 'OpenAI-совместимый /v1/chat/completions не подойдёт: Claude Code говорит на диалекте Anthropic Messages API.'
    }
    $catalog.BaseUrl = $baseUrl

    # 4. Проверка endpoint-а — до ввода ключа, чтобы не тратить время зря
    Write-Step 'Проверяю адрес endpoint-а…'
    $probe = Test-AnthropicEndpoint -BaseUrl $baseUrl
    if ($probe.Status -eq 0) {
        Write-Warn "Endpoint не отвечает: $($probe.Detail)"
        Write-Note 'Продолжаю — возможно, проблема с сетью или адресом.'
    } elseif (-not $probe.Anthropic) {
        Write-Warn "Endpoint отвечает кодом $($probe.Status) — похоже, это не Anthropic Messages API."
        Write-Note 'Claude Code отправляет запросы на {base}/v1/messages. Проверь адрес.'
    } else {
        Write-Ok "Endpoint отвечает как Anthropic API (HTTP $($probe.Status))"
    }

    # 5. Модель
    $pick  = Select-Model -Catalog $catalog -BaseUrl $baseUrl
    $model = $pick.Id

    # 6. Контекстное окно
    $use1m = Select-Use1M -Catalog $catalog -KnownContext $pick.Context
    $modelId = $model
    if ($use1m -and $modelId -notmatch '\[1m\]$') { $modelId = "$modelId[1m]" }

    Write-Note "Контекстное окно: $ContextWindow токенов — столько текста помещается в диалог до сжатия истории."

    if ($null -ne $pick.Context -and $pick.Context -gt 0 -and $pick.Context -lt $ContextWindow) {
        Write-Warn "Окно модели ($($pick.Context)) меньше лимита автокомпакта ($ContextWindow)."
        Write-Note 'На длинных диалогах запросы начнут падать — снизь лимит через -ContextWindow.'
    }

    # 7. Ключ
    $token = Select-ApiKey -Catalog $catalog
    if (-not $token) { throw 'API-ключ не указан.' }
    if ($token.Length -lt 16) { Write-Warn 'Ключ выглядит слишком коротким — проверь, что вставил его целиком.' }

    $signature = Get-KeySignature -Key $token
    if ($signature) {
        $expected = $signature.BaseUrl.TrimEnd('/')
        if ($expected -ne $baseUrl.TrimEnd('/')) {
            Write-Warn "Ключ похож на ключ $($signature.Label) (обычно $($signature.BaseUrl)), а выбран адрес $baseUrl."
            Write-Note 'Если провайдер другой — поменяй адрес; если нет — всё в порядке.'
        }
    }

    # 8. Файлы
    $settingsFile = New-SettingsFile -Catalog $catalog -ModelId $modelId -Window $ContextWindow
    $keyFile      = New-KeyFile -Slug $catalog.Slug -Token $token -AuthStyle $AuthStyle

    # 9. Команда запуска
    $panelBlock = $null
    if (-not $NoPanel) { $panelBlock = Install-Panel }

    # Запускатели .cmd — работают даже при Restricted, когда профиль не грузится.
    if (-not $NoShims) { New-LauncherShims -Slug $catalog.Slug }

    $extraBlocks = @()
    $extraSlugs  = @()
    if ($panelBlock) { $extraBlocks = @($panelBlock.Trim()); $extraSlugs = @('panel') }

    $profiles = Update-ShellProfiles -Slug $catalog.Slug `
                                    -SettingsFileName ([System.IO.Path]::GetFileName($settingsFile)) `
                                    -KeyFileName ([System.IO.Path]::GetFileName($keyFile)) `
                                    -ExtraBlocks $extraBlocks -ExtraSlugs $extraSlugs

    # Ярлыки: запустить Claude Code и открыть панель. Без автозапуска.
    if ($panelBlock -and -not $NoShortcuts) {
        $made = Install-Shortcuts
        if ($made -gt 0) { Write-Ok "Ярлыки созданы: $made (на рабочем столе и в меню «Пуск»)" }
    }

    # 10. Проверка ключа реальным запросом
    $keyStatus = ''
    if ($NoSmokeTest) {
        $keyStatus = 'пропущена (-NoSmokeTest)'
        Write-Note 'Проверка ключа пропущена.'
    } elseif (-not $claude) {
        $keyStatus = 'не проверялся (нет CLI)'
    } else {
        Write-Step 'Проверяю ключ запросом к провайдеру…'
        $attempt = 0
        while ($true) {
            $attempt++
            $result = Test-ProviderKey -ClaudePath $claude -SettingsPath $settingsFile -KeyFile $keyFile

            if ($result.Ok) {
                $keyStatus = 'ключ принят провайдером'
                Write-Ok "Ключ принят провайдером ($($result.Output))"
                break
            }

            if ($result.Unauthorized) {
                Write-Fail 'Провайдер отклонил ключ (401).'
                if ($attempt -lt 3 -and -not $NonInteractive) {
                    $newKey = Read-MaskedSecret -Prompt '  Введи ключ заново (Enter — оставить как есть): '
                    if ($newKey) {
                        $keyFile = New-KeyFile -Slug $catalog.Slug -Token $newKey -AuthStyle $AuthStyle
                        continue
                    }
                }
                $keyStatus = 'ключ отклонён провайдером'
                Write-Note 'Проверь ключ и адрес: ' + $baseUrl
                break
            }

            $keyStatus = 'не удалось подтвердить автоматически'
            Write-Warn 'Не удалось подтвердить ключ автоматически.'
            if ($result.Raw) {
                ($result.Raw -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 6) |
                    ForEach-Object { Write-Note ("  " + (Protect-Diagnostic -Text $_)) }
            }
            Write-Note 'Это не значит, что ключ плохой — возможно, Claude Code ещё не прошёл первичную настройку.'
            break
        }
    }

    # 11. Главный вход — панель управления. Claude Code запускается уже из неё.
    $panelShim = Join-Path (Join-Path $script:ClaudeDir 'bin') 'claude-panel.cmd'
    $panelOpened = $false
    if (-not $NoLaunch -and -not $NonInteractive -and (Test-Path -LiteralPath $panelShim)) {
        Write-Host ''
        Write-Step 'Открываю панель управления…'
        try {
            Start-Process -FilePath $panelShim -ArgumentList @('-Profile', $catalog.Slug) | Out-Null
            $panelOpened = $true
        } catch {
            Write-Warn "Не удалось открыть панель: $($_.Exception.Message)"
        }
    }

    Show-FinalInstructions -Catalog $catalog -ModelId $modelId -SettingsPath $settingsFile -KeyPath $keyFile `
                          -ProfilesUpdated $profiles -KeyStatus $keyStatus `
                          -HasPanel:([bool]$panelBlock) -PanelOpened:$panelOpened
    return 0
}

# ---------------------------------------------------------------------------
# Точка входа
# ---------------------------------------------------------------------------

if (-not $SkipMain) {
    $exitCode = 1
    try {
        if ($Doctor) {
            # Только диагностика: ничего не ставим и ничего не меняем.
            Show-Diagnostics -Diag (Get-SystemDiagnostics -IncludeNetwork)
            $exitCode = 0
        } else {
            $exitCode = Invoke-Setup
        }
    } catch {
        Write-Host ''
        Write-Fail "Установка прервана: $($_.Exception.Message)"
        Write-Host ''
        Write-Note 'Основной ~/.claude/settings.json не изменяется ни при каких исходах.'
        Write-Note 'Типовые ошибки — docs/TROUBLESHOOTING.md в репозитории.'
    }

    # exit внутри `irm | Invoke-Expression` закрыл бы пользователю окно PowerShell, а при
    # подключении через точку — родительскому скрипту. Завершаем процесс
    # только когда скрипт запущен как самостоятельный файл.
    if (-not [string]::IsNullOrWhiteSpace($PSCommandPath) -and $MyInvocation.InvocationName -ne '.') {
        exit $exitCode
    }
}
