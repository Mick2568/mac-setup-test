using System.IO;

namespace Twmac.WinSetup
{
    // 所有路徑都由幾個基底資料夾組出來，測試時給假的基底。
    internal sealed class Layout
    {
        public readonly string AppData;
        public readonly string LocalAppData;
        public readonly string UserProfile;
        public readonly string ProgramFiles;
        public readonly string ProgramFilesX86;

        public readonly string ProgramData;

        public Layout(string appData, string localAppData, string userProfile,
            string programFiles, string programFilesX86, string programData)
        {
            ProgramData = programData;
            AppData = appData;
            LocalAppData = localAppData;
            UserProfile = userProfile;
            ProgramFiles = programFiles;
            ProgramFilesX86 = programFilesX86;
        }

        // 同一台電腦上另一個使用者帳號的資料夾。
        public Layout ForProfile(string profile)
        {
            return new Layout(Path.Combine(profile, @"AppData\Roaming"), Path.Combine(profile, @"AppData\Local"),
                profile, ProgramFiles, ProgramFilesX86, ProgramData);
        }

        public string ClashDir { get { return Path.Combine(ProgramFiles, "Clash Verge"); } }
        public string ClashExe { get { return Path.Combine(ClashDir, Pins.MainExe); } }

        public string ClashData { get { return Path.Combine(AppData, Pins.ClashAppId); } }
        public string VergeYaml { get { return Path.Combine(ClashData, "verge.yaml"); } }
        public string ConfigYaml { get { return Path.Combine(ClashData, "config.yaml"); } }
        public string ClashVergeYaml { get { return Path.Combine(ClashData, "clash-verge.yaml"); } }
        public string ProfilesYaml { get { return Path.Combine(ClashData, "profiles.yaml"); } }
        public string ProfilesDir { get { return Path.Combine(ClashData, "profiles"); } }
        public string UserMarker { get { return Path.Combine(ClashData, "twmac-setup.marker"); } }
        public string InstanceRecord { get { return Path.Combine(ClashData, "singleton-instance.json"); } }

        // 只有管理員能寫；一般權限可讀。
        public string SetupRoot { get { return Path.Combine(ProgramFiles, "TWMac Setup"); } }
        public string StateFile { get { return Path.Combine(SetupRoot, "state.txt"); } }
        public string WorkRoot { get { return Path.Combine(SetupRoot, "work"); } }

        public string GuardDir { get { return Path.Combine(ProgramFiles, "TWMAC NetGuard"); } }
        public string GuardExe { get { return Path.Combine(GuardDir, "NetGuard.exe"); } }
        public string GuardUiExe { get { return Path.Combine(GuardDir, "NetGuardUI.exe"); } }

        public string GuardConfigFile { get { return Path.Combine(ProgramData, @"TWMAC NetGuard\config.json"); } }

        public string SetupLog { get { return Path.Combine(LocalAppData, @"TWMac Setup\setup.log"); } }
    }
}
