# FrogTV: add this Windows PC to a FrogTV box.
#
# What it does, in order:
#   1. Installs Sunshine (free, open source: it lets the TV show this PC) if it is missing.
#   2. Gives Sunshine's settings page a login if it has none yet, and remembers it for next time
#      in %LOCALAPPDATA%\FrogTV\sunshine-login.txt (encrypted for your Windows account).
#   3. Asks the FrogTV box to add this PC. You confirm on the TV with the remote.
#   4. When this PC has more than one screen: lets the TV choose which screen it shows. It puts
#      FrogTV's screens helper in C:\ProgramData\FrogTV and adds a "Screen N" entry per screen to
#      Sunshine. While the TV shows a screen, that screen is the main one and every window is
#      brought to it; all of it goes back when the TV leaves the PC.
#
# Served as screens.ps1, it only does steps 1, 2 and 4 (for a PC that is already added).
# It talks only to this PC (localhost) and to the FrogTV box on your network.

$ErrorActionPreference = 'Stop'
$FrogTV = if ($env:FROGTV_URL) { $env:FROGTV_URL } else { 'https://raw.githubusercontent.com/frogman377/frogtv-updates/58db748adc3025ca9fa8e429a73a9b11a4d9827c/pc' }
$Only = if ($env:FROGTV_ONLY) { $env:FROGTV_ONLY } else { 'screens' }
if ($Only -notmatch '^[a-z]+$') { $Only = '' }
$Sunshine = if ($env:SUNSHINE_URL) { $env:SUNSHINE_URL } else { 'https://localhost:47990' }
$Curl = if ($env:FROGTV_CURL) { $env:FROGTV_CURL } else { Join-Path $env:SystemRoot 'System32\curl.exe' }
$StateDir = if ($env:FROGTV_STATE_DIR) { $env:FROGTV_STATE_DIR } else { Join-Path $env:LOCALAPPDATA 'FrogTV' }
$LoginFile = Join-Path $StateDir 'sunshine-login.txt'

function Say([string]$Text) { Write-Host ''; Write-Host $Text }
function Stop-Here([string]$Text) { Write-Host ''; Write-Host "Sorry: $Text" -ForegroundColor Yellow; throw 'FrogTV setup stopped.' }
function Ask([string]$Question) { if ($env:FROGTV_ANSWER) { return $env:FROGTV_ANSWER }; return (Read-Host $Question) }

# Runs curl and returns @{ Code = <http status>; Body = <text> }. JSON goes through a file,
# because Windows PowerShell mangles quotes in program arguments.
function Invoke-Curl([string]$Url, [string]$Login, [string]$Json, [int]$Timeout = 10, [string]$Method = '') {
    $out = [IO.Path]::GetTempFileName()
    $arguments = @('-k', '-s', '-m', "$Timeout", '-o', $out, '-w', '%{http_code}')
    $bodyFile = $null
    if ($Login) { $arguments += @('-u', $Login) }
    if ($Json) {
        $bodyFile = [IO.Path]::GetTempFileName()
        [IO.File]::WriteAllText($bodyFile, $Json, (New-Object Text.UTF8Encoding($false)))
        $arguments += @('-H', 'Content-Type: application/json', '-X', 'POST', '--data-binary', "@$bodyFile")
    }
    if ($Method) { $arguments += @('-X', $Method) }
    $arguments += $Url
    $code = (& $Curl @arguments) -join ''
    $body = if (Test-Path $out) { [IO.File]::ReadAllText($out) } else { '' }
    Remove-Item $out -ErrorAction SilentlyContinue
    if ($bodyFile) { Remove-Item $bodyFile -ErrorAction SilentlyContinue }
    return @{ Code = $code; Body = $body }
}

function ConvertFrom-JsonSafe([string]$Text) {
    try { return ($Text | ConvertFrom-Json) } catch { return $null }
}

