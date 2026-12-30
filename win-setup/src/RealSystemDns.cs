using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security;
using System.Text;
using System.Threading;
using Microsoft.Win32;

namespace Twmac.WinSetup
{
    // 一般權限的 DNS 檢查與修復系統動作（RealSystem 是 partial，只由這裡補新動作）。
    internal sealed partial class RealSystem
    {
        // ---------- 找 Clash Verge ----------

        public string FindClashExe()
        {
            string registered = FindRegisteredClashExe();
            if (registered != null) return registered;
            string running = FindRunningClashExe();
            if (running != null) return running;
            try
            {
                if (File.Exists(Layout.ClashExe)) return Layout.ClashExe;
            }
            catch { }
            return null;
        }

        private static string FindRegisteredClashExe()
        {
            string sub = @"Software\Microsoft\Windows\CurrentVersion\Uninstall";
            RegistryHive[] hives = { RegistryHive.LocalMachine, RegistryHive.CurrentUser };
            foreach (RegistryHive hive in hives)
            {
                RegistryView[] views = hive == RegistryHive.LocalMachine
                    ? new[] { RegistryView.Registry64, RegistryView.Registry32 }
                    : new[] { RegistryView.Default };
                foreach (RegistryView view in views)
                {
                    try
                    {
                        using (RegistryKey baseKey = RegistryKey.OpenBaseKey(hive, view))
                        using (RegistryKey root = baseKey.OpenSubKey(sub))
                        {
                            if (root == null) continue;
                            foreach (string name in root.GetSubKeyNames())
                            {
                                using (RegistryKey entry = root.OpenSubKey(name))
                                {
                                    if (entry == null) continue;
                                    string display = ValueText(entry.GetValue("DisplayName"));
                                    if (display.IndexOf("Clash Verge", StringComparison.OrdinalIgnoreCase) < 0) continue;
                                    if (display.IndexOf("Service", StringComparison.OrdinalIgnoreCase) >= 0) continue;
                                    string exe = ExeFromEntry(entry);
                                    if (exe != null) return exe;
                                }
                            }
                        }
                    }
                    catch (SecurityException) { }
                    catch (UnauthorizedAccessException) { }
                    catch (IOException) { }
                }
            }
            return null;
        }

        private static string ExeFromEntry(RegistryKey entry)
        {
            string location = CleanPath(ValueText(entry.GetValue("InstallLocation")));
            string fromLocation = ExeFromLocation(location);
            if (fromLocation != null) return fromLocation;
            string icon = CleanIconPath(ValueText(entry.GetValue("DisplayIcon")));
            if (IsExistingExe(icon)) return icon;
            string fromIcon = ExeFromLocation(icon);
            if (fromIcon != null) return fromIcon;
            string uninstall = CleanPath(FirstToken(ValueText(entry.GetValue("UninstallString"))));
            if (IsExistingExe(uninstall)) return uninstall;
            return ExeFromLocation(uninstall);
        }

        private static string ExeFromLocation(string path)
        {
            if (string.IsNullOrEmpty(path)) return null;
            if (IsExistingExe(path)) return path;
            try
            {
                if (Directory.Exists(path) || path.IndexOf(Path.DirectorySeparatorChar) >= 0)
                {
                    string candidate = Path.Combine(path, Pins.MainExe);
                    if (IsExistingExe(candidate)) return candidate;
                }
            }
            catch (ArgumentException) { }
            return null;
        }

        private static bool IsExistingExe(string path)
        {
            if (string.IsNullOrEmpty(path)) return false;
            // 只認 Clash Verge 本體，不可把同資料夾的解除安裝程式當成它打開。
            try
            {
                return File.Exists(path) &&
                    string.Equals(Path.GetFileName(path), Pins.MainExe, StringComparison.OrdinalIgnoreCase);
            }
            catch { return false; }
        }

        private static string CleanPath(string text)
        {
            if (text == null) return null;
            string t = text.Trim();
            if (t.StartsWith("\"", StringComparison.Ordinal)) return FirstToken(t);
            return t;
        }

