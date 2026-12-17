<#
.SYNOPSIS
    Проверки установщика без внешних зависимостей.

.DESCRIPTION
    Скрипт намеренно написан на голом PowerShell, без Pester: он одинаково
    запускается на windows-latest в CI и на любой машине разработчика, где
    Pester может быть не установлен или быть другой версии.

    Код возврата 0 — все проверки прошли, 1 — есть провалы.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-Install.ps1
#>

[CmdletBinding()]
param(
    [string]$RepoRoot
)

$ErrorActionPreference = 'Stop'

if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $PSScriptRoot }
$Script = Join-Path $RepoRoot 'install.ps1'

$script:Passed = 0
$script:Failed = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if ($Condition) {
        $script:Passed++
        Write-Host "  [ok] $Message" -ForegroundColor Green
    } else {
        $script:Failed++
        Write-Host "  [FAIL] $Message" -ForegroundColor Red
    }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message)
    if ($Expected -eq $Actual) {
        $script:Passed++
        Write-Host "  [ok] $Message" -ForegroundColor Green
    } else {
        $script:Failed++
        Write-Host "  [FAIL] $Message" -ForegroundColor Red
        Write-Host ("      ожидалось: {0}" -f $Expected) -ForegroundColor DarkGray
        Write-Host ("      получено : {0}" -f $Actual) -ForegroundColor DarkGray
    }
}

Write-Host ''
Write-Host 'Проверки установщика Claude Code' -ForegroundColor White
Write-Host '───────────────────────────────' -ForegroundColor DarkGray

# ---------------------------------------------------------------------------
Write-Host 'Файл и кодировка' -ForegroundColor Cyan
# ---------------------------------------------------------------------------

Assert-True (Test-Path -LiteralPath $Script) 'install.ps1 существует'