function Test-SunshineUp { return ((Invoke-Curl "$Sunshine/api/configLocale" $null $null 5).Code -ne '000') }

function Protect-Text([string]$Text) {
    try { return (ConvertFrom-SecureString (ConvertTo-SecureString $Text -AsPlainText -Force)) } catch { return "plain:$Text" }
}
function Unprotect-Text([string]$Text) {
    if ($Text.StartsWith('plain:')) { return $Text.Substring(6) }
    try {
        $secure = ConvertTo-SecureString $Text
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
    } catch { return '' }
}

if (-not (Test-Path $Curl)) { Stop-Here 'this needs curl.exe, which comes with Windows 10 (2018) and later.' }
if ($FrogTV -notmatch '^https?://') {
    $typed = Read-Host 'Address shown on the TV (for example 192.168.1.50)'
    $FrogTV = 'http://' + ($typed -replace '^http://', '')
    if ($FrogTV -notmatch ':\d+$') { $FrogTV = "$FrogTV`:8765" }
}

if ($Only -ne 'screens') {
    $info = ConvertFrom-JsonSafe (Invoke-Curl "$FrogTV/api/info").Body
    if (-not $info -or -not $info.name) { Stop-Here "the FrogTV box at $FrogTV did not answer. Is the TV box on, and on the same network?" }
    $BoxName = [string]$info.name
    Say "Found your TV box: $BoxName"
}

# ---------------------------------------------------------------- 1. Sunshine
if (-not (Test-SunshineUp)) {
    $service = Get-Service -Name 'SunshineService' -ErrorAction SilentlyContinue
    if (-not $service) {
        if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
            Stop-Here 'Sunshine is not installed, and this PC has no winget to install it. Install Sunshine from https://app.lizardbyte.dev/Sunshine and run this again.'
        }
        Say 'Installing Sunshine (Windows will ask for permission)...'
        & winget install --exact --id LizardByte.Sunshine --silent --accept-package-agreements --accept-source-agreements
        if ($LASTEXITCODE -ne 0) { Stop-Here 'Sunshine could not be installed. Install it from https://app.lizardbyte.dev/Sunshine and run this again.' }
    } elseif ($service.Status -ne 'Running') {
        Say 'Starting Sunshine (Windows may ask for permission)...'
        try { Start-Process -FilePath 'sc.exe' -ArgumentList 'start', 'SunshineService' -Verb RunAs -Wait } catch { }
    }
    $waited = 0
    while (-not (Test-SunshineUp)) {
        $waited += 2
        if ($waited -ge 90) { Stop-Here 'Sunshine did not start. Restart the PC and run this again.' }
        Start-Sleep -Seconds 2
    }
}
Say 'Sunshine is running.'

