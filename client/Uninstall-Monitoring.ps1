#Requires -Version 5.1
<#
.SYNOPSIS
    Удаляет Grafana Alloy и конфигурацию мониторинга с кассы.
#>

$ErrorActionPreference = "Stop"

$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "[ОШИБКА] Запустите от имени администратора." -ForegroundColor Red
    exit 1
}

$uninstallExe = Join-Path $env:PROGRAMFILES "GrafanaLabs\Alloy\uninstall.exe"
if (Test-Path $uninstallExe) {
    Write-Host "Удаление Grafana Alloy..."
    Start-Process -FilePath $uninstallExe -ArgumentList "/S" -Wait
    Write-Host "[OK] Alloy удалён." -ForegroundColor Green
} else {
    Write-Host "[!] Uninstall.exe не найден по пути $uninstallExe - возможно, Alloy уже удалён." -ForegroundColor Yellow
}

if (Test-Path "C:\RestoMonitor") {
    Remove-Item -Path "C:\RestoMonitor" -Recurse -Force
    Write-Host "[OK] Конфигурация C:\RestoMonitor удалена." -ForegroundColor Green
}
