# Starts a finished Windows build and checks that it works as far as a machine without a user can tell:
# it keeps running, has a window, loads its libraries only from its own folder or from Windows, and
# listens for other devices. Used by .github/workflows/ci.yml and release.yml.
#
#   tool\smoke\windows-start.ps1 -Folder app\build\windows\x64\runner\Release
param([Parameter(Mandatory)][string]$Folder, [int]$Seconds = 60)
$ErrorActionPreference = "Stop"

$root = (Resolve-Path $Folder).Path.TrimEnd("\")

# Hardening flags of Way2Go's own files (DllCharacteristics in the PE header).
$flags = [ordered]@{ "ASLR" = 0x40; "64-bit ASLR" = 0x20; "DEP" = 0x100; "Control Flow Guard" = 0x4000 }
foreach ($file in "way2go.exe", "way2go_bridge.dll") {
  $bytes = [System.IO.File]::ReadAllBytes("$root\$file")
  $pe = [BitConverter]::ToInt32($bytes, 0x3c)
  $have = [BitConverter]::ToUInt16($bytes, $pe + 24 + 70)
  foreach ($flag in $flags.GetEnumerator()) {
    if (($have -band $flag.Value) -eq 0) { throw "$file was built without $($flag.Key)." }
  }
  Write-Host "${file}: $($flags.Keys -join ', ')"
}

# From another folder, because Windows may look for libraries in the current one.
$app = Start-Process "$root\way2go.exe" -WorkingDirectory $env:TEMP -PassThru
try {
  $deadline = (Get-Date).AddSeconds($Seconds)
  $bridge = $null; $window = $false; $listening = $null
  while ((Get-Date) -lt $deadline -and -not ($bridge -and $window -and $listening)) {
    Start-Sleep -Seconds 1
    $app.Refresh()
    if ($app.HasExited) { throw "way2go.exe ended with code $($app.ExitCode)." }
    $bridge = $app.Modules | Where-Object ModuleName -eq "way2go_bridge.dll"
    $window = $app.MainWindowHandle -ne 0
    $listening = Get-NetTCPConnection -State Listen -OwningProcess $app.Id -ErrorAction SilentlyContinue
  }
  if (-not $bridge) { throw "way2go_bridge.dll was not loaded." }
  if (-not $window) { throw "Way2Go did not open a window." }
  if (-not $listening) { throw "Way2Go does not listen for other devices." }

  # Way2Go must also survive the moments after its start.
  Start-Sleep -Seconds 5
  $app.Refresh()
  if ($app.HasExited) { throw "way2go.exe ended with code $($app.ExitCode)." }
  $strangers = $app.Modules.FileName | Where-Object {
    -not $_.StartsWith("$root\", "OrdinalIgnoreCase") -and
    -not $_.StartsWith("$env:WINDIR\", "OrdinalIgnoreCase")
  }
  if ($strangers) { throw "Libraries from other folders: $($strangers -join ', ')" }
  Write-Host "Started, listening on $(($listening.LocalPort | Sort-Object -Unique) -join ', '), $($app.Modules.Count) libraries loaded."
} finally {
  if (-not $app.HasExited) { Stop-Process -Id $app.Id -Force; $app.WaitForExit() }
}
