<#
.SYNOPSIS
  Turns an Android TV or Google TV box into FrogTV without rooting it: the FrogTV launcher becomes the home screen,
  and Kodi gets FrogTV's look and apps (Frogflix, Live TV, News, Requests, Jellyfin, Emby). Netflix, Disney+ and the
  other certified apps keep 4K, HDR and Dolby Vision, because Android itself is not changed: only which app is the
  home screen.
  Made for the Homatics Box R 4K Plus, NVIDIA SHIELD TV, Walmart onn. 4K Pro and Xiaomi TV Box S (3rd Gen); other
  Android TV and Google TV boxes work the same way.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\Install-FrogTVLauncher.ps1 -Box 192.168.0.150
  powershell -ExecutionPolicy Bypass -File .\Install-FrogTVLauncher.ps1 -Box 192.168.0.150 -Channel dev
  powershell -ExecutionPolicy Bypass -File .\Install-FrogTVLauncher.ps1 -Box 192.168.0.150 -AdBlock
  powershell -ExecutionPolicy Bypass -File .\Install-FrogTVLauncher.ps1 -Box 192.168.0.150 -Action status
  powershell -ExecutionPolicy Bypass -File .\Install-FrogTVLauncher.ps1 -Box 192.168.0.150 -Action updates
  powershell -ExecutionPolicy Bypass -File .\Install-FrogTVLauncher.ps1 -Box 192.168.0.150 -Action undo
  powershell -ExecutionPolicy Bypass -File .\Install-FrogTVLauncher.ps1 -Box 192.168.0.150 -Action test

.NOTES
  Once on the box, before the first run (README.md next to this script has the steps for each box):
    Android TV (Homatics, SHIELD): Settings > Device Preferences > About, press OK on "Build" seven times; then
      Settings > Device Preferences > Developer options: "USB debugging" on (SHIELD: "Network debugging" on).
    Google TV (onn. 4K Pro, Xiaomi TV Box S): Settings > System > About, press OK on "Android TV OS build" seven
      times; then Settings > System > Developer options: "USB debugging" on and "Wireless debugging" on.
  Android 11 and newer may only take "Wireless debugging": then this script asks for the pairing code that the box
  shows under Wireless debugging > "Pair device with pairing code". When it first connects, the TV may ask "Allow
  USB debugging?": tick "Always allow from this computer" and press OK.

  What "install" does (undo puts the home screen back; Kodi stays, as an ordinary app):
    1. installs the FrogTV launcher app (FrogTV-Launcher-*.apk next to this script, or -Apk);
    2. makes it the home app, and switches off the stock home screen (Android TV Home or Google TV Home, the part
       that shows the ads) and the set-up helper that would otherwise take over the Home button;
    3. switches off Android TV's recommendations service (it feeds the sponsored rows; nothing else needs it);
    4. installs Kodi 21 (from kodi.tv, the build that fits the box, checked against kodi.tv's checksum) unless it is
       there, gives it file access, says no to its microphone question, and has Kodi unpack the FrogTV Kodi kit
       (FrogTV-Kodi-Kit-*-<instruction set>.zip next to this script): the FrogTV look, Frogflix, Live TV, News,
       Requests, Jellyfin, Emby, YouTube, Twitch and Kick (used when their Android apps are missing), the video and
       Live TV player parts, and FrogTV Updates, which keeps them current from the update
       channel (-Channel; the kit's own channel unless given). -NoKodi skips this step.
       -StartFresh clears Kodi first (settings and sign-ins made in it), for a box set up with an older package;
    5. with -AdBlock: installs personalDNSfilter (open source, no root), the same on-box ad and tracker filter the
       Ugoos uses on its Android side (see Install-AndroidBlocker.ps1);
    6. watches the box update itself: it compares FrogTV's apps on the box with the update channel's list and waits
       until the box has installed the newer ones, untouched. "-Action updates" does only this, at any later time.
  What was switched off is written on the box (/data/local/tmp/frogtv-launcher-off.txt), so undo works from any PC.

  "-Action test" checks a box that is set up, in 10 to 15 minutes. It installs nothing and changes no setting: it
  presses every tile of the home screen the way a remote does, times what opens, takes a picture of each page and
  goes back (the tile of an app that Android put away to save space is named, not pressed: a press makes Google
  Play download the app again); it opens
  FrogTV's other apps, plays a silent five-second video, and reads the box's numbers (start times, memory, Wi-Fi,
  free storage), FrogTV's versions against the update channel, and the logs for errors and crashes. The report is a
  folder next to this script (report.txt, report.json, pictures, logs) and the same as one zip.
#>
param(
    [Parameter(Mandatory = $true)][string]$Box,
    [ValidateSet("install", "status", "updates", "undo", "test")][string]$Action = "install",
    [int]$Port = 5555,
    [string]$PairAddress = "",
    [string]$PairCode = "",
    [string]$Adb = "",
    [string]$Apk = "",
    [ValidateSet("", "homatics", "shield", "onn-4k-pro", "xiaomi-box-s3", "other")][string]$Profile = "",
    [switch]$NoKodi,
    [string]$KodiApk = "",
    [string]$KodiVersion = "21.3",
    [string]$Kit = "",
    [switch]$ReplaceKodiSettings,
    [switch]$StartFresh,
    [ValidateSet("", "stable", "beta", "dev")][string]$Channel = "",
    [switch]$AdBlock,
    [switch]$KeepStockHome,
    [string]$FilterApkUrl = "https://f-droid.org/repo/dnsfilter.android_1506105.apk"
)
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$launcher = "tv.frogtv.launcher"
$homeActivity = "tv.frogtv.launcher/.HomeActivity"
$record = "/data/local/tmp/frogtv-launcher-off.txt"
# Stock home screens and the set-up helper that also answers the Home button. Only these are ever switched off.
$stockHomes = @(
    "com.google.android.tvlauncher",          # Android TV Home (Homatics, SHIELD, most Android TV boxes)
    "com.google.android.apps.tv.launcherx",   # Google TV Home (onn. 4K Pro, Xiaomi TV Box S, Chromecast, ...)
    "com.google.android.leanbacklauncher",    # the older Android TV home
    "com.google.android.tungsten.setupwraith" # Android TV set-up: takes the Home button when no home app is left
)
$extras = @(
    "com.google.android.tvrecommendations"    # recommendations service behind the stock home's sponsored rows
)
$kodi = "org.xbmc.kodi"
$kodiHome = "/sdcard/Android/data/$kodi/files/.kodi"   # Kodi for Android's own folder (userdata, add-ons)
$kitMarks = "special://profile/addon_data/frogtv.kit/"   # the kit's markers, which Kodi's JSON-RPC may list
$dropFolder = "/sdcard/Download"   # shared storage: the PC's shell may write here, and Kodi (all files allowed) read

# FrogTV Updates' channels: what they are called, and their folders on the update channel
$channelFolders = @{ stable = "prod"; beta = "test"; dev = "dev" }
$channelNames = @{ prod = "stable"; test = "beta"; dev = "dev" }
# (another address for tests: the FROGTV_UPDATES variable)
$updateSources = @("https://updates.frogtv.app", "https://raw.githubusercontent.com/frogman377/frogtv-updates/main")
if ($env:FROGTV_UPDATES) { $updateSources = @($env:FROGTV_UPDATES) }

# The boxes FrogTV is set up on. Match: read against the box's maker, brand, model and device names.
$profiles = @(
    @{ Id = "homatics"; Name = "Homatics Box R 4K Plus"; Match = "homatics|box ?r ?4k"; Kind = "Android TV" },
    @{ Id = "shield"; Name = "NVIDIA SHIELD TV"; Match = "nvidia|shield"; Kind = "Android TV" },
    @{ Id = "onn-4k-pro"; Name = "Walmart onn. 4K Pro"; Match = "(^|\s)onn\b|walmart"; Kind = "Google TV" },
    @{ Id = "xiaomi-box-s3"; Name = "Xiaomi TV Box S (3rd Gen)"; Match = "xiaomi|mibox"; Kind = "Google TV" }
)

# ---------------------------------------------------------------- adb

$adbGiven = [bool]$Adb
if (-not $Adb) {
    $found = Get-Command adb.exe -ErrorAction SilentlyContinue
    if (-not $found) { $found = Get-Command adb -ErrorAction SilentlyContinue }
    if ($found) { $Adb = $found.Source }
}
if (-not $Adb) {
    foreach ($candidate in @("$HOME\Tools\platform-tools\adb.exe", "$HOME\platform-tools\adb.exe",
            "$env:LOCALAPPDATA\FrogTV\platform-tools\adb.exe", "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe")) {
        if (Test-Path $candidate) { $Adb = $candidate; break }
    }
}
if (-not $Adb -and -not $adbGiven) {
    # Not on this PC yet: take Google's own platform-tools (the download its developer site offers) once
    $tools = Join-Path $HOME "Tools"
    $toolsZip = Join-Path ([IO.Path]::GetTempPath()) "frogtv-platform-tools.zip"
    Write-Host "adb (Google's Android platform-tools) is not on this PC yet: downloading it from Google (about 8 MB) ..."
    $oldProgress = $ProgressPreference
    $ProgressPreference = "SilentlyContinue"   # PowerShell 5's progress bar makes downloads crawl
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri "https://dl.google.com/android/repository/platform-tools-latest-windows.zip" -OutFile $toolsZip -UseBasicParsing
        New-Item -ItemType Directory -Force -Path $tools | Out-Null
        Expand-Archive -Path $toolsZip -DestinationPath $tools -Force
        $Adb = Join-Path $tools "platform-tools\adb.exe"
        Write-Host "adb is now in $tools\platform-tools."
    } catch {
        throw "adb was not found and could not be downloaded ($($_.Exception.Message)). Get 'SDK Platform-Tools for Windows' from developer.android.com, unzip it, and give its place with -Adb C:\path\to\adb.exe"
    } finally {
        $ProgressPreference = $oldProgress
        if (Test-Path $toolsZip) { Remove-Item -Force $toolsZip }
    }
}
if (-not $Adb -or -not (Test-Path $Adb)) { throw "adb was not found. Give its place with -Adb C:\path\to\adb.exe" }

function Invoke-AdbOnce([string[]]$Arguments) {
    # adb writes ordinary messages ("daemon started successfully") to its error stream. Windows PowerShell 5 turns
    # each such line into an error, which stops a script that runs with "Stop": so "Continue" for this call, and
    # only the words of those lines are kept
    $ErrorActionPreference = "Continue"
    $out = & $Adb @Arguments 2>&1
    $script:adbCode = $LASTEXITCODE
    return (@($out | ForEach-Object { "$_" }) -join "`n").Trim()
}

# What adb says when it has no working connection to the box any more, before the command reached the box:
# "adb.exe: device offline", "error: device '192.168.0.150:5555' not found", "error: no devices/emulators found",
# "adb.exe: device unauthorized.", "error: closed". Wi-Fi drops such a connection now and then, and so does a box
# that restarts its debugging. Without a repair, every later answer would be these words instead of the box's.
$lostWords = "(?m)^(adb(\.exe)?|error): (device offline|device '[^']*' not found|no devices/emulators found|device unauthorized|closed)"
$script:linkReady = $false   # set once the box has let this PC in: from then on a lost connection is repaired
$script:linkLost = $false    # the repair did not work: the script is ending
$linkWait = 120              # seconds a repair may take (a box that restarted needs about a minute)
if ("$env:FROGTV_LINK_WAIT" -match "^[0-9]+$") { $linkWait = [int]$env:FROGTV_LINK_WAIT }

function Restore-BoxLink {
    # Connects to the box again after adb lost it. True when the box answers again.
    $long = "$linkWait seconds"
    if ($linkWait -ge 120) { $long = "$([int][math]::Floor($linkWait / 60)) minutes" }
    Write-Host "  The PC lost its connection to the box; connecting again (up to $long) ..."
    Close-KodiLink
    $script:rpcPort = 0   # adb drops its port to Kodi together with the connection
    $byAddress = $device -match ":[0-9]+$"
    $told = $false
    $from = Get-Date
    for ($i = 0; ((Get-Date) - $from).TotalSeconds -lt $linkWait; $i++) {
        if (($i % 4) -eq 0) {
            if ($byAddress) {
                # a stale entry keeps "adb connect" from trying ("already connected"): drop it first
                Invoke-AdbOnce @("disconnect", $device) | Out-Null
                Invoke-AdbOnce @("connect", $device) | Out-Null
            } else {
                Invoke-AdbOnce @("reconnect", "offline") | Out-Null
            }
        }
        $state = Invoke-AdbOnce @("-s", $device, "get-state")
        if ($state -match "(?m)^device\s*$") {
            Write-Host "  Connected again; carrying on."
            return $true
        }
        if ($state -match "unauthorized" -and -not $told) {
            Write-Host "  On the TV: the question 'Allow USB debugging?' is waiting. Tick 'Always allow from this computer'"
            Write-Host "  and press OK."
            $told = $true
        }
        Start-Sleep -Seconds 3
    }
    return $false
}

function Invoke-Adb([string[]]$Arguments, [switch]$AllowFail) {
    if ($script:linkLost) { return "" }   # the script is ending (see below); nothing more is asked of the box
    $text = Invoke-AdbOnce $Arguments
    $code = $script:adbCode
    if ($script:linkReady -and $Arguments.Count -gt 2 -and $Arguments[0] -eq "-s" -and $code -ne 0 -and $text -match $lostWords) {
        # The command did not reach the box. Connect again and give it once more; if that cannot be done, stop
        # here in plain words: going on would only print adb's error in the place of every answer.
        if (Restore-BoxLink) {
            $text = Invoke-AdbOnce $Arguments
            $code = $script:adbCode
        }
        if ($code -ne 0 -and $text -match $lostWords) {
            $script:linkLost = $true
            Write-Host ""
            Write-Warning "The PC lost its connection to the box ($device) and could not get it back. What was done up to here stays on the box; nothing is broken."
            Write-Host "What to do:"
            Write-Host "  1. Check that the box is on and still on the network at $boxIp (on the box: Settings > Network & Internet)."
            Write-Host "  2. Run the same command again. It carries on where it stopped."
            Write-Host "  3. If it cannot connect then either: in the box's Developer options switch 'USB debugging' off and on"
            Write-Host "     again, press OK if the TV asks 'Allow USB debugging?', and run the command once more."
            Close-KodiLink
            exit 1
        }
    }
    if ($code -ne 0 -and -not $AllowFail) { throw "adb $($Arguments -join ' ') failed: $text" }
    return $text
}

# How long "adb pair" may wait for the box (seconds). A pairing window that was used already keeps the connection
# open and never answers, and adb would wait on it for minutes.
$pairWait = 45
if ("$env:FROGTV_PAIR_WAIT" -match "^[0-9]+$") { $pairWait = [int]$env:FROGTV_PAIR_WAIT }

function Invoke-AdbTimed([string[]]$Arguments, [int]$Seconds) {
    # An adb call that must not hold up the script. Returns adb's words, or says that no answer came in time.
    $outFile = [IO.Path]::GetTempFileName()
    $errFile = [IO.Path]::GetTempFileName()
    try {
        $process = Start-Process -FilePath $Adb -ArgumentList $Arguments -NoNewWindow -PassThru -RedirectStandardOutput $outFile -RedirectStandardError $errFile
        if (-not $process.WaitForExit($Seconds * 1000)) {
            try { $process.Kill() } catch { }
            return "the box did not answer within $Seconds seconds (a pairing window on the TV only works once)"
        }
        $text = ""
        foreach ($file in @($outFile, $errFile)) {
            $part = Get-Content -Raw -Path $file -ErrorAction SilentlyContinue
            if ($part) { $text += "$part`n" }
        }
        return $text.Trim()
    } finally {
        Remove-Item -Force -Path $outFile, $errFile -ErrorAction SilentlyContinue
    }
}

function Start-AdbServer {
    # adb keeps a small server running in the background and starts it at its first use. On Windows it is started
    # here, by itself and without collecting what it prints: that server lives on after the call, and a call whose
    # output PowerShell collects must never be left waiting on it. A failure here is harmless: the next adb call
    # starts the server as before.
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

function Invoke-Box([string[]]$Command, [switch]$AllowFail) {
    return Invoke-Adb (@("-s", $device, "shell") + $Command) -AllowFail:$AllowFail
}

function Get-Prop([string]$Name) { return (Invoke-Box @("getprop", $Name) -AllowFail).Trim() }

# -Box is the box's network address (port 5555 unless given), or the name adb already lists it under (a box on a
# USB cable, an emulator, a box paired over Wireless debugging)
Start-AdbServer
$device = $Box
$boxIp = ($Box -split ":")[0]
if ($Box -notmatch ":") {
    $listed = @((Invoke-Adb @("devices") -AllowFail) -split "`r?`n" | ForEach-Object { ($_.Trim() -split "\s+")[0] })
    if ($listed -notcontains $Box) { $device = "${Box}:$Port" }
}

function Test-BoxAddress([string]$Serial) {
    # Is the box that adb lists under this name the one at the address given with -Box? A name from Wireless
    # debugging ("adb-1A2B3C-xyz._adb-tls-connect._tcp") does not say, and with two boxes paired in one evening
    # the other one may still be listed: ask the box itself for its addresses
    $a = Invoke-Adb @("-s", $Serial, "shell", "ip -4 -o addr 2>/dev/null; ifconfig 2>/dev/null") -AllowFail
    return ($a -match "inet\s+(addr:)?$([regex]::Escape($boxIp))[/\s]")
}

function Find-PairedBox {
    # After pairing, adb usually finds the box on the network by itself and lists it under a name like
    # "adb-1A2B3C-xyz._adb-tls-connect._tcp", or under its address and Wireless debugging port.
    $lines = @((Invoke-Adb @("devices") -AllowFail) -split "`r?`n")
    foreach ($l in $lines) {
        $parts = $l.Trim() -split "\s+"
        if ($parts.Count -lt 2 -or $parts[1] -ne "device") { continue }
        if ($parts[0] -match "^$([regex]::Escape($boxIp)):[0-9]+$") { return $parts[0] }
        if ($parts[0] -match "_adb-tls-connect\._tcp" -and (Test-BoxAddress $parts[0])) { return $parts[0] }
    }
    return ""
}

function Complete-Address([string]$Typed) {
    # "37215" alone means that port on the box; "192.168.0.150:37215" is taken as typed
    $t = $Typed.Trim()
    if ($t -match "^[0-9]{2,5}$") { return "${boxIp}:$t" }
    return $t
}

function Connect-Address([string]$Address) {
    # "adb connect" to an address typed from the TV. True when the box answered: connected, or adb keeps the box in
    # its list although the first try ran out of time (the wait in Connect-Box goes on from there).
    if (-not $Address) {
        Write-Warning "Nothing was typed."
        return $false
    }
    $c = Invoke-Adb @("connect", $Address) -AllowFail
    if ($c -match "connected to|failed to authenticate") { return $true }
    $listed = @((Invoke-Adb @("devices") -AllowFail) -split "`r?`n" | ForEach-Object { ($_.Trim() -split "\s+")[0] })
    if ($listed -contains $Address) { return $true }
    Write-Warning "Could not connect to $Address ($c)."
    return $false
}

function Connect-Paired([string]$Address, [string]$Code) {
    # Android 11+ "Wireless debugging": pair once with the code the TV shows, then connect. Returns the name adb
    # lists the box under, or "" when the pairing did not work (the reason is shown).
    $p = Invoke-AdbTimed @("pair", $Address, $Code) $pairWait
    if ($p -notmatch "Successfully paired") {
        if (-not $p) { $p = "adb gave no reason" }
        Write-Warning "Pairing with $Address did not work: $p"
        return ""
    }
    Write-Host "Paired with the box."
    for ($i = 0; $i -lt 8; $i++) {
        $serial = Find-PairedBox
        if ($serial) { return $serial }
        Start-Sleep -Seconds 2
    }
    Write-Host "On the TV, close the pairing window (Back). The 'Wireless debugging' screen shows 'IP address & Port'."
    for ($try = 0; $try -lt 3; $try++) {
        $address = Complete-Address (Read-Host "Type that address (for example ${boxIp}:41234)")
        if (Connect-Address $address) { return $address }
    }
    return ""
}

function Connect-Wireless {
    # Wireless debugging (all Google TV boxes, most boxes on Android 11 and newer): ask for what the TV shows.
    # Three tries, because a code is easily mistyped and a pairing window on the TV only works once.
    Write-Host ""
    Write-Host "The box did not answer at $device. Google TV boxes (onn., Xiaomi) and many boxes on Android 11 and newer"
    Write-Host "only take 'Wireless debugging'. On the box: Settings > System > Developer options > Wireless debugging:"
    Write-Host "choose Enabled (the box must be on Wi-Fi), then open 'Pair device with pairing code'."
    Write-Host "The TV shows a six-digit code and, under it, an address. Leave that window open."
    for ($try = 0; $try -lt 3; $try++) {
        $typed = Read-Host "Type the six-digit code (or press Enter alone if this PC was paired with this box before)"
        $code = "$typed".Trim()
        if ($code) {
            $address = Complete-Address (Read-Host "Type the address shown under the code (for example ${boxIp}:37215)")
            $serial = Connect-Paired $address $code
            if ($serial) { return $serial }
            Write-Host "On the TV: press Back, then open 'Pair device with pairing code' again. It shows a new code and a new address."
        } else {
            $address = Complete-Address (Read-Host "Type the 'IP address & Port' from the Wireless debugging screen (for example ${boxIp}:41234)")
            if (Connect-Address $address) { return $address }
            Write-Host "If this PC was never paired with this box, type the six-digit code this time."
        }
    }
    throw "Could not reach the box over Wireless debugging. Check that the PC and the box are on the same network, then run this again."
}

function Connect-Box {
    if ($PairCode) {
        if (-not $PairAddress) { throw "-PairCode needs -PairAddress: the address shown with the code (for example ${boxIp}:37215)" }
        $serial = Connect-Paired $PairAddress $PairCode
        if (-not $serial) { throw "Pairing with $PairAddress did not work. Open 'Pair device with pairing code' again for a new code." }
        $script:device = $serial
    } elseif ($device -match ":[0-9]+$") {
        $c = Invoke-Adb @("connect", $device) -AllowFail
        # "failed to authenticate": the box answered and now asks on the TV whether this PC may come in (the first
        # time from this PC); the wait below shows what to press
        if ($c -notmatch "connected to|failed to authenticate") {
            $already = Find-PairedBox   # paired before: adb may know it under another name
            if ($already) { $script:device = $already } else { $script:device = Connect-Wireless }
        }
    }
    $told = ""
    for ($i = 0; $i -lt 60; $i++) {
        $state = Invoke-Adb @("-s", $device, "get-state") -AllowFail
        if ($state -match "(?m)^device\s*$") { $script:linkReady = $true; return }
        if ($state -match "unauthorized") {
            if ($told -ne "tv") {
                Write-Host "On the TV: the question 'Allow USB debugging?' is waiting. Tick 'Always allow from this computer'"
                Write-Host "and press OK (waiting up to two minutes) ..."
                $told = "tv"
            }
        } else {
            if (-not $told) {
                Write-Host "Waiting for the box ($state) ..."
                $told = "wait"
            }
            # adb can let go of a box that has not let this PC in yet: ask again every ten seconds
            if (($i % 5) -eq 4 -and $device -match ":[0-9]+$") {
                if ($state -match "offline") { Invoke-Adb @("disconnect", $device) -AllowFail | Out-Null }
                Invoke-Adb @("connect", $device) -AllowFail | Out-Null
            }
        }
        Start-Sleep -Seconds 2
    }
    throw "The box did not let this PC in. If the TV shows 'Allow USB debugging?', press OK there and run this again. If it shows no question, switch the debugging setting on the box off and on, then run this again."
}

# ---------------------------------------------------------------- what is on the box

function Get-Packages([string]$Which) {
    # Which: "" = all, "-d" = switched off, "-e" = switched on
    $args2 = @("pm", "list", "packages")
    if ($Which) { $args2 += $Which }
    $list = Invoke-Box $args2 -AllowFail
    return @($list -split "`r?`n" | ForEach-Object { ($_ -replace "^package:", "").Trim() } | Where-Object { $_ })
}

function Get-BoxProfile([string[]]$Installed) {
    $names = "{0} {1} {2} {3}" -f (Get-Prop "ro.product.manufacturer"), (Get-Prop "ro.product.brand"),
        (Get-Prop "ro.product.model"), (Get-Prop "ro.product.device")
    $kind = "Android TV"
    if ($Installed -contains "com.google.android.apps.tv.launcherx") { $kind = "Google TV" }
    foreach ($p in $profiles) {
        if (($Profile -and $p.Id -eq $Profile) -or (-not $Profile -and $names -match "(?i)$($p.Match)")) {
            return @{ Id = $p.Id; Name = $p.Name; Kind = $kind; Names = $names.Trim() }
        }
    }
    return @{ Id = "other"; Name = $names.Trim(); Kind = $kind; Names = $names.Trim() }
}

function Get-Abi {
    # the box's own instruction set for apps, first on its list: arm64-v8a on the SHIELD and the Homatics,
    # armeabi-v7a on the onn. 4K Pro and the Xiaomi (32-bit apps only), x86 on Google's emulator
    $first = ((Get-Prop "ro.product.cpu.abilist") -split ",")[0].Trim()
    if ($first) { return $first }
    return (Get-Prop "ro.product.cpu.abi")
}

function Get-AppVersion([string]$Package) {
    $v = Invoke-Box @("dumpsys", "package", $Package) -AllowFail
    if ($v -match "versionName=([^\s]+)") { return $Matches[1] }
    return ""
}

function Get-HomeApp {
    $r = Invoke-Box @("cmd", "package", "resolve-activity", "--brief", "-a", "android.intent.action.MAIN",
        "-c", "android.intent.category.HOME") -AllowFail
    $last = @($r -split "`r?`n" | Where-Object { $_.Trim() }) | Select-Object -Last 1
    if ($last) { return $last.Trim() }
    return ""
}

function Get-HomeChoices {
    $r = Invoke-Box @("cmd", "package", "query-activities", "--brief", "-a", "android.intent.action.MAIN",
        "-c", "android.intent.category.HOME") -AllowFail
    return @($r -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -match "^[A-Za-z0-9_.]+/[A-Za-z0-9_.$]+$" })
}

function Get-Recorded {
    $r = Invoke-Box @("cat", $record) -AllowFail
    if ($r -match "No such file") { return @() }
    return @($r -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -match "^[A-Za-z0-9_.]+$" })
}