# ---------------------------------------------------------------- 2. Sunshine's login
$login = ''
if (Test-Path $LoginFile) { $login = Unprotect-Text ((Get-Content $LoginFile -TotalCount 1) -as [string]) }
if (-not $login -or (Invoke-Curl "$Sunshine/api/config" $login).Code -ne '200') {
    $login = ''
    $newPass = ([guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')).Substring(0, 24)
    $body = @{ currentUsername = ''; currentPassword = ''; newUsername = 'frogtv'; newPassword = $newPass; confirmNewPassword = $newPass } | ConvertTo-Json -Compress
    [void](Invoke-Curl "$Sunshine/api/password" $null $body)
    if ((Invoke-Curl "$Sunshine/api/config" "frogtv:$newPass").Code -eq '200') {
        $login = "frogtv:$newPass"
        Say "Sunshine's settings page had no login yet. One was created and saved for next time."
    } else {
        Say "Sunshine's settings page already has a login. Please type it (it stays on this PC)."
        $user = Read-Host 'Sunshine username'
        $secure = Read-Host 'Sunshine password' -AsSecureString
        $pass = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
        $login = "$user`:$pass"
        if ((Invoke-Curl "$Sunshine/api/config" $login).Code -ne '200') { Stop-Here 'Sunshine did not accept that login.' }
    }
    New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
    Set-Content -Path $LoginFile -Value (Protect-Text $login)
}

# ---------------------------------------------------------------- 3. introduce PC and TV
if ($Only -ne 'screens') {
    $thisName = ([string]$env:COMPUTERNAME)
    if (-not $thisName) { $thisName = [Net.Dns]::GetHostName() }
    $thisName = ($thisName -replace '["\\]', '')
    if ($thisName.Length -gt 40) { $thisName = $thisName.Substring(0, 40) }

    $reply = Invoke-Curl "$FrogTV/api/pair/start" $null (@{ name = $thisName } | ConvertTo-Json -Compress)
    $started = ConvertFrom-JsonSafe $reply.Body
    if (-not $started -or -not $started.id) {
        if ($started -and $started.error -eq 'busy') { Stop-Here 'the TV is busy adding another computer. Try again in a minute.' }
        Stop-Here 'the TV did not accept the request.'
    }
    $request = [string]$started.id

    Say '>>> Look at the TV now and choose Allow with the remote. <<<'

    $tries = 0
    $waited = 0
    $announced = $false
    while ($true) {
        Start-Sleep -Seconds 2
        $waited += 2
        $status = ConvertFrom-JsonSafe (Invoke-Curl "$FrogTV/api/pair/status?id=$request").Body
        $state = if ($status) { [string]$status.state } else { '' }
        if ($state -eq 'waiting_tv' -or $state -eq 'starting') {
            # still waiting for the person at the TV
        } elseif ($state -eq 'pin') {
            $pin = [string]$status.pin
            if ($pin -and $tries -lt 6) {
                $tries += 1
                if (-not $announced) { Say 'Allowed on the TV. Finishing...'; $announced = $true }
                $pending = ConvertFrom-JsonSafe (Invoke-Curl "$Sunshine/api/pin" $login).Body
                if ($pending -and ($pending.PSObject.Properties.Name -contains 'pairings')) {
                    # Newer Sunshine: the waiting request has to be named.
                    $waiting = @($pending.pairings)
                    if ($waiting.Count -gt 0) {
                        $body = @{ pairing_id = [string]$waiting[0].id; pin = $pin; name = "FrogTV $BoxName" } | ConvertTo-Json -Compress
                        [void](Invoke-Curl "$Sunshine/api/pin" $login $body 30)
                    }
                } else {
                    $body = @{ pin = $pin; name = "FrogTV $BoxName" } | ConvertTo-Json -Compress
                    [void](Invoke-Curl "$Sunshine/api/pin" $login $body 30)
                }
            }
        } elseif ($state -eq 'paired') {
            Say "Done. `"$thisName`" is now in the Remote Desktop list on $BoxName."
            Say 'Tip: to use it away from home too, install Tailscale on this PC and turn on "Use when you''re away from home" on the TV.'
            break
        } elseif ($state -eq 'denied') {
            Stop-Here 'the request was not allowed on the TV.'
        } elseif ($state -eq 'failed') {
            Stop-Here "the TV could not finish ($($status.error)). Check that no firewall blocks Sunshine, then run this again."
        } else {
            Stop-Here 'lost contact with the TV.'
        }
        if ($waited -ge 200) { Stop-Here 'this took too long. Run it again.' }
    }
}

# ---------------------------------------------------------------- 4. this PC's screens
$ProgramDir = if ($env:FROGTV_PROGRAM_DIR) { $env:FROGTV_PROGRAM_DIR } else { Join-Path $env:ProgramData 'FrogTV' }
$Helper = Join-Path $ProgramDir 'frogtv-screens.ps1'
# Sunshine starts the helper with Windows PowerShell, which every Windows 10 and 11 PC has.
$WindowsPowerShell = if ($env:FROGTV_POWERSHELL) { $env:FROGTV_POWERSHELL } else { Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe' }

function Invoke-Helper([string]$HelperMode) {
    $text = (& $WindowsPowerShell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $Helper -Mode $HelperMode 2>&1 | Out-String).Trim()
    $answer = ConvertFrom-JsonSafe $text
    if ($null -eq $answer -and $text) {
        $short = ($text -split "`n")[0]
        if ($short.Length -gt 160) { $short = $short.Substring(0, 160) }
        return [pscustomobject]@{ ok = $false; error = $short }
    }
    return $answer
}

function Test-OursApp($App) {
    foreach ($step in @($App.'prep-cmd')) { if ([string]$step.do -match 'frogtv-screens\.ps1') { return $true } }
    return $false
}

# Takes FrogTV's earlier "Screen N" entries out of Sunshine (from the end, so the places stay right).
function Remove-ScreenApps {
    $apps = @((ConvertFrom-JsonSafe (Invoke-Curl "$Sunshine/api/apps" $login).Body).apps)
    for ($i = $apps.Count - 1; $i -ge 0; $i--) {
        if (Test-OursApp $apps[$i]) { [void](Invoke-Curl "$Sunshine/api/apps/$i" $login $null 10 'DELETE') }
    }
}

# "left", "middle", "right" (or top and bottom) when the screens stand in one row; nothing otherwise.
function Get-PlaceWords($List) {
    $count = $List.Count
    $none = @(1..$count | ForEach-Object { '' })
    if ($count -lt 2 -or $count -gt 3) { return $none }
    $row = $true; $column = $true
    for ($i = 1; $i -lt $count; $i++) {
        if ($List[$i].x -lt $List[$i - 1].x + $List[$i - 1].width - 64) { $row = $false }
        if ($List[$i].y -lt $List[$i - 1].y + $List[$i - 1].height - 64) { $column = $false }
    }
    if ($row) { if ($count -eq 2) { return @('left', 'right') } else { return @('left', 'middle', 'right') } }
    if ($column) { if ($count -eq 2) { return @('top', 'bottom') } else { return @('top', 'middle', 'bottom') } }
    return $none
}

# Sunshine shows one fixed screen when its "Output Name" is set; the TV can only choose when it is empty.
function Clear-FixedScreen {
    $config = ConvertFrom-JsonSafe (Invoke-Curl "$Sunshine/api/config" $login).Body
    if (-not $config) { return $true }
    $fixed = [string]$config.output_name
    if (-not $fixed) { return $true }
    Say "Sunshine is set to always show one screen ($fixed). For the TV to choose, that setting has to be empty."
    $answer = Ask 'Empty it now? Sunshine restarts, so a stream from this PC stops for a moment. [Y/n]'
    if ($answer -match '^\s*[nN]') { return $false }
    $kept = [ordered]@{}
    foreach ($property in $config.PSObject.Properties) {
        if ($property.Name -notin 'status', 'platform', 'version', 'update_defaults', 'output_name') { $kept[$property.Name] = $property.Value }
    }
    if ((Invoke-Curl "$Sunshine/api/config" $login ($kept | ConvertTo-Json -Depth 5 -Compress)).Code -ne '200') {
        Say 'Sunshine did not take the change. Empty "Output Name" on Sunshine''s Audio/Video settings page by hand.'
        return $false
    }
    [void](Invoke-Curl "$Sunshine/api/restart" $login '{}' 5)
    Say 'Sunshine is restarting...'
    Start-Sleep -Seconds 3
    $waited = 3
    while (-not (Test-SunshineUp) -and $waited -lt 60) { Start-Sleep -Seconds 2; $waited += 2 }
    return $true
}

function Set-Screens {
    New-Item -ItemType Directory -Force -Path $ProgramDir | Out-Null
    $download = Invoke-Curl "$FrogTV/frogtv-screens.ps1" $null $null 20
    if ($download.Code -ne '200' -or $download.Body -notmatch '# FrogTV screens helper') {
        Say 'Screens: the TV box did not hand over the screens helper, so the TV shows this PC''s main screen.'
        return
    }
    # With a byte order mark, so Windows PowerShell reads the file as UTF-8.
    [IO.File]::WriteAllText($Helper, $download.Body, (New-Object Text.UTF8Encoding($true)))
    $built = Invoke-Helper 'build'
    $screens = Invoke-Helper 'list'
    if (-not $built -or -not $built.ok -or $null -eq $screens -or ($screens -isnot [array] -and -not $screens.gdi)) {
        $why = if ($built -and $built.error) { $built.error } elseif ($screens -and $screens.error) { $screens.error } else { 'no answer' }
        Say "Screens: this PC's screens could not be read ($why). The TV shows the main screen."
        return
    }
    $screens = @($screens)
    if ($screens.Count -lt 2) {
        Remove-ScreenApps
        Say 'This PC has one screen, so the TV shows that one.'
        return
    }
    if (-not (Clear-FixedScreen)) {
        Remove-ScreenApps
        Say 'Screens: left as they are. The TV shows the screen Sunshine is set to.'
        return
    }
    $words = Get-PlaceWords $screens
    $known = @()
    $names = @()
    $start = "`"$WindowsPowerShell`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Helper`""
    Remove-ScreenApps
    for ($i = 0; $i -lt $screens.Count; $i++) {
        $screen = $screens[$i]
        $number = $i + 1
        $label = [string]$screen.name
        if ($label.Length -gt 32) { $label = $label.Substring(0, 32).Trim() }
        $notes = @(@($words[$i], $(if ($screen.primary) { 'main' } else { '' })) | Where-Object { $_ })
        $name = "Screen $number" + $(if ($label) { " - $label" } else { '' }) + $(if ($notes) { ' (' + ($notes -join ', ') + ')' } else { '' })
        $app = [ordered]@{
            name = $name; output = ''; cmd = ''; index = -1
            'exclude-global-prep-cmd' = $false; elevated = $false; 'auto-detach' = $true; 'wait-all' = $true; 'exit-timeout' = 5
            'prep-cmd' = @([ordered]@{ do = "$start -Mode begin -Screen $number"; undo = "$start -Mode end"; elevated = $false })
            detached = @(); 'image-path' = ''
        }
        $reply = Invoke-Curl "$Sunshine/api/apps" $login ($app | ConvertTo-Json -Depth 5 -Compress)
        if ($reply.Code -ne '200') { Say "Sunshine did not take `"$name`" ($($reply.Code))."; continue }
        $known += [ordered]@{ number = $number; key = $screen.key; gdi = $screen.gdi; name = $label
                              x = $screen.x; y = $screen.y; width = $screen.width; height = $screen.height }
        $names += $name
    }
    [IO.File]::WriteAllText((Join-Path $ProgramDir 'screens.json'), (@{ screens = $known } | ConvertTo-Json -Depth 5),
                            (New-Object Text.UTF8Encoding($false)))
    if ($names.Count -eq 0) {
        Say "Screens: Sunshine took none of the screen entries, so the TV shows this PC's main screen."
        return
    }
    Say ("The TV can now show any of this PC's {0} screens:" -f $names.Count)
    foreach ($name in $names) { Write-Host "   $name" }
    Write-Host 'While the TV shows one, it is the main screen and every window is brought to it; all of it goes'
    Write-Host 'back when you leave on the TV. Ctrl+Alt+Shift+Home brings over windows that open later.'
    Write-Host 'Windows of programs that run as administrator stay on their own screen: Windows protects them,'
    Write-Host 'and FrogTV leaves them alone to keep this PC safe. Win+Shift+Left or Right arrow moves one by hand.'
}

# The PC is added either way; screens are a bonus, so a problem here does not undo that.
try { Set-Screens } catch { Say "Screens: not set up ($($_.Exception.Message)). The TV shows this PC's main screen." }
