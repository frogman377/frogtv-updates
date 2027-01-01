# FrogTV screens helper for Windows.
#
# Lets a FrogTV box show any one of this PC's screens, and brings every window to the screen you
# see on the TV. FrogTV's set-up (connect.ps1 or screens.ps1 from the TV box) puts this file in
# C:\ProgramData\FrogTV and adds one "Screen N" entry per screen to Sunshine. Sunshine runs it, as
# you, when the TV starts or leaves one of those entries:
#
#   -Mode begin -Screen N   remembers which screen is the main one and where every window is,
#                           makes screen N the main one (Sunshine shows the main screen), and
#                           brings every window to it. While the TV shows it, windows that open on
#                           another screen are brought over too, and Ctrl+Alt+Shift+Home brings
#                           over every window at once.
#   -Mode end               puts the main screen and every window back where they were. Each window
#                           goes back to its place on its own screen, and for a few seconds more the
#                           helper checks that the windows stay there. If Windows will not move the
#                           screens back, what they were like is kept, and the next end tries again
#                           (the end of the next stream, or this file run by hand with -Mode end).
#
# Other modes: list (this PC's screens, as JSON), gather (bring every window to the main screen
# now), build (prepare the compiled part once), listen (brings over windows that are on another
# screen, and the Ctrl+Alt+Shift+Home key; begin starts it and end stops it), settle (the check
# after the end; end starts it).
#
# Windows does not let a program move the windows of a program that runs as administrator: those
# stay where they are, and the log names them. FrogTV leaves it at that on purpose: moving them would
# take a helper that itself runs as administrator. By hand, Win+Shift+Left or Right arrow moves the
# window you are in to the next screen.
#
# The screens are set the way Windows' own Settings does it, in one step; if Windows refuses that,
# screen by screen. Either way the helper checks afterwards that the screens stand as asked.
#
# It never stops a stream: problems go to %LOCALAPPDATA%\FrogTV\screens.log and the TV then shows
# the PC's main screen as it is.

param(
    [ValidateSet('list', 'begin', 'end', 'gather', 'build', 'listen', 'settle')]
    [string]$Mode = 'list',
    [string]$Screen = '',
    [string]$Session = ''
)

$ErrorActionPreference = 'Stop'
#: The Remote Desktop version this file came with; the log says it, so that a log tells which helper wrote it.
$HelperVersion = '0.3.27'
$Here = if ($PSScriptRoot) { $PSScriptRoot } else { Join-Path $env:ProgramData 'FrogTV' }
$UserDir = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'FrogTV'
if ($env:FROGTV_SCREENS_USER_DIR) { $UserDir = $env:FROGTV_SCREENS_USER_DIR }
$StatePath = Join-Path $UserDir 'screens-session.json'
$LogPath = Join-Path $UserDir 'screens.log'
$AfterPath = Join-Path $UserDir 'screens-after.json'
$ReadyPath = Join-Path $UserDir 'screens-ready.txt'
$ScreensPath = Join-Path $Here 'screens.json'
$KeyText = 'Ctrl+Alt+Shift+Home'
#: Seconds the listener waits between checks that the stream it belongs to is still on.
$ListenCheck = 15
#: After a switch of the main screen Windows is busy with its windows and taskbars for some seconds (seven to
#: nine on a PC with four screens and twenty windows), and programs get to it later still. Begin and end give
#: Windows $SwitchPause milliseconds and then ask each window once, as soon as Windows itself has dealt with
#: it (Untouched, in the compiled part). What is left is the listener's: begin, which has the TV waiting, looks
#: again until every window is there or the listener is up ($ReadyPath), and for $LookFor at most. At the end
#: the listener is up already, so one look does.
$SwitchPause = 150
$LookFor = 1500
#: The listener looks for windows that are not on the shown screen: at once, then four times a second for the
#: first twelve seconds (Windows, or a tool that arranges windows, may pull one back whenever the taskbars
#: change), then every $FollowLater milliseconds, for windows that open on another screen.
$FollowLooks = @(0) + (@(250) * 48)
$FollowLater = 2000
if ($env:FROGTV_SCREENS_SETTLE) {   # tests only: other gaps, or "off" for none of those first looks
    $FollowLooks = @($env:FROGTV_SCREENS_SETTLE -split ',' | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ })
}
if ($env:FROGTV_SCREENS_LATER) { $FollowLater = [int]$env:FROGTV_SCREENS_LATER }   # tests only
#: How many milliseconds the listener sleeps at most between two glances at whether its stream is ending.
$ListenTick = 500
#: After the end of a stream the windows are looked at again: every $AfterEvery milliseconds, for at least
#: $AfterLeast and until every window has been in its place for $AfterCalm, but no longer than $AfterLongest.
#: The stream's listener does this (it runs already, so nothing has to start), beside the end itself, which
#: Sunshine waits for and which stays short.
$AfterEvery = 250
$AfterLeast = 6000
$AfterCalm = 2500
$AfterLongest = 20000
if ($env:FROGTV_SCREENS_AFTER) {   # tests only
    $AfterEvery, $AfterLeast, $AfterCalm, $AfterLongest = @($env:FROGTV_SCREENS_AFTER -split ',' | ForEach-Object { [int]$_ })
}
#: How many stream ends try to put the screens back before the record of how they were is dropped.
$EndTries = 3

