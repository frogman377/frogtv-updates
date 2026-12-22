# FrogTV screens helper for Windows.
#
# Lets a FrogTV box show any one of this PC's screens, and brings every window to the screen you
# see on the TV. FrogTV's set-up (connect.ps1 or screens.ps1 from the TV box) puts this file in
# C:\ProgramData\FrogTV and adds one "Screen N" entry per screen to Sunshine. Sunshine runs it, as
# you, when the TV starts or leaves one of those entries:
#
#   -Mode begin -Screen N   remembers which screen is the main one and where every window is,
#                           makes screen N the main one (Sunshine shows the main screen), and
#                           brings every window to it. While the TV shows it, Ctrl+Alt+Shift+Home
#                           brings over windows that opened somewhere else.
#   -Mode end               puts the main screen and every window back where they were.
#
# Other modes: list (this PC's screens, as JSON), gather (bring every window to the main screen
# now), build (prepare the compiled part once), listen (the Ctrl+Alt+Shift+Home key; begin starts
# it and end stops it).
#
# It never stops a stream: problems go to %LOCALAPPDATA%\FrogTV\screens.log and the TV then shows
# the PC's main screen as it is.

param(
    [ValidateSet('list', 'begin', 'end', 'gather', 'build', 'listen')]
    [string]$Mode = 'list',
    [string]$Screen = '',
    [string]$Session = ''
)

