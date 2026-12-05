// rdp-keepalive (Windows)
//
// Keeps a Microsoft Remote Desktop (RDP) session from timing out by clicking
// the remote Start button: a left click opens the Start menu, a left click one
// second later closes it again.
//
// Windows port of rdp-keepalive.swift. The macOS build reads window geometry
// through the Accessibility API; here the same geometry comes from the Win32
// client rectangle, which needs no permission at all. The one thing Windows
// does police is integrity levels: a normal process cannot inject input into
// an elevated window (UIPI), which is the equivalent of the macOS
// Accessibility grant and is checked before the first click.
//
// Build with build.ps1; it uses the C# compiler that ships with Windows.

using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace RdpKeepAlive
{
    internal enum Role
    {
        Session,
        ConnectionManager,
        Ignored,
    }

    internal enum Anchor
    {
        BottomLeft,
        TopLeft,
    }

    internal enum ActionMode
    {
        Pair,
        Click,
        Move,
        Key,
    }

    // ---------------------------------------------------------------------
    // Win32
    // ---------------------------------------------------------------------

    internal static class Native
    {
        public const int GWL_STYLE = -16;
        public const int GA_ROOT = 2;
        public const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;
        public const uint TOKEN_QUERY = 0x0008;
        public const int TokenIntegrityLevel = 25;
        public const int DWMWA_CLOAKED = 14;
        public const uint MONITOR_DEFAULTTONEAREST = 2;
        public const int SW_HIDE = 0;
        public const int SW_RESTORE = 9;

        public const int SM_XVIRTUALSCREEN = 76;
        public const int SM_YVIRTUALSCREEN = 77;
        public const int SM_CXVIRTUALSCREEN = 78;
        public const int SM_CYVIRTUALSCREEN = 79;

        public const uint INPUT_MOUSE = 0;
        public const uint INPUT_KEYBOARD = 1;
        public const uint MOUSEEVENTF_MOVE = 0x0001;
        public const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
        public const uint MOUSEEVENTF_LEFTUP = 0x0004;
        public const uint MOUSEEVENTF_RIGHTDOWN = 0x0008;
        public const uint MOUSEEVENTF_RIGHTUP = 0x0010;
        public const uint MOUSEEVENTF_MIDDLEDOWN = 0x0020;
        public const uint MOUSEEVENTF_MIDDLEUP = 0x0040;
        public const uint MOUSEEVENTF_ABSOLUTE = 0x8000;
        public const uint MOUSEEVENTF_VIRTUALDESK = 0x4000;
        public const uint KEYEVENTF_KEYUP = 0x0002;
        public const uint KEYEVENTF_EXTENDEDKEY = 0x0001;

        [StructLayout(LayoutKind.Sequential)]
        public struct RECT
        {
            public int Left;
            public int Top;
            public int Right;
            public int Bottom;

            public int Width { get { return Right - Left; } }
            public int Height { get { return Bottom - Top; } }
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct POINT
        {
            public int X;
            public int Y;

            public POINT(int x, int y)
            {
                X = x;
                Y = y;
            }
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct MONITORINFO
        {
            public int cbSize;
            public RECT rcMonitor;
            public RECT rcWork;
            public uint dwFlags;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct LASTINPUTINFO
        {
            public uint cbSize;
            public uint dwTime;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct MOUSEINPUT
        {
            public int dx;
            public int dy;
            public uint mouseData;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct KEYBDINPUT
        {
            public ushort wVk;
            public ushort wScan;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct HARDWAREINPUT
        {
            public uint uMsg;
            public ushort wParamL;
            public ushort wParamH;
        }

        [StructLayout(LayoutKind.Explicit)]
        public struct InputUnion
        {
            [FieldOffset(0)]
            public MOUSEINPUT mi;

            [FieldOffset(0)]
            public KEYBDINPUT ki;

            [FieldOffset(0)]
            public HARDWAREINPUT hi;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct INPUT
        {
            public uint type;
            public InputUnion u;
        }

        public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

        [DllImport("user32.dll")]
        public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

        [DllImport("user32.dll")]
        public static extern bool EnumChildWindows(IntPtr hWndParent, EnumWindowsProc lpEnumFunc, IntPtr lParam);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern int GetWindowTextW(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern int GetWindowTextLengthW(IntPtr hWnd);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern int GetClassNameW(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);

        [DllImport("user32.dll")]
        public static extern bool IsWindow(IntPtr hWnd);

        [DllImport("user32.dll")]
        public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);

        [DllImport("user32.dll")]
        public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

        [DllImport("user32.dll")]
        public static extern bool IsWindowVisible(IntPtr hWnd);

        [DllImport("user32.dll")]
        public static extern bool IsIconic(IntPtr hWnd);

        [DllImport("user32.dll")]
        public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

        [DllImport("user32.dll")]
        public static extern bool GetClientRect(IntPtr hWnd, out RECT lpRect);

        [DllImport("user32.dll")]
        public static extern bool ClientToScreen(IntPtr hWnd, ref POINT lpPoint);

        [DllImport("user32.dll")]
        public static extern IntPtr WindowFromPoint(POINT point);

        [DllImport("user32.dll")]
        public static extern IntPtr GetAncestor(IntPtr hwnd, uint gaFlags);

        [DllImport("user32.dll")]
        public static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll")]
        public static extern bool SetForegroundWindow(IntPtr hWnd);

        [DllImport("user32.dll")]
        public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool AttachConsole(uint dwProcessId);

        [DllImport("kernel32.dll")]
        public static extern IntPtr GetConsoleWindow();

        [DllImport("user32.dll")]
        public static extern bool GetCursorPos(out POINT lpPoint);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool SetCursorPos(int x, int y);

        [DllImport("user32.dll")]
        public static extern int GetSystemMetrics(int nIndex);

        [DllImport("user32.dll")]
        public static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

        [DllImport("user32.dll")]
        public static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint dwFlags);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern bool GetMonitorInfoW(IntPtr hMonitor, ref MONITORINFO lpmi);

        [DllImport("dwmapi.dll")]
        public static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out int pvAttribute, int cbAttribute);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool SetProcessDpiAwarenessContext(IntPtr value);

        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();

        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool ConvertSidToStringSidW(IntPtr sid, out IntPtr stringSid);

        [DllImport("kernel32.dll")]
        public static extern IntPtr LocalFree(IntPtr hMem);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern IntPtr OpenProcess(uint dwDesiredAccess, bool bInheritHandle, uint dwProcessId);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool CloseHandle(IntPtr hObject);

        [DllImport("advapi32.dll", SetLastError = true)]
        public static extern bool OpenProcessToken(IntPtr processHandle, uint desiredAccess, out IntPtr tokenHandle);

        [DllImport("advapi32.dll", SetLastError = true)]
        public static extern bool GetTokenInformation(IntPtr tokenHandle, int tokenInformationClass, IntPtr tokenInformation, int tokenInformationLength, out int returnLength);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool QueryFullProcessImageNameW(IntPtr hProcess, int dwFlags, StringBuilder lpExeName, ref int lpdwSize);
    }

    // ---------------------------------------------------------------------
    // Window model
    // ---------------------------------------------------------------------

    internal sealed class WindowInfo
    {
        public IntPtr Handle;
        public string Title;
        public string ClassName;
        public string Executable;
        public uint Pid;
        public Native.RECT Bounds;
        public Native.RECT Client;
        public bool Minimized;
        public Role Role;

        public string BoundsText
        {
            get
            {
                return string.Format(
                    CultureInfo.InvariantCulture,
                    "{0},{1} {2}x{3}",
                    Bounds.Left,
                    Bounds.Top,
                    Bounds.Width,
                    Bounds.Height);
            }
        }

        public int ClientLeft { get { return Client.Left; } }
        public int ClientTop { get { return Client.Top; } }
    }

    // ---------------------------------------------------------------------
    // Options
    // ---------------------------------------------------------------------

    internal sealed class UsageException : Exception
    {
        public UsageException(string message)
            : base(message)
        {
        }
    }

    internal sealed class Options
    {
        public Anchor Anchor = Anchor.BottomLeft;
        public PointOffset At = new PointOffset(27, 18);
        public PointOffset AtWindowed = new PointOffset(27, 18);
        public bool AtWindowedExplicit;
        public Native.POINT AbsolutePoint;
        public bool HasAbsolutePoint;
        public double Scale = 1.0;
        public double GapSeconds = 1.0;
        public int Clicks = 2;
        public double IntervalMinSeconds = 300;
        public double IntervalMaxSeconds = 600;
        public double? FixedIntervalSeconds;
        public double IdleSeconds = 5;
        public double? IdleTimeoutSeconds;
        public ActionMode Mode = ActionMode.Pair;
        public string Button = "left";
        public string KeyName = "shift";
        public string WindowFilter;
        public uint? PidFilter;
        public string SessionWindow;
        public string[] ClientExecutables = new string[] { "mstsc", "msrdc", "windowsapp", "rdclient" };
        public bool ShowSessions;
        public bool ShowList;
        public bool Once;
        public bool Probe;
        public bool Capture;
        public bool AtOnly;
        public bool Force;
        public bool Restore = true;
        public bool HideConsole;
        public bool Help;
        public double? DurationSeconds;
        public bool NoProbe;

        public double IdleTimeout
        {
            get { return IdleTimeoutSeconds ?? IntervalMaxSeconds; }
        }

        public struct PointOffset
        {
            public int X;
            public int Y;

            public PointOffset(int x, int y)
            {
                X = x;
                Y = y;
            }
        }

        /// Settings written at install time, applied before the command line so
        /// a plain `rdp-keepalive --probe` uses them. Precedence, lowest first:
        /// built-in defaults, this file, INTERVAL_MIN/INTERVAL_MAX, arguments.
        public string ConfigPath;

        private static string DefaultConfigPath()
        {
            try
            {
                string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                if (!string.IsNullOrEmpty(local))
                    return Path.Combine(Path.Combine(local, "rdp-keepalive"), "config");
            }
            catch (Exception)
            {
            }

            return null;
        }

        public static Options Parse(string[] args)
        {
            Options o = new Options();

            string requested = FindConfigArgument(args);
            string configPath = requested ?? DefaultConfigPath();

            if (requested != null && (configPath == null || !File.Exists(configPath)))
                throw new UsageException("config file not found: " + requested);

            if (configPath != null && File.Exists(configPath))
            {
                o.ConfigPath = configPath;
                try
                {
                    o.Apply(ReadConfigArguments(configPath));
                }
                catch (UsageException error)
                {
                    throw new UsageException("config " + configPath + ": " + error.Message);
                }
            }

            o.ApplyEnvironment();
            o.Apply(args);

            // A measured point is one point: unless the windowed offset was
            // given explicitly, it applies to a windowed session too.
            if (!o.AtWindowedExplicit)
                o.AtWindowed = o.At;

            if (o.IntervalMinSeconds <= 0 || o.IntervalMaxSeconds <= 0)
                throw new UsageException("intervals must be positive");
            if (o.IntervalMaxSeconds < o.IntervalMinSeconds)
                throw new UsageException("--interval-max must not be smaller than --interval-min");
            if (o.GapSeconds < 0)
                throw new UsageException("--gap must not be negative");

            return o;
        }

        private static string FindConfigArgument(string[] args)
        {
            for (int i = 0; i < args.Length; i++)
            {
                if (args[i] == "--config")
                {
                    if (i + 1 >= args.Length)
                        throw new UsageException("missing value for --config");
                    return args[i + 1];
                }

                if (args[i].StartsWith("--config=", StringComparison.Ordinal))
                    return args[i].Substring("--config=".Length);
            }

            return null;
        }

        private static string[] ReadConfigArguments(string path)
        {
            List<string> result = new List<string>();
            string[] lines = File.ReadAllLines(path);

            for (int i = 0; i < lines.Length; i++)
            {
                string line = lines[i].Trim();
                if (line.Length == 0 || line[0] == '#' || line[0] == ';')
                    continue;

                int split = line.IndexOf('=');
                if (split <= 1)
                    throw new UsageException("line " + (i + 1) + ": expected key=value");

                string key = line.Substring(0, split).Trim();
                string value = line.Substring(split + 1).Trim();
                result.Add("--" + key);
                result.Add(value);
            }

            return result.ToArray();
        }

        private void ApplyEnvironment()
        {
            string intervalMin = Environment.GetEnvironmentVariable("INTERVAL_MIN");
            string intervalMax = Environment.GetEnvironmentVariable("INTERVAL_MAX");

            if (!string.IsNullOrEmpty(intervalMin))
                IntervalMinSeconds = ParseDuration(intervalMin, "--interval-min");
            if (!string.IsNullOrEmpty(intervalMax))
                IntervalMaxSeconds = ParseDuration(intervalMax, "--interval-max");
        }

        private void Apply(string[] args)
        {
            Options o = this;

            for (int i = 0; i < args.Length; i++)
            {
                string raw = args[i];
                string arg = raw;
                string inline = null;

                int eq = raw.IndexOf('=');
                if (raw.StartsWith("--", StringComparison.Ordinal) && eq > 2)
                {
                    arg = raw.Substring(0, eq);
                    inline = raw.Substring(eq + 1);
                }

                int cursor = i;
                Func<string> Value = delegate()
                {
                    if (inline != null)
                        return inline;
                    if (cursor + 1 >= args.Length)
                        throw new UsageException("missing value for " + arg);
                    return args[++cursor];
                };

                switch (arg)
                {
                    case "--at":
                        o.At = ParseOffset(Value(), arg);
                        break;
                    case "--at-windowed":
                        o.AtWindowed = ParseOffset(Value(), arg);
                        o.AtWindowedExplicit = true;
                        break;
                    case "--point":
                        o.AbsolutePoint = ParsePoint(Value(), arg);
                        o.HasAbsolutePoint = true;
                        break;
                    case "--anchor":
                        o.Anchor = ParseAnchor(Value());
                        break;
                    case "--scale":
                        o.Scale = ParseNumber(Value(), arg);
                        break;
                    case "--gap":
                        o.GapSeconds = ParseDuration(Value(), arg);
                        break;
                    case "--clicks":
                        o.Clicks = int.Parse(Value(), CultureInfo.InvariantCulture);
                        if (o.Clicks < 1)
                            throw new UsageException("--clicks must be at least 1");
                        break;
                    case "--interval":
                        o.FixedIntervalSeconds = ParseDuration(Value(), arg);
                        break;
                    case "--interval-min":
                        o.IntervalMinSeconds = ParseDuration(Value(), arg);
                        break;
                    case "--interval-max":
                        o.IntervalMaxSeconds = ParseDuration(Value(), arg);
                        break;
                    case "--idle":
                        o.IdleSeconds = ParseDuration(Value(), arg);
                        break;
                    case "--idle-timeout":
                        o.IdleTimeoutSeconds = ParseDuration(Value(), arg);
                        break;
                    case "--mode":
                        o.Mode = ParseMode(Value());
                        break;
                    case "--button":
                        o.Button = ParseButton(Value());
                        break;
                    case "--key":
                        o.KeyName = Value();
                        break;
                    case "--window":
                        o.WindowFilter = Value();
                        break;
                    case "--pid":
                        o.PidFilter = uint.Parse(Value(), CultureInfo.InvariantCulture);
                        break;
                    case "--session-window":
                        o.SessionWindow = Value();
                        break;
                    case "--client-executable":
                        o.ClientExecutables = Value().Split(new char[] { ',' }, StringSplitOptions.RemoveEmptyEntries);
                        break;
                    case "--sessions":
                        o.ShowSessions = true;
                        break;
                    case "--list":
                        o.ShowList = true;
                        break;
                    case "--once":
                        o.Once = true;
                        break;
                    case "--probe":
                        o.Probe = true;
                        break;
                    case "--capture":
                        o.Capture = true;
                        break;
                    case "--at-only":
                        o.AtOnly = true;
                        break;
                    case "--config":
                        // Already read before arguments; accept and ignore so it
                        // can appear in the same command line.
                        Value();
                        break;
                    case "--duration":
                        o.DurationSeconds = ParseDuration(Value(), arg);
                        break;
                    case "--force":
                        o.Force = true;
                        break;
                    case "--restore":
                        o.Restore = ParseBool(Value(), arg);
                        break;
                    case "--no-probe":
                        o.NoProbe = true;
                        break;
                    case "--hide-console":
                        o.HideConsole = true;
                        break;
                    case "--titlebar":
                        // macOS-only: Windows reads the exact client rectangle.
                        Value();
                        Console.Error.WriteLine("note: --titlebar is not needed on Windows (client area is exact); ignored");
                        break;
                    case "--request-permission":
                        // macOS-only: Windows has no input-permission prompt.
                        Console.Error.WriteLine("note: Windows has no accessibility prompt; see --sessions for the integrity check");
                        break;
                    case "--help":
                    case "-h":
                        o.Help = true;
                        break;
                    default:
                        throw new UsageException("unknown option " + raw);
                }

                i = cursor;
            }
        }

        private static Anchor ParseAnchor(string value)
        {
            switch (value.ToLowerInvariant())
            {
                case "bottom-left":
                case "bottom":
                    return Anchor.BottomLeft;
                case "top-left":
                case "top":
                    return Anchor.TopLeft;
                default:
                    throw new UsageException("--anchor expects bottom-left or top-left");
            }
        }

        private static ActionMode ParseMode(string value)
        {
            switch (value.ToLowerInvariant())
            {
                case "pair":
                    return ActionMode.Pair;
                case "click":
                    return ActionMode.Click;
                case "move":
                    return ActionMode.Move;
                case "key":
                    return ActionMode.Key;
                default:
                    throw new UsageException("--mode expects pair, click, move or key");
            }
        }

        private static string ParseButton(string value)
        {
            switch (value.ToLowerInvariant())
            {
                case "left":
                case "right":
                case "middle":
                    return value.ToLowerInvariant();
                default:
                    throw new UsageException("--button expects left, right or middle");
            }
        }

        private static Options.PointOffset ParseOffset(string value, string flag)
        {
            string[] parts = value.Split(',');
            if (parts.Length != 2)
                throw new UsageException(flag + " expects x,y");
            return new Options.PointOffset(
                int.Parse(parts[0].Trim(), CultureInfo.InvariantCulture),
                int.Parse(parts[1].Trim(), CultureInfo.InvariantCulture));
        }

        private static Native.POINT ParsePoint(string value, string flag)
        {
            Options.PointOffset offset = ParseOffset(value, flag);
            return new Native.POINT(offset.X, offset.Y);
        }

        private static bool ParseBool(string value, string flag)
        {
            switch (value.Trim().ToLowerInvariant())
            {
                case "1":
                case "yes":
                case "true":
                case "on":
                    return true;
                case "0":
                case "no":
                case "false":
                case "off":
                    return false;
                default:
                    throw new UsageException(flag + " expects yes or no");
            }
        }

        private static double ParseNumber(string value, string flag)
        {
            double parsed;
            if (!double.TryParse(value, NumberStyles.Float, CultureInfo.InvariantCulture, out parsed))
                throw new UsageException(flag + " expects a number");
            return parsed;
        }

        // "45", "45s", "5m", "1h", "1.5m"
        private static double ParseDuration(string value, string flag)
        {
            if (string.IsNullOrEmpty(value))
                throw new UsageException(flag + " expects a duration");

            string text = value.Trim().ToLowerInvariant();
            double factor = 1;

            char last = text[text.Length - 1];
            if (last == 's' || last == 'm' || last == 'h')
            {
                text = text.Substring(0, text.Length - 1);
                factor = last == 's' ? 1 : last == 'm' ? 60 : 3600;
            }

            double parsed;
            if (!double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out parsed) || parsed < 0)
                throw new UsageException(flag + " expects a duration such as 45, 45s, 5m or 1h");

            return parsed * factor;
        }
    }

    // ---------------------------------------------------------------------
    // Program
    // ---------------------------------------------------------------------

    internal static class Program
    {
        private const string ConnectionManagerTitles =
            "Windows App|Microsoft Remote Desktop|Remote Desktop Connection|Connection Center|Remote Desktop";

        private static int Main(string[] args)
        {
            AppDomain.CurrentDomain.UnhandledException += delegate(object sender, UnhandledExceptionEventArgs e)
            {
                LogCrash(e.ExceptionObject);
            };

            try
            {
                return Run(args);
            }
            catch (Exception error)
            {
                LogCrash(error);
                try
                {
                    Console.Error.WriteLine("rdp-keepalive: " + error.GetType().Name + ": " + error.Message);
                    Console.Error.WriteLine("  details written to " + LogPath());
                }
                catch (Exception)
                {
                }

                return 1;
            }
        }

        // A scheduled task can start this program with no console at all, where
        // writing a status line would throw. Keep the console when there is one,
        // borrow the parent's when started without, and otherwise write nothing.
        private static void ProtectConsole()
        {
            const uint AttachParentProcess = 0xFFFFFFFF;

            try
            {
                if (Native.GetConsoleWindow() == IntPtr.Zero)
                {
                    if (!Native.AttachConsole(AttachParentProcess))
                    {
                        Console.SetOut(TextWriter.Null);
                        Console.SetError(TextWriter.Null);
                        return;
                    }

                    StreamWriter output = new StreamWriter(Console.OpenStandardOutput());
                    output.AutoFlush = true;
                    Console.SetOut(output);

                    StreamWriter error = new StreamWriter(Console.OpenStandardError());
                    error.AutoFlush = true;
                    Console.SetError(error);
                }
            }
            catch (Exception)
            {
                Console.SetOut(TextWriter.Null);
                Console.SetError(TextWriter.Null);
            }
        }

        private static string LogPath()
        {
            try
            {
                string location = System.Reflection.Assembly.GetExecutingAssembly().Location;
                string directory = Path.GetDirectoryName(location);
                if (!string.IsNullOrEmpty(directory))
                    return Path.Combine(directory, "rdp-keepalive.log");
            }
            catch (Exception)
            {
            }

            return Path.Combine(Path.GetTempPath(), "rdp-keepalive.log");
        }

        private static void LogCrash(object error)
        {
            RecordError(error.ToString());
        }

        // Routine progress goes to the console only, and only when there is one.
        private static void Record(string message)
        {
            try
            {
                Console.Error.WriteLine(message);
            }
            catch (Exception)
            {
            }
        }

        // Failures are the only thing written to disk: a service has no console
        // to read, and nothing else is worth keeping.
        private static void RecordError(string message)
        {
            try
            {
                Console.Error.WriteLine(message);
            }
            catch (Exception)
            {
            }

            try
            {
                string path = LogPath();
                try
                {
                    FileInfo info = new FileInfo(path);
                    if (info.Exists && info.Length > 1024 * 1024)
                        File.Delete(path);
                }
                catch (Exception)
                {
                }

                File.AppendAllText(
                    path,
                    DateTime.Now.ToString("yyyy-MM-ddTHH:mm:ss", CultureInfo.InvariantCulture) +
                    " " +
                    message +
                    Environment.NewLine);
            }
            catch (Exception)
            {
            }
        }

        private static int Run(string[] args)
        {
            ProtectConsole();

            Options options;
            try
            {
                options = Options.Parse(args);
            }
            catch (UsageException error)
            {
                Console.Error.WriteLine("rdp-keepalive: " + error.Message);
                Console.Error.WriteLine();
                PrintUsage(Console.Error);
                return 1;
            }
            catch (FormatException error)
            {
                Console.Error.WriteLine("rdp-keepalive: " + error.Message);
                return 1;
            }

            if (options.Help)
            {
                PrintUsage(Console.Out);
                return 0;
            }

            if (options.HideConsole)
            {
                // Cosmetic only: a failed hide must never take the service down.
                try
                {
                    IntPtr console = Native.GetConsoleWindow();
                    if (console != IntPtr.Zero)
                        Native.ShowWindow(console, Native.SW_HIDE);
                }
                catch (Exception)
                {
                }
            }

            EnableDpiAwareness();

            if (options.ShowList)
                return RunList();
            if (options.ShowSessions)
                return RunSessions(options);
            if (options.Capture)
                return RunCapture(options);
            if (options.Probe)
                return RunProbe(options);

            return RunLoop(options);
        }

        // --list -----------------------------------------------------------

        private static int RunList()
        {
            List<WindowInfo> windows = EnumerateWindows(null);
            Console.WriteLine("PID    EXE                  BOUNDS                TITLE");

            foreach (WindowInfo window in windows)
            {
                Console.WriteLine(string.Format(
                    CultureInfo.InvariantCulture,
                    "{0,-6} {1,-20} {2,-21} {3}",
                    window.Pid,
                    Truncate(window.Executable, 20),
                    window.BoundsText,
                    window.Title));
            }

            return 0;
        }

        // --sessions -------------------------------------------------------

        private static int RunSessions(Options options)
        {
            List<WindowInfo> all = EnumerateWindows(options);
            bool clientRunning = false;

            foreach (WindowInfo window in all)
            {
                if (IsClientExecutable(window.Executable, options.ClientExecutables))
                    clientRunning = true;
            }

            string permission;
            string reason;
            bool allowed = InputAllowed(all, options, false, out reason);
            permission = allowed
                ? "allowed (" + IntegrityText((uint)System.Diagnostics.Process.GetCurrentProcess().Id) + ")"
                : "blocked (" + reason + ")";

            Console.WriteLine(string.Format("permission     {0}", permission));
            Console.WriteLine(string.Format("client         {0}", clientRunning ? "running" : "not running"));
            Console.WriteLine("settings       " + SettingsSummary(options));
            Console.WriteLine();

            List<WindowInfo> interesting = new List<WindowInfo>();
            foreach (WindowInfo window in all)
            {
                if (IsClientExecutable(window.Executable, options.ClientExecutables))
                    interesting.Add(window);
            }

            if (interesting.Count == 0)
            {
                Console.WriteLine("no client windows");
                return 3;
            }

            Console.WriteLine("PID    ROLE                  BOUNDS                TITLE");
            int sessions = 0;
            int managers = 0;
            int ignored = 0;

            foreach (WindowInfo window in interesting)
            {
                sessions += window.Role == Role.Session ? 1 : 0;
                managers += window.Role == Role.ConnectionManager ? 1 : 0;
                ignored += window.Role == Role.Ignored ? 1 : 0;

                string roleText = RoleText(window.Role);
                if (window.Minimized && window.Role == Role.Session)
                    roleText += " (minimised)";

                Console.WriteLine(string.Format(
                    CultureInfo.InvariantCulture,
                    "{0,-6} {1,-21} {2,-21} {3}",
                    window.Pid,
                    roleText,
                    window.BoundsText,
                    window.Title));
            }

            Console.WriteLine();
            Console.WriteLine(string.Format(
                CultureInfo.InvariantCulture,
                "sessions {0}, connection managers {1}, ignored {2}",
                sessions,
                managers,
                ignored));

            return sessions > 0 ? 0 : 3;
        }

        // --capture --------------------------------------------------------

        private static int RunCapture(Options options)
        {
            WindowInfo window = PickWindow(options);
            if (window == null)
                return NoSession(options);

            Native.POINT cursor;
            Native.GetCursorPos(out cursor);

            Native.RECT area = window.Client;
            bool fullScreen = IsFullScreen(window);

            int fromLeft = cursor.X - area.Left;
            int fromTop = cursor.Y - area.Top;
            int fromBottom = area.Bottom - cursor.Y;
            int chosen = options.Anchor == Anchor.BottomLeft ? fromBottom : fromTop;

            // Machine-readable form for install.ps1: just the offset for the
            // anchor in effect, and nothing else.
            if (options.AtOnly)
            {
                Console.WriteLine(string.Format(CultureInfo.InvariantCulture, "{0},{1}", fromLeft, chosen));
                return 0;
            }

            Console.WriteLine(string.Format(CultureInfo.InvariantCulture, "pointer {0},{1}", cursor.X, cursor.Y));
            Console.WriteLine(string.Format(
                CultureInfo.InvariantCulture,
                "session {0},{1} {2}x{3} ({4})",
                area.Left,
                area.Top,
                area.Width,
                area.Height,
                fullScreen ? "full screen" : "windowed"));

            Console.WriteLine(string.Format(CultureInfo.InvariantCulture, "anchor {0}", options.Anchor == Anchor.BottomLeft ? "bottom-left" : "top-left"));
            Console.WriteLine(string.Format(CultureInfo.InvariantCulture, "from top-left    {0},{1}", fromLeft, fromTop));
            Console.WriteLine(string.Format(CultureInfo.InvariantCulture, "from bottom-left {0},{1}", fromLeft, fromBottom));
            Console.WriteLine();
            Console.WriteLine("use one of:");
            Console.WriteLine(string.Format(
                CultureInfo.InvariantCulture,
                "  --anchor top-left --at {0},{1}",
                fromLeft,
                fromTop));
            Console.WriteLine(string.Format(
                CultureInfo.InvariantCulture,
                "  --anchor bottom-left --at {0},{1}",
                fromLeft,
                fromBottom));

            return 0;
        }

        // --probe ----------------------------------------------------------

        private static int RunProbe(Options options)
        {
            WindowInfo window = PickWindow(options);
            if (window == null)
                return NoSession(options);

            Native.POINT target = TargetPoint(options, window, true);
            Console.WriteLine(string.Format(
                CultureInfo.InvariantCulture,
                "session {0},{1} {2}x{3} -> point {4},{5}",
                window.Client.Left,
                window.Client.Top,
                window.Client.Width,
                window.Client.Height,
                target.X,
                target.Y));

            string detail;
            if (!MovePointer(target, out detail))
            {
                Console.Error.WriteLine("rdp-keepalive: the pointer did not move; input is blocked");
                Console.Error.WriteLine("  " + detail);
                return 2;
            }

            return 0;
        }

        // Move the pointer the same way the click path does, then verify. Some
        // configurations refuse SetCursorPos while leaving injected input
        // alone, so the injected move is tried first and both are reported.
        private static bool MovePointer(Native.POINT target, out string detail)
        {
            bool injected = MoveAbsolute(target);
            int injectedError = Marshal.GetLastWin32Error();

            Native.POINT actual;
            Native.GetCursorPos(out actual);
            if (Reached(actual, target))
            {
                detail = string.Format(
                    CultureInfo.InvariantCulture,
                    "moved by SendInput to {0},{1}",
                    actual.X,
                    actual.Y);
                return true;
            }

            bool placed = Native.SetCursorPos(target.X, target.Y);
            int placedError = Marshal.GetLastWin32Error();
            Thread.Sleep(30);
            Native.GetCursorPos(out actual);

            detail = string.Format(
                CultureInfo.InvariantCulture,
                "SendInput={0} (error {1}), SetCursorPos={2} (error {3}), cursor at {4},{5}",
                injected,
                injectedError,
                placed,
                placedError,
                actual.X,
                actual.Y);

            return Reached(actual, target);
        }

        private static bool Reached(Native.POINT actual, Native.POINT target)
        {
            return Math.Abs(actual.X - target.X) <= 1 && Math.Abs(actual.Y - target.Y) <= 1;
        }

        // main loop --------------------------------------------------------

        private static int RunLoop(Options options)
        {
            DateTime started = DateTime.UtcNow;
            Random random = new Random();
            bool first = true;

            Record("started: " + (options.Once ? "once" : "service") + ", " + SettingsSummary(options));

            while (true)
            {
                if (options.DurationSeconds.HasValue &&
                    (DateTime.UtcNow - started).TotalSeconds >= options.DurationSeconds.Value)
                    return 0;

                double wait = NextWait(options, random, first && options.Once);
                first = false;

                if (options.DurationSeconds.HasValue)
                {
                    double remaining = options.DurationSeconds.Value - (DateTime.UtcNow - started).TotalSeconds;
                    wait = Math.Max(0, Math.Min(wait, remaining));
                }

                // The cycle budget starts here: the interval wait and the
                // mouse-quiet wait share it, so one cycle never takes longer
                // than --interval-max.
                DateTime cycleStart = DateTime.UtcNow;

                if (!options.Once && wait > 0)
                {
                    Record(string.Format(
                        CultureInfo.InvariantCulture,
                        "waiting {0:0}s",
                        Math.Round(wait)));
                    if (!SleepInterruptible(wait))
                        return 0;
                }

                int result = RunCycle(options, cycleStart);
                if (options.Once)
                    return result;

                if (result == 2)
                    return 2;

                if (options.DurationSeconds.HasValue &&
                    (DateTime.UtcNow - started).TotalSeconds >= options.DurationSeconds.Value)
                    return 0;
            }
        }

        private static double NextWait(Options options, Random random, bool immediate)
        {
            if (immediate)
                return 0;
            if (options.FixedIntervalSeconds.HasValue)
                return options.FixedIntervalSeconds.Value;

            double min = options.IntervalMinSeconds;
            double max = options.IntervalMaxSeconds;
            return min + random.NextDouble() * (max - min);
        }

        private static bool SleepInterruptible(double seconds)
        {
            DateTime deadline = DateTime.UtcNow.AddSeconds(seconds);
            while (true)
            {
                double remaining = (deadline - DateTime.UtcNow).TotalSeconds;
                if (remaining <= 0)
                    return true;
                Thread.Sleep((int)Math.Min(250, remaining * 1000));
            }
        }

        private static int RunCycle(Options options, DateTime cycleStart)
        {
            WindowInfo window = PickWindow(options);
            if (window == null)
            {
                // Silent skip in the service, but recorded so "no clicks" can be
                // explained afterwards.
                if (options.Once)
                    return NoSession(options);
                Record("skipped: no connected session window");
                return 0;
            }

            string reason;
            if (!options.Force && !InputAllowed(new List<WindowInfo> { window }, options, false, out reason))
            {
                RecordError("blocked: cannot inject input: " + reason);
                Record("  start the client at the same integrity level, or pass --force");
                return 2;
            }

            if (!WaitForMouseQuiet(options, cycleStart))
                return 4;

            // Re-resolve the window: it may have moved, been resized or closed
            // during the quiet wait.
            WindowInfo current = PickWindow(options);
            if (current == null)
            {
                if (options.Once)
                    return NoSession(options);
                Record("skipped: the session window disappeared during the quiet wait");
                return 0;
            }
            if (current.Handle != window.Handle)
            {
                // A different session became the top one; re-check its process.
                if (!options.Force && !InputAllowed(new List<WindowInfo> { current }, options, false, out reason))
                {
                    RecordError("blocked: cannot inject input: " + reason);
                    return 2;
                }
            }

            Native.POINT target = TargetPoint(options, current, false);

            Native.POINT hitPoint = target;
            IntPtr hit = Native.GetAncestor(Native.WindowFromPoint(hitPoint), Native.GA_ROOT);
            if (hit != current.Handle)
            {
                if (options.Once)
                {
                    Console.Error.WriteLine("rdp-keepalive: target is covered by another window");
                    return 4;
                }

                Record(string.Format(
                    CultureInfo.InvariantCulture,
                    "skipped: target {0},{1} is covered by another window",
                    target.X,
                    target.Y));
                return 0;
            }

            // The click activates the client, so remember what had focus and
            // where the pointer was before taking both.
            IntPtr previousForeground = Native.GetForegroundWindow();
            Native.POINT previousCursor;
            Native.GetCursorPos(out previousCursor);

            if (!PerformAction(options, current, target))
            {
                // SendInput reports zero inserted events when the target runs at
                // a higher integrity level; say so instead of silently doing
                // nothing.
                RecordError("blocked: input injection was refused; no click was sent");
                return 2;
            }

            Record(string.Format(
                CultureInfo.InvariantCulture,
                "sent a click {0} at {1},{2}",
                options.Mode == ActionMode.Pair ? "pair" : options.Mode.ToString().ToLowerInvariant(),
                target.X,
                target.Y));

            // Move mode exists to move the pointer, so it is left where it went.
            if (options.Restore && options.Mode != ActionMode.Move)
            {
                Thread.Sleep(150);
                RestoreDesktop(previousForeground, previousCursor);
            }

            return 0;
        }

        /// Puts the pointer back and hands focus back to the window that had it.
        private static void RestoreDesktop(IntPtr window, Native.POINT cursor)
        {
            try
            {
                Native.SetCursorPos(cursor.X, cursor.Y);
            }
            catch (Exception)
            {
            }

            if (window == IntPtr.Zero || !Native.IsWindow(window))
                return;

            if (Native.GetForegroundWindow() == window)
                return;

            if (Native.SetForegroundWindow(window))
                return;

            // Windows only lets the foreground thread change the foreground
            // window, so join that input queue for the call.
            uint ignored;
            uint targetThread = Native.GetWindowThreadProcessId(window, out ignored);
            uint foregroundThread = Native.GetWindowThreadProcessId(Native.GetForegroundWindow(), out ignored);

            if (targetThread == 0 || foregroundThread == 0 || targetThread == foregroundThread)
                return;

            if (!Native.AttachThreadInput(foregroundThread, targetThread, true))
            {
                Record("could not restore focus to the previous window");
                return;
            }

            try
            {
                if (!Native.SetForegroundWindow(window))
                    Record("could not restore focus to the previous window");
            }
            finally
            {
                Native.AttachThreadInput(foregroundThread, targetThread, false);
            }
        }

        private static bool WaitForMouseQuiet(Options options, DateTime cycleStart)
        {
            if (options.IdleSeconds <= 0)
                return true;

            // The quiet wait shares the cycle budget with the interval wait: it
            // may only use what is left of --interval-max, and an explicit
            // --idle-timeout can shorten that but never extend past it.
            double elapsed = (DateTime.UtcNow - cycleStart).TotalSeconds;
            double remaining = Math.Max(0, options.IntervalMaxSeconds - elapsed);
            double budget = Math.Min(options.IdleTimeout, remaining);

            // Clicking steals focus for a moment, so a cycle that finds the user
            // still typing or moving waits one more interval before giving up.
            double grace = options.IntervalMaxSeconds;

            if (budget <= 0)
            {
                Record("interval budget spent, clicking without the quiet wait");
                return true;
            }

            DateTime started = DateTime.UtcNow;
            bool announced = false;
            bool graceAnnounced = false;

            while (true)
            {
                double quiet = SecondsSinceLastInput();
                if (quiet >= options.IdleSeconds)
                    return true;

                if (!announced)
                {
                    Record(string.Format(
                        CultureInfo.InvariantCulture,
                        "deferring: waiting for {0:0}s without keyboard or mouse input (last input {1:0.0}s ago, {2:0}s of budget left)",
                        options.IdleSeconds,
                        quiet,
                        budget));
                    announced = true;
                }

                double waited = (DateTime.UtcNow - started).TotalSeconds;
                if (waited >= budget)
                {
                    if (waited >= budget + grace)
                    {
                        Record("still busy after the grace interval, clicking anyway");
                        return true;
                    }

                    if (!graceAnnounced)
                    {
                        Record(string.Format(
                            CultureInfo.InvariantCulture,
                            "budget spent but input is still active, waiting up to {0:0}s more",
                            grace));
                        graceAnnounced = true;
                    }
                }

                Thread.Sleep(50);
            }
        }

        private static double SecondsSinceLastInput()
        {
            Native.LASTINPUTINFO info = new Native.LASTINPUTINFO();
            info.cbSize = (uint)Marshal.SizeOf(typeof(Native.LASTINPUTINFO));
            if (!Native.GetLastInputInfo(ref info))
                return double.MaxValue;

            uint now = unchecked((uint)Environment.TickCount);
            uint elapsed = now - info.dwTime;
            return elapsed / 1000.0;
        }

        private static bool PerformAction(Options options, WindowInfo window, Native.POINT target)
        {
            switch (options.Mode)
            {
                case ActionMode.Move:
                    Native.SetCursorPos(target.X, target.Y);
                    return MoveAbsolute(target);

                case ActionMode.Key:
                    Activate(window);
                    return SendKey(options.KeyName);

                case ActionMode.Click:
                    return Click(target, options.Button, options.Clicks, options.GapSeconds);

                default:
                    bool opened = Click(target, options.Button, 1, 0);
                    Thread.Sleep((int)Math.Round(options.GapSeconds * 1000));
                    bool closed = Click(target, options.Button, 1, 0);
                    return opened && closed;
            }
        }

        private static bool Click(Native.POINT target, string button, int count, double gap)
        {
            uint down;
            uint up;

            switch (button)
            {
                case "right":
                    down = Native.MOUSEEVENTF_RIGHTDOWN;
                    up = Native.MOUSEEVENTF_RIGHTUP;
                    break;
                case "middle":
                    down = Native.MOUSEEVENTF_MIDDLEDOWN;
                    up = Native.MOUSEEVENTF_MIDDLEUP;
                    break;
                default:
                    down = Native.MOUSEEVENTF_LEFTDOWN;
                    up = Native.MOUSEEVENTF_LEFTUP;
                    break;
            }

            bool sent = true;

            for (int i = 0; i < count; i++)
            {
                Native.SetCursorPos(target.X, target.Y);
                Native.INPUT[] move = new Native.INPUT[1];
                move[0].type = Native.INPUT_MOUSE;
                move[0].u.mi = new Native.MOUSEINPUT
                {
                    dx = NormalizedX(target.X),
                    dy = NormalizedY(target.Y),
                    mouseData = 0,
                    dwFlags = Native.MOUSEEVENTF_MOVE | Native.MOUSEEVENTF_ABSOLUTE | Native.MOUSEEVENTF_VIRTUALDESK,
                    time = 0,
                    dwExtraInfo = IntPtr.Zero,
                };
                Native.SendInput(1, move, Marshal.SizeOf(typeof(Native.INPUT)));

                Native.INPUT[] press = new Native.INPUT[2];
                press[0].type = Native.INPUT_MOUSE;
                press[0].u.mi = new Native.MOUSEINPUT
                {
                    dx = 0,
                    dy = 0,
                    dwFlags = down,
                };
                press[1].type = Native.INPUT_MOUSE;
                press[1].u.mi = new Native.MOUSEINPUT
                {
                    dx = 0,
                    dy = 0,
                    dwFlags = up,
                };
                if (Native.SendInput(2, press, Marshal.SizeOf(typeof(Native.INPUT))) == 0)
                    sent = false;

                if (i + 1 < count && gap > 0)
                    Thread.Sleep((int)Math.Round(gap * 1000));
            }

            return sent;
        }

        private static bool MoveAbsolute(Native.POINT target)
        {
            Native.INPUT[] move = new Native.INPUT[1];
            move[0].type = Native.INPUT_MOUSE;
            move[0].u.mi = new Native.MOUSEINPUT
            {
                dx = NormalizedX(target.X),
                dy = NormalizedY(target.Y),
                dwFlags = Native.MOUSEEVENTF_MOVE | Native.MOUSEEVENTF_ABSOLUTE | Native.MOUSEEVENTF_VIRTUALDESK,
            };
            return Native.SendInput(1, move, Marshal.SizeOf(typeof(Native.INPUT))) != 0;
        }

        private static int NormalizedX(int x)
        {
            int left = Native.GetSystemMetrics(Native.SM_XVIRTUALSCREEN);
            int width = Native.GetSystemMetrics(Native.SM_CXVIRTUALSCREEN);
            if (width <= 1)
                return 0;
            return (int)Math.Round((x - left) * 65535.0 / (width - 1));
        }

        private static int NormalizedY(int y)
        {
            int top = Native.GetSystemMetrics(Native.SM_YVIRTUALSCREEN);
            int height = Native.GetSystemMetrics(Native.SM_CYVIRTUALSCREEN);
            if (height <= 1)
                return 0;
            return (int)Math.Round((y - top) * 65535.0 / (height - 1));
        }

        private static bool SendKey(string name)
        {
            ushort vk = VirtualKey(name);
            if (vk == 0)
            {
                Console.Error.WriteLine("rdp-keepalive: unknown key " + name);
                return false;
            }

            Native.INPUT[] inputs = new Native.INPUT[2];
            inputs[0].type = Native.INPUT_KEYBOARD;
            inputs[0].u.ki = new Native.KEYBDINPUT { wVk = vk, dwFlags = 0 };
            inputs[1].type = Native.INPUT_KEYBOARD;
            inputs[1].u.ki = new Native.KEYBDINPUT { wVk = vk, dwFlags = Native.KEYEVENTF_KEYUP };
            return Native.SendInput(2, inputs, Marshal.SizeOf(typeof(Native.INPUT))) != 0;
        }

        private static ushort VirtualKey(string name)
        {
            string key = name.Trim().ToLowerInvariant();
            switch (key)
            {
                case "shift":
                    return 0x10;
                case "ctrl":
                case "control":
                    return 0x11;
                case "alt":
                    return 0x12;
                case "win":
                    return 0x5B;
                case "space":
                    return 0x20;
                case "escape":
                case "esc":
                    return 0x1B;
                case "tab":
                    return 0x09;
                case "capslock":
                    return 0x14;
                case "scrolllock":
                    return 0x91;
                case "numlock":
                    return 0x90;
            }

            if (key.Length >= 2 && key[0] == 'f')
            {
                int number;
                if (int.TryParse(key.Substring(1), NumberStyles.Integer, CultureInfo.InvariantCulture, out number) &&
                    number >= 1 && number <= 24)
                    return (ushort)(0x70 + number - 1);
            }

            if (key.Length == 1)
            {
                char c = char.ToUpperInvariant(key[0]);
                if (c >= 'A' && c <= 'Z')
                    return (ushort)c;
                if (c >= '0' && c <= '9')
                    return (ushort)c;
            }

            return 0;
        }

        private static void Activate(WindowInfo window)
        {
            if (window.Minimized)
                Native.ShowWindow(window.Handle, Native.SW_RESTORE);
            Native.SetForegroundWindow(window.Handle);
        }

        // window selection -------------------------------------------------

        private static WindowInfo PickWindow(Options options)
        {
            List<WindowInfo> windows = EnumerateWindows(options);
            WindowInfo best = null;

            IntPtr foreground = Native.GetForegroundWindow();

            foreach (WindowInfo window in windows)
            {
                if (!IsClientExecutable(window.Executable, options.ClientExecutables))
                    continue;
                if (window.Role != Role.Session)
                    continue;
                if (window.Minimized)
                    continue;
                if (options.WindowFilter != null &&
                    window.Title.IndexOf(options.WindowFilter, StringComparison.OrdinalIgnoreCase) < 0)
                    continue;
                if (options.PidFilter.HasValue && window.Pid != options.PidFilter.Value)
                    continue;

                if (window.Handle == foreground)
                    return window;
                if (best == null)
                    best = window;
            }

            return best;
        }

        private static int NoSession(Options options)
        {
            Console.Error.WriteLine("rdp-keepalive: no connected session window");

            if (!options.NoProbe)
            {
                List<WindowInfo> windows = EnumerateWindows(options);
                bool anyClient = false;
                WindowInfo minimised = null;

                foreach (WindowInfo window in windows)
                {
                    if (!IsClientExecutable(window.Executable, options.ClientExecutables))
                        continue;

                    anyClient = true;
                    if (window.Role == Role.Session && window.Minimized && minimised == null)
                        minimised = window;
                }

                if (!anyClient)
                    Console.Error.WriteLine("  the RDP client is not running");
                else if (minimised != null)
                    Console.Error.WriteLine("  the session window \"" + minimised.Title + "\" is minimised; restore it first");
                else
                    Console.Error.WriteLine("  run --sessions to see how the client's windows are classified");
            }

            return 3;
        }

        private static Native.POINT TargetPoint(Options options, WindowInfo window, bool probe)
        {
            if (options.HasAbsolutePoint)
                return options.AbsolutePoint;

            Native.RECT area = window.Client;
            bool fullScreen = IsFullScreen(window);
            Options.PointOffset offset = fullScreen ? options.At : options.AtWindowed;

            double scale = options.Scale;
            int dx = (int)Math.Round(offset.X * scale);
            int dy = (int)Math.Round(offset.Y * scale);

            int x = area.Left + dx;
            int y = options.Anchor == Anchor.BottomLeft ? area.Bottom - dy : area.Top + dy;

            return new Native.POINT(x, y);
        }

        private static bool IsFullScreen(WindowInfo window)
        {
            IntPtr monitor = Native.MonitorFromWindow(window.Handle, Native.MONITOR_DEFAULTTONEAREST);
            if (monitor == IntPtr.Zero)
                return false;

            Native.MONITORINFO info = new Native.MONITORINFO();
            info.cbSize = Marshal.SizeOf(typeof(Native.MONITORINFO));
            if (!Native.GetMonitorInfoW(monitor, ref info))
                return false;

            Native.RECT monitorRect = info.rcMonitor;
            Native.RECT client = window.Client;

            return Math.Abs(client.Left - monitorRect.Left) <= 1 &&
                   Math.Abs(client.Top - monitorRect.Top) <= 1 &&
                   Math.Abs(client.Right - monitorRect.Right) <= 1 &&
                   Math.Abs(client.Bottom - monitorRect.Bottom) <= 1;
        }

        // permission model -------------------------------------------------

        private static bool InputAllowed(List<WindowInfo> windows, Options options, bool force, out string reason)
        {
            reason = null;
            if (force)
                return true;

            int self = CurrentIntegrity();
            foreach (WindowInfo window in windows)
            {
                if (!IsClientExecutable(window.Executable, options.ClientExecutables))
                    continue;

                int target = IntegrityOf(window.Pid);
                if (target > self)
                {
                    reason = string.Format(
                        CultureInfo.InvariantCulture,
                        "this process is {0}, the client is {1}",
                        IntegrityText((uint)System.Diagnostics.Process.GetCurrentProcess().Id),
                        IntegrityText(window.Pid));
                    return false;
                }
            }

            return true;
        }

        private static int CurrentIntegrity()
        {
            return IntegrityOf((uint)System.Diagnostics.Process.GetCurrentProcess().Id);
        }

        private static string IntegrityName(int level)
        {
            switch (level)
            {
                case 0:
                    return "untrusted";
                case 1:
                    return "low";
                case 2:
                    return "medium";
                case 3:
                    return "high";
                case 4:
                    return "system";
                default:
                    return "unknown";
            }
        }

        private static int IntegrityOf(uint pid)
        {
            int level;
            string sidText;
            TryReadIntegrity(pid, out level, out sidText);
            return level;
        }

        /// Reads the integrity level of a process and renders it as
        /// "medium S-1-16-8192" so a wrong reading is visible rather than
        /// merely suspected.
        private static string IntegrityText(uint pid)
        {
            int level;
            string sidText;
            if (!TryReadIntegrity(pid, out level, out sidText))
                return "unknown (" + sidText + ")";

            return IntegrityName(level) + " " + sidText;
        }

        private static bool TryReadIntegrity(uint pid, out int level, out string sidText)
        {
            level = -1;
            sidText = "unavailable";

            IntPtr process = Native.OpenProcess(Native.PROCESS_QUERY_LIMITED_INFORMATION, false, pid);
            if (process == IntPtr.Zero)
            {
                sidText = "process not opened";
                return false;
            }

            IntPtr token;
            if (!Native.OpenProcessToken(process, Native.TOKEN_QUERY, out token))
            {
                Native.CloseHandle(process);
                sidText = "token not opened";
                return false;
            }

            try
            {
                int size = 0;
                Native.GetTokenInformation(token, Native.TokenIntegrityLevel, IntPtr.Zero, 0, out size);
                if (size <= 0)
                {
                    sidText = "no integrity data";
                    return false;
                }

                IntPtr buffer = Marshal.AllocHGlobal(size);
                try
                {
                    int written;
                    if (!Native.GetTokenInformation(token, Native.TokenIntegrityLevel, buffer, size, out written))
                    {
                        sidText = "integrity query failed";
                        return false;
                    }

                    // TOKEN_MANDATORY_LABEL { SID_AND_ATTRIBUTES { PSID Sid; DWORD Attributes; } }
                    IntPtr sid = Marshal.ReadIntPtr(buffer);
                    byte subAuthorityCount = Marshal.ReadByte(sid, 1);
                    int lastOffset = 8 + (subAuthorityCount - 1) * 4;
                    uint rid = unchecked((uint)Marshal.ReadInt32(sid, lastOffset));
                    level = (int)(rid >> 12);

                    IntPtr text;
                    if (Native.ConvertSidToStringSidW(sid, out text))
                    {
                        sidText = Marshal.PtrToStringUni(text);
                        Native.LocalFree(text);
                    }
                    else
                    {
                        sidText = "S-1-16-" + rid.ToString(CultureInfo.InvariantCulture);
                    }

                    return true;
                }
                finally
                {
                    Marshal.FreeHGlobal(buffer);
                }
            }
            finally
            {
                Native.CloseHandle(token);
                Native.CloseHandle(process);
            }
        }

        // enumeration ------------------------------------------------------

        private static List<WindowInfo> EnumerateWindows(Options options)
        {
            List<WindowInfo> windows = new List<WindowInfo>();

            Native.EnumWindowsProc callback = delegate(IntPtr hwnd, IntPtr lparam)
            {
                if (!Native.IsWindowVisible(hwnd))
                    return true;
                if (Native.GetAncestor(hwnd, Native.GA_ROOT) != hwnd)
                    return true;

                int cloaked;
                if (Native.DwmGetWindowAttribute(hwnd, Native.DWMWA_CLOAKED, out cloaked, sizeof(int)) == 0 && cloaked != 0)
                    return true;

                windows.Add(Describe(hwnd, options));
                return true;
            };

            Native.EnumWindows(callback, IntPtr.Zero);
            GC.KeepAlive(callback);
            return windows;
        }

        private static WindowInfo Describe(IntPtr hwnd, Options options)
        {
            string[] clientNames = options != null ? options.ClientExecutables : new Options().ClientExecutables;

            int titleLength = Native.GetWindowTextLengthW(hwnd);
            StringBuilder title = new StringBuilder(titleLength + 2);
            Native.GetWindowTextW(hwnd, title, title.Capacity);

            StringBuilder className = new StringBuilder(256);
            Native.GetClassNameW(hwnd, className, className.Capacity);

            uint pid;
            Native.GetWindowThreadProcessId(hwnd, out pid);

            string executable = ExecutableOf(pid);

            Native.RECT client;
            Native.GetClientRect(hwnd, out client);
            Native.POINT origin = new Native.POINT(0, 0);
            Native.ClientToScreen(hwnd, ref origin);
            client.Right += origin.X - client.Left;
            client.Bottom += origin.Y - client.Top;
            client.Left = origin.X;
            client.Top = origin.Y;

            Native.RECT bounds;
            Native.GetWindowRect(hwnd, out bounds);

            WindowInfo window = new WindowInfo();
            window.Handle = hwnd;
            window.Title = title.ToString();
            window.ClassName = className.ToString();
            window.Executable = executable;
            window.Pid = pid;
            window.Bounds = bounds;
            window.Client = client;
            window.Minimized = Native.IsIconic(hwnd);

            bool isClient = IsClientExecutable(executable, clientNames);
            window.Role = Classify(window, isClient, options != null ? options.SessionWindow : null);

            // The remote desktop is not always the top-level client area: the
            // Windows App hosts it in an input-capture child window, and that
            // child is the exact bitmap area the session draws into. Prefer it
            // when present so any app chrome above it does not shift the
            // offset.
            if (window.Role == Role.Session && !window.Minimized)
            {
                Native.RECT canvas;
                if (TryFindCanvas(hwnd, out canvas))
                    window.Client = canvas;
            }

            // Keep non-client windows for --list; only client windows are
            // candidates for clicking.
            return window;
        }

        private static bool TryFindCanvas(IntPtr root, out Native.RECT canvas)
        {
            Native.RECT found = new Native.RECT();
            bool have = false;

            Native.EnumWindowsProc visit = delegate(IntPtr child, IntPtr unused)
            {
                if (have)
                    return true;

                StringBuilder name = new StringBuilder(256);
                Native.GetClassNameW(child, name, name.Capacity);
                string className = name.ToString();

                if (!string.Equals(className, "IHWindowClass", StringComparison.OrdinalIgnoreCase) &&
                    !string.Equals(className, "OPContainerClass", StringComparison.OrdinalIgnoreCase))
                    return true;

                if (!Native.IsWindowVisible(child) || Native.IsIconic(child))
                    return true;

                Native.RECT client;
                Native.GetClientRect(child, out client);
                if (client.Width <= 0 || client.Height <= 0)
                    return true;

                Native.POINT origin = new Native.POINT(0, 0);
                Native.ClientToScreen(child, ref origin);
                found.Left = origin.X;
                found.Top = origin.Y;
                found.Right = origin.X + client.Width;
                found.Bottom = origin.Y + client.Height;
                have = true;
                return true;
            };

            Native.EnumChildWindows(root, visit, IntPtr.Zero);
            GC.KeepAlive(visit);

            canvas = found;
            return have;
        }

        private static Role Classify(WindowInfo window, bool isClient, string sessionWindow)
        {
            if (!isClient)
                return Role.Ignored;

            string title = window.Title ?? string.Empty;

            // An explicit session selector overrides the built-in guesswork.
            if (!string.IsNullOrEmpty(sessionWindow))
                return title.IndexOf(sessionWindow, StringComparison.OrdinalIgnoreCase) >= 0
                    ? Role.Session
                    : Role.Ignored;

            // mstsc's connected session window uses this class regardless of
            // the title.
            if (string.Equals(window.ClassName, "TscShellContainerClass", StringComparison.OrdinalIgnoreCase))
                return Role.Session;

            string[] managers = ConnectionManagerTitles.Split('|');
            foreach (string manager in managers)
            {
                if (title.IndexOf(manager, StringComparison.OrdinalIgnoreCase) >= 0)
                    return Role.ConnectionManager;
            }

            if (string.IsNullOrWhiteSpace(title))
                return Role.Ignored;

            return Role.Session;
        }

        private static bool IsClientExecutable(string executable, string[] names)
        {
            if (string.IsNullOrEmpty(executable) || names == null)
                return false;

            foreach (string name in names)
            {
                string candidate = name.Trim();
                if (candidate.Length == 0)
                    continue;
                if (candidate.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
                    candidate = candidate.Substring(0, candidate.Length - 4);
                if (string.Equals(executable, candidate, StringComparison.OrdinalIgnoreCase))
                    return true;
            }

            return false;
        }

        private static string ExecutableOf(uint pid)
        {
            IntPtr process = Native.OpenProcess(Native.PROCESS_QUERY_LIMITED_INFORMATION, false, pid);
            if (process == IntPtr.Zero)
                return string.Empty;

            try
            {
                int size = 1024;
                StringBuilder buffer = new StringBuilder(size);
                if (!Native.QueryFullProcessImageNameW(process, 0, buffer, ref size))
                    return string.Empty;

                string path = buffer.ToString();
                int slash = path.LastIndexOfAny(new char[] { '\\', '/' });
                string name = slash >= 0 ? path.Substring(slash + 1) : path;
                if (name.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
                    name = name.Substring(0, name.Length - 4);
                return name;
            }
            finally
            {
                Native.CloseHandle(process);
            }
        }

        private static string RoleText(Role role)
        {
            switch (role)
            {
                case Role.Session:
                    return "session";
                case Role.ConnectionManager:
                    return "connection manager";
                default:
                    return "ignored";
            }
        }

        private static string Truncate(string value, int length)
        {
            if (string.IsNullOrEmpty(value))
                return string.Empty;
            return value.Length <= length ? value : value.Substring(0, length);
        }

        private static void EnableDpiAwareness()
        {
            try
            {
                // -4 = DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2
                if (Native.SetProcessDpiAwarenessContext(new IntPtr(-4)))
                    return;
            }
            catch (EntryPointNotFoundException)
            {
            }

            Native.SetProcessDPIAware();
        }

        // Describes where the click settings came from and what they are, so a
        // stale config file cannot silently disagree with the task.
        private static string SettingsSummary(Options options)
        {
            string anchor = options.Anchor == Anchor.BottomLeft ? "bottom-left" : "top-left";
            string origin = string.IsNullOrEmpty(options.ConfigPath)
                ? "defaults"
                : options.ConfigPath;

            return string.Format(
                CultureInfo.InvariantCulture,
                "anchor {0}, at {1},{2}, at-windowed {3},{4} (from {5})",
                anchor,
                options.At.X,
                options.At.Y,
                options.AtWindowed.X,
                options.AtWindowed.Y,
                origin);
        }

        private static void PrintUsage(System.IO.TextWriter writer)
        {
            writer.WriteLine("usage: rdp-keepalive [options]");
            writer.WriteLine();
            writer.WriteLine("Keeps an RDP session from timing out by clicking the remote Start button.");
            writer.WriteLine();
            writer.WriteLine("  --at x,y               offset from the anchor when full screen (default 27,18)");
            writer.WriteLine("  --at-windowed x,y      offset when windowed (default 27,18)");
            writer.WriteLine("  --anchor a             bottom-left (default) or top-left");
            writer.WriteLine("  --point x,y            absolute screen coordinate, overrides --at");
            writer.WriteLine("  --scale f              multiply the offset (default 1)");
            writer.WriteLine("  --gap sec              delay between the opening and closing click (default 1)");
            writer.WriteLine("  --clicks n             clicks per cycle in click mode (default 2)");
            writer.WriteLine("  --interval-min t       shortest random wait (default 5m)");
            writer.WriteLine("  --interval-max t       longest random wait (default 10m)");
            writer.WriteLine("  --interval t           fixed wait, overrides the range");
            writer.WriteLine("  --idle t               required quiet without keyboard or mouse input (default 5s)");
            writer.WriteLine("  --idle-timeout t       click anyway after this long (default interval max)");
            writer.WriteLine("  --mode m               pair, click, move or key (default pair)");
            writer.WriteLine("  --button b             left, right or middle (default left)");
            writer.WriteLine("  --key k                key for key mode (default shift)");
            writer.WriteLine("  --window str           pick a client window by title");
            writer.WriteLine("  --pid n                pick a client window by process id");
            writer.WriteLine("  --session-window str   only windows whose title matches count as sessions");
            writer.WriteLine("  --client-executable e  client executables, comma separated");
            writer.WriteLine("  --sessions             classify the client windows, then exit");
            writer.WriteLine("  --list                 list visible windows, then exit");
            writer.WriteLine("  --once                 one cycle, then exit");
            writer.WriteLine("  --probe                move the pointer to the target, no click");
            writer.WriteLine("  --capture              print pointer / session origin / offsets");
            writer.WriteLine("  --at-only              with --capture: print just x,y for the anchor");
            writer.WriteLine("  --config path          settings file (default %LOCALAPPDATA%\\rdp-keepalive\\config)");
            writer.WriteLine("  --duration t           stop after this long");
            writer.WriteLine("  --force                skip the integrity-level check");
            writer.WriteLine("  --restore yes|no       put the pointer and focus back after clicking (default yes)");
            writer.WriteLine("  --no-probe             skip the diagnostic hint");
            writer.WriteLine("  --hide-console         hide the console window at startup");
            writer.WriteLine("  --help                 show this help");
            writer.WriteLine();
            writer.WriteLine("exit codes: 0 ok, 2 input blocked, 3 no session window,");
            writer.WriteLine("            4 target covered, 1 usage error");
        }
    }
}