$NativeSource = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace FrogTVScreens
{
    public class Display
    {
        public string Gdi = "";
        public string Key = "";
        public string Monitor = "";
        public int X;
        public int Y;
        public int Width;
        public int Height;
        public bool Primary;
    }

    public class Win
    {
        public long Handle;
        public int ProcessId;
        public string ClassName = "";
        public int State;            // 0 normal, 1 minimised, 2 maximised
        public bool Snapped;         // normal, but not at its own normal place (snapped to a side)
        public int Flags;
        public int MinX;
        public int MinY;
        public int MaxX;
        public int MaxY;
        public int NormalLeft;       // GetWindowPlacement's normal place (workspace coordinates)
        public int NormalTop;
        public int NormalRight;
        public int NormalBottom;
        public int Left;             // where it really is (screen coordinates)
        public int Top;
        public int Right;
        public int Bottom;
        public string Monitor = "";
        public int MonitorX = int.MinValue;   // its screen's corner when the window was noted (MinValue: not known)
        public int MonitorY = int.MinValue;
        public int OriginX;                   // what Windows counted the normal place from at that time
        public int OriginY;
    }

    //: What came of asking windows over to a screen, or back to their places.
    public class Moves
    {
        public int Moved;                             // windows that were asked to move (-1: no such screen)
        public int Total;                             // windows that were looked at
        public int Away;                              // windows that were not there yet at the last look
        public int Waiting;                           // windows that Windows itself had not dealt with yet, so that they were not asked
        public int Gone;                              // windows that have been closed since they were noted
        public string[] Names = new string[0];        // the windows that were asked, for the log
        public string[] Busy = new string[0];         // windows that were asked and were not there yet at the last look
        public string[] Refused = new string[0];      // "program (why)": windows that Windows would not let this program move
        public long[] RefusedHandles = new long[0];
        public string[] ByHand = new string[0];       // windows that the person is moving: they are left where they are put
    }

    public static class Screens
    {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct DISPLAY_DEVICE
        {
            public int cb;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
            public int StateFlags;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct DEVMODE
        {
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
            public short dmSpecVersion;
            public short dmDriverVersion;
            public short dmSize;
            public short dmDriverExtra;
            public int dmFields;
            public int dmPositionX;
            public int dmPositionY;
            public int dmDisplayOrientation;
            public int dmDisplayFixedOutput;
            public short dmColor;
            public short dmDuplex;
            public short dmYResolution;
            public short dmTTOption;
            public short dmCollate;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
            public short dmLogPixels;
            public int dmBitsPerPel;
            public int dmPelsWidth;
            public int dmPelsHeight;
            public int dmDisplayFlags;
            public int dmDisplayFrequency;
            public int dmICMMethod;
            public int dmICMIntent;
            public int dmMediaType;
            public int dmDitherType;
            public int dmReserved1;
            public int dmReserved2;
            public int dmPanningWidth;
            public int dmPanningHeight;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct POINT { public int X; public int Y; }

        [StructLayout(LayoutKind.Sequential)]
        struct RECT { public int Left; public int Top; public int Right; public int Bottom; }

        [StructLayout(LayoutKind.Sequential)]
        struct WINDOWPLACEMENT
        {
            public int length;
            public int flags;
            public int showCmd;
            public POINT ptMinPosition;
            public POINT ptMaxPosition;
            public RECT rcNormalPosition;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct MONITORINFOEX
        {
            public int cbSize;
            public RECT rcMonitor;
            public RECT rcWork;
            public int dwFlags;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szDevice;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct MSG
        {
            public IntPtr hwnd;
            public uint message;
            public UIntPtr wParam;
            public IntPtr lParam;
            public uint time;
            public POINT pt;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }

        delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr data);
        delegate bool MonitorEnumProc(IntPtr monitor, IntPtr dc, ref RECT rect, IntPtr data);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        static extern bool EnumDisplayDevices(string device, uint index, ref DISPLAY_DEVICE info, uint flags);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        static extern bool EnumDisplaySettings(string device, int mode, ref DEVMODE info);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        static extern int ChangeDisplaySettingsEx(string device, ref DEVMODE info, IntPtr hwnd, uint flags, IntPtr param);
        [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "ChangeDisplaySettingsExW")]
        static extern int ApplyDisplaySettings(IntPtr device, IntPtr info, IntPtr hwnd, uint flags, IntPtr param);
        // Windows' newer display calls. Their lists are handled as plain bytes: only a screen's place is
        // changed in them, everything else goes back to Windows exactly as it came.
        [DllImport("user32.dll")]
        static extern int GetDisplayConfigBufferSizes(uint flags, out uint paths, out uint modes);
        [DllImport("user32.dll")]
        static extern int QueryDisplayConfig(uint flags, ref uint paths, [In, Out] byte[] pathList, ref uint modes,
                                             [In, Out] byte[] modeList, IntPtr topology);
        [DllImport("user32.dll")]
        static extern int SetDisplayConfig(uint paths, [In] byte[] pathList, uint modes, [In] byte[] modeList, uint flags);
        [DllImport("user32.dll")]
        static extern int DisplayConfigGetDeviceInfo([In, Out] byte[] packet);
        [DllImport("user32.dll")]
        static extern bool EnumDisplayMonitors(IntPtr dc, IntPtr clip, MonitorEnumProc callback, IntPtr data);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        static extern bool GetMonitorInfo(IntPtr monitor, ref MONITORINFOEX info);
        [DllImport("user32.dll")]
        static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint flags);
        [DllImport("user32.dll")]
        static extern IntPtr MonitorFromRect(ref RECT rect, uint flags);
        [DllImport("user32.dll")]
        static extern bool EnumWindows(EnumWindowsProc callback, IntPtr data);
        [DllImport("user32.dll")]
        static extern bool IsWindow(IntPtr hwnd);
        [DllImport("user32.dll")]
        static extern bool IsWindowVisible(IntPtr hwnd);
        [DllImport("user32.dll")]
        static extern bool IsIconic(IntPtr hwnd);
        [DllImport("user32.dll")]
        static extern bool IsZoomed(IntPtr hwnd);
        [DllImport("user32.dll")]
        static extern IntPtr GetWindow(IntPtr hwnd, uint command);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        static extern int GetWindowLong(IntPtr hwnd, int index);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        static extern int GetClassName(IntPtr hwnd, StringBuilder name, int size);
        [DllImport("user32.dll")]
        static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint processId);
        [DllImport("user32.dll")]
        static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
        [DllImport("user32.dll")]
        static extern bool GetWindowPlacement(IntPtr hwnd, ref WINDOWPLACEMENT placement);
        [DllImport("user32.dll", SetLastError = true)]
        static extern bool SetWindowPlacement(IntPtr hwnd, ref WINDOWPLACEMENT placement);
        [DllImport("user32.dll", SetLastError = true)]
        static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int width, int height, uint flags);
        [DllImport("user32.dll", SetLastError = true)]
        static extern bool ShowWindowAsync(IntPtr hwnd, int command);
        [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint message, UIntPtr wParam, IntPtr lParam, uint flags,
                                                uint milliseconds, out UIntPtr result);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        static extern IntPtr GetProp(IntPtr hwnd, string name);
        [DllImport("user32.dll")]
        static extern short GetAsyncKeyState(int key);
        [DllImport("user32.dll")]
        static extern bool GetLastInputInfo(ref LASTINPUTINFO info);
        [DllImport("dwmapi.dll")]
        static extern int DwmGetWindowAttribute(IntPtr hwnd, int attribute, out int value, int size);
        [DllImport("user32.dll")]
        static extern bool RegisterHotKey(IntPtr hwnd, int id, uint modifiers, uint key);
        [DllImport("user32.dll")]
        static extern bool UnregisterHotKey(IntPtr hwnd, int id);
        [DllImport("user32.dll")]
        static extern int GetMessage(out MSG message, IntPtr hwnd, uint first, uint last);
        [DllImport("user32.dll")]
        static extern UIntPtr SetTimer(IntPtr hwnd, UIntPtr id, uint milliseconds, IntPtr callback);
        [DllImport("user32.dll")]
        static extern bool KillTimer(IntPtr hwnd, UIntPtr id);
        [DllImport("user32.dll")]
        static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
        [DllImport("user32.dll")]
        static extern uint GetDpiForWindow(IntPtr hwnd);
        [DllImport("user32.dll")]
        static extern IntPtr GetWindowDpiAwarenessContext(IntPtr hwnd);
        [DllImport("user32.dll")]
        static extern int GetAwarenessFromDpiAwarenessContext(IntPtr context);
        [DllImport("shcore.dll")]
        static extern int GetDpiForMonitor(IntPtr monitor, int kind, out uint dpiX, out uint dpiY);
        [DllImport("user32.dll")]
        static extern bool SetProcessDPIAware();
        [DllImport("kernel32.dll")]
        static extern ulong GetTickCount64();
        [DllImport("kernel32.dll")]
        static extern IntPtr OpenProcess(uint access, bool inherit, uint processId);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        static extern bool QueryFullProcessImageName(IntPtr process, uint flags, StringBuilder name, ref uint size);
        [DllImport("kernel32.dll")]
        static extern bool CloseHandle(IntPtr handle);

        const uint EDD_GET_DEVICE_INTERFACE_NAME = 1;
        const int ATTACHED_TO_DESKTOP = 0x1;
        const int MONITOR_ACTIVE = 0x1;
        const int PRIMARY_DEVICE = 0x4;
        const int MIRRORING_DRIVER = 0x8;
        const int ENUM_CURRENT_SETTINGS = -1;
        const int DM_POSITION = 0x20;
        const uint CDS_UPDATEREGISTRY = 0x1;
        const uint CDS_SET_PRIMARY = 0x10;
        const uint CDS_NORESET = 0x10000000;
        const uint QDC_ONLY_ACTIVE_PATHS = 0x2;
        const uint QDC_VIRTUAL_MODE_AWARE = 0x10;
        const uint SDC_USE_SUPPLIED_DISPLAY_CONFIG = 0x20;
        const uint SDC_APPLY = 0x80;
        const uint SDC_SAVE_TO_DATABASE = 0x200;
        const uint SDC_VIRTUAL_MODE_AWARE = 0x8000;
        const int ERROR_INSUFFICIENT_BUFFER = 122;
        const int ERROR_ACCESS_DENIED = 5;
        const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;
        const uint MONITOR_DEFAULTTONULL = 0;
        public const int MaxAsks = 9;         // how often one window is asked over to the shown screen
        public static int AskAgain = 2000;    // milliseconds of quiet before a maximised window is asked a second time (see Due)
        public static int CalmFor = 2000;     // milliseconds without a change of the screens or taskbars that count as calm
        const int DownWait = 2000;            // milliseconds a window that is being put down may stand where it stood (see Due)
        const int ScaleWait = 1500;           // milliseconds a program gets to adapt a window to its screen's scaling (see Due)
        const int PATH_BYTES = 72;            // sizeof(DISPLAYCONFIG_PATH_INFO)
        const int MODE_BYTES = 64;            // sizeof(DISPLAYCONFIG_MODE_INFO)
        const int MODE_ID = 4;                //   .id
        const int MODE_ADAPTER = 8;           //   .adapterId (8 bytes)
        const int MODE_SOURCE_X = 28;         //   .sourceMode.position.x
        const int MODE_SOURCE_Y = 32;         //   .sourceMode.position.y
        const int MODE_IS_SOURCE = 1;         // DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE
        const int NAME_BYTES = 84;            // sizeof(DISPLAYCONFIG_SOURCE_DEVICE_NAME)
        const int NAME_ADAPTER = 8;           //   .header.adapterId
        const int NAME_ID = 16;               //   .header.id
        const int NAME_TEXT = 20;             //   .viewGdiDeviceName (32 UTF-16 characters)
        const int GET_SOURCE_NAME = 1;        // DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME
        const uint MONITOR_DEFAULTTONEAREST = 2;
        const int MONITORINFOF_PRIMARY = 1;
        const int GWL_STYLE = -16;
        const int GWL_EXSTYLE = -20;
        const int WS_CHILD = 0x40000000;
        const int WS_CAPTION = 0x00C00000;
        const int WS_EX_TOOLWINDOW = 0x80;
        const int WS_EX_TRANSPARENT = 0x20;
        const int WS_EX_APPWINDOW = 0x40000;
        const int WS_EX_NOACTIVATE = 0x08000000;
        const int WS_EX_TOPMOST = 0x8;
        const uint GW_OWNER = 4;
        const int DWMWA_CLOAKED = 14;
        const int WPF_ASYNCWINDOWPLACEMENT = 0x4;
        const int WPF_RESTORETOMAXIMIZED = 0x2;
        const int SW_SHOWMINNOACTIVE = 7;
        const int SW_SHOWNOACTIVATE = 4;
        const int SW_MAXIMIZE = 3;
        const int SW_SHOWMAXIMIZED = 3;
        const uint SWP_NOSIZE = 0x1;
        const uint SWP_NOMOVE = 0x2;
        const uint SWP_NOZORDER = 0x4;
        const uint SWP_NOACTIVATE = 0x10;
        const uint SWP_NOOWNERZORDER = 0x200;
        const uint SWP_ASYNCWINDOWPOS = 0x4000;
        const uint WM_NULL = 0;
        const uint SMTO_ABORTIFHUNG = 0x2;
        const uint AnswerWait = 60;           // milliseconds a program gets to answer that it is listening
        const int VK_LBUTTON = 0x1;
        const int VK_LWIN = 0x5B;
        const int VK_RWIN = 0x5C;
        const uint WM_HOTKEY = 0x312;
        const uint WM_TIMER = 0x113;
        const uint MOD_ALT = 0x1;
        const uint MOD_CONTROL = 0x2;
        const uint MOD_SHIFT = 0x4;
        const uint MOD_NOREPEAT = 0x4000;
        const uint VK_HOME = 0x24;
        const int HOTKEY_ID = 0x4654;

        //: Shell windows that are never moved (the taskbars, the desktop itself, pop-up menus).
        static readonly string[] ShellClasses = {
            "Progman", "WorkerW", "Shell_TrayWnd", "Shell_SecondaryTrayWnd", "NotifyIconOverflowWindow",
            "TopLevelWindowForOverflowXamlIsland", "XamlExplorerHostIslandWindow", "Windows.UI.Core.CoreWindow",
            "ApplicationManager_DesktopShellWindow", "Shell_InputSwitchTopLevelWindow", "MultitaskingViewFrame",
            "ForegroundStaging", "TaskListThumbnailWnd", "EdgeUiInputTopWndClass", "#32768", "tooltips_class32",
            "SysShadow"
        };

        class MonitorData
        {
            public IntPtr Handle;
            public RECT Bounds;
            public RECT Work;
            public string Gdi = "";
            public bool Primary;
            public int Dpi;               // its scaling: 96 is 100%, 144 is 150%; 0 when Windows does not say
        }

        //: Coordinates in real pixels, whatever the scaling of each screen.
        static void Aware()
        {
            try
            {
                if (SetThreadDpiAwarenessContext(new IntPtr(-4)) != IntPtr.Zero) return;
            }
            catch (EntryPointNotFoundException) { }
            try { SetProcessDPIAware(); } catch (EntryPointNotFoundException) { }
        }

        static DISPLAY_DEVICE NewDevice()
        {
            DISPLAY_DEVICE device = new DISPLAY_DEVICE();
            device.cb = Marshal.SizeOf(typeof(DISPLAY_DEVICE));
            return device;
        }

        static DEVMODE NewMode()
        {
            DEVMODE mode = new DEVMODE();
            mode.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
            return mode;
        }

        static WINDOWPLACEMENT NewPlacement()
        {
            WINDOWPLACEMENT placement = new WINDOWPLACEMENT();
            placement.length = Marshal.SizeOf(typeof(WINDOWPLACEMENT));
            return placement;
        }

        //: The screens that show part of the desktop, as Windows has them now.
        public static Display[] List()
        {
            Aware();
            List<Display> found = new List<Display>();
            for (uint index = 0; index < 64; index++)
            {
                DISPLAY_DEVICE adapter = NewDevice();
                if (!EnumDisplayDevices(null, index, ref adapter, 0)) break;
                if ((adapter.StateFlags & ATTACHED_TO_DESKTOP) == 0 || (adapter.StateFlags & MIRRORING_DRIVER) != 0) continue;
                DEVMODE mode = NewMode();
                if (!EnumDisplaySettings(adapter.DeviceName, ENUM_CURRENT_SETTINGS, ref mode)) continue;
                Display display = new Display();
                display.Gdi = adapter.DeviceName;
                display.X = mode.dmPositionX;
                display.Y = mode.dmPositionY;
                display.Width = mode.dmPelsWidth;
                display.Height = mode.dmPelsHeight;
                display.Primary = (adapter.StateFlags & PRIMARY_DEVICE) != 0;
                for (uint child = 0; child < 8; child++)
                {
                    DISPLAY_DEVICE monitor = NewDevice();
                    if (!EnumDisplayDevices(adapter.DeviceName, child, ref monitor, EDD_GET_DEVICE_INTERFACE_NAME)) break;
                    if ((monitor.StateFlags & MONITOR_ACTIVE) == 0) continue;
                    display.Key = monitor.DeviceID ?? "";
                    display.Monitor = monitor.DeviceString ?? "";
                    break;
                }
                if (display.Key.Length == 0) display.Key = display.Gdi;
                found.Add(display);
            }
            return found.ToArray();
        }

        static int Find(string[] names, string name)
        {
            for (int i = 0; i < names.Length; i++)
                if (string.Equals(names[i], name, StringComparison.OrdinalIgnoreCase)) return i;
            return -1;
        }

        static void Put(byte[] bytes, int at, int value)
        {
            Buffer.BlockCopy(BitConverter.GetBytes(value), 0, bytes, at, 4);
        }

        //: Every screen in one step, the way Windows' own Settings does it: Windows takes all of it or
        //: nothing. "" when Windows took it.
        static string AtOnce(string[] gdi, int[] x, int[] y, bool virtualModes)
        {
            uint query = QDC_ONLY_ACTIVE_PATHS | (virtualModes ? QDC_VIRTUAL_MODE_AWARE : 0);
            uint pathCount = 0, modeCount = 0;
            byte[] paths = null, modes = null;
            int result = ERROR_INSUFFICIENT_BUFFER;
            for (int go = 0; go < 3 && result == ERROR_INSUFFICIENT_BUFFER; go++)   // the list can grow between the two calls
            {
                result = GetDisplayConfigBufferSizes(query, out pathCount, out modeCount);
                if (result != 0) return "asking how many screens there are said " + result;
                paths = new byte[(int)Math.Max(pathCount, 1) * PATH_BYTES];
                modes = new byte[(int)Math.Max(modeCount, 1) * MODE_BYTES];
                result = QueryDisplayConfig(query, ref pathCount, paths, ref modeCount, modes, IntPtr.Zero);
            }
            if (result != 0) return "asking where the screens are said " + result;
            bool[] placed = new bool[gdi.Length];
            for (int i = 0; i < (int)modeCount; i++)
            {
                int at = i * MODE_BYTES;
                if (BitConverter.ToInt32(modes, at) != MODE_IS_SOURCE) continue;
                byte[] packet = new byte[NAME_BYTES];
                Put(packet, 0, GET_SOURCE_NAME);
                Put(packet, 4, NAME_BYTES);
                Buffer.BlockCopy(modes, at + MODE_ADAPTER, packet, NAME_ADAPTER, 8);
                Buffer.BlockCopy(modes, at + MODE_ID, packet, NAME_ID, 4);
                result = DisplayConfigGetDeviceInfo(packet);
                if (result != 0) return "asking for a screen's name said " + result;
                string name = Encoding.Unicode.GetString(packet, NAME_TEXT, NAME_BYTES - NAME_TEXT);
                int zero = name.IndexOf('\0');
                if (zero >= 0) name = name.Substring(0, zero);
                int index = Find(gdi, name);
                if (index < 0) return name + " was not given a place";
                Put(modes, at + MODE_SOURCE_X, x[index]);
                Put(modes, at + MODE_SOURCE_Y, y[index]);
                placed[index] = true;
            }
            for (int i = 0; i < gdi.Length; i++)
                if (!placed[i]) return gdi[i] + " is not among Windows' screens";
            uint flags = SDC_APPLY | SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_SAVE_TO_DATABASE |
                         (virtualModes ? SDC_VIRTUAL_MODE_AWARE : 0);
            result = SetDisplayConfig(pathCount, paths, modeCount, modes, flags);
            return result == 0 ? "" : "Windows said " + result;
        }

        //: Screen by screen, the older way, for when the one step is refused. The screen that becomes
        //: the main one goes first. Named after the old main screen had been given its new place, a PC
        //: with five screens and Windows 11 refused it and every screen after it (-1) and then changed
        //: nothing at all; newer Windows 11 is known to be picky with these calls. "" when Windows took it.
        static string OneByOne(string[] gdi, int[] x, int[] y)
        {
            int main = -1;
            for (int i = 0; i < gdi.Length; i++)
                if (x[i] == 0 && y[i] == 0) main = i;
            List<int> order = new List<int>();
            if (main >= 0) order.Add(main);
            for (int i = 0; i < gdi.Length; i++)
                if (i != main) order.Add(i);
            StringBuilder problems = new StringBuilder();
            foreach (int i in order)
            {
                DEVMODE mode = NewMode();
                if (!EnumDisplaySettings(gdi[i], ENUM_CURRENT_SETTINGS, ref mode))
                {
                    problems.Append(gdi[i] + " is gone, ");
                    continue;
                }
                mode.dmFields = DM_POSITION;
                mode.dmPositionX = x[i];
                mode.dmPositionY = y[i];
                uint flags = CDS_UPDATEREGISTRY | CDS_NORESET;
                if (i == main) flags |= CDS_SET_PRIMARY;
                int result = ChangeDisplaySettingsEx(gdi[i], ref mode, IntPtr.Zero, flags, IntPtr.Zero);
                if (result != 0) problems.Append(gdi[i] + " said " + result + ", ");
            }
            int applied = ApplyDisplaySettings(IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero);
            if (applied != 0) problems.Append("applying said " + applied);
            return problems.ToString().TrimEnd(' ', ',');
        }

        //: True once the screens stand at these places, the one at 0,0 as the main screen.
        public static bool Stands(string[] gdi, int[] x, int[] y, int milliseconds)
        {
            DateTime until = DateTime.UtcNow.AddMilliseconds(milliseconds);
            while (true)
            {
                Display[] now = List();
                bool all = true;
                for (int i = 0; i < gdi.Length && all; i++)
                {
                    all = false;
                    foreach (Display display in now)
                    {
                        if (!string.Equals(display.Gdi, gdi[i], StringComparison.OrdinalIgnoreCase)) continue;
                        all = display.X == x[i] && display.Y == y[i] && display.Primary == (x[i] == 0 && y[i] == 0);
                    }
                }
                if (all) return true;
                if (DateTime.UtcNow >= until) return false;
                Thread.Sleep(100);
            }
        }

        //: Put the screens at these places; the one at 0,0 becomes the main screen. Every screen that is
        //: part of the desktop has to be named. Says what was tried, ending in "ok" when the screens stand
        //: as asked.
        public static string SetLayout(string[] gdi, int[] x, int[] y)
        {
            Aware();
            if (Stands(gdi, x, y, 0)) return "ok";
            Remember();
            string said = Arrange(gdi, x, y);
            switched = Clock();
            if (!said.EndsWith("ok", StringComparison.Ordinal)) before.Clear();   // nothing has moved
            return said;
        }

        static string Arrange(string[] gdi, int[] x, int[] y)
        {
            StringBuilder said = new StringBuilder();
            for (int round = 0; round < 2; round++)
            {
                if (round > 0)
                {
                    Thread.Sleep(1500);
                    said.Append("; again: ");
                }
                // 1. In one step, as Windows 10 and 11 describe their screens; if Windows refuses that
                //    (Windows 7 and 8 do), as older Windows describes them.
                string way = "in one step";
                string problem;
                try
                {
                    problem = AtOnce(gdi, x, y, true);
                    if (problem.Length > 0)
                    {
                        said.Append(way + ": " + problem + "; ");
                        way = "in one step, the older form";
                        problem = AtOnce(gdi, x, y, false);
                    }
                }
                catch (EntryPointNotFoundException) { problem = "this Windows cannot"; }
                catch (DllNotFoundException) { problem = "this Windows cannot"; }
                if (problem.Length == 0 && Stands(gdi, x, y, 3000)) return said + way + ": ok";
                said.Append(way + ": " + (problem.Length > 0 ? problem : "Windows took it, but the screens did not move") + "; ");
                // 2. Screen by screen.
                problem = OneByOne(gdi, x, y);
                if (Stands(gdi, x, y, problem.Length == 0 ? 3000 : 500)) return said + "screen by screen: ok";
                said.Append("screen by screen: " + (problem.Length > 0 ? problem : "Windows took it, but the screens did not move"));
            }
            return said.ToString();
        }

        //: Where the windows were right before the screens were moved, and when that was done. Windows 11 at
        //: first leaves every window at its old coordinates, which may be on another screen now, and then puts
        //: them back on their own screens one after the other, up to 2.8 s later on a busy PC. A window
        //: that is asked before its turn is moved away again.
        static Dictionary<long, RECT> before = new Dictionary<long, RECT>();
        static long switched;
        const int TurnWithin = 4000;          // milliseconds after which a window has had its turn in any case

        static void Remember()
        {
            before.Clear();
            foreach (IntPtr hwnd in AppWindows())
            {
                RECT rect;
                if (!IsIconic(hwnd) && GetWindowRect(hwnd, out rect)) before[hwnd.ToInt64()] = rect;
            }
        }

        //: True while Windows has not got to this window yet since the screens moved.
        static bool Untouched(Win now)
        {
            RECT rect;
            return now.State != 1 && before.Count > 0 && Clock() - switched < TurnWithin &&
                   before.TryGetValue(now.Handle, out rect) && Same(rect, Where(now));
        }

        //: Make this screen the main one, keeping the screens where they are relative to each other.
        //: Says how it went, as SetLayout does.
        public static string MakePrimary(string gdi)
        {
            Display[] displays = List();
            Display target = null;
            foreach (Display display in displays)
                if (string.Equals(display.Gdi, gdi, StringComparison.OrdinalIgnoreCase)) target = display;
            if (target == null) return gdi + " is not part of the desktop";
            string[] names = new string[displays.Length];
            int[] xs = new int[displays.Length];
            int[] ys = new int[displays.Length];
            for (int i = 0; i < displays.Length; i++)
            {
                names[i] = displays[i].Gdi;
                xs[i] = displays[i].X - target.X;
                ys[i] = displays[i].Y - target.Y;
            }
            return SetLayout(names, xs, ys);
        }

        public static string PrimaryGdi()
        {
            foreach (MonitorData monitor in Monitors())
                if (monitor.Primary) return monitor.Gdi;
            return "";
        }

        //: Wait until Windows has made this screen the main one (it takes a moment). True when it is.
        public static bool WaitForPrimary(string gdi, int milliseconds)
        {
            DateTime until = DateTime.UtcNow.AddMilliseconds(milliseconds);
            while (true)
            {
                if (string.Equals(PrimaryGdi(), gdi, StringComparison.OrdinalIgnoreCase)) return true;
                if (DateTime.UtcNow > until) return false;
                Thread.Sleep(100);
            }
        }

        static List<MonitorData> Monitors()
        {
            Aware();
            List<MonitorData> found = new List<MonitorData>();
            MonitorEnumProc callback = delegate(IntPtr handle, IntPtr dc, ref RECT rect, IntPtr data)
            {
                MonitorData monitor = Describe(handle);
                if (monitor != null) found.Add(monitor);
                return true;
            };
            EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, callback, IntPtr.Zero);
            GC.KeepAlive(callback);
            return found;
        }

        static MonitorData Describe(IntPtr handle)
        {
            MONITORINFOEX info = new MONITORINFOEX();
            info.cbSize = Marshal.SizeOf(typeof(MONITORINFOEX));
            if (!GetMonitorInfo(handle, ref info)) return null;
            MonitorData monitor = new MonitorData();
            monitor.Handle = handle;
            monitor.Bounds = info.rcMonitor;
            monitor.Work = info.rcWork;
            monitor.Gdi = info.szDevice ?? "";
            monitor.Primary = (info.dwFlags & MONITORINFOF_PRIMARY) != 0;
            monitor.Dpi = DpiOf(handle);
            return monitor;
        }

        static bool noScaling;            // this Windows has no calls that tell a screen's or a window's scaling

        static int DpiOf(IntPtr monitor)
        {
            if (noScaling) return 0;
            try
            {
                uint x, y;
                return GetDpiForMonitor(monitor, 0, out x, out y) == 0 ? (int)x : 0;
            }
            catch (Exception) { noScaling = true; }
            return 0;
        }

        //: How many times bigger its program will make this window once it stands on that screen. A program
        //: that follows the scaling of each screen resizes its window for the new screen some time after the
        //: window has arrived: on a real PC with one screen at 150% every window that came back to it stood
        //: there one and a half times too big for up to a second (1 Jan 2027). 1 when it will not, or when
        //: Windows does not say.
        static double Growth(IntPtr hwnd, MonitorData to)
        {
            if (noScaling || to == null || to.Dpi <= 0) return 1;
            try
            {
                if (GetAwarenessFromDpiAwarenessContext(GetWindowDpiAwarenessContext(hwnd)) != 2) return 1;
                uint dpi = GetDpiForWindow(hwnd);
                if (dpi == 0 || dpi == (uint)to.Dpi) return 1;
                double growth = (double)to.Dpi / dpi;
                return growth < 0.4 || growth > 2.5 ? 1 : growth;
            }
            catch (Exception) { noScaling = true; }
            return 1;
        }

        //: The same corner, the size that many times smaller.
        static RECT Shrunk(RECT rect, double by)
        {
            RECT shrunk = rect;
            shrunk.Right = rect.Left + (int)Math.Round((rect.Right - rect.Left) / by);
            shrunk.Bottom = rect.Top + (int)Math.Round((rect.Bottom - rect.Top) / by);
            return shrunk;
        }

        //: Window placements count from the main screen's work area, not from its corner.
        static POINT WorkspaceOrigin(List<MonitorData> monitors)
        {
            POINT origin = new POINT();
            foreach (MonitorData monitor in monitors)
            {
                if (!monitor.Primary) continue;
                origin.X = monitor.Work.Left - monitor.Bounds.Left;
                origin.Y = monitor.Work.Top - monitor.Bounds.Top;
            }
            return origin;
        }

        static string ClassOf(IntPtr hwnd)
        {
            StringBuilder name = new StringBuilder(256);
            GetClassName(hwnd, name, name.Capacity);
            return name.ToString();
        }

        //: Nothing for a window a person would call "my app" (what Alt+Tab shows, plus dialogs with a title
        //: bar); otherwise why the helper leaves the window alone. The reasons that begin with "a " are the
        //: ones a person might not expect: the log names such windows (LeftAlone).
        static string Skip(IntPtr hwnd, uint ownProcess)
        {
            if (!IsWindowVisible(hwnd)) return "hidden";
            uint process;
            GetWindowThreadProcessId(hwnd, out process);
            if (process == ownProcess) return "own";
            int cloaked = 0;
            try
            {
                if (DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, out cloaked, 4) == 0 && cloaked != 0) return "cloaked";
            }
            catch (DllNotFoundException) { }
            int style = GetWindowLong(hwnd, GWL_STYLE);
            int extended = GetWindowLong(hwnd, GWL_EXSTYLE);
            if ((style & WS_CHILD) != 0) return "child";
            if (Array.IndexOf(ShellClasses, ClassOf(hwnd)) >= 0) return "shell";
            if (!IsIconic(hwnd))
            {
                RECT rect;
                if (!GetWindowRect(hwnd, out rect) || rect.Right - rect.Left < 8 || rect.Bottom - rect.Top < 8) return "tiny";
            }
            if ((extended & WS_EX_APPWINDOW) != 0) return "";
            if ((extended & WS_EX_TOOLWINDOW) != 0) return "a tool window";
            if ((extended & WS_EX_NOACTIVATE) != 0) return "a window that never takes the keyboard";
            if (GetWindow(hwnd, GW_OWNER) != IntPtr.Zero && (style & WS_CAPTION) != WS_CAPTION) return "a pop-up without a title bar";
            return "";
        }

        static bool IsAppWindow(IntPtr hwnd, uint ownProcess)
        {
            return Skip(hwnd, ownProcess).Length == 0;
        }

        //: For the log: windows that can be seen on another screen than this one and that the helper leaves
        //: alone on purpose (tool windows, pop-ups without a title bar), the biggest first: "program [kind] (why)".
        public static string[] LeftAlone(string gdi)
        {
            uint own = (uint)System.Diagnostics.Process.GetCurrentProcess().Id;
            List<KeyValuePair<long, string>> found = new List<KeyValuePair<long, string>>();
            EnumWindowsProc callback = delegate(IntPtr hwnd, IntPtr data)
            {
                try
                {
                    string why = Skip(hwnd, own);
                    RECT rect;
                    if (!why.StartsWith("a ", StringComparison.Ordinal) || IsIconic(hwnd) || !GetWindowRect(hwnd, out rect)) return true;
                    // A see-through sheet over the screen that clicks pass through (overlays) is nobody's app window.
                    if ((GetWindowLong(hwnd, GWL_EXSTYLE) & WS_EX_TRANSPARENT) != 0) return true;
                    long width = rect.Right - rect.Left;
                    long height = rect.Bottom - rect.Top;
                    if (width < 100 || height < 50) return true;
                    MonitorData on = Describe(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONULL));
                    if (on == null || string.Equals(on.Gdi, gdi, StringComparison.OrdinalIgnoreCase)) return true;
                    string name = NameOf(hwnd);
                    string kind = ClassOf(hwnd);
                    found.Add(new KeyValuePair<long, string>(width * height, (name == kind ? name : name + " [" + kind + "]") + " (" + why + ")"));
                }
                catch (Exception) { }
                return true;
            };
            EnumWindows(callback, IntPtr.Zero);
            GC.KeepAlive(callback);
            found.Sort(delegate(KeyValuePair<long, string> a, KeyValuePair<long, string> b) { return b.Key.CompareTo(a.Key); });
            List<string> names = new List<string>();
            foreach (KeyValuePair<long, string> item in found) names.Add(item.Value);
            return names.ToArray();
        }

        static List<IntPtr> AppWindows()
        {
            uint own = (uint)System.Diagnostics.Process.GetCurrentProcess().Id;
            List<IntPtr> found = new List<IntPtr>();
            EnumWindowsProc callback = delegate(IntPtr hwnd, IntPtr data)
            {
                try { if (IsAppWindow(hwnd, own)) found.Add(hwnd); } catch (Exception) { }
                return true;
            };
            EnumWindows(callback, IntPtr.Zero);
            GC.KeepAlive(callback);
            return found;
        }

        static RECT Shift(RECT rect, int dx, int dy)
        {
            RECT moved = new RECT();
            moved.Left = rect.Left + dx;
            moved.Top = rect.Top + dy;
            moved.Right = rect.Right + dx;
            moved.Bottom = rect.Bottom + dy;
            return moved;
        }

        static double Share(int offset, int room)
        {
            if (room <= 0) return 0;
            double share = (double)offset / room;
            return share < 0 ? 0 : (share > 1 ? 1 : share);
        }

        //: The same window on another screen: as big as before if it fits, at the same relative place.
        static RECT Fit(RECT rect, RECT from, RECT to)
        {
            int width = Math.Max(rect.Right - rect.Left, 1);
            int height = Math.Max(rect.Bottom - rect.Top, 1);
            int roomWidth = to.Right - to.Left;
            int roomHeight = to.Bottom - to.Top;
            double across = Share(rect.Left - from.Left, (from.Right - from.Left) - width);
            double down = Share(rect.Top - from.Top, (from.Bottom - from.Top) - height);
            width = Math.Min(width, roomWidth);
            height = Math.Min(height, roomHeight);
            RECT fitted = new RECT();
            fitted.Left = to.Left + (int)Math.Round(across * (roomWidth - width));
            fitted.Top = to.Top + (int)Math.Round(down * (roomHeight - height));
            fitted.Right = fitted.Left + width;
            fitted.Bottom = fitted.Top + height;
            return fitted;
        }

        static Win Read(IntPtr hwnd, POINT origin)
        {
            WINDOWPLACEMENT placement = NewPlacement();
            if (!GetWindowPlacement(hwnd, ref placement)) return null;
            RECT rect;
            GetWindowRect(hwnd, out rect);
            uint process;
            GetWindowThreadProcessId(hwnd, out process);
            Win win = new Win();
            win.Handle = hwnd.ToInt64();
            win.ProcessId = (int)process;
            win.ClassName = ClassOf(hwnd);
            win.State = IsIconic(hwnd) ? 1 : (IsZoomed(hwnd) ? 2 : 0);
            win.Flags = placement.flags;
            win.MinX = placement.ptMinPosition.X;
            win.MinY = placement.ptMinPosition.Y;
            win.MaxX = placement.ptMaxPosition.X;
            win.MaxY = placement.ptMaxPosition.Y;
            win.NormalLeft = placement.rcNormalPosition.Left;
            win.NormalTop = placement.rcNormalPosition.Top;
            win.NormalRight = placement.rcNormalPosition.Right;
            win.NormalBottom = placement.rcNormalPosition.Bottom;
            win.Left = rect.Left;
            win.Top = rect.Top;
            win.Right = rect.Right;
            win.Bottom = rect.Bottom;
            RECT normal = Shift(placement.rcNormalPosition, origin.X, origin.Y);
            win.Snapped = win.State == 0 && (normal.Left != rect.Left || normal.Top != rect.Top ||
                                             normal.Right != rect.Right || normal.Bottom != rect.Bottom);
            IntPtr monitor = win.State == 1 ? MonitorFromRect(ref normal, MONITOR_DEFAULTTONEAREST)
                                            : MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
            MonitorData data = Describe(monitor);
            win.Monitor = data == null ? "" : data.Gdi;
            if (data != null)
            {
                win.MonitorX = data.Bounds.Left;
                win.MonitorY = data.Bounds.Top;
            }
            win.OriginX = origin.X;
            win.OriginY = origin.Y;
            return win;
        }

        //: Every app window with its place, the one on top first.
        public static Win[] Windows()
        {
            Aware();
            POINT origin = WorkspaceOrigin(Monitors());
            List<Win> found = new List<Win>();
            foreach (IntPtr hwnd in AppWindows())
            {
                try
                {
                    Win win = Read(hwnd, origin);
                    if (win != null) found.Add(win);
                }
                catch (Exception) { }
            }
            return found.ToArray();
        }

        //: Windows' answer when it last refused to place a window (5: it does not let this program touch
        //: that window, as with programs that run as administrator).
        static int refusal;

        static string Reason()
        {
            return refusal == ERROR_ACCESS_DENIED ? "it runs as administrator" : "Windows said " + refusal;
        }

        static bool Answered(bool done)
        {
            refusal = done ? 0 : Marshal.GetLastWin32Error();
            return done;
        }

        //: The requests below are left with the window's program, which carries them out when it gets to
        //: it: the helper never waits for a program that is busy or stuck.
        static bool Place(IntPtr hwnd, WINDOWPLACEMENT placement)
        {
            placement.flags = (placement.flags & WPF_RESTORETOMAXIMIZED) | WPF_ASYNCWINDOWPLACEMENT;
            return Answered(SetWindowPlacement(hwnd, ref placement));
        }

        static bool PlaceAt(IntPtr hwnd, RECT goal)
        {
            return Answered(SetWindowPos(hwnd, IntPtr.Zero, goal.Left, goal.Top, goal.Right - goal.Left, goal.Bottom - goal.Top,
                                         SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_ASYNCWINDOWPOS));
        }

        static RECT Rect(int left, int top, int right, int bottom)
        {
            RECT rect = new RECT();
            rect.Left = left;
            rect.Top = top;
            rect.Right = right;
            rect.Bottom = bottom;
            return rect;
        }

        static RECT Where(Win win) { return Rect(win.Left, win.Top, win.Right, win.Bottom); }

        static RECT Normal(Win win) { return Rect(win.NormalLeft, win.NormalTop, win.NormalRight, win.NormalBottom); }

        static bool Same(RECT a, RECT b)
        {
            return Math.Abs(a.Left - b.Left) <= 2 && Math.Abs(a.Top - b.Top) <= 2 &&
                   Math.Abs(a.Right - b.Right) <= 2 && Math.Abs(a.Bottom - b.Bottom) <= 2;
        }

        static bool SameScreen(string a, string b) { return string.Equals(a, b, StringComparison.OrdinalIgnoreCase); }

        static MonitorData Named(List<MonitorData> monitors, string gdi)
        {
            foreach (MonitorData monitor in monitors)
                if (string.Equals(monitor.Gdi, gdi, StringComparison.OrdinalIgnoreCase)) return monitor;
            return null;
        }

        //: A maximised window goes to another screen in steps, and each step is asked for only when the
        //: window shows that the one before has been carried out: it is put down with its normal place on
        //: the new screen (step 1), moved there if that is not where it came down (2), and maximised there
        //: (3). Until 0.3.23 the helper asked for "put down over there" and "maximise" in one go. On a real
        //: PC (1 Jan 2027) Windows, still busy with its own tidying after the change of the screens, put its
        //: own idea of the normal place back between the request and the program's getting to it: Excel, a
        //: browser and an editor came down on the screen they were on and were maximised there again, and
        //: the helper saw no reason to ask again for seconds.
        static int Step(int wanted, Win now, bool there)
        {
            if (wanted != 2) return 0;
            if (now.State != 0) return 1;
            return there ? 3 : 2;
        }

        //: Ask a window over to that screen: the step that is due for it now. False when Windows refused.
        static bool MoveTo(Win win, MonitorData target, List<MonitorData> monitors, POINT origin)
        {
            IntPtr hwnd = new IntPtr(win.Handle);
            MonitorData source = Named(monitors, win.Monitor) ?? target;
            if (win.State == 0) return PlaceAt(hwnd, Fit(Where(win), source.Work, target.Work));
            WINDOWPLACEMENT placement = NewPlacement();
            GetWindowPlacement(hwnd, ref placement);
            RECT normal = Shift(placement.rcNormalPosition, origin.X, origin.Y);
            placement.rcNormalPosition = Shift(Fit(normal, source.Work, target.Work), -origin.X, -origin.Y);
            placement.showCmd = win.State == 1 ? SW_SHOWMINNOACTIVE : SW_SHOWNOACTIVATE;
            return Place(hwnd, placement);
        }

        static Dictionary<uint, string> programs = new Dictionary<uint, string>();

        //: The program a window belongs to, as Task Manager names it ("chrome"); the kind of window when
        //: Windows does not say.
        static string NameOf(IntPtr hwnd)
        {
            uint process;
            GetWindowThreadProcessId(hwnd, out process);
            string name;
            if (!programs.TryGetValue(process, out name))
            {
                name = "";
                try
                {
                    IntPtr handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, process);
                    if (handle != IntPtr.Zero)
                    {
                        try
                        {
                            StringBuilder path = new StringBuilder(1024);
                            uint size = (uint)path.Capacity;
                            if (QueryFullProcessImageName(handle, 0, path, ref size)) name = path.ToString();
                        }
                        finally { CloseHandle(handle); }
                    }
                }
                catch (Exception) { }
                name = name.Substring(name.LastIndexOfAny(new char[] { '\\', '/' }) + 1);
                if (name.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)) name = name.Substring(0, name.Length - 4);
                programs[process] = name;
            }
            return name.Length > 0 ? name : ClassOf(hwnd);
        }

        static string KeyOf(IntPtr hwnd)
        {
            uint process;
            GetWindowThreadProcessId(hwnd, out process);
            return hwnd.ToInt64() + ":" + process;
        }

        //: What the helper knows of one window it may ask to move. A request stays with the window's program
        //: until the program gets to it, so asking a busy program again and again only makes its windows jump
        //: back and forth later, once for every request: a real PC's log showed a program doing that eight
        //: times. That a program answers a message does not help either: such a message overtakes the
        //: requests that wait. So every window is asked once, at once, and again only when its program has
        //: plainly had its turn (Due).
        class Ask
        {
            public int Times;             // how often it has been asked
            public long Tick;             // when it was asked last (Clock)
            public int State;             // how it was then
            public bool Open;             // it has been asked and has not been seen in its place since
            public int SeenState;         // how, and where, it was at the last look
            public RECT SeenRect;
            public long Changed;          // when it was last seen to change
            public bool There;            // it was in its place at the last look
            public bool Seen;             // it has been seen in its place at all
            public bool Pulled;           // it had come, was pulled away again and has not been asked since
            public int Pulls;             // how often that has happened
            public long PulledTick;       // when it last did
            public int Sized;             // how often its normal place has been put right after it was maximised again
            public bool Told;             // the log has been told that this window does not come
            public bool Person;           // the person is moving it: it is left alone
            public RECT Rect;             // where it was when it was asked last
            public int Step;              // which step of a maximised window's way that was (see Step), 0: none
            public bool Max;              // it was maximised when it was asked over, and is to be again over there
            public bool Scaled;           // it was asked to a size that its program is to make bigger or smaller,
            public RECT Wanted;           //   and to this place
        }

        static Dictionary<string, Ask> asks = new Dictionary<string, Ask>();
        static List<string> stuck = new List<string>();

        static long Clock() { return (long)GetTickCount64(); }

        static Ask AskOf(IntPtr hwnd)
        {
            string key = KeyOf(hwnd);
            Ask ask;
            if (!asks.TryGetValue(key, out ask))
            {
                ask = new Ask();
                asks[key] = ask;
            }
            return ask;
        }

        static void Asked(Ask ask, Win now)
        {
            ask.Times++;
            ask.Tick = Clock();
            ask.State = now.State;
            ask.Open = true;
            ask.Pulled = false;
            ask.There = false;
            ask.SeenState = now.State;
            ask.SeenRect = ask.Rect = Where(now);
            ask.Step = 0;
            ask.Scaled = false;
        }

        static void Arrived(Ask ask)
        {
            ask.There = ask.Seen = true;
            ask.Open = ask.Pulled = false;
        }

        //: When a window of this thread, asked before, was last seen to change: the program is at work.
        static Dictionary<uint, long> progress = new Dictionary<uint, long>();

        static uint ThreadOf(IntPtr hwnd)
        {
            uint process;
            return GetWindowThreadProcessId(hwnd, out process);
        }

        //: To be called for every window at every look.
        static void Watch(IntPtr hwnd, Ask ask, Win now)
        {
            if (ask.Times > 0 && (now.State != ask.SeenState || !Same(Where(now), ask.SeenRect)))
                progress[ThreadOf(hwnd)] = ask.Changed = Clock();
            ask.SeenState = now.State;
            ask.SeenRect = Where(now);
        }

        //: True when it makes sense to ask this window (again). "nearly": it is on its screen the way it
        //: should be, only its size or place is off, as when its program has adapted it to that screen's
        //: scaling; "maximised": that is how it is to be. In every other case it is asked again only once
        //: nothing has moved in its program for two seconds, longer with every request, and the program
        //: answers. Those two seconds are for a maximised window, which is seen to jump when it is asked
        //: twice; the same move twice does not show with any other window, so half a second does there.
        //: One that had come and was pulled away is asked at once the first time. When that happens again,
        //: or when FancyZones keeps it in a zone, whatever pulls it does so whenever a taskbar comes or
        //: goes: then it is asked when the screens have been calm for two seconds.
        //: "step": the step of a maximised window's way that is due now (see Step). The next step is asked
        //: for as soon as the window shows that the one before is done. A window that is being put down is
        //: for a moment no longer maximised and still stands where it stood, for up to 1.3 s on a real PC:
        //: that is not yet the step done.
        //: A window that was asked to a size its program is to adapt to the screen's scaling (see Growth)
        //: is given a second and a half to do so before its size is put right.
        static bool Due(IntPtr hwnd, Ask ask, Win now, bool maximised, bool nearly, int step)
        {
            if (ask.Times == 0) return true;
            long clock = Clock();
            long moved = Math.Max(ask.Changed, ask.Tick);
            if (ask.Step >= 1 && step > ask.Step)
                return !(ask.Step == 1 && Same(Where(now), ask.Rect) && clock - moved < DownWait);
            if (ask.Pulled)
                return (ask.Pulls == 1 && !InZone(hwnd)) || clock - screensChanged >= CalmFor || clock - ask.PulledTick >= 3L * CalmFor;
            if (nearly && ask.Scaled && SameSize(Where(now), ask.Wanted))
            {
                // Windows' own file manager is busy with the taskbars after a switch, and adapts its windows only
                // when it is done with them (5.6 s after the move on a real PC, 1.9 s after the last taskbar).
                if (string.Equals(NameOf(hwnd), "explorer", StringComparison.OrdinalIgnoreCase))
                    return clock - moved >= 6L * CalmFor || (clock - moved >= ScaleWait && clock - screensChanged >= 3L * CalmFor / 2);
                return clock - moved >= ScaleWait;
            }
            if (nearly && ask.Changed >= ask.Tick) return clock - ask.Changed >= 200;
            long last;
            if (!progress.TryGetValue(ThreadOf(hwnd), out last) || last < ask.Tick) last = ask.Tick;
            long wait = (long)(maximised || now.State == 2 || ask.State == 2 ? AskAgain : AskAgain / 4) << Math.Min(ask.Times - 1, 3);
            return clock - last >= wait && Answers(hwnd);
        }

        //: Whether the program a window belongs to answers now. This message does nothing.
        static bool Answers(IntPtr hwnd)
        {
            UIntPtr result;
            return SendMessageTimeout(hwnd, WM_NULL, UIntPtr.Zero, IntPtr.Zero, SMTO_ABORTIFHUNG, AnswerWait, out result) != IntPtr.Zero;
        }

        //: Whether the person is dragging something, or holds the Windows key (which moves windows with the
        //: arrow keys): a window that leaves its place meanwhile goes where the person wants it.
        static bool handsOn;
        //: When the screens or their taskbars were last seen to change, and how they were then.
        static long screensChanged;
        static string screensWere = "";

        static void NewLook(List<MonitorData> monitors)
        {
            handsOn = false;
            foreach (int key in new int[] { VK_LBUTTON, VK_LWIN, VK_RWIN })
                if ((GetAsyncKeyState(key) & 0x8000) != 0) handsOn = true;
            StringBuilder screens = new StringBuilder();
            foreach (MonitorData monitor in monitors)
                screens.Append(monitor.Gdi).Append(monitor.Bounds.Left).Append(',').Append(monitor.Bounds.Top).Append(':')
                       .Append(monitor.Work.Left).Append(',').Append(monitor.Work.Top).Append(',')
                       .Append(monitor.Work.Right).Append(',').Append(monitor.Work.Bottom).Append(';');
            if (screens.ToString() == screensWere) return;
            screensWere = screens.ToString();
            screensChanged = Clock();
        }

        //: True when this window, which is not in its place, is not to be asked in this look. "settling":
        //: one that leaves its place now does not do so because the person wants it.
        static bool NotNow(IntPtr hwnd, Ask ask, Win now, bool settling, bool maximised, bool nearly, int step)
        {
            if (handsOn && (ask.There || ask.Pulled)) ask.Person = true;
            if (ask.There && ask.Times > 0 && settling)
            {
                ask.Pulled = true;
                ask.Pulls++;
                ask.PulledTick = Clock();
            }
            ask.There = false;
            return ask.Person || !Due(hwnd, ask, now, maximised, nearly, step);
        }

        static bool SameSize(RECT a, RECT b)
        {
            return Math.Abs((a.Right - a.Left) - (b.Right - b.Left)) <= 2 && Math.Abs((a.Bottom - a.Top) - (b.Bottom - b.Top)) <= 2;
        }

        //: A window that was maximised, has been put down and stands on the screen it was asked to: it is
        //: maximised there (step 3). True when it has still to be maximised: asked now, or already.
        static bool Rise(IntPtr hwnd, Ask ask, Win now, List<IntPtr> raised)
        {
            if (!ask.Max || now.State != 0 || ask.Person || ask.Times >= MaxAsks) return false;
            if (!Due(hwnd, ask, now, true, false, 3)) return true;
            if (!Answered(ShowWindowAsync(hwnd, SW_MAXIMIZE))) return false;
            Asked(ask, now);
            ask.Step = 3;
            raised.Add(hwnd);
            return true;
        }

        //: The state above in a form that another helper can take over: end and begin pass it on to the
        //: listener, so that it does not ask again what they have just asked.
        public static string[] Notes()
        {
            List<string> notes = new List<string>();
            if (before.Count > 0) notes.Add("switched," + switched);
            foreach (KeyValuePair<long, RECT> item in before)
                notes.Add(string.Join(",", new string[] { "before", item.Key.ToString(), item.Value.Left.ToString(), item.Value.Top.ToString(),
                    item.Value.Right.ToString(), item.Value.Bottom.ToString() }));
            foreach (KeyValuePair<string, Ask> item in asks)
            {
                Ask ask = item.Value;
                if (ask.Times == 0) continue;
                notes.Add(string.Join(",", new string[] { item.Key, ask.Times.ToString(), ask.Tick.ToString(), ask.State.ToString(),
                    ask.SeenState.ToString(), ask.SeenRect.Left.ToString(), ask.SeenRect.Top.ToString(),
                    ask.SeenRect.Right.ToString(), ask.SeenRect.Bottom.ToString(), ask.Open ? "1" : "0", ask.Pulls.ToString(),
                    ask.Told ? "1" : "0", ask.Step.ToString(), ask.Max ? "1" : "0", ask.Rect.Left.ToString(), ask.Rect.Top.ToString(),
                    ask.Rect.Right.ToString(), ask.Rect.Bottom.ToString(), ask.Sized.ToString(), ask.Scaled ? "1" : "0",
                    ask.Wanted.Left.ToString(), ask.Wanted.Top.ToString(), ask.Wanted.Right.ToString(), ask.Wanted.Bottom.ToString() }));
            }
            return notes.ToArray();
        }

        public static void TakeNotes(string[] notes)
        {
            asks.Clear();
            before.Clear();
            foreach (string note in notes)
            {
                string[] parts = (note ?? "").Split(',');
                if (parts[0] == "switched") switched = long.Parse(parts[1]);
                if (parts[0] == "before")
                    before[long.Parse(parts[1])] = Rect(int.Parse(parts[2]), int.Parse(parts[3]), int.Parse(parts[4]), int.Parse(parts[5]));
                if (parts.Length != 24) continue;
                Ask ask = new Ask();
                ask.Times = int.Parse(parts[1]);
                ask.Tick = long.Parse(parts[2]);
                ask.State = int.Parse(parts[3]);
                ask.SeenState = int.Parse(parts[4]);
                ask.SeenRect = Rect(int.Parse(parts[5]), int.Parse(parts[6]), int.Parse(parts[7]), int.Parse(parts[8]));
                ask.Open = parts[9] == "1";
                ask.There = ask.Seen = !ask.Open;
                ask.Pulls = int.Parse(parts[10]);
                ask.Told = parts[11] == "1";
                ask.Step = int.Parse(parts[12]);
                ask.Max = parts[13] == "1";
                ask.Rect = Rect(int.Parse(parts[14]), int.Parse(parts[15]), int.Parse(parts[16]), int.Parse(parts[17]));
                ask.Sized = int.Parse(parts[18]);
                ask.Scaled = parts[19] == "1";
                ask.Wanted = Rect(int.Parse(parts[20]), int.Parse(parts[21]), int.Parse(parts[22]), int.Parse(parts[23]));
                asks[parts[0]] = ask;
            }
        }

        //: Ask these windows over to this screen, the lowest one first. "order" is every app window from top
        //: to bottom, as it is to stay.
        static void AskOver(List<Win> windows, MonitorData target, List<MonitorData> monitors, POINT origin, List<IntPtr> order,
                            Moves moves, List<string> names, List<string> refused)
        {
            List<IntPtr> raised = new List<IntPtr>();
            for (int i = windows.Count - 1; i >= 0; i--)
            {
                IntPtr hwnd = new IntPtr(windows[i].Handle);
                Ask ask = AskOf(hwnd);
                bool again = ask.Times > 0;
                bool done = false;
                try { done = MoveTo(windows[i], target, monitors, origin); } catch (Exception) { continue; }
                if (done)
                {
                    if (windows[i].State == 2) ask.Max = true;
                    Asked(ask, windows[i]);
                    ask.Step = Step(ask.Max ? 2 : 0, windows[i], false);
                    if (windows[i].State != 0) raised.Add(hwnd);
                    if (!again) moves.Moved++;
                    names.Add(NameOf(hwnd));
                }
                else
                {
                    ask.Times = MaxAsks;      // asking again would be refused again
                    ask.Told = true;
                    refused.Add(NameOf(hwnd) + " (" + Reason() + ")");
                }
            }
            Restack(order, raised);
        }

        //: Bring every app window to this screen, and look again until all of them are there, for so many
        //: milliseconds at most, or until the listener can take over: then it has written this file ("ready").
        public static Moves Gather(string gdi, int milliseconds, string ready)
        {
            Aware();
            asks.Clear();
            Moves moves = new Moves();
            List<string> names = new List<string>();
            List<string> busy = new List<string>();
            List<string> refused = new List<string>();
            List<IntPtr> order = null;
            MonitorData target = null;
            long until = Clock() + milliseconds;
            List<long> slow = new List<long>();   // the windows that were not there yet when the time was up
            bool over = false;
            while (true)
            {
                bool last = Clock() >= until || (ready.Length > 0 && System.IO.File.Exists(ready));
                // After that only a maximised window between two steps of its way is still seen to (Stepping).
                bool overtime = over;
                over = last;
                if (!overtime) slow.Clear();
                List<MonitorData> monitors = Monitors();
                target = Named(monitors, gdi);
                if (target == null)
                {
                    if (order == null) moves.Moved = -1;
                    return moves;
                }
                POINT origin = WorkspaceOrigin(monitors);
                List<IntPtr> now = AppWindows();
                if (order == null)
                {
                    order = now;
                    moves.Total = now.Count;
                }
                busy.Clear();
                moves.Away = moves.Waiting = 0;
                NewLook(monitors);
                List<Win> due = new List<Win>();
                List<IntPtr> raised = new List<IntPtr>();
                foreach (IntPtr hwnd in now)
                {
                    Win win = null;
                    try { win = Read(hwnd, origin); } catch (Exception) { }
                    if (win == null) continue;
                    Ask ask = AskOf(hwnd);
                    Watch(hwnd, ask, win);
                    if (Untouched(win))
                    {
                        moves.Waiting++;
                        moves.Away++;
                        continue;
                    }
                    if (SameScreen(win.Monitor, target.Gdi))
                    {
                        if (Rise(hwnd, ask, win, raised))
                        {
                            moves.Away++;
                            busy.Add(NameOf(hwnd));
                            continue;
                        }
                        if (win.State != 0) ask.Max = false;
                        Arrived(ask);
                        continue;
                    }
                    if (overtime && ask.Step == 0)
                    {
                        if (ask.Times >= MaxAsks || ask.Person) continue;
                        moves.Away++;
                        if (slow.Contains(hwnd.ToInt64())) busy.Add(NameOf(hwnd));
                        continue;
                    }
                    bool notNow = NotNow(hwnd, ask, win, true, false, false, Step(ask.Max || win.State == 2 ? 2 : 0, win, false));
                    if (ask.Times >= MaxAsks || ask.Person) continue;
                    moves.Away++;
                    if (ask.Times > 0)
                    {
                        busy.Add(NameOf(hwnd));
                        if (!overtime) slow.Add(hwnd.ToInt64());
                    }
                    if (!notNow) due.Add(win);
                }
                Restack(order, raised);
                AskOver(due, target, monitors, origin, order, moves, names, refused);
                bool stepping = Stepping();
                if (moves.Away == 0 || (last && !stepping)) break;
                Thread.Sleep(stepping ? StepPause : LookPause);
            }
            moves.Names = names.ToArray();
            moves.Busy = busy.ToArray();
            moves.Refused = refused.ToArray();
            return moves;
        }

        const int LookPause = 100;            // milliseconds between two looks of Gather and PutBack
        const int StepPause = 15;             //   and while a maximised window is between two steps of its way
        const int StepWatch = 400;            // milliseconds a step is watched that closely,
        const int StepLast = 60;              //   the last one, after which nothing more is to be asked

        //: True while a maximised window is between two steps of its way (see Step) and the last one was
        //: asked for a moment ago: the next look comes sooner then, so that a window whose program is quick
        //: is not seen put down for longer than a picture or two.
        public static bool Stepping()
        {
            long clock = Clock();
            foreach (Ask ask in asks.Values)
                if (ask.Step >= 1 && ask.Open && clock - ask.Tick < (ask.Step == 3 ? StepLast : StepWatch)) return true;
            return false;
        }

        //: The app windows that are not on this screen and can be asked over now. While things settle after
        //: the switch that is every such window: Windows and some programs put windows back for a moment.
        //: Later it is only a window that has never been on this screen (it opened somewhere else), or that
        //: was on its way already; one that was here and is somewhere else now was put there by the person.
        //: No window is asked more than MaxAsks times.
        public static long[] Strays(string gdi, bool settling)
        {
            Aware();
            List<MonitorData> monitors = Monitors();
            NewLook(monitors);
            POINT origin = WorkspaceOrigin(monitors);
            List<long> strays = new List<long>();
            List<IntPtr> order = AppWindows();
            List<IntPtr> raised = new List<IntPtr>();
            foreach (IntPtr hwnd in order)
            {
                Win win = null;
                try { win = Read(hwnd, origin); } catch (Exception) { }
                if (win == null || win.Monitor.Length == 0) continue;
                Ask ask = AskOf(hwnd);
                Watch(hwnd, ask, win);
                if (Untouched(win)) continue;
                if (SameScreen(win.Monitor, gdi))
                {
                    if (Rise(hwnd, ask, win, raised)) continue;
                    if (win.State != 0) ask.Max = false;
                    Arrived(ask);
                    continue;
                }
                if (ask.Times >= MaxAsks)
                {
                    if (!ask.Told) stuck.Add(NameOf(hwnd) + " (on " + Short(win.Monitor) + ")");
                    ask.Told = true;
                    continue;
                }
                if (NotNow(hwnd, ask, win, settling, false, false, Step(ask.Max || win.State == 2 ? 2 : 0, win, false))) continue;
                if (!settling && ask.Seen && !ask.Pulled && !ask.Open) continue;   // still on its way from when things settled
                strays.Add(win.Handle);
            }
            Restack(order, raised);
            return strays.ToArray();
        }

        //: For the log: the windows that are on another screen now and have been asked over, or are to be.
        public static string[] StillAway(string gdi)
        {
            Aware();
            POINT origin = WorkspaceOrigin(Monitors());
            List<string> names = new List<string>();
            foreach (IntPtr hwnd in AppWindows())
            {
                Win win = null;
                try { win = Read(hwnd, origin); } catch (Exception) { }
                if (win == null || string.Equals(win.Monitor, gdi, StringComparison.OrdinalIgnoreCase)) continue;
                Ask ask = AskOf(hwnd);
                if (!ask.Told && !ask.Person) names.Add(NameOf(hwnd) + " (on " + Short(win.Monitor) + ", asked " + ask.Times + " times)");
            }
            return names.ToArray();
        }

        //: For the log, once per window: the windows that Strays found on another screen after they had
        //: been asked over as often as a window is asked.
        public static string[] Stuck()
        {
            string[] names = stuck.ToArray();
            stuck.Clear();
            return names;
        }

        //: Ask these windows over to this screen (see Strays).
        public static Moves Bring(long[] handles, string gdi)
        {
            Aware();
            Moves moves = new Moves();
            List<string> names = new List<string>();
            List<string> refused = new List<string>();
            List<MonitorData> monitors = Monitors();
            MonitorData target = Named(monitors, gdi);
            if (target == null)
            {
                moves.Moved = -1;
                return moves;
            }
            POINT origin = WorkspaceOrigin(monitors);
            List<Win> windows = new List<Win>();
            foreach (long handle in handles)
            {
                IntPtr hwnd = new IntPtr(handle);
                Win win = IsWindow(hwnd) ? Read(hwnd, origin) : null;
                if (win != null && !string.Equals(win.Monitor, gdi, StringComparison.OrdinalIgnoreCase)) windows.Add(win);
            }
            moves.Total = handles.Length;
            AskOver(windows, target, monitors, origin, AppWindows(), moves, names, refused);
            moves.Moved = names.Count;
            moves.Names = names.ToArray();
            moves.Refused = refused.ToArray();
            return moves;
        }

        static bool Topmost(IntPtr hwnd) { return (GetWindowLong(hwnd, GWL_EXSTYLE) & WS_EX_TOPMOST) != 0; }

        //: Maximising a window, or putting it down, brings it to the front. Put these windows ("some") back
        //: right behind the window that is in front of them in this order (first = on top), without making
        //: any of them the active one. The request goes to the window's own program after the ones that
        //: moved it, so the order comes out right however late a program gets to it.
        static void Restack(List<IntPtr> order, List<IntPtr> some)
        {
            for (int i = 0; i < order.Count && some.Count > 0; i++)
            {
                if (!some.Contains(order[i]) || !IsWindow(order[i])) continue;
                bool topmost = Topmost(order[i]);
                IntPtr front = IntPtr.Zero;   // none: this one is to be in front
                for (int j = i - 1; j >= 0 && front == IntPtr.Zero; j--)
                    if (IsWindow(order[j]) && Topmost(order[j]) == topmost) front = order[j];   // behind a topmost one it would become one
                SetWindowPos(order[i], front, 0, 0, 0, 0,
                             SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_ASYNCWINDOWPOS);
            }
        }

        static int orders;

        //: Whether these windows stand in this order (first = on top), as they were noted. If not, they are
        //: asked to, up to three times: busy programs carry out the requests of the end out of turn. Not
        //: when somebody has used the keyboard or the mouse for the last so many milliseconds: then the
        //: order is theirs.
        public static bool InOrder(Win[] saved, int milliseconds)
        {
            Aware();
            List<IntPtr> order = new List<IntPtr>();
            foreach (Win win in saved)
                if (win.State != 1 && IsSame(new IntPtr(win.Handle), win)) order.Add(new IntPtr(win.Handle));
            List<IntPtr> now = new List<IntPtr>();
            foreach (IntPtr hwnd in AppWindows())
                if (order.Contains(hwnd)) now.Add(hwnd);
            List<IntPtr> wrong = new List<IntPtr>();
            foreach (bool topmost in new bool[] { true, false })      // the ones that are always on top are a stack of their own
            {
                List<IntPtr> wanted = order.FindAll(delegate(IntPtr hwnd) { return Topmost(hwnd) == topmost; });
                List<IntPtr> are = now.FindAll(delegate(IntPtr hwnd) { return Topmost(hwnd) == topmost; });
                for (int i = 0; i < wanted.Count && i < are.Count; i++)
                {
                    if (wanted[i] == are[i]) continue;
                    wrong.AddRange(wanted.GetRange(i, wanted.Count - i));
                    break;
                }
            }
            if (wrong.Count == 0 || orders >= 3) return true;
            LASTINPUTINFO input = new LASTINPUTINFO();
            input.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
            if (GetLastInputInfo(ref input) && unchecked((uint)GetTickCount64() - input.dwTime) < milliseconds) return true;
            orders++;
            Restack(order, wrong);
            return false;
        }

        //: How far the window's screen has moved since the window was noted. Places are kept relative to
        //: the window's own screen, so a window goes back to its screen wherever that screen stands now,
        //: also when the main screen could not be put back.
        static POINT Moved(Win saved, List<MonitorData> monitors)
        {
            POINT moved = new POINT();
            if (saved.MonitorX == int.MinValue || saved.MonitorY == int.MinValue) return moved;
            MonitorData monitor = Named(monitors, saved.Monitor);
            if (monitor == null) return moved;
            moved.X = monitor.Bounds.Left - saved.MonitorX;
            moved.Y = monitor.Bounds.Top - saved.MonitorY;
            return moved;
        }

        //: The window's normal place, as Windows is to have it now. It counts from the main screen's work
        //: area: as that was then, as it is now.
        static RECT NormalNow(Win saved, POINT moved, POINT origin)
        {
            int dx = moved.X;
            int dy = moved.Y;
            if (saved.MonitorX != int.MinValue)
            {
                dx += saved.OriginX - origin.X;
                dy += saved.OriginY - origin.Y;
            }
            return Shift(Normal(saved), dx, dy);
        }

        static bool IsSame(IntPtr hwnd, Win saved)
        {
            if (!IsWindow(hwnd)) return false;
            uint process;
            GetWindowThreadProcessId(hwnd, out process);
            return (int)process == saved.ProcessId && ClassOf(hwnd) == saved.ClassName;
        }

        //: What Return has just asked for, for the window's Ask: a size that the window's program is to
        //: adapt to the screen's scaling, and where.
        static bool scaled;
        static RECT wanted;

        //: Ask a window ("now": as it is) back to exactly how it was, with no more than that takes: a window
        //: that is put down and maximised once more is seen to jump. For one that was maximised it is the
        //: step that is due now (see Step). A window that goes to a screen with another scaling is asked to
        //: the size that its program will turn into the right one (see Growth), so that it does not stand
        //: there too big first. False when Windows refused.
        static bool Return(Win saved, Win now, List<MonitorData> monitors, POINT origin)
        {
            IntPtr hwnd = new IntPtr(saved.Handle);
            POINT moved = Moved(saved, monitors);
            RECT normal = NormalNow(saved, moved, origin);
            bool there = SameScreen(now.Monitor, saved.Monitor);
            scaled = false;
            if (saved.State == 2 && now.State == 0 && there) return Answered(ShowWindowAsync(hwnd, SW_MAXIMIZE));
            bool ready = now.State == 0 && Same(Normal(now), normal);   // its normal place is right already
            if (ready && saved.State == 0) return PlaceAt(hwnd, Shift(Where(saved), moved.X, moved.Y));
            RECT goal = normal;
            MonitorData home = Named(monitors, saved.Monitor);
            double growth = saved.State == 1 || there || saved.Snapped ? 1 : Growth(hwnd, home);
            if (growth != 1)
            {
                RECT shrunk = Shift(Shrunk(normal, growth), origin.X, origin.Y);
                if (MonitorFromRect(ref shrunk, MONITOR_DEFAULTTONEAREST) == home.Handle)   // else it would not arrive
                {
                    goal = Shrunk(normal, growth);
                    scaled = true;
                    wanted = shrunk;
                }
            }
            if (saved.State == 2 && now.State == 0) return PlaceAt(hwnd, Shift(goal, origin.X, origin.Y));
            WINDOWPLACEMENT placement = NewPlacement();
            placement.flags = saved.Flags;
            placement.showCmd = saved.State == 1 ? SW_SHOWMINNOACTIVE : SW_SHOWNOACTIVATE;
            placement.ptMinPosition.X = saved.MinX;
            placement.ptMinPosition.Y = saved.MinY;
            placement.ptMaxPosition.X = saved.MaxX;
            placement.ptMaxPosition.Y = saved.MaxY;
            placement.rcNormalPosition = goal;
            bool done = Place(hwnd, placement);
            if (done && saved.Snapped) PlaceAt(hwnd, Shift(Where(saved), moved.X, moved.Y));
            return done;
        }

        //: A maximised window that is in its place again: put right the place it has when it is no longer
        //: maximised, if that is off. Its program may have changed that for the scaling of the screens on
        //: its way. This does not show. True when the window was asked.
        static bool PutNormal(Win saved, Win now, List<MonitorData> monitors, POINT origin)
        {
            RECT normal = NormalNow(saved, Moved(saved, monitors), origin);
            if (Same(Normal(now), normal)) return false;
            WINDOWPLACEMENT placement = NewPlacement();
            placement.flags = saved.Flags;
            placement.showCmd = SW_SHOWMAXIMIZED;
            placement.ptMinPosition.X = saved.MinX;
            placement.ptMinPosition.Y = saved.MinY;
            placement.ptMaxPosition.X = saved.MaxX;
            placement.ptMaxPosition.Y = saved.MaxY;
            placement.rcNormalPosition = normal;
            return Place(new IntPtr(saved.Handle), placement);
        }

        //: True when the window is where it was noted: same state, same screen, same place on that screen.
        //: "Exactly" also asks for its normal place, which shows only when it is no longer minimised,
        //: maximised or snapped. A minimised window's screen is the one its normal place is on: on a real
        //: PC Windows put its own idea of that place back a second after the helper's, and the window would
        //: have opened on another screen than before (1 Jan 2027).
        static bool At(Win saved, Win now, List<MonitorData> monitors, POINT origin, bool exactly)
        {
            if (now.State != saved.State) return false;
            POINT moved = Moved(saved, monitors);
            if (exactly && !Same(Normal(now), NormalNow(saved, moved, origin))) return false;
            if (saved.Monitor.Length == 0 || now.Monitor.Length == 0) return true;
            if (!SameScreen(now.Monitor, saved.Monitor)) return false;
            return saved.State != 0 || saved.MonitorX == int.MinValue || Same(Where(now), Shift(Where(saved), moved.X, moved.Y));
        }

        //: Put windows back as they were noted ("saved": the one on top first), and look again until all of
        //: them are there, for so many milliseconds at most (0: one look). The first time after a stream
        //: ("first") every window's normal place and the order of all windows are put back as well.
        public static Moves PutBack(Win[] saved, int milliseconds, bool first)
        {
            Aware();
            if (first) asks.Clear();
            Moves moves = new Moves();
            moves.Total = saved.Length;
            List<string> names = new List<string>();
            List<string> busy = new List<string>();
            List<string> refused = new List<string>();
            List<string> byHand = new List<string>();
            List<long> refusedHandles = new List<long>();
            List<IntPtr> order = new List<IntPtr>();
            foreach (Win win in saved) order.Add(new IntPtr(win.Handle));
            bool stacked = !first;
            long until = Clock() + milliseconds;
            List<long> slow = new List<long>();   // as in Gather
            bool over = false;
            while (true)
            {
                bool last = Clock() >= until;
                bool overtime = over;
                over = last;
                if (!overtime) slow.Clear();
                List<MonitorData> monitors = Monitors();
                POINT origin = WorkspaceOrigin(monitors);
                List<IntPtr> stack = new List<IntPtr>();
                moves.Away = moves.Waiting = moves.Gone = 0;
                busy.Clear();
                byHand.Clear();
                NewLook(monitors);
                for (int i = saved.Length - 1; i >= 0; i--)   // the lowest one first: the top one ends on top
                {
                    try
                    {
                        if (refusedHandles.Contains(saved[i].Handle)) continue;
                        Win now = IsSame(order[i], saved[i]) ? Read(order[i], origin) : null;
                        if (now == null)
                        {
                            moves.Gone++;
                            continue;
                        }
                        Ask ask = AskOf(order[i]);
                        Watch(order[i], ask, now);
                        if (Untouched(now))
                        {
                            moves.Waiting++;
                            moves.Away++;
                            continue;
                        }
                        if (At(saved[i], now, monitors, origin, first && ask.Times == 0))
                        {
                            Arrived(ask);
                            if (!stacked) stack.Add(order[i]);
                            // Once half a second after it was maximised, and once more when the screens have come
                            // to rest: Windows may give it its own idea of that place again until then.
                            if (saved[i].State == 2 && ask.Times > 0 && ask.Sized < 2 && Clock() - ask.Changed >= 500 &&
                                (ask.Sized == 0 || Clock() - screensChanged >= CalmFor) && PutNormal(saved[i], now, monitors, origin))
                            {
                                ask.Sized++;
                                stack.Add(order[i]);
                            }
                            continue;
                        }
                        if (overtime && ask.Step == 0 && !ask.Person)
                        {
                            moves.Away++;
                            if (slow.Contains(saved[i].Handle)) busy.Add(NameOf(order[i]));
                            continue;
                        }
                        int step = Step(saved[i].State, now, SameScreen(now.Monitor, saved[i].Monitor));
                        bool notNow = NotNow(order[i], ask, now, true, saved[i].State == 2, now.State == saved[i].State &&
                                             SameScreen(now.Monitor, saved[i].Monitor), step);
                        if (ask.Person)
                        {
                            byHand.Add(NameOf(order[i]));
                            continue;
                        }
                        moves.Away++;
                        if (ask.Times > 0)
                        {
                            busy.Add(NameOf(order[i]));
                            if (!overtime) slow.Add(saved[i].Handle);
                        }
                        if (notNow || ask.Times >= MaxAsks) continue;
                        string where = Whereabouts(saved[i], now, monitors);
                        if (Return(saved[i], now, monitors, origin))
                        {
                            if (first && ask.Times > 0) moves.Moved--;   // counted already
                            Asked(ask, now);
                            ask.Step = step;
                            ask.Scaled = scaled;
                            ask.Wanted = wanted;
                            stack.Add(order[i]);
                            moves.Moved++;
                            names.Add(where);
                        }
                        else
                        {
                            refused.Add(NameOf(order[i]) + " (" + Reason() + ")");
                            refusedHandles.Add(saved[i].Handle);
                            moves.Away--;
                        }
                    }
                    catch (Exception) { }
                }
                Restack(order, stack);
                stacked = true;
                bool stepping = Stepping();
                if (moves.Away == 0 || (last && !stepping)) break;
                Thread.Sleep(stepping ? StepPause : LookPause);
            }
            moves.Names = names.ToArray();
            moves.Busy = busy.ToArray();
            moves.Refused = refused.ToArray();
            moves.RefusedHandles = refusedHandles.ToArray();
            moves.ByHand = byHand.ToArray();
            return moves;
        }

        //: True when the window is in its place, or gone, since nothing more can be done for it then.
        public static bool InPlace(Win saved)
        {
            Aware();
            IntPtr hwnd = new IntPtr(saved.Handle);
            if (!IsSame(hwnd, saved)) return true;
            List<MonitorData> monitors = Monitors();
            POINT origin = WorkspaceOrigin(monitors);
            Win now = Read(hwnd, origin);
            return now == null || At(saved, now, monitors, origin, false);
        }

        static string Short(string gdi)
        {
            return gdi.StartsWith(@"\\.\", StringComparison.Ordinal) ? gdi.Substring(4) : gdi;
        }

        //: For the log: where a window is now, and where it was noted.
        static string Whereabouts(Win saved, Win now, List<MonitorData> monitors)
        {
            string[] states = { "", "minimised ", "maximised " };
            POINT moved = Moved(saved, monitors);
            return string.Format("{0}: {1}on {2} at {3},{4} {5}x{6}, was {7}on {8} at {9},{10} {11}x{12}",
                                 NameOf(new IntPtr(saved.Handle)), states[now.State], Short(now.Monitor), now.Left, now.Top,
                                 now.Right - now.Left, now.Bottom - now.Top,
                                 states[saved.State == 1 || saved.State == 2 ? saved.State : 0], Short(saved.Monitor),
                                 saved.Left + moved.X, saved.Top + moved.Y, saved.Right - saved.Left, saved.Bottom - saved.Top);
        }

        public static string Whereabouts(Win saved)
        {
            Aware();
            IntPtr hwnd = new IntPtr(saved.Handle);
            List<MonitorData> monitors = Monitors();
            Win now = IsSame(hwnd, saved) ? Read(hwnd, WorkspaceOrigin(monitors)) : null;
            return now == null ? saved.ClassName + ": gone" : Whereabouts(saved, now, monitors);
        }

        static bool InZone(IntPtr hwnd)
        {
            return GetProp(hwnd, "FancyZones_zones") != IntPtr.Zero || GetProp(hwnd, "FancyZones_zones_max128") != IntPtr.Zero;
        }

        //: For the log: programs whose windows PowerToys' FancyZones keeps in its zones. It can be set to
        //: put them back there whenever the screens or the taskbars change, against what the helper asks.
        public static string[] Zoned()
        {
            List<string> names = new List<string>();
            foreach (IntPtr hwnd in AppWindows())
            {
                if (!InZone(hwnd)) continue;
                string name = NameOf(hwnd);
                if (!names.Contains(name)) names.Add(name);
            }
            return names.ToArray();
        }

        //: Minutes since 1970 at which Windows started, to tell a saved session from before a restart.
        public static long BootMinutes()
        {
            DateTime boot = DateTime.UtcNow - TimeSpan.FromMilliseconds(GetTickCount64());
            return (long)(boot - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalMinutes;
        }

        public static bool RegisterKey()
        {
            return RegisterHotKey(IntPtr.Zero, HOTKEY_ID, MOD_CONTROL | MOD_ALT | MOD_SHIFT | MOD_NOREPEAT, VK_HOME);
        }

        public static void UnregisterKey()
        {
            UnregisterHotKey(IntPtr.Zero, HOTKEY_ID);
        }

        //: Wait for Ctrl+Alt+Shift+Home: 1 when pressed, 0 after the wait, -1 when told to stop.
        public static int WaitForKey(int milliseconds)
        {
            UIntPtr timer = SetTimer(IntPtr.Zero, UIntPtr.Zero, (uint)milliseconds, IntPtr.Zero);
            int result = -1;
            MSG message;
            while (GetMessage(out message, IntPtr.Zero, 0, 0) > 0)
            {
                if (message.message == WM_HOTKEY) { result = 1; break; }
                if (message.message == WM_TIMER && message.wParam == timer) { result = 0; break; }
            }
            KillTimer(IntPtr.Zero, timer);
            return result;
        }
    }
}
'@

