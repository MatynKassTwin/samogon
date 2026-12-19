param([string]$OutDir=(Join-Path $PSScriptRoot 'build'), [string]$PackageRoot='', [switch]$Tests)
$ErrorActionPreference='Stop'
$fx=Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319'
$wpf=Join-Path $fx 'WPF'
$OutDir=[IO.Path]::GetFullPath($OutDir)
[void][IO.Directory]::CreateDirectory($OutDir)
$flags=@('/nologo','/platform:x64','/codepage:65001','/optimize+','/reference:System.dll','/reference:System.Core.dll','/reference:System.Xml.dll')
if($Tests){
    & "$fx\csc.exe" @flags /target:exe /main:Samogon.SessionTests "/out:$OutDir\SessionTests.exe" "$PSScriptRoot\Tuning.cs" "$PSScriptRoot\Session.cs" "$PSScriptRoot\LiveProgress.cs" "$PSScriptRoot\SessionHistory.cs" "$PSScriptRoot\SessionTests.cs" "$PSScriptRoot\LiveProgressSceneTests.cs"
    if($LASTEXITCODE){throw 'SessionTests build failed'}
    & "$OutDir\SessionTests.exe" "$OutDir\testdata" "$PSScriptRoot\..\..\distro\AURA\bin\samogon-metrics.ps1"
    if($LASTEXITCODE){throw 'SessionTests failed'}
}
$icon=Join-Path $OutDir 'Samogon.ico'
& "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -STA -File "$PSScriptRoot\Icon.ps1" -OutDir $OutDir
if($LASTEXITCODE){throw 'Icon build failed'}
$flags+=@('/target:winexe','/main:Samogon.App','/reference:System.Xaml.dll','/reference:System.Management.dll',
    "/reference:$wpf\WindowsBase.dll","/reference:$wpf\PresentationFramework.dll","/reference:$wpf\PresentationCore.dll",
    "/win32icon:$icon","/win32manifest:$PSScriptRoot\app.manifest","/out:$OutDir\Samogon.exe")
foreach($name in 'Shell','Theme','Horizon','Help','Still'){$flags+="/resource:$PSScriptRoot\$name.xaml,$name.xaml"}
if($PackageRoot){
    [IO.File]::WriteAllText("$OutDir\local-path.txt",[IO.Path]::GetFullPath($PackageRoot))
    $flags+="/resource:$OutDir\local-path.txt,Package"
}
& "$fx\csc.exe" @flags "$PSScriptRoot\Tuning.cs" "$PSScriptRoot\Session.cs" "$PSScriptRoot\LiveProgress.cs" "$PSScriptRoot\SessionHistory.cs" "$PSScriptRoot\Harbor.cs" "$PSScriptRoot\Statistics.cs" "$PSScriptRoot\App.cs"
if($LASTEXITCODE){throw 'Samogon build failed'}
Write-Output "$OutDir\Samogon.exe"