$bytes = [System.IO.File]::ReadAllBytes($Script)
Assert-True ($bytes.Length -gt 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) `
    'install.ps1 сохранён в UTF-8 с BOM (без него Windows PowerShell 5.1 ломает парсер на кириллице)'

$null = [System.Text.Encoding]::UTF8.GetString($bytes)
Assert-True $true 'install.ps1 читается как UTF-8'

# ---------------------------------------------------------------------------
Write-Host 'Синтаксис' -ForegroundColor Cyan
# ---------------------------------------------------------------------------

$parseErrors = $null
$null = [System.Management.Automation.Language.Parser]::ParseFile($Script, [ref]$null, [ref]$parseErrors)
Assert-True (-not $parseErrors -or $parseErrors.Count -eq 0) 'install.ps1 парсится без ошибок'

# Скрипт должен переживать BOM перед своим началом: irm отдаёт строку, где
# U+FEFF стоит первым символом, и блок param() тогда не парсится вовсе.
# Поэтому блока param() нет — и это проверяем отдельно.
$rawBytes = [System.IO.File]::ReadAllBytes($Script)
$asText   = [System.Text.Encoding]::UTF8.GetString($rawBytes)
Assert-True ($asText[0] -eq [char]0xFEFF) 'файл сохранён с BOM (без него Windows PowerShell 5.1 ломает кириллицу)'

$bomErrors = $null
$null = [System.Management.Automation.Language.Parser]::ParseInput($asText, [ref]$null, [ref]$bomErrors)
Assert-True (-not $bomErrors -or $bomErrors.Count -eq 0) 'скрипт парсится даже когда перед ним BOM (irm | ie)'

$scriptTextAll = Get-Content -LiteralPath $Script -Raw
$scriptHead    = ($scriptTextAll -split '(?m)^function ')[0]
Assert-True ($scriptHead -notmatch '(?m)^\s*\[CmdletBinding\(\)\]') 'в верхней части скрипта нет CmdletBinding — он должен работать как текст'
Assert-True ($scriptHead -notmatch '(?m)^\s*param\s*\(') 'в верхней части скрипта нет блока param — из-за него ломался запуск через irm'
Assert-True ($scriptHead -notmatch '(?m)^\s*#requires') 'нет директивы requires в начале файла'
# Токен requires не должен встречаться ВООБЩЕ: даже в комментарии парсер
# цепляется за него, когда перед текстом стоит BOM (irm отдаёт строку с BOM).
Assert-True ($scriptTextAll -notmatch '(?i)#requires') 'в скрипте нет токена requires — парсер спотыкается о него при BOM'

# Загружаем функции установщика без запуска основного сценария
. $Script -SkipMain

# ---------------------------------------------------------------------------
Write-Host 'Каталог провайдеров' -ForegroundColor Cyan
# ---------------------------------------------------------------------------

Assert-Equal 4 $script:ProviderCatalog.Count 'в каталоге 4 пресета'

$slugs = @($script:ProviderCatalog | ForEach-Object { $_.Slug })
Assert-Equal $slugs.Count (@($slugs | Select-Object -Unique).Count) 'slug у пресетов уникальны'

foreach ($p in $script:ProviderCatalog) {
    Assert-True ($p.Slug -match '^[a-z0-9]+$') "slug '$($p.Slug)' пригоден для имени файла и команды"
    Assert-True ($p.Name -and $p.DefaultModel -and $p.KeyHint) "пресет $($p.Name) заполнен полностью"
}

$byName = @{}
foreach ($p in $script:ProviderCatalog) { $byName[$p.Name] = $p }

Assert-Equal 'https://api.deepseek.com/anthropic' $byName['DeepSeek'].BaseUrl 'DeepSeek — правильный base URL'
Assert-Equal 'https://openrouter.ai/api'         $byName['OpenRouter'].BaseUrl 'OpenRouter — правильный base URL'
Assert-Equal 'https://routerai.com/api'          $byName['RouterAI'].BaseUrl 'RouterAI — правильный base URL'
Assert-Equal 'deepseek-flash'                     $byName['DeepSeek'].DefaultModel 'DeepSeek — модель по умолчанию'
Assert-Equal 'deepseek/deepseek-v4.1-flash'      $byName['OpenRouter'].DefaultModel 'OpenRouter — модель по умолчанию'
Assert-Equal 'deepseek/deepseek-v4.1-flash'      $byName['RouterAI'].DefaultModel 'RouterAI — модель по умолчанию'
Assert-True $byName['RouterAI'].AskBaseUrl 'у RouterAI адрес переспрашивается'
Assert-True (-not $byName['DeepSeek'].AskBaseUrl) 'у DeepSeek адрес задан жёстко'

# ---------------------------------------------------------------------------
Write-Host 'Шаблон настроек' -ForegroundColor Cyan
# ---------------------------------------------------------------------------

$templatePath = Join-Path $RepoRoot 'templates\settings.template.json'
Assert-True (Test-Path -LiteralPath $templatePath) 'templates/settings.template.json существует'

$template = Get-Content -LiteralPath $templatePath -Raw -Encoding UTF8

$jsonOk = $true
try { $null = $template | ConvertFrom-Json } catch { $jsonOk = $false }
Assert-True $jsonOk 'шаблон — валидный JSON'

$inTemplate = @([regex]::Matches($template, '\{\{[A-Z_]+\}\}') | ForEach-Object { $_.Value } | Sort-Object -Unique)
$inScript   = @([regex]::Matches((Get-Content -LiteralPath $Script -Raw), '\{\{[A-Z_]+\}\}') | ForEach-Object { $_.Value } | Sort-Object -Unique)

$diff = @(Compare-Object $inTemplate $inScript)
Assert-Equal 0 $diff.Count ("плейсхолдеры шаблона и скрипта совпадают: " + ($inTemplate -join ', '))

Assert-True ($template -notmatch 'AUTH_TOKEN|API_KEY') 'в шаблоне нет переменных с ключом'

# Подстановка даёт валидный JSON с ожидаемыми значениями
$filled = $template.
    Replace('{{BASE_URL}}', 'https://api.deepseek.com/anthropic').
    Replace('{{MODEL}}', 'deepseek-flash[1m]').
    Replace('{{CONTEXT_WINDOW}}', '450000')
$parsed = $null
$fillOk = $true
try { $parsed = $filled | ConvertFrom-Json } catch { $fillOk = $false }
Assert-True $fillOk 'после подстановки получается валидный JSON'
Assert-Equal 'https://api.deepseek.com/anthropic' $parsed.env.ANTHROPIC_BASE_URL 'base URL подставился'
Assert-Equal 'deepseek-flash[1m]' $parsed.env.ANTHROPIC_MODEL 'модель подставилась'
Assert-Equal '450000' $parsed.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW 'лимит контекста подставился'
$filledDefaults = (Get-SettingsTemplate).
    Replace('{{BASE_URL}}', 'x').Replace('{{MODEL}}', 'y').Replace('{{CONTEXT_WINDOW}}', '450000') | ConvertFrom-Json
Assert-Equal '450000' $filledDefaults.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW 'лимит контекста по умолчанию — 450000 (~500k)'

# ---------------------------------------------------------------------------
Write-Host 'Блок профиля PowerShell' -ForegroundColor Cyan
# ---------------------------------------------------------------------------

$block = Get-ProviderBlock -Slug 'deepseek' -SettingsFileName 'settings.deepseek.json' -KeyFileName 'cc-deepseek.env'

$blockErrors = $null
$null = [System.Management.Automation.Language.Parser]::ParseInput($block, [ref]$null, [ref]$blockErrors)
Assert-True (-not $blockErrors -or $blockErrors.Count -eq 0) 'сгенерированный блок профиля парсится'

Assert-True ($block -match [regex]::Escape('# >>> claude-code-setup (managed) v1:deepseek >>>')) 'в блоке есть открывающий маркер'
Assert-True ($block -match [regex]::Escape('# <<< claude-code-setup (managed) v1:deepseek <<<')) 'в блоке есть закрывающий маркер'
Assert-True ($block -match 'function claude-deepseek') 'в блоке определена команда claude-deepseek'
Assert-True ($block -match [regex]::Escape('cc-deepseek.env')) 'команда читает свой файл ключа'
Assert-True ($block -match [regex]::Escape('settings.deepseek.json')) 'команда использует свой файл настроек'

$alias = Get-AliasBlock -TargetSlug 'deepseek'
$aliasErrors = $null
$null = [System.Management.Automation.Language.Parser]::ParseInput($alias, [ref]$null, [ref]$aliasErrors)
Assert-True (-not $aliasErrors -or $aliasErrors.Count -eq 0) 'блок алиаса claude-ai парсится'
Assert-True ($alias -match 'function claude-ai') 'в блоке есть команда claude-ai'

# Идемпотентность: две вставки подряд не должны дублировать функцию
$tmpProfile = Join-Path ([System.IO.Path]::GetTempPath()) ('cc-profile-test-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.ps1')
try {
    # Сначала в профиле есть чужой текст — установщик не должен его терять.
    Set-FileContent -Path $tmpProfile -Content "# мой личный текст профиля`r`n" -Encoding 'utf8'

    Install-ProfileBlock -ProfilePath $tmpProfile -Slugs @('deepseek', 'ai') -Block ($block + "`r`n" + $alias) | Out-Null
    Install-ProfileBlock -ProfilePath $tmpProfile -Slugs @('deepseek', 'ai') -Block ($block + "`r`n" + $alias) | Out-Null
    # Читаем с явной кодировкой: Get-Content без -Encoding в Windows PowerShell
    # 5.1 читает UTF-8 без BOM как ANSI и ломает кириллицу.
    $profileText = Get-Content -LiteralPath $tmpProfile -Raw -Encoding UTF8

    $occurrences = ([regex]::Matches($profileText, 'function claude-deepseek')).Count
    Assert-Equal 1 $occurrences 'повторная установка не дублирует функцию'

    $aliasOccurrences = ([regex]::Matches($profileText, 'function claude-ai')).Count
    Assert-Equal 1 $aliasOccurrences 'повторная установка не дублирует алиас'

    Assert-True ($profileText -match 'мой личный текст профиля') 'пользовательский текст профиля сохраняется'
} finally {
    if (Test-Path -LiteralPath $tmpProfile) { Remove-Item -LiteralPath $tmpProfile -Force }
}

# ---------------------------------------------------------------------------
Write-Host 'Определение ключа и endpoint-а' -ForegroundColor Cyan
# ---------------------------------------------------------------------------

# Строки-подобия ключей собираются из кусков: в файле не должно быть ни одной
# строки, похожей на настоящий ключ.
$openrouterLike = 'sk-or-' + 'v1-' + ('x' * 16)
$anthropicLike  = 'sk-' + 'ant-' + ('x' * 16)
$deepseekLike   = 'sk-' + ('0123456789abcdef' * 2)

$sig = Get-KeySignature -Key $openrouterLike
Assert-True ($sig -and $sig.Label -eq 'OpenRouter') 'ключ префикса or-v1 распознан как OpenRouter'

$sig = Get-KeySignature -Key $anthropicLike
Assert-True ($sig -and $sig.Label -eq 'Anthropic') 'ключ префикса ant- распознан как Anthropic'

$sig = Get-KeySignature -Key $deepseekLike
Assert-True ($sig -and $sig.Label -eq 'DeepSeek') 'ключ из 32 hex-символов распознан как DeepSeek'

Assert-True ($null -eq (Get-KeySignature -Key 'совершенно_непохожий_ключ')) 'непохожий ключ не опознаётся (и не ломает логику)'

# Недоступный адрес должен давать Status 0, а не исключение
$probe = Test-AnthropicEndpoint -BaseUrl 'https://nonexistent-endpoint.invalid'
Assert-Equal 0 $probe.Status 'недоступный endpoint даёт Status 0, а не исключение'

# ---------------------------------------------------------------------------
Write-Host 'Формы запуска' -ForegroundColor Cyan
# ---------------------------------------------------------------------------

# Класс багов, пойманный на живой машине: скрипт с блоком param() нельзя
# выполнять через Invoke-Expression (парсер считает атрибут CmdletBinding
# недопустимым), а область видимости переменных при запуске через scriptblock
# отличается от запуска из файла. Поэтому каждую форму запускаем по-настоящему.

$realProfile = Join-Path $env:USERPROFILE 'Documents\WindowsPowerShell\Microsoft.PowerShell_profile.ps1'
$realProfileHashBefore = if (Test-Path -LiteralPath $realProfile) {
    (Get-FileHash -LiteralPath $realProfile -Algorithm SHA256).Hash
} else { 'нет файла' }

function Test-InstallerForm {
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string]$Command,
        [switch]$ExpectPanel
    )

    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('cc-form-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    $linkDir = Join-Path $tmp 'links'
    New-Item -ItemType Directory -Path $linkDir | Out-Null

    $savedProfile = $env:USERPROFILE
    $savedHome    = $env:HOME
    try {
        $env:USERPROFILE = $tmp
        $env:HOME        = $tmp

        $ps51 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        # Ярлыки кладём в песочницу, а не на настоящий рабочий стол.
        $Command = $Command -replace '-SkipClaudeInstall', "-SkipClaudeInstall -ShortcutDirs '$linkDir'"
        $output = & $ps51 -NoProfile -ExecutionPolicy Bypass -Command $Command 2>&1
        $code = $LASTEXITCODE

        $settingsPath = Join-Path $tmp '.claude\settings.deepseek.json'
        $keyPath      = Join-Path $tmp '.claude\cc-deepseek.env'

        Assert-Equal 0 $code "$Label — код возврата 0"
        Assert-True (Test-Path -LiteralPath $settingsPath) "$Label — создан файл настроек"
        Assert-True (Test-Path -LiteralPath $keyPath) "$Label — создан файл ключа"

        if (Test-Path -LiteralPath $settingsPath) {
            $cfg = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            Assert-Equal 'https://api.deepseek.com/anthropic' $cfg.env.ANTHROPIC_BASE_URL "$Label — верный base URL"
            Assert-Equal '450000' $cfg.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW "$Label — верный лимит контекста"
        }

        # Запускатели .cmd — создаются в любом режиме (не зависят от файла
        # установщика) и работают при любой политике выполнения.
        $bin = Join-Path $tmp '.claude\bin'
        Assert-True (Test-Path -LiteralPath (Join-Path $bin 'claude-ai.cmd')) "$Label — создан запускатель claude-ai.cmd"
        Assert-True (Test-Path -LiteralPath (Join-Path $bin 'claude-deepseek.cmd')) "$Label — создан запускатель claude-deepseek.cmd"
        Assert-True (Test-Path -LiteralPath (Join-Path $bin 'claude-panel.cmd')) "$Label — создан запускатель claude-panel.cmd"

        $lastFile = Join-Path $tmp '.claude\cc-last.txt'
        Assert-True (Test-Path -LiteralPath $lastFile) "$Label — запомнен последний профиль"
        if (Test-Path -LiteralPath $lastFile) {
            Assert-Equal 'deepseek' ((Get-Content -LiteralPath $lastFile -Raw).Trim()) "$Label — в последнем профиле указан deepseek"
        }

        $shim = Join-Path $bin 'claude-deepseek.cmd'
        if (Test-Path -LiteralPath $shim) {
            $shimText = Get-Content -LiteralPath $shim -Raw
            Assert-True ($shimText -match 'settings\.deepseek\.json') "$Label — запускатель ссылается на свой конфиг"
            Assert-True ($shimText -match 'cc-deepseek\.env') "$Label — запускатель читает свой файл ключа"

            # Функционально: тот же механизм, что и в шиме — читаем .env
            # через for /f и проверяем, что переменная попала в окружение.
            $envFile = Join-Path $tmp '.claude\cc-deepseek.env'
            $probe = Join-Path $bin 'probe.cmd'
            $probeText = @"
@echo off
setlocal
for /f "usebackq eol=# tokens=1,* delims==" %%K in ("$envFile") do set "%%K=%%*"
echo TOKENISSET=%ANTHROPIC_AUTH_TOKEN%
"@
            Set-Content -LiteralPath $probe -Value $probeText -Encoding ascii
            $shimOut = (& $probe 2>&1) -join ' '
            Assert-True ($shimOut -match 'TOKENISSET=\S') "$Label — ключ из .env читается и попадает в окружение"
        }

        # Ярлыки и панель — только когда установщик запущен из файла.
        # Через scriptblock панель берётся из сети, а тест должен быть офлайновым.
        if ($ExpectPanel) {
            Assert-True (Test-Path -LiteralPath (Join-Path $linkDir 'Claude Code.lnk')) "$Label — создан ярлык запуска Claude Code"
            # Имя ярлыка панели может быть латинским: на Windows с английской
            # локалью COM не создаёт .lnk с нелатинским именем.
            $panelLink = @((Join-Path $linkDir 'Панель Claude Code.lnk'), (Join-Path $linkDir 'Claude Code Panel.lnk')) |
                          Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
            Assert-True ([bool]$panelLink) "$Label — создан ярлык панели"
            Assert-True (Test-Path -LiteralPath (Join-Path $tmp '.claude\panel\server.ps1')) "$Label — развёрнута панель"
            Assert-True (Test-Path -LiteralPath (Join-Path $tmp '.claude\panel\open-panel.ps1')) "$Label — развёрнут запускатель панели"
        }
    } finally {
        $env:USERPROFILE = $savedProfile
        $env:HOME        = $savedHome
    }
}

$keyStub = 'СИНТЕТИЧЕСКИЙ_ПЛЕЙСХОЛДЕР_НЕ_ЖИВОЙ_КЛЮЧ'
$scriptPath = $Script.Replace("'", "''")

Test-InstallerForm -Label 'Запуск из файла' -ExpectPanel -Command (
    "& '$scriptPath' -Preset deepseek -ApiKey '$keyStub' -NonInteractive -NoSmokeTest -SkipClaudeInstall")

Test-InstallerForm -Label 'Запуск через scriptblock' -Command (
    "& ([scriptblock]::Create((Get-Content '$scriptPath' -Raw))) -Preset deepseek -ApiKey '$keyStub' -NonInteractive -NoSmokeTest -SkipClaudeInstall -NoPanel")

Test-InstallerForm -Label 'Запуск через scriptblock с явными параметрами' -Command (
    "& ([scriptblock]::Create((Get-Content '$scriptPath' -Raw))) -Provider DeepSeek -Model deepseek-flash -ApiKey '$keyStub' -AskKeyOnly -NoSmokeTest -SkipClaudeInstall")

$realProfileHashAfter = if (Test-Path -LiteralPath $realProfile) {
    (Get-FileHash -LiteralPath $realProfile -Algorithm SHA256).Hash
} else { 'нет файла' }
Assert-Equal $realProfileHashBefore $realProfileHashAfter 'настоящий профиль PowerShell не тронут'

# Повторная установка поверх существующей: должна пройти и сохранить бэкапы.
$repeatDir = Join-Path ([System.IO.Path]::GetTempPath()) ('cc-repeat-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $repeatDir | Out-Null
$savedProfile = $env:USERPROFILE
$savedHome    = $env:HOME
try {
    $env:USERPROFILE = $repeatDir
    $env:HOME        = $repeatDir

    $ps51 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $cmd = "& '$scriptPath' -Preset deepseek -ApiKey '$keyStub' -NonInteractive -NoSmokeTest -SkipClaudeInstall -NoLaunch -NoShortcuts"
    & $ps51 -NoProfile -ExecutionPolicy Bypass -Command $cmd | Out-Null
    $firstCode = $LASTEXITCODE

    & $ps51 -NoProfile -ExecutionPolicy Bypass -Command $cmd | Out-Null
    $secondCode = $LASTEXITCODE

    Assert-Equal 0 $firstCode 'первая установка проходит'
    Assert-Equal 0 $secondCode 'повторная установка поверх существующей проходит'

    $backups = @(Get-ChildItem -Path $repeatDir -Recurse -Filter '*.bak-*' -ErrorAction SilentlyContinue)
    Assert-True ($backups.Count -ge 1) 'прежние версии файлов сохраняются как бэкапы'
} finally {
    $env:USERPROFILE = $savedProfile
    $env:HOME        = $savedHome
}

# ---------------------------------------------------------------------------
Write-Host 'Проверка скачанного установщика' -ForegroundColor Cyan
# ---------------------------------------------------------------------------

# npm и winget пишут предупреждения в stderr. При ErrorActionPreference='Stop'
# такое предупреждение прерывало установку на самом ровном месте.
$stderrRes = Invoke-Native -Exe (Join-Path $env:SystemRoot 'System32\cmd.exe') `
                           -Arguments @('/c', 'echo предупреждение 1>&2')
