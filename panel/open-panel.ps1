#Requires -Version 5.1
<#
.SYNOPSIS
    Запускает панель управления Claude Code: поднимает сервер (если ещё не поднят)
    и открывает страницу в браузере.

.DESCRIPTION
    Вызывается ярлыком на рабочем столе. Никакого фонового процесса на весь
    день: сервер поднимается по требованию, а по простою выключается сам
    (IdleMinutes в server.ps1) либо по кнопке «Закрыть панель».

.EXAMPLE
    .\open-panel.ps1
    .\open-panel.ps1 -Port 9000
#>

[CmdletBinding()]
param(
    [int]$Port = 8765,
    [int]$IdleMinutes = 45,
    [string]$Profile = ''
)

$ErrorActionPreference = 'Stop'

$PanelDir    = $PSScriptRoot
$ServerPath  = Join-Path $PanelDir 'server.ps1'
$HomeProfile = Join-Path $env:USERPROFILE '.claude\cc-home.json'

function Get-SavedToken {
    <# Только читает токен. Создаёт его сервер — так токен всегда один
       и никогда не расходится между двумя процессами. #>
    if (Test-Path -LiteralPath $HomeProfile) {
        try { return [string]((Get-Content -LiteralPath $HomeProfile -Raw -Encoding UTF8 | ConvertFrom-Json).token) } catch { }
    }
    return ''
}

function Test-PanelAlive {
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

function Get-PortOwner {
    <# Кто слушает порт. #>
    param([int]$Port)
    try {
        $c = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($c) { return [int]$c.OwningProcess }
    } catch { }
    return 0
}

function Test-PanelServer {
    <# 'ours' — на порту наша панель; 'foreign' — другая программа; 'none' — никого. #>
    param([int]$Port, [string]$Token)

    try {
        $req = [System.Net.WebRequest]::Create("http://127.0.0.1:$Port/api/state")
        $req.Method = 'GET'
        $req.Timeout = 2500
        if ($Token) { $req.Headers.Add('x-panel-token', $Token) }
        $resp = $req.GetResponse()
        $marker = ''
        try { $marker = [string]$resp.Headers['x-panel'] } catch { }
        $resp.Close()
        if ($marker -eq 'claude-code-panel') { return 'ours' }
        return 'foreign'
    } catch {
        $ex = $_.Exception
        if ($ex.Response -and $ex.Response.StatusCode -eq 403) { return 'ours' }
        return 'none'
    }
}

function Stop-PanelServer {
    <# Останавливает ТОЛЬКО наш сервер панели: проверяем, что это powershell,
       и в его командной строке наш server.ps1. Чужой процесс не трогаем. #>
    param([int]$Port)

    $owner = Get-PortOwner -Port $Port
    if ($owner -le 0) { return $false }

    $proc = Get-CimInstance Win32_Process -Filter "ProcessId=$owner" -ErrorAction SilentlyContinue
    if (-not $proc) { return $false }

    $isShell = ($proc.Name -match '^(powershell|pwsh)')
    $isOurs  = ($proc.CommandLine -and $proc.CommandLine -match 'server\.ps1')
    if (-not ($isShell -and $isOurs)) {
        Write-Host ("Порт {0} занят процессом {1}, который не является панелью — не трогаю его." -f $Port, $proc.Name) -ForegroundColor Yellow
        return $false
    }

    Stop-Process -Id $owner -Force -ErrorAction SilentlyContinue
    return $true
}

$token = Get-SavedToken
$state = Test-PanelServer -Port $Port -Token $token

if ($state -eq 'ours') {
    # Панель на порту уже работает, но с другим токеном — перезапускаем её,
    # иначе браузер получит «неверный токен».
    [void](Stop-PanelServer -Port $Port)
    Start-Sleep -Milliseconds 700
    $state = 'none'
}

if ($state -eq 'foreign') {
    Write-Host ("Порт {0} занят другой программой — панель не может подняться." -f $Port) -ForegroundColor Yellow
    Write-Host 'Укажи другой порт: claude-panel.cmd -Port 9000' -ForegroundColor Yellow
    exit 1
}

if ($state -eq 'none') {
    # Поднимаем сервер скрыто: консольного окна видеть не должно.
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $psExe -WindowStyle Hidden -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
        '-File', $ServerPath, '-Port', $Port, '-NoBrowser', '-IdleMinutes', $IdleMinutes
    ) | Out-Null

    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 300
        if (Test-PanelServer -Port $Port -Token (Get-SavedToken) -ne 'none') { break }
    }
}

# Токен читаем после старта сервера: сервер его и создал, и записал.
$token = ''
for ($i = 0; $i -lt 20; $i++) {
    $token = Get-SavedToken
    if ($token) { break }
    Start-Sleep -Milliseconds 200
}
if (-not $token) {
    Write-Host 'Не удалось получить токен доступа к панели.' -ForegroundColor Red
    exit 1
}

# Токен в адресе больше не нужен: сервер отдаёт страницу с cookie.
# Адрес короткий и его можно спокойно добавить в закладки.
$url = "http://127.0.0.1:$Port/"
if ($Profile) { $url += "?profile=$Profile" }

Start-Process $url | Out-Null