function Set-AppOff([string]$Package) {
    # Android TV 14 refuses "--user 0" here ("This command is illegal!"), older ones may need it: try both
    $r = Invoke-Box @("pm", "disable-user", $Package) -AllowFail
    if ($r -notmatch "disabled") { $r = Invoke-Box @("pm", "disable-user", "--user", "0", $Package) -AllowFail }
    if ($r -notmatch "disabled") { Write-Warning "Could not switch off ${Package}: $r"; return $false }
    Invoke-Box @("echo $Package >> $record") | Out-Null
    return $true
}

function Set-AppOn([string]$Package) {
    $r = Invoke-Box @("pm", "enable", $Package) -AllowFail
    if ($r -notmatch "enabled") { $r = Invoke-Box @("pm", "enable", "--user", "0", $Package) -AllowFail }
    if ($r -notmatch "enabled") { Write-Warning "Could not switch ${Package} back on: $r"; return $false }
    return $true
}

function Get-HomeRole {
    # Android keeps the home app as a "role"; Android 14 can name its holder here, Android 11 has no such
    # command ("Unknown command": empty answer)
    $r = Invoke-Box @("cmd", "role", "get-role-holders", "android.app.role.HOME") -AllowFail
    $line = @($r -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -match "^[A-Za-z0-9_.]+$" }) | Select-Object -First 1
    if ($line) { return $line }
    return ""
}

function Set-Home([string]$Component) {
    $package = ($Component -split "/")[0]
    $tries = 6
    for ($i = 1; $i -le $tries; $i++) {
        $r = Invoke-Box @("cmd", "package", "set-home-activity", $Component) -AllowFail
        if ($r -notmatch "Success") { $r = Invoke-Box @("cmd", "package", "set-home-activity", "--user", "0", $Component) -AllowFail }
        if ($r -match "Success") { return $true }
        # Android's role keeper can be too busy to answer in time (just after apps were switched on or off) and
        # say "Failed": the change may still land, so look at the home role before asking again. On the Android
        # 14 emulator without hardware speed-up this took up to 6 tries; a real box answers the first time.
        for ($w = 0; $w -lt 5; $w++) {
            Start-Sleep -Seconds 2
            $role = Get-HomeRole
            if ($role -eq $package) { return $true }
            # Android 11 (the SHIELD) has no "get-role-holders": ask which app the Home button opens instead
            if ((-not $role) -and ((Get-HomeApp) -like "$package/*")) { return $true }
        }
        if ($i -lt $tries) { Write-Host "Android is still busy; asking it again to make $package the home app ($($i + 1) of $tries) ..." }
    }
    return $false
}

# ---------------------------------------------------------------- Kodi

function Read-JsonReply([int]$Id) {
    # Kodi's JSON-RPC port sends whole JSON objects back to back, its own notices among them: pick our answer out
    # of what has come in so far and keep what follows it (the start of a notice, say) for the next call
    $Text = $script:rpcText
    $depth = 0; $start = -1; $inString = $false; $escape = $false
    for ($i = 0; $i -lt $Text.Length; $i++) {
        $ch = $Text[$i]
        if ($inString) {
            if ($escape) { $escape = $false } elseif ($ch -eq '\') { $escape = $true } elseif ($ch -eq '"') { $inString = $false }
            continue
        }
        if ($ch -eq '"') { $inString = $true }
        elseif ($ch -eq '{') { if ($depth -eq 0) { $start = $i }; $depth++ }
        elseif ($ch -eq '}') {
            $depth--
            if ($depth -eq 0 -and $start -ge 0) {
                $obj = $Text.Substring($start, $i - $start + 1)
                if ($obj -match ('"id"\s*:\s*' + $Id + '\b')) {
                    $reply = $obj | ConvertFrom-Json
                    # the answer's own id: a notice can carry the same number further inside
                    if ($reply.id -eq $Id) { $script:rpcText = $Text.Substring($i + 1); return $reply }
                }
            }
        }
    }
    return $null
}

function Get-KodiPort {
    # Kodi listens on the box itself only (127.0.0.1:9090); adb carries it over to this PC. Each box gets a port of
    # its own, picked by adb. With one fixed port, a second set-up running on this PC at the same time took the
    # port over (adb hands a port to whoever asks last), and each script was then asking the other box's Kodi.
    $list = Invoke-Adb @("forward", "--list") -AllowFail
    foreach ($line in ($list -split "`r?`n")) {
        if ($line -match "^(\S+)\s+tcp:([0-9]+)\s+tcp:9090\s*$" -and $Matches[1] -eq $device) { return [int]$Matches[2] }
    }
    $made = Invoke-Adb @("-s", $device, "forward", "tcp:0", "tcp:9090") -AllowFail
    if ("$made".Trim() -match "^[1-9][0-9]*$") { return [int]"$made".Trim() }
    # an adb that cannot pick a port itself: the fixed one, as before
    Invoke-Adb @("-s", $device, "forward", "tcp:47590", "tcp:9090") -AllowFail | Out-Null
    return 47590
}

$script:rpcPort = 0
$script:rpcClient = $null
$script:rpcText = ""
$script:rpcId = 0

function Close-KodiLink {
    if ($script:rpcClient) { try { $script:rpcClient.Close() } catch { } }
    $script:rpcClient = $null
    $script:rpcText = ""
}

function Invoke-Kodi([string]$Method, [hashtable]$Params = @{}, [int]$Seconds = 6) {
    # Kodi listens on the box itself only (127.0.0.1:9090); adb carries it over to this PC, on a port of this box's own
    # (Get-KodiPort).
    # ONE connection, kept while the script talks to Kodi: Kodi can crash when connections to this port open and
    # close while it sends its own notices (it walks its list of connections without a lock), so a call never opens
    # its own. A new one is made only when Kodi or adb closed the old one. A call that fails is not sent again here.
    if (-not $script:rpcPort) { $script:rpcPort = Get-KodiPort }
    try {
        if ($script:rpcClient) {
            # closed from the other side (Kodi stopped, adb lost the box): "readable" with nothing to read
            $gone = $true
            try {
                $socket = $script:rpcClient.Client
                $gone = $socket.Poll(0, [Net.Sockets.SelectMode]::SelectRead) -and $socket.Available -eq 0
            } catch { }
            if ($gone) { Close-KodiLink }
        }
        if (-not $script:rpcClient) {
            $client = New-Object System.Net.Sockets.TcpClient
            try {
                $client.Connect("127.0.0.1", $script:rpcPort)
            } catch {
                # adb's forward is gone (adb drops it when it loses the box and finds it again): the next call
                # asks adb for it anew
                $client.Close()
                $script:rpcPort = 0
                return $null
            }
            $script:rpcClient = $client
        }
        $socket = $script:rpcClient.Client
        $stream = $script:rpcClient.GetStream()
        $script:rpcId++
        $id = $script:rpcId
        $request = @{ jsonrpc = "2.0"; id = $id; method = $Method; params = $Params } | ConvertTo-Json -Compress -Depth 6
        $bytes = [Text.Encoding]::UTF8.GetBytes($request)
        $stream.Write($bytes, 0, $bytes.Length)
        $buffer = New-Object byte[] 65536
        $until = (Get-Date).AddSeconds($Seconds)
        while ((Get-Date) -lt $until) {
            if (-not $socket.Poll(250000, [Net.Sockets.SelectMode]::SelectRead)) { continue }   # nothing yet
            $n = $stream.Read($buffer, 0, $buffer.Length)
            if ($n -le 0) { Close-KodiLink; return $null }   # closed: Kodi is not up (yet), or it stopped
            $script:rpcText += [Text.Encoding]::UTF8.GetString($buffer, 0, $n)
            $reply = Read-JsonReply $id
            if ($reply) { return $reply }
        }
    } catch {
        Close-KodiLink
        return $null
    }
    return $null
}

function Test-KodiGone {
    # pidof prints nothing when Kodi is not running (an adb error prints text: then Kodi counts as running)
    $out = Invoke-Box @("pidof", $kodi) -AllowFail
    return (-not "$out".Trim())
}

function Test-KodiHidden {
    # Another screen is in front of a running Kodi (someone pressed Home, or the box put a screen of its own
    # there). Google TV (Android 14) holds an app still about ten seconds after it leaves the screen, and a Kodi
    # held still answers nothing. No answer from the box counts as "not hidden".
    $top = Invoke-Box @("dumpsys", "activity", "activities") -AllowFail
    $resumed = @($top -split "`r?`n" | Where-Object { $_ -match "ResumedActivity" }) -join " "
    if (-not $resumed -or $resumed -match [regex]::Escape($kodi)) { return $false }
    return (-not (Test-KodiGone))
}

function Show-Kodi {
    # the way Android's app list opens Kodi: a Kodi that is running comes back to the front as it is
    Write-Host "  Kodi is not on the TV's screen, and the box holds it still there; bringing it back ..."
    Invoke-Box @("am", "start", "-n", "$kodi/.Splash") -AllowFail | Out-Null
}

$script:kodiSilent = 0
function Watch-KodiSilence($Reply) {
    # For the loops that wait on Kodi, called with each answer: after three empty answers in a row, look whether
    # Kodi is still on the TV's screen, and bring it back if it is not
    if ($null -ne $Reply) { $script:kodiSilent = 0; return }
    $script:kodiSilent++
    if ($script:kodiSilent % 3 -eq 0 -and (Test-KodiHidden)) { Show-Kodi }
}

function Wait-Kodi([int]$Seconds) {
    # Kodi's first start unpacks itself for minutes, and a busy box can close it on the way ("Kodi isn't
    # responding"): once a minute look whether it is still there and start it again, twice at most. A Kodi that is
    # there but behind another screen is brought back to the front.
    $start = Get-Date
    $until = $start.AddSeconds($Seconds)
    $told = 0
    $restarts = 0
    while ((Get-Date) -lt $until) {
        $r = Invoke-Kodi "JSONRPC.Ping" @{} 3
        if ($r -and $r.result -eq "pong") { return $true }
        $minutes = [int][math]::Floor(((Get-Date) - $start).TotalMinutes)
        if ($minutes -gt $told) {
            $told = $minutes
            if ($restarts -lt 2 -and (Test-KodiGone)) {
                $restarts++
                Write-Host "  Kodi closed while starting; starting it again ..."
                Invoke-Box @("am", "start", "-n", "$kodi/.Splash") -AllowFail | Out-Null
            } elseif (Test-KodiHidden) {
                Show-Kodi
            } else {
                Write-Host "  still waiting for Kodi ($minutes min) ..."
            }
        }
        Start-Sleep -Seconds 3
    }
    return $false
}

function Wait-KodiHome([int]$Seconds) {
    # Kodi answers on its port a little before its home screen is up
    $until = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $until) {
        $r = Invoke-Kodi "XBMC.GetInfoBooleans" @{ booleans = @("Window.IsActive(home)") } 3
        if ($r -and $r.result.'Window.IsActive(home)') { return $true }
        Start-Sleep -Seconds 2
    }
    return $false
}

function Start-Kodi([int]$Seconds, [switch]$NoHome) {
    Invoke-Box @("am", "start", "-n", "$kodi/.Splash") -AllowFail | Out-Null
    if (-not (Wait-Kodi $Seconds)) { return $false }
    if ($NoHome) { return $true }
    # Kodi answers: it is up. A Kodi that was left inside one of its apps, or is set to start somewhere else, does
    # not show its home screen however long this waits, so a minute is given for it and then the work goes on.
    Wait-KodiHome 60 | Out-Null
    return $true
}

function Stop-Kodi {
    # a hard stop: Kodi does not get to save its settings over the ones put in place next
    Invoke-Box @("am", "force-stop", $kodi) -AllowFail | Out-Null
    Start-Sleep -Seconds 2
}

function ConvertTo-BigEndian([long]$Value, [int]$Size) {
    $bytes = New-Object byte[] $Size
    for ($i = $Size - 1; $i -ge 0; $i--) { $bytes[$i] = [byte]($Value -band 0xFF); $Value = $Value -shr 8 }
    return ,$bytes
}

function New-KodiPacket([int]$Type, [byte[]]$Payload, [long]$Uid) {
    # Kodi's event server protocol 2.0: "XBMC", version, type, packet 1 of 1, payload size, sender id, 10 spare bytes
    $p = New-Object System.Collections.Generic.List[byte]
    $p.AddRange([Text.Encoding]::ASCII.GetBytes("XBMC"))
    $p.Add([byte]2); $p.Add([byte]0)
    $p.AddRange([byte[]](ConvertTo-BigEndian $Type 2))
    $p.AddRange([byte[]](ConvertTo-BigEndian 1 4))
    $p.AddRange([byte[]](ConvertTo-BigEndian 1 4))
    $p.AddRange([byte[]](ConvertTo-BigEndian $Payload.Length 2))
    $p.AddRange([byte[]](ConvertTo-BigEndian $Uid 4))
    $p.AddRange((New-Object byte[] 10))
    $p.AddRange($Payload)
    return ,$p.ToArray()
}

