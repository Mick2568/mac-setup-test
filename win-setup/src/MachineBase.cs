using System;
using System.Diagnostics;
using System.IO;
using System.Net.NetworkInformation;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using Microsoft.Win32;

namespace Twmac.WinSetup
{
    // 兩種權限的行程都用得到的讀取動作。
    internal abstract class MachineBase : IMachine
    {
        private const string UninstallKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\";
        private Layout _layout;

        public Layout Layout
        {
            get
            {
                if (_layout == null) _layout = new Layout(
                    Folder(Environment.SpecialFolder.ApplicationData),
                    Folder(Environment.SpecialFolder.LocalApplicationData),
                    Folder(Environment.SpecialFolder.UserProfile),
                    ProgramFilesDir(),
                    Folder(Environment.SpecialFolder.ProgramFilesX86),
                    Folder(Environment.SpecialFolder.CommonApplicationData));
                return _layout;
            }
        }

        private static string Folder(Environment.SpecialFolder folder)
        {
            return Environment.GetFolderPath(folder);
        }

        // 64 位元行程拿到的就是 C:\Program Files。
        private static string ProgramFilesDir()
        {
            return Folder(Environment.SpecialFolder.ProgramFiles);
        }

        public bool UninstallEntryExists(string name)
        {
            return KeyExists(RegistryHive.LocalMachine, RegistryView.Registry64, UninstallKey + name) ||
                KeyExists(RegistryHive.LocalMachine, RegistryView.Registry32, UninstallKey + name) ||
                KeyExists(RegistryHive.CurrentUser, RegistryView.Default, UninstallKey + name);
        }

        public bool ServiceExists(string name)
        {
            return KeyExists(RegistryHive.LocalMachine, RegistryView.Registry64,
                @"SYSTEM\CurrentControlSet\Services\" + name);
        }

        private static bool KeyExists(RegistryHive hive, RegistryView view, string path)
        {
            try
            {
                using (RegistryKey root = RegistryKey.OpenBaseKey(hive, view))
                using (RegistryKey key = root.OpenSubKey(path))
                {
                    return key != null;
                }
            }
            catch (System.Security.SecurityException) { return true; } // 讀不到就當作有
        }

        public bool FileExists(string path) { return File.Exists(path); }

        public bool DirectoryHasContent(string path)
        {
            try
            {
                return Directory.Exists(path) && Directory.GetFileSystemEntries(path).Length > 0;
            }
            catch (UnauthorizedAccessException) { return true; }
            catch (IOException) { return true; }
        }

        public string FileSha256(string path)
        {
            try
            {
                using (FileStream stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read))
                {
                    return Sha256(stream);
                }
            }
            catch (IOException) { return null; }
            catch (UnauthorizedAccessException) { return null; }
        }

        public static string Sha256(Stream stream)
        {
            using (SHA256 sha = SHA256.Create())
            {
                return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", string.Empty).ToLowerInvariant();
            }
        }

        public string ReadText(string path)
        {
            try
            {
                if (!File.Exists(path)) return null;
                // Clash 可能正開著檔案，允許共用讀寫。
                using (FileStream stream = new FileStream(path, FileMode.Open, FileAccess.Read,
                    FileShare.ReadWrite | FileShare.Delete))
                using (StreamReader reader = new StreamReader(stream, Encoding.UTF8))
                {
                    return reader.ReadToEnd();
                }
            }
            catch (IOException) { return null; }
            catch (UnauthorizedAccessException) { return null; }
        }

        public bool ProcessRunning(string name)
        {
            Process[] found = Process.GetProcessesByName(name);
            foreach (Process process in found) process.Dispose();
            return found.Length > 0;
        }

        public virtual void StopProcess(string name)
        {
            foreach (Process process in Process.GetProcessesByName(name))
            {
                using (process)
                {
                    try
                    {
                        if (!MayStop(process)) continue;
                        process.Kill();
                        process.WaitForExit(5000);
                    }
                    catch (System.ComponentModel.Win32Exception) { }
                    catch (InvalidOperationException) { }
                }
            }
        }

        protected virtual bool MayStop(Process process) { return true; }

        public bool HasTunAdapter()
        {
            foreach (NetworkInterface adapter in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (IsTunAdapter(adapter.Name, adapter.Description) &&
                    adapter.OperationalStatus == OperationalStatus.Up) return true;
            }
            return false;
        }

        // mihomo 在 Windows 的虛擬網卡名稱是 Mihomo（描述 Meta Tunnel）。
        public static bool IsTunAdapter(string name, string description)
        {
            string text = name + "|" + description;
            return text.IndexOf("Mihomo", StringComparison.OrdinalIgnoreCase) >= 0 ||
                text.IndexOf("Meta Tunnel", StringComparison.OrdinalIgnoreCase) >= 0 ||
                text.IndexOf("Clash", StringComparison.OrdinalIgnoreCase) >= 0;
        }

        public DateTime UtcNow { get { return DateTime.UtcNow; } }

        public void Sleep(int milliseconds) { Thread.Sleep(milliseconds); }
    }
}
