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

Write-Host "built $PSScriptRoot\bin\rdp-keepalive.exe"