function Send-KodiCommand([string]$Command) {
    # Runs one of Kodi's built-in commands (such as Extract) through Kodi's event server (UDP port 9777, on the box
    # itself; it is on in a new Kodi). JSON-RPC has no way to run them, and adb carries only TCP, so the box's own
    # shell sends the packet. No hello packet first: Kodi takes the command without one and shows no notice.
    $action = [byte[]](1) + [Text.Encoding]::UTF8.GetBytes($Command) + [byte[]](0)   # 1 = run a built-in command
    $local = Join-Path ([IO.Path]::GetTempPath()) "frogtv-kodi-command.bin"
    [IO.File]::WriteAllBytes($local, (New-KodiPacket 10 $action 0))
    Invoke-Adb @("-s", $device, "push", $local, "/data/local/tmp/frogtv-kodi-command.bin") | Out-Null
    Remove-Item -Force $local
    Invoke-Box @("(cat /data/local/tmp/frogtv-kodi-command.bin; sleep 2) | timeout 5 nc -u 127.0.0.1 9777; rm -f /data/local/tmp/frogtv-kodi-command.bin") -AllowFail | Out-Null
}

function Wait-KodiFree([int]$Seconds) {
    # Kodi does what it is handed one thing after another. This hands it a note to write down (a property of its
    # home window) and waits until the note is there: by then everything handed over before it is finished, an
    # unpacking left running by an earlier, cut-off run included. Without this the next step can be handed over
    # while Kodi is still unpacking, wait behind that, and be given up on too early.
    $note = "n" + [Guid]::NewGuid().ToString("N").Substring(0, 12)
    $label = "Window(10000).Property(frogtv.kit.note)"
    $from = Get-Date
    $sent = $null
    $said = $false
    while (((Get-Date) - $from).TotalSeconds -lt $Seconds) {
        if ($null -eq $sent -or ((Get-Date) - $sent).TotalSeconds -gt 90) {   # again now and then: the packet is UDP
            Send-KodiCommand "SetProperty(frogtv.kit.note,$note,10000)"
            $sent = Get-Date
        }
        $r = Invoke-Kodi "XBMC.GetInfoLabels" @{ labels = @($label) }
        Watch-KodiSilence $r
        if ($r -and $r.result -and $r.result.$label -eq $note) { return $true }
        if (-not $said -and ((Get-Date) - $from).TotalSeconds -gt 15) {
            Write-Host "  Kodi is still busy with what it was handed before: waiting for it (up to $([int]($Seconds / 60)) minutes) ..."
            $said = $true
        }
        Start-Sleep -Seconds 3
    }
    return $false
}

function Close-KodiQuestions([string[]]$KitNames) {
    # A first start can ask "Would you like to enable this add-on?" about an add-on outside the kit: answer No, as
    # the image does. Anything else stays on screen for the person. Returns the questions answered.
    $answered = @()
    for ($i = 0; $i -lt 20; $i++) {
        $r = Invoke-Kodi "XBMC.GetInfoBooleans" @{ booleans = @("Window.IsActive(yesnodialog)") } 3
        if (-not ($r -and $r.result.'Window.IsActive(yesnodialog)')) {
            Start-Sleep -Seconds 2   # the next question may be on its way
            $r = Invoke-Kodi "XBMC.GetInfoBooleans" @{ booleans = @("Window.IsActive(yesnodialog)") } 3
            if (-not ($r -and $r.result.'Window.IsActive(yesnodialog)')) { break }
        }
        $label = Invoke-Kodi "XBMC.GetInfoLabels" @{ labels = @("Control.GetLabel(9)") } 3
        $text = ""
        if ($label) { $text = ($label.result.'Control.GetLabel(9)' -replace "\s+", " ").Trim() }
        if ($text -notmatch "enable this add-on") { Write-Warning "Kodi asks something on the TV: $text"; break }
        $answered += $text
        Invoke-Kodi "Input.Back" | Out-Null
        Start-Sleep -Seconds 1
    }
    return ,$answered
}

function Get-KodiAbi {
    $d = Invoke-Box @("dumpsys", "package", $kodi) -AllowFail
    if ($d -match "primaryCpuAbi=([A-Za-z0-9_-]+)") { return $Matches[1] }
    return ""
}

function Set-KodiPermissions {
    # Kodi 21 stops at its first start until it may open all files ("Kodi requires access to your device media and
    # files"), then asks for the microphone. Give the first here (Android 11+; older ones take the storage
    # permission), and say no to the second so the question never shows: FrogTV does not listen.
    Invoke-Box @("appops", "set", "--uid", $kodi, "MANAGE_EXTERNAL_STORAGE", "allow") -AllowFail | Out-Null
    foreach ($perm in @("android.permission.READ_EXTERNAL_STORAGE", "android.permission.WRITE_EXTERNAL_STORAGE")) {
        Invoke-Box @("pm", "grant", $kodi, $perm) -AllowFail | Out-Null
    }
    Invoke-Box @("pm", "revoke", $kodi, "android.permission.RECORD_AUDIO") -AllowFail | Out-Null
    Invoke-Box @("pm", "set-permission-flags", $kodi, "android.permission.RECORD_AUDIO", "user-set", "user-fixed") -AllowFail | Out-Null
}

function Install-Kodi([string]$Abi) {
    if ((Get-Packages "") -contains $kodi) {
        $v = Get-AppVersion $kodi
        if (-not $v) { Start-Sleep -Seconds 3; $v = Get-AppVersion $kodi }   # a busy box can leave the question unanswered once
        if ($v) { Write-Host "Kodi $v is already on the box." } else { Write-Host "Kodi is already on the box." }
        if ($v -and $v -notmatch "^21\.") { Write-Warning "FrogTV's Kodi apps are made for Kodi 21; this box has Kodi $v." }
        Set-KodiPermissions
        return $true
    }
    if (-not $KodiApk) {
        $folder = $Abi
        if ($Abi -eq "armeabi-v7a") { $folder = "arm" }
        $name = "kodi-$KodiVersion-Omega-$Abi.apk"
        $KodiApk = Join-Path $here $name   # kept next to this script for the next box with the same build
        $url = "https://mirrors.kodi.tv/releases/android/$folder/$name"
        # kodi.tv passes each download on to one of its mirrors. FROGTV_KODI_MIRROR names one mirror outright, for a
        # network that lets only some hosts through. The checksum always comes from kodi.tv itself.
        $from = $url
        if ("$env:FROGTV_KODI_MIRROR" -match "^https://") { $from = "$("$env:FROGTV_KODI_MIRROR".TrimEnd('/'))/$folder/$name" }
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $ProgressPreference = "SilentlyContinue"   # PowerShell 5's progress bar makes big downloads crawl
        try {
            $sum = (Invoke-WebRequest -Uri "$url.sha256" -UseBasicParsing).Content
        } catch {
            Write-Warning "kodi.tv did not answer ($($_.Exception.Message)), so Kodi was not put on the box. Check the PC's internet connection and run this again. Or, with $name already on this PC, run this again with -KodiApk and the file's path."
            return $false
        }
        if ($sum -is [byte[]]) { $sum = [Text.Encoding]::ASCII.GetString($sum) }
        $expected = ("$sum" -split "\s+")[0].Trim().ToLower()
        if ($expected -notmatch "^[0-9a-f]{64}$") { throw "kodi.tv did not give a checksum for $name" }
        if (-not (Test-Path $KodiApk) -or (Get-FileHash -Algorithm SHA256 $KodiApk).Hash.ToLower() -ne $expected) {
            Write-Host "Downloading Kodi $KodiVersion for this box ($Abi) from kodi.tv (about 70 MB) ..."
            $part = "$KodiApk.$PID.part"   # this run's own: a second set-up on this PC may be fetching the same file
            Get-ChildItem -Path $here -Filter "$name.*part" -ErrorAction SilentlyContinue |
                Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-1) } | Remove-Item -Force -ErrorAction SilentlyContinue   # left by a stopped run
            $why = ""
            foreach ($attempt in 1, 2) {
                $why = ""
                try {
                    Invoke-WebRequest -Uri $from -OutFile $part -UseBasicParsing
                    if ((Get-FileHash -Algorithm SHA256 $part).Hash.ToLower() -ne $expected) { $why = "the file does not match kodi.tv's checksum" }
                } catch {
                    $why = $_.Exception.Message
                }
                if (-not $why) { break }
                Remove-Item -Force $part -ErrorAction SilentlyContinue
                if ($attempt -eq 1) { Write-Host "  That download did not work ($why); trying once more ..." }
            }
            if ($why) {
                Write-Warning "Kodi could not be downloaded ($why), so it was not put on the box. Check the PC's internet connection and run this again. Or download $name in a browser from $url, put it in the folder with this script, and run this again."
                return $false
            }
            try {
                Move-Item -Force $part $KodiApk
            } catch {
                # the other set-up put the same file there first and is using it
                if (-not (Test-Path $KodiApk) -or (Get-FileHash -Algorithm SHA256 $KodiApk).Hash.ToLower() -ne $expected) { throw }
                Remove-Item -Force $part -ErrorAction SilentlyContinue
            }
        }
        Write-Host "Checked: $name matches kodi.tv's checksum."
    }
    Write-Host "Installing $(Split-Path -Leaf $KodiApk) (takes a minute) ..."
    $r = Invoke-Adb @("-s", $device, "install", "-r", $KodiApk) -AllowFail
    if ($r -notmatch "Success") { Write-Warning "Kodi did not install: $r"; return $false }
    Set-KodiPermissions
    return $true
}

function Clear-Kodi {
    # Kodi as on its first day: Android deletes its settings, add-ons and sign-ins. $false: this box does not let the PC.
    Stop-Kodi
    $cleared = Invoke-Box @("pm", "clear", $kodi) -AllowFail
    if ($cleared -notmatch "Success") {
        Write-Warning "Kodi's data could not be cleared from here ($("$cleared".Trim())). On the box: Settings > Apps > See all apps > Kodi > Clear data, then run this again."
        return $false
    }
    Set-KodiPermissions
    return $true
}

function Get-KitMarks {
    # The kit's markers in Kodi's userdata/addon_data/frogtv.kit, listed by Kodi itself: Android 11 keeps the PC's
    # shell out of Kodi's folder altogether, but Kodi's JSON-RPC may list addon_data. $null: Kodi did not answer.
    $r = Invoke-Kodi "Files.GetDirectory" @{ directory = $kitMarks; media = "files" } 10
    if (-not $r) { return $null }
    if ($r.result -and $r.result.files) { return ,@($r.result.files | ForEach-Object { $_.label }) }
    return ,@()
}

function Invoke-KodiPatient([string]$Method, [hashtable]$Params = @{}) {
    # A Kodi that has only just come up can take its time over a first answer: ask up to four times
    for ($try = 0; $try -lt 4; $try++) {
        $r = Invoke-Kodi $Method $Params 8
        if ($null -ne $r) { return $r }
        Start-Sleep -Seconds 3
    }
    return $null
}

function Get-KodiState {
    # What the set-up finds before it puts the kit in:
    #   unused  a Kodi with nothing of its own (a new install, one the box came with, one whose data was cleared):
    #           Kodi's stock look, no media sources, an empty library. Its settings are not worth keeping.
    #   broken  stock look, no sources, no add-on put in, but the film library fails on every list. That is a
    #           Kodi that was closed in the middle of its very first start (Android closes an app that does not
    #           answer; a person can choose "Close app"). Kodi 21 then keeps a film library that has its tables
    #           but not its views, for good ("no such table: movie_view"), and Frogflix could never fill it.
    #   used    anything else: its settings stay unless -ReplaceKodiSettings
    #   silent  Kodi gave no answer at all. Never read that as "used".
    $skin = Invoke-KodiPatient "Settings.GetSettingValue" @{ setting = "lookandfeel.skin" }
    if ($null -eq $skin) { return "silent" }
    if (-not ($skin.result -and $skin.result.value -eq "skin.estuary")) { return "used" }
    foreach ($media in @("video", "music")) {
        $r = Invoke-KodiPatient "Files.GetSources" @{ media = $media }
        if ($null -eq $r) { return "silent" }
        if (-not $r.result -or $r.result.sources) { return "used" }
    }
    # The half-made library has a mark of its own: the library opens, and each list from it fails (JSON-RPC error
    # -32602). A library that does not open at all, such as one kept on another machine that is out of reach just
    # now, fails with another error, and that Kodi counts as used.
    $failed = 0
    foreach ($method in @("VideoLibrary.GetMovies", "VideoLibrary.GetTVShows")) {
        $r = Invoke-KodiPatient $method @{ limits = @{ start = 0; end = 1 } }
        if ($null -ne $r -and $r.error -and $r.error.code -ne -32602) {
            Start-Sleep -Seconds 5   # a library that is only just being made can fail once
            $r = Invoke-KodiPatient $method @{ limits = @{ start = 0; end = 1 } }
        }
        if ($null -eq $r) { return "silent" }
        if ($r.error) { if ($r.error.code -eq -32602) { $failed++ } else { return "used" } }
        elseif (-not $r.result -or $r.result.limits.total -gt 0) { return "used" }
    }
    $r = Invoke-KodiPatient "AudioLibrary.GetSongs" @{ limits = @{ start = 0; end = 1 } }
    if ($null -eq $r) { return "silent" }
    if (-not $r.result -or $r.result.limits.total -gt 0) { return "used" }
    if ($failed -eq 0) { return "unused" }
    if ($failed -ne 2) { return "used" }
    # "broken" lets the script clear Kodi's data, so it has to be certain that nothing of an owner's is there. Kodi
    # does not let JSON-RPC list its own folder, but it says where each add-on is installed: the ones Kodi came
    # with sit inside the app, one that somebody put in sits in Kodi's own folder (.kodi/addons).
    $r = Invoke-KodiPatient "Addons.GetAddons" @{ installed = $true; properties = @("path") }
    if ($null -eq $r) { return "silent" }
    if (-not $r.result -or -not $r.result.addons) { return "used" }
    if (@($r.result.addons | Where-Object { "$($_.path)" -match "[/\\]\.kodi[/\\]addons[/\\]" }).Count) { return "used" }
    return "broken"
}

function New-SettingsZip([string]$Path, [string]$KitZip, [string]$UpdateSettings, [string]$Mark) {
    # The FrogTV look (the kit's guisettings.xml) and FrogTV Updates switched on with the chosen channel, packed for
    # Kodi to unpack over its own files; the marker goes last, so the PC sees when Kodi has written them all
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    if (Test-Path $Path) { Remove-Item -Force $Path }
    $utf8 = New-Object Text.UTF8Encoding($false)
    $source = [IO.Compression.ZipFile]::OpenRead((Resolve-Path $KitZip).Path)
    $zip = [IO.Compression.ZipFile]::Open($Path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        $reader = New-Object IO.StreamReader($source.GetEntry("frogtv-kit/guisettings.xml").Open(), $utf8)
        $parts = [ordered]@{
            "userdata/guisettings.xml" = $reader.ReadToEnd()
            "userdata/addon_data/service.frogtv.update/settings.xml" = $UpdateSettings
            "userdata/addon_data/frogtv.kit/$Mark" = "done`n"
        }
        $reader.Close()
        foreach ($name in $parts.Keys) {
            $writer = New-Object IO.StreamWriter($zip.CreateEntry($name).Open(), $utf8)
            $writer.Write($parts[$name])
            $writer.Close()
        }
    } finally {
        $zip.Dispose()
        $source.Dispose()
    }
}