$ErrorActionPreference = 'Stop'
$Here = if ($PSScriptRoot) { $PSScriptRoot } else { Join-Path $env:ProgramData 'FrogTV' }
$UserDir = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'FrogTV'
if ($env:FROGTV_SCREENS_USER_DIR) { $UserDir = $env:FROGTV_SCREENS_USER_DIR }
$StatePath = Join-Path $UserDir 'screens-session.json'
$LogPath = Join-Path $UserDir 'screens.log'
$ScreensPath = Join-Path $Here 'screens.json'
$KeyText = 'Ctrl+Alt+Shift+Home'
#: Seconds the listener waits between checks that the stream it belongs to is still on.
$ListenCheck = 15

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
        [DllImport("user32.dll")]
        static extern bool SetWindowPlacement(IntPtr hwnd, ref WINDOWPLACEMENT placement);
        [DllImport("user32.dll")]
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
        const uint MONITOR_DEFAULTTONEAREST = 2;
        const int MONITORINFOF_PRIMARY = 1;
        const int GWL_STYLE = -16;
        const int GWL_EXSTYLE = -20;
        const int WS_CHILD = 0x40000000;
        const int WS_CAPTION = 0x00C00000;
        const int WS_EX_TOOLWINDOW = 0x80;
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

        //: Put the screens at these places, with "primary" as the main screen. "" when Windows took it.
        public static string Apply(string[] gdi, int[] x, int[] y, string primary)
        {
            Aware();
            StringBuilder problems = new StringBuilder();
            for (int i = 0; i < gdi.Length; i++)
            {
                DEVMODE mode = NewMode();
                if (!EnumDisplaySettings(gdi[i], ENUM_CURRENT_SETTINGS, ref mode))
                {
                    problems.Append(gdi[i] + " is gone; ");
                    continue;
                }
                mode.dmFields = DM_POSITION;
                mode.dmPositionX = x[i];
                mode.dmPositionY = y[i];
                uint flags = CDS_UPDATEREGISTRY | CDS_NORESET;
                if (string.Equals(gdi[i], primary, StringComparison.OrdinalIgnoreCase)) flags |= CDS_SET_PRIMARY;
                int result = ChangeDisplaySettingsEx(gdi[i], ref mode, IntPtr.Zero, flags, IntPtr.Zero);
                if (result != 0) problems.Append(gdi[i] + " said " + result + "; ");
            }
            int applied = ApplyDisplaySettings(IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero);
            if (applied != 0) problems.Append("applying said " + applied);
            return problems.ToString();
        }

        //: Make this screen the main one, keeping the screens where they are relative to each other.
        public static string MakePrimary(string gdi)
        {
            Display[] displays = List();
            Display target = null;
            foreach (Display display in displays)
                if (string.Equals(display.Gdi, gdi, StringComparison.OrdinalIgnoreCase)) target = display;
            if (target == null) return gdi + " is not part of the desktop";
            if (target.Primary && target.X == 0 && target.Y == 0) return "";
            string[] names = new string[displays.Length];
            int[] xs = new int[displays.Length];
            int[] ys = new int[displays.Length];
            for (int i = 0; i < displays.Length; i++)
            {
                names[i] = displays[i].Gdi;
                xs[i] = displays[i].X - target.X;
                ys[i] = displays[i].Y - target.Y;
            }
            return Apply(names, xs, ys, target.Gdi);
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

        //: The windows a person would call "my apps": what Alt+Tab shows, plus dialogs with a title bar.
        static bool IsAppWindow(IntPtr hwnd, uint ownProcess)
        {
            if (!IsWindowVisible(hwnd)) return false;
            uint process;
            GetWindowThreadProcessId(hwnd, out process);
            if (process == ownProcess) return false;
            int cloaked = 0;
            try
            {
                if (DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, out cloaked, 4) == 0 && cloaked != 0) return false;
            }
            catch (DllNotFoundException) { }
            int style = GetWindowLong(hwnd, GWL_STYLE);
            int extended = GetWindowLong(hwnd, GWL_EXSTYLE);
            if ((style & WS_CHILD) != 0) return false;
            bool appWindow = (extended & WS_EX_APPWINDOW) != 0;
            if (!appWindow && (extended & (WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE)) != 0) return false;
            if (!appWindow && GetWindow(hwnd, GW_OWNER) != IntPtr.Zero && (style & WS_CAPTION) != WS_CAPTION) return false;
            if (Array.IndexOf(ShellClasses, ClassOf(hwnd)) >= 0) return false;
            if (!IsIconic(hwnd))
            {
                RECT rect;
                if (!GetWindowRect(hwnd, out rect) || rect.Right - rect.Left < 8 || rect.Bottom - rect.Top < 8) return false;
            }
            return true;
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

        static bool Place(IntPtr hwnd, WINDOWPLACEMENT placement, bool maximise)
        {
            placement.flags = (placement.flags & WPF_RESTORETOMAXIMIZED) | WPF_ASYNCWINDOWPLACEMENT;
            bool done = SetWindowPlacement(hwnd, ref placement);
            if (maximise) ShowWindowAsync(hwnd, SW_MAXIMIZE);
            return done;
        }

        static bool MoveTo(IntPtr hwnd, MonitorData target, POINT origin)
        {
            Win win = Read(hwnd, origin);
            if (win == null || string.Equals(win.Monitor, target.Gdi, StringComparison.OrdinalIgnoreCase)) return false;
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
                return SetWindowPos(hwnd, IntPtr.Zero, goal.Left, goal.Top, goal.Right - goal.Left, goal.Bottom - goal.Top,
                                    SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_ASYNCWINDOWPOS);
            }
            WINDOWPLACEMENT placement = NewPlacement();
            GetWindowPlacement(hwnd, ref placement);
            RECT normal = Shift(placement.rcNormalPosition, origin.X, origin.Y);
            placement.rcNormalPosition = Shift(Fit(normal, source.Work, target.Work), -origin.X, -origin.Y);
            // A maximised window is first put down, not maximised, on the new screen and then maximised there.
            placement.showCmd = win.State == 1 ? SW_SHOWMINNOACTIVE : SW_SHOWNOACTIVATE;
            return Place(hwnd, placement, win.State == 2);
        }

        //: Bring every app window to this screen. Returns how many were moved (-1: no such screen).
        public static int Gather(string gdi)
        {
            Aware();
            MonitorData target = null;
            foreach (MonitorData monitor in Monitors())
                if (string.Equals(monitor.Gdi, gdi, StringComparison.OrdinalIgnoreCase)) target = monitor;
            if (target == null) return -1;
            POINT origin = WorkspaceOrigin();
            List<IntPtr> windows = AppWindows();
            int moved = 0;
            // Bottom window first, then the order is put back, so the window that was on top stays on top.
            for (int i = windows.Count - 1; i >= 0; i--)
            {
                try { if (MoveTo(windows[i], target, origin)) moved++; } catch (Exception) { }
            }
            if (moved > 0) Restack(windows);
            return moved;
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

        //: Put a window back exactly as it was. False when it is gone (or the handle now belongs to another window).
        public static bool Restore(Win saved)
        {
            Aware();
            IntPtr hwnd = new IntPtr(saved.Handle);
            if (!IsWindow(hwnd)) return false;
            uint process;
            GetWindowThreadProcessId(hwnd, out process);
            if ((int)process != saved.ProcessId || ClassOf(hwnd) != saved.ClassName) return false;
            WINDOWPLACEMENT placement = NewPlacement();
            placement.flags = saved.Flags;
            placement.showCmd = saved.State == 1 ? SW_SHOWMINNOACTIVE : SW_SHOWNOACTIVATE;
            placement.ptMinPosition.X = saved.MinX;
            placement.ptMinPosition.Y = saved.MinY;
            placement.ptMaxPosition.X = saved.MaxX;
            placement.ptMaxPosition.Y = saved.MaxY;
            placement.rcNormalPosition.Left = saved.NormalLeft;
            placement.rcNormalPosition.Top = saved.NormalTop;
            placement.rcNormalPosition.Right = saved.NormalRight;
            placement.rcNormalPosition.Bottom = saved.NormalBottom;
            bool done = Place(hwnd, placement, saved.State == 2);
            if (saved.Snapped)
            {
                SetWindowPos(hwnd, IntPtr.Zero, saved.Left, saved.Top, saved.Right - saved.Left, saved.Bottom - saved.Top,
                             SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_ASYNCWINDOWPOS);
            }
            return done;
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
    try { return (Get-Content -Raw $Path | ConvertFrom-Json) } catch { return $null }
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

$WinFields = 'Handle', 'ProcessId', 'ClassName', 'State', 'Snapped', 'Flags', 'MinX', 'MinY', 'MaxX', 'MaxY',
             'NormalLeft', 'NormalTop', 'NormalRight', 'NormalBottom', 'Left', 'Top', 'Right', 'Bottom', 'Monitor'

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

# Puts the screens (and, when the session is from this Windows start, every window) back.
function Undo-Session($State, [bool]$Windows) {
    Stop-Listener $State
    $layout = @($State.layout)
    $now = @([FrogTVScreens.Screens]::List())
    $differs = $false
    foreach ($screen in $layout) {
        $current = $now | Where-Object { $_.Gdi -eq $screen.gdi } | Select-Object -First 1
        if (-not $current -or $current.X -ne $screen.x -or $current.Y -ne $screen.y -or $current.Primary -ne $screen.primary) { $differs = $true }
    }
    if ($differs -and $layout.Count -gt 0) {
        $primary = ($layout | Where-Object { $_.primary } | Select-Object -First 1).gdi
        $problem = [FrogTVScreens.Screens]::Apply([string[]]@($layout | ForEach-Object { $_.gdi }),
                                                   [int[]]@($layout | ForEach-Object { $_.x }),
                                                   [int[]]@($layout | ForEach-Object { $_.y }), [string]$primary)
        if ($problem) { Write-Log "screens not all put back: $problem" }
        if (-not [FrogTVScreens.Screens]::WaitForPrimary([string]$primary, 4000)) { Write-Log "$primary is not the main screen again yet" }
        Start-Sleep -Milliseconds 300   # Windows moves the taskbar and windows around for a moment
    }
    if (-not $Windows) { return }
    $saved = @($State.windows)
    $back = 0
    for ($i = $saved.Count - 1; $i -ge 0; $i--) {   # bottom window first, the top one ends on top
        try { if ([FrogTVScreens.Screens]::Restore((Copy-Win $saved[$i]))) { $back += 1 } } catch { }
    }
    if ($back -gt 0) { [FrogTVScreens.Screens]::RestackHandles([long[]]@($saved | ForEach-Object { [long]$_.Handle })) }
    Write-Log "put back $back of $($saved.Count) windows"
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
        Add-Windows $state
        $state.screen = $Screen
        $state.session = [guid]::NewGuid().ToString('N')
        Save-Json $state $StatePath

        if (-not $target.Primary) {
            $problem = [FrogTVScreens.Screens]::MakePrimary($target.Gdi)
            if ($problem) { Write-Log "making $($target.Gdi) the main screen: $problem" }
            if (-not [FrogTVScreens.Screens]::WaitForPrimary($target.Gdi, 4000)) { Write-Log "$($target.Gdi) did not become the main screen" }
            Start-Sleep -Milliseconds 400   # Windows moves the taskbar and windows around for a moment
        }
        $moved = [FrogTVScreens.Screens]::Gather([FrogTVScreens.Screens]::PrimaryGdi())

        # The Ctrl+Alt+Shift+Home key, for as long as the stream lasts (end stops it).
        $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"",
                       '-Mode', 'listen', '-Session', $state.session)
        $options = @{ FilePath = (Get-Process -Id $PID).Path; PassThru = $true }
        if ($PSVersionTable.PSEdition -ne 'Core' -or $IsWindows) {
            $options.WindowStyle = 'Hidden'
            $arguments = @('-WindowStyle', 'Hidden') + $arguments
        }
        $listener = Start-Process @options -ArgumentList $arguments
        $state.listener = $listener.Id
        $state.listener_started = (Get-UnixTime)
        Save-Json $state $StatePath
        Write-Log ("showing screen {0} ({1}); moved {2} windows; {3:N1} s" -f $Screen, $target.Gdi, $moved, ((Get-Date) - $started).TotalSeconds)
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
        Remove-Item -Force $StatePath -ErrorAction SilentlyContinue
        Write-Log ("done; {0:N1} s" -f ((Get-Date) - $started).TotalSeconds)
    } finally {
        Unlock-Session $lock
    }
}

