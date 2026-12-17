#Requires -Version 5.1
<#
.SYNOPSIS
    Локальная панель управления Claude Code: HTTP-сервер на 127.0.0.1 + страница в браузере.

.DESCRIPTION
    Работает без Node.js, Python и прав администратора: сервер поднимается на
    System.Net.Sockets.TcpListener (в отличие от HttpListener, который на Windows
    требует URL-ACL для не-административных пользователей).

    Что умеет:
      * показать установленные профили (settings.<slug>.json + cc-<slug>.env);
      * создать/изменить профиль: провайдер, base URL, модель, контекстное окно,
        стиль авторизации, ключ;
      * проверить ключ реальным запросом к провайдеру;
      * запустить Claude Code с выбранным профилем в новом окне PowerShell;
      * показать состояние установки (где CLI, версия, профиль, PATH).

    Секрет: ключ никогда не уходит наружу — ни в HTML, ни в ответы API.
    В ответе только признак «ключ есть / нет». Запись ключа идёт в отдельный
    файл cc-<slug>.env с закрытым ACL.

.EXAMPLE
    .\server.ps1                 # поднять панель и открыть браузер
    .\server.ps1 -Port 9000      # другой порт
    .\server.ps1 -NoBrowser      # не открывать браузер (только для тестов)
#>

[CmdletBinding()]
param(
    [int]$Port = 8765,
    [switch]$NoBrowser,
    # Сколько минут простоя выдержать до выхода. 0 — не выходить.
    # Нужно, чтобы панель не висела фоновым процессом после закрытия вкладки.
    [int]$IdleMinutes = 0,
    # Внутренний: только загрузить функции (для тестов). Имя намеренно не
    # SkipMain — при подключении install.ps1 его параметры попадают в нашу
    # область и перетирают одноимённые.
    [switch]$SkipServer
)

$ErrorActionPreference = 'Stop'

try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# ---------------------------------------------------------------------------
# Пути
# ---------------------------------------------------------------------------

$PanelDir = $PSScriptRoot
$ClaudeDir = Join-Path $env:USERPROFILE '.claude'
$HomeProfile = Join-Path $ClaudeDir 'cc-home.json'   # служебное: токен доступа и порт

# Write-Warn нужен до подключения install.ps1 (который определит свой).
if (-not (Get-Command Write-Warn -ErrorAction SilentlyContinue)) {
    function Write-Warn { param([string]$Text) Write-Host "! $Text" -ForegroundColor Yellow }
}

# Переиспользуем логику установщика: каталог провайдеров, формат файлов,
# функции профиля, проверка ключа. В репозитории install.ps1 лежит уровнем
# выше, в ~/.claude/panel — рядом с сервером.
$InstallerPath = Join-Path $PanelDir 'install.ps1'
if (-not (Test-Path -LiteralPath $InstallerPath)) {
    $InstallerPath = Join-Path (Split-Path -Parent $PanelDir) 'install.ps1'
}
if (Test-Path -LiteralPath $InstallerPath) {
    . $InstallerPath -SkipMain
} else {
    Write-Warn 'Рядом нет install.ps1 — панель работает в ограниченном режиме.'
}

# ---------------------------------------------------------------------------
# Утилиты
# ---------------------------------------------------------------------------

function Get-PanelToken {
    <# Токен доступа к панели.

       Кэшируется на весь срок жизни сервера. Раньше, если файл читался не как
       ожидалось, токен генерировался заново на каждый запрос — и токен в адресе
       страницы никогда не совпадал с тем, который ждал API. #>
    if ($script:PanelToken) { return $script:PanelToken }

    if (Test-Path -LiteralPath $HomeProfile) {
        try {
            $saved = Get-Content -LiteralPath $HomeProfile -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($saved.token) {
                $script:PanelToken = [string]$saved.token
                return $script:PanelToken
            }
        } catch { }
    }
    $bytes = New-Object byte[] 16
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $token = [Convert]::ToBase64String($bytes).Replace('+', '-').Replace('/', '_').TrimEnd('=')

    $dir = Split-Path -Parent $HomeProfile
    try {
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        @{ token = $token } | ConvertTo-Json | Set-Content -LiteralPath $HomeProfile -Encoding UTF8
    } catch {
        Write-Warn "Не удалось сохранить токен в $HomeProfile : $($_.Exception.Message)"
    }

    $script:PanelToken = $token
    return $token
}

