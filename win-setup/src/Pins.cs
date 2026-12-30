using System.Collections.Generic;

namespace Twmac.WinSetup
{
    // 版本、指紋與網址只在這裡定義；build.ps1 也從這個檔讀指紋。
    internal static class Pins
    {
        public const string ClashSetupFile = "Clash.Verge_2.6.0_x64-setup.exe";
        public const string ClashSetupUrl =
            "https://github.com/clash-verge-rev/clash-verge-rev/releases/download/v2.6.0/Clash.Verge_2.6.0_x64-setup.exe";
        // GitHub v2.6.0 發布頁公布的 digest。
        public const string ClashSetupSha256 = "11c0acb973993910d49c85a6f8d3039372f4c88ddb64417005afc056656e93c0";
        public const string GuardSha256 = "e51b7362519354311192614950bb02153d6abd36fe82fd31b6a82cd2ef8088b8";

        // 微軟 VC++ 執行元件（14.44.35211）原檔；aka.ms 短網址會換版本，這裡釘固定網址。
        public const string VcRedistFile = "VC_redist.x64.exe";
        public const string VcRedistUrl =
            "https://download.visualstudio.microsoft.com/download/pr/ced55bd0-7b56-4221-832d-ba87f2f40e8c/CC0FF0EB1DC3F5188AE6300FAEF32BF5BEEBA4BDD6E8E445A9184072096B713B/VC_redist.x64.exe";
        public const string VcRedistSha256 = "cc0ff0eb1dc3f5188ae6300faef32bf5beeba4bdd6e8e445a9184072096b713b";

        public const string ClashSetupResource = "Twmac.WinSetup.clash-setup.exe";
        public const string GuardResource = "Twmac.WinSetup.netguard.exe";
        public const string VcRedistResource = "Twmac.WinSetup.vcredist.exe";
        public const string LicenseResource = "Twmac.WinSetup.gpl-3.0.txt";
        public const string SourceResource = "Twmac.WinSetup.source.txt";

        public const string MainExe = "clash-verge.exe";
        public const string ServiceInstallerExe = @"resources\clash-verge-service-install.exe";
        public const string ServiceExe = @"resources\clash-verge-service.exe";
        public const string CoreExe = "verge-mihomo.exe";
        public const string CoreAlphaExe = "verge-mihomo-alpha.exe";

        // 上面那個官方安裝檔裡面各檔案的指紋（由安裝檔位元組解出，未執行）。
        // 安裝後逐一比對，全部相符才算「剛裝的官方檔」，之後才交給服務安裝程式。
        public static readonly Dictionary<string, string> InstalledSha256 = new Dictionary<string, string>
        {
            { MainExe, "51be08ed605e6aa6844f514342d094ffef0753b9e3e8a26dc5428758b7033b8b" },
            { ServiceInstallerExe, "913f889640a12fc4c2e7649c8861a394ba7148bca73fde8cf51262b10cc2f62b" },
            { ServiceExe, "25790f77727c800a5b1311ca9fcbe45bf1bb06157d6108a8f7ffaab0416f5f6e" },
            { CoreExe, "ab30f18dbe4daa7923ce119287e6493c190a63eb18ca12ecbc00ab2549ae7a89" },
            { CoreAlphaExe, "b5e7a3377759692cb00e5649a5ff57c1e4d84e73ea701c8d5b6e7d452a069851" }
        };

        public const string SubscriptionHost = "sub.stonebridgecargo.com";
        public const string ClaimUrl = "https://my.twmac.cc/setup/claim";
        public const string WhereUrl = "https://my.twmac.cc/setup/where";

        // 官方 installer.nsi 判斷「缺元件」看的登錄位置。
        public const string VcRuntimeKey = @"SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64";
        public const string WebView2Key =
            @"SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}";

        public const string GuardServiceName = "TwmacNetGuard"; // net-guard 的 Paths.ServiceName
        public const string ProfileListKey = @"SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList";
        public const string ClashServiceName = "clash_verge_service";
        public const string ClashAppId = "io.github.clash-verge-rev.clash-verge-rev";
        public const string RunValueName = "Clash Verge Auto Launch";
    }
}