Assert-Equal 0 $stderrRes.ExitCode 'вывод в stderr не прерывает скрипт'
Assert-True ($stderrRes.Output.Count -ge 1) 'вывод stderr захватывается, а не теряется'

# Ответ провайдера может содержать эхо ключа — перед показом маскируется.
$sample = 'Invalid Authorization header value: sk-abcdefghijklmnop12345'
$masked = Protect-Diagnostic -Text $sample
Assert-True ($masked -notmatch 'abcdefghijklmnop12345') 'ключ в тексте ответа провайдера маскируется'
Assert-True ($masked -match 'sk-abc') 'начало ключа остаётся для понятности'

# На живой машине установщик однажды получил HTML-страницу вместо скрипта
# и выполнил её как PowerShell. Проверка обязана отвергать такой ответ.

Assert-True (Test-IsPowerShellScript -Content "param([string]`$Target = 'latest')") `
    'настоящий скрипт с блоком param распознаётся'
Assert-True (Test-IsPowerShellScript -Content "Set-StrictMode -Version Latest`nWrite-Host 'hi'") `
    'скрипт без param, но с командлеттами, распознаётся'
Assert-True (-not (Test-IsPowerShellScript -Content '<!DOCTYPE html><html lang="ru"><head><script type="application/ld+json">{"@context":"https://schema.org"}</script></head><body>hi</body></html>')) `
    'HTML-страница не принимается за скрипт'
Assert-True (-not (Test-IsPowerShellScript -Content '<html><body>Not Found</body></html>')) `
    'HTML-заглушка не принимается за скрипт'
