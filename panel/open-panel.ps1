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

function Get-OrCreateToken {
    $token = ''
    if (Test-Path -LiteralPath $HomeProfile) {
        try { $token = [string]((Get-Content -LiteralPath $HomeProfile -Raw -Encoding UTF8 | ConvertFrom-Json).token) } catch { }
    }
    if ($token) { return $token }

    $bytes = New-Object byte[] 16
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $token = [Convert]::ToBase64String($bytes).Replace('+', '-').Replace('/', '_').TrimEnd('=')

    $dir = Split-Path -Parent $HomeProfile
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    @{ token = $token } | ConvertTo-Json | Set-Content -LiteralPath $HomeProfile -Encoding UTF8
    return $token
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

$token = Get-OrCreateToken

if (-not (Test-PanelAlive -Port $Port)) {
    # Поднимаем сервер скрыто: консольного окна видеть не должно.
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $psExe -WindowStyle Hidden -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
        '-File', $ServerPath, '-Port', $Port, '-NoBrowser', '-IdleMinutes', $IdleMinutes
    ) | Out-Null

    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 300
        if (Test-PanelAlive -Port $Port) { break }
    }
}

$url = "http://127.0.0.1:$Port/?t=$token"
if ($Profile) { $url += "&profile=$Profile" }

Start-Process $url | Out-Null
