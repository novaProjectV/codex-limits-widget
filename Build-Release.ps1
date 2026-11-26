$ErrorActionPreference = 'Stop'

if ($PSVersionTable.PSEdition -ne 'Desktop') {
    throw 'Run this build in Windows PowerShell 5.1 (powershell.exe).'
}

$framework = [Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()
$compiler = Join-Path $framework 'csc.exe'
$automation = [System.Management.Automation.PowerShell].Assembly.Location
$forms = Join-Path $framework 'System.Windows.Forms.dll'
$script = Join-Path $PSScriptRoot 'CodexLimitsWidget.ps1'
$launcher = Join-Path $PSScriptRoot 'WidgetLauncher.cs'
$dist = Join-Path $PSScriptRoot 'dist'
$null = New-Item -ItemType Directory -Path $dist -Force
$exe = Join-Path $dist 'CodexLimitsWidget.exe'

& $compiler /nologo /target:winexe /platform:anycpu /optimize+ "/out:$exe" "/reference:$automation" "/reference:$forms" "/resource:$script,CodexLimitsWidget.ps1" $launcher
if ($LASTEXITCODE -ne 0) {
    throw "Widget build failed (exit $LASTEXITCODE)."
}

Get-FileHash -Algorithm SHA256 -LiteralPath $exe