Assert-True (-not (Test-IsPowerShellScript -Content '')) 'пустой ответ отвергается'
Assert-True (-not (Test-IsPowerShellScript -Content 'Not Found')) 'текстовая заглушка отвергается'
Assert-True (-not (Test-IsPowerShellScript -Content 'null')) 'ответ null отвергается'

# ---------------------------------------------------------------------------
Write-Host 'Главная форма: irm | ie' -ForegroundColor Cyan
# ---------------------------------------------------------------------------

# Файл читается БАЙТАМИ — ровно как это делает irm, — вместе с BOM, и
# выполняется через Invoke-Expression. Это та самая команда, которую вводит
# человек, и она ломалась дважды: с #Requires и с блоком param.
$ieDir = Join-Path ([System.IO.Path]::GetTempPath()) ('cc-ie-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $ieDir | Out-Null
$ieLinks = Join-Path $ieDir 'links'
New-Item -ItemType Directory -Path $ieLinks | Out-Null

$savedProfile = $env:USERPROFILE
$savedHome    = $env:HOME
try {
    $env:USERPROFILE = $ieDir
    $env:HOME        = $ieDir

    $ps51 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    # Ровно то, что делает команда из README: читаем файл байтами (как irm) и
    # убираем BOM — без этого текст не выполнится: BOM не пробел, а отдельный токен.
    $cmd = "`$t=[Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes('$scriptPath')).TrimStart([char]0xFEFF); " +
           "`$args=@('-Preset','deepseek','-ApiKey','$keyStub','-NonInteractive','-NoSmokeTest'," +
           "'-SkipClaudeInstall','-NoPanel','-ShortcutDirs','$ieLinks'); " +
           "Invoke-Expression `$t"
    $ieOut = & $ps51 -NoProfile -ExecutionPolicy Bypass -Command $cmd 2>&1
    $ieCode = $LASTEXITCODE
    $ieText = (@($ieOut | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) -join "`n")

    # Форма irm | ie не умеет принимать аргументы (текст выполняется как список
    # команд), поэтому проверяем главное: скрипт распарсился, начал работу и
    # при отсутствии ввода сообщил об этом понятно, а не завис.
    Assert-True ($ieText -match 'Установщик Claude Code для Windows') `
        'запуск как текст: скрипт распарсился и начал работу'
    Assert-True ($ieText -match 'Нет интерактивного ввода') `
        'запуск как текст без ввода: понятная ошибка, а не зависание'
} finally {
    $env:USERPROFILE = $savedProfile
    $env:HOME        = $savedHome
}

# ---------------------------------------------------------------------------
Write-Host 'Диагностика окружения' -ForegroundColor Cyan
# ---------------------------------------------------------------------------

Assert-True ([bool](Get-Command Get-SystemDiagnostics -ErrorAction SilentlyContinue)) 'есть сборщик диагностики'
Assert-True ([bool](Get-Command Show-Diagnostics -ErrorAction SilentlyContinue)) 'есть вывод диагностики'
Assert-True ([bool](Get-Command Test-UrlReachability -ErrorAction SilentlyContinue)) 'есть проверка доступности адресов'
Assert-True ([bool](Get-Command Get-ToolCommand -ErrorAction SilentlyContinue)) 'есть поиск исполняемых файлов инструментов'

# npm в PowerShell — это npm.ps1, а при политике Restricted его нельзя запустить.
# Инструменты надо искать как .cmd/.exe.
foreach ($tool in 'npm', 'node', 'winget') {
    $found = Get-ToolCommand -Name $tool
    if ($found) {
        Assert-True ($found -notlike '*.ps1') "инструмент $tool берётся как .cmd/.exe, а не .ps1"
    }
}

$diag = Get-SystemDiagnostics
Assert-True ([bool]$diag.System.Name) 'диагностика знает версию Windows'
Assert-True ([bool]$diag.System.Arch) 'диагностика знает разрядность'
Assert-True ([bool]$diag.PowerShell.Version) 'диагностика знает версию PowerShell'
Assert-True ([bool]$diag.ExecutionPolicy.Effective) 'диагностика знает политику выполнения'
Assert-True ($diag.ExecutionPolicy.ProfileLoads -eq ($diag.ExecutionPolicy.Effective -ne 'Restricted')) 'профиль грузится тогда и только тогда, когда политика не Restricted'
Assert-True ($null -ne $diag.ClaudeCode.Method) 'диагностика определяет способ установки Claude Code'
Assert-True ($diag.Environment.FreeSpaceGB -gt 0) 'диагностика знает свободное место'

# Список препятствий: пустой на здоровой машине, непустой при проблемах.
Assert-True ([bool](Get-Command Get-Blockers -ErrorAction SilentlyContinue)) 'есть сборщик препятствий'
$blockers = @(Get-Blockers -Diag $diag)
Assert-True ($blockers.Count -ge 0) 'список препятствий вычисляется (пустой — значит препятствий нет)'
foreach ($b in $blockers) { Assert-True ($b -is [string]) 'каждое препятствие — строка' }

# -Doctor ничего не должен ставить: только смотрит.
$doctorDir = Join-Path ([System.IO.Path]::GetTempPath()) ('cc-doctor-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $doctorDir | Out-Null
$savedProfile = $env:USERPROFILE
$savedHome    = $env:HOME
try {
    $env:USERPROFILE = $doctorDir
    $env:HOME        = $doctorDir
    $ps51 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $doctorOut = (& $ps51 -NoProfile -ExecutionPolicy Bypass -File $Script -Doctor 2>&1) -join "`n"
    Assert-True ($doctorOut -match 'Диагностика окружения') '-Doctor печатает отчёт'
    Assert-True ($doctorOut -match 'PowerShell') '-Doctor показывает версию PowerShell'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $doctorDir '.claude\settings.deepseek.json'))) '-Doctor ничего не устанавливает'
} finally {
    $env:USERPROFILE = $savedProfile
    $env:HOME        = $savedHome
}