if ($env:FROGTV_SCREENS_NATIVE) { $NativeSource = Get-Content -Raw $env:FROGTV_SCREENS_NATIVE }  # tests only

function Write-Log([string]$Text) {
    try {
        if (-not (Test-Path $UserDir)) { New-Item -ItemType Directory -Force -Path $UserDir | Out-Null }
        if ((Test-Path $LogPath) -and (Get-Item $LogPath).Length -gt 262144) {
            Set-Content -Path $LogPath -Value (Get-Content $LogPath -Tail 400) -Encoding UTF8
        }
        Add-Content -Path $LogPath -Value ('{0} {1}: {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Mode, $Text) -Encoding UTF8
    } catch { }
}

function Import-Native {
    if ('FrogTVScreens.Screens' -as [type]) { return }
    $sha = [Security.Cryptography.SHA256]::Create()
    $hash = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($NativeSource))) -replace '-', '').Substring(0, 12).ToLowerInvariant()
    $edition = [string]$PSVersionTable.PSEdition
    if (-not $edition) { $edition = 'desktop' }
    $dll = Join-Path $Here ('frogtv-screens-{0}-{1}.dll' -f $hash, $edition.ToLowerInvariant())
    if (-not (Test-Path $dll)) {
        try {
            Add-Type -TypeDefinition $NativeSource -Language CSharp -OutputAssembly $dll -OutputType Library -ErrorAction Stop
            # The compiled parts of earlier versions of this file are of no use any more.
            Get-ChildItem -Path $Here -Filter ('frogtv-screens-*-{0}.dll' -f $edition.ToLowerInvariant()) -ErrorAction SilentlyContinue |
                Where-Object { $_.FullName -ne $dll } | Remove-Item -Force -ErrorAction SilentlyContinue
        } catch {
            Write-Log "could not keep the compiled part in $dll ($($_.Exception.Message)); compiling it each time"
        }
    }
    if (-not ('FrogTVScreens.Screens' -as [type])) {
        if (Test-Path $dll) { Add-Type -Path $dll -ErrorAction Stop }
        else { Add-Type -TypeDefinition $NativeSource -Language CSharp -ErrorAction Stop }
    }
    if ($env:FROGTV_SCREENS_AGAIN) {   # tests only
        [FrogTVScreens.Screens]::AskAgain = [FrogTVScreens.Screens]::CalmFor = [int]$env:FROGTV_SCREENS_AGAIN
    }
}

