<#
  FrogTV: set up the Android side of a FrogTV box (its Google TV or Android system) from a Windows PC.

  It puts the small "Back to FrogTV" helper on that side, which also opens the app FrogTV asked for when the box
  starts there, and, with -SteamLink, Valve's Steam Link app. Run it once, from a PC on the same network as the
  box, while the box shows Android or Google TV:

    powershell -ExecutionPolicy Bypass -File Install-GoogleTVHelper.ps1 -Box 192.168.0.50 -SteamLink

  Before you run it, on the box (Android or Google TV side):
    1. Settings > About (Google TV: Settings > System > About): press OK on "Build number" (Google TV: "Android TV
       OS build") 7 times. This turns on Developer options.
    2. Developer options: turn on "USB debugging" (on a box with "Network debugging" or "ADB over network",
       that one too).
    3. Find the box's address: Settings > Network, the line "IP address".

  What the script does: gets Google's adb tool if the PC has none, installs the helper (and Steam Link), switches
  on the helper's remote-button service, then has the box ask once whether the helper may restart it: pick
  "Always allow" on the TV. At the end it restarts the box, which starts FrogTV.

  -Box           the box's address, or the name "adb devices" lists it under
  -SteamLink     also fetch Steam Link from Valve (media.steampowered.com) and install it
  -SteamLinkApk  install this Steam Link file instead of fetching one
  -Stick         FrogTV runs from a USB stick or memory card in this box and uses the stick's "frogtv" folder
                 (Homatics boxes): also lets the helper read and write that stick
  -NoRestart     leave the box on its Android side at the end
  -Adb           where adb.exe is, when the script should not look for it

  Never let Android or Google TV "format" FrogTV's stick or memory card: that wipes FrogTV.
#>
param(
  [string]$Box = "",
  [string]$Apk = "",
  [switch]$SteamLink,
  [string]$SteamLinkApk = "",
  [switch]$Stick,
  [switch]$NoRestart,
  [string]$Adb = "",
  [int]$Port = 5555
)
$ErrorActionPreference = "Stop"
$pkg = "tv.frogtv.bridge"
$steamPkg = "com.valvesoftware.steamlink"
$steamUrl = "https://media.steampowered.com/steamlink/android/latest/steamlink-android.apk"
$here = $PSScriptRoot
if (-not $here) { $here = (Get-Location).Path }

function Say($t) { Write-Host "  $t" -ForegroundColor Green }
function Note($t) { Write-Host "  $t" -ForegroundColor Yellow }
function Stop-With($t) { Write-Host "  STOPPED: $t" -ForegroundColor Red; exit 1 }

if (-not $Box) { $Box = (Read-Host "  The box's address (on the TV: Settings > Network, the line 'IP address')").Trim() }
if (-not $Box) { Stop-With "no address was given." }
if ($Box -notmatch "^[A-Za-z0-9._:-]+$") { Stop-With "'$Box' does not look like an address. It looks like 192.168.0.50." }

if (-not $Apk) {
  $found = @(Get-ChildItem -Path $here -Filter "FrogTV-GoogleTV-helper-*.apk" -ErrorAction SilentlyContinue | Sort-Object Name)
  if ($found.Count -gt 0) { $Apk = $found[$found.Count - 1].FullName }
}
if (-not $Apk -or -not (Test-Path $Apk)) { Stop-With "the helper file (FrogTV-GoogleTV-helper-....apk) is not next to this script." }
if ($SteamLinkApk -and -not (Test-Path $SteamLinkApk)) { Stop-With "can't find $SteamLinkApk" }

# 1. adb: Google's tool for talking to an Android box
if (-not $Adb) {
  $cmd = Get-Command adb -ErrorAction SilentlyContinue
  if ($cmd) { $Adb = $cmd.Source }
}
if (-not $Adb) {
  foreach ($candidate in @("$env:LOCALAPPDATA\FrogTV\platform-tools\adb.exe", "$HOME\Tools\platform-tools\adb.exe",
      "$HOME\platform-tools\adb.exe", "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe")) {
    if (Test-Path $candidate) { $Adb = $candidate; break }
  }
}
if (-not $Adb) {
  $tools = Join-Path $env:LOCALAPPDATA "FrogTV"
  $zip = Join-Path ([IO.Path]::GetTempPath()) "frogtv-platform-tools.zip"
  Say "Getting Google's adb tool (about 8 MB)..."
  $oldProgress = $ProgressPreference
  $ProgressPreference = "SilentlyContinue"   # Windows PowerShell's progress bar makes downloads crawl
  try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri "https://dl.google.com/android/repository/platform-tools-latest-windows.zip" -OutFile $zip -UseBasicParsing
    New-Item -ItemType Directory -Force -Path $tools | Out-Null
    Expand-Archive -Path $zip -DestinationPath $tools -Force
    $Adb = Join-Path $tools "platform-tools\adb.exe"
  } catch {
    Stop-With "adb could not be fetched ($($_.Exception.Message)). Is this PC online?"
  } finally {
    $ProgressPreference = $oldProgress
    if (Test-Path $zip) { Remove-Item -Force $zip }
  }
}
if (-not (Test-Path $Adb)) { Stop-With "adb was not found at $Adb" }

