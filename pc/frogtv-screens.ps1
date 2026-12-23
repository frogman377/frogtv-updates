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
$HelperVersion = '0.3.13'
$Here = if ($PSScriptRoot) { $PSScriptRoot } else { Join-Path $env:ProgramData 'FrogTV' }
$UserDir = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'FrogTV'
if ($env:FROGTV_SCREENS_USER_DIR) { $UserDir = $env:FROGTV_SCREENS_USER_DIR }
$StatePath = Join-Path $UserDir 'screens-session.json'
$LogPath = Join-Path $UserDir 'screens.log'
$AfterPath = Join-Path $UserDir 'screens-after.json'
$ScreensPath = Join-Path $Here 'screens.json'
$KeyText = 'Ctrl+Alt+Shift+Home'
#: Seconds the listener waits between checks that the stream it belongs to is still on.
$ListenCheck = 15
#: The listener looks for windows that are not on the shown screen. Begin starts it before it switches
#: the screens, because a hidden PowerShell takes seconds to start on some PCs; so it is ready the
#: moment begin is done. Its first looks follow one another after so many milliseconds (0, 0.5, 1.2, 2,
#: 3, 4.5, 6.5, 9 and 12 s after begin): for some seconds after the switch Windows rebuilds the
#: taskbars, and Chrome and programs built like it drop a move that reaches them meanwhile, so a
#: window is asked again until it has come. After those looks the listener looks every $FollowLater
#: milliseconds, for windows that open on another screen.
$FollowLooks = 0, 500, 700, 800, 1000, 1500, 2000, 2500, 3000
$FollowLater = 2000
if ($env:FROGTV_SCREENS_SETTLE) {   # tests only: other gaps, or "off" for none of those first looks
    $FollowLooks = @($env:FROGTV_SCREENS_SETTLE -split ',' | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ })
}
#: After the end of a stream the windows are looked at again, so many milliseconds after one another
#: (0.3, 0.8, 1.5, 2.5, 4 and 6 s after the end): Windows and some programs still move windows for
#: some seconds after the screens have changed. When one of the last two looks still had to put a
#: window back, looking goes on every $AfterMore milliseconds until two looks in a row find every
#: window in its place, for at most $AfterMost more looks (16 s after the end). This runs beside the
#: end (which starts it before its own work, so that it is ready in time): the end itself, which
#: Sunshine waits for, stays short.
$AfterLooks = 300, 500, 700, 1000, 1500, 2000
$AfterMore = 2000
$AfterMost = 5
if ($env:FROGTV_SCREENS_AFTER) {   # tests only
    $AfterLooks = @($env:FROGTV_SCREENS_AFTER -split ',' | ForEach-Object { [int]$_ })
    $AfterMore = $AfterLooks[-1]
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

    //: What came of asking windows over to a screen.
    public class Moves
    {
        public int Moved;                             // windows that were asked to move (-1: no such screen)
        public int Total;                             // windows that were looked at
        public string[] Names = new string[0];        // their programs, when the caller wants them for the log
        public string[] Refused = new string[0];      // "program (why)": windows that Windows would not let this program move
        public string[] Left = new string[0];         // "program [kind] (why)": windows on other screens that are left alone on purpose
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
        [DllImport("user32.dll")]
        static extern bool ShowWindowAsync(IntPtr hwnd, int command);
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
        const uint GW_OWNER = 4;
        const int DWMWA_CLOAKED = 14;
        const int WPF_ASYNCWINDOWPLACEMENT = 0x4;
        const int WPF_RESTORETOMAXIMIZED = 0x2;
        const int SW_SHOWMINNOACTIVE = 7;
        const int SW_SHOWNOACTIVATE = 4;
        const int SW_MAXIMIZE = 3;
        const uint SWP_NOSIZE = 0x1;
        const uint SWP_NOMOVE = 0x2;
        const uint SWP_NOZORDER = 0x4;
        const uint SWP_NOACTIVATE = 0x10;
        const uint SWP_NOOWNERZORDER = 0x200;
        const uint SWP_ASYNCWINDOWPOS = 0x4000;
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
            return monitor;
        }

        //: Window placements count from the main screen's work area, not from its corner.
        static POINT WorkspaceOrigin()
        {
            POINT origin = new POINT();
            foreach (MonitorData monitor in Monitors())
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
        //: alone on purpose (tool windows, pop-ups without a title bar), the biggest first.
        static string[] LeftAlone(MonitorData target)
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
                    if (on == null || string.Equals(on.Gdi, target.Gdi, StringComparison.OrdinalIgnoreCase)) return true;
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
            POINT origin = WorkspaceOrigin();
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

        static bool Place(IntPtr hwnd, WINDOWPLACEMENT placement, bool maximise)
        {
            placement.flags = (placement.flags & WPF_RESTORETOMAXIMIZED) | WPF_ASYNCWINDOWPLACEMENT;
            bool done = SetWindowPlacement(hwnd, ref placement);
            refusal = done ? 0 : Marshal.GetLastWin32Error();
            if (maximise && done) ShowWindowAsync(hwnd, SW_MAXIMIZE);
            return done;
        }

        //: 1: the window was asked to go to that screen, 0: it is there already (or gone), -1: Windows refused.
        static int MoveTo(IntPtr hwnd, MonitorData target, POINT origin)
        {
            Win win = Read(hwnd, origin);
            if (win == null || string.Equals(win.Monitor, target.Gdi, StringComparison.OrdinalIgnoreCase)) return 0;
            MonitorData source = null;
            foreach (MonitorData monitor in Monitors())
                if (string.Equals(monitor.Gdi, win.Monitor, StringComparison.OrdinalIgnoreCase)) source = monitor;
            if (source == null) source = target;
            if (win.State == 0)
            {
                RECT actual = new RECT();
                actual.Left = win.Left;
                actual.Top = win.Top;
                actual.Right = win.Right;
                actual.Bottom = win.Bottom;
                RECT goal = Fit(actual, source.Work, target.Work);
                bool asked = SetWindowPos(hwnd, IntPtr.Zero, goal.Left, goal.Top, goal.Right - goal.Left, goal.Bottom - goal.Top,
                                          SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_ASYNCWINDOWPOS);
                refusal = asked ? 0 : Marshal.GetLastWin32Error();
                return asked ? 1 : -1;
            }
            WINDOWPLACEMENT placement = NewPlacement();
            GetWindowPlacement(hwnd, ref placement);
            RECT normal = Shift(placement.rcNormalPosition, origin.X, origin.Y);
            placement.rcNormalPosition = Shift(Fit(normal, source.Work, target.Work), -origin.X, -origin.Y);
            // A maximised window is first put down, not maximised, on the new screen and then maximised there.
            placement.showCmd = win.State == 1 ? SW_SHOWMINNOACTIVE : SW_SHOWNOACTIVATE;
            return Place(hwnd, placement, win.State == 2) ? 1 : -1;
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

        //: How often each window has been asked over to the shown screen, and which windows have been seen
        //: on it. The listener keeps these for as long as its stream lasts.
        static Dictionary<string, int> asked = new Dictionary<string, int>();
        static Dictionary<string, bool> seen = new Dictionary<string, bool>();
        //: Windows that have been asked as often as they will be and are still on another screen: the ones
        //: the log has been told about, and the ones it has yet to be told about.
        static Dictionary<string, bool> told = new Dictionary<string, bool>();
        static List<string> stuck = new List<string>();

        //: Ask windows over to this screen: these ones, or every app window. With "named", the result
        //: carries the programs of the windows that were asked.
        static Moves BringTo(string gdi, List<IntPtr> some, bool named)
        {
            Aware();
            Moves moves = new Moves();
            MonitorData target = null;
            foreach (MonitorData monitor in Monitors())
                if (string.Equals(monitor.Gdi, gdi, StringComparison.OrdinalIgnoreCase)) target = monitor;
            if (target == null)
            {
                moves.Moved = -1;
                return moves;
            }
            POINT origin = WorkspaceOrigin();
            List<IntPtr> order = AppWindows();
            List<IntPtr> windows = some ?? order;
            moves.Total = windows.Count;
            List<string> names = new List<string>();
            List<string> refused = new List<string>();
            // Bottom window first, then the order is put back, so the window that was on top stays on top.
            for (int i = windows.Count - 1; i >= 0; i--)
            {
                int result = 0;
                try { result = MoveTo(windows[i], target, origin); } catch (Exception) { }
                if (result == 0) continue;
                string key = KeyOf(windows[i]);
                int times;
                asked.TryGetValue(key, out times);
                if (result > 0)
                {
                    asked[key] = times + 1;
                    moves.Moved++;
                    if (named) names.Add(NameOf(windows[i]));
                }
                else
                {
                    asked[key] = MaxAsks;      // asking again would be refused again
                    told[key] = true;
                    refused.Add(NameOf(windows[i]) + " (" + Reason() + ")");
                }
            }
            if (moves.Moved > 0) Restack(order);
            moves.Names = names.ToArray();
            moves.Refused = refused.ToArray();
            if (some == null)
            {
                try { moves.Left = LeftAlone(target); } catch (Exception) { }
            }
            return moves;
        }

        //: Bring every app window to this screen.
        public static Moves Gather(string gdi)
        {
            return BringTo(gdi, null, false);
        }

        //: The app windows that are not on this screen and should be asked over. While things settle after
        //: the switch that is every such window: Windows and some programs put windows back for a moment.
        //: Later it is only a window that has never been on this screen (it opened somewhere else); one
        //: that was here and is somewhere else now was put there by the person. No window is asked more
        //: than MaxAsks times.
        public static long[] Strays(string gdi, bool settling)
        {
            Aware();
            POINT origin = WorkspaceOrigin();
            List<long> strays = new List<long>();
            foreach (IntPtr hwnd in AppWindows())
            {
                Win win = null;
                try { win = Read(hwnd, origin); } catch (Exception) { }
                if (win == null || win.Monitor.Length == 0) continue;
                string key = KeyOf(hwnd);
                if (string.Equals(win.Monitor, gdi, StringComparison.OrdinalIgnoreCase))
                {
                    seen[key] = true;
                    continue;
                }
                int times;
                asked.TryGetValue(key, out times);
                if (times >= MaxAsks)
                {
                    if (!told.ContainsKey(key))
                    {
                        told[key] = true;
                        stuck.Add(NameOf(hwnd) + " (on " + Short(win.Monitor) + ")");
                    }
                    continue;
                }
                if (!settling && seen.ContainsKey(key)) continue;
                strays.Add(win.Handle);
            }
            return strays.ToArray();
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
            List<IntPtr> windows = new List<IntPtr>();
            foreach (long handle in handles)
            {
                IntPtr hwnd = new IntPtr(handle);
                if (IsWindow(hwnd)) windows.Add(hwnd);
            }
            return BringTo(gdi, windows, true);
        }

        //: Put windows back in this order (first = on top), without making any of them the active one.
        public static void Restack(List<IntPtr> topFirst)
        {
            Thread.Sleep(250);
            for (int i = topFirst.Count - 1; i >= 0; i--)
            {
                if (!IsWindow(topFirst[i])) continue;
                SetWindowPos(topFirst[i], IntPtr.Zero, 0, 0, 0, 0,
                             SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_ASYNCWINDOWPOS);
            }
        }

        public static void RestackHandles(long[] topFirst)
        {
            List<IntPtr> handles = new List<IntPtr>();
            foreach (long handle in topFirst) handles.Add(new IntPtr(handle));
            Restack(handles);
        }

        //: How far the window's screen has moved since the window was noted. Places are kept relative to
        //: the window's own screen, so a window goes back to its screen wherever that screen stands now,
        //: also when the main screen could not be put back.
        static POINT Moved(Win saved)
        {
            POINT moved = new POINT();
            if (saved.MonitorX == int.MinValue || saved.MonitorY == int.MinValue) return moved;
            foreach (MonitorData monitor in Monitors())
            {
                if (!string.Equals(monitor.Gdi, saved.Monitor, StringComparison.OrdinalIgnoreCase)) continue;
                moved.X = monitor.Bounds.Left - saved.MonitorX;
                moved.Y = monitor.Bounds.Top - saved.MonitorY;
            }
            return moved;
        }

        static bool IsSame(IntPtr hwnd, Win saved)
        {
            if (!IsWindow(hwnd)) return false;
            uint process;
            GetWindowThreadProcessId(hwnd, out process);
            return (int)process == saved.ProcessId && ClassOf(hwnd) == saved.ClassName;
        }

        //: Put a window back exactly as it was. False when it is gone (or the handle now belongs to another window).
        public static bool Restore(Win saved)
        {
            Aware();
            IntPtr hwnd = new IntPtr(saved.Handle);
            if (!IsSame(hwnd, saved)) return false;
            POINT moved = Moved(saved);
            // The normal place counts from the main screen's work area: as it was then, as it is now.
            int dx = moved.X;
            int dy = moved.Y;
            if (saved.MonitorX != int.MinValue)
            {
                POINT origin = WorkspaceOrigin();
                dx += saved.OriginX - origin.X;
                dy += saved.OriginY - origin.Y;
            }
            WINDOWPLACEMENT placement = NewPlacement();
            placement.flags = saved.Flags;
            placement.showCmd = saved.State == 1 ? SW_SHOWMINNOACTIVE : SW_SHOWNOACTIVATE;
            placement.ptMinPosition.X = saved.MinX;
            placement.ptMinPosition.Y = saved.MinY;
            placement.ptMaxPosition.X = saved.MaxX;
            placement.ptMaxPosition.Y = saved.MaxY;
            placement.rcNormalPosition.Left = saved.NormalLeft + dx;
            placement.rcNormalPosition.Top = saved.NormalTop + dy;
            placement.rcNormalPosition.Right = saved.NormalRight + dx;
            placement.rcNormalPosition.Bottom = saved.NormalBottom + dy;
            bool done = Place(hwnd, placement, saved.State == 2);
            if (saved.Snapped)
            {
                SetWindowPos(hwnd, IntPtr.Zero, saved.Left + moved.X, saved.Top + moved.Y, saved.Right - saved.Left,
                             saved.Bottom - saved.Top, SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_ASYNCWINDOWPOS);
            }
            return done;
        }

        //: For the log, right after Restore said no: the window's program and why Windows would not place
        //: it. Nothing when the window is simply gone.
        public static string WhyNot(Win saved)
        {
            IntPtr hwnd = new IntPtr(saved.Handle);
            if (!IsSame(hwnd, saved)) return "";
            return NameOf(hwnd) + " (" + Reason() + ")";
        }

        //: True when the window is where it was noted: same state, same screen, same place on that screen.
        //: Also true for a window that is gone, since nothing more can be done for it.
        public static bool InPlace(Win saved)
        {
            Aware();
            IntPtr hwnd = new IntPtr(saved.Handle);
            if (!IsSame(hwnd, saved)) return true;
            int state = IsIconic(hwnd) ? 1 : (IsZoomed(hwnd) ? 2 : 0);
            if (state != saved.State) return false;
            if (state == 1 || saved.Monitor.Length == 0) return true;
            MonitorData now = Describe(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST));
            if (now == null) return true;
            if (!string.Equals(now.Gdi, saved.Monitor, StringComparison.OrdinalIgnoreCase)) return false;
            if (state == 2 || saved.MonitorX == int.MinValue) return true;
            POINT moved = Moved(saved);
            RECT rect;
            if (!GetWindowRect(hwnd, out rect)) return true;
            return Math.Abs(rect.Left - saved.Left - moved.X) <= 2 && Math.Abs(rect.Top - saved.Top - moved.Y) <= 2 &&
                   Math.Abs(rect.Right - saved.Right - moved.X) <= 2 && Math.Abs(rect.Bottom - saved.Bottom - moved.Y) <= 2;
        }

        static string Short(string gdi)
        {
            return gdi.StartsWith(@"\\.\", StringComparison.Ordinal) ? gdi.Substring(4) : gdi;
        }

        //: For the log: where a window is now, and where it was noted.
        public static string Whereabouts(Win saved)
        {
            Aware();
            IntPtr hwnd = new IntPtr(saved.Handle);
            if (!IsSame(hwnd, saved)) return saved.ClassName + ": gone";
            string[] states = { "", "minimised ", "maximised " };
            int state = IsIconic(hwnd) ? 1 : (IsZoomed(hwnd) ? 2 : 0);
            RECT rect;
            if (!GetWindowRect(hwnd, out rect)) return saved.ClassName + ": gone";
            MonitorData now = Describe(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST));
            POINT moved = Moved(saved);
            return string.Format("{0}: {1}on {2} at {3},{4} {5}x{6}, was {7}on {8} at {9},{10} {11}x{12}",
                                 NameOf(hwnd), states[state], Short(now == null ? "" : now.Gdi), rect.Left, rect.Top,
                                 rect.Right - rect.Left, rect.Bottom - rect.Top,
                                 states[saved.State == 1 || saved.State == 2 ? saved.State : 0], Short(saved.Monitor),
                                 saved.Left + moved.X, saved.Top + moved.Y, saved.Right - saved.Left, saved.Bottom - saved.Top);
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

# Begin and end start their follow-up (the listener, the check after the end) before their own work,
# so that it is ready when they are done. They hold the session's lock until then: the follow-up waits
# here for its turn.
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

function Stop-Listener($State) {
    if (-not $State -or -not $State.listener) { return }
    try {
        $process = Get-Process -Id ([int]$State.listener) -ErrorAction Stop
        $age = [math]::Abs(([DateTimeOffset]$process.StartTime).ToUnixTimeMilliseconds() / 1000 - [double]$State.listener_started)
        if ($process.ProcessName -match 'powershell|pwsh' -and $age -lt 10) { Stop-Process -Id $process.Id -Force -ErrorAction Stop }
    } catch { }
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
    Stop-Listener $State
    # The check after the end is started now, beside the work below, so that it can look the moment
    # this end is done; what starting it takes is taken off a wait further down.
    $saved = @($State.windows | Where-Object { $_ })
    $spent = 0
    if ($Windows -and $saved.Count -gt 0) {
        $from = Get-Date
        Start-AfterCheck $saved
        $spent = ((Get-Date) - $from).TotalMilliseconds
    }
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
            Start-Sleep -Milliseconds 300   # Windows moves the taskbar and windows around for a moment
        }
    }
    if (-not $Windows) { return }
    # Each window goes back to its place on its own screen, wherever that screen stands now.
    $back = New-Object Collections.ArrayList
    $refused = New-Object Collections.ArrayList
    $gone = 0
    for ($i = $saved.Count - 1; $i -ge 0; $i--) {   # bottom window first, the top one ends on top
        try {
            $win = Copy-Win $saved[$i]
            if ([FrogTVScreens.Screens]::Restore($win)) { [void]$back.Add($win); continue }
            $why = [string][FrogTVScreens.Screens]::WhyNot($win)
            if ($why) { [void]$refused.Add($why) } else { $gone++ }
        } catch { }
    }
    $text = "put back $($back.Count) of $($saved.Count) windows"
    if ($back.Count -gt 0) {
        $order = [long[]]@($saved | ForEach-Object { [long]$_.Handle })
        [FrogTVScreens.Screens]::RestackHandles($order)
        # Windows places a window a moment after it is asked to: look a quarter of a second later, and
        # put back what is not in its place yet. The later looks are the after-check's.
        $left = 250 - $spent
        if ($left -gt 0) { Start-Sleep -Milliseconds ([int]$left) }
        $astray = @($back | Where-Object { -not [FrogTVScreens.Screens]::InPlace($_) })
        if ($astray.Count -gt 0) {
            foreach ($win in $astray) { try { [void][FrogTVScreens.Screens]::Restore($win) } catch { } }
            [FrogTVScreens.Screens]::RestackHandles($order)
            $text += "; $($astray.Count) needed a second go"
        }
    }
    if ($gone -gt 0) { $text += "; $gone closed since the stream began" }
    if ($refused.Count -gt 0) {
        $text += "; could not place $($refused.Count): " + ((@($refused) | Select-Object -First 8) -join ', ')
    }
    Write-Log $text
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

# The after-check (-Mode settle) gets the windows as they were noted, and looks at them a few times more.
function Start-AfterCheck($Saved) {
    try {
        $id = [guid]::NewGuid().ToString('N')
        Save-Json ([pscustomobject]@{ id = $id; windows = @($Saved) }) $AfterPath
        [void](Start-Helper 'settle' $id)
    } catch {
        Write-Log "could not start the check after the end ($($_.Exception.Message))"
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
        if (-not $state) {
            $layout = @([FrogTVScreens.Screens]::List() | ForEach-Object {
                [pscustomobject]@{ gdi = $_.Gdi; key = $_.Key; x = $_.X; y = $_.Y; primary = $_.Primary } })
            $state = [pscustomobject]@{ version = 1; boot = $boot; started = (Get-UnixTime); screen = $Screen
                                        session = ''; layout = $layout; windows = @(); listener = 0; listener_started = 0 }
        }
        # The check after the last stream's end is over: from here on the windows are this stream's.
        Remove-Item -Force $AfterPath -ErrorAction SilentlyContinue
        Add-Windows $state
        $state.screen = $Screen
        $state.session = [guid]::NewGuid().ToString('N')
        Save-Json $state $StatePath

        # The listener, for as long as the stream lasts (end stops it): it brings over windows that are
        # still, or again, on another screen, and listens for the Ctrl+Alt+Shift+Home key. It is started
        # here, beside the work below, so that it is ready when this begin is done: it waits for that
        # (Wait-Turn) and then looks at once.
        try {
            $listener = Start-Helper 'listen' $state.session
            $state.listener = $listener.Id
            $state.listener_started = (Get-UnixTime)
            Save-Json $state $StatePath
        } catch {
            Write-Log "could not start the listener ($($_.Exception.Message)); windows that stay behind are not asked again"
        }

        $how = 'it is the main screen'
        if (-not $target.Primary) {
            $how = [string][FrogTVScreens.Screens]::MakePrimary($target.Gdi)
            $wait = if ($how -match 'ok$') { 4000 } else { 0 }
            if (-not [FrogTVScreens.Screens]::WaitForPrimary($target.Gdi, $wait)) {
                Write-Log "$($target.Gdi) did not become the main screen ($how); showing the main screen as it is. $(Get-WindowsText)"
                $how = 'not made the main screen'
            }
            Start-Sleep -Milliseconds 400   # Windows moves the taskbar and windows around for a moment
        }
        $moves = [FrogTVScreens.Screens]::Gather([FrogTVScreens.Screens]::PrimaryGdi())
        Write-Log (("showing screen {0} ({1}; {2}); moved {3} of {4} windows" -f $Screen, $target.Gdi, $how, $moves.Moved, $moves.Total) +
                   (Get-RefusedText $moves) + ("; start-up {0:N1} s, then {1:N1} s; helper {2}" -f
                                              $StartUp, ((Get-Date) - $started).TotalSeconds, $HelperVersion))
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

# For the log: the windows that Windows would not let this program move, and why; and the windows on
# other screens that the helper leaves alone on purpose.
function Get-RefusedText($Moves) {
    $text = ''
    $refused = @($Moves.Refused)
    if ($refused.Count -gt 0) { $text += "; could not move $($refused.Count): " + (($refused | Select-Object -First 8) -join ', ') }
    $left = @($Moves.Left)
    if ($left.Count -gt 0) { $text += "; left alone on other screens: $($left.Count): " + (($left | Select-Object -First 6) -join ', ') }
    return $text
}

function Invoke-Gather {
    $lock = Lock-Session
    try {
        $state = Read-Json $StatePath
        if ($state) { Add-Windows $state; Save-Json $state $StatePath }
        $moves = [FrogTVScreens.Screens]::Gather([FrogTVScreens.Screens]::PrimaryGdi())
        Write-Log ("brought $($moves.Moved) of $($moves.Total) windows to the main screen" + (Get-RefusedText $moves))
    } finally {
        Unlock-Session $lock
    }
}

# Brings over the windows that are not on the shown screen: all of them while things still settle after
# the switch, later only windows that opened on another screen. Each is noted first, as it is, so that
# the end of the stream can put it back.
function Invoke-Follow([bool]$Settling) {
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
            Write-Log ("brought $($moves.Moved) more windows to the shown screen: " +
                       ((@($moves.Names) | Select-Object -First 8) -join ', ') + (Get-RefusedText $moves))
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
    $wins = @(@($after.windows) | ForEach-Object { Copy-Win $_ })
    Wait-Turn
    $again = New-Object Collections.ArrayList
    $astray = @()
    $look = 0
    $planned = 0
    $calm = 0          # looks in a row that found every window in its place
    while ($true) {
        $wait = if ($look -lt $AfterLooks.Count) { $AfterLooks[$look] } else { $AfterMore }
        Start-Sleep -Milliseconds $wait
        $planned += $wait
        $look++
        $lock = Lock-Session
        try {
            $now = Read-Json $AfterPath
            if (-not $now -or [string]$now.id -ne $Session) { return }
            $astray = @($wins | Where-Object { -not [FrogTVScreens.Screens]::InPlace($_) })
            if ($astray.Count -eq 0) {
                $calm++
            } else {
                $calm = 0
                $names = @($astray | ForEach-Object { [string][FrogTVScreens.Screens]::Whereabouts($_) })
                foreach ($win in $astray) { try { [void][FrogTVScreens.Screens]::Restore($win) } catch { } }
                # The first two such looks say where each window was found, later ones only which windows.
                $between = '; '
                if ($again.Count -ge 2) {
                    $names = @($names | ForEach-Object { ($_ -split ': ', 2)[0] })
                    $between = ', '
                }
                [void]$again.Add(("look {0} at {1:0.#} s: " -f $look, ($planned / 1000)) + (($names | Select-Object -First 6) -join $between))
            }
        } finally {
            Unlock-Session $lock
        }
        if ($look -lt $AfterLooks.Count) { continue }
        if ($calm -ge 2 -or $look -ge $AfterLooks.Count + $AfterMost) { break }
    }
    if ($astray.Count -gt 0) {
        Start-Sleep -Milliseconds 400
        $astray = @($astray | Where-Object { -not [FrogTVScreens.Screens]::InPlace($_) })
    }
    $lock = Lock-Session
    try {
        $now = Read-Json $AfterPath
        if (-not $now -or [string]$now.id -ne $Session) { return }
        Remove-Item -Force $AfterPath -ErrorAction SilentlyContinue
    } finally {
        Unlock-Session $lock
    }
    $text = if ($astray.Count -eq 0) { "all $($wins.Count) windows are where they were" }
            else { "$($astray.Count) of $($wins.Count) windows are not where they were: " +
                   ((@($astray | Select-Object -First 6 | ForEach-Object { [string][FrogTVScreens.Screens]::Whereabouts($_) })) -join '; ') }
    if ($again.Count -gt 0) { $text += '. Put back once more after the end: ' + ($again -join ' | ') }
    Write-Log $text
}

# When the session file was last written, to notice cheaply that the stream has ended.
function Get-StateStamp {
    try { return [IO.File]::GetLastWriteTimeUtc($StatePath).Ticks } catch { return 0 }
}

function Invoke-Listen {
    Wait-Turn
    $key = [FrogTVScreens.Screens]::RegisterKey()
    $ready = "; start-up {0:N1} s" -f $StartUp
    if ($key) {
        Write-Log "looking out for windows on other screens; $KeyText brings all of them over$ready"
    } else {
        Write-Log "looking out for windows on other screens; $KeyText is taken by another program; it does nothing during this stream$ready"
    }
    $began = Get-Date
    $checked = Get-Date
    $stamp = -1
    $look = 0
    $due = 0
    try {
        while ($true) {
            # The first looks come at set times after begin, the later ones every $FollowLater milliseconds.
            $settling = $look -lt $FollowLooks.Count
            $wait = $FollowLater
            if ($settling) {
                $wait = [math]::Max(1, [int]($due + $FollowLooks[$look] - ((Get-Date) - $began).TotalMilliseconds))
            }
            $result = [FrogTVScreens.Screens]::WaitForKey($wait)
            if ($result -lt 0) { break }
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
            Invoke-Follow $settling
            if ($settling) { $due += $FollowLooks[$look]; $look++ }
        }
    } finally {
        if ($key) { [FrogTVScreens.Screens]::UnregisterKey() }
    }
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
