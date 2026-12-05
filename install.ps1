# Install rdp-keepalive as a Windows logon task.
#
# Windows' equivalent of the launchd agent that ./install.sh creates on macOS:
# the task starts at logon, restarts itself if it ever exits, and runs in your
# own interactive session so it can click in the client window.
#
#   powershell -ExecutionPolicy Bypass -File .\install.ps1
#   INTERVAL_MIN=4m INTERVAL_MAX=9m .\install.ps1     (env vars are honoured too)

param(
    [string]$IntervalMin = $env:INTERVAL_MIN,
    [string]$IntervalMax = $env:INTERVAL_MAX,
    [switch]$NoProbe,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot

$TaskName = 'rdp-keepalive'
$Exe = Join-Path $PSScriptRoot 'bin\rdp-keepalive.exe'

if (-not (Test-Path -LiteralPath $Exe)) {
    Write-Host 'bin\rdp-keepalive.exe is missing; building it first.'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'build.ps1')
    if (-not (Test-Path -LiteralPath $Exe)) {
        throw 'build failed; run build.ps1 and look at the error'
    }
}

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
            Write-Host '  3. run the installed task again with the printed --at value'
            Write-Host ''
        }
    }
}

$arguments = '--hide-console'
if ($IntervalMin) { $arguments += " --interval-min $IntervalMin" }
if ($IntervalMax) { $arguments += " --interval-max $IntervalMax" }
if ($Force) { $arguments += ' --force' }

$action = New-ScheduledTaskAction -Execute $Exe -Argument $arguments -WorkingDirectory $PSScriptRoot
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
Write-Host "Remove it with: powershell -ExecutionPolicy Bypass -File .\uninstall.ps1"
