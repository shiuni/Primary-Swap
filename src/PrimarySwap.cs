// PrimarySwap.cs - switch the primary monitor while keeping desktop icons in place.
//
// Commands:
//   /list [file]        list attached monitors (key, primary flag, bounds); TSV to file
//   /switch <key>       snapshot icons -> make <key> primary -> restore icons
//   /setprimary <key>   change the primary only (no icon handling)
//   /save [file]        save the desktop icon layout   (default: %LOCALAPPDATA%\PrimarySwap\layout.txt)
//   /restore [file]     restore a saved icon layout
//
// <key> is the stable monitor key shown by /list (PNP id + serial number, e.g.
// DELA1E4_1XG0K04). \\.\DISPLAYn, a 1-based index, or any unique substring of
// the name also work. Serial-based keys survive Windows renumbering displays.
//
// Icon positions live in the desktop SysListView32 owned by explorer, so they are
// read/written cross-process (VirtualAllocEx + Read/WriteProcessMemory). Explorer
// is 64-bit; this binary must be built x64 so the LVITEM/POINT layouts match.
// The primary change keeps every monitor's relative position (all origins shift
// so the target lands on 0,0), which keeps the virtual-screen origin glued to
// the same physical corner - saved listview coordinates stay valid afterwards.
//
// Build: build.bat (uses the .NET Framework 4.x csc that ships with Windows, C# 5).
// Keep this file ASCII-only.

