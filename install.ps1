# Install rdp-keepalive as a Windows logon task.
#
# Windows' equivalent of the launchd agent that ./install.sh creates on macOS:
# the task starts at logon, restarts itself if it ever exits, and runs in your
# own interactive session so it can click in the client window.
#
#   powershell -ExecutionPolicy Bypass -File .\install.ps1
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 -At 34,30
#   $env:INTERVAL_MIN='4m'; $env:INTERVAL_MAX='9m'; .\install.ps1
#
# The binary is copied to %LOCALAPPDATA%\Programs\rdp-keepalive and the task
# points there, not into the checkout: a file built inside a sandboxed folder
# inherits that folder's Low integrity label, and Windows then starts it at low
# integrity, where it is not allowed to move the pointer over a normal client
# window.
#
# Before installing, the script offers to measure the Start button: hover it in
# the connected session, press Enter, and the offset of the pointer from the
# session's anchor corner is stored in the task.

param(
    [string]$At = $env:AT_OFFSET,
    [string]$AtWindowed = $env:AT_WINDOWED_OFFSET,
    [ValidateSet('bottom-left', 'top-left')]
    [string]$Anchor = 'bottom-left',
    [string]$IntervalMin = $env:INTERVAL_MIN,
    [string]$IntervalMax = $env:INTERVAL_MAX,
    [string]$CriticalMax = $env:CRITICAL_MAX,
    [switch]$NoProbe,
    [switch]$Force,
    [switch]$Startup
)

$ErrorActionPreference = 'Stop'

$TaskName = 'rdp-keepalive'
$SourceExe = Join-Path $PSScriptRoot 'bin\rdp-keepalive.exe'
$SourceLauncher = Join-Path $PSScriptRoot 'bin\rdp-keepalive-launcher.exe'
$InstallDir = Join-Path $env:LOCALAPPDATA 'Programs\rdp-keepalive'
$Exe = Join-Path $InstallDir 'rdp-keepalive.exe'
$LauncherExe = Join-Path $InstallDir 'rdp-keepalive-launcher.exe'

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

# A running service holds the binaries open, and a re-registered task can leave an
# orphan behind, so stop both before replacing anything.
if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
}
Get-Process -Name 'rdp-keepalive-launcher', 'rdp-keepalive' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 600

New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null

function Copy-WithRetry {
    param([string]$Source, [string]$Target)

    for ($attempt = 1; $attempt -le 6; $attempt++) {
        try {
            Copy-Item -LiteralPath $Source -Destination $Target -Force
            return
        }
        catch {
            if ($attempt -eq 6) { throw "could not replace $Target; stop rdp-keepalive and try again ($($_.Exception.Message))" }
            Start-Sleep -Milliseconds 500
        }
    }
}

Copy-WithRetry -Source $SourceExe -Target $Exe

if (Test-Path -LiteralPath $SourceLauncher) {
    Copy-WithRetry -Source $SourceLauncher -Target $LauncherExe
}

# Clear any Low label carried over from the build folder.
& (Join-Path $env:WINDIR 'System32\icacls.exe') $Exe /setintegritylevel Medium 2>&1 | Out-Null
if (Test-Path -LiteralPath $LauncherExe) {
    & (Join-Path $env:WINDIR 'System32\icacls.exe') $LauncherExe /setintegritylevel Medium 2>&1 | Out-Null
}

# Measure the click point instead of trusting the defaults.
if (-not $NoProbe) {
    $interactive = $true
    try {
        $interactive = -not [Console]::IsInputRedirected
    }
    catch {
        $interactive = $false
    }

    if ($interactive) {
        $session = (& $Exe --sessions) -join "`n"
        if ($session -notmatch 'permission\s+allowed') {
            Write-Warning 'no clickable session right now; connect one and re-run this script to measure the Start button.'
            Write-Host $session
        }
        else {
            Write-Host 'Connect to the session, then hover the mouse over its Start button.'
            Write-Host 'Press Enter to measure the offset from the bottom-left corner of the session.'
            [void](Read-Host 'Ready')

            $measured = (& $Exe --capture --at-only --anchor $Anchor).Trim()
            if ($measured -notmatch '^-?\d+,-?\d+$') {
                Write-Warning "could not read the pointer offset ('$measured'); keeping $At"
            }
            else {
                Write-Host "measured offset: $measured (anchor $Anchor)"
                $answer = Read-Host "Use $measured for the Start button? [Y/n]"
                if ($answer -ne 'n') {
                    $At = $measured
                    if (-not $AtWindowed) { $AtWindowed = $measured }

                    $test = Read-Host 'Send one click pair now to confirm? [y/N]'
                    if ($test -eq 'y') {
                        & $Exe --once --idle 0 --anchor $Anchor --at $At --at-windowed $AtWindowed
                        Write-Host "exit code: $LASTEXITCODE (0 means the pair was sent)"
                    }
                }
            }
        }
    }
}