function Get-ProfileSlugs {
    <# Все профили, которые уже есть в ~/.claude. #>
    if (-not (Test-Path -LiteralPath $ClaudeDir)) { return @() }
    return @(Get-ChildItem -LiteralPath $ClaudeDir -Filter 'settings.*.json' -File -ErrorAction SilentlyContinue |
             ForEach-Object { $_.BaseName -replace '^settings\.', '' } |
             Where-Object { $_ } | Sort-Object -Unique)
}

function Read-Profile {
    <# Профиль для панели. Ключ НЕ возвращается — только признак наличия. #>
    param([Parameter(Mandatory)][string]$Slug)

    $settingsPath = Join-Path $ClaudeDir "settings.$Slug.json"
    $keyPath      = Join-Path $ClaudeDir "cc-$Slug.env"

    $settings = $null
    if (Test-Path -LiteralPath $settingsPath) {
        try { $settings = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
    }

    $hasKey = $false
    $keyName = ''
    if (Test-Path -LiteralPath $keyPath) {
        $hasKey = $true
        $first = (Get-Content -LiteralPath $keyPath -TotalCount 1)
        if ($first -match '^\s*([^#=\s]+)\s*=') { $keyName = $matches[1] }
    }

    $env = $null
    if ($settings -and ($settings.PSObject.Properties.Name -contains 'env')) { $env = $settings.env }

    return [pscustomobject]@{
        slug           = $Slug
        hasSettings    = [bool]$settings
        hasKey         = $hasKey
        keyVariable    = $keyName
        baseUrl        = $(if ($env) { $env.ANTHROPIC_BASE_URL } else { '' })
        model          = $(if ($env) { $env.ANTHROPIC_MODEL } else { '' })
        contextWindow  = $(if ($env) { $env.CLAUDE_CODE_AUTO_COMPACT_WINDOW } else { '450000' })
        effortLevel    = $(if ($settings) { $settings.effortLevel } else { 'high' })
        theme          = $(if ($settings) { $settings.theme } else { '' })
        tui            = $(if ($settings) { $settings.tui } else { '' })
        settingsPath   = $settingsPath
        keyPath        = $keyPath
    }
}

function Write-Profile {
    <# Сохраняет профиль: конфиг + ключ + команда запуска в профиле PowerShell. #>
    param(
        [Parameter(Mandatory)][string]$Slug,
        # Без типа: ConvertFrom-Json отдаёт PSCustomObject, а не хеш-таблицу.
        [Parameter(Mandatory)]$Settings,
        [string]$Key = '',
        [string]$AuthStyle = 'bearer'
    )

    if (-not (Test-Path -LiteralPath $ClaudeDir)) {
        New-Item -ItemType Directory -Path $ClaudeDir -Force | Out-Null
    }

    $settingsPath = Join-Path $ClaudeDir "settings.$Slug.json"
    $keyPath      = Join-Path $ClaudeDir "cc-$Slug.env"

    # 1. Конфиг
    $json = $Settings | ConvertTo-Json -Depth 10
    $null = $json | ConvertFrom-Json -ErrorAction Stop   # валидация

    if (Test-Path -LiteralPath $settingsPath) {
        Copy-Item -LiteralPath $settingsPath -Destination "$settingsPath.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')" -Force
    }
    Set-FileContent -Path $settingsPath -Content ($json + "`r`n") -Encoding 'utf8'

    # 2. Ключ — только если его передали
    if ($Key) {
        if (Test-Path -LiteralPath $keyPath) {
            Copy-Item -LiteralPath $keyPath -Destination "$keyPath.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')" -Force
        }
        $varName = if ($AuthStyle -eq 'x-api-key') { 'ANTHROPIC_API_KEY' } else { 'ANTHROPIC_AUTH_TOKEN' }
        Set-FileContent -Path $keyPath -Content ("$varName=$Key`r`n") -Encoding 'utf8'
        if (Get-Command Protect-KeyFile -ErrorAction SilentlyContinue) {
            [void](Protect-KeyFile -Path $keyPath)
        }
    }

    # 3. Команды запуска в профиле PowerShell: профиль провайдера, общий алиас
    #    и команда самой панели — чтобы профиль был самодостаточным.
    if (Get-Command Install-ProfileBlock -ErrorAction SilentlyContinue) {
        $panelRegion = @'
# >>> claude-code-setup (managed) v1:panel >>>
function claude-panel { & "$HOME\.claude\panel\server.ps1" }
# <<< claude-code-setup (managed) v1:panel <<<
'@
        $parts = @(
            (Get-ProviderBlock -Slug $Slug -SettingsFileName "settings.$Slug.json" -KeyFileName "cc-$Slug.env").Trim(),
            (Get-AliasBlock -TargetSlug $Slug).Trim(),
            $panelRegion.Trim()
        )
        Install-ProfileBlock -ProfilePath (Get-ShellProfilePath) -Slugs @($Slug, 'ai', 'panel') `
                              -Block ($parts -join "`r`n`r`n") | Out-Null
    }

    return (Read-Profile -Slug $Slug)
}

function Remove-Profile {
    param([Parameter(Mandatory)][string]$Slug)

    $settingsPath = Join-Path $ClaudeDir "settings.$Slug.json"
    $keyPath      = Join-Path $ClaudeDir "cc-$Slug.env"
    $removed = @()

    foreach ($f in @($settingsPath, $keyPath)) {
        if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force; $removed += (Split-Path -Leaf $f) }
    }
    return $removed
}

function Get-InstallState {
    <# Состояние установки для панели. #>
    $cli = $null
    if (Get-Command Get-ClaudeCommand -ErrorAction SilentlyContinue) { $cli = Get-ClaudeCommand }

    $version = ''
    if ($cli) {
        try { $version = (& $cli --version 2>$null | Select-Object -First 1) } catch { }
    }

    $profilePath = ''
    if (Get-Command Get-ShellProfilePath -ErrorAction SilentlyContinue) { $profilePath = Get-ShellProfilePath }

    $providers = @()
    if ($script:ProviderCatalog) {
        $providers = @($script:ProviderCatalog | ForEach-Object {
            [pscustomobject]@{
                name         = $_.Name
                slug         = $_.Slug
                baseUrl      = $_.BaseUrl
                defaultModel = $_.DefaultModel
                askBaseUrl   = [bool]$_.AskBaseUrl
            }
        })
    }

    return [pscustomobject]@{
        claudePath  = $cli
        version     = $version
        profilePath = $profilePath
        claudeDir   = $ClaudeDir
        providers   = $providers
        powerShell  = $PSVersionTable.PSVersion.ToString()
        nodePresent = [bool](Get-Command node -ErrorAction SilentlyContinue)
    }
}

function Test-ProfileKey {
    <# Проверка ключа реальным запросом к провайдеру. #>
    param([Parameter(Mandatory)][string]$Slug)

    $settingsPath = Join-Path $ClaudeDir "settings.$Slug.json"
    $keyPath      = Join-Path $ClaudeDir "cc-$Slug.env"
    if (-not (Test-Path -LiteralPath $settingsPath)) { throw "Профиль $Slug не найден." }

    $cli = $null
    if (Get-Command Get-ClaudeCommand -ErrorAction SilentlyContinue) { $cli = Get-ClaudeCommand }
    if (-not $cli) { return [pscustomobject]@{ ok = $false; detail = 'Claude Code не установлен.'; unauthorized = $false } }

    if (-not (Test-Path -LiteralPath $keyPath)) { return [pscustomobject]@{ ok = $false; detail = 'Файл ключа не найден.'; unauthorized = $false } }

    if (Get-Command Test-ProviderKey -ErrorAction SilentlyContinue) {
        $result = Test-ProviderKey -ClaudePath $cli -SettingsPath $settingsPath -KeyFile $keyPath -TimeoutSec 45
        return [pscustomobject]@{
            ok           = [bool]$result.Ok
            unauthorized = [bool]$result.Unauthorized
            detail       = $(if (Get-Command Protect-Diagnostic -ErrorAction SilentlyContinue) { Protect-Diagnostic -Text $result.Raw } else { $result.Output })
        }
    }
    return [pscustomobject]@{ ok = $false; unauthorized = $false; detail = 'Проверка недоступна.' }
}

function Start-ClaudeWithProfile {
    <# Запускает Claude Code в новом окне PowerShell с выбранным профилем.
       Через .cmd-шим: он сам подкладывает ключ из .env и не зависит от
       профиля PowerShell (при политике Restricted профиль не грузится). #>
    param([Parameter(Mandatory)][string]$Slug)

    $shim = Join-Path (Join-Path $ClaudeDir 'bin') "claude-$Slug.cmd"
    if (Test-Path -LiteralPath $shim) {
        Start-Process -FilePath $shim | Out-Null
        return $true
    }

    # Шима нет (панель развёрнута вручную) — запускаем напрямую.
    $shell = (Get-Command 'powershell' -ErrorAction SilentlyContinue).Source
    if (-not $shell) { $shell = (Get-Command 'pwsh' -ErrorAction SilentlyContinue).Source }
    if (-not $shell) { $shell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe' }
    Start-Process -FilePath $shell -ArgumentList @('-NoExit', '-Command', "claude-$Slug") | Out-Null
    return $true
}

# ---------------------------------------------------------------------------
# Минимальный HTTP поверх TcpListener
# ---------------------------------------------------------------------------

function Read-HttpRequest {
    param([System.IO.Stream]$Stream)

    $buffer = New-Object System.Collections.Generic.List[byte]
    $one = New-Object byte[] 1
    $headerEnd = -1

    while ($true) {
        $read = $Stream.Read($one, 0, 1)
        if ($read -le 0) { return $null }
        $buffer.Add($one[0])
        if ($buffer.Count -ge 4) {
            $tail = [System.Text.Encoding]::ASCII.GetString($buffer.GetRange($buffer.Count - 4, 4).ToArray())
            if ($tail -eq "`r`n`r`n") { $headerEnd = $buffer.Count; break }
        }
        if ($buffer.Count -gt 65536) { return $null }
    }

    $headerText = [System.Text.Encoding]::UTF8.GetString($buffer.GetRange(0, $headerEnd).ToArray())
    $lines = $headerText -split "`r`n"
    $requestLine = $lines[0].Trim()
    $parts = $requestLine -split ' '
    if ($parts.Count -lt 2) { return $null }

    $headers = @{}
    foreach ($line in $lines[1..($lines.Count - 1)]) {
        if (-not $line) { continue }
        $idx = $line.IndexOf(':')
        if ($idx -lt 1) { continue }
        $headers[$line.Substring(0, $idx).Trim().ToLower()] = $line.Substring($idx + 1).Trim()
    }

    $body = ''
    if ($headers.ContainsKey('content-length')) {
        $length = [int]$headers['content-length']
        if ($length -gt 0 -and $length -lt 1048576) {
            $bodyBytes = New-Object byte[] $length
            $read = 0
            while ($read -lt $length) {
                $got = $Stream.Read($bodyBytes, $read, $length - $read)
                if ($got -le 0) { break }
                $read += $got
            }
            $body = [System.Text.Encoding]::UTF8.GetString($bodyBytes, 0, $read)
        }
    }

    return [pscustomobject]@{
        Method  = $parts[0]
        Path    = $parts[1]
        Query   = $(if ($parts.Count -gt 2) { $parts[2] } else { '' })
        Headers = $headers
        Body    = $body
    }
}

function Send-HttpResponse {
    param(
        [System.IO.Stream]$Stream,
        [int]$Status = 200,
        [string]$ContentType = 'application/json; charset=utf-8',
        [byte[]]$Body = @(),
        [hashtable]$Headers = @{}
    )

    $statusText = @{
        200 = 'OK'; 400 = 'Bad Request'; 403 = 'Forbidden'; 404 = 'Not Found'
        405 = 'Method Not Allowed'; 500 = 'Internal Server Error'
    }
    if (-not $statusText.ContainsKey($Status)) { $statusText[$Status] = 'OK' }

    # В тестах потока нет — отвечаем в пустоту.
    if (-not $Stream) { return }

    $head = "HTTP/1.1 $Status $($statusText[$Status])`r`n"
    $head += "Content-Type: $ContentType`r`n"
    $head += "Content-Length: $($Body.Length)`r`n"
    $head += "Cache-Control: no-store`r`n"
    $head += "Connection: close`r`n"
    foreach ($k in $Headers.Keys) { $head += "$k`: $($Headers[$k])`r`n" }
    $head += "`r`n"

    $headBytes = [System.Text.Encoding]::UTF8.GetBytes($head)
    $Stream.Write($headBytes, 0, $headBytes.Length)
    if ($Body.Length -gt 0) { $Stream.Write($Body, 0, $Body.Length) }
    $Stream.Flush()
}

function ConvertTo-JsonBytes {
    param($Object)
    return [System.Text.Encoding]::UTF8.GetBytes(($Object | ConvertTo-Json -Depth 12))
}

function Get-QueryValue {
    param([string]$Query, [string]$Name)

    if (-not $Query) { return '' }
    $query = $Query -replace '^\?', ''
    foreach ($pair in ($query -split '&')) {
        if ($pair -match "^$Name=(.*)$") { return [System.Uri]::UnescapeDataString($matches[1]) }
    }
    return ''
}

# ---------------------------------------------------------------------------
# Маршруты
# ---------------------------------------------------------------------------

function Invoke-PanelRequest {
    param([Parameter(Mandatory)]$Request, [Parameter(Mandatory)][string]$Token)

    $path = $Request.Path -replace '/+$', ''
    if (-not $path) { $path = '/' }

    # --- Граница безопасности -------------------------------------------------
    # 1. Заголовок Host должен указывать на loopback: иначе вредоносный сайт
    #    может подменить DNS на 127.0.0.1 и достучаться до панели (DNS rebinding).
    $hostHeader = ''
    if ($Request.Headers.ContainsKey('host')) { $hostHeader = $Request.Headers['host'] }
    if ($hostHeader -and $hostHeader -notmatch '^(127\.0\.0\.1|localhost|\[::1\])(:\d+)?$') {
        Send-HttpResponse -Stream $Request.Stream -Status 403 -Body (ConvertTo-JsonBytes 'Хост не распознан.')
        return
    }

    # 2. Запрос не должен приходить с чужого сайта.
    $fetchSite = ''
    if ($Request.Headers.ContainsKey('sec-fetch-site')) { $fetchSite = $Request.Headers['sec-fetch-site'] }
    if ($fetchSite -and ($fetchSite -ne 'same-origin') -and ($fetchSite -ne 'none')) {
        Send-HttpResponse -Stream $Request.Stream -Status 403 -Body (ConvertTo-JsonBytes 'Запрос с чужого сайта запрещён.')
        return
    }

    # 3. Доступ: cookie (ставится при открытии страницы) или заголовок.
    #    Токен в URL больше не нужен — он жил в истории браузера и расходился
    #    с тем, что ждал API.
    $current = Get-PanelToken
    $given = ''
    if ($Request.Headers.ContainsKey('cookie')) {
        foreach ($part in ($Request.Headers['cookie'] -split ';')) {
            $kv = $part.Trim() -split '=', 2
            if ($kv.Count -eq 2 -and $kv[0] -eq 'ccpanel') { $given = $kv[1] }
        }
    }
    if (-not $given -and $Request.Headers.ContainsKey('x-panel-token')) {
        $given = $Request.Headers['x-panel-token']
    }
    if ($path -ne '/' -and $given -ne $current) {
        Send-HttpResponse -Stream $Request.Stream -Status 403 -Body (ConvertTo-JsonBytes 'Нет доступа: неверный токен.')
        return
    }

    # Страница: отдаём её с cookie, в которой токен доступа. Cookie HttpOnly и
    # SameSite=Strict — из чужого сайта её не прочитать и не передать.
    if ($path -eq '/' -and $Request.Method -eq 'GET') {
        $indexPath = Join-Path $PanelDir 'index.html'
        if (-not (Test-Path -LiteralPath $indexPath)) {
            Send-HttpResponse -Stream $Request.Stream -Status 404 -Body (ConvertTo-JsonBytes 'index.html не найден рядом с сервером.')
            return
        }
        Send-HttpResponse -Stream $Request.Stream -Status 200 -ContentType 'text/html; charset=utf-8' `
                          -Body ([System.IO.File]::ReadAllBytes($indexPath)) `
                          -Headers @{ 'Set-Cookie' = "ccpanel=$(Get-PanelToken); HttpOnly; SameSite=Strict; Path=/" }
        return
    }

    # Состояние установки
    if ($path -eq '/api/state' -and $Request.Method -eq 'GET') {
        $state = Get-InstallState
        $state | Add-Member -NotePropertyName profiles -NotePropertyValue @(Get-ProfileSlugs) -Force
        Send-HttpResponse -Stream $Request.Stream -Body (ConvertTo-JsonBytes $state) `
                          -Headers @{ 'x-panel' = 'claude-code-panel' }
        return
    }

    # Один профиль
    if ($path -match '^/api/profile/([A-Za-z0-9._-]+)$') {
        $slug = $matches[1]
        if ($Request.Method -eq 'GET') {
            Send-HttpResponse -Stream $Request.Stream -Body (ConvertTo-JsonBytes (Read-Profile -Slug $slug))
            return
        }
        if ($Request.Method -eq 'POST') {
            $payload = $Request.Body | ConvertFrom-Json
            $settings = $payload.settings
            if (-not $settings) { throw 'Не переданы настройки профиля.' }

            $key = ''
            if ($payload.PSObject.Properties.Name -contains 'key') { $key = [string]$payload.key }
            $auth = 'bearer'
            if ($payload.PSObject.Properties.Name -contains 'authStyle') { $auth = [string]$payload.authStyle }

            $saved = Write-Profile -Slug $slug -Settings $settings -Key $key -AuthStyle $auth
            Send-HttpResponse -Stream $Request.Stream -Body (ConvertTo-JsonBytes $saved)
            return
        }
        if ($Request.Method -eq 'DELETE') {
            $removed = Remove-Profile -Slug $slug
            Send-HttpResponse -Stream $Request.Stream -Body (ConvertTo-JsonBytes @{ removed = $removed })
            return
        }
    }

    # Проверка ключа
    if ($path -match '^/api/profile/([A-Za-z0-9._-]+)/check$' -and $Request.Method -eq 'POST') {
        $slug = $matches[1]
        Send-HttpResponse -Stream $Request.Stream -Body (ConvertTo-JsonBytes (Test-ProfileKey -Slug $slug))
        return
    }

    # Запуск Claude Code
    if ($path -match '^/api/profile/([A-Za-z0-9._-]+)/launch$' -and $Request.Method -eq 'POST') {
        $slug = $matches[1]
        $ok = Start-ClaudeWithProfile -Slug $slug
        Send-HttpResponse -Stream $Request.Stream -Body (ConvertTo-JsonBytes @{ started = $ok; slug = $slug })
        return
    }

    # Выключить панель
    if ($path -eq '/api/shutdown' -and $Request.Method -eq 'POST') {
        $script:StopRequested = $true
        Send-HttpResponse -Stream $Request.Stream -Body (ConvertTo-JsonBytes @{ stopped = $true })
        return
    }

    Send-HttpResponse -Stream $Request.Stream -Status 404 -Body (ConvertTo-JsonBytes 'Не найдено.')
}

# ---------------------------------------------------------------------------
# Запуск сервера
# ---------------------------------------------------------------------------

function Start-PanelServer {
    param([int]$Port = 8765, [switch]$NoBrowser, [int]$IdleMinutes = 0)

    $token = Get-PanelToken
    $script:StopRequested = $false

    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Port)
    $listener.Start()

    $url = "http://127.0.0.1:$Port/?t=$token"

    Write-Host ''
    Write-Host '  Панель управления Claude Code' -ForegroundColor Green
    Write-Host "  $url" -ForegroundColor Cyan
    Write-Host ''
    if ($IdleMinutes -gt 0) {
        Write-Host "  Панель выключится сама через $IdleMinutes мин. без запросов." -ForegroundColor DarkGray
    }
    Write-Host '  Закрой это окно или нажми Ctrl+C, чтобы остановить панель.' -ForegroundColor DarkGray
    Write-Host ''

    if (-not $NoBrowser) {
        try { Start-Process $url | Out-Null } catch { Write-Warn "Не удалось открыть браузер: $($_.Exception.Message)" }
    }

    $lastActivity = Get-Date

    while (-not $script:StopRequested) {
        # Ждём без блокировки, чтобы можно было отследить простой
        if (-not $listener.Pending()) {
            if ($IdleMinutes -gt 0 -and ((Get-Date) - $lastActivity).TotalMinutes -ge $IdleMinutes) {
                Write-Host '  Панель закрыта по простою.'
                break
            }
            Start-Sleep -Milliseconds 400
            continue
        }

        $client = $listener.AcceptTcpClient()
        try {
            $client.ReceiveTimeout = 15000
            $client.SendTimeout    = 15000
            $stream = $client.GetStream()

            $request = Read-HttpRequest -Stream $stream
            if ($request) {
                $request | Add-Member -NotePropertyName Stream -NotePropertyValue $stream -Force
                Invoke-PanelRequest -Request $request -Token $token
                $lastActivity = Get-Date
            }
        } catch {
            # Ошибка одного запроса не должна ронять сервер, но её надо показать
            try { Write-Host ("  ошибка обработки запроса: " + $_.Exception.Message) -ForegroundColor DarkYellow } catch { }
            try { Write-Host (($_ | Out-String)) -ForegroundColor DarkGray } catch { }
        } finally {
            try { $client.Close() } catch { }
        }
    }

    try { $listener.Stop() } catch { }
}

if (-not $SkipServer) {
    Start-PanelServer -Port $Port -NoBrowser:$NoBrowser -IdleMinutes $IdleMinutes
}