using System;
using System.Collections.Generic;
using System.IO;
using System.Management;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace PrimarySwap
{
    static class Native
    {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        public struct DISPLAY_DEVICE
        {
            public int cb;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
            public uint StateFlags;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        public struct DEVMODE
        {
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
            public ushort dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
            public uint dmFields;
            public int dmPositionX, dmPositionY;
            public uint dmDisplayOrientation, dmDisplayFixedOutput;
            public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
            public ushort dmLogPixels;
            public uint dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
            public uint dmICMMethod, dmICMIntent, dmMediaType, dmDitherType;
            public uint dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
        }

        public const uint DD_ATTACHED = 0x00000001;   // DISPLAY_DEVICE_ATTACHED_TO_DESKTOP
        public const uint DD_PRIMARY = 0x00000004;    // DISPLAY_DEVICE_PRIMARY_DEVICE
        public const uint DD_MIRRORING = 0x00000008;  // DISPLAY_DEVICE_MIRRORING_DRIVER
        public const uint EDD_GET_DEVICE_INTERFACE_NAME = 0x00000001;
        public const int ENUM_CURRENT_SETTINGS = -1;
        public const uint DM_POSITION = 0x00000020;
        public const uint CDS_UPDATEREGISTRY = 0x00000001;
        public const uint CDS_SET_PRIMARY = 0x00000010;
        public const uint CDS_NORESET = 0x10000000;

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern bool EnumDisplayDevices(string lpDevice, uint iDevNum, ref DISPLAY_DEVICE lpDisplayDevice, uint dwFlags);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern bool EnumDisplaySettings(string lpszDeviceName, int iModeNum, ref DEVMODE lpDevMode);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern int ChangeDisplaySettingsEx(string lpszDeviceName, ref DEVMODE lpDevMode, IntPtr hwnd, uint dwflags, IntPtr lParam);
        [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "ChangeDisplaySettingsExW")]
        public static extern int ChangeDisplaySettingsExCommit(string lpszDeviceName, IntPtr lpDevMode, IntPtr hwnd, uint dwflags, IntPtr lParam);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern IntPtr FindWindow(string cls, string title);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
        [DllImport("user32.dll")]
        public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
        [DllImport("user32.dll")]
        public static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam, uint flags, uint timeoutMs, out IntPtr result);
        [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")]
        public static extern IntPtr GetWindowLongPtr(IntPtr hwnd, int index);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern int MessageBox(IntPtr hwnd, string text, string caption, uint type);

        [DllImport("kernel32.dll")]
        public static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
        [DllImport("kernel32.dll")]
        public static extern bool CloseHandle(IntPtr h);
        [DllImport("kernel32.dll")]
        public static extern IntPtr VirtualAllocEx(IntPtr hProc, IntPtr addr, IntPtr size, uint type, uint protect);
        [DllImport("kernel32.dll")]
        public static extern bool VirtualFreeEx(IntPtr hProc, IntPtr addr, IntPtr size, uint type);
        [DllImport("kernel32.dll")]
        public static extern bool ReadProcessMemory(IntPtr hProc, IntPtr addr, byte[] buf, IntPtr size, out IntPtr read);
        [DllImport("kernel32.dll")]
        public static extern bool WriteProcessMemory(IntPtr hProc, IntPtr addr, byte[] buf, IntPtr size, out IntPtr written);
        [DllImport("kernel32.dll")]
        public static extern IntPtr GetStdHandle(int handle);
        [DllImport("kernel32.dll")]
        public static extern bool AttachConsole(int pid);
    }

    // CCD API (QueryDisplayConfig / SetDisplayConfig). The primary display is,
    // by definition, the source whose desktop position is (0,0) - shifting all
    // source-mode positions and applying atomically changes the primary. The
    // legacy ChangeDisplaySettingsEx + CDS_SET_PRIMARY path fails one-way on
    // Windows 11 24H2+ (DISP_CHANGE_FAILED), so this is the main path now.
    static class Ccd
    {
        public const uint QDC_ONLY_ACTIVE_PATHS = 2;
        public const uint SDC_FLAGS = 0x20 | 0x80 | 0x200 | 0x400;
        // SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_APPLY | SDC_SAVE_TO_DATABASE | SDC_ALLOW_CHANGES
        public const uint MODE_SOURCE = 1;
        public const uint IDX_INVALID = 0xFFFFFFFF;

        [StructLayout(LayoutKind.Sequential)]
        public struct LUID { public uint Low; public int High; }

        [StructLayout(LayoutKind.Sequential)]
        public struct PATH_SOURCE_INFO
        {
            public LUID adapterId;
            public uint id, modeInfoIdx, statusFlags;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct PATH_TARGET_INFO
        {
            public LUID adapterId;
            public uint id, modeInfoIdx, outputTechnology, rotation, scaling;
            public uint refreshNumerator, refreshDenominator, scanLineOrdering;
            public int targetAvailable;
            public uint statusFlags;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct PATH_INFO
        {
            public PATH_SOURCE_INFO sourceInfo;
            public PATH_TARGET_INFO targetInfo;
            public uint flags;
        }

        // union member offsets: the source-mode view of DISPLAYCONFIG_MODE_INFO
        [StructLayout(LayoutKind.Explicit, Size = 64)]
        public struct MODE_INFO
        {
            [FieldOffset(0)] public uint infoType;
            [FieldOffset(4)] public uint id;
            [FieldOffset(8)] public LUID adapterId;
            [FieldOffset(16)] public uint srcWidth;
            [FieldOffset(20)] public uint srcHeight;
            [FieldOffset(24)] public uint srcPixelFormat;
            [FieldOffset(28)] public int srcPosX;
            [FieldOffset(32)] public int srcPosY;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        public struct SOURCE_DEVICE_NAME
        {
            public uint type, size;
            public LUID adapterId;
            public uint id;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string viewGdiDeviceName;
        }

        [DllImport("user32.dll")]
        public static extern int GetDisplayConfigBufferSizes(uint flags, out uint numPaths, out uint numModes);
        [DllImport("user32.dll")]
        public static extern int QueryDisplayConfig(uint flags, ref uint numPaths, [In, Out] PATH_INFO[] paths, ref uint numModes, [In, Out] MODE_INFO[] modes, IntPtr currentTopologyId);
        [DllImport("user32.dll")]
        public static extern int SetDisplayConfig(uint numPaths, PATH_INFO[] paths, uint numModes, MODE_INFO[] modes, uint flags);
        [DllImport("user32.dll")]
        public static extern int DisplayConfigGetDeviceInfo(ref SOURCE_DEVICE_NAME request);
    }

    class MonitorInfo
    {
        public string Adapter;        // \\.\DISPLAY1
        public string InterfacePath;  // \\?\DISPLAY#DELA1E4#...
        public string Name;           // DELL U2723QE
        public string Serial;         // 1XG0K04
        public string Key;            // DELA1E4_1XG0K04
        public bool Primary;
        public int X, Y, W, H;
    }

    class IconItem
    {
        public string Name;
        public int X, Y;
    }

    // Cross-process access to the desktop icon listview.
    class Desktop : IDisposable
    {
        const uint LVM_GETITEMCOUNT = 0x1004;
        const uint LVM_GETITEMPOSITION = 0x1010;
        const uint LVM_SETITEMPOSITION32 = 0x1031;
        const uint LVM_GETITEMTEXTW = 0x1073;
        const int LVIF_TEXT = 0x0001;
        const int GWL_STYLE = -16;
        const int LVS_AUTOARRANGE = 0x0100;
        const uint SMTO_FLAGS = 0x0002 | 0x0008;  // SMTO_ABORTIFHUNG | SMTO_ERRORONEXIT
        const uint SMTO_TIMEOUT = 3000;
        const int OFF_POINT = 0;      // remote buffer layout
        const int OFF_LVITEM = 64;
        const int OFF_TEXT = 1024;
        const int TEXT_CHARS = 1000;

        IntPtr lv, hProc, remote;

        public static Desktop Open()
        {
            IntPtr progman = Native.FindWindow("Progman", null);
            IntPtr defView = Native.FindWindowEx(progman, IntPtr.Zero, "SHELLDLL_DefView", null);
            if (defView == IntPtr.Zero)
            {
                // wallpaper slideshow re-parents the icon view under a WorkerW
                IntPtr w = IntPtr.Zero;
                while ((w = Native.FindWindowEx(IntPtr.Zero, w, "WorkerW", null)) != IntPtr.Zero)
                {
                    defView = Native.FindWindowEx(w, IntPtr.Zero, "SHELLDLL_DefView", null);
                    if (defView != IntPtr.Zero) break;
                }
            }
            IntPtr lv = Native.FindWindowEx(defView, IntPtr.Zero, "SysListView32", null);
            if (lv == IntPtr.Zero) return null;

            uint pid;
            Native.GetWindowThreadProcessId(lv, out pid);
            IntPtr hProc = Native.OpenProcess(0x0438, false, pid);  // VM_OPERATION|VM_READ|VM_WRITE|QUERY_INFORMATION
            if (hProc == IntPtr.Zero) return null;
            IntPtr remote = Native.VirtualAllocEx(hProc, IntPtr.Zero, (IntPtr)8192, 0x3000, 4);  // MEM_COMMIT|RESERVE, PAGE_READWRITE
            if (remote == IntPtr.Zero) { Native.CloseHandle(hProc); return null; }

            Desktop d = new Desktop();
            d.lv = lv; d.hProc = hProc; d.remote = remote;
            return d;
        }

        public void Dispose()
        {
            if (remote != IntPtr.Zero) Native.VirtualFreeEx(hProc, remote, IntPtr.Zero, 0x8000);  // MEM_RELEASE
            if (hProc != IntPtr.Zero) Native.CloseHandle(hProc);
            remote = IntPtr.Zero; hProc = IntPtr.Zero;
        }

        bool Send(uint msg, int wParam, IntPtr lParam, out IntPtr result)
        {
            IntPtr ok = Native.SendMessageTimeout(lv, msg, (IntPtr)wParam, lParam, SMTO_FLAGS, SMTO_TIMEOUT, out result);
            return ok != IntPtr.Zero;
        }

        public int Count
        {
            get
            {
                IntPtr r;
                if (!Send(LVM_GETITEMCOUNT, 0, IntPtr.Zero, out r)) return -1;
                return (int)r.ToInt64();
            }
        }

        public bool AutoArrange
        {
            get { return (Native.GetWindowLongPtr(lv, GWL_STYLE).ToInt64() & LVS_AUTOARRANGE) != 0; }
        }

        bool Write(int offset, byte[] buf)
        {
            IntPtr n;
            return Native.WriteProcessMemory(hProc, remote + offset, buf, (IntPtr)buf.Length, out n) && (long)n == buf.Length;
        }

        byte[] Read(int offset, int len)
        {
            byte[] buf = new byte[len];
            IntPtr n;
            if (!Native.ReadProcessMemory(hProc, remote + offset, buf, (IntPtr)len, out n) || (long)n != len) return null;
            return buf;
        }

        public string GetName(int i)
        {
            // 64-bit LVITEMW: mask@0 iItem@4 iSubItem@8 state@12 stateMask@16
            //                 pszText@24 cchTextMax@32 (pointer-aligned)
            byte[] item = new byte[88];
            BitConverter.GetBytes(LVIF_TEXT).CopyTo(item, 0);
            BitConverter.GetBytes(i).CopyTo(item, 4);
            BitConverter.GetBytes((long)(remote + OFF_TEXT)).CopyTo(item, 24);
            BitConverter.GetBytes(TEXT_CHARS).CopyTo(item, 32);
            if (!Write(OFF_LVITEM, item)) return null;
            IntPtr len;
            if (!Send(LVM_GETITEMTEXTW, i, remote + OFF_LVITEM, out len)) return null;
            int chars = (int)len.ToInt64();
            if (chars <= 0) return "";
            byte[] text = Read(OFF_TEXT, chars * 2);
            if (text == null) return null;
            return Encoding.Unicode.GetString(text);
        }

        public bool GetPos(int i, out int x, out int y)
        {
            x = 0; y = 0;
            IntPtr r;
            if (!Send(LVM_GETITEMPOSITION, i, remote + OFF_POINT, out r) || r == IntPtr.Zero) return false;
            byte[] pt = Read(OFF_POINT, 8);
            if (pt == null) return false;
            x = BitConverter.ToInt32(pt, 0);
            y = BitConverter.ToInt32(pt, 4);
            return true;
        }

        public bool SetPos(int i, int x, int y)
        {
            byte[] pt = new byte[8];
            BitConverter.GetBytes(x).CopyTo(pt, 0);
            BitConverter.GetBytes(y).CopyTo(pt, 4);
            if (!Write(OFF_POINT, pt)) return false;
            IntPtr r;
            return Send(LVM_SETITEMPOSITION32, i, remote + OFF_POINT, out r);
        }

        public List<IconItem> Snapshot()
        {
            int n = Count;
            if (n < 0) return null;
            List<IconItem> list = new List<IconItem>();
            for (int i = 0; i < n; i++)
            {
                string name = GetName(i);
                int x, y;
                if (name == null || name.Length == 0 || !GetPos(i, out x, out y)) continue;
                IconItem it = new IconItem();
                it.Name = name; it.X = x; it.Y = y;
                list.Add(it);
            }
            return list;
        }
    }

    static class Program
    {
        static List<string> log = new List<string>();
        static bool consoleChecked;

        static void Say(string msg)
        {
            log.Add(msg);
            if (!consoleChecked)
            {
                consoleChecked = true;
                // winexe has no console; attach to the parent's (cmd/powershell) when
                // run interactively so /list etc. still print. Redirected output works as-is.
                if (Native.GetStdHandle(-11) == IntPtr.Zero && Native.AttachConsole(-1))
                {
                    StreamWriter sw = new StreamWriter(Console.OpenStandardOutput());
                    sw.AutoFlush = true;
                    Console.SetOut(sw);
                    Console.Out.WriteLine();
                }
            }
            try { Console.Out.WriteLine(msg); } catch (Exception) { }
        }

        static string DataDir()
        {
            string d = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PrimarySwap");
            Directory.CreateDirectory(d);
            return d;
        }

        static int Main(string[] args)
        {
            int rc;
            try { rc = Run(args); }
            catch (Exception ex)
            {
                Say("ERROR: " + ex.Message);
                rc = 10;
            }
            try { File.WriteAllLines(Path.Combine(DataDir(), "last.log"), log.ToArray()); }
            catch (Exception) { }
            return rc;
        }

        static int Run(string[] args)
        {
            string cmd = args.Length > 0 ? args[0].TrimStart('/', '-').ToLowerInvariant() : "";
            string arg = args.Length > 1 ? args[1] : null;

            if (cmd == "list") return CmdList(arg);
            if (cmd == "save") return CmdSave(arg);
            if (cmd == "restore") return CmdRestore(arg);
            if (cmd == "switch" && arg != null) return CmdSwitch(arg, true);
            if (cmd == "setprimary" && arg != null) return CmdSwitch(arg, false);

            string usage = "PrimarySwap - switch the primary monitor, keep desktop icons in place\r\n\r\n"
                + "  PrimarySwap /list [file]\r\n"
                + "  PrimarySwap /switch <key>\r\n"
                + "  PrimarySwap /setprimary <key>\r\n"
                + "  PrimarySwap /save [file]\r\n"
                + "  PrimarySwap /restore [file]\r\n\r\n"
                + "Run PrimarySwapConfig.bat to generate Stream Deck launchers.";
            if (Native.GetStdHandle(-11) == IntPtr.Zero && !Native.AttachConsole(-1))
                Native.MessageBox(IntPtr.Zero, usage, "PrimarySwap", 0);
            else
                Say(usage);
            return 1;
        }

        // ---------- monitors ----------

        static List<MonitorInfo> GetMonitors()
        {
            List<MonitorInfo> list = new List<MonitorInfo>();
            for (uint i = 0; ; i++)
            {
                Native.DISPLAY_DEVICE dd = new Native.DISPLAY_DEVICE();
                dd.cb = Marshal.SizeOf(typeof(Native.DISPLAY_DEVICE));
                if (!Native.EnumDisplayDevices(null, i, ref dd, 0)) break;
                if ((dd.StateFlags & Native.DD_ATTACHED) == 0) continue;
                if ((dd.StateFlags & Native.DD_MIRRORING) != 0) continue;

                Native.DEVMODE dm = NewDevMode();
                if (!Native.EnumDisplaySettings(dd.DeviceName, Native.ENUM_CURRENT_SETTINGS, ref dm)) continue;

                Native.DISPLAY_DEVICE mon = new Native.DISPLAY_DEVICE();
                mon.cb = Marshal.SizeOf(typeof(Native.DISPLAY_DEVICE));
                bool hasMon = Native.EnumDisplayDevices(dd.DeviceName, 0, ref mon, Native.EDD_GET_DEVICE_INTERFACE_NAME);

                MonitorInfo m = new MonitorInfo();
                m.Adapter = dd.DeviceName;
                m.InterfacePath = hasMon && mon.DeviceID != null ? mon.DeviceID : "";
                m.Name = hasMon && mon.DeviceString != null && mon.DeviceString.Length > 0 ? mon.DeviceString : dd.DeviceString;
                m.Serial = "";
                m.Primary = (dd.StateFlags & Native.DD_PRIMARY) != 0;
                m.X = dm.dmPositionX; m.Y = dm.dmPositionY;
                m.W = (int)dm.dmPelsWidth; m.H = (int)dm.dmPelsHeight;
                list.Add(m);
            }
            FillIdentity(list);
            foreach (MonitorInfo m in list) m.Key = MakeKey(m, list);
            return list;
        }

        static Native.DEVMODE NewDevMode()
        {
            Native.DEVMODE dm = new Native.DEVMODE();
            dm.dmSize = (ushort)Marshal.SizeOf(typeof(Native.DEVMODE));
            return dm;
        }

        // serial number + friendly name via WMI, correlated over the PnP instance path
        static void FillIdentity(List<MonitorInfo> list)
        {
            try
            {
                ManagementObjectSearcher s = new ManagementObjectSearcher(
                    "root\\wmi", "SELECT InstanceName, SerialNumberID, UserFriendlyName FROM WmiMonitorID");
                foreach (ManagementObject mo in s.Get())
                {
                    string inst = NormalizeInstance(Convert.ToString(mo["InstanceName"]));
                    string serial = DecodeWmiChars(mo["SerialNumberID"]);
                    string friendly = DecodeWmiChars(mo["UserFriendlyName"]);
                    foreach (MonitorInfo m in list)
                    {
                        if (NormalizeInterface(m.InterfacePath) != inst) continue;
                        m.Serial = serial;
                        if (friendly.Length > 0) m.Name = friendly;
                    }
                }
            }
            catch (Exception) { }  // WMI unavailable: keep EnumDisplayDevices names, UID-based keys
        }

        // "DISPLAY\DELA1E4\5&2e2fefea&0&UID4353_0" -> "display\dela1e4\5&2e2fefea&0&uid4353"
        static string NormalizeInstance(string s)
        {
            if (s == null) return "";
            int us = s.LastIndexOf('_');
            if (us > 0) s = s.Substring(0, us);
            return s.ToLowerInvariant();
        }

        // "\\?\DISPLAY#DELA1E4#5&2e2fefea&0&UID4353#{guid}" -> "display\dela1e4\5&2e2fefea&0&uid4353"
        static string NormalizeInterface(string s)
        {
            if (s == null) return "";
            if (s.StartsWith("\\\\?\\")) s = s.Substring(4);
            string[] parts = s.Split('#');
            if (parts.Length >= 3) s = parts[0] + "\\" + parts[1] + "\\" + parts[2];
            return s.ToLowerInvariant();
        }

        static string DecodeWmiChars(object val)
        {
            ushort[] a = val as ushort[];
            if (a == null) return "";
            StringBuilder sb = new StringBuilder();
            foreach (ushort c in a)
            {
                if (c == 0) break;
                sb.Append((char)c);
            }
            return sb.ToString().Trim();
        }

        static string Sanitize(string s)
        {
            StringBuilder sb = new StringBuilder();
            foreach (char c in s)
                if (char.IsLetterOrDigit(c) || c == '-') sb.Append(c);
            return sb.ToString();
        }

        static string MakeKey(MonitorInfo m, List<MonitorInfo> all)
        {
            string hwid = "";
            string[] parts = m.InterfacePath.StartsWith("\\\\?\\")
                ? m.InterfacePath.Substring(4).Split('#') : m.InterfacePath.Split('#');
            if (parts.Length >= 2) hwid = Sanitize(parts[1]);
            if (hwid.Length == 0) hwid = Sanitize(m.Adapter);
            string tail = Sanitize(m.Serial);
            if (tail.Length == 0 && parts.Length >= 3) tail = Sanitize(parts[2]);  // UID fallback
            string key = tail.Length > 0 ? hwid + "_" + tail : hwid;
            // identical twin monitors without serials: disambiguate by adapter number
            foreach (MonitorInfo o in all)
                if (o != m && o.Key == key) return key + "_" + Sanitize(m.Adapter);
            return key;
        }

        static MonitorInfo ResolveMonitor(List<MonitorInfo> list, string key)
        {
            string k = key.Trim();
            foreach (MonitorInfo m in list)
                if (string.Equals(m.Key, k, StringComparison.OrdinalIgnoreCase)) return m;
            foreach (MonitorInfo m in list)
                if (string.Equals(m.Adapter, k, StringComparison.OrdinalIgnoreCase)) return m;
            int idx;
            if (int.TryParse(k, out idx) && idx >= 1 && idx <= list.Count) return list[idx - 1];
            MonitorInfo found = null;
            foreach (MonitorInfo m in list)
            {
                string hay = (m.Key + "|" + m.Name + "|" + m.Adapter + "|" + m.InterfacePath).ToLowerInvariant();
                if (!hay.Contains(k.ToLowerInvariant())) continue;
                if (found != null) return null;  // ambiguous
                found = m;
            }
            return found;
        }

        static string Describe(MonitorInfo m)
        {
            return string.Format("{0}\t{1}\t{2}\t{3}\t{4}\t{5}\t{6}\t{7}\t{8}",
                m.Adapter.Replace("\\\\.\\", ""), m.Key, m.Primary ? 1 : 0, m.X, m.Y, m.W, m.H, m.Name, m.Adapter);
        }

        static int CmdList(string file)
        {
            List<MonitorInfo> list = GetMonitors();
            List<string> lines = new List<string>();
            foreach (MonitorInfo m in list) lines.Add(Describe(m));
            if (file != null)
                File.WriteAllLines(file, lines.ToArray(), new UTF8Encoding(false));
            foreach (string l in lines) Say(l);
            return 0;
        }

        // ---------- icon layout ----------

        static string DefaultLayoutFile()
        {
            return Path.Combine(DataDir(), "layout.txt");
        }

        static void SaveLayout(List<IconItem> items, string file)
        {
            List<string> lines = new List<string>();
            lines.Add("# PrimarySwap icon layout " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"));
            foreach (IconItem it in items)
                lines.Add(it.X + "\t" + it.Y + "\t" + it.Name);
            File.WriteAllLines(file, lines.ToArray(), new UTF8Encoding(false));
        }

        static List<IconItem> LoadLayout(string file)
        {
            if (!File.Exists(file)) return null;
            List<IconItem> items = new List<IconItem>();
            foreach (string line in File.ReadAllLines(file, Encoding.UTF8))
            {
                if (line.Length == 0 || line[0] == '#') continue;
                string[] p = line.Split(new char[] { '\t' }, 3);
                int x, y;
                if (p.Length != 3 || !int.TryParse(p[0], out x) || !int.TryParse(p[1], out y)) continue;
                IconItem it = new IconItem();
                it.X = x; it.Y = y; it.Name = p[2];
                items.Add(it);
            }
            return items;
        }

        // Snapping tolerance: when the primary DPI changes, explorer rescales its
        // icon grid by a few pixels and snaps whatever we set to the new grid.
        // Within this distance the icon is in its original cell - re-setting it
        // would just oscillate between the exact coordinate and the snapped one.
        const int SNAP_TOL = 32;

        // Apply saved positions, pairing duplicate names by occurrence order so
        // repeated passes stay deterministic. Returns how many icons were moved,
        // or -1 when the desktop was not reachable.
        static int RestorePass(List<IconItem> saved, out int matched)
        {
            matched = 0;
            using (Desktop d = Desktop.Open())
            {
                if (d == null) return -1;
                Dictionary<string, List<IconItem>> byName = new Dictionary<string, List<IconItem>>();
                foreach (IconItem it in saved)
                {
                    List<IconItem> l;
                    if (!byName.TryGetValue(it.Name, out l)) { l = new List<IconItem>(); byName[it.Name] = l; }
                    l.Add(it);
                }
                Dictionary<string, int> seen = new Dictionary<string, int>();
                int n = d.Count;
                if (n < 0) return -1;
                int moved = 0;
                for (int i = 0; i < n; i++)
                {
                    string name = d.GetName(i);
                    if (name == null || name.Length == 0) continue;
                    List<IconItem> l;
                    if (!byName.TryGetValue(name, out l)) continue;
                    int occ;
                    seen.TryGetValue(name, out occ);
                    seen[name] = occ + 1;
                    if (occ >= l.Count) continue;
                    IconItem want = l[occ];
                    matched++;
                    int x, y;
                    if (!d.GetPos(i, out x, out y)) continue;
                    if (Math.Abs(x - want.X) <= SNAP_TOL && Math.Abs(y - want.Y) <= SNAP_TOL) continue;
                    d.SetPos(i, want.X, want.Y);
                    moved++;
                }
                return moved;
            }
        }

        static int CmdSave(string file)
        {
            if (file == null) file = DefaultLayoutFile();
            using (Desktop d = Desktop.Open())
            {
                if (d == null) { Say("ERROR: desktop icon view not found"); return 4; }
                List<IconItem> items = d.Snapshot();
                if (items == null) { Say("ERROR: could not read icon positions"); return 4; }
                SaveLayout(items, file);
                Say("saved " + items.Count + " icon position(s) to " + file);
                if (d.AutoArrange) Say("note: auto-arrange is ON; restored positions will not stick");
            }
            return 0;
        }

        static int CmdRestore(string file)
        {
            if (file == null) file = DefaultLayoutFile();
            List<IconItem> items = LoadLayout(file);
            if (items == null) { Say("ERROR: layout file not found: " + file); return 5; }
            int matched;
            int moved = RestorePass(items, out matched);
            if (moved < 0) { Say("ERROR: desktop icon view not found"); return 4; }
            Say("restored: " + matched + " matched, " + moved + " moved");
            return 0;
        }

        // ---------- primary switch ----------

        // Make <target> primary via the CCD API: shift every source-mode desktop
        // position so the target lands on (0,0) and apply the whole topology in
        // one atomic SetDisplayConfig. Returns 0 (ERROR_SUCCESS) on success.
        static int SetPrimaryCcd(MonitorInfo target)
        {
            uint np, nm;
            int rc = Ccd.GetDisplayConfigBufferSizes(Ccd.QDC_ONLY_ACTIVE_PATHS, out np, out nm);
            if (rc != 0) return rc;
            Ccd.PATH_INFO[] paths = new Ccd.PATH_INFO[np];
            Ccd.MODE_INFO[] modes = new Ccd.MODE_INFO[nm];
            rc = Ccd.QueryDisplayConfig(Ccd.QDC_ONLY_ACTIVE_PATHS, ref np, paths, ref nm, modes, IntPtr.Zero);
            if (rc != 0) return rc;

            int dx = 0, dy = 0;
            bool found = false;
            for (int i = 0; i < np; i++)
            {
                Ccd.SOURCE_DEVICE_NAME req = new Ccd.SOURCE_DEVICE_NAME();
                req.type = 1;  // DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME
                req.size = (uint)Marshal.SizeOf(typeof(Ccd.SOURCE_DEVICE_NAME));
                req.adapterId = paths[i].sourceInfo.adapterId;
                req.id = paths[i].sourceInfo.id;
                if (Ccd.DisplayConfigGetDeviceInfo(ref req) != 0) continue;
                if (!string.Equals(req.viewGdiDeviceName, target.Adapter, StringComparison.OrdinalIgnoreCase)) continue;
                uint idx = paths[i].sourceInfo.modeInfoIdx;
                if (idx == Ccd.IDX_INVALID || idx >= nm || modes[idx].infoType != Ccd.MODE_SOURCE) continue;
                dx = modes[idx].srcPosX;
                dy = modes[idx].srcPosY;
                found = true;
                break;
            }
            if (!found) return -3;
            if (dx == 0 && dy == 0) return 0;  // already primary

            for (int i = 0; i < nm; i++)
            {
                if (modes[i].infoType != Ccd.MODE_SOURCE) continue;
                modes[i].srcPosX -= dx;
                modes[i].srcPosY -= dy;
            }
            return Ccd.SetDisplayConfig(np, paths, nm, modes, Ccd.SDC_FLAGS);
        }

        // Legacy fallback: stage everything, new primary last, then commit.
        // Known to fail one-way on Windows 11 24H2+ regardless of order/flags.
        // staged=false applies each change immediately instead - more flicker,
        // last resort when the staged transaction is rejected.
        static int SetPrimary(List<MonitorInfo> list, MonitorInfo target, bool staged)
        {
            int dx = target.X, dy = target.Y;
            List<MonitorInfo> order = new List<MonitorInfo>();
            foreach (MonitorInfo m in list) if (m != target) order.Add(m);
            order.Add(target);
            foreach (MonitorInfo m in order)
            {
                Native.DEVMODE dm = NewDevMode();
                if (!Native.EnumDisplaySettings(m.Adapter, Native.ENUM_CURRENT_SETTINGS, ref dm))
                {
                    Say("  enum failed: " + m.Adapter);
                    return -2;
                }
                dm.dmPositionX -= dx;
                dm.dmPositionY -= dy;
                dm.dmFields = Native.DM_POSITION;
                uint flags = Native.CDS_UPDATEREGISTRY;
                if (staged) flags |= Native.CDS_NORESET;
                if (m == target) flags |= Native.CDS_SET_PRIMARY;
                int rc = Native.ChangeDisplaySettingsEx(m.Adapter, ref dm, IntPtr.Zero, flags, IntPtr.Zero);
                Say("  " + (staged ? "stage " : "apply ") + m.Adapter + " -> (" + dm.dmPositionX + "," + dm.dmPositionY + ")"
                    + (m == target ? " primary" : "") + " rc=" + rc);
                if (rc != 0) return rc;
            }
            if (!staged) return 0;
            int commit = Native.ChangeDisplaySettingsExCommit(null, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero);
            Say("  commit rc=" + commit);
            return commit;
        }

        static int SetPrimaryWithRetry(List<MonitorInfo> list, MonitorInfo target)
        {
            int rc = SetPrimaryCcd(target);
            Say("  ccd rc=" + rc);
            if (rc == 0) return 0;
            rc = SetPrimary(list, target, true);
            if (rc == 0) return 0;
            Thread.Sleep(1200);
            rc = SetPrimary(list, target, true);
            if (rc == 0) return 0;
            Thread.Sleep(800);
            return SetPrimary(list, target, false);
        }

        static int CmdSwitch(string key, bool keepIcons)
        {
            List<MonitorInfo> list = GetMonitors();
            MonitorInfo target = ResolveMonitor(list, key);
            if (target == null)
            {
                Say("ERROR: monitor not found or ambiguous: " + key);
                foreach (MonitorInfo m in list) Say("  candidate: " + m.Key + "  " + m.Name);
                return 2;
            }

            List<IconItem> snap = null;
            if (keepIcons)
            {
                using (Desktop d = Desktop.Open())
                {
                    if (d != null)
                    {
                        snap = d.Snapshot();
                        if (d.AutoArrange) Say("note: auto-arrange is ON; restored positions will not stick");
                    }
                }
                if (snap != null)
                {
                    SaveLayout(snap, DefaultLayoutFile());  // crash recovery: PrimarySwap /restore
                    Say("saved " + snap.Count + " icon position(s)");
                }
                else Say("warning: desktop icon view not found, switching without icon restore");
            }

            if (target.Primary)
            {
                Say(target.Key + " is already primary");
                return 0;
            }

            int rc = SetPrimaryWithRetry(list, target);
            if (rc != 0)
            {
                Say("ERROR: display change failed (code " + rc + ")");
                return 3;
            }
            Say("primary -> " + target.Key + "  " + target.Name);

            if (snap != null && snap.Count > 0)
            {
                // explorer reflows icons asynchronously after WM_DISPLAYCHANGE;
                // keep re-applying until a pass finds nothing to move
                Thread.Sleep(700);
                int moved = -1, matched = 0;
                for (int pass = 0; pass < 6; pass++)
                {
                    moved = RestorePass(snap, out matched);
                    if (moved == 0 && matched > 0) break;
                    Thread.Sleep(400);
                }
                Say("icons: " + matched + "/" + snap.Count + " matched, last pass moved " + Math.Max(moved, 0));
                if (moved != 0) { Say("warning: some icons could not be verified"); return 6; }
            }
            return 0;
        }
    }
}