        private static string CleanIconPath(string text)
        {
            if (text == null) return null;
            string t = FirstToken(text.Trim());
            int comma = t.LastIndexOf(',');
            if (comma > 0)
            {
                int index;
                if (int.TryParse(t.Substring(comma + 1), NumberStyles.Integer,
                    CultureInfo.InvariantCulture, out index)) t = t.Substring(0, comma);
            }
            return t.Trim().Trim('"');
        }

        private static string FirstToken(string text)
        {
            if (text == null) return null;
            string t = text.Trim();
            if (t.StartsWith("\"", StringComparison.Ordinal))
            {
                int end = t.IndexOf('"', 1);
                return end > 0 ? t.Substring(1, end - 1) : t.Trim('"');
            }
            int space = t.IndexOf(' ');
            return space > 0 ? t.Substring(0, space) : t;
        }

        private static string FindRunningClashExe()
        {
            try
            {
                foreach (Process process in Process.GetProcessesByName("clash-verge"))
                {
                    using (process)
                    {
                        try
                        {
                            string file = process.MainModule.FileName;
                            if (IsExistingExe(file)) return file;
                        }
                        catch (Win32Exception) { }
                        catch (InvalidOperationException) { }
                        catch (NotSupportedException) { }
                    }
                }
            }
            catch (Win32Exception) { }
            catch (InvalidOperationException) { }
            return null;
        }

        public string ClashVersion(string exePath)
        {
            try
            {
                if (!IsExistingExe(exePath)) return "";
                FileVersionInfo info = FileVersionInfo.GetVersionInfo(exePath);
                string version = info.ProductVersion;
                if (string.IsNullOrEmpty(version)) version = info.FileVersion;
                return version == null ? "" : version.Trim();
            }
            catch { return ""; }
        }

        // ---------- 系統方式查網址（有時限） ----------

        public string[] ResolveHost(string host, int timeoutMs)
        {
            if (string.IsNullOrEmpty(host) || timeoutMs <= 0) return new string[0];
            string[] answer = new string[0];
            ManualResetEvent finished = new ManualResetEvent(false);
            ThreadPool.QueueUserWorkItem(delegate
            {
                try
                {
                    IPAddress[] found = Dns.GetHostAddresses(host);
                    List<string> list = new List<string>();
                    foreach (IPAddress ip in found)
                    {
                        if (ip.AddressFamily == AddressFamily.InterNetwork) list.Add(ip.ToString());
                    }
                    answer = list.ToArray();
                }
                catch { }
                finally
                {
                    try { finished.Set(); }
                    catch (ObjectDisposedException) { }
                }
            });
            bool ok = finished.WaitOne(timeoutMs);
            finished.Close();
            return ok ? answer : new string[0];
        }

        // ---------- 旁路實測 ----------

        private struct ProbeTarget
        {
            public IPAddress Source;
            public IPAddress Dns;
        }

        public bool IsDnsBypassLeaking()
        {
            List<ProbeTarget> targets = BuildProbeTargets();
            if (targets.Count == 0) return false;
            int leak = 0;
            List<Thread> threads = new List<Thread>();
            foreach (ProbeTarget target in targets)
            {
                ProbeTarget current = target;
                Thread thread = new Thread(delegate()
                {
                    if (Probe(current)) Interlocked.Exchange(ref leak, 1);
                });
                thread.IsBackground = true;
                threads.Add(thread);
                thread.Start();
            }
            DateTime deadline = DateTime.UtcNow.AddMilliseconds(4500);
            foreach (Thread thread in threads)
            {
                int remain = (int)(deadline - DateTime.UtcNow).TotalMilliseconds;
                if (remain <= 0) break;
                try { thread.Join(remain); }
                catch { }
            }
            return Interlocked.CompareExchange(ref leak, 0, 0) != 0;
        }