function Install-Kit {
    # Kodi does the file work itself: Android 11 keeps the PC's shell out of Kodi's folder altogether, and newer
    # Android keeps Kodi out of folders that anything else made there. The PC leaves the kit in the box's Download
    # folder (Kodi may read all files), has Kodi unpack it through Kodi's event server, follows the unpacking
    # through Kodi's JSON-RPC (the kit's markers in addon_data/frogtv.kit) and has Kodi switch the add-ons on.
    # Last, Kodi unpacks the FrogTV look and FrogTV Updates' channel the same way, is stopped hard (so it cannot
    # save its old settings over them), and comes up as FrogTV.
    $kodiAbi = Get-KodiAbi
    if (-not $kodiAbi) { $kodiAbi = $abi }
    if (-not $Kit) {
        $Kit = Get-ChildItem -Path $here -Filter "FrogTV-Kodi-Kit-*-$kodiAbi.zip" | Sort-Object { [version](($_.BaseName -replace "^FrogTV-Kodi-Kit-", "") -replace "[^0-9.].*$", "") } | Select-Object -Last 1 -ExpandProperty FullName
    }
    if (-not $Kit -or -not (Test-Path $Kit)) { Write-Warning "FrogTV-Kodi-Kit-*-$kodiAbi.zip is not next to this script: Kodi stays as it is."; return }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead((Resolve-Path $Kit).Path)
    try {
        $entry = $zip.GetEntry("frogtv-kit/kit.json")
        if (-not $entry) { Write-Warning "$(Split-Path -Leaf $Kit) is not a FrogTV Kodi kit (no frogtv-kit/kit.json)."; return }
        $reader = New-Object IO.StreamReader($entry.Open())
        $info = $reader.ReadToEnd() | ConvertFrom-Json
        $reader.Close()
    } finally {
        $zip.Dispose()
    }
    if ($info.abi -ne $kodiAbi) { Write-Warning "$(Split-Path -Leaf $Kit) is for $($info.abi), but Kodi on this box runs as $kodiAbi."; return }
    $channelName = $Channel
    if (-not $channelName -and $info.channel) { $channelName = $channelNames[$info.channel] }
    if (-not $channelName) { $channelName = $channelNames[$info.list.channel] }   # kits before 24 December
    if (-not $channelName) { $channelName = "stable" }
    $script:kitChannel = $channelName
    $channelFolder = $channelFolders[$channelName]

    if ($StartFresh) {
        Write-Host "Clearing Kodi's data, so FrogTV goes in from the start ..."
        if (-not (Clear-Kodi)) { return }
    }
    $started = Get-Date
    $wasRunning = -not (Test-KodiGone)   # a Kodi left running by an earlier run may still be busy with that run's work
    # Kodi's first start unpacks Kodi itself ("Preparing for first run"): about a minute on a box, far longer on a
    # box still busy with its own first start (a freshly wiped Google TV emulator took over five minutes)
    Write-Host "Starting Kodi (up to ten minutes the first time: it unpacks itself) ..."
    $notUp = "Kodi did not come up within ten minutes. Open Kodi once on the TV, wait for its home screen, then run this again."
    if (-not (Start-Kodi 600 -NoHome)) { Write-Warning $notUp; return }
    # A Kodi that was running already may still be unpacking the kit an earlier, cut-off run handed it. Asked about
    # its screens while it does that, Kodi holds every later question back until the unpacking is done. Its kit
    # markers it lists at any time, so those are read first, and such a Kodi is not asked for its home screen.
    $marks = $null
    if ($wasRunning) { $marks = Get-KitMarks }
    $unpacking = $wasRunning -and $null -ne $marks -and ($marks -contains "started") -and
        (@($marks | Where-Object { $_ -like "kit-*.json" -or $_ -like "done-*" }).Count -eq 0)
    if (-not $unpacking) {
        Wait-KodiHome 60 | Out-Null   # a minute for its home screen, then the work goes on (see Start-Kodi)
        $marks = Get-KitMarks
    }
    Write-Host "Kodi is up ($([int]((Get-Date) - $started).TotalSeconds) s)."
    if ($null -eq $marks) {
        Write-Warning "Kodi does not answer on its control port. In Kodi: Settings > Services > Control, 'Allow remote control from applications on this system' on; then run this again."
        return
    }

    # A Kodi that was used before keeps its own settings unless -ReplaceKodiSettings
    $complete = @($marks | Where-Object { $_ -like "done-*" }).Count -gt 0
    $partial = $marks -contains "started"
    if ($complete -and -not $ReplaceKodiSettings) {
        $had = @($marks | Where-Object { $_ -match "^kit-([0-9.]+)\.json$" } | ForEach-Object { [version]($_ -replace "^kit-|\.json$", "") } | Sort-Object)
        if ($had.Count -and $had[-1] -lt [version]"0.1.2") {
            Write-Warning "This box has FrogTV from a package before 24 December (kit $($had[-1])), which does not update itself on Android. To put this package in from the start, run the same command again with -StartFresh at the end. Sign-ins made in FrogTV's apps are then asked for again."
        } else {
            Write-Host "Kodi already has the FrogTV kit; FrogTV Updates keeps it current. (-StartFresh starts Kodi from the beginning with this kit.)"
        }
        Invoke-Box @("input", "keyevent", "KEYCODE_HOME") -AllowFail | Out-Null   # back to the FrogTV home
        return
    }
    $state = "unused"
    if (-not $complete -and -not $partial) {
        $state = Get-KodiState
        if ($state -eq "silent") {
            Write-Warning "Kodi is up but too busy to answer just now, so the FrogTV kit was not put in yet. Wait a minute, then run this again."
            return
        }
        if ($state -eq "broken") {
            # nothing of the owner's can be in a library that never worked, and the rest of this Kodi is stock
            Write-Host "Kodi was closed in the middle of its first start, which left its film library half-made. Clearing Kodi's data and starting it afresh ..."
            if (-not (Clear-Kodi)) { return }
            $started = Get-Date
            if (-not (Start-Kodi 600)) { Write-Warning "Kodi did not come back within ten minutes. Open Kodi once on the TV, wait for its home screen, then run this again."; return }
            Write-Host "Kodi is up again ($([int]((Get-Date) - $started).TotalSeconds) s)."
            $marks = @()
            $state = Get-KodiState
            if ($state -ne "unused") {
                Write-Warning "Kodi's film library is still not right after a fresh start, so the FrogTV kit was not put in. On the box: Settings > Apps > See all apps > Kodi > Clear data, then run this again."
                return
            }
            Write-Host "Checked: Kodi's film library answers now."
        }
    }
    if ($complete -or (-not $partial -and $state -ne "unused")) {
        if (-not $ReplaceKodiSettings) {
            Write-Warning "Kodi on this box already has its own settings, so the FrogTV kit was not put in. Run again with -ReplaceKodiSettings to replace them."
            return
        }
        if ((Invoke-Box @("ls", "-d", $kodiHome) -AllowFail) -match "denied") {
            Write-Warning "This Android keeps the PC out of Kodi's folder, so Kodi's old settings cannot be set aside. To start Kodi afresh: on the box, Settings > Apps > (See all apps) > Kodi > Clear data (this deletes Kodi's settings and add-ons), then run this again."
            return
        }
        $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
        Stop-Kodi
        Invoke-Box @("mv", $kodiHome, "$kodiHome-before-frogtv-$stamp") | Out-Null
        Write-Host "Kodi's old settings are kept on the box in $kodiHome-before-frogtv-$stamp"
        $started = Get-Date
        Write-Host "Starting Kodi afresh ..."
        if (-not (Start-Kodi 600)) { Write-Warning "Kodi did not come back within ten minutes. Open Kodi once on the TV, then run this again."; return }
        $marks = @()
        $partial = $false
    } elseif ($partial) {
        Write-Host "An earlier set-up stopped halfway in Kodi: carrying on from there."
        if ($wasRunning -and ($marks -notcontains "kit-$($info.kit).json")) {
            # Kodi goes on unpacking by itself after the PC's side has stopped. Handed the kit again now, it would
            # unpack it a second time after the first, and be too busy to answer the steps that follow. So wait
            # while its markers keep coming; the kit is handed over again once nothing has moved for two minutes.
            Write-Host "  Kodi may still be unpacking the kit from before: watching it (it gets the kit again if nothing moves for two minutes) ..."
            $seen = @($marks).Count
            $news = Get-Date
            while (((Get-Date) - $news).TotalSeconds -lt 120) {
                Start-Sleep -Seconds 5
                $now = Get-KitMarks
                Watch-KodiSilence $now
                if ($null -eq $now) { continue }
                $marks = $now
                if ($now -contains "kit-$($info.kit).json") { Write-Host "  Kodi has finished unpacking the kit by itself."; break }
                if (@($now).Count -gt $seen) { $seen = @($now).Count; $news = Get-Date }
            }
        }
    }

    $drop = "$dropFolder/frogtv-kit.zip"
    $dropSettings = "$dropFolder/frogtv-settings.zip"
    $tmpSettings = Join-Path ([IO.Path]::GetTempPath()) "frogtv-settings-$PID.zip"   # this run's own: two set-ups can run on one PC
    Invoke-Box @("mkdir", "-p", $dropFolder) -AllowFail | Out-Null
    try {
        if ($marks -notcontains "kit-$($info.kit).json") {
            Write-Host "Handing Kodi the FrogTV kit $($info.kit) ($($info.abi), $(@($info.addons.PSObject.Properties).Count) add-ons) ..."
            Invoke-Adb @("-s", $device, "push", $Kit, $drop) | Out-Null
            $before = $marks
            $unpackStart = Get-Date
            Send-KodiCommand "Extract($drop,special://home/)"
            $until = (Get-Date).AddMinutes(15)
            $done = $false
            $shown = @()
            while ((Get-Date) -lt $until) {
                Start-Sleep -Seconds 5
                $now = Get-KitMarks
                Watch-KodiSilence $now
                if ($null -eq $now) { continue }   # Kodi is busy: ask again
                if ($now -contains "kit-$($info.kit).json") { $done = $true; break }
                foreach ($part in @(25, 50, 75)) {
                    if (($now -contains "unpacked-$part") -and ($before -notcontains "unpacked-$part") -and ($shown -notcontains $part)) {
                        Write-Host "  Kodi is unpacking the kit: $part% ($([int]((Get-Date) - $unpackStart).TotalSeconds) s)"
                        $shown += $part
                    }
                }
                if (-not $partial -and ($now -notcontains "started") -and ((Get-Date) - $unpackStart).TotalSeconds -gt 40) {
                    Write-Warning "Kodi did not start unpacking the kit. Is 'Allow remote control from applications on this system' on in Kodi's settings (Services > Control)?"
                    return
                }
            }
            if (-not $done) { Write-Warning "Kodi did not finish unpacking the kit in 15 minutes."; return }
            Write-Host "Checked: Kodi unpacked the kit ($([int]((Get-Date) - $unpackStart).TotalSeconds) s)."
            Start-Sleep -Seconds 2
        }
        if (-not (Wait-KodiFree 900)) {
            Write-Warning "Kodi is still busy with an earlier step, so the kit's add-ons were not switched on yet. Wait a few minutes, then run this again. It carries on from here."
            return
        }
        Write-Host "Switching the kit's add-ons on ..."
        Send-KodiCommand "UpdateLocalAddons"
        $known = $false
        for ($i = 0; $i -lt 40; $i++) {
            Start-Sleep -Seconds 3
            $r = Invoke-Kodi "Addons.GetAddonDetails" @{ addonid = "skin.frogtv"; properties = @("version") }
            Watch-KodiSilence $r
            if ($r -and $r.result.addon) { $known = $true; break }
        }
        if (-not $known) { Write-Warning "Kodi did not take the kit's add-ons in."; return }
        $failed = @()
        foreach ($id in @($info.enable)) {
            $r = Invoke-Kodi "Addons.SetAddonEnabled" @{ addonid = $id; enabled = $true } 20
            if (-not ($r -and $r.result -eq "OK")) { $failed += $id }
        }
        if ($failed.Count) { Write-Warning "Kodi did not switch on: $($failed -join ', ')" }

        # the FrogTV look and wording, and FrogTV Updates on the chosen channel
        $settings = "<settings version=`"2`">`n    <setting id=`"automatic`">true</setting>`n    <setting id=`"channel`">$channelFolder</setting>`n</settings>`n"
        $mark = "done-" + (Get-Date -Format "yyyyMMddHHmmss")
        New-SettingsZip $tmpSettings $Kit $settings $mark
        Invoke-Adb @("-s", $device, "push", $tmpSettings, $dropSettings) | Out-Null
        Send-KodiCommand "Extract($dropSettings,special://home/)"
        $took = $false
        for ($i = 0; $i -lt 30; $i++) {
            Start-Sleep -Seconds 2
            $now = Get-KitMarks
            Watch-KodiSilence $now
            if ($now -and ($now -contains $mark)) { $took = $true; break }
        }
        if (-not $took) { Write-Warning "Kodi did not take the FrogTV look in."; return }
        Stop-Kodi
    } finally {
        if (Test-Path $tmpSettings) { Remove-Item -Force $tmpSettings }
        Invoke-Box @("rm", "-f", $drop, $dropSettings) -AllowFail | Out-Null
    }

    Write-Host "Starting Kodi as FrogTV ..."
    $started = Get-Date
    if (-not (Start-Kodi 300)) { Write-Warning "Kodi did not come back within five minutes. Open it once on the TV, then run this with -Action status."; return }
    Write-Host "Kodi is up as FrogTV ($([int]((Get-Date) - $started).TotalSeconds) s)."
    $asked = Close-KodiQuestions @()
    foreach ($q in $asked) { Write-Host "  Answered No to Kodi's question: $q" }
    $skin = Invoke-Kodi "Settings.GetSettingValue" @{ setting = "lookandfeel.skin" }
    if ($skin -and $skin.result.value -eq "skin.frogtv") { Write-Host "Checked: Kodi shows the FrogTV look." }
    else { Write-Warning "Kodi did not take the FrogTV look ($($skin.result.value))." }
    $on = Invoke-Kodi "Addons.GetAddons" @{ enabled = $true } 10
    $have = @()
    if ($on -and $on.result.addons) { $have = @($on.result.addons | ForEach-Object { $_.addonid }) }
    $missing = @($info.enable | Where-Object { $have -notcontains $_ })
    $kept = Invoke-Kodi "Files.GetFileDetails" @{ file = "special://profile/addon_data/service.frogtv.update/settings.xml"; media = "files"; properties = @("size") }
    $channelKept = $kept -and $kept.result -and ([long]$kept.result.filedetails.size -eq [Text.Encoding]::UTF8.GetByteCount($settings))
    $script:kitDone = $missing.Count -eq 0 -and $channelKept
    if ($script:kitDone) { Write-Host "Checked: Frogflix, Live TV, News, Requests and FrogTV Updates are switched on (update channel $channelName)." }
    elseif ($missing.Count) { Write-Warning "Kodi did not switch on: $($missing -join ', ')" }
    else { Write-Warning "FrogTV Updates did not keep its settings (update channel $channelName)." }
    # back to FrogTV: the launcher now sees Kodi's apps and shows their tiles
    Invoke-Box @("input", "keyevent", "KEYCODE_HOME") -AllowFail | Out-Null
    $script:signIn = $have -contains "plugin.video.frogflix"   # said at the very end: until then the remote stays alone
}

function Show-Status {
    $installed = Get-Packages ""
    # Kodi is asked before anything else. Google TV (Android 14) holds an app still about ten seconds after it
    # leaves the screen, and the install has just sent the box back to the FrogTV home.
    $kit = ""
    if ($installed -contains $kodi) {
        $kit = "not running (open Kodi or a FrogTV app on the TV to see its FrogTV kit)"
        $marks = Get-KitMarks
        if ($null -ne $marks) {
            $kit = "no FrogTV kit"
            $name = @($marks | Where-Object { $_ -match "^kit-.+\.json$" }) | Select-Object -First 1
            if ($name -match "^kit-(.+)\.json$") {
                $kit = "FrogTV kit $($Matches[1])"
                if (-not (@($marks | Where-Object { $_ -like "done-*" }).Count)) { $kit += " (set-up not finished: run install again)" }
            }
            $k = Invoke-Kodi "Addons.GetAddonDetails" @{ addonid = "skin.frogtv"; properties = @("version") }
            if ($k -and $k.result.addon) { $kit += ", FrogTV look $($k.result.addon.version)" }
        } elseif (-not (Test-KodiGone)) {
            $kit = "paused in the background (the box holds apps still while they are not on screen: open a FrogTV app on the TV, then ask again)"
        }
    }
    $off = Get-Packages "-d"
    $boxInfo = Get-BoxProfile $installed
    Write-Host ""
    Write-Host "Box:             $($boxInfo.Name), $($boxInfo.Kind) $(Get-Prop 'ro.build.version.release') ($(Get-Abi)) at $device"
    if ($installed -contains $launcher) { Write-Host "FrogTV launcher: installed ($(Get-AppVersion $launcher))" }
    else { Write-Host "FrogTV launcher: not installed" }
    $homeApp = Get-HomeApp
    Write-Host "Home app:        $homeApp"
    $role = Get-HomeRole
    if ($role -and $homeApp -notmatch "^$([regex]::Escape($role))/") {
        Write-Host "                 (Android's home setting still names ${role}: run this again with -Action undo or install)"
    }
    foreach ($p in ($stockHomes + $extras)) {
        if ($installed -contains $p) {
            $state = "on"
            if ($off -contains $p) { $state = "off" }
            Write-Host ("  {0,-42} {1}" -f $p, $state)
        }
    }
    if ($installed -contains $kodi) {
        # (read through Kodi itself, above: Android 11 keeps the PC's shell out of Kodi's folder)
        Write-Host "Kodi:            $(Get-AppVersion $kodi) ($(Get-KodiAbi)), $kit"
    } else {
        Write-Host "Kodi:            not installed"
    }
    if ($installed -contains "dnsfilter.android") { Write-Host "Ad blocker:      personalDNSfilter installed" }
    $dns = Invoke-Box @("settings", "get", "global", "private_dns_mode") -AllowFail
    Write-Host "Private DNS:     $dns"
    Write-Host ""
}

# ---------------------------------------------------------------- does the box update itself?

function Get-UpdateList([string]$Folder) {
    # The channel's list, only to compare version numbers. (The box itself takes a list only with FrogTV's signature.)
    $oldProgress = $ProgressPreference
    $ProgressPreference = "SilentlyContinue"
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        foreach ($source in $updateSources) {
            try {
                $text = (Invoke-WebRequest -Uri "$source/$Folder/index.json" -UseBasicParsing -TimeoutSec 20).Content
                if ($text -is [byte[]]) { $text = [Text.Encoding]::UTF8.GetString($text) }
                $list = $text | ConvertFrom-Json
                if ($list.addons) { return $list }
            } catch { }
        }
    } finally { $ProgressPreference = $oldProgress }
    return $null
}

function Compare-AddonVersion([string]$A, [string]$B) {
    # -1, 0 or 1, the way Kodi orders add-on versions (Debian's rule): digits by their value, "~" before the end and
    # before everything else, letters before other signs. So 1.2.1+matrix.4 is newer than 1.2.1, and 8.0.0~beta20 is
    # older than 8.0.0.
    $i = 0; $j = 0
    while ($i -lt $A.Length -or $j -lt $B.Length) {
        while (($i -lt $A.Length -and -not [char]::IsDigit($A[$i])) -or ($j -lt $B.Length -and -not [char]::IsDigit($B[$j]))) {
            $oa = 0; $ob = 0
            if ($i -lt $A.Length -and -not [char]::IsDigit($A[$i])) {
                $c = $A[$i]; $i++
                if ($c -eq [char]'~') { $oa = -1 } elseif ([char]::IsLetter($c)) { $oa = [int]$c } else { $oa = [int]$c + 256 }
            }
            if ($j -lt $B.Length -and -not [char]::IsDigit($B[$j])) {
                $c = $B[$j]; $j++
                if ($c -eq [char]'~') { $ob = -1 } elseif ([char]::IsLetter($c)) { $ob = [int]$c } else { $ob = [int]$c + 256 }
            }
            if ($oa -lt $ob) { return -1 }
            if ($oa -gt $ob) { return 1 }
        }
        $na = ""; while ($i -lt $A.Length -and [char]::IsDigit($A[$i])) { $na += $A[$i]; $i++ }
        $nb = ""; while ($j -lt $B.Length -and [char]::IsDigit($B[$j])) { $nb += $B[$j]; $j++ }
        $na = $na.TrimStart("0"); $nb = $nb.TrimStart("0")
        if ($na.Length -lt $nb.Length) { return -1 }
        if ($na.Length -gt $nb.Length) { return 1 }
        $c = [string]::CompareOrdinal($na, $nb)
        if ($c -lt 0) { return -1 }
        if ($c -gt 0) { return 1 }
    }
    return 0
}

function Get-Behind($List) {
    # FrogTV's apps on the box that are older than the list's (Behind) or newer (Ahead), by id; $null when Kodi does
    # not answer. Only an older one is something to wait for: the box never takes an older version from its channel,
    # and Kodi's own add-on library raises a few shared parts by itself (on a real onn. the QR code part stood at
    # 1.2.1+matrix.4 against the list's 1.2.1, and "not the same" had the update watch wait for nothing).
    $r = Invoke-Kodi "Addons.GetAddons" @{ properties = @("name", "version") } 10
    if (-not ($r -and $r.result.addons)) { return $null }
    $there = @{}
    foreach ($a in $r.result.addons) { $there[$a.addonid] = $a }
    $behind = @{}; $ahead = @{}
    foreach ($entry in $List.addons) {
        $a = $there[$entry.id]
        if (-not $a) { continue }
        $order = Compare-AddonVersion "$($a.version)" "$($entry.version)"
        if ($order -lt 0) { $behind[$entry.id] = @{ Name = $a.name; Have = $a.version; Want = $entry.version } }
        elseif ($order -gt 0) { $ahead[$entry.id] = @{ Name = $a.name; Have = $a.version; Want = $entry.version } }
    }
    return @{ Behind = $behind; Ahead = $ahead; There = $there }
}

function Watch-Updates([string]$ChannelName, [int]$Minutes) {
    # Nothing is pushed to the box here and nothing is pressed: FrogTV Updates on the box finds, checks and installs
    # the newer apps, exactly as it does for the rest of the box's life. This only looks at the versions meanwhile.
    $list = Get-UpdateList $channelFolders[$ChannelName]
    if (-not $list) {
        Write-Warning "This PC could not read FrogTV's update list, so the update check was left out. Run this again later with -Action updates."
        return
    }
    $now = $null
    for ($i = 0; $i -lt 10 -and -not $now; $i++) { $now = Get-Behind $list; if (-not $now) { Start-Sleep -Seconds 3 } }
    if (-not $now) {
        Write-Warning "Kodi does not answer, so the update check was left out. Open Frogflix on the TV, press Home, then run this again with -Action updates."
        return
    }
    $day = "$($list.published)"
    if ($list.published -is [datetime]) { $day = $list.published.ToString("yyyy-MM-dd") }   # PowerShell 7 reads it as a date
    elseif ($day -match "^\d{4}-\d\d-\d\d") { $day = $Matches[0] }
    if (-not $now.Behind.Count) {
        Write-Host "Updates: every FrogTV app on this box is the newest one on $ChannelName (list $($list.serial), $day)."
        return
    }
    Write-Host ""
    Write-Host "Updates: $ChannelName (list $($list.serial), $day) has newer versions than this box:"
    foreach ($id in @($now.Behind.Keys | Sort-Object)) { $b = $now.Behind[$id]; Write-Host "  $($b.Name): $($b.Have) -> $($b.Want)" }
    Write-Host "Now watch the box update automatically. Leave the remote alone: FrogTV looks for updates a few minutes after it"
    Write-Host "starts, and installs them once nobody has used it for three minutes. (Ctrl+C ends the watching, not the update.)"
    $before = $now.Behind
    $done = @{}
    $start = Get-Date
    $told = 0
    while (((Get-Date) - $start).TotalMinutes -lt $Minutes) {
        Start-Sleep -Seconds 10
        $now = Get-Behind $list
        $passed = ((Get-Date) - $start).TotalMinutes
        if ($now) {
            foreach ($id in @($before.Keys | Sort-Object)) {
                # an app that is just being replaced is missing from Kodi's list for a moment: not done yet
                if ($done[$id] -or $now.Behind[$id] -or -not $now.There[$id]) { continue }
                $done[$id] = $true
                Write-Host ("  {0:0.0} min: the box updated {1} automatically ({2} -> {3})" -f $passed, $before[$id].Name, $before[$id].Have, $before[$id].Want)
            }
            if ($done.Count -eq $before.Count) {
                Write-Host "Checked: automatic updates work on this box. Every FrogTV app is now the newest one on $ChannelName."
                return
            }
        }
        if ([math]::Floor($passed / 5) -gt $told) {
            $told = [math]::Floor($passed / 5)
            if (-not $now -and (Test-KodiGone)) { Write-Host "  Kodi is not running. Open Frogflix on the TV, then press Home." }
            elseif (-not $now) { Write-Host "  the box holds Kodi still while it is not on the screen. Open Frogflix on the TV and leave it there." }
            else { Write-Host ("  still waiting ({0:0} min, {1} of {2} done) ..." -f $passed, $done.Count, $before.Count) }
        }
    }
    Write-Warning "The box did not update automatically within $Minutes minutes ($($done.Count) of $($before.Count) done). Run this again with -Action updates; if that ends the same way, it needs a look before the box is given away."
}

function Get-BoxChannel {
    # the channel FrogTV Updates on the box says it follows
    $r = Invoke-Kodi "XBMC.GetInfoLabels" @{ labels = @("Window(home).Property(frogtv.update.channel)") } 10
    if ($r -and $r.result) { return $channelNames["$($r.result.'Window(home).Property(frogtv.update.channel)')"] }
    return $null
}

# ---------------------------------------------------------------- the box test (-Action test)
# Presses every tile of the FrogTV home screen the way a remote does, times what opens, takes a picture of it, goes
# back, and reads the box's numbers and logs. It installs nothing and changes no setting; Kodi is stopped once (to time
# a first start) and a silent five-second video is played. A tile is a button, though: the first run on a real onn.
# pressed the tile of an app that Android had put away to save space ("archived"), and Google Play downloaded the app
# again. Such tiles are found first and left alone (Get-ArchivedApp). Everything lands in a folder next to this
# script, and in one zip.

$script:t = @{ Folder = ""; Screens = ""; Logs = ""; Shot = 0; Rows = (New-Object System.Collections.ArrayList); Data = @{}; Started = (Get-Date); Cmd = 0 }
$kodiHomeWindow = 10000
$testNames = @{   # FrogTV's apps inside Kodi that may have no tile on the first page: opened directly when no tile did
    "plugin.video.frogflix" = "Frogflix"; "script.frogtv.livetv" = "Live TV"; "plugin.video.frogtv.news" = "News"
    "script.frogtv.requests" = "Requests"; "script.frogtv.jellyfin" = "Jellyfin"; "script.frogtv.emby" = "Emby"
    "script.frogtv.search" = "Search"; "script.frogtv.photos" = "Photos"; "script.frogtv.usb" = "USB drive"
    "script.frogtv.sleeptimer" = "Sleep timer"; "script.frogtv.help" = "Help"; "plugin.video.youtube" = "YouTube"
    "plugin.video.twitch" = "Twitch"; "plugin.video.kick" = "Kick"
}

$tileApps = @{   # a tile's name (letters and digits only) and the Android apps it can open, best first, as Catalog.java has them
    "youtube" = @("com.teamsmart.videomanager.tv", "com.liskovsoft.smarttubetv.beta", "com.google.android.youtube.tv")
    "livetv" = @("ar.tvplayer.tv", "com.google.android.tv"); "remotedesktop" = @("com.limelight")
    "kick" = @("com.kick.mobile"); "twitch" = @("tv.twitch.android.app", "com.fgl27.twitch")
    "spotify" = @("com.spotify.tv.android"); "jellyfin" = @("org.jellyfin.androidtv"); "emby" = @("tv.emby.embyatv")
    "primevideo" = @("com.amazon.amazonvideo.livingroom"); "frogflix" = @("com.plexapp.android")
    "retrogames" = @("com.retroarch.aarch64", "com.retroarch", "com.retroarch.ra32")
    "webbrowser" = @("org.mozilla.firefox", "org.mozilla.tv.firefox", "com.android.chrome")
    "netflix" = @("com.netflix.ninja"); "disney" = @("com.disney.disneyplus"); "max" = @("com.wbd.stream")
    "hbomax" = @("com.wbd.stream"); "hulu" = @("com.hulu.livingroomplus"); "appletv" = @("com.apple.atve.androidtv.appletv")
    "paramount" = @("com.cbs.ott"); "peacock" = @("com.peacocktv.peacockandroid"); "peacocktv" = @("com.peacocktv.peacockandroid")
    "kodi" = @("org.xbmc.kodi"); "addapps" = @("com.android.vending")
}

function Get-ArchivedApps {
    # Apps that Android put away to save space: the app's data stays, its program is gone, and what is left answers a
    # press on the tile by having Google Play download the program again. That stand-in is what the box names as the
    # app's start page.
    $found = @()
    foreach ($kind in @("android.intent.category.LEANBACK_LAUNCHER", "android.intent.category.LAUNCHER")) {
        $q = Get-BoxText "cmd package query-activities --brief -a android.intent.action.MAIN -c $kind 2>/dev/null | grep -i 'android\.archive\.'"
        foreach ($line in ($q -split "`r?`n")) {
            if ($line -match "^\s*([A-Za-z0-9_.]+)/" -and $found -notcontains $Matches[1]) { $found += $Matches[1] }
        }
    }
    return $found
}

function Get-ArchivedApp([string]$TileName, [string[]]$Archived, [string[]]$Installed) {
    # the put-away app that this tile would wake, or ""
    if (-not $Archived -or -not $Archived.Count) { return "" }
    $key = ($TileName.ToLower() -replace "[^a-z0-9]", "")
    if ($tileApps.ContainsKey($key)) {
        # the tile opens the first of its apps that is on the box
        foreach ($app in $tileApps[$key]) {
            if ($Installed -contains $app) { if ($Archived -contains $app) { return $app } else { return "" } }
        }
        return ""
    }
    # a tile of an app the home screen has no name for: the app's own name, which its address usually holds
    if ($key.Length -ge 4) { foreach ($app in $Archived) { if (($app.ToLower() -replace "[^a-z0-9]", "").Contains($key)) { return $app } } }
    return ""
}

function Add-Row([string]$Area, [string]$Name, [string]$Result, [string]$Value = "", [string]$Note = "") {
    # Result: ok, look (worth a look), fail, info (a number or a fact, no verdict)
    [void]$script:t.Rows.Add([ordered]@{ area = $Area; name = $Name; result = $Result; value = $Value; note = $Note })
    $marks = @{ ok = "OK  "; look = "LOOK"; fail = "FAIL"; info = "    " }
    $line = "  $($marks[$Result])  $Name"
    if ($Value) { $line += ": $Value" }
    if ($Note) { $line += "  ($Note)" }
    Write-Host $line
}

function Invoke-Check([string]$Area, [string]$Name, [scriptblock]$Body) {
    # one check failing in itself (an answer in a shape nobody expected) must not end the whole test
    try { & $Body } catch { Add-Row $Area $Name "look" "" "this check itself did not work: $($_.Exception.Message)" }
}

function Get-BoxText([string]$Command) {
    # one line for the box's shell; adb's own complaints count as no answer
    $r = Invoke-Box @($Command) -AllowFail
    if ("$r" -match $lostWords) { return "" }
    return "$r"
}

function Get-Median([double[]]$Values) {
    $s = @($Values | Sort-Object)
    if (-not $s.Count) { return 0 }
    return $s[[int][math]::Floor(($s.Count - 1) / 2)]
}

function Format-Seconds([double]$Seconds) { return ("{0:0.0} s" -f $Seconds) }

function Hide-Secrets([string]$Text) {
    # log lines go into the report: no sign-in tokens, passwords or mail addresses
    $Text = [regex]::Replace($Text, "(?i)\b([a-z_-]*(?:token|password|passwd|secret|api_?key|authorization|cookie|signature))([""']?\s*[=:]\s*[""']?)[^&\s""',}]+", '$1$2***')
    $Text = [regex]::Replace($Text, "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}", "***@***")
    return $Text
}

function Get-Front {
    # the app on the TV's screen right now, as "package/activity" ("" when the box names none)
    $r = Get-BoxText "dumpsys activity activities | grep -E 'ResumedActivity' | head -3"
    if ($r -match "ResumedActivity[:=][^\n]*? ([A-Za-z0-9_.]+/[A-Za-z0-9_.$]+)") { return $Matches[1] }
    return ""
}

function Test-FrontIs([string]$Package) { return ((Get-Front) -like "$Package/*") }

function Send-Key([string]$Keys) { Invoke-Box @("input keyevent $Keys") -AllowFail | Out-Null }

function ConvertTo-SmallJpeg([string]$From, [string]$To) {
    # (a function of its own: where Windows' picture library is missing, PowerShell fails on entering the function
    # that names it, and the caller keeps the PNG)
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
    $img = [System.Drawing.Image]::FromFile($From)
    try {
        $w = $img.Width; $h = $img.Height
        if ($w -gt 1920) { $h = [int]($h * 1920 / $w); $w = 1920 }
        $small = New-Object System.Drawing.Bitmap($img, $w, $h)
        try {
            $codec = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq "image/jpeg" } | Select-Object -First 1
            $quality = New-Object System.Drawing.Imaging.EncoderParameters(1)
            $quality.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter([System.Drawing.Imaging.Encoder]::Quality, [long]80)
            $small.Save($To, $codec, $quality)
        } finally { $small.Dispose() }
    } finally { $img.Dispose() }
}

function Save-Shot([string]$Name) {
    # a picture of the TV's screen into the report (a playing video can show black: Android keeps it off pictures)
    $script:t.Shot++
    $base = "{0:00}-{1}" -f $script:t.Shot, ($Name -replace "[^A-Za-z0-9]+", "-").Trim("-").ToLower()
    $png = Join-Path $script:t.Screens "$base.png"
    Invoke-Box @("screencap", "-p", "/data/local/tmp/frogtv-shot.png") -AllowFail | Out-Null
    Invoke-Adb @("-s", $device, "pull", "/data/local/tmp/frogtv-shot.png", $png) -AllowFail | Out-Null
    if (-not (Test-Path $png)) { return "" }
    try {
        # smaller, so the report can be sent: JPEG, at most 1920 wide (Windows; elsewhere the PNG stays)
        ConvertTo-SmallJpeg $png (Join-Path $script:t.Screens "$base.jpg")
        Remove-Item -Force $png
        return "$base.jpg"
    } catch { return "$base.png" }
}

function Get-Screen {
    # what the FrogTV home screen shows, from Android's own description of it: every named thing with its place
    # (the old file goes first: when Android cannot describe a screen that keeps moving, nothing stale is read)
    $xml = ""
    for ($try = 0; $try -lt 3; $try++) {
        $xml = Get-BoxText "rm -f /data/local/tmp/frogtv-ui.xml; uiautomator dump /data/local/tmp/frogtv-ui.xml >/dev/null 2>&1; cat /data/local/tmp/frogtv-ui.xml 2>/dev/null"
        if ($xml -match "<node ") { break }
        Start-Sleep -Milliseconds 800
    }
    $nodes = @()
    foreach ($m in [regex]::Matches($xml, "<node [^>]*>")) {
        $n = $m.Value
        if ($n -notmatch ' bounds="\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]"') { continue }
        $x = [int]$Matches[1]; $y = [int]$Matches[2]; $x2 = [int]$Matches[3]; $y2 = [int]$Matches[4]
        $name = ""
        if ($n -match ' content-desc="([^"]*)"') { $name = $Matches[1] }
        if (-not $name -and $n -match ' text="([^"]*)"') { $name = $Matches[1] }
        $name = $name.Replace("&amp;", "&").Replace("&apos;", "'").Replace("&quot;", '"')
        $nodes += @{ Name = $name; X = $x; Y = $y; W = $x2 - $x; H = $y2 - $y
            Focused = ($n -match ' focused="true"'); Focusable = ($n -match ' focusable="true"') }
    }
    return $nodes
}

function Test-Tile($Node) {
    # a tile of the grid: named, takes the remote's focus, as tall as a tile and not as wide as the screen (the
    # buttons at the top are flat; a row of Frogflix's is one wide strip)
    return ($Node -and $Node.Focusable -and $Node.Name -and $Node.H -ge $script:t.TileHeight -and $Node.W -lt $script:t.TileWidest)
}

function Get-Focused { return (@(Get-Screen) | Where-Object { $_.Focused -and $_.Name } | Select-Object -First 1) }

function Move-ToTile([int]$Index) {
    # Puts the remote's focus on a tile of the home screen by its place: Home goes to the first tile, then down and
    # right (seven tiles a row, as the home screen lays them out). Returns what has the focus then; $null = no tile.
    for ($try = 0; $try -lt 2; $try++) {
        Send-Key "3"
        Start-Sleep -Milliseconds 900
        $keys = @()
        for ($i = 0; $i -lt [int][math]::Floor($Index / 7); $i++) { $keys += "20" }
        for ($i = 0; $i -lt ($Index % 7); $i++) { $keys += "22" }
        if ($keys.Count) { Send-Key ($keys -join " "); Start-Sleep -Milliseconds 700 }
        $now = Get-Focused
        if (Test-Tile $now) { return $now }
        if ($now) { Send-Key "19" }   # below the tiles (Frogflix's rows): back up, and no tile at this place
        if ($try -eq 0 -and -not $now) { continue }   # the screen was not told: once more
        return $null
    }
    return $null
}

function Get-KodiWindow {
    # Kodi's window in front and whether it shows its "working" circle; $null while Kodi gives no answer (not
    # running, or held still by Android because it is not on the screen)
    $w = Invoke-Kodi "GUI.GetProperties" @{ properties = @("currentwindow") } 1
    if (-not ($w -and $w.result -and $w.result.currentwindow)) { return $null }
    $b = Invoke-Kodi "XBMC.GetInfoBooleans" @{ booleans = @("Window.IsActive(busydialog)", "Window.IsActive(busydialognocancel)") } 1
    $busy = $false
    if ($b -and $b.result) { $busy = [bool]($b.result.'Window.IsActive(busydialog)' -or $b.result.'Window.IsActive(busydialognocancel)') }
    return @{ Id = [int]$w.result.currentwindow.id; Label = "$($w.result.currentwindow.label)"; Busy = $busy }
}

function Wait-Opened([int]$Seconds = 60) {
    # After OK on a tile: what came to the front, and how long it took. Kind: "kodi" (one of FrogTV's pages in Kodi),
    # "app" (another Android app), "home" (the home screen's own page, or nothing), "stuck" (Kodi in front without a page)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $lastId = -1; $stable = 0; $firstAt = 0.0; $front = ""; $lastFront = -10.0; $window = $null
    while ($watch.Elapsed.TotalSeconds -lt $Seconds) {
        $w = Get-KodiWindow
        $askFront = $false
        if ($w -and $w.Id -ne $kodiHomeWindow -and -not $w.Busy) {
            if ($w.Id -eq $lastId) { $stable++ } else { $stable = 1; $lastId = $w.Id; $firstAt = $watch.Elapsed.TotalSeconds }
            $window = $w
            if ($stable -ge 3) { $askFront = $true }
        } else { $stable = 0; $lastId = -1 }
        $at = $watch.Elapsed.TotalSeconds
        if ($askFront -or ($at - $lastFront) -ge 1.0) {
            $front = Get-Front
            $lastFront = $watch.Elapsed.TotalSeconds
            if ($askFront -and $front -like "$kodi/*") { return @{ Kind = "kodi"; Seconds = $firstAt; Window = $window; Front = $front } }
            if ($front -and $front -notlike "$kodi/*" -and $front -notlike "$launcher/*") { return @{ Kind = "app"; Seconds = $at; Front = $front } }
            if ($at -gt 12 -and $front -like "$launcher/*") { return @{ Kind = "home"; Seconds = $at; Front = $front } }
        }
        Start-Sleep -Milliseconds 150
    }
    return @{ Kind = "stuck"; Seconds = $watch.Elapsed.TotalSeconds; Front = $front; Window = (Get-KodiWindow) }
}

function Close-Page([string]$Kind) {
    # Back like a person, until the FrogTV home screen is in front again (another Android app: the Home button, as
    # Back would only ask "leave?" there). Returns the number of Back presses, 0 when Home was needed.
    if ($Kind -eq "kodi" -or $Kind -eq "home") {
        for ($i = 1; $i -le 4; $i++) {
            Send-Key "4"
            Start-Sleep -Milliseconds 1200
            if (Test-FrontIs $launcher) { return $i }
            if ($Kind -eq "home" -and $i -ge 2) { break }
        }
    }
    Send-Key "3"
    Start-Sleep -Milliseconds 1500
    return 0
}

function Get-KodiDialog {
    # a message box of Kodi's in front ("" when none): its words
    $b = Invoke-Kodi "XBMC.GetInfoBooleans" @{ booleans = @("Window.IsActive(okdialog)") } 2
    if (-not ($b -and $b.result.'Window.IsActive(okdialog)')) { return "" }
    $l = Invoke-Kodi "XBMC.GetInfoLabels" @{ labels = @("Control.GetLabel(1)", "Control.GetLabel(9)") } 2
    if (-not ($l -and $l.result)) { return "a message box" }
    return (("$($l.result.'Control.GetLabel(1)') $($l.result.'Control.GetLabel(9)')") -replace "\s+", " ").Trim()
}

function Open-KodiFront([string]$For) {
    # Kodi on the TV's screen and answering. Alone it would hand the screen straight back to the FrogTV home screen
    # (that is its job on these boxes), so it is told first that an app is coming, the way the home screen tells it.
    for ($try = 0; $try -lt 2; $try++) {
        Send-KodiCommand "SetProperty(frogtv.opening,$For,home)"
        Invoke-Box @("am", "start", "-n", "$kodi/.Splash") -AllowFail | Out-Null
        for ($i = 0; $i -lt 120; $i++) {
            if (Get-KodiWindow) {
                # a Kodi that had to start first did not hear the word, and gives the screen back once its home
                # shows: then once more, now that it listens
                Start-Sleep -Milliseconds 800
                if (Test-FrontIs $kodi) { return $true }
                break
            }
            Start-Sleep -Milliseconds 400
            if ($i -eq 20 -and -not (Test-FrontIs $kodi)) { break }
        }
    }
    return [bool](Get-KodiWindow)
}

$logCopy = @'
# FrogTV box test: Kodi copies the end of its own log to the Download folder, for the PC to fetch (Android keeps the
# PC out of Kodi's folder). Sign-in words are blanked here, before anything is written.
import io, os, re
import xbmc, xbmcvfs
OUT = '/sdcard/Download/frogtv-test-log.txt'
MASK = [(re.compile(r'(?i)\b([a-z_-]*(?:token|password|passwd|secret|api_?key|authorization|cookie|signature))(["\']?\s*[=:]\s*["\']?)[^&\s"\',}]+'), r'\1\2***'),
        (re.compile(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'), '***@***')]
def tail(name, limit):
    path = os.path.join(xbmcvfs.translatePath('special://logpath/'), name)
    try:
        with open(path, 'rb') as f:
            f.seek(0, 2)
            size = f.tell()
            f.seek(max(0, size - limit))
            text = f.read().decode('utf-8', 'replace')
    except Exception as e:
        return 'not read: %r\n' % (e,)
    for rx, to in MASK:
        text = rx.sub(to, text)
    return text
try:
    with io.open(OUT, 'w', encoding='utf-8') as out:
        out.write(u'=====OLD\n')
        out.write(tail('kodi.old.log', 400000))
        out.write(u'\n=====NOW\n')
        out.write(tail('kodi.log', 900000))
        out.write(u'\n=====END\n')
except Exception as e:
    xbmc.log('FrogTV box test: the log was not copied: %r' % (e,), xbmc.LOGWARNING)
'@

function Get-KodiLogs {
    # @{ Old = the log of Kodi's run before this test; Now = this run's } or $null. Kodi has to be in front.
    $local = Join-Path ([IO.Path]::GetTempPath()) "frogtv-test-log-$PID.py"
    [IO.File]::WriteAllText($local, ($logCopy -replace "`r", ""), (New-Object Text.UTF8Encoding($false)))
    try {
        Invoke-Box @("rm -f $dropFolder/frogtv-test-log.txt") -AllowFail | Out-Null
        Invoke-Adb @("-s", $device, "push", $local, "$dropFolder/frogtv-test-log.py") -AllowFail | Out-Null
        Send-KodiCommand "RunScript($dropFolder/frogtv-test-log.py)"
        $done = $false
        for ($i = 0; $i -lt 20; $i++) {
            if ((Get-BoxText "tail -c 12 $dropFolder/frogtv-test-log.txt 2>/dev/null") -match "=====END") { $done = $true; break }
            Start-Sleep -Milliseconds 1500
        }
        if (-not $done) { return $null }
        $got = Join-Path ([IO.Path]::GetTempPath()) "frogtv-test-log-$PID.txt"
        Invoke-Adb @("-s", $device, "pull", "$dropFolder/frogtv-test-log.txt", $got) -AllowFail | Out-Null
        if (-not (Test-Path $got)) { return $null }
        $text = [IO.File]::ReadAllText($got, [Text.Encoding]::UTF8)
        Remove-Item -Force $got
        $at = $text.IndexOf("=====NOW")
        if ($at -lt 0) { return $null }
        $old = $text.Substring(0, $at).Replace("=====OLD", "").Trim()
        $now = $text.Substring($at).Replace("=====NOW", "").Replace("=====END", "").Trim()
        return @{ Old = (Hide-Secrets $old); Now = (Hide-Secrets $now) }
    } finally {
        Remove-Item -Force $local -ErrorAction SilentlyContinue
        Invoke-Box @("rm -f $dropFolder/frogtv-test-log.txt $dropFolder/frogtv-test-log.py") -AllowFail | Out-Null
    }
}

function Get-LogTrouble([string]$Text) {
    # Kodi's error lines, and the different kinds among them with how often each came
    $bad = @($Text -split "`r?`n" | Where-Object { $_ -match " (ERROR|FATAL) <" -or $_ -match "Traceback \(most recent|EXCEPTION Thrown" })
    $kinds = @{}
    foreach ($b in $bad) {
        $k = ($b -replace "^\S+ \S+ T:\d+\s+", "") -replace "\d+", "#"
        $k = $k.Substring(0, [math]::Min(170, $k.Length))
        $kinds[$k] = 1 + [int]$kinds[$k]
    }
    $top = @($kinds.Keys | Sort-Object { -$kinds[$_] } | Select-Object -First 25 | ForEach-Object { "$($kinds[$_]) x $_" })
    return @{ Count = $bad.Count; Kinds = $kinds.Count; Top = $top }
}

function Send-KodiCommandQuick([string]$Command) {
    # as Send-KodiCommand, but the box's shell is not waited for: for steps that are timed
    $script:t.Cmd++
    $remote = "/data/local/tmp/frogtv-test-$($script:t.Cmd).bin"
    $action = [byte[]](1) + [Text.Encoding]::UTF8.GetBytes($Command) + [byte[]](0)
    $local = Join-Path ([IO.Path]::GetTempPath()) "frogtv-test-command-$PID.bin"
    [IO.File]::WriteAllBytes($local, (New-KodiPacket 10 $action 0))
    Invoke-Adb @("-s", $device, "push", $local, $remote) -AllowFail | Out-Null
    Remove-Item -Force $local
    Invoke-Box @("nohup sh -c '(cat $remote; sleep 2) | timeout 5 nc -u 127.0.0.1 9777' >/dev/null 2>&1 </dev/null &") -AllowFail | Out-Null
}

function Test-OnePage([string]$Area, [string]$Name, $Opened, [string]$How) {
    # the row, the picture and the way back for something that was just opened
    $note = $How
    $result = "ok"
    $value = ""
    if ($Opened.Kind -eq "kodi") {
        Start-Sleep -Milliseconds 1500   # let the page finish drawing before its picture
        $value = "opened in $(Format-Seconds $Opened.Seconds)"
        if ($Opened.Seconds -gt 8) { $result = "look" }
        $says = Get-KodiDialog
        if ($says) { $result = "look"; $note = ("shows a message: " + $says.Substring(0, [math]::Min(140, $says.Length)) + "; " + $note).Trim(" ;") }
        [void]$script:t.Data.pages.Add([ordered]@{ name = $Name; kind = "kodi"; seconds = [math]::Round($Opened.Seconds, 2); window = $Opened.Window.Id; label = $Opened.Window.Label; how = $How })
    } elseif ($Opened.Kind -eq "app") {
        Start-Sleep -Seconds 4
        $value = "opened $(($Opened.Front -split '/')[0]) in $(Format-Seconds $Opened.Seconds)"
        if ($Opened.Seconds -gt 10) { $result = "look" }
        [void]$script:t.Data.pages.Add([ordered]@{ name = $Name; kind = "app"; seconds = [math]::Round($Opened.Seconds, 2); app = $Opened.Front; how = $How })
    } elseif ($Opened.Kind -eq "home") {
        $result = "info"; $value = "stays on the home screen (a page of its own, or nothing to open)"
        [void]$script:t.Data.pages.Add([ordered]@{ name = $Name; kind = "home"; how = $How })
    } else {
        $result = "fail"; $value = "nothing opened within $([int]$Opened.Seconds) s"
        if ($Opened.Window) { $note = ("Kodi stayed on window $($Opened.Window.Id); " + $note).Trim(" ;") }
        [void]$script:t.Data.pages.Add([ordered]@{ name = $Name; kind = "stuck"; front = $Opened.Front; how = $How })
    }
    $picture = Save-Shot $Name
    $backs = Close-Page $Opened.Kind
    if ($Opened.Kind -eq "kodi") {
        if ($backs -eq 0) { $note = ("left with the Home button (Back 4 x did not reach the home screen); " + $note).Trim(" ;") }
        else { $value += ", Back $backs x to the home screen" }
    }
    if (-not (Test-FrontIs $launcher)) { Send-Key "3"; Start-Sleep -Seconds 2 }
    if ($picture) { if ($note) { $note += "; " }; $note += "picture $picture" }
    Add-Row $Area $Name $result $value $note
}

function Write-TestReport {
    if (-not $script:t.Folder) { return }
    if ($script:linkLost) { Add-Row "After the test" "The test did not finish" "fail" "the PC lost its connection to the box" "what was checked up to there is in the report" }
    $rows = @($script:t.Rows)
    $count = @{ ok = 0; look = 0; fail = 0; info = 0 }
    foreach ($r in $rows) { $count[$r.result]++ }
    $lines = @()
    $lines += "FrogTV box test, $((Get-Date).ToString('yyyy-MM-dd HH:mm')), box $device"
    $lines += "$($count.ok) OK, $($count.look) worth a look, $($count.fail) failed, $($count.info) facts. Took $([int]((Get-Date) - $script:t.Started).TotalMinutes) min."
    $area = ""
    foreach ($r in $rows) {
        if ($r.area -ne $area) { $area = $r.area; $lines += ""; $lines += "== $area" }
        $line = "{0,-5} {1}" -f $r.result.ToUpper().Replace("INFO", ""), $r.name
        if ($r.value) { $line += ": $($r.value)" }
        if ($r.note) { $line += "  ($($r.note))" }
        $lines += $line
    }
    $utf8 = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $script:t.Folder "report.txt"), ($lines -join "`r`n") + "`r`n", $utf8)
    $all = [ordered]@{ format = 1; box = $device; started = $script:t.Started.ToString("s"); counts = $count; rows = $rows; data = $script:t.Data }
    [IO.File]::WriteAllText((Join-Path $script:t.Folder "report.json"), ($all | ConvertTo-Json -Depth 8), $utf8)
    $zip = "$($script:t.Folder).zip"
    try {
        if (Test-Path $zip) { Remove-Item -Force $zip }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::CreateFromDirectory($script:t.Folder, $zip)
    } catch { $zip = "" }
    Write-Host ""
    Write-Host "Box test: $($count.ok) OK, $($count.look) worth a look, $($count.fail) failed."
    if ($zip) {
        Write-Host "The whole report (numbers, pictures of every page, logs) is in one file:"
        Write-Host "  $zip"
        Write-Host "Drag that file into the FrogTV thread, and Claude reads it."
    } else {
        Write-Host "The report is in the folder $($script:t.Folder)"
    }
    $script:t.Folder = ""   # written
}

