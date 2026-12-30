using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Security.AccessControl;
using System.Security.Principal;
using System.ServiceProcess;
using Microsoft.Win32;

namespace Twmac.WinSetup
{
    // 提升權限行程的實際系統呼叫。不寫任何使用者資料夾。
    internal sealed class RealAdminSystem : MachineBase, IAdminSystem
    {
        private readonly Process _parent;
        private PayloadStore _store;

        public RealAdminSystem(Process parent) { _parent = parent; }

        public bool HasVcRuntimeFiles()
        {
            return File.Exists(Path.Combine(Environment.SystemDirectory, "vcruntime140.dll")) &&
                File.Exists(Path.Combine(Environment.SystemDirectory, "msvcp140.dll"));
        }

        public bool HasVcRuntimeRecord()
        {
            return RegistryText(RegistryHive.LocalMachine, RegistryView.Registry64,
                Pins.VcRuntimeKey, "Installed") == "1";
        }

        // 和官方安裝檔看同兩個地方：本機（32 位元區）與目前帳號。
        public bool HasWebView2()
        {
            return RegistryText(RegistryHive.LocalMachine, RegistryView.Registry32, Pins.WebView2Key, "pv") != "" ||
                RegistryText(RegistryHive.CurrentUser, RegistryView.Default, Pins.WebView2Key, "pv") != "";
        }

        // 沒有或讀不到回空字串。
        private static string RegistryText(RegistryHive hive, RegistryView view, string path, string name)
        {
            try
            {
                using (RegistryKey root = RegistryKey.OpenBaseKey(hive, view))
                using (RegistryKey key = root.OpenSubKey(path))
                {
                    return key == null ? string.Empty : Convert.ToString(key.GetValue(name, string.Empty));
                }
            }
            catch (System.Security.SecurityException) { return string.Empty; }
        }

        public bool ServiceRunning(string name) { return ServiceIs(name, ServiceControllerStatus.Running); }

        public bool ServiceStopped(string name) { return ServiceIs(name, ServiceControllerStatus.Stopped); }

        private static bool ServiceIs(string name, ServiceControllerStatus status)
        {
            try
            {
                using (ServiceController service = new ServiceController(name)) return service.Status == status;
            }
            catch (InvalidOperationException) { return false; }
        }

        // 換另一個管理員帳號提升時，自己的資料夾不是客人的，所以每個帳號都看。
        public IList<Layout> UserLayouts()
        {
            List<Layout> layouts = new List<Layout> { Layout };
            using (RegistryKey root = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64))
            using (RegistryKey list = root.OpenSubKey(Pins.ProfileListKey))
            {
                foreach (string sid in list.GetSubKeyNames())
                {
                    // 只看人的帳號（本機、網域與 Microsoft Entra）。
                    if (!sid.StartsWith("S-1-5-21-", StringComparison.Ordinal) &&
                        !sid.StartsWith("S-1-12-1-", StringComparison.Ordinal)) continue;
                    string profile = RegistryText(RegistryHive.LocalMachine, RegistryView.Registry64,
                        Pins.ProfileListKey + "\\" + sid, "ProfileImagePath");
                    if (profile.Length > 0) layouts.Add(Layout.ForProfile(profile));
                }
            }
            return layouts;
        }

        public void WriteState(string state)
        {
            Directory.CreateDirectory(Layout.SetupRoot);
            File.WriteAllText(Layout.StateFile, state);
        }

        public void SaveLicenses()
        {
            Save(Pins.LicenseResource, "GPL-3.0.txt");
            Save(Pins.SourceResource, "SOURCE.txt");
        }

        private void Save(string resource, string name)
        {
            try
            {
                using (Stream source = Assembly.GetExecutingAssembly().GetManifestResourceStream(resource))
                {
                    if (source == null) return;
                    using (FileStream target = File.Create(Path.Combine(Layout.SetupRoot, name)))
                    {
                        source.CopyTo(target);
                    }
                }
            }
            catch (IOException) { } // 授權文字寫不進去不影響安裝
            catch (UnauthorizedAccessException) { }
        }

        private PayloadStore Store()
        {
            if (_store == null)
            {
                PayloadStore.DeleteDirectory(Layout.WorkRoot); // 清掉上次沒刪乾淨的
                Directory.CreateDirectory(Layout.SetupRoot);
                _store = new PayloadStore(Path.Combine(Layout.WorkRoot, ClashSettings.RandomHex(8)),
                    AdminOnly());
            }
            return _store;
        }

        // 不繼承上層；只有系統與系統管理員能寫。
        private static DirectorySecurity AdminOnly()
        {
            DirectorySecurity security = new DirectorySecurity();
            security.SetAccessRuleProtection(true, false);
            SecurityIdentifier admins = new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null);
            security.SetOwner(admins);
            Grant(security, admins, FileSystemRights.FullControl);
            Grant(security, new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null), FileSystemRights.FullControl);
            Grant(security, new SecurityIdentifier(WellKnownSidType.BuiltinUsersSid, null),
                FileSystemRights.ReadAndExecute);
            return security;
        }

        private static void Grant(DirectorySecurity security, SecurityIdentifier who, FileSystemRights rights)
        {
            security.AddAccessRule(new FileSystemAccessRule(who, rights,
                InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit,
                PropagationFlags.None, AccessControlType.Allow));
        }

        public string ExtractVerified(Payload payload)
        {
            switch (payload)
            {
                case Payload.ClashSetup:
                    return Extract(Pins.ClashSetupResource, "clash-setup.exe", Pins.ClashSetupSha256);
                case Payload.VcRedist:
                    return Extract(Pins.VcRedistResource, "vc_redist.x64.exe", Pins.VcRedistSha256);
                default:
                    return Extract(Pins.GuardResource, "TWMac-NetGuard.exe", Pins.GuardSha256);
            }
        }

        private string Extract(string resource, string name, string sha256)
        {
            using (Stream source = Assembly.GetExecutingAssembly().GetManifestResourceStream(resource))
            {
                return Store().Extract(source, name, sha256);
            }
        }

        public string WorkFile(string name) { return Store().PathOf(name); }

        public int Run(string exe, string arguments, int timeoutMs)
        {
            return ProcessRunner.Run(exe, arguments, TempDirectory(), timeoutMs);
        }

        // 受保護資料夾建不出來時，收尾用的系統指令（sc、ipconfig）仍要能執行。
        private string TempDirectory()
        {
            try { return Path.GetDirectoryName(Store().PathOf("x")); }
            catch (IOException) { return Environment.SystemDirectory; }
            catch (UnauthorizedAccessException) { return Environment.SystemDirectory; }
        }

        public bool ParentAlive() { return !_parent.HasExited; }

        public void Cleanup()
        {
            if (_store != null) _store.Delete();
            _store = null;
        }
    }
}
