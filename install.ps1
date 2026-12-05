# Install rdp-keepalive as a Windows logon task.
#
# Windows' equivalent of the launchd agent that ./install.sh creates on macOS:
# the task starts at logon, restarts itself if it ever exits, and runs in your
# own interactive session so it can click in the client window.
#
#   powershell -ExecutionPolicy Bypass -File .\install.ps1
#   $env:INTERVAL_MIN='4m'; $env:INTERVAL_MAX='9m'; .\install.ps1   (env vars are honoured too)
#
# The binary is copied to %LOCALAPPDATA%\Programs\rdp-keepalive and the task
# points there, not into the checkout: a file built inside a sandboxed folder
# inherits that folder's Low integrity label, and Windows then starts it at low
# integrity, where it is not allowed to move the pointer over a normal client
# window.

param(
    [string]$IntervalMin = $env:INTERVAL_MIN,
    [string]$IntervalMax = $env:INTERVAL_MAX,
    [switch]$NoProbe,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

$TaskName = 'rdp-keepalive'
$SourceExe = Join-Path $PSScriptRoot 'bin\rdp-keepalive.exe'
$InstallDir = Join-Path $env:LOCALAPPDATA 'Programs\rdp-keepalive'
$Exe = Join-Path $InstallDir 'rdp-keepalive.exe'

if (-not (Test-Path -LiteralPath $SourceExe)) {
    Write-Host 'bin\rdp-keepalive.exe is missing; building it first.'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'build.ps1')
    if (-not (Test-Path -LiteralPath $SourceExe)) {
        throw 'build failed; run build.ps1 and look at the error'
    }
}

# A sandboxed or otherwise restricted shell hands out low-integrity processes,
# and the task would inherit that limitation.
$groups = & whoami /groups
if (-not ($groups | Select-String -Quiet -SimpleMatch 'S-1-16-8192')) {
    Write-Warning 'this shell is not running at medium integrity; run install.ps1 from a normal PowerShell window, or the task may not be able to click.'
}

New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
Copy-Item -LiteralPath $SourceExe -Destination $Exe -Force

# Clear any Low label carried over from the build folder.
& (Join-Path $env:WINDIR 'System32\icacls.exe') $Exe /setintegritylevel Medium 2>&1 | Out-Null

# Offer the same coordinate check the macOS installer does.
if (-not $NoProbe) {
    $interactive = $true
    try {
        $interactive = -not [Console]::IsInputRedirected
    }
    catch {
        $interactive = $false
    }

    if ($interactive) {
        $answer = Read-Host 'Move the pointer to the Start button of a connected session now? [Y/n]'
        if ($answer -ne 'n') {
            & $Exe --probe
            Write-Host ''
            Write-Host 'If that was not the remote Start button, measure it instead:'
            Write-Host '  1. hover the real Start button in the session'
            Write-Host "  2. run: $Exe --capture"
            Write-Host '  3. pass the printed --at value to this installer, or edit the task'
            Write-Host ''
        }
    }
}

$arguments = '--hide-console'
if ($IntervalMin) { $arguments += " --interval-min $IntervalMin" }
if ($IntervalMax) { $arguments += " --interval-max $IntervalMax" }
if ($Force) { $arguments += ' --force' }

$action = New-ScheduledTaskAction -Execute $Exe -Argument $arguments -WorkingDirectory $InstallDir
$trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -RestartCount 999 `
    -RestartInterval (New-TimeSpan -Minutes 1) `
    -MultipleInstances IgnoreNew
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
Start-ScheduledTask -TaskName $TaskName

$task = Get-ScheduledTask -TaskName $TaskName
$info = Get-ScheduledTaskInfo -TaskName $TaskName

Write-Host "installed task '$TaskName' ($($task.State))"
Write-Host "  program:  $Exe $arguments"
Write-Host "  trigger:  at logon for $env:USERDOMAIN\$env:USERNAME"
Write-Host "  last run: $($info.LastRunTime)"
Write-Host ''
Write-Host 'Remove it with: powershell -ExecutionPolicy Bypass -File .\uninstall.ps1'
