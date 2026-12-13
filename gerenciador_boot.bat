@echo off
chcp 65001 >nul
title Windows Startup & Boot Manager
set "BAT_PATH=%~f0"
set "SCRIPT_DIR=%~dp0"

powershell -NoProfile -ExecutionPolicy Bypass -Command "$c = Get-Content -LiteralPath $env:BAT_PATH -Raw -Encoding UTF8; $i = $c.LastIndexOf('#===START_POWERSHELL===#'); Invoke-Expression $c.Substring($i)"
exit /b

#===START_POWERSHELL===#
$ErrorActionPreference = 'SilentlyContinue'
$configPath = Join-Path $env:SCRIPT_DIR 'config.json'

if (-not (Test-Path -LiteralPath $configPath)) {
    Write-Host "config.json not found. Please run abrir_configurador.bat first." -ForegroundColor Yellow
    Start-Sleep -Seconds 4
    exit 0
}

$cfg = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
$profiles = @($cfg.Profiles)
$timeout = if ($cfg.TimeoutSeconds) { [int]$cfg.TimeoutSeconds } else { 15 }

$defaultIdx = 0
for ($k = 0; $k -lt $profiles.Count; $k++) {
    if ($profiles[$k].Name -eq $cfg.DefaultProfile) { $defaultIdx = $k; break }
}

function Start-AppCommand($cmd) {
    if ([string]::IsNullOrWhiteSpace($cmd)) { return }
    $cmd = $cmd.Trim()
    if ($cmd -match '^explorer\.exe\s+(shell:AppsFolder\\.+)$') {
        Start-Process -FilePath 'explorer.exe' -ArgumentList $matches[1]
        return
    }
    if ($cmd -match '^"([^"]+)"\s*(.*)$') {
        $exe = $matches[1]; $arg = $matches[2].Trim()
    } elseif ($cmd -match '^(.+?\.(?:exe|bat|cmd|lnk))(?:\s+(.*))?$') {
        $exe = $matches[1].Trim(); $arg = $matches[2].Trim()
    } else {
        $exe = $cmd; $arg = ''
    }
    if ([string]::IsNullOrWhiteSpace($arg)) {
        Start-Process -FilePath $exe
    } else {
        Start-Process -FilePath $exe -ArgumentList $arg
    }
}

Clear-Host
Write-Host "==============================================" -ForegroundColor Cyan
Write-Host "      WINDOWS STARTUP & BOOT MANAGER" -ForegroundColor Cyan
Write-Host "==============================================" -ForegroundColor Cyan
Write-Host ""

for ($k = 0; $k -lt $profiles.Count; $k++) {
    $num = $k + 1
    $tag = if ($k -eq $defaultIdx) { " (default)" } else { "" }
    $color = if ($k -eq $defaultIdx) { 'Green' } else { 'White' }
    $appCount = @($profiles[$k].Apps).Count
    $srvCount = @($profiles[$k].Services).Count
    Write-Host ("  [{0}] {1}{2}  - {3} app(s), {4} service(s)" -f $num, $profiles[$k].Name, $tag, $appCount, $srvCount) -ForegroundColor $color
}
Write-Host "  [0] CLEAN - Do not start any extra apps or services (Esc)" -ForegroundColor Yellow
Write-Host ""

while ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true) }

$selectedIdx = $defaultIdx
$cleanMode   = $false
$defaultName = $profiles[$defaultIdx].Name

for ($i = $timeout; $i -gt 0; $i--) {
    Write-Host ("`rStarting '{0}' in {1,2}s... (1-{2} / Enter = Default | 0/Esc = Clean) " -f $defaultName, $i, $profiles.Count) -NoNewline -ForegroundColor Yellow
    $deadline = (Get-Date).AddSeconds(1)
    while ((Get-Date) -lt $deadline) {
        if ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true)
            if ($key.Key -eq 'Enter') {
                $selectedIdx = $defaultIdx; $i = 0; break
            }
            if ($key.Key -eq 'Escape' -or $key.KeyChar -eq '0') {
                $cleanMode = $true; $i = 0; break
            }
            $n = 0
            if ([int]::TryParse($key.KeyChar.ToString(), [ref]$n)) {
                if ($n -ge 1 -and $n -le $profiles.Count) {
                    $selectedIdx = $n - 1; $i = 0; break
                }
            }
        }
        Start-Sleep -Milliseconds 50
    }
    if ($i -eq 0) { break }
}

Write-Host ""
Write-Host ""

if ($cleanMode) {
    Write-Host "CLEAN mode selected. No extra programs started." -ForegroundColor Yellow
    Start-Sleep -Seconds 2
    exit 0
}

$sel = $profiles[$selectedIdx]
Write-Host "Starting profile: $($sel.Name)..." -ForegroundColor Green

foreach ($srv in @($sel.Services)) {
    Write-Host "  [Service] Starting $srv" -ForegroundColor Magenta
    Start-Service -Name $srv -ErrorAction SilentlyContinue
}

foreach ($app in @($sel.Apps)) {
    Write-Host "  [App] $($app.Name)" -ForegroundColor Cyan
    Start-AppCommand $app.Command
    Start-Sleep -Milliseconds 400
}

Write-Host ""
Write-Host "Done!" -ForegroundColor Green
Start-Sleep -Seconds 2