$arguments = '--hide-console'
if ($Anchor -ne 'bottom-left') { $arguments += " --anchor $Anchor" }
if ($At) { $arguments += " --at $At" }
if ($AtWindowed) { $arguments += " --at-windowed $AtWindowed" }
if ($IntervalMin) { $arguments += " --interval-min $IntervalMin" }
if ($IntervalMax) { $arguments += " --interval-max $IntervalMax" }
if ($CriticalMax) { $arguments += " --critical-max $CriticalMax" }
if ($Force) { $arguments += ' --force' }

# The same settings, written where the program reads them by default, so
# running it by hand needs no flags at all.
$configDir = Join-Path $env:LOCALAPPDATA 'rdp-keepalive'
$configPath = Join-Path $configDir 'config'
New-Item -ItemType Directory -Path $configDir -Force | Out-Null

$config = @('# rdp-keepalive settings, written by install.ps1')
$config += 'anchor=' + $Anchor
if ($At) { $config += 'at=' + $At }
if ($AtWindowed) { $config += 'at-windowed=' + $AtWindowed }
if ($IntervalMin) { $config += 'interval-min=' + $IntervalMin }
if ($IntervalMax) { $config += 'interval-max=' + $IntervalMax }
if ($CriticalMax) { $config += 'critical-max=' + $CriticalMax }
Set-Content -LiteralPath $configPath -Value $config -Encoding ASCII

# Windows creates a console window for a console program before its own code
# runs, so --hide-console can only hide it after the flash. The task therefore
# starts the GUI-subsystem launcher, which starts the program with no window.
$taskProgram = $LauncherExe
$taskArguments = '"' + $Exe + '" ' + $arguments

if (-not (Test-Path -LiteralPath $LauncherExe)) {
    Write-Warning "the launcher was not built; the task will start the program directly and may flash a console window."
    $taskProgram = $Exe
    $taskArguments = $arguments
}

$action = New-ScheduledTaskAction -Execute $taskProgram -Argument $taskArguments -WorkingDirectory $InstallDir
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

$registered = $false
if (-not $Startup) {
    try {
        Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
        Start-ScheduledTask -TaskName $TaskName
        $registered = $true

        $task = Get-ScheduledTask -TaskName $TaskName
        $info = Get-ScheduledTaskInfo -TaskName $TaskName
        Write-Host "installed task '$TaskName' ($($task.State))"
        Write-Host "  trigger:  at logon for $env:USERDOMAIN\$env:USERNAME"
        Write-Host "  last run: $($info.LastRunTime)"
    }
    catch {
        Write-Warning "could not register the scheduled task: $($_.Exception.Message)"
        Write-Warning 'falling back to a Startup-folder shortcut, which needs no Task Scheduler access.'
    }
}

if (-not $registered) {
    $startupDir = [Environment]::GetFolderPath('Startup')
    $shortcutPath = Join-Path $startupDir 'rdp-keepalive.lnk'

    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($shortcutPath)
    $shortcut.TargetPath = $taskProgram
    $shortcut.Arguments = $taskArguments
    $shortcut.WorkingDirectory = $InstallDir
    $shortcut.WindowStyle = 7
    $shortcut.Description = 'Keeps the RDP session alive'
    $shortcut.Save()

    Start-Process -FilePath $taskProgram -ArgumentList $taskArguments -WorkingDirectory $InstallDir -WindowStyle Hidden

    Write-Host "installed Startup shortcut: $shortcutPath"
    Write-Host '  it starts at your next logon; the process was started now.'
}

Write-Host ''
Write-Host "  program:  $taskProgram $taskArguments"
Write-Host "  settings: $configPath"
Write-Host ''
Write-Host 'Run it by hand now without repeating the settings, for example:'
Write-Host "  & '$Exe' --probe"
Write-Host ''
Write-Host 'Remove it with: powershell -ExecutionPolicy Bypass -File .\uninstall.ps1'