function Test-Box {
    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $script:t.Folder = Join-Path $here "FrogTV-box-test-$stamp"
    $script:t.Screens = Join-Path $script:t.Folder "pictures"
    $script:t.Logs = Join-Path $script:t.Folder "logs"
    New-Item -ItemType Directory -Force -Path $script:t.Screens, $script:t.Logs | Out-Null
    $script:t.Data = @{ pages = (New-Object System.Collections.ArrayList); addons = @(); settings = @{}; tiles = @(); numbers = @{}; box = [ordered]@{} }
    $script:t.TileHeight = 130; $script:t.TileWidest = 960; $script:t.Enabled = @(); $script:t.KodiLogs = $null
    $utf8 = New-Object Text.UTF8Encoding($false)
    Write-Host "Testing the box. This takes 10 to 15 minutes and uses the TV: leave the remote alone until it says 'Box test:'."
    Write-Host "The test installs nothing and changes no setting. Each tile is pressed once, as with the remote; Kodi is"
    Write-Host "stopped once, and a silent five-second video is played."
    $installed = Get-Packages ""
    $boxInfo = Get-BoxProfile $installed

    # ------------------------------------------------------------ the box
    Write-Host ""
    Write-Host "The box"
    Invoke-Check "The box" "Model" {
        $release = Get-Prop "ro.build.version.release"
        $script:t.Data.box.name = $boxInfo.Name; $script:t.Data.box.names = $boxInfo.Names; $script:t.Data.box.kind = $boxInfo.Kind
        $script:t.Data.box.android = $release; $script:t.Data.box.abi = (Get-Abi)
        $script:t.Data.box.patch = (Get-Prop "ro.build.version.security_patch"); $script:t.Data.box.build = (Get-Prop "ro.build.display.id")
        Add-Row "The box" "Model" "info" "$($boxInfo.Name), $($boxInfo.Kind) $release, apps $(Get-Abi)" "Android security update of $($script:t.Data.box.patch)"
    }
    Invoke-Check "The box" "PC to box connection" {
        $times = @()
        foreach ($i in 1..5) { $w = [Diagnostics.Stopwatch]::StartNew(); Invoke-Box @("true") -AllowFail | Out-Null; $times += $w.Elapsed.TotalMilliseconds }
        $ms = [int](Get-Median $times)
        $script:t.Data.numbers.adb_ms = $ms
        $r = "info"; if ($ms -gt 600) { $r = "look" }
        Add-Row "The box" "PC to box connection" $r "$ms ms a call" "the times below include one such call"
    }
    Invoke-Check "The box" "Free storage" {
        $df = Get-BoxText "df -k /data | tail -1"
        $p = @($df.Trim() -split "\s+")
        if ($p.Count -ge 4 -and $p[3] -match "^\d+$") {
            $free = [math]::Round([double]$p[3] / 1048576, 1); $total = [math]::Round([double]$p[1] / 1048576, 1)
            $script:t.Data.numbers.storage_free_gb = $free
            $r = "ok"; if ($free -lt 1.5) { $r = "look" }
            Add-Row "The box" "Free storage" $r "$free GB of $total GB" ""
        } else { Add-Row "The box" "Free storage" "info" "not told" "" }
    }
    Invoke-Check "The box" "Memory" {
        $m = Get-BoxText "cat /proc/meminfo | head -5"
        $total = 0; $avail = 0
        if ($m -match "MemTotal:\s+(\d+)") { $total = [int]([double]$Matches[1] / 1024) }
        if ($m -match "MemAvailable:\s+(\d+)") { $avail = [int]([double]$Matches[1] / 1024) }
        $script:t.Data.numbers.memory_total_mb = $total; $script:t.Data.numbers.memory_free_mb = $avail
        $r = "ok"; if ($avail -lt 300) { $r = "look" }
        Add-Row "The box" "Memory" $r "$avail MB free of $total MB" ""
    }
    Invoke-Check "The box" "Network" {
        $w = Get-BoxText "dumpsys wifi | grep -m1 'mWifiInfo'"
        $via = "cable (or Wi-Fi details not told)"
        $r = "info"
        if ($w -match "RSSI: (-?\d+)") {
            $rssi = [int]$Matches[1]
            if ($rssi -gt -100 -and $rssi -lt 0) {
                $speed = ""; if ($w -match "Link speed: (\d+)") { $speed = ", $($Matches[1]) Mbps" }
                $band = ""; if ($w -match "Frequency: (\d+)") { if ([int]$Matches[1] -gt 4000) { $band = ", 5 GHz" } else { $band = ", 2.4 GHz" } }
                $via = "Wi-Fi, signal $rssi dBm$speed$band"
                $script:t.Data.numbers.wifi_rssi = $rssi
                $r = "ok"; if ($rssi -lt -70) { $r = "look" }
            }
        }
        $note = ""
        if ($r -eq "look") { $note = "weak signal: videos can stutter, and the PC can lose the box during set-up" }
        Add-Row "The box" "Network" $r $via $note
        $p = Get-BoxText "ping -c 4 -W 2 updates.frogtv.app | tail -2"
        if ($p -match "= [\d.]+/([\d.]+)/") {
            $ms = [int][double]$Matches[1]
            $loss = ""; if ($p -match "(\d+)% packet loss") { $loss = $Matches[1] }
            $script:t.Data.numbers.internet_ms = $ms
            $r = "ok"; if ($ms -gt 150 -or ($loss -and [int]$loss -gt 0)) { $r = "look" }
            Add-Row "The box" "Internet" $r "FrogTV's update address answers in $ms ms" $(if ($loss -and [int]$loss -gt 0) { "$loss% of the tries got no answer" } else { "" })
        } else { Add-Row "The box" "Internet" "look" "FrogTV's update address did not answer the box" "" }
    }
    Invoke-Check "The box" "Picture" {
        $size = Get-BoxText "wm size"
        $d = Get-BoxText "dumpsys display | grep -o -i -E 'supportedHdrTypes=[^]]*]' | sort -u | head -6"
        $hdr = @()
        $kinds = @{ "1" = "Dolby Vision"; "2" = "HDR10"; "3" = "HLG"; "4" = "HDR10+" }
        foreach ($m in [regex]::Matches($d, "upportedHdrTypes=\[([0-9, ]*)\]")) {
            foreach ($k in ($m.Groups[1].Value -split ",")) { if ($kinds[$k.Trim()] -and $hdr -notcontains $kinds[$k.Trim()]) { $hdr += $kinds[$k.Trim()] } }
        }
        $script:t.Data.box.hdr_as_the_box_says = ($d.Trim() -replace "\s+", " ")
        $px = ""; if ($size -match "(\d+x\d+)") { $px = $Matches[1] }
        $script:t.Data.box.screen = $px; $script:t.Data.box.hdr = $hdr
        $r = "info"; $note = ""
        if (-not $hdr.Count) { $note = "the box names no HDR kind for this TV or this HDMI port" }
        Add-Row "The box" "Picture" $r "menus drawn at $px; HDR kinds the TV takes: $(if ($hdr.Count) { $hdr -join ', ' } else { 'none told' })" $note
    }
    Invoke-Check "The box" "Clock" {
        $boxNow = Get-BoxText "date +%s"
        if ($boxNow.Trim() -match "^\d+$") {
            $pcNow = [int64]([DateTime]::UtcNow - [DateTime]'1970-01-01').TotalSeconds
            $off = [math]::Abs($pcNow - [int64]$boxNow.Trim())
            $r = "ok"; if ($off -gt 120) { $r = "look" }
            $zone = Get-Prop "persist.sys.timezone"
            $script:t.Data.box.timezone = $zone
            Add-Row "The box" "Clock" $r "$off s from this PC's clock$(if ($zone) { ", time zone $zone" })" ""
        }
    }
    Invoke-Check "The box" "Private DNS" {
        $mode = (Get-BoxText "settings get global private_dns_mode").Trim()
        $name = (Get-BoxText "settings get global private_dns_specifier").Trim()
        $script:t.Data.box.private_dns = "$mode $name".Trim()
        if ($mode -eq "hostname" -and $name -and $name -ne "null") { Add-Row "The box" "Ad and tracker blocking" "ok" "Private DNS $name" "" }
        else { Add-Row "The box" "Ad and tracker blocking" "info" "no Private DNS set on the box" "the Ugoos blocks ads with FrogTV Shield; on Android that is Private DNS or -AdBlock" }
    }
    Add-Row "The box" "Debugging" "info" "on (this test needs it)" "switch it off on the box when all testing is done"

    # ------------------------------------------------------------ the home screen
    Write-Host ""
    Write-Host "The FrogTV home screen"
    Send-Key "224"   # wake the screen
    # Android's crash list as it is before the test clears Android's log (to time the home screen's start)
    [IO.File]::WriteAllText((Join-Path $script:t.Logs "android-crashes-before-the-test.txt"), (Hide-Secrets (Get-BoxText "logcat -b crash -d -t 300")), $utf8)
    Invoke-Check "Home screen" "Home screen app" {
        if ($installed -notcontains $launcher) { Add-Row "Home screen" "Home screen app" "fail" "not on the box" "run the set-up first"; return }
        $have = Get-AppVersion $launcher
        $script:t.Data.launcher = $have
        $newest = ""
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $oldProgress = $ProgressPreference; $ProgressPreference = "SilentlyContinue"
            foreach ($source in $updateSources) {
                try {
                    $text = (Invoke-WebRequest -Uri "$source/home/index.json" -UseBasicParsing -TimeoutSec 20).Content
                    if ($text -is [byte[]]) { $text = [Text.Encoding]::UTF8.GetString($text) }
                    $newest = "$(($text | ConvertFrom-Json).app.version)"
                    if ($newest) { break }
                } catch { }
            }
            $ProgressPreference = $oldProgress
        } catch { }
        if ($newest -and $have -and ([version]$have -lt [version]$newest)) {
            Add-Row "Home screen" "Home screen app" "look" "version $have, newest is $newest" "the home screen shows 'Update ready' at the top right: press OK on it, then Install"
        } else { Add-Row "Home screen" "Home screen app" "ok" "version $have$(if ($newest) { ', the newest' } else { '' })" "" }
    }
    Invoke-Check "Home screen" "Home app" {
        $role = Get-HomeRole
        $homeApp = Get-HomeApp
        $off = Get-Packages "-d"
        $stillOn = @($stockHomes | Where-Object { $_ -notmatch "setupwraith" -and $installed -contains $_ -and $off -notcontains $_ })
        if (($role -eq $launcher) -or ($homeApp -like "$launcher/*")) { Add-Row "Home screen" "Home app" "ok" "FrogTV" "" }
        else { Add-Row "Home screen" "Home app" "fail" "$homeApp" "run the set-up command again" }
        if ($stillOn.Count) { Add-Row "Home screen" "Google's home screen" "look" "still switched on: $($stillOn -join ', ')" "its ads can come back; run the set-up command again" }
        else { Add-Row "Home screen" "Google's home screen" "ok" "switched off" "" }
    }
    Invoke-Check "Home screen" "Home button" {
        $w = [Diagnostics.Stopwatch]::StartNew()
        Send-Key "3"
        $ok = $false
        for ($i = 0; $i -lt 10; $i++) { if (Test-FrontIs $launcher) { $ok = $true; break }; Start-Sleep -Milliseconds 300 }
        if ($ok) { Add-Row "Home screen" "Home button" "ok" "opens FrogTV" "" } else { Add-Row "Home screen" "Home button" "fail" "did not open FrogTV ($(Get-Front))" "" }
    }
    Invoke-Check "Home screen" "Start of the home screen" {
        $times = @()
        foreach ($i in 1..3) {
            Invoke-Box @("logcat", "-b", "system", "-b", "main", "-c") -AllowFail | Out-Null
            Invoke-Box @("am", "force-stop", $launcher) -AllowFail | Out-Null
            Send-Key "3"
            for ($j = 0; $j -lt 20; $j++) {
                Start-Sleep -Milliseconds 700
                $line = Get-BoxText "logcat -d -s ActivityTaskManager:I | grep -m1 'Displayed $launcher'"
                if ($line -match "\+(?:(\d+)s)?(\d+)ms") { $times += ([double]("0" + $Matches[1]) * 1000 + [double]$Matches[2]); break }
            }
        }
        if ($times.Count) {
            $ms = [int](Get-Median $times)
            $script:t.Data.numbers.home_start_ms = $ms
            $r = "ok"; if ($ms -gt 3000) { $r = "look" }
            Add-Row "Home screen" "Start of the home screen" $r ("{0:0.0} s from stopped to shown" -f ($ms / 1000)) "middle of $($times.Count) starts"
        } else { Add-Row "Home screen" "Start of the home screen" "info" "Android did not log a time" "" }
        Start-Sleep -Seconds 3
    }
    $size = Get-BoxText "wm size"
    if ($size -match "Override size: (\d+)x(\d+)" -or $size -match "(\d+)x(\d+)") {
        $script:t.TileHeight = [int]([math]::Min([int]$Matches[1], [int]$Matches[2]) * 0.12)
        $script:t.TileWidest = [int]([math]::Max([int]$Matches[1], [int]$Matches[2]) * 0.5)
    }
    Invoke-Check "Home screen" "Tiles" {
        $screen = @(Get-Screen)
        $tiles = @($screen | Where-Object { Test-Tile $_ })
        $names = @($tiles | ForEach-Object { $_.Name })
        $script:t.Data.tiles = $names
        $others = @($screen | Where-Object { $_.Focusable -and $_.Name -and -not (Test-Tile $_) } | ForEach-Object { $_.Name })
        $script:t.Data.home_other = $others
        if ($names.Count) { Add-Row "Home screen" "Tiles" "info" "$($names.Count): $($names -join ', ')" "" }
        else { Add-Row "Home screen" "Tiles" "look" "the home screen named no tiles" "the tile walk below is left out" }
        if ($others -contains "Update ready") { Add-Row "Home screen" "Update ready" "look" "the home screen has an update waiting" "press OK on 'Update ready', then Install" }
        Save-Shot "home-screen" | Out-Null
    }
    Invoke-Check "Home screen" "Smoothness" {
        Invoke-Box @("dumpsys", "gfxinfo", $launcher, "reset") -AllowFail | Out-Null
        foreach ($k in @("22", "22", "22", "21", "21", "21", "22", "22", "21", "21")) { Send-Key $k }
        Start-Sleep -Seconds 1
        $g = Get-BoxText "dumpsys gfxinfo $launcher | grep -E 'Total frames rendered|Janky frames:|50th percentile|90th percentile|99th percentile'"
        $frames = 0; $janky = ""; $p90 = ""
        if ($g -match "Total frames rendered: (\d+)") { $frames = [int]$Matches[1] }
        if ($g -match "Janky frames: \d+ \(([\d.]+)%\)") { $janky = $Matches[1] }
        if ($g -match "90th percentile: (\d+)ms") { $p90 = $Matches[1] }
        $script:t.Data.numbers.home_frames = $frames; $script:t.Data.numbers.home_janky_percent = $janky; $script:t.Data.numbers.home_frame_p90_ms = $p90
        if ($frames -gt 0 -and $p90) {
            $r = "ok"; if ([int]$p90 -gt 34) { $r = "look" }
            Add-Row "Home screen" "Smoothness" $r "9 of 10 pictures drawn within $p90 ms while moving over the tiles" "$frames pictures, $janky% late; 17 ms is one picture at 60 a second"
        } else { Add-Row "Home screen" "Smoothness" "info" "Android gave no picture times" "" }
        $m = Get-BoxText "dumpsys meminfo $launcher | grep -E 'TOTAL PSS|TOTAL:' | head -1"
        if ($m -match "TOTAL(?: PSS)?:\s*([\d,]+)") {
            $mb = [int]([double]($Matches[1] -replace ",", "") / 1024)
            $script:t.Data.numbers.home_memory_mb = $mb
            $r = "ok"; if ($mb -gt 150) { $r = "look" }
            Add-Row "Home screen" "Memory of the home screen" $r "$mb MB" ""
        }
    }

    # ------------------------------------------------------------ Kodi: FrogTV's apps
    Write-Host ""
    Write-Host "FrogTV's apps (they run in Kodi)"
    $haveKodi = $installed -contains $kodi
    $logPath = "$kodiHome/temp/kodi.log"
    if (-not $haveKodi) {
        Add-Row "FrogTV's apps" "Kodi" "fail" "not on the box" "run the set-up command again: it installs Kodi and FrogTV's apps"
    } else {
        Invoke-Check "FrogTV's apps" "Kodi" {
            $v = Get-AppVersion $kodi
            $script:t.Data.kodi = [ordered]@{ version = $v; abi = (Get-KodiAbi) }
            $r = "ok"; $note = ""
            if ($v -notmatch "^21\.") { $r = "look"; $note = "FrogTV's apps are made for Kodi 21" }
            Add-Row "FrogTV's apps" "Kodi" $r "$v ($(Get-KodiAbi))" $note
            $files = Get-BoxText "appops get $kodi MANAGE_EXTERNAL_STORAGE"
            if ($files -match "allow") { Add-Row "FrogTV's apps" "Kodi may open all files" "ok" "yes" "" }
            elseif ($files.Trim()) { Add-Row "FrogTV's apps" "Kodi may open all files" "look" ($files.Trim() -replace "\s+", " ") "the USB drive app and updates need it; run the set-up command again" }
        }
        # a first start: what the first tile after switching the box on costs
        Invoke-Box @("am", "force-stop", $kodi) -AllowFail | Out-Null
        Close-KodiLink
        Start-Sleep -Seconds 2
    }

    # ------------------------------------------------------------ every tile, like a remote
    Write-Host ""
    Write-Host "Every tile on the home screen, pressed like a remote"
    $visited = @()
    $kodiTiles = @()
    $firstKodi = $true
    $archived = @()
    try { $archived = @(Get-ArchivedApps) } catch { $archived = @() }
    $script:t.Data.archived = $archived
    if ($script:t.Data.tiles.Count) {
        for ($n = 0; $n -lt 35; $n++) {
            $tile = $null
            try { $tile = Move-ToTile $n } catch { $tile = $null }
            if (-not $tile -or $visited -contains $tile.Name) { break }   # past the last tile: the focus stays on it
            $visited += $tile.Name
            $away = Get-ArchivedApp $tile.Name $archived $installed
            if ($away) {
                Add-Row "Tiles" $tile.Name "look" "not pressed: Android put this app away to save space" "a press on its tile makes Google Play download the app again ($away); press it when you want the app back, or take the tile off the home screen"
                continue
            }
            try {
                Send-Key "23"   # OK
                $opened = Wait-Opened 75
                $how = ""
                if ("$($opened.Front)" -match "android\.archive\.") { $how = "Android had put this app away to save space: the press made Google Play download it again" }
                if ($opened.Kind -eq "kodi") {
                    $kodiTiles += $tile.Name
                    if ($firstKodi -and $haveKodi) {
                        $how = "Kodi was not running: this is the first tile after switching the box on"
                        $script:t.Data.numbers.first_page_cold_s = [math]::Round($opened.Seconds, 1)
                    }
                    $firstKodi = $false
                }
                Test-OnePage "Tiles" $tile.Name $opened $how
            } catch {
                Add-Row "Tiles" $tile.Name "look" "" "this check itself did not work: $($_.Exception.Message)"
                Send-Key "3"; Start-Sleep -Seconds 2
            }
        }
        $missed = @($script:t.Data.tiles | Where-Object { $visited -notcontains $_ })
        $more = @($visited | Where-Object { $script:t.Data.tiles -notcontains $_ })
        if ($more.Count) { $script:t.Data.tiles = @($script:t.Data.tiles) + $more }
        if ($missed.Count) { Add-Row "Tiles" "Not reached with the remote's arrows" "look" ($missed -join ", ") "the test could not move the focus there" }
    }

    if ($haveKodi) {
        # ------------------------------------------------------------ Kodi's side, now that it runs
        Write-Host ""
        Write-Host "FrogTV's apps, inside"
        # Kodi has to be on the screen to answer (Google TV holds it still behind the home screen)
        $answers = Open-KodiFront "frogtv.settings"
        if ($answers) { Send-KodiCommand "ActivateWindow(Settings)"; Start-Sleep -Seconds 2 }
        if (-not $answers) {
            Add-Row "FrogTV's apps" "Kodi answers" "fail" "no" "open a FrogTV app on the TV; if it opens, run the test again"
        } else {
            $script:t.Enabled = @()
            Invoke-Check "FrogTV's apps" "Apps" {
                $skin = Invoke-Kodi "Settings.GetSettingValue" @{ setting = "lookandfeel.skin" } 6
                if ($skin -and $skin.result.value -eq "skin.frogtv") { Add-Row "FrogTV's apps" "FrogTV look" "ok" "on" "" }
                else { Add-Row "FrogTV's apps" "FrogTV look" "fail" "Kodi shows $($skin.result.value)" "run the set-up command again" }
                $r = Invoke-Kodi "Addons.GetAddons" @{ properties = @("name", "version", "enabled", "broken") } 15
                $list = @()
                if ($r -and $r.result.addons) {
                    foreach ($a in $r.result.addons) { $list += [ordered]@{ id = $a.addonid; name = $a.name; version = $a.version; enabled = [bool]$a.enabled; broken = "$($a.broken)" } }
                }
                $script:t.Data.addons = $list
                $ours = @($list | Where-Object { $_.id -match "frogtv|frogflix|plexkodiconnect|plugin\.video\.(youtube|twitch|kick)" })
                $off = @($ours | Where-Object { -not $_.enabled })
                $brokenOnes = @($list | Where-Object { $_.broken -and $_.broken -ne "False" })
                $script:t.Enabled = @($list | Where-Object { $_.enabled } | ForEach-Object { $_.id })
                Add-Row "FrogTV's apps" "Apps in Kodi" "info" "$($ours.Count) of FrogTV's, $($list.Count) in all" ""
                if ($off.Count) {
                    $note = ""
                    if (@($off | Where-Object { $_.id -eq "plugin.video.plexkodiconnect" }).Count) { $note = "PlexKodiConnect stays off until the Plex sign-in in Frogflix is done" }
                    Add-Row "FrogTV's apps" "Switched off" "look" (@($off | ForEach-Object { $_.id }) -join ", ") $note
                }
                if ($brokenOnes.Count) { Add-Row "FrogTV's apps" "Marked broken" "fail" (@($brokenOnes | ForEach-Object { $_.id }) -join ", ") "" }
            }
            Invoke-Check "FrogTV's apps" "Updates" {
                $channelName = Get-BoxChannel
                $marks = Get-KitMarks
                $kit = @($marks | Where-Object { $_ -match "^kit-.+\.json$" }) | Select-Object -First 1
                $done = @($marks | Where-Object { $_ -like "done-*" }).Count
                $script:t.Data.kit = "$kit"; $script:t.Data.channel = "$channelName"
                if (-not $done) { Add-Row "FrogTV's apps" "Set-up" "fail" "not finished" "run the set-up command again: it carries on" }
                else { Add-Row "FrogTV's apps" "Set-up" "ok" "finished ($kit)" "" }
                if (-not $channelName) { Add-Row "FrogTV's apps" "Update channel" "look" "FrogTV Updates does not say which channel it follows" ""; return }
                $list = Get-UpdateList $channelFolders[$channelName]
                if (-not $list) { Add-Row "FrogTV's apps" "Updates" "info" "channel $channelName; this PC could not read the update list" ""; return }
                $now = Get-Behind $list
                if (-not $now) { Add-Row "FrogTV's apps" "Updates" "info" "channel $channelName; Kodi did not list its apps" ""; return }
                $script:t.Data.channel_list = $list.serial
                if ($now.Ahead.Count) {
                    $newer = @($now.Ahead.Keys | Sort-Object | ForEach-Object { "$_ $($now.Ahead[$_].Have) (the list has $($now.Ahead[$_].Want))" })
                    $script:t.Data.ahead = $newer
                    Add-Row "FrogTV's apps" "Newer than the update list" "info" ($newer -join ", ") "nothing to do: Kodi's own add-on library raised it, and the box never goes back to an older one"
                }
                if (-not $now.Behind.Count) { Add-Row "FrogTV's apps" "Updates" "ok" "no app is older than $channelName (list $($list.serial))" "" }
                else {
                    $names = @($now.Behind.Keys | Sort-Object | ForEach-Object { "$_ $($now.Behind[$_].Have) -> $($now.Behind[$_].Want)" })
                    $script:t.Data.behind = $names
                    Add-Row "FrogTV's apps" "Updates" "look" "$($names.Count) apps are older than $channelName (list $($list.serial))" ("the box installs them automatically while a FrogTV app is open and nobody presses anything for three minutes: " + (($names | Select-Object -First 6) -join "; "))
                }
            }
            Invoke-Check "FrogTV's apps" "Settings that shape the picture and sound" {
                foreach ($s in @("videoplayer.adjustrefreshrate", "videoplayer.usemediacodecsurface", "videoplayer.usemediacodec", "audiooutput.passthrough",
                        "audiooutput.channels", "audiooutput.guisoundmode", "videoscreen.whitelist", "locale.language", "locale.country",
                        "screensaver.mode", "screensaver.time", "services.webserver", "services.esallinterfaces", "services.zeroconf",
                        "services.upnp", "services.airplay", "addons.unknownsources", "general.addonupdates")) {
                    $r = Invoke-Kodi "Settings.GetSettingValue" @{ setting = $s } 4
                    if ($r -and $null -ne $r.result) { $script:t.Data.settings[$s] = $r.result.value }
                }
                $rate = $script:t.Data.settings["videoplayer.adjustrefreshrate"]
                if ($null -ne $rate) {
                    $r = "ok"; $note = ""
                    if ([int]$rate -eq 0) { $r = "look"; $note = "films at 24 pictures a second can judder" }
                    Add-Row "FrogTV's apps" "TV follows the film's picture rate" $r $(if ([int]$rate -eq 0) { "off" } else { "on" }) $note
                }
                $open = @()
                foreach ($s in @("services.esallinterfaces", "services.zeroconf", "services.upnp", "services.airplay")) { if ($script:t.Data.settings[$s] -eq $true) { $open += $s } }
                if ($open.Count) { Add-Row "FrogTV's apps" "Open to the home network" "look" ($open -join ", ") "Kodi answers other devices at home through these" }
                else { Add-Row "FrogTV's apps" "Open to the home network" "ok" "nothing beyond what FrogTV needs" "" }
            }

            # FrogTV's apps that no tile opened: straight from here
            Write-Host ""
            Write-Host "FrogTV's apps that no tile on the first page opened"
            $enabledIds = @($script:t.Enabled)
            $todo = @()
            foreach ($id in ($testNames.Keys | Sort-Object)) {
                if ($enabledIds -contains $id -and $kodiTiles -notcontains $testNames[$id]) { $todo += @{ Id = $id; Name = $testNames[$id] } }
            }
            $todo += @{ Id = "script.frogtv.help#whatsnew"; Name = "What's new" }
            if ($kodiTiles -notcontains "Settings") { $todo += @{ Id = "frogtv.settings"; Name = "FrogTV Settings" } }
            foreach ($app in $todo) {
                try {
                    $command = "RunScript($($app.Id))"
                    if ($app.Id -eq "plugin.video.frogflix") {
                        $command = "ActivateWindow(1120)"
                        if ($enabledIds -contains "script.frogtv.setup" -and $enabledIds -notcontains "plugin.video.plexkodiconnect") { $command = "RunScript(script.frogtv.setup,frogflix)" }
                    }
                    elseif ($app.Id -eq "script.frogtv.livetv") { $command = "RunScript(script.frogtv.livetv,watch)" }
                    elseif ($app.Id -eq "plugin.video.frogtv.news") { $command = 'ActivateWindow(Videos,"plugin://plugin.video.frogtv.news/",return)' }
                    elseif ($app.Id -eq "script.frogtv.help#whatsnew") { if ($enabledIds -notcontains "script.frogtv.help") { continue }; $command = "RunScript(script.frogtv.help,whatsnew)" }
                    elseif ($app.Id -eq "frogtv.settings") { $command = "ActivateWindow(Settings)" }
                    # as the home screen does it: say what is coming, start from Kodi's own home, then the app
                    if (-not (Open-KodiFront (($app.Id -split '#')[0]))) { Add-Row "Apps without a tile on the first page" $app.Name "look" "Kodi did not come to the front" ""; continue }
                    $was = Get-KodiWindow
                    if ($was -and $was.Id -ne $kodiHomeWindow) {
                        # a page that the step before left open would be taken for this app's page at once (the first
                        # real run timed YouTube at 0.0 s that way): the word that an app is coming once more, as
                        # the page before may have used it up, then Kodi's own home, then the app
                        Send-KodiCommand "SetProperty(frogtv.opening,$(($app.Id -split '#')[0]),home)"
                        Send-KodiCommand "ActivateWindow(Home)"
                        for ($w = 0; $w -lt 20; $w++) {
                            Start-Sleep -Milliseconds 250
                            $was = Get-KodiWindow
                            if ($was -and $was.Id -eq $kodiHomeWindow) { break }
                        }
                    }
                    Send-KodiCommandQuick $command
                    $opened = Wait-Opened 60
                    Test-OnePage "Apps without a tile on the first page" "$($app.Name) (in Kodi)" $opened "opened by its command, not from a tile"
                } catch {
                    Add-Row "Apps without a tile on the first page" $app.Name "look" "" "this check itself did not work: $($_.Exception.Message)"
                    Send-Key "3"; Start-Sleep -Seconds 2
                }
            }

            # ------------------------------------------------------------ a video
            Write-Host ""
            Write-Host "A video (silent, five seconds)"
            Invoke-Check "Video" "Plays" {
                $file = "special://skin/extras/intro/frogtv-intro-silent.mkv"   # (Kodi lets the PC ask about files of the look)
                if (-not (Open-KodiFront "frogtv.settings")) { Add-Row "Video" "Plays" "look" "Kodi did not come to the front" ""; return }
                Send-KodiCommand "ActivateWindow(Settings)"
                Start-Sleep -Seconds 1
                $there = Invoke-Kodi "Files.GetFileDetails" @{ file = $file; media = "files" } 6
                if (-not ($there -and $there.result)) { Add-Row "Video" "Plays" "info" "FrogTV's test video is not on this box" "left out"; Send-Key "3"; return }
                $watch = [Diagnostics.Stopwatch]::StartNew()
                Invoke-Kodi "Player.Open" @{ item = @{ file = $file } } 10 | Out-Null
                $startedAt = -1.0; $last = -1.0
                while ($watch.Elapsed.TotalSeconds -lt 20) {
                    $p = Invoke-Kodi "Player.GetProperties" @{ playerid = 1; properties = @("time", "speed") } 2
                    if ($p -and $p.result -and $p.result.time) {
                        $pos = [double]$p.result.time.seconds + [double]$p.result.time.milliseconds / 1000
                        if ($pos -gt 0.2 -and $pos -gt $last -and $last -ge 0) { $startedAt = $watch.Elapsed.TotalSeconds; break }
                        $last = $pos
                    }
                    Start-Sleep -Milliseconds 150
                }
                if ($startedAt -lt 0) {
                    Add-Row "Video" "Plays" "fail" "the picture did not start moving within 20 s" ""
                } else {
                    Start-Sleep -Seconds 3
                    $names = @("Player.Process(videodecoder)", "Player.Process(videowidth)", "Player.Process(videoheight)", "Player.Process(videofps)", "Player.Process(pixformat)", "Player.Process(audiodecoder)", "System.ScreenResolution", "VideoPlayer.VideoCodec")
                    $l = Invoke-Kodi "XBMC.GetInfoLabels" @{ labels = $names } 4
                    $hw = Invoke-Kodi "XBMC.GetInfoBooleans" @{ booleans = @("Player.Process(videohwdecoder)") } 4
                    $info = @{}
                    if ($l -and $l.result) { foreach ($nm in $names) { $info[$nm] = "$($l.result.$nm)" } }
                    $byChip = [bool]($hw -and $hw.result.'Player.Process(videohwdecoder)')
                    $script:t.Data.video = [ordered]@{ start_s = [math]::Round($startedAt, 2); decoder = $info["Player.Process(videodecoder)"]; chip = $byChip
                        width = $info["Player.Process(videowidth)"]; height = $info["Player.Process(videoheight)"]; fps = $info["Player.Process(videofps)"]; screen = $info["System.ScreenResolution"] }
                    $r = "ok"; $note = "decoder $($info['Player.Process(videodecoder)']), TV mode $($info['System.ScreenResolution'])"
                    if ($startedAt -gt 5) { $r = "look" }
                    Add-Row "Video" "Plays" $r "moving $(Format-Seconds $startedAt) after it was asked for" $note
                    if ($byChip) { Add-Row "Video" "Decoded by the box's video chip" "ok" "yes" "" }
                    else { Add-Row "Video" "Decoded by the box's video chip" "look" "no, by the processor" "fine for this small video; 4K films need the chip" }
                    Save-Shot "video" | Out-Null
                }
                Invoke-Kodi "Player.Stop" @{ playerid = 1 } 6 | Out-Null
                Start-Sleep -Seconds 2
            }
            Invoke-Check "After the test" "Kodi's log" {
                # while Kodi is still in front: it copies the end of its own log out (Android keeps the PC out of
                # Kodi's folder), this run's and the one before the test
                if (-not (Get-KodiWindow)) { [void](Open-KodiFront "frogtv.settings") }
                $script:t.KodiLogs = Get-KodiLogs
            }
            Send-Key "3"
            Start-Sleep -Seconds 2
        }

        # ------------------------------------------------------------ after all that
        Write-Host ""
        Write-Host "After the test"
        Invoke-Check "After the test" "Kodi's memory" {
            $m = Get-BoxText "dumpsys meminfo $kodi | grep -E 'TOTAL PSS|TOTAL:' | head -1"
            if ($m -match "TOTAL(?: PSS)?:\s*([\d,]+)") {
                $mb = [int]([double]($Matches[1] -replace ",", "") / 1024)
                $script:t.Data.numbers.kodi_memory_mb = $mb
                $r = "ok"; if ($mb -gt 900) { $r = "look" }
                Add-Row "After the test" "Kodi's memory" $r "$mb MB after every app was opened once" ""
            } elseif (Test-KodiGone) { Add-Row "After the test" "Kodi's memory" "look" "Kodi is not running any more" "Android may have closed it for memory" }
            $m = Get-BoxText "cat /proc/meminfo | grep MemAvailable"
            if ($m -match "(\d+)") { $script:t.Data.numbers.memory_free_after_mb = [int]([double]$Matches[1] / 1024); Add-Row "After the test" "Free memory on the box" "info" "$([int]([double]$Matches[1] / 1024)) MB" "" }
        }
        Invoke-Check "After the test" "Kodi's log" {
            $logs = $script:t.KodiLogs
            if ($logs) {
                [IO.File]::WriteAllText((Join-Path $script:t.Logs "kodi-during-the-test.log"), $logs.Now, $utf8)
                [IO.File]::WriteAllText((Join-Path $script:t.Logs "kodi-before-the-test.log"), $logs.Old, $utf8)
                $now = Get-LogTrouble $logs.Now
                $old = Get-LogTrouble $logs.Old
                $script:t.Data.numbers.log_errors = $now.Count
                $script:t.Data.numbers.log_errors_before = $old.Count
                $script:t.Data.log_errors = $now.Top
                $script:t.Data.log_errors_before = $old.Top
                if (-not $now.Count) { Add-Row "After the test" "Kodi's log" "ok" "no error lines during the test" "" }
                else { Add-Row "After the test" "Kodi's log" "look" "$($now.Count) error lines during the test, $($now.Kinds) different" ("most often: " + $now.Top[0]) }
                if ($logs.Old -and $logs.Old -notmatch "^not read") {
                    if (-not $old.Count) { Add-Row "After the test" "Kodi's log before the test" "ok" "no error lines in the run before" "" }
                    else { Add-Row "After the test" "Kodi's log before the test" "look" "$($old.Count) error lines in the run before, $($old.Kinds) different" ("most often: " + $old.Top[0]) }
                }
            } else {
                # Android's own log has Kodi's lines too, but only the newest
                $text = Hide-Secrets (Get-BoxText "logcat -d -t 8000 -s Kodi:W")
                [IO.File]::WriteAllText((Join-Path $script:t.Logs "kodi-from-androids-log.txt"), $text, $utf8)
                $bad = @($text -split "`r?`n" | Where-Object { $_ -match " E Kodi" })
                $script:t.Data.numbers.log_errors = $bad.Count
                $r = "info"; if ($bad.Count) { $r = "look" }
                Add-Row "After the test" "Kodi's log" $r "Kodi did not hand its log out; Android's own log has $($bad.Count) error lines of Kodi's" "only the last minutes"
            }
        }
    }
    Invoke-Check "After the test" "Crashes" {
        $crash = Hide-Secrets (Get-BoxText "logcat -b crash -d -t 400")
        [IO.File]::WriteAllText((Join-Path $script:t.Logs "android-crashes.txt"), $crash, $utf8)
        $events = Hide-Secrets (Get-BoxText "logcat -d -b system,main -t 8000 | grep -E 'ANR in|lowmemorykiller|Killing [0-9]+:(org.xbmc.kodi|tv.frogtv)' | tail -60")
        [IO.File]::WriteAllText((Join-Path $script:t.Logs "android-events.txt"), $events, $utf8)
        $ours = @($crash -split "`r?`n" | Where-Object { $_ -match "Process: (org\.xbmc\.kodi|tv\.frogtv\.launcher)" })
        $anr = @($events -split "`r?`n" | Where-Object { $_ -match "ANR in (org\.xbmc\.kodi|tv\.frogtv)" })
        $killed = @($events -split "`r?`n" | Where-Object { $_ -match "Killing \d+:(org\.xbmc\.kodi|tv\.frogtv)" -or $_ -match "lowmemorykiller.*(org\.xbmc\.kodi|tv\.frogtv)" })
        $script:t.Data.numbers.crashes = $ours.Count; $script:t.Data.numbers.not_responding = $anr.Count; $script:t.Data.numbers.closed_by_android = $killed.Count
        if ($ours.Count) { Add-Row "After the test" "Crashes" "fail" "$($ours.Count) in Android's crash log" "logs/android-crashes.txt" } else { Add-Row "After the test" "Crashes" "ok" "none of FrogTV's in Android's crash log" "" }
        if ($anr.Count) { Add-Row "After the test" "'Not responding'" "fail" "$($anr.Count) times" "logs/android-events.txt" } else { Add-Row "After the test" "'Not responding'" "ok" "never" "" }
        if ($killed.Count) { Add-Row "After the test" "Closed by Android" "look" "$($killed.Count) times (stops by this test count too)" "logs/android-events.txt" }
        $hot = Get-BoxText "dumpsys thermalservice | grep -E 'mValue=[0-9.]+' | head -12"
        $max = 0.0
        foreach ($m in [regex]::Matches($hot, "mValue=([\d.]+)")) { $v = [double]$m.Groups[1].Value; if ($v -gt $max -and $v -lt 150) { $max = $v } }
        if ($max -gt 0) {
            $script:t.Data.numbers.hottest_c = $max
            $r = "ok"; if ($max -gt 85) { $r = "look" }
            Add-Row "After the test" "Warmest part of the box" $r ("{0:0} C" -f $max) ""
        }
    }
    Invoke-Box @("rm -f /data/local/tmp/frogtv-test-*.bin /data/local/tmp/frogtv-shot.png /data/local/tmp/frogtv-ui.xml") -AllowFail | Out-Null
    Send-Key "3"
    $pages = @($script:t.Data.pages | Where-Object { $_.kind -eq "kodi" -and $_.seconds })
    if ($pages.Count) {
        $warm = @($pages | Where-Object { $_.how -notmatch "first tile" } | ForEach-Object { [double]$_.seconds })
        if ($warm.Count) {
            $script:t.Data.numbers.page_median_s = [math]::Round((Get-Median $warm), 2)
            $slow = $pages | Sort-Object { -[double]$_.seconds } | Select-Object -First 1
            Add-Row "After the test" "FrogTV's pages" "info" "middle opening time $(Format-Seconds (Get-Median $warm)), slowest $($slow.name) with $(Format-Seconds $slow.seconds)" "$($pages.Count) pages"
        }
    }
}

