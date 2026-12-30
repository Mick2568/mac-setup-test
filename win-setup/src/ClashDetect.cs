using System;
using System.IO;

namespace Twmac.WinSetup
{
    internal enum InstalledClash { Missing, Official, Different }

    // 判斷這台電腦是不是已經有 Clash，以及是不是我們上次裝到一半。寧可當作「已有」。
    internal static class ClashDetect
    {
        public const string StateInstalling = "installing";
        public const string StateInstalled = "installed";
        public const string StateDone = "done";

        private static readonly string[] OurEntries = { "Clash Verge", "clash-verge" };
        private static readonly string[] OurProcesses =
            { "clash-verge", "Clash Verge", "verge-mihomo", "verge-mihomo-alpha" };

        // 別家用戶端的解除安裝名稱（FlClash 是 Inno Setup 的 AppId，有無大括號都看）。
        private static readonly string[] OtherEntries =
        {
            "Clash for Windows", "Mihomo Party", "mihomo-party", "Clash Nyanpasu", "FlClash",
            "728B3532-C74B-4870-9068-BE70FE12A3E6_is1", "{728B3532-C74B-4870-9068-BE70FE12A3E6}_is1"
        };
        private static readonly string[] OtherServices = { "FlClashHelperService", "nyanpasu-service" };
        private static readonly string[] OtherProcesses =
        {
            "Clash for Windows", "clash-win64", "clash-meta", "mihomo", "Mihomo Party", "FlClash",
            "FlClashCore", "FlClashHelperService", "Clash Nyanpasu", "clash-nyanpasu", "nyanpasu-service"
        };

        public static string ReadState(IMachine machine, Layout layout)
        {
            string text = machine.ReadText(layout.StateFile);
            return text == null ? null : text.Trim();
        }

        public static bool OursUnfinished(string state)
        {
            return state == StateInstalling || state == StateInstalled;
        }

        // 整台電腦層級的痕跡；提升行程也用這個再查一次。
        public static bool MachineHasClash(IMachine machine, Layout layout)
        {
            return HasRegistration(machine, layout) || OtherOnMachine(machine, layout) ||
                machine.FileExists(layout.ClashExe) || machine.DirectoryHasContent(layout.ClashDir);
        }

        // 別人裝的 Verge 會留下的登記（我們自己裝完也有）。
        private static bool HasRegistration(IMachine machine, Layout layout)
        {
            return Array.Exists(OurEntries, machine.UninstallEntryExists) ||
                machine.ServiceExists(Pins.ClashServiceName) ||
                machine.DirectoryHasContent(Path.Combine(layout.ProgramFilesX86, "Clash Verge"));
        }

        private static bool OtherOnMachine(IMachine machine, Layout layout)
        {
            return Array.Exists(OtherEntries, machine.UninstallEntryExists) ||
                Array.Exists(OtherServices, machine.ServiceExists) ||
                Array.Exists(OtherProcesses, machine.ProcessRunning) ||
                machine.DirectoryHasContent(Path.Combine(layout.ProgramFiles, "FlClash")) ||
                machine.DirectoryHasContent(Path.Combine(layout.ProgramFiles, "Clash Nyanpasu"));
        }

        // 別的 Clash 用戶端或舊版：不管是不是半成品都不動。
        private static bool HasOtherClient(IMachine machine, Layout layout)
        {
            if (OtherOnMachine(machine, layout)) return true;
            string[] dirs =
            {
                Path.Combine(layout.AppData, "io.github.clash-verge.clash-verge"),
                Path.Combine(layout.AppData, "clash_win"),
                Path.Combine(layout.AppData, "mihomo-party"),
                Path.Combine(layout.AppData, @"com.follow\clash"),          // FlClash
                Path.Combine(layout.LocalAppData, @"com.follow\clash"),
                Path.Combine(layout.AppData, "Clash Nyanpasu"),
                Path.Combine(layout.LocalAppData, "Clash Nyanpasu"),
                Path.Combine(layout.AppData, "clash-nyanpasu"),
                Path.Combine(layout.LocalAppData, "clash-nyanpasu"),
                Path.Combine(layout.UserProfile, @".config\clash"),
                Path.Combine(layout.UserProfile, @".config\clash-verge"),
                Path.Combine(layout.LocalAppData, "Clash Verge"),
                Path.Combine(layout.LocalAppData, @"Programs\Clash for Windows")
            };
            return Array.Exists(dirs, machine.DirectoryHasContent);
        }

        // 半成品紀錄還算不算數；介面與提升行程都用（提升行程對每個帳號各查一次）。
        public static bool StillOurs(IMachine machine, Layout layout, string state)
        {
            if (HasOtherClient(machine, layout)) return false;
            // 裝到一半時我們還沒寫過任何 Clash 設定，有設定就是客人的。
            if (state == StateInstalling && HasUserSettings(machine, layout)) return false;
            InstalledClash installed = CheckInstalled(machine, layout);
            // 官方位置沒有 Clash 卻有安裝登記或服務：客人裝在別的地方。
            if (installed == InstalledClash.Missing) return !HasRegistration(machine, layout);
            return installed == InstalledClash.Official;
        }

        public static bool GuardPresent(IMachine machine)
        {
            return machine.FileExists(machine.Layout.GuardExe) || machine.ServiceExists(Pins.GuardServiceName);
        }

        public static bool HasUserSettings(IMachine machine, Layout layout)
        {
            return machine.FileExists(layout.VergeYaml) || machine.FileExists(layout.ConfigYaml) ||
                machine.FileExists(layout.ProfilesYaml) || machine.DirectoryHasContent(layout.ProfilesDir);
        }

        public static InstalledClash CheckInstalled(IMachine machine, Layout layout)
        {
            if (!machine.FileExists(layout.ClashExe)) return InstalledClash.Missing;
            foreach (var pair in Pins.InstalledSha256)
            {
                if (machine.FileSha256(Path.Combine(layout.ClashDir, pair.Key)) != pair.Value)
                    return InstalledClash.Different;
            }
            return InstalledClash.Official;
        }

        public static InspectResult Inspect(ISystem system)
        {
            string unsupported = system.UnsupportedSystem();
            if (unsupported != null) return new InspectResult(MachineStatus.Unsupported, false, unsupported);
            Layout layout = system.Layout;
            InspectResult has = new InspectResult(MachineStatus.HasClash, false);
            if (HasOtherClient(system, layout)) return has;

            string state = ReadState(system, layout);
            if (OursUnfinished(state)) return InspectUnfinished(system, state) ? Resume() : has;

            // 沒有我們的半成品紀錄：任何痕跡都算客人原有的。
            if (MachineHasClash(system, layout) || HasUserSettings(system, layout)) return has;
            if (Array.Exists(OurProcesses, system.ProcessRunning)) return has;
            return new InspectResult(MachineStatus.CanInstall, false);
        }

        private static InspectResult Resume()
        {
            return new InspectResult(MachineStatus.CanInstall, true);
        }

        private static bool InspectUnfinished(ISystem system, string state)
        {
            Layout layout = system.Layout;
            if (!StillOurs(system, layout, state)) return false;
            // 有設定檔但沒有我們的記號：不是我們寫的。
            if (HasUserSettings(system, layout) && !system.FileExists(layout.UserMarker)) return false;
            return !ClashProfiles.Parse(system.ReadText(layout.ProfilesYaml)).HasForeign;
        }
    }
}
