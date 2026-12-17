<#
.SYNOPSIS
    Проверки локальной панели управления (panel/server.ps1).

.DESCRIPTION
    Скрипт поднимает сервер в отдельном процессе на свободном порту,
    с подменённым USERPROFILE (чтобы не трогать настоящий ~/.claude),
    и проверяет API: состояние, профиль, ключ, запуск, удаление, токен.

    Код возврата 0 — все проверки прошли.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-Panel.ps1
#>

[CmdletBinding()]
param(
    [string]$RepoRoot
)

$ErrorActionPreference = 'Stop'

if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $PSScriptRoot }
$ServerPath = Join-Path $RepoRoot 'panel\server.ps1'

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

function Get-FreePort {
    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $listener.Stop()
    return $port
}

function Test-PanelListening {
    param([int]$Port)

    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect('127.0.0.1', $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne(800)) { return $false }
        $client.EndConnect($iar)
        return $true
    } catch {
        return $false
    } finally {
        try { $client.Close() } catch { }
    }
}

function Invoke-Panel {
    param([string]$Url, [string]$Method = 'GET', [string]$Body = '', [string]$Token = '', [string]$Cookie = '')

    $request = [System.Net.WebRequest]::Create($Url)
    $request.Method = $Method
    $request.Timeout = 20000
    if ($Token)  { $request.Headers.Add('x-panel-token', $Token) }
    if ($Cookie) { $request.Headers.Add('Cookie', $Cookie) }
    if ($Body) {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
        $request.ContentLength = $bytes.Length
        $request.ContentType = 'application/json; charset=utf-8'
        $stream = $request.GetRequestStream()
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Close()
    }

    try {
        $response = $request.GetResponse()
        $reader = New-Object System.IO.StreamReader($response.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $text = $reader.ReadToEnd()
        $reader.Close()
        $headers = @{}
        foreach ($key in $response.Headers.AllKeys) { $headers[$key] = $response.Headers[$key] }
        $code = [int]$response.StatusCode
        $response.Close()
        return [pscustomobject]@{ Status = $code; Body = $text; Headers = $headers }
    } catch [System.Net.WebException] {
        $resp = $_.Exception.Response
        if (-not $resp) { throw }
        $reader = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $text = $reader.ReadToEnd()
        $reader.Close()
        $headers = @{}
        foreach ($key in $resp.Headers.AllKeys) { $headers[$key] = $resp.Headers[$key] }
        $code = [int]$resp.StatusCode
        $resp.Close()
        return [pscustomobject]@{ Status = $code; Body = $text; Headers = $headers }
    }
}

Write-Host ''
Write-Host 'Проверки панели управления' -ForegroundColor White
Write-Host '─────────────────────────' -ForegroundColor DarkGray

# Прокси не нужен и только мешает локальным запросам
try { [System.Net.WebRequest]::DefaultWebProxy = $null } catch { }

Assert-True (Test-Path -LiteralPath $ServerPath) 'panel/server.ps1 существует'
Assert-True (Test-Path -LiteralPath (Join-Path $RepoRoot 'panel\index.html')) 'panel/index.html существует'

# --- песочница -------------------------------------------------------------
$sandbox = Join-Path ([System.IO.Path]::GetTempPath()) ('cc-panel-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $sandbox | Out-Null

$savedProfile = $env:USERPROFILE
$savedHome    = $env:HOME
$env:USERPROFILE = $sandbox
$env:HOME        = $sandbox

$port = Get-FreePort
$job = $null
try {
    $job = Start-Job -ScriptBlock {
        param($path, $port)
        & $path -Port $port -NoBrowser
    } -ArgumentList $ServerPath, $port

    # ждём, пока сервер поднимется (страница открыта без токена — API нет)
    $ready = $false
    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 250
        try {
            $probe = Invoke-Panel -Url "http://127.0.0.1:$port/"
            if ($probe.Status -eq 200) { $ready = $true; break }
        } catch { }
    }
    Assert-True $ready 'сервер поднимается и отвечает'

    if ($ready) {
        # --- токен ------------------------------------------------------------
        $tokenFile = Join-Path $sandbox '.claude\cc-home.json'
        Assert-True (Test-Path -LiteralPath $tokenFile) 'токен доступа сохранён в ~/.claude/cc-home.json'

        $token = ''
        if (Test-Path -LiteralPath $tokenFile) {
            $token = (Get-Content -LiteralPath $tokenFile -Raw -Encoding UTF8 | ConvertFrom-Json).token
        }
        Assert-True ([bool]$token) 'токен не пустой'

        $noToken = Invoke-Panel -Url "http://127.0.0.1:$port/api/state"
        Assert-Equal 403 $noToken.Status 'без токена API отвечает 403'

        $page = Invoke-Panel -Url "http://127.0.0.1:$port/"
        Assert-Equal 200 $page.Status 'страница панели отдаётся'
        Assert-True ($page.Body -match 'Claude Code') 'страница содержит интерфейс панели'

        # Страница выдаёт cookie с токеном: по ней API работает без токена
        # в адресе. Раньше токен жил в URL и расходился с серверным — панель
        # отвечала «неверный токен» при правильном адресе.
        $cookie = ''
        if ($page.Headers -and $page.Headers['Set-Cookie']) { $cookie = ($page.Headers['Set-Cookie'] -split ';')[0] }
        Assert-True ([bool]$cookie) 'страница выдаёт cookie с токеном'
        if ($cookie) {
            $byCookie = Invoke-Panel -Url "http://127.0.0.1:$port/api/state" -Cookie $cookie
            Assert-Equal 200 $byCookie.Status 'API принимает запрос по cookie из страницы'
        }

        # --- состояние --------------------------------------------------------
        $state = Invoke-Panel -Url "http://127.0.0.1:$port/api/state" -Token $token
        $stateJson = $state.Body | ConvertFrom-Json
        Assert-Equal 4 @($stateJson.providers).Count 'в состоянии 4 провайдера из каталога'
        Assert-True ([bool]$stateJson.claudeDir) 'в состоянии указан каталог ~/.claude'

        # --- создание профиля -------------------------------------------------
        $slug = 'testprofile'
        $settings = @{
            env = @{
                ANTHROPIC_BASE_URL       = 'https://api.deepseek.com/anthropic'
                ANTHROPIC_MODEL          = 'deepseek-flash[1m]'
                ANTHROPIC_DEFAULT_SONNET_MODEL = 'deepseek-flash[1m]'
                ANTHROPIC_DEFAULT_OPUS_MODEL   = 'deepseek-flash[1m]'
                ANTHROPIC_DEFAULT_HAIKU_MODEL  = 'deepseek-flash[1m]'
                CLAUDE_CODE_AUTO_COMPACT_WINDOW = '450000'
            }
            model        = 'sonnet'
            effortLevel  = 'high'
        }
        $payload = @{ settings = $settings; key = 'ТЕСТОВЫЙ_КЛЮЧ_НЕ_РЕАЛЬНЫЙ'; authStyle = 'bearer' } | ConvertTo-Json -Depth 10

        $created = Invoke-Panel -Url "http://127.0.0.1:$port/api/profile/$slug" -Method 'POST' -Body $payload -Token $token
        Assert-Equal 200 $created.Status 'профиль создаётся через API'

        Assert-True (Test-Path -LiteralPath (Join-Path $sandbox ".claude\settings.$slug.json")) 'файл настроек создан'
        Assert-True (Test-Path -LiteralPath (Join-Path $sandbox ".claude\cc-$slug.env")) 'файл ключа создан'

        # --- ключ не утекает ---------------------------------------------------
        $read = Invoke-Panel -Url "http://127.0.0.1:$port/api/profile/$slug" -Token $token
        $profileJson = $read.Body | ConvertFrom-Json
        Assert-True ([bool]$profileJson.hasKey) 'панель сообщает, что ключ есть'
        Assert-True ($read.Body -notmatch 'ТЕСТОВЫЙ_КЛЮЧ_НЕ_РЕАЛЬНЫЙ') 'значение ключа не возвращается в ответе API'
        Assert-Equal 'deepseek-flash[1m]' $profileJson.model 'модель прочитана из файла'
        Assert-Equal '450000' $profileJson.contextWindow 'лимит контекста прочитан из файла'

        # --- команда в профиле PowerShell -------------------------------------
        $profileFile = Join-Path $sandbox 'Documents\WindowsPowerShell\Microsoft.PowerShell_profile.ps1'
        $hasPanelFn = $false
        $hasProfileFn = $false
        if (Test-Path -LiteralPath $profileFile) {
            $text = Get-Content -LiteralPath $profileFile -Raw -Encoding UTF8
            $hasPanelFn    = $text -match 'claude-panel'
            $hasProfileFn = $text -match ("claude-" + [regex]::Escape($slug))
        }
        Assert-True $hasPanelFn 'команда claude-panel добавлена в профиль PowerShell'
        Assert-True $hasProfileFn ('команда claude-' + $slug + ' добавлена в профиль PowerShell')

        # --- удаление ---------------------------------------------------------
        $deleted = Invoke-Panel -Url "http://127.0.0.1:$port/api/profile/$slug" -Method 'DELETE' -Token $token
        Assert-Equal 200 $deleted.Status 'профиль удаляется через API'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $sandbox ".claude\settings.$slug.json"))) 'файл настроек удалён'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $sandbox ".claude\cc-$slug.env"))) 'файл ключа удалён'

        # --- выключение панели: никаких фоновых процессов после себя ------
        $shutdown = Invoke-Panel -Url "http://127.0.0.1:$port/api/shutdown" -Method 'POST' -Token $token
        Assert-Equal 200 $shutdown.Status 'панель выключается по кнопке'

        $stopped = $false
        for ($i = 0; $i -lt 30; $i++) {
            Start-Sleep -Milliseconds 250
            if (-not (Test-PanelListening -Port $port)) { $stopped = $true; break }
        }
        Assert-True $stopped 'сервер действительно остановился (фоновых процессов не остаётся)'
    }
} finally {
    if ($job) {
        Stop-Job -Job $job -ErrorAction SilentlyContinue
        Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
    }
    $env:USERPROFILE = $savedProfile
    $env:HOME        = $savedHome
}

Write-Host ''
Write-Host ("Пройдено: {0}   Провалено: {1}" -f $script:Passed, $script:Failed) -ForegroundColor White
Write-Host ''

if ($script:Failed -gt 0) { exit 1 }
exit 0
