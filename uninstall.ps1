# Stop and remove the rdp-keepalive logon task.
#
#   powershell -ExecutionPolicy Bypass -File .\uninstall.ps1
#   powershell -ExecutionPolicy Bypass -File .\uninstall.ps1 -Purge   (also deletes the installed copy)

param(
    [switch]$Purge
)

$ErrorActionPreference = 'Continue'
$TaskName = 'rdp-keepalive'
$InstallDir = Join-Path $env:LOCALAPPDATA 'Programs\rdp-keepalive'
$ShortcutPath = Join-Path ([Environment]::GetFolderPath('Startup')) 'rdp-keepalive.lnk'

if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "removed task '$TaskName'"
}
else {
    Write-Host "no task named '$TaskName'"
}

if (Test-Path -LiteralPath $ShortcutPath) {
    Remove-Item -LiteralPath $ShortcutPath -Force
    Write-Host "removed Startup shortcut: $ShortcutPath"
}

# Nothing should outlive the task; a stray process would keep clicking.
Get-Process -Name 'rdp-keepalive' -ErrorAction SilentlyContinue | Stop-Process -Force
Write-Host 'stopped any running rdp-keepalive process'

if ($Purge) {
    if (Test-Path -LiteralPath $InstallDir) {
        Remove-Item -LiteralPath $InstallDir -Recurse -Force
        Write-Host "removed $InstallDir"
    }

    $configDir = Join-Path $env:LOCALAPPDATA 'rdp-keepalive'
    if (Test-Path -LiteralPath $configDir) {
        Remove-Item -LiteralPath $configDir -Recurse -Force
        Write-Host "removed $configDir"
    }
}