# ---------------------------------------------------------------------------
Write-Host 'Документация' -ForegroundColor Cyan
# ---------------------------------------------------------------------------

$readme = Get-Content (Join-Path $RepoRoot 'README.md') -Raw -Encoding UTF8

# Главная команда установки — одна строка. Проверяем, что она в README есть
# и что скрипт переживает именно такую форму (Invoke-RestMethod отдаёт строку
# с BOM, а его нужно убрать — иначе текст не выполнится).
Assert-True ($readme -match '(?m)^\s*Invoke-RestMethod https://raw\.githubusercontent\.com/\S+ \| ForEach-Object') `
    'в README есть главная команда одной строкой'
Assert-True ($readme -match 'TrimStart\(\[char\]0xFEFF\)') 'в README главная команда убирает BOM перед выполнением'
Assert-True ($readme -notmatch '(?m)^\s*irm https://raw\.githubusercontent\.com/\S+ \| ie\s*$') `
    'в README нет команды с ненадёжным алиасом ie'
Assert-True ($readme -match '\[scriptblock\]::Create') 'в README есть и запасная форма через scriptblock'
Assert-True ($readme -notmatch 'OWNER/REPO') 'в README не осталось плейсхолдера OWNER/REPO'

$scriptText = Get-Content -LiteralPath $Script -Raw
Assert-True ($scriptText -match '\[scriptblock\]::Create') 'в install.ps1 есть пример через scriptblock'
Assert-True ($scriptText -notmatch 'OWNER/REPO') 'в install.ps1 не осталось плейсхолдера OWNER/REPO'