        private static List<ProbeTarget> BuildProbeTargets()
        {
            List<ProbeTarget> targets = new List<ProbeTarget>();
            try
            {
                foreach (NetworkInterface adapter in NetworkInterface.GetAllNetworkInterfaces())
                {
                    IPInterfaceProperties properties;
                    try { properties = adapter.GetIPProperties(); }
                    catch { continue; }
                    bool gateway = HasGateway(properties);
                    if (!DnsProbe.IsPhysicalAdapter(adapter.NetworkInterfaceType, adapter.OperationalStatus,
                        adapter.Name, adapter.Description, gateway)) continue;
                    IPAddress source = null;
                    foreach (UnicastIPAddressInformation uni in properties.UnicastAddresses)
                    {
                        if (uni.Address.AddressFamily == AddressFamily.InterNetwork &&
                            !IPAddress.IsLoopback(uni.Address))
                        {
                            source = uni.Address;
                            break;
                        }
                    }
                    if (source == null) continue;
                    List<IPAddress> servers = new List<IPAddress>();
                    foreach (IPAddress dns in properties.DnsAddresses)
                    {
                        if (dns.AddressFamily == AddressFamily.InterNetwork) servers.Add(dns);
                    }
                    // 能上網但只給 IPv6 DNS 的線路：改問公開 DNS，不可沒問就當作沒漏。
                    if (servers.Count == 0 && gateway) servers.Add(IPAddress.Parse("223.5.5.5"));
                    foreach (IPAddress dns in servers)
                    {
                        ProbeTarget target = new ProbeTarget();
                        target.Source = source;
                        target.Dns = dns;
                        targets.Add(target);
                    }
                }
            }
            catch { }
            return targets;
        }

        private static bool HasGateway(IPInterfaceProperties properties)
        {
            foreach (GatewayIPAddressInformation item in properties.GatewayAddresses)
            {
                if (item.Address.AddressFamily == AddressFamily.InterNetwork) return true;
            }
            return false;
        }

        private static bool Probe(ProbeTarget target)
        {
            string host = DnsProbe.RandomHost();
            DateTime deadline = DateTime.UtcNow.AddMilliseconds(1500);
            try
            {
                using (Socket socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp))
                {
                    socket.Bind(new IPEndPoint(target.Source, 0));
                    for (int attempt = 0; attempt < 2; attempt++)
                    {
                        if (DateTime.UtcNow >= deadline) break;
                        ushort id = DnsProbe.RandomId();
                        byte[] query = DnsProbe.BuildDnsQuery(host, id);
                        if (query.Length == 0) continue;
                        try { socket.SendTo(query, new IPEndPoint(target.Dns, 53)); }
                        catch (SocketException) { continue; }
                        DateTime step = attempt == 0 ? DateTime.UtcNow.AddMilliseconds(700) : deadline;
                        if (step > deadline) step = deadline;
                        if (WaitResponse(socket, id, step)) return true;
                    }
                }
            }
            catch (SocketException) { }
            catch (ObjectDisposedException) { }
            catch (SecurityException) { }
            return false;
        }

        private static bool WaitResponse(Socket socket, ushort id, DateTime until)
        {
            byte[] buffer = new byte[512];
            while (true)
            {
                int remain = (int)(until - DateTime.UtcNow).TotalMilliseconds;
                if (remain <= 0) return false;
                try
                {
                    if (!socket.Poll(Math.Min(remain, 200) * 1000, SelectMode.SelectRead)) continue;
                    EndPoint from = new IPEndPoint(IPAddress.Any, 0);
                    int length = socket.ReceiveFrom(buffer, ref from);
                    if (DnsProbe.IsResponseFor(buffer, length, id)) return true;
                }
                catch (SocketException) { return false; }
                catch (ObjectDisposedException) { return false; }
            }
        }

        // ---------- 誰占用 DNS ----------

        public string FindDnsOccupier()
        {
            bool anyRule;
            bool tailscale;
            ReadPolicyRules(out anyRule, out tailscale);
            if (tailscale) return "Tailscale";
            string vpn = ConnectedVpnLabel();
            if (vpn != null) return vpn;
            if (anyRule) return "";
            return null;
        }