# ---------------------------------------------------------------- actions

Connect-Box

if ($Action -eq "test") {
    # (a connection lost for good ends the script inside Invoke-Adb: the report of what was checked is still written)
    try { Test-Box } finally { Write-TestReport; Close-KodiLink }
    return
}

if ($Action -eq "status") { try { Show-Status } finally { Close-KodiLink }; return }

if ($Action -eq "updates") {
    try {
        if (Test-KodiGone) {
            Write-Host "Kodi is not running on the box (it starts with the first FrogTV app after a restart). Starting it ..."
            if (-not (Start-Kodi 300)) { Write-Warning "Kodi did not come up. Open Frogflix on the TV, then run this again."; return }
            Start-Sleep -Seconds 5
            Invoke-Box @("input", "keyevent", "KEYCODE_HOME") -AllowFail | Out-Null
        }
        $channelName = Get-BoxChannel
        if (-not $channelName) { $channelName = $Channel }
        if (-not $channelName) { Write-Warning "FrogTV Updates on the box does not say which channel it follows. Wait a minute and run this again."; return }
        Watch-Updates $channelName 30
    } finally { Close-KodiLink }
    return
}

if ($Action -eq "undo") {
    $recorded = Get-Recorded
    $stillOff = @()
    foreach ($p in $recorded) {
        if (Set-AppOn $p) { Write-Host "Switched back on: $p" } else { $stillOff += $p }
    }
    # the record goes only when everything on it is back on: a later undo then has it to try again
    if (-not $stillOff.Count) { Invoke-Box @("rm", "-f", $record) -AllowFail | Out-Null }
    # give the Home button back to the stock home screen
    $stock = Get-HomeChoices | Where-Object { $_ -notmatch "^$([regex]::Escape($launcher))/" -and $_ -notmatch "setupwraith|FallbackHome|Settings" } | Select-Object -First 1
    if ($stock) {
        if (Set-Home $stock) { Write-Host "Home app is $stock again." }
        else { Write-Warning "Android did not take $stock back as the home app. Run this again with -Action undo." }
    }
    Invoke-Box @("input", "keyevent", "KEYCODE_HOME") -AllowFail | Out-Null
    if ($stillOff.Count) {
        # no "remove the launcher" advice here: with the stock home screen still off, the box would have no home screen
        Write-Warning "Still switched off: $($stillOff -join ', '). Run this again with -Action undo, and leave the FrogTV launcher on the box until that has worked."
        return
    }
    if (-not $stock) {
        # nothing but FrogTV can be the home screen (a stock home that is off without being on the record, or none
        # on the box): the same holds here, removing the launcher would leave the box with no home screen
        $offHomes = @(Get-Packages "-d")
        $offHome = @($stockHomes | Where-Object { $_ -notmatch "setupwraith" -and $offHomes -contains $_ }) | Select-Object -First 1
        $how = ""
        if ($offHome) { $how = " To switch the stock home screen back on: adb -s $device shell pm enable $offHome, then run this again with -Action undo." }
        Write-Warning "This box has no other home screen switched on, so FrogTV stays its home screen. Leave the FrogTV launcher on the box.$how"
        return
    }
    Write-Host "Done. The FrogTV launcher and Kodi are still installed (in the app list); remove the launcher with: adb -s $device uninstall $launcher"
    return
}