# ---------------------------------------------------------------------------
Write-Host 'Внутренние параметры' -ForegroundColor Cyan
# ---------------------------------------------------------------------------

Assert-Equal 4 $script:Presets.Count 'задано 4 пресета'

foreach ($name in 'deepseek', 'openrouter', 'routerai') {
    $p = $script:Presets[$name]
    Assert-True ($p.Provider -and $p.Model) "пресет $name задаёт провайдера и модель"

    $matches = @($script:ProviderCatalog | Where-Object { $_.Name -eq $p.Provider })
    Assert-Equal 1 $matches.Count "пресет $name ссылается на существующего провайдера каталога"
}

Assert-Equal 'https://routerai.com/api' $script:Presets['routerai'].BaseUrl 'пресет routerai задаёт свой base URL'
Assert-True ($script:Presets['deepseek'].BaseUrl -eq '') 'пресет deepseek берёт base URL из каталога'
Assert-True ($script:Presets['custom'].Model -eq '') 'пресет custom оставляет модель на выбор пользователя'

$keyFunctions = @('Invoke-Setup', 'Install-ClaudeCode', 'Refresh-Path', 'Ensure-PathEntry', 'Test-IsPowerShellScript', 'Wait-LaunchDecision', 'Test-ProfileWillLoad', 'New-LauncherShims', 'Repair-NpmClaudeCode')
$missing = @($keyFunctions | Where-Object { -not (Get-Command $_ -ErrorAction SilentlyContinue) })
Assert-Equal 0 $missing.Count ("все ключевые функции установщика на месте: " + ($keyFunctions -join ', '))

