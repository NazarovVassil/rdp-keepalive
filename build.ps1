# Build rdp-keepalive for Windows.
#
# Uses the C# compiler that ships with Windows itself
# (C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe), so nothing has to be
# installed. The result targets .NET Framework 4.8, which Windows 11 has in the
# box, and lands in bin\rdp-keepalive.exe next to the macOS build.

$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc)) {
    $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe'
}
if (-not (Test-Path -LiteralPath $csc)) {
    throw "csc.exe not found; the .NET Framework 4.x runtime is required"
}

New-Item -ItemType Directory -Path (Join-Path $PSScriptRoot 'bin') -Force | Out-Null

& $csc /nologo /target:exe /optimize+ /platform:anycpu `
    /out:bin\rdp-keepalive.exe `
    rdp-keepalive.cs

if ($LASTEXITCODE -ne 0) {
    throw "build failed ($LASTEXITCODE)"
}

# A console program cannot avoid the console window Windows creates before its
# own code runs, so the logon task starts this launcher instead: it is a GUI
# program (no console of its own) that starts the real program with no window.
& $csc /nologo /target:winexe /optimize+ /platform:anycpu `
    /out:bin\rdp-keepalive-launcher.exe `
    launcher.cs

if ($LASTEXITCODE -ne 0) {
    throw "build failed ($LASTEXITCODE)"
}

$exe = Join-Path $PSScriptRoot 'bin\rdp-keepalive.exe'
$launcherExe = Join-Path $PSScriptRoot 'bin\rdp-keepalive-launcher.exe'

# A folder that carries a Low mandatory label (a sandboxed workspace, for one)
# stamps that label on everything built inside it, and Windows then starts the
# binary at low integrity, where it may not move the pointer over a normal
# client window. Clear it when this shell is allowed to.
$previousPreference = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
& (Join-Path $env:WINDIR 'System32\icacls.exe') $exe /setintegritylevel Medium 2>&1 | Out-Null
$labelExit = $LASTEXITCODE
& (Join-Path $env:WINDIR 'System32\icacls.exe') $launcherExe /setintegritylevel Medium 2>&1 | Out-Null
$ErrorActionPreference = $previousPreference

if ($labelExit -ne 0) {
    Write-Warning "the integrity label of $exe could not be raised from this shell."
    Write-Warning "If --sessions reports 'this process is low', run install.ps1 from a normal"
    Write-Warning "PowerShell window (it copies the binary out of the checkout), or run:"
    Write-Warning "  icacls `"$exe`" /setintegritylevel Medium"
}

Write-Host "built $exe"
Write-Host "built $launcherExe"