function Save-Json($Data, [string]$Path) {
    $folder = Split-Path -Parent $Path
    if (-not (Test-Path $folder)) { New-Item -ItemType Directory -Force -Path $folder | Out-Null }
    $temp = "$Path.$PID.tmp"
    [IO.File]::WriteAllText($temp, ($Data | ConvertTo-Json -Depth 6 -Compress), (New-Object Text.UTF8Encoding($false)))
    Move-Item -Force -Path $temp -Destination $Path
}

function Read-Json([string]$Path) {
    if (-not (Test-Path $Path)) { return $null }
    try { return (Get-Content -Raw -Encoding UTF8 $Path | ConvertFrom-Json) } catch { return $null }
}

# One helper at a time changes the session file (begin, end and the key can overlap).
function Lock-Session {
    $mutex = New-Object Threading.Mutex($false, 'Local\FrogTVScreens')
    $owned = $false
    try { $owned = $mutex.WaitOne(15000) } catch [Threading.AbandonedMutexException] { $owned = $true }
    if (-not $owned) { Write-Log 'another FrogTV helper did not finish in 15 s; going ahead' }
    return @{ Mutex = $mutex; Owned = $owned }
}

function Unlock-Session($Lock) {
    if ($Lock.Owned) { try { $Lock.Mutex.ReleaseMutex() } catch { } }
    $Lock.Mutex.Dispose()
}