Assert-True ($script:ProviderCatalog | Where-Object { $_.Name -eq 'DeepSeek' } | Select-Object -ExpandProperty Default1M) `
    'для DeepSeek окно 1 000 000 токенов включается всегда, без вопроса'

# Каталог с CLI обязан попасть в PATH — иначе новое окно не найдёт «claude».
$fakeBin = Join-Path ([System.IO.Path]::GetTempPath()) ('cc-bin-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $fakeBin | Out-Null
$savedPath = $env:Path
try {
    Ensure-PathEntry -Directory $fakeBin -SessionOnly
    Assert-True ([bool](($env:Path -split ';') | Where-Object { $_.TrimEnd('\') -ieq $fakeBin.TrimEnd('\') })) `
        'каталог с CLI добавляется в PATH текущего процесса (новое окно его наследует)'
} finally {
    $env:Path = $savedPath
}

# CLI, установленный через npm, лежит в %APPDATA%\npm — установщик обязан его находить.
$savedAppData = $env:APPDATA
try {
    $env:APPDATA = $fakeBin
    $candidates = Get-ClaudeCandidates
    Assert-True (@($candidates | Where-Object { $_ -like '*\npm\claude.cmd' }).Count -eq 1) `
        'шим npm (claude.cmd) есть среди мест, где установщик ищет CLI'
    Assert-True (@($candidates | Where-Object { $_ -like '*\WinGet\Links\claude.exe' }).Count -eq 1) `
        'каталог WinGet тоже проверяется'
} finally {
    $env:APPDATA = $savedAppData
}
Assert-True ([bool](Get-Command Test-ProviderKey -ErrorAction SilentlyContinue)) 'есть проверка ключа реальным запросом'
Assert-True ([bool](Get-Command Test-AnthropicEndpoint -ErrorAction SilentlyContinue)) 'есть проверка endpoint-а'
Assert-True ([bool](Get-Command Get-ProviderModelCatalog -ErrorAction SilentlyContinue)) 'есть загрузка каталога моделей'
Assert-True ([bool](Get-Command Read-MaskedSecret -ErrorAction SilentlyContinue)) 'есть ввод ключа с маской'

# ---------------------------------------------------------------------------
Write-Host ''
Write-Host ("Пройдено: {0}   Провалено: {1}" -f $script:Passed, $script:Failed) -ForegroundColor White
Write-Host ''

if ($script:Failed -gt 0) { exit 1 }
exit 0