        private static void ReadPolicyRules(out bool anyRule, out bool tailscale)
        {
            anyRule = false;
            tailscale = false;
            string[] paths =
            {
                @"SYSTEM\CurrentControlSet\Services\Dnscache\Parameters\DnsPolicyConfig",
                @"SOFTWARE\Policies\Microsoft\Windows NT\DNSClient\DnsPolicyConfig"
            };
            RegistryView[] views = { RegistryView.Registry64, RegistryView.Registry32 };
            foreach (RegistryView view in views)
            {
                try
                {
                    using (RegistryKey baseKey = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, view))
                    {
                        foreach (string path in paths) ReadPolicyPath(baseKey, path, ref anyRule, ref tailscale);
                    }
                }
                catch (SecurityException) { }
                catch (UnauthorizedAccessException) { }
                catch (IOException) { }
            }
        }

        private static void ReadPolicyPath(RegistryKey baseKey, string path, ref bool anyRule, ref bool tailscale)
        {
            try
            {
                using (RegistryKey root = baseKey.OpenSubKey(path))
                {
                    if (root == null) return;
                    foreach (string name in root.GetSubKeyNames())
                    {
                        using (RegistryKey rule = root.OpenSubKey(name))
                        {
                            if (rule == null) continue;
                            string domains = ValueText(rule.GetValue("Name"));
                            if (!IsAllDomains(domains) && !IsAllDomains(name)) continue;
                            anyRule = true;
                            string servers = ValueText(rule.GetValue("GenericDNSServers"));
                            if (servers.Length == 0) servers = ValueText(rule.GetValue("DnsServers"));
                            if (servers.Length == 0) servers = ValueText(rule.GetValue("NameServers"));
                            if (HasToken(servers, "100.100.100.100")) tailscale = true;
                        }
                    }
                }
            }
            catch (SecurityException) { }
            catch (UnauthorizedAccessException) { }
            catch (IOException) { }
        }

        private static string ValueText(object value)
        {
            if (value == null) return "";
            string s = value as string;
            if (s != null) return s;
            string[] many = value as string[];
            if (many != null) return string.Join("\n", many);
            return Convert.ToString(value, CultureInfo.InvariantCulture) ?? "";
        }

        private static bool IsAllDomains(string text)
        {
            if (string.IsNullOrEmpty(text)) return false;
            string[] parts = text.Split('\n');
            foreach (string part in parts)
            {
                if (part.Trim() == ".") return true;
            }
            return false;
        }

        private static bool HasToken(string text, string token)
        {
            if (string.IsNullOrEmpty(text)) return false;
            string[] parts = text.Split(new[] { ' ', '\t', '\r', '\n', ',', ';' }, StringSplitOptions.RemoveEmptyEntries);
            foreach (string part in parts)
            {
                if (part.Trim() == token) return true;
            }
            return false;
        }

        private static string ConnectedVpnLabel()
        {
            try
            {
                foreach (NetworkInterface adapter in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (adapter.OperationalStatus != OperationalStatus.Up) continue;
                    if (adapter.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                    if (MachineBase.IsTunAdapter(adapter.Name, adapter.Description)) continue;
                    string label = DnsProbe.VpnLabel(adapter.Name, adapter.Description);
                    if (label != null) return label;
                }
            }
            catch { }
            return null;
        }

        // ---------- 關 Tailscale DNS 接管、清 DNS 暫存 ----------

        public bool StopTailscaleDns()
        {
            bool anyRule;
            bool hadTailscaleRule;
            ReadPolicyRules(out anyRule, out hadTailscaleRule);
            string cli = FindTailscaleCli();
            if (cli == null) return false;
            if (RunHidden(cli, "set --accept-dns=false", 10000) != 0) return false;
            if (!hadTailscaleRule) return true;
            for (int i = 0; i < 8; i++)
            {
                bool ignored;
                bool still;
                ReadPolicyRules(out ignored, out still);
                if (!still) return true;
                Thread.Sleep(500);
            }
            return false;
        }

        private string FindTailscaleCli()
        {
            try
            {
                string[] candidates =
                {
                    Path.Combine(Layout.ProgramFiles, @"Tailscale\tailscale.exe"),
                    Path.Combine(Layout.ProgramFilesX86, @"Tailscale\tailscale.exe"),
                    Path.Combine(Layout.LocalAppData, @"Tailscale\tailscale.exe")
                };
                foreach (string path in candidates)
                {
                    if (File.Exists(path)) return path;
                }
            }
            catch { }
            return null;
        }

        public void FlushDnsCache()
        {
            try
            {
                RunHidden(Path.Combine(Environment.SystemDirectory, "ipconfig.exe"), "/flushdns", 5000);
            }
            catch { }
        }

        private static int RunHidden(string exe, string arguments, int timeoutMs)
        {
            try
            {
                ProcessStartInfo info = new ProcessStartInfo(exe, arguments);
                info.UseShellExecute = false;
                info.CreateNoWindow = true;
                using (Process process = Process.Start(info))
                {
                    if (process == null) return -1;
                    if (process.WaitForExit(timeoutMs)) return process.ExitCode;
                    try { process.Kill(); }
                    catch { }
                    return -1;
                }
            }
            catch (Win32Exception) { return -1; }
            catch (InvalidOperationException) { return -1; }
            catch (IOException) { return -1; }
            catch (SecurityException) { return -1; }
        }

        // ---------- 備份與原樣讀寫設定檔 ----------

        public string BackupFile(string path)
        {
            try
            {
                if (!File.Exists(path)) return null;
                string dir = Path.GetDirectoryName(path);
                string file = Path.GetFileName(path);
                string stamp = DateTime.Now.ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture);
                for (int i = 0; i < 100; i++)
                {
                    string suffix = i == 0 ? "" : "-" + i.ToString(CultureInfo.InvariantCulture);
                    string backup = Path.Combine(dir, file + "." + stamp + suffix + ".bak");
                    if (File.Exists(backup)) continue;
                    File.Copy(path, backup, false);
                    return backup;
                }
                return null;
            }
            catch (IOException) { return null; }
            catch (UnauthorizedAccessException) { return null; }
            catch (ArgumentException) { return null; }
            catch (NotSupportedException) { return null; }
        }

        public string ReadTextExact(string path)
        {
            try
            {
                if (!File.Exists(path)) return null;
                byte[] data;
                using (FileStream stream = new FileStream(path, FileMode.Open, FileAccess.Read,
                    FileShare.ReadWrite | FileShare.Delete))
                {
                    data = new byte[stream.Length];
                    int read = 0;
                    while (read < data.Length)
                    {
                        int n = stream.Read(data, read, data.Length - read);
                        if (n <= 0) break;
                        read += n;
                    }
                    if (read != data.Length) Array.Resize(ref data, read);
                }
                bool bom = data.Length >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF;
                int offset = bom ? 3 : 0;
                string text;
                try { text = new UTF8Encoding(false, true).GetString(data, offset, data.Length - offset); }
                catch (DecoderFallbackException) { return null; }
                return bom ? "\uFEFF" + text : text;
            }
            catch (IOException) { return null; }
            catch (UnauthorizedAccessException) { return null; }
            catch (ArgumentException) { return null; }
        }

        public void WriteTextExact(string path, string text)
        {
            if (text == null) throw new ArgumentNullException("text");
            bool bom = text.Length > 0 && text[0] == '\uFEFF';
            string body = bom ? text.Substring(1) : text;
            string dir = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            string temp = path + ".twmac-tmp";
            try
            {
                byte[] bytes = new UTF8Encoding(false).GetBytes(body);
                using (FileStream stream = new FileStream(temp, FileMode.Create, FileAccess.Write, FileShare.None))
                {
                    if (bom)
                    {
                        stream.WriteByte(0xEF);
                        stream.WriteByte(0xBB);
                        stream.WriteByte(0xBF);
                    }
                    stream.Write(bytes, 0, bytes.Length);
                    stream.Flush(true);
                }
                if (File.Exists(path)) File.Replace(temp, path, null);
                else File.Move(temp, path);
            }
            catch
            {
                try { if (File.Exists(temp)) File.Delete(temp); }
                catch { }
                throw;
            }
        }
    }
}