function Invoke-Adb([string[]]$Arguments, [switch]$AllowFail) {
  # adb writes ordinary messages ("daemon started successfully") to its error stream. Windows PowerShell 5 turns
  # each such line into an error, which ends a script that runs with "Stop": so "Continue" for this call, and only
  # the words of those lines are kept.
  $ErrorActionPreference = "Continue"
  $out = & $Adb @Arguments 2>&1
  $code = $LASTEXITCODE
  $text = (@($out | ForEach-Object { "$_" }) -join "`n").Trim()
  if ($code -ne 0 -and -not $AllowFail) { throw "adb $($Arguments -join ' ') failed: $text" }
  return $text
}

function Start-AdbServer {
  # adb keeps a small server running and starts it at its first use. On Windows it is started here, on its own and
  # without collecting what it prints: a call whose output PowerShell collects must never be left waiting on it.
  if ($env:OS -ne "Windows_NT") { return }
  try {
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName = (Resolve-Path $Adb).Path
    $start.Arguments = "start-server"
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $process = [System.Diagnostics.Process]::Start($start)
    if ($process) { [void]$process.WaitForExit(30000) }
  } catch { }
}

function Get-Listed {
  return @((Invoke-Adb @("devices") -AllowFail) -split "`r?`n" | ForEach-Object { ($_.Trim() -split "\s+")[0] })
}

# 2. connect. -Box is an address (port 5555 unless given) or a name adb lists already (a USB cable, an emulator)
Start-AdbServer
$device = ""
$byAddress = $false
function Connect-Box([string]$Name) {
  # Returns what adb calls the box once it has let this PC in, or "" after a minute of trying.
  $serial = $Name
  $script:byAddress = $false
  if ((Get-Listed) -notcontains $Name) {
    $script:byAddress = $true
    if ($Name -notmatch ":") { $serial = "${Name}:$Port" }
    Say "Connecting to $serial. If the TV asks 'Allow USB debugging?', tick 'Always allow' and pick OK."
    $answer = Invoke-Adb @("connect", $serial) -AllowFail
    if ($answer -notmatch "connected to|failed to authenticate") { Note "adb says: $answer" }
  }
  for ($i = 0; $i -lt 30; $i++) {
    if ((Invoke-Adb @("-s", $serial, "get-state") -AllowFail) -eq "device") { return $serial }
    if ($script:byAddress -and ($i % 5) -eq 4) { [void](Invoke-Adb @("connect", $serial) -AllowFail) }
    Start-Sleep 2
  }
  if ($script:byAddress) { [void](Invoke-Adb @("disconnect", $serial) -AllowFail) }
  return ""
}
for ($try = 0; $try -lt 3 -and -not $device; $try++) {
  $device = Connect-Box $Box
  if ($device) { break }
  Note ("The box at $Box did not let this PC in. Three things to check: the box shows Android or Google TV (not " +
    "FrogTV), USB debugging is on, and the address is the one the TV shows under Settings > Network.")
  $typed = (Read-Host "  Type the box's address to try again, or just press Enter to stop").Trim()
  if (-not $typed) { break }
  if ($typed -notmatch "^[A-Za-z0-9._:-]+$") { Note "'$typed' does not look like an address."; continue }
  $Box = $typed
}
if (-not $device) { Stop-With "no connection to the box. Nothing on it was changed." }
function Invoke-Box([string[]]$Command, [switch]$AllowFail) {
  return Invoke-Adb (@("-s", $device, "shell") + $Command) -AllowFail:$AllowFail
}
$sdk = 0
[void][int]::TryParse((Invoke-Box @("getprop", "ro.build.version.sdk") -AllowFail), [ref]$sdk)

# 3. the helper
Say "Installing the FrogTV helper..."
$answer = Invoke-Adb @("-s", $device, "install", "-r", $Apk) -AllowFail
if ($answer -notmatch "Success") { Stop-With "the helper was not installed. adb says: $answer" }

