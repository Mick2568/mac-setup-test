using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using Microsoft.Win32;

namespace Twmac.WinSetup
{
    // 一般權限介面行程的實際系統呼叫。客人的 Clash 設定只由這裡寫。
    internal sealed partial class RealSystem : MachineBase, ISystem
    {
        private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";

        public RealSystem()
        {
            // 沒有設定目標框架的舊式程式要自己打開 TLS 1.2。
            ServicePointManager.SecurityProtocol |= (SecurityProtocolType)3072;
            ServicePointManager.DnsRefreshTimeout = 0;
        }

        public string UnsupportedSystem()
        {
            OsVersionInfo info = new OsVersionInfo();
            info.Size = Marshal.SizeOf(typeof(OsVersionInfo));
            if (RtlGetVersion(ref info) != 0) return "不是 64 位 Windows 10 / 11";
            return OsSupport.Unsupported(info.Major, info.Minor, info.Build,
                Environment.Is64BitOperatingSystem, IsArm());
        }

        private static bool IsArm()
        {
            try
            {
                ushort process;
                ushort native;
                if (!IsWow64Process2(Process.GetCurrentProcess().Handle, out process, out native)) return false;
                return native == 0xAA64 || native == 0x01C4;
            }
            catch (EntryPointNotFoundException) { return false; } // 舊版 Windows 沒有 ARM64 模擬
        }

        public bool IsExplicitlyElevated()
        {
            using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
            {
                int type;
                int length;
                // TokenElevationType＝18；2＝使用者刻意提升的那一份。UAC 關閉時是 1，照常執行。
                return GetTokenInformation(identity.Token, 18, out type, 4, out length) && type == 2;
            }
        }

        public bool IsLaunchFolderSafe()
        {
            return LaunchSafety.IsSafe(CodeSourcePath, Environment.SystemDirectory);
        }

        public string CodeSourcePath
        {
            get { return System.Reflection.Assembly.GetExecutingAssembly().Location; }
        }

        protected override bool MayStop(Process process)
        {
            using (Process self = Process.GetCurrentProcess())
            {
                return process.SessionId == self.SessionId;
            }
        }

        public bool StartProcess(string path, string argument)
        {
            try
            {
                if (!File.Exists(path)) return false;
                ProcessStartInfo info = new ProcessStartInfo(path);
                if (argument != null) info.Arguments = "\"" + argument + "\"";
                info.UseShellExecute = false;
                info.WorkingDirectory = Path.GetDirectoryName(path);
                using (Process process = Process.Start(info)) return process != null;
            }
            catch (System.ComponentModel.Win32Exception) { return false; }
        }

        public void WriteText(string path, string text)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path));
            string temp = path + ".twmac-tmp";
            File.WriteAllText(temp, text, new UTF8Encoding(false));
            if (File.Exists(path)) File.Replace(temp, path, null);
            else File.Move(temp, path);
        }

        public void MoveAside(string path, string backupPath)
        {
            if (File.Exists(backupPath)) File.Delete(backupPath);
            File.Move(path, backupPath);
        }

        public void SetRunValue(string name, string command)
        {
            using (RegistryKey key = Registry.CurrentUser.CreateSubKey(RunKey))
            {
                key.SetValue(name, command, RegistryValueKind.String);
            }
        }

        public void RemoveRunValue(string name)
        {
            using (RegistryKey key = Registry.CurrentUser.OpenSubKey(RunKey, true))
            {
                if (key != null) key.DeleteValue(name, false);
            }
        }

        public string HttpGetDirect(string url)
        {
            HttpWebRequest request = (HttpWebRequest)WebRequest.Create(url);
            request.Proxy = null; // 要看虛擬網卡實際把連線帶到哪，不可走系統代理
            request.KeepAlive = false;
            Prepare(request, 8000);
            return Send(request);
        }

        public string HttpPostJson(string url, string body)
        {
            try
            {
                HttpWebRequest request = (HttpWebRequest)WebRequest.Create(url);
                request.Method = "POST";
                request.ContentType = "application/json";
                Prepare(request, 15000);
                byte[] data = Encoding.UTF8.GetBytes(body);
                using (Stream stream = request.GetRequestStream()) stream.Write(data, 0, data.Length);
                return Send(request);
            }
            catch (WebException) { return null; }
            catch (IOException) { return null; }
        }

        public bool LocalInstanceReady(int port, string token)
        {
            HttpWebRequest request = (HttpWebRequest)WebRequest.Create(
                "http://127.0.0.1:" + port.ToString(System.Globalization.CultureInfo.InvariantCulture) +
                "/commands/visible");
            request.Proxy = null;
            request.KeepAlive = false;
            try { request.Headers.Add("x-instance-token", token); }
            catch (ArgumentException) { return false; }
            Prepare(request, 3000);
            return Send(request) != null;
        }

        // 要在寫出內容之前呼叫：開始送之後再改 ReadWriteTimeout，.NET 會丟 InvalidOperationException。
        private static void Prepare(HttpWebRequest request, int timeoutMs)
        {
            request.Timeout = timeoutMs;
            request.ReadWriteTimeout = timeoutMs;
            request.AllowAutoRedirect = false; // 不跟著轉址走
        }

        // 只有 200 回內容；其他一律 null。
        private static string Send(HttpWebRequest request)
        {
            try
            {
                using (HttpWebResponse response = (HttpWebResponse)request.GetResponse())
                {
                    if (response.StatusCode != HttpStatusCode.OK) return null;
                    using (StreamReader reader = new StreamReader(response.GetResponseStream(), Encoding.UTF8))
                    {
                        char[] buffer = new char[4096];
                        int count = reader.ReadBlock(buffer, 0, buffer.Length);
                        return new string(buffer, 0, count);
                    }
                }
            }
            catch (WebException) { return null; }
            catch (IOException) { return null; }
        }

        public IElevatedSession StartElevated(string mode)
        {
            return ElevatedSession.Start(mode, CodeSourcePath);
        }

        public void Log(string code)
        {
            SetupLog.Write(Layout.SetupLog, code);
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct OsVersionInfo
        {
            public int Size;
            public int Major;
            public int Minor;
            public int Build;
            public int Platform;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
            public string ServicePack;
        }

        [DllImport("ntdll.dll")]
        private static extern int RtlGetVersion(ref OsVersionInfo info);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool IsWow64Process2(IntPtr process, out ushort processMachine, out ushort nativeMachine);

        [DllImport("advapi32.dll", SetLastError = true)]
        private static extern bool GetTokenInformation(IntPtr token, int informationClass, out int information,
            int length, out int returnLength);
    }
}
