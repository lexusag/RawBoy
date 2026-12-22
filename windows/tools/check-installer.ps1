# Installs RawBoy Desktop as a user would, checks what Windows knows about it, opens it with a link, installs over it, removes
# it, and checks that nothing is left:
#
#   windows/tools/check-installer.ps1 "RawBoy Desktop_1.40.0_x64-setup.exe"
#
# Changes the machine it runs on (the current user only): for CI, or a virtual machine.
param([Parameter(Mandatory)][string]$Setup)
$ErrorActionPreference = 'Stop'

$folder = "$env:LOCALAPPDATA\RawBoy Desktop"
$exe = "$folder\rawboy-desktop.exe"
$classes = 'HKCU:\Software\Classes'

function Check([string]$What, [bool]$Ok) {
  if (-not $Ok) { throw "FAIL $What" }
  Write-Output "ok   $What"
}
function WaitUntil([string]$What, [scriptblock]$Test, [int]$Seconds = 60) {
  $from = Get-Date
  while (-not (& $Test)) {
    if (((Get-Date) - $from).TotalSeconds -gt $Seconds) { throw "FAIL $What`: not within $Seconds s" }
    Start-Sleep -Milliseconds 200
  }
  Write-Output "ok   $What"
}
function Value([string]$Key, [string]$Name = '') {
  if (Test-Path -LiteralPath $Key) { (Get-Item -LiteralPath $Key).GetValue($Name) }
}
function Install([string[]]$Options) {
  $setup = Start-Process -FilePath $Setup -ArgumentList $Options -Wait -PassThru
  Check "the installer ends well ($Options)" ($setup.ExitCode -eq 0)
}

$jpgBefore = Value "$classes\.jpg"
Install '/S'
Check 'the app is there' (Test-Path $exe)
Check 'and its native engine' ((Test-Path "$folder\rawboy_native.dll") -and (Test-Path "$folder\rawboy_jpeg.dll"))
Check 'and what its neural networks run on' ((Test-Path "$folder\onnxruntime.dll") -and (Test-Path "$folder\DirectML.dll"))
foreach ($file in Get-ChildItem $folder -Include *.exe, *.dll -Recurse) {
  # A new Windows doesn't have Visual C++'s libraries; the names of the DLLs a program needs are plain text in it.
  $text = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($file.FullName))
  $needed = [regex]::Matches($text, '(?i)\b(vcruntime|msvcp|concrt)140\w*\.dll').Value | Sort-Object -Unique
  Check "$($file.Name) finds the Visual C++ libraries it needs ($needed)" (-not ($needed | Where-Object { -not (Test-Path "$folder\$_") }))
}
Check 'raws can be opened with it' ($null -ne (Value "$classes\.cr3\OpenWithProgids" 'RawBoy.Photo'))
Check 'the command takes the photo' ((Value "$classes\RawBoy.Photo\shell\open\command") -eq "`"$exe`" `"%1`"")
Check 'it is listed in Default apps' ($null -ne (Value (Join-Path 'HKCU:\' (Value 'HKCU:\Software\RegisteredApplications' 'RawBoy Desktop')) 'ApplicationName'))
Check 'it did not make itself the default' ((Value "$classes\.jpg") -eq $jpgBefore)

$photos = New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "rawboy $(New-Guid)")
Start-Process "rawboy-desktop://auto?as=film&path=$([uri]::EscapeDataString($photos.FullName))"
WaitUntil 'a link opens it' { Get-Process rawboy-desktop -ErrorAction Ignore | Where-Object MainWindowHandle -ne 0 }
$app = Get-Process rawboy-desktop
$command = (Get-CimInstance Win32_Process -Filter "ProcessId = $($app.Id)").CommandLine
Check 'the link reaches it' ($command -like '*--link "rawboy-desktop://auto*')
$null = $app.Handle # keeps the exit code readable
Start-Sleep 10 # the page has to be there to be asked about closing
$null = $app.CloseMainWindow()
WaitUntil 'it closes' { $app.HasExited }
Check 'without an error' ($app.ExitCode -eq 0)
Remove-Item $photos

Install '/S', '/UPDATE'
Check 'it is there after an update' ((Test-Path $exe) -and $null -ne (Value "$classes\.dng\OpenWithProgids" 'RawBoy.Photo'))

Start-Process "$folder\uninstall.exe" '/S' -Wait
WaitUntil 'the uninstaller removes the app' { -not (Test-Path $folder) }
WaitUntil 'and what Windows knew about it' {
  -not (Test-Path "$classes\RawBoy.Photo") -and -not (Test-Path "$classes\rawboy-desktop") -and
  $null -eq (Value "$classes\.cr3\OpenWithProgids" 'RawBoy.Photo') -and $null -eq (Value 'HKCU:\Software\RegisteredApplications' 'RawBoy Desktop')
}