# 4. Steam Link, before the helper lists this side's apps for FrogTV
function Test-SteamLink { return ((Invoke-Box @("pm", "path", $steamPkg) -AllowFail) -match "^package:") }
if ($SteamLink -or $SteamLinkApk) {
  $file = $SteamLinkApk
  if (-not $file) {
    $folder = Join-Path ([IO.Path]::GetTempPath()) "frogtv-android-side"
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    $file = Join-Path $folder "steamlink-android.apk"
    Say "Getting Steam Link from Valve (about 120 MB, this can take a few minutes)..."
    $oldProgress = $ProgressPreference
    $ProgressPreference = "SilentlyContinue"
    try {
      [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
      Invoke-WebRequest -Uri $steamUrl -OutFile $file -UseBasicParsing
      $head = New-Object byte[] 2
      $stream = [IO.File]::OpenRead($file)
      try { [void]$stream.Read($head, 0, 2) } finally { $stream.Close() }
      if ($head[0] -ne 0x50 -or $head[1] -ne 0x4B -or (Get-Item $file).Length -lt 1MB) { throw "what came back is not an app file" }
    } catch {
      if (Test-Path $file) { Remove-Item -Force $file }
      $file = ""
      Note "Steam Link could not be fetched from Valve ($($_.Exception.Message))."
    } finally {
      $ProgressPreference = $oldProgress
    }
  }
  if ($file) {
    Say "Installing Steam Link..."
    $answer = Invoke-Adb @("-s", $device, "install", "-r", $file) -AllowFail
    if ($answer -notmatch "Success") { Note "Steam Link was not installed. adb says: $answer" }
    if (-not $SteamLinkApk) { Remove-Item -Force $file -ErrorAction SilentlyContinue }
  }
  if (Test-SteamLink) { Say "Steam Link is on the box." }
  else { Stop-With "Steam Link is not on the box, so FrogTV would not show its tile. Run this again when the PC is online." }
}

# 5. rights: only what this box needs
Say "Giving the helper the rights it needs..."
$stickFolder = Invoke-Box @("ls -d /storage/*/frogtv 2>/dev/null") -AllowFail
if ($Stick -or $stickFolder -match "/frogtv") {
  # FrogTV's older hand-over keeps its notes in the stick's "frogtv" folder, which the helper may only read with
  # the storage rights. The newer one uses the helper's own folder and needs none.
  [void](Invoke-Box @("pm", "grant", $pkg, "android.permission.READ_EXTERNAL_STORAGE") -AllowFail)
  [void](Invoke-Box @("pm", "grant", $pkg, "android.permission.WRITE_EXTERNAL_STORAGE") -AllowFail)
  if ($sdk -ge 30) { [void](Invoke-Box @("appops", "set", $pkg, "MANAGE_EXTERNAL_STORAGE", "allow") -AllowFail) }
}
if ($sdk -ge 29) {
  # Android 10 and later: without this the helper may not open an app when the box starts
  [void](Invoke-Box @("appops", "set", $pkg, "SYSTEM_ALERT_WINDOW", "allow") -AllowFail)
}
# the remote-button service: the button for "Back to FrogTV", and the power menu when the box will not restart otherwise
$svc = "$pkg/$pkg.KeyService"
$on = (Invoke-Box @("settings", "get", "secure", "enabled_accessibility_services") -AllowFail).Trim()
if ($on -eq "null" -or $on -eq "") { $on = $svc }
elseif ($on -notlike "*$svc*") { $on = "${on}:$svc" }
[void](Invoke-Box @("settings", "put", "secure", "enabled_accessibility_services", "'$on'") -AllowFail)
[void](Invoke-Box @("settings", "put", "secure", "accessibility_enabled", "1") -AllowFail)

# 6. let the helper restart the box: the TV asks once more, now for the helper. This step also writes the list of
#    this side's apps that FrogTV reads.
Say "Now look at the TV. It asks 'Allow USB debugging?' for the helper: tick 'Always allow' and pick OK."
[void](Invoke-Box @("am", "start", "-n", "$pkg/.BackActivity", "--ez", "check", "true") -AllowFail)
[void](Read-Host "  Press Enter here once the TV says 'All set'")
[void](Invoke-Box @("input", "keyevent", "KEYCODE_BACK") -AllowFail)

$list = Invoke-Box @("cat /storage/*/Android/data/$pkg/files/apps.txt 2>/dev/null") -AllowFail
if (($SteamLink -or $SteamLinkApk) -and $list -and $list -notmatch [regex]::Escape($steamPkg)) {
  Note "The helper's list for FrogTV does not name Steam Link yet. It is written again each time the box restarts."
}

# 7. a remote button for "Back to FrogTV"
Say "On the TV: press and hold the remote button you want for 'Back to FrogTV', or press Back to skip."
[void](Invoke-Box @("am", "start", "-n", "$pkg/.ButtonActivity") -AllowFail)
[void](Read-Host "  Press Enter here when that is done")

# 8. back to FrogTV
if ($NoRestart) {
  Say "Done. The box stays on its Android side: open 'Back to FrogTV' there to return."
} else {
  Say "Restarting the box. FrogTV starts in about a minute."
  [void](Invoke-Adb @("-s", $device, "reboot") -AllowFail)
  if ($SteamLink -or $SteamLinkApk) { Say "Done. Steam Link is on FrogTV's home screen, in More apps." }
  else { Say "Done." }
}
if ($byAddress) { [void](Invoke-Adb @("disconnect", $device) -AllowFail) }
