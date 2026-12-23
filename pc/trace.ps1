# FrogTV: watches where this PC's windows go while a screen is shown and put back again.
#
# A one-off check for one question: which windows slide back after FrogTV's screens helper moved them, and
# when. It shows screen 2 as the TV would, watches for a while, puts everything back and watches again. It
# reads window places only: programs are named, window titles are never read. Nothing is sent anywhere; the
# result is printed and put on the clipboard.
$FrogDir = if ($env:FROGTV_PROGRAM_DIR) { $env:FROGTV_PROGRAM_DIR } else { Join-Path $env:ProgramData 'FrogTV' }
$FrogLog = Join-Path $(if ($env:FROGTV_SCREENS_USER_DIR) { $env:FROGTV_SCREENS_USER_DIR } else { Join-Path $env:LOCALAPPDATA 'FrogTV' }) 'screens.log'

function Watch-FrogTVWindows([string]$Screen = '2', [double]$During = 14, [double]$After = 20) {
    $ErrorActionPreference = 'Stop'
    $helper = Join-Path $FrogDir 'frogtv-screens.ps1'
    $dll = Get-ChildItem -Path $FrogDir -Filter 'frogtv-screens-*.dll' | Sort-Object LastWriteTime | Select-Object -Last 1
    if (-not (Test-Path $helper) -or -not $dll) { Write-Host 'FrogTV''s screens helper is not set up on this PC.'; return }
    if (-not ('FrogTVScreens.Screens' -as [type])) { Add-Type -Path $dll.FullName }
    if (-not ('FrogTVTrace.Look' -as [type])) {
        Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
namespace FrogTVTrace
{
    public static class Look
    {
        [StructLayout(LayoutKind.Sequential)]
        struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct INFO
        {
            public int Size; public RECT Bounds; public RECT Work; public uint Flags;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Device;
        }
        delegate bool Each(IntPtr monitor, IntPtr dc, IntPtr rect, IntPtr data);
        [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr dc, IntPtr clip, Each each, IntPtr data);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        static extern bool GetMonitorInfo(IntPtr monitor, ref INFO info);
        [DllImport("user32.dll")] static extern bool IsWindowArranged(IntPtr hwnd);

        //: Every screen: name, corner, * for the main one, and how much of its bottom, top, left, right is taken.
        public static string Screens()
        {
            List<string> found = new List<string>();
            Each each = delegate(IntPtr monitor, IntPtr dc, IntPtr rect, IntPtr data)
            {
                INFO info = new INFO();
                info.Size = Marshal.SizeOf(typeof(INFO));
                if (GetMonitorInfo(monitor, ref info))
                    found.Add(string.Format("{0}{1} {2},{3} bar {4}", info.Device.Replace(@"\\.\DISPLAY", "D"),
                        (info.Flags & 1) != 0 ? "*" : "", info.Bounds.Left, info.Bounds.Top,
                        (info.Bounds.Bottom - info.Work.Bottom) + (info.Work.Top - info.Bounds.Top) +
                        (info.Work.Left - info.Bounds.Left) + (info.Bounds.Right - info.Work.Right)));
                return true;
            };
            EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, each, IntPtr.Zero);
            found.Sort(StringComparer.Ordinal);
            return string.Join("; ", found.ToArray());
        }

        //: Whether Windows counts the window as snapped ("?" on Windows versions that do not say).
        public static string Snapped(long handle)
        {
            try { return IsWindowArranged(new IntPtr(handle)) ? "snapped " : ""; }
            catch (Exception) { return "? "; }
        }
    }
}
'@
    }
    $lines = New-Object Collections.ArrayList
    $names = @{}
    $numbers = @{}
    $last = @{}
    $screens = ''
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $say = { param($text) [void]$lines.Add($text); Write-Host $text }

    $look = {
        $now = $clock.Elapsed.TotalSeconds
        # Windows() first: it makes this thread see real pixels, on every screen.
        $wins = @([FrogTVScreens.Screens]::Windows())
        $text = [FrogTVTrace.Look]::Screens()
        if ($text -ne $script:FrogTVScreensWere) { & $say ('{0,5:N1} SCREENS {1}' -f $now, $text); $script:FrogTVScreensWere = $text }
        $changes = New-Object Collections.ArrayList
        $here = @{}
        foreach ($win in $wins) {
            $key = [string]$win.Handle
            $here[$key] = $true
            if (-not $names.ContainsKey($key)) {
                $name = $win.ClassName
                try { $name = (Get-Process -Id $win.ProcessId -ErrorAction Stop).ProcessName } catch { }
                $names[$key] = $name
                $numbers[$key] = $numbers.Count + 1
            }
            $state = @('', 'min ', 'max ')[$win.State]
            if ($win.State -eq 0) { $state = [FrogTVTrace.Look]::Snapped($win.Handle) }
            $place = '{0} {1}' -f ($win.Monitor -replace '^\\\\\.\\DISPLAY', 'D'), $state
            if ($win.State -ne 1) { $place += '{0},{1} {2}x{3}' -f $win.Left, $win.Top, ($win.Right - $win.Left), ($win.Bottom - $win.Top) }
            $place = $place.Trim()
            if ($last[$key] -ne $place) {
                [void]$changes.Add(('#{0} {1} {2}' -f $numbers[$key], $names[$key], $place))
                $last[$key] = $place
            }
        }
        foreach ($key in @($last.Keys)) {
            if (-not $here.ContainsKey($key)) { [void]$changes.Add(('#{0} {1} gone' -f $numbers[$key], $names[$key])); $last.Remove($key) }
        }
        if ($changes.Count -gt 0) { & $say ('{0,5:N1} {1}' -f $now, ($changes -join ' | ')) }
    }

    $run = {
        param([string[]]$More, [double]$Seconds)
        $shell = (Get-Process -Id $PID).Path
        $options = @{ FilePath = $shell; PassThru = $true
                      ArgumentList = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "`"$helper`"") + $More }
        if ($PSVersionTable.PSEdition -ne 'Core' -or $IsWindows) { $options.WindowStyle = 'Hidden' }
        & $say ('{0,5:N1} --- {1}' -f $clock.Elapsed.TotalSeconds, ($More -join ' '))
        $process = Start-Process @options
        $done = $null
        while ($true) {
            & $look
            if ($null -eq $done -and $process.HasExited) {
                $done = $clock.Elapsed.TotalSeconds
                & $say ('{0,5:N1} --- {1} is done' -f $done, $More[1])
            }
            if ($null -ne $done -and $clock.Elapsed.TotalSeconds - $done -ge $Seconds) { break }
            Start-Sleep -Milliseconds 60
        }
    }

    Write-Host 'Watching for about 45 seconds. Please leave the mouse and keyboard alone until it says it is done.'
    $before = 0
    if (Test-Path $FrogLog) { $before = @(Get-Content $FrogLog).Count }
    $script:FrogTVScreensWere = ''
    & $say ('FrogTV window trace; Windows {0}; {1}' -f [Environment]::OSVersion.Version, $dll.Name)
    & $look
    try { & $run @('-Mode', 'begin', '-Screen', $Screen) $During } finally { & $run @('-Mode', 'end') $After }
    & $say '--- the helper''s own log'
    foreach ($line in @(Get-Content $FrogLog | Select-Object -Skip $before)) { & $say $line }
    try { Set-Clipboard -Value ($lines -join "`r`n") -ErrorAction Stop; Write-Host "`nDone. The result is on the clipboard: paste it with Ctrl+V." }
    catch { Write-Host "`nDone. Please copy everything above from 'FrogTV window trace'." }
}

Watch-FrogTVWindows
