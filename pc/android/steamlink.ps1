# FrogTV: put Steam Link on the Android side of a FrogTV box, from a Windows PC on the same network.
#
# Before you run it: on FrogTV open "Android apps" (or Power > Restart into Android), so the box shows Android.
#
# What it does, in order:
#   1. Fetches FrogTV's set-up script and the small FrogTV helper app from FrogTV's update site, and checks both
#      against the checksums written below.
#   2. Runs that script. It gets Google's adb tool if this PC has none, installs the helper and Valve's Steam Link
#      (fetched from Valve) on the box, has the box ask once whether the helper may restart it, and then restarts
#      the box, which starts FrogTV.
# After that, Steam Link has a tile in More apps on FrogTV's home screen.
#
# It talks to FrogTV's update site, Google (adb), Valve (Steam Link) and the box on your network. Nothing else.

& {
    $ErrorActionPreference = 'Stop'
    $base = if ($env:FROGTV_URL) { $env:FROGTV_URL } else { 'https://raw.githubusercontent.com/frogman377/frogtv-updates/53d6af361d52244d04bd4594e83c895ae5e03fe9/pc/android' }
    $state = if ($env:FROGTV_STATE_DIR) { $env:FROGTV_STATE_DIR } else { Join-Path $env:LOCALAPPDATA 'FrogTV' }
    $folder = Join-Path $state 'android-side'
    $files = @(
        @{ Name = 'Install-GoogleTVHelper.ps1'; Sum = '82363192a99921da122a12ee5563f978138c4f3785e919a4fa6badf07685b4da' },
        @{ Name = 'FrogTV-GoogleTV-helper-0.1.1.apk'; Sum = '6f3e95b5bbb5be0eb56039ef6fdc53c8f18c5ab2f0cc9d790dcc6b692eb9660e' }
    )
    Write-Host ''
    Write-Host '  FrogTV: Steam Link for the Android side of your box' -ForegroundColor Green
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    $oldProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        foreach ($f in $files) {
            $to = Join-Path $folder $f.Name
            try { Invoke-WebRequest -Uri "$base/$($f.Name)" -OutFile $to -UseBasicParsing }
            catch { Write-Host "  STOPPED: could not fetch $($f.Name) ($($_.Exception.Message)). Is this PC online?" -ForegroundColor Red; return }
            if ((Get-FileHash -Algorithm SHA256 -Path $to).Hash.ToLower() -ne $f.Sum) {
                Remove-Item -Force $to
                Write-Host "  STOPPED: $($f.Name) is not the file FrogTV published. Nothing was run." -ForegroundColor Red
                return
            }
        }
    } finally {
        $ProgressPreference = $oldProgress
    }
    $shell = (Get-Process -Id $PID).Path
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $folder 'Install-GoogleTVHelper.ps1'), '-SteamLink')
    if ("$FrogTVBox" -match '^[A-Za-z0-9._:-]+$') { $arguments += @('-Box', "$FrogTVBox") }
    & $shell @arguments
}