# Begin and end set their follow-up going (the listener, the check after the end) before their own
# work, so that it is ready when they are done. They hold the session's lock until then: the follow-up
# waits here for its turn.
function Wait-Turn {
    Unlock-Session (Lock-Session)
}

$WinFields = 'Handle', 'ProcessId', 'ClassName', 'State', 'Snapped', 'Flags', 'MinX', 'MinY', 'MaxX', 'MaxY',
             'NormalLeft', 'NormalTop', 'NormalRight', 'NormalBottom', 'Left', 'Top', 'Right', 'Bottom', 'Monitor',
             'MonitorX', 'MonitorY', 'OriginX', 'OriginY'

function ConvertFrom-Win($Win) {
    $copy = [ordered]@{}
    foreach ($name in $WinFields) { $copy[$name] = $Win.$name }
    return [pscustomobject]$copy
}

function Copy-Win($Saved) {
    $win = New-Object FrogTVScreens.Win
    foreach ($name in $WinFields) {
        if ($null -ne $Saved.$name) { $win.$name = $Saved.$name }
    }
    return $win
}

function Get-Screens {
    $displays = @([FrogTVScreens.Screens]::List())
    $names = @{}
    try {
        foreach ($monitor in @(Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorID -ErrorAction Stop)) {
            $text = -join (@($monitor.UserFriendlyName) | Where-Object { $_ -gt 0 } | ForEach-Object { [char]$_ })
            $names[($monitor.InstanceName -replace '_\d+$', '').ToUpperInvariant()] = $text.Trim()
        }
    } catch { }
    $list = foreach ($display in $displays) {
        $name = ''
        if ($display.Key -like '\\?\*#*#*') {
            $parts = $display.Key.Substring(4).Split('#')
            $name = $names[(($parts[0..2]) -join '\').ToUpperInvariant()]
        }
        if (-not $name -and $display.Monitor -and $display.Monitor -notmatch '^Generic ') { $name = $display.Monitor }
        [pscustomobject]@{ key = $display.Key; gdi = $display.Gdi; name = [string]$name; x = $display.X; y = $display.Y
                           width = $display.Width; height = $display.Height; primary = $display.Primary }
    }
    # Numbered from left to right (then top to bottom), as they stand on the desk.
    return @($list | Sort-Object x, y)
}

function Find-Screen([string]$Number) {
    $known = Read-Json $ScreensPath
    $wanted = @($known.screens) | Where-Object { [string]$_.number -eq $Number } | Select-Object -First 1
    if (-not $wanted) { return $null }
    $now = @([FrogTVScreens.Screens]::List())
    $match = $now | Where-Object { $_.Key -eq $wanted.key } | Select-Object -First 1
    if (-not $match) { $match = $now | Where-Object { $_.Gdi -eq $wanted.gdi } | Select-Object -First 1 }
    return $match
}

# The session's listener, when it is still running.
function Get-Listener($State) {
    if (-not $State -or -not $State.listener) { return $null }
    try {
        $process = Get-Process -Id ([int]$State.listener) -ErrorAction Stop
        $age = [math]::Abs(([DateTimeOffset]$process.StartTime).ToUnixTimeMilliseconds() / 1000 - [double]$State.listener_started)
        if ($process.ProcessName -match 'powershell|pwsh' -and $age -lt 10) { return $process }
    } catch { }
    return $null
}

function Stop-Listener($State) {
    $process = Get-Listener $State
    if ($process) { try { Stop-Process -Id $process.Id -Force -ErrorAction Stop } catch { } }
}

function Get-UnixTime { return [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() / 1000 }

# Where the screens that are connected now stood when the session began: one entry per screen, with
# the place it goes back to. Nothing when the main screen of then is not connected now.
function Get-OldLayout($State) {
    $layout = @($State.layout)
    $pairs = @(foreach ($display in @([FrogTVScreens.Screens]::List())) {
        $was = $layout | Where-Object { $_.key -and $_.key -eq $display.Key } | Select-Object -First 1
        if (-not $was) { $was = $layout | Where-Object { $_.gdi -eq $display.Gdi } | Select-Object -First 1 }
        [pscustomobject]@{ gdi = $display.Gdi; x = $display.X; y = $display.Y; was = $was; wantX = 0; wantY = 0 }
    })
    $main = $pairs | Where-Object { $_.was -and $_.was.primary } | Select-Object -First 1
    if (-not $main) { return $null }
    foreach ($pair in $pairs) {
        if ($pair.was) {
            $pair.wantX = [int]$pair.was.x
            $pair.wantY = [int]$pair.was.y
        } else {   # connected since then: it stays where it is beside the main screen
            $pair.wantX = $pair.x - $main.x
            $pair.wantY = $pair.y - $main.y
        }
    }
    return $pairs
}

# Which Windows this is, for the log lines about something that did not work.
function Get-WindowsText {
    try { return 'Windows ' + [Environment]::OSVersion.Version.ToString() } catch { return 'Windows ?' }
}

function Get-LayoutText {
    $parts = foreach ($display in @([FrogTVScreens.Screens]::List())) {
        '{0} at {1},{2}{3}' -f ($display.Gdi -replace '^\\\\\.\\', ''), $display.X, $display.Y, $(if ($display.Primary) { ' (main)' } else { '' })
    }
    return ($parts -join '; ')
}

# Puts the screens (and, when the session is from this Windows start, every window) back.
# Afterwards $script:ScreensBack says whether the screens stand as they did before the stream.
function Undo-Session($State, [bool]$Windows) {
    # The check after the end is set going now, beside the work below, so that it can look the moment
    # this end is done.
    $saved = @($State.windows | Where-Object { $_ })
    $check = $null
    if ($Windows -and $saved.Count -gt 0) { $check = Start-AfterCheck $State $saved } else { Stop-Listener $State }
    $script:ScreensBack = $true
    $wanted = Get-OldLayout $State
    if ($null -eq $wanted) {
        if (@($State.layout).Count -gt 0) {
            Write-Log 'the main screen from before the stream is not connected now; the screens stay as they are'
        }
    } else {
        $wanted = @($wanted)
        $names = [string[]]@($wanted | ForEach-Object { $_.gdi })
        $xs = [int[]]@($wanted | ForEach-Object { $_.wantX })
        $ys = [int[]]@($wanted | ForEach-Object { $_.wantY })
        if (-not [FrogTVScreens.Screens]::Stands($names, $xs, $ys, 0)) {
            $report = [FrogTVScreens.Screens]::SetLayout($names, $xs, $ys)
            $script:ScreensBack = [FrogTVScreens.Screens]::Stands($names, $xs, $ys, 0)
            if ($script:ScreensBack) {
                Write-Log "the screens are back as they were ($report)"
            } else {
                $asked = (0..($names.Count - 1) | ForEach-Object {
                    '{0} at {1},{2}' -f ($names[$_] -replace '^\\\\\.\\', ''), $xs[$_], $ys[$_] }) -join '; '
                Write-Log "the screens are NOT back as they were ($report). Asked for: $asked. They are: $(Get-LayoutText). $(Get-WindowsText)"
            }
            Start-Sleep -Milliseconds $SwitchPause
        }
    }
    if (-not $Windows -or $saved.Count -eq 0) { return }
    # Each window goes back to its place on its own screen, wherever that screen stands now.
    $wins = [FrogTVScreens.Win[]]@($saved | ForEach-Object { Copy-Win $_ })
    $running = $check -and $check.id -eq [string]$State.session   # the listener does the check: it is up
    $pass = [FrogTVScreens.Screens]::PutBack($wins, $(if ($running) { 0 } else { $LookFor }), $true)
    if ($check) {   # so that the check does not ask again what has just been asked
        $check | Add-Member -NotePropertyName asks -NotePropertyValue @([FrogTVScreens.Screens]::Notes()) -Force
        Save-Json $check $AfterPath
    }
    $done = $pass.Total - $pass.Gone - $pass.Waiting - @($pass.Refused).Count
    $text = "put back $done of $($pass.Total) windows, $($pass.Moved) of them had to move"
    if (@($pass.Busy).Count -gt 0) { $text += "; $(@($pass.Busy).Count) not there yet: " + (Join-Names $pass.Busy) }
    if ($pass.Waiting -gt 0) { $text += "; $($pass.Waiting) left to the check, because Windows is not done with them" }
    if ($pass.Gone -gt 0) { $text += "; $($pass.Gone) closed since the stream began" }
    if (@($pass.Refused).Count -gt 0) { $text += "; could not place $(@($pass.Refused).Count): " + (Join-Names $pass.Refused) }
    Write-Log $text
}

# "chrome (3), notepad": the names for a log line, each once, eight at most.
function Join-Names($Names) {
    $texts = @(@($Names) | Group-Object | Select-Object -First 8 | ForEach-Object {
        if ($_.Count -gt 1) { "$($_.Name) ($($_.Count))" } else { $_.Name } })
    return ($texts -join ', ')
}

# Starts another PowerShell with this file, hidden, that lives on when this one has ended.
function Start-Helper([string]$HelperMode, [string]$Id) {
    $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"",
                   '-Mode', $HelperMode, '-Session', $Id)
    $options = @{ FilePath = (Get-Process -Id $PID).Path; PassThru = $true }
    if ($PSVersionTable.PSEdition -ne 'Core' -or $IsWindows) {
        $options.WindowStyle = 'Hidden'
        $arguments = @('-WindowStyle', 'Hidden') + $arguments
    }
    return (Start-Process @options -ArgumentList $arguments)
}

# The after-check gets the windows as they were noted, and looks at them again for some seconds. The stream's
# listener does it: it finds its session's name in the file, stops listening and goes on with the check.
# When there is no listener any more, another PowerShell is started for it (-Mode settle). Gives what is in
# the file, or nothing when there will be no check.
function Start-AfterCheck($State, $Saved) {
    try {
        $id = [string]$State.session
        $listens = $id -and $State.PSObject.Properties['settles'] -and (Get-Listener $State)
        if (-not $listens) {
            Stop-Listener $State
            $id = [guid]::NewGuid().ToString('N')
        }
        $check = [pscustomobject]@{ id = $id; windows = @($Saved); asks = @() }
        Save-Json $check $AfterPath
        if (-not $listens) { [void](Start-Helper 'settle' $id) }
        return $check
    } catch {
        Write-Log "could not start the check after the end ($($_.Exception.Message))"
        return $null
    }
}

# Adds the windows the session does not know yet, as they are now, so "end" can put them back.
function Add-Windows($State) {
    $known = @{}
    foreach ($win in @($State.windows)) { $known[[string]$win.Handle] = $true }
    $list = New-Object Collections.ArrayList
    foreach ($win in @($State.windows)) { [void]$list.Add($win) }
    foreach ($win in @([FrogTVScreens.Screens]::Windows())) {
        if (-not $known.ContainsKey([string]$win.Handle)) { [void]$list.Add((ConvertFrom-Win $win)) }
    }
    $State.windows = @($list)
}

function Invoke-Begin {
    $started = Get-Date
    $target = Find-Screen $Screen
    if (-not $target) {
        Write-Log "screen $Screen is not connected now (or the set-up is from before a screen change); showing the main screen"
        return
    }
    $lock = Lock-Session
    try {
        $state = Read-Json $StatePath
        $boot = [FrogTVScreens.Screens]::BootMinutes()
        if ($state) {
            # The last stream never ended properly. Its record of how things were is the one that counts,
            # unless Windows has restarted since: then only the screens can still be put back.
            Stop-Listener $state
            if ([math]::Abs([long]$state.boot - $boot) -gt 2) {
                Write-Log 'a stream from before a restart was not ended; putting the screens back first'
                Undo-Session $state $false
                $state = $null
            }
        }
        # The listener, for as long as the stream lasts and a little longer: it brings over windows that are
        # still, or again, on another screen, and listens for the Ctrl+Alt+Shift+Home key. It is started
        # first of all, because it needs a second or more to come up, and longer once Windows is busy with
        # the switch; then it waits until this begin is done (Wait-Turn) and looks at once.
        $id = [guid]::NewGuid().ToString('N')
        $listener = $null
        try {
            Remove-Item -Force $ReadyPath -ErrorAction SilentlyContinue
            $listener = Start-Helper 'listen' $id
        } catch {
            Write-Log "could not start the listener ($($_.Exception.Message)); windows that stay behind are not asked again"
        }
        $listening = Get-UnixTime
        if (-not $state) {
            $layout = @([FrogTVScreens.Screens]::List() | ForEach-Object {
                [pscustomobject]@{ gdi = $_.Gdi; key = $_.Key; x = $_.X; y = $_.Y; primary = $_.Primary } })
            $state = [pscustomobject]@{ version = 1; boot = $boot; started = (Get-UnixTime); screen = $Screen
                                        session = ''; layout = $layout; windows = @(); listener = 0; listener_started = 0 }
        }
        # The listener of this version does the check after the end itself (Start-AfterCheck).
        $state | Add-Member -NotePropertyName settles -NotePropertyValue $true -Force
        # The check after the last stream's end is over: from here on the windows are this stream's.
        Remove-Item -Force $AfterPath -ErrorAction SilentlyContinue
        Add-Windows $state
        $state.screen = $Screen
        $state.session = $id
        $state.listener = if ($listener) { $listener.Id } else { 0 }
        $state.listener_started = $listening
        $state | Add-Member -NotePropertyName asks -NotePropertyValue @() -Force
        Save-Json $state $StatePath

        $timing = [Diagnostics.Stopwatch]::StartNew()
        $how = 'it is the main screen'
        if (-not $target.Primary) {
            $how = [string][FrogTVScreens.Screens]::MakePrimary($target.Gdi)
            $wait = if ($how -match 'ok$') { 4000 } else { 0 }
            if (-not [FrogTVScreens.Screens]::WaitForPrimary($target.Gdi, $wait)) {
                Write-Log "$($target.Gdi) did not become the main screen ($how); showing the main screen as it is. $(Get-WindowsText)"
                $how = 'not made the main screen'
            }
            Start-Sleep -Milliseconds $SwitchPause
        }
        $switched = $timing.Elapsed.TotalSeconds
        $timing.Restart()
        $moves = [FrogTVScreens.Screens]::Gather([FrogTVScreens.Screens]::PrimaryGdi(), $LookFor, $ReadyPath)
        $state.asks = @([FrogTVScreens.Screens]::Notes())   # so that the listener does not ask again what has just been asked
        Save-Json $state $StatePath
        Write-Log (("showing screen {0} ({1}; {2}); moved {3} of {4} windows" -f $Screen, $target.Gdi, $how, $moves.Moved, $moves.Total) +
                   (Get-RefusedText $moves) +
                   ("; start-up {0:N1} s, then {1:N1} s (switch {2:N1}, windows {3:N1}); helper {4}" -f $StartUp,
                    ((Get-Date) - $started).TotalSeconds, $switched, $timing.Elapsed.TotalSeconds, $HelperVersion))
    } finally {
        Unlock-Session $lock
    }
}

function Invoke-End {
    $started = Get-Date
    $lock = Lock-Session
    try {
        $state = Read-Json $StatePath
        if (-not $state) { Write-Log 'nothing to put back'; return }
        $sameStart = [math]::Abs([long]$state.boot - [FrogTVScreens.Screens]::BootMinutes()) -le 2
        Undo-Session $state $sameStart
        $tries = 1
        if ($state.PSObject.Properties['tries']) { $tries += [int]$state.tries }
        if ($script:ScreensBack -or $tries -ge $EndTries) {
            Remove-Item -Force $StatePath -ErrorAction SilentlyContinue
            if (-not $script:ScreensBack) {
                Write-Log "gave up after $tries tries; choose the main screen in Windows: Settings > System > Display"
            }
        } else {
            # The record of how the screens were stays, so that it can be tried again: by the end of
            # the next stream, or by running this file with -Mode end. The windows are done with.
            $state | Add-Member -NotePropertyName tries -NotePropertyValue $tries -Force
            $state.windows = @()
            $state.listener = 0
            $state.session = ''
            Save-Json $state $StatePath
            Write-Log 'kept the record of how the screens were; the end of the next stream tries again'
        }
        Write-Log ("done; start-up {0:N1} s, then {1:N1} s" -f $StartUp, ((Get-Date) - $started).TotalSeconds)
    } finally {
        Unlock-Session $lock
    }
}

# For the log: the windows that were asked and are not there yet, and the ones that Windows would not let this program move,
# and why.
function Get-RefusedText($Moves) {
    $text = ''
    $busy = @($Moves.Busy)
    if ($busy.Count -gt 0) { $text += "; $($busy.Count) not there yet: " + (Join-Names $busy) }
    if ($Moves.Waiting -gt 0) { $text += "; $($Moves.Waiting) to be asked when Windows is done with them" }
    $refused = @($Moves.Refused)
    if ($refused.Count -gt 0) { $text += "; could not move $($refused.Count): " + (Join-Names $refused) }
    return $text
}

# For the log, once the first looks are over (begin has the TV waiting, so it leaves this to the listener):
# which windows are still elsewhere, which ones are left alone on purpose, and which ones PowerToys keeps in
# zones, a common reason for a window that is pulled back again and again.
function Get-SettledText([string]$Shown) {
    $away = @([FrogTVScreens.Screens]::StillAway($Shown))
    $text = if ($away.Count -eq 0) { 'every window that FrogTV can move is on the shown screen now' }
            else { 'still on other screens after the first looks: ' + (Join-Names $away) }
    $left = @([FrogTVScreens.Screens]::LeftAlone($Shown))
    if ($left.Count -gt 0) { $text += "; left alone on other screens: $($left.Count): " + (($left | Select-Object -First 6) -join ', ') }
    $zoned = @([FrogTVScreens.Screens]::Zoned())
    if ($zoned.Count -gt 0) { $text += '; kept in zones by PowerToys FancyZones: ' + (Join-Names $zoned) }
    return $text
}

function Invoke-Gather {
    $lock = Lock-Session
    try {
        $state = Read-Json $StatePath
        if ($Session -and (-not $state -or [string]$state.session -ne $Session)) { return }   # the stream has just ended
        if ($state) { Add-Windows $state; Save-Json $state $StatePath }
        $moves = [FrogTVScreens.Screens]::Gather([FrogTVScreens.Screens]::PrimaryGdi(), $LookFor, '')
        Write-Log ("brought $($moves.Moved) of $($moves.Total) windows to the main screen" + (Get-RefusedText $moves))
    } finally {
        Unlock-Session $lock
    }
}

# Brings over the windows that are not on the shown screen: all of them while things still settle after
# the switch, later only windows that opened on another screen. Each is noted first, as it is, so that
# the end of the stream can put it back.
function Invoke-Follow([bool]$Settling) {
    Invoke-FollowOnce $Settling
    # A maximised window that has just been put down is looked at again at once, so that it is not seen
    # like that for long.
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ([FrogTVScreens.Screens]::Stepping() -and $watch.ElapsedMilliseconds -lt 1500) {
        Start-Sleep -Milliseconds 20
        Invoke-FollowOnce $Settling
    }
}

function Invoke-FollowOnce([bool]$Settling) {
    # Which screen is shown is asked for again whenever the listener checks its stream (Invoke-Listen).
    if (-not $script:Shown) { $script:Shown = [string][FrogTVScreens.Screens]::PrimaryGdi() }
    $main = $script:Shown
    $strays = [long[]]@([FrogTVScreens.Screens]::Strays($main, $Settling))
    $stuck = @([FrogTVScreens.Screens]::Stuck())
    if ($stuck.Count -gt 0) {
        Write-Log ("still on another screen after being asked over $([FrogTVScreens.Screens]::MaxAsks) times: " +
                   (($stuck | Select-Object -First 8) -join ', '))
    }
    if ($strays.Count -eq 0) { return }
    $lock = Lock-Session
    try {
        $state = Read-Json $StatePath
        if (-not $state -or [string]$state.session -ne $Session) { return }
        Add-Windows $state
        Save-Json $state $StatePath
        $moves = [FrogTVScreens.Screens]::Bring($strays, $main)
        if ($moves.Moved -gt 0) {
            Write-Log (("brought $($moves.Moved) more windows to the shown screen: " + (Join-Names $moves.Names)) +
                       (Get-RefusedText $moves) + ('; {0:N1} s after begin' -f $script:Clock.Elapsed.TotalSeconds))
        } elseif (@($moves.Refused).Count -gt 0) {
            Write-Log ((Get-RefusedText $moves) -replace '^; ', '')
        }
    } finally {
        Unlock-Session $lock
    }
}

# The check after the end of a stream: looks at the windows again and again for some seconds and puts
# back the ones that Windows or their programs have moved since. It stops as soon as a new stream begins.
function Invoke-Settle {
    $after = Read-Json $AfterPath
    if (-not $after -or [string]$after.id -ne $Session) { return }
    $script:Mode = 'settle'   # what the log calls it, also when the listener does it
    Wait-Turn
    $after = Read-Json $AfterPath   # the end has added what it has asked
    if (-not $after -or [string]$after.id -ne $Session) { return }
    $wins = @(@($after.windows) | ForEach-Object { Copy-Win $_ })
    [FrogTVScreens.Screens]::TakeNotes([string[]]@($after.asks | Where-Object { $_ }))
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $refused = New-Object Collections.ArrayList   # not in place, and Windows does not let this program move them
    $again = New-Object Collections.ArrayList
    $away = 0          # when a window was last seen out of its place
    $wait = 100
    do {
        # Sooner while a maximised window is between two steps of its way back.
        Start-Sleep -Milliseconds $(if ([FrogTVScreens.Screens]::Stepping()) { 20 } else { $wait })
        $wait = $AfterEvery
        $at = $clock.ElapsedMilliseconds
        $last = $at -ge $AfterLongest
        $lock = Lock-Session
        try {
            $now = Read-Json $AfterPath
            if (-not $now -or [string]$now.id -ne $Session) { return }
            $pass = [FrogTVScreens.Screens]::PutBack([FrogTVScreens.Win[]]$wins, 0, $false)
            # Once all are back, the one that was on top is to be on top again.
            if ($pass.Away -eq 0 -and $wins.Count -gt 0 -and -not [FrogTVScreens.Screens]::InOrder([FrogTVScreens.Win[]]$wins, [int]$at)) { $away = $at }
        } finally {
            Unlock-Session $lock
        }
        if ($pass.Away -gt 0) { $away = $at }
        # Asking for refused ones again would be refused again: only the others are looked at from here on.
        for ($i = 0; $i -lt @($pass.RefusedHandles).Count; $i++) {
            $handle = $pass.RefusedHandles[$i]
            [void]$refused.Add(@{ Win = ($wins | Where-Object { $_.Handle -eq $handle } | Select-Object -First 1); Why = $pass.Refused[$i] })
            $wins = @($wins | Where-Object { $_.Handle -ne $handle })
        }
        if ($pass.Moved -gt 0) {
            # The first two such looks say where each window was found, later ones only which windows.
            $names = if ($again.Count -lt 2) { (@($pass.Names) | Select-Object -First 6) -join '; ' }
                     else { Join-Names @($pass.Names | ForEach-Object { ($_ -split ': ', 2)[0] }) }
            [void]$again.Add(('at {0:0.0} s: ' -f ($at / 1000)) + $names)
        }
    } until ($last -or $wins.Count -eq 0 -or ($at -ge $AfterLeast -and $at - $away -ge $AfterCalm))
    if ($pass.Away -gt 0) { Start-Sleep -Milliseconds 400 }
    $lock = Lock-Session
    try {
        $now = Read-Json $AfterPath
        if (-not $now -or [string]$now.id -ne $Session) { return }
        Remove-Item -Force $AfterPath -ErrorAction SilentlyContinue
    } finally {
        Unlock-Session $lock
    }
    $astray = @($wins | Where-Object { -not [FrogTVScreens.Screens]::InPlace($_) })
    $text = if ($astray.Count -eq 0) { "all $($wins.Count) windows are where they were" }
            else { "$($astray.Count) of $($wins.Count) windows are not where they were: " +
                   ((@($astray | Select-Object -First 6 | ForEach-Object { [string][FrogTVScreens.Screens]::Whereabouts($_) })) -join '; ') }
    if (@($pass.ByHand).Count -gt 0) { $text += '; left where the person put them: ' + (Join-Names $pass.ByHand) }
    $not = @($refused | Where-Object { -not [FrogTVScreens.Screens]::InPlace($_.Win) })
    if ($not.Count -gt 0) {
        $text += "; $($not.Count) more that FrogTV cannot move: " + ((@($not | Select-Object -First 6 | ForEach-Object {
            '{0}; {1}' -f $_.Why, (([string][FrogTVScreens.Screens]::Whereabouts($_.Win)) -split ': ', 2)[1] })) -join ' / ')
    }
    if ($again.Count -gt 0) { $text += '. Asked again after the end: ' + (($again | Select-Object -First 12) -join ' | ') }
    Write-Log $text
}

# When the session file was last written, to notice cheaply that the stream has ended.
function Get-StateStamp {
    try { return [IO.File]::GetLastWriteTimeUtc($StatePath).Ticks } catch { return 0 }
}

function Invoke-Listen {
    [void][FrogTVScreens.Screens]::PrimaryGdi()   # so that the first real look does not wait for anything to load
    try { [IO.File]::WriteAllText($ReadyPath, $Session) } catch { }   # begin leaves the rest to this listener now
    Wait-Turn
    $script:Clock = [Diagnostics.Stopwatch]::StartNew()
    $state = Read-Json $StatePath
    if ($state -and [string]$state.session -eq $Session -and $state.PSObject.Properties['asks']) {
        [FrogTVScreens.Screens]::TakeNotes([string[]]@($state.asks | Where-Object { $_ }))
    }
    $key = [FrogTVScreens.Screens]::RegisterKey()
    $ready = "; start-up {0:N1} s" -f $StartUp
    if ($key) {
        Write-Log "looking out for windows on other screens; $KeyText brings all of them over$ready"
    } else {
        Write-Log "looking out for windows on other screens; $KeyText is taken by another program; it does nothing during this stream$ready"
    }
    $clock = $script:Clock
    $checked = Get-Date
    $stamp = -1
    $look = 0
    # When the next look is due: the first looks come at set times after begin, the later ones every
    # $FollowLater milliseconds. In between the listener only glances at whether its stream is ending.
    $due = if ($FollowLooks.Count -gt 0) { $FollowLooks[0] } else { $FollowLater }
    try {
        while ($true) {
            $wait = [math]::Min($ListenTick, [math]::Max(1, $due - $clock.ElapsedMilliseconds))
            $result = [FrogTVScreens.Screens]::WaitForKey([int]$wait)
            if ($result -lt 0) { break }
            # The end is at work, and leaves the check after it to this listener.
            if ([IO.File]::Exists($AfterPath) -and [string](Read-Json $AfterPath).id -eq $Session) { break }
            # The stream has ended when the session file is gone or belongs to another stream.
            $now = Get-StateStamp
            if ($now -ne $stamp -or ((Get-Date) - $checked).TotalSeconds -ge $ListenCheck) {
                $state = Read-Json $StatePath
                if (-not $state -or [string]$state.session -ne $Session) { break }
                $stamp = $now
                $checked = Get-Date
                $script:Shown = ''
            }
            if ($result -eq 1) { Invoke-Gather; continue }
            if ($clock.ElapsedMilliseconds -lt $due) { continue }
            Invoke-Follow ($look -lt $FollowLooks.Count)
            $look++
            $due = if ($look -lt $FollowLooks.Count) { [math]::Max($due + $FollowLooks[$look], $clock.ElapsedMilliseconds + 50) }
                   else { $clock.ElapsedMilliseconds + $FollowLater }
            if ($look -eq $FollowLooks.Count) { Write-Log (Get-SettledText $script:Shown) }
        }
    } finally {
        if ($key) { [FrogTVScreens.Screens]::UnregisterKey() }
    }
    Invoke-Settle   # when the end asked for it; nothing otherwise
}

#: Seconds from the start of this PowerShell until the helper could begin its work. The log says it:
#: Sunshine, and so the TV, waits for that as well, and the helper's own count starts after it.
$StartUp = 0

try {
    Import-Native
    try { $StartUp = ((Get-Date) - [Diagnostics.Process]::GetCurrentProcess().StartTime).TotalSeconds } catch { }
    switch ($Mode) {
        'build' { [FrogTVScreens.Screens]::List() | Out-Null; Write-Output '{"ok":true}' }
        'list' { Write-Output (ConvertTo-Json -Compress -InputObject @(Get-Screens)) }
        'begin' { Invoke-Begin }
        'end' { Invoke-End }
        'gather' { Invoke-Gather }
        'listen' { Invoke-Listen }
        'settle' { Invoke-Settle }
    }
} catch {
    Write-Log "failed: $($_.Exception.Message)"
    if ($Mode -in 'build', 'list') {
        Write-Output (ConvertTo-Json -Compress -InputObject @{ ok = $false; error = $_.Exception.Message })
    }
}
exit 0