function Invoke-Gather {
    $lock = Lock-Session
    try {
        $state = Read-Json $StatePath
        if ($state) { Add-Windows $state; Save-Json $state $StatePath }
        $moved = [FrogTVScreens.Screens]::Gather([FrogTVScreens.Screens]::PrimaryGdi())
        Write-Log "brought $moved windows to the main screen"
    } finally {
        Unlock-Session $lock
    }
}

function Invoke-Listen {
    if (-not [FrogTVScreens.Screens]::RegisterKey()) {
        Write-Log "$KeyText is taken by another program; it does nothing during this stream"
        return
    }
    try {
        while ($true) {
            $result = [FrogTVScreens.Screens]::WaitForKey($ListenCheck * 1000)
            if ($result -lt 0) { break }
            $state = Read-Json $StatePath
            if (-not $state -or [string]$state.session -ne $Session) { break }   # the stream has ended
            if ($result -eq 1) { Invoke-Gather }
        }
    } finally {
        [FrogTVScreens.Screens]::UnregisterKey()
    }
}

try {
    Import-Native
    switch ($Mode) {
        'build' { [FrogTVScreens.Screens]::List() | Out-Null; Write-Output '{"ok":true}' }
        'list' { Write-Output (ConvertTo-Json -Compress -InputObject @(Get-Screens)) }
        'begin' { Invoke-Begin }
        'end' { Invoke-End }
        'gather' { Invoke-Gather }
        'listen' { Invoke-Listen }
    }
} catch {
    Write-Log "failed: $($_.Exception.Message)"
    if ($Mode -in 'build', 'list') {
        Write-Output (ConvertTo-Json -Compress -InputObject @{ ok = $false; error = $_.Exception.Message })
    }
}
exit 0