# install
$installedBefore = Get-Packages ""
$boxInfo = Get-BoxProfile $installedBefore   # not $box: PowerShell names are case-blind, and $Box is the -Box text
$abi = Get-Abi
Write-Host "Box: $($boxInfo.Name), $($boxInfo.Kind) $(Get-Prop 'ro.build.version.release'), apps $abi ($($boxInfo.Names))"

if (-not $Apk) {
    $Apk = Get-ChildItem -Path $here -Filter "FrogTV-Launcher-*.apk" | Sort-Object { [version](($_.BaseName -replace "^FrogTV-Launcher-", "") -replace "[^0-9.].*$", "") } | Select-Object -Last 1 -ExpandProperty FullName
}
if (-not $Apk -or -not (Test-Path $Apk)) { throw "FrogTV-Launcher-*.apk was not found next to this script. Give it with -Apk C:\path\to\FrogTV-Launcher.apk" }

Write-Host "Installing $(Split-Path -Leaf $Apk) ..."
$r = Invoke-Adb @("-s", $device, "install", "-r", $Apk) -AllowFail
if ($r -match "INSTALL_FAILED_VERSION_DOWNGRADE") { Write-Host "The box has a newer FrogTV home screen already ($(Get-AppVersion $launcher)); it stays." }   # it updates itself
elseif ($r -notmatch "Success") { throw "Install failed: $r" }
# The home screen keeps itself current: this lets its "Update ready" button hand a new version to Android (Android
# still asks on the TV, and takes only an app signed like the installed one). Without it Android would send the person
# to a settings page about unknown apps first.
Invoke-Box @("appops", "set", $launcher, "REQUEST_INSTALL_PACKAGES", "allow") -AllowFail | Out-Null

