#Requires -Version 5.1
<#
.SYNOPSIS
    Поднимает панель управления Claude Code и открывает её в браузере.

.DESCRIPTION
    Вызывается ярлыком «Панель Claude Code» и командой claude-panel.

    Порядок:
      1. если на порту висит старая версия панели — вытесняем её и ждём,
         пока порт освободится;
      2. поднимаем новый сервер и ждём, пока он ответит маркером версии;
      3. открываем страницу.

    Токена доступа нет намеренно: сервер слушает только 127.0.0.1, а любой
    процесс твоего пользователя и так имеет доступ к файлам в ~/.claude.
    Токен в URL жил в истории браузера и расходился с серверным — панель
    отвечала «неверный токен» при правильном адресе.

.EXAMPLE
    .\open-panel.ps1
    .\open-panel.ps1 -Port 9000
    .\open-panel.ps1 -Profile deepseek
#>

[CmdletBinding()]
param(
    [int]$Port = 8765,
    [int]$IdleMinutes = 45,
    [string]$Profile = ''
)

$ErrorActionPreference = 'Stop'

$PanelDir   = $PSScriptRoot
$ServerPath = Join-Path $PanelDir 'server.ps1'

function Get-PortOwner {
    <# Кто слушает порт. #>
    param([int]$Port)
    try {
        $c = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($c) { return [int]$c.OwningProcess }
    } catch { }
    return 0
}

function Stop-PanelServer {
    <# Останавливает ТОЛЬКО нашу панель: проверяем, что это powershell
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
        Write-Host ("Укажи другой порт: claude-panel.cmd -Port 9000") -ForegroundColor Yellow
        return $false
    }

    Stop-Process -Id $owner -Force -ErrorAction SilentlyContinue
    return $true
}

function Wait-PanelReady {
    <# 'ready' — наш сервер отвечает; 'old' — отвечает старая версия;
       'none' — никто не отвечает. #>
    param([int]$Port, [int]$TimeoutSec = 25)

    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        try {
            $req = [System.Net.WebRequest]::Create("http://127.0.0.1:$Port/api/state")
            $req.Method = 'GET'
            $req.Timeout = 2000
            $resp = $req.GetResponse()
            $marker = ''
            try { $marker = [string]$resp.Headers['x-panel-version'] } catch { }
            $resp.Close()
            if ($marker -eq '2') { return 'ready' }
            return 'old'
        } catch {
            $ex = $_.Exception
            if ($ex.Response -and $ex.Response.StatusCode -eq 403) { return 'old' }
            Start-Sleep -Milliseconds 300
        }
    }
    return 'none'
}

# 1. Вытесняем старую панель, если она висит на порту.
if ((Get-PortOwner -Port $Port) -gt 0) {
    if (Stop-PanelServer -Port $Port) {
        for ($i = 0; $i -lt 30; $i++) {
            if ((Get-PortOwner -Port $Port) -le 0) { break }
            Start-Sleep -Milliseconds 250
        }
    }
}

# 2. Поднимаем сервер и ждём его.
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
Start-Process -FilePath $psExe -WindowStyle Hidden -ArgumentList @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
    '-File', $ServerPath, '-Port', $Port, '-NoBrowser', '-IdleMinutes', $IdleMinutes
) | Out-Null

$status = Wait-PanelReady -Port $Port
if ($status -ne 'ready') {
    Write-Host 'Панель управления не поднялась.' -ForegroundColor Red
    if ($status -eq 'old') {
        Write-Host 'На порту отвечает старая версия панели — переустанови установщик.' -ForegroundColor Red
    } else {
        Write-Host 'Проверь, свободен ли порт и запускается ли сервер.' -ForegroundColor Red
    }
    exit 1
}

# 3. Открываем страницу. Адрес короткий — его можно держать в закладках.
$url = "http://127.0.0.1:$Port/"
if ($Profile) { $url += "?profile=$Profile" }

Start-Process $url | Out-Null