$installed = Get-Packages ""
$enabled = Get-Packages "-e"
if (-not $KeepStockHome) {
    foreach ($p in $stockHomes + $extras) {
        if (($installed -contains $p) -and ($enabled -contains $p)) {
            if (Set-AppOff $p) { Write-Host "Switched off: $p" }
        }
    }
}
if (Set-Home $homeActivity) { Write-Host "FrogTV is the home app." } else { Write-Warning "Android did not take the home app setting; the Home button may still go to the old home." }

# check: the Home button must now bring up FrogTV
Invoke-Box @("input", "keyevent", "KEYCODE_HOME") -AllowFail | Out-Null
Start-Sleep -Seconds 3
$top = Invoke-Box @("dumpsys", "activity", "activities") -AllowFail
$resumed = @($top -split "`r?`n" | Where-Object { $_ -match "ResumedActivity" }) -join " "
if ($resumed -match [regex]::Escape($launcher)) {
    Write-Host "Checked: the Home button opens FrogTV."
} elseif (-not $resumed.Trim()) {
    # no screen named at all: a box whose screen is asleep says nothing here
    Write-Warning "The box did not say which screen is in front, so the Home button could not be checked from here. Press Home on the remote: the FrogTV home screen should show. The set-up goes on."
} else {
    Write-Warning "The Home button did not open FrogTV ($($resumed.Trim())). Run with -Action status, or -Action undo to go back."
}
$others = Get-HomeChoices | Where-Object { $_ -notmatch "^$([regex]::Escape($launcher))/" -and $_ -notmatch "FallbackHome" }
if ($others) { Write-Host "Other apps that can still be the home screen: $($others -join ', ')" }

if (-not $NoKodi) {
    # the connection to Kodi never outlives the step that uses it: one left open in a PowerShell window that stays
    # open would fill with Kodi's notices
    if (Install-Kodi $abi) { try { Install-Kit } finally { Close-KodiLink } }
}

if ($AdBlock) {
    Write-Host "Ad blocking: downloading personalDNSfilter from F-Droid ..."
    $filter = Join-Path ([IO.Path]::GetTempPath()) "personalDNSfilter.apk"
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    try { Invoke-WebRequest -Uri $FilterApkUrl -OutFile $filter -UseBasicParsing }
    catch { throw "personalDNSfilter was not put on the box, because the download from F-Droid did not work. Everything else is set up as shown above. Check this PC's internet connection and run this again with -AdBlock. ($($_.Exception.Message))" }
    if ((Get-Item $filter).Length -lt 200kb) { throw "The download looks wrong (too small). Check -FilterApkUrl." }
    $r = Invoke-Adb @("-s", $device, "install", "-r", $filter) -AllowFail
    if ($r -notmatch "Success") { throw "personalDNSfilter did not install: $r" }
    # Private DNS would send lookups past the filter, and strict Private DNS leaves a box offline on networks
    # that block its port: the filter does the job on the box itself instead
    Invoke-Box @("settings", "put", "global", "private_dns_mode", "off") | Out-Null
    Invoke-Box @("monkey", "-p", "dnsfilter.android", "-c", "android.intent.category.LAUNCHER", "1") -AllowFail | Out-Null
    Write-Host "On the TV: press OK on personalDNSfilter's start button, then OK on Android's connection request."
}

try {
    Show-Status
    if ($script:kitChannel -and $script:kitDone) { Watch-Updates $script:kitChannel 30 }
} finally { Close-KodiLink }
if ($script:signIn) {
    Write-Host "Next, on the TV: press Frogflix and sign in to Plex (it shows a code for plex.tv/link). When the TV goes back"
    Write-Host "to the FrogTV home screen after that, press Frogflix once more: Kodi restarts to finish."
}
Write-Host "Done. To go back to the stock home screen: run this again with -Action undo"
