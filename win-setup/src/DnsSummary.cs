using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;
using Twmac.NetGuard;

namespace Twmac.WinSetup
{
    // 給客服的去識別化摘要（簡體、全形標點）：不含檔案路徑、IP、網址、使用者名稱與例外訊息。
    internal static class DnsSummary
    {
        public static string Build(ISystem system, DnsResult result, string clashExe, List<string> fixes)
        {
            StringBuilder sb = new StringBuilder();
            sb.Append("TWMac DNS 检查结果\n");
            sb.Append("时间：").Append(TimeText(system)).Append('\n');
            sb.Append("系统：").Append(WindowsLabel()).Append('\n');
            sb.Append("Clash：").Append(ClashText(system, clashExe)).Append('\n');
            sb.Append("守护：").Append(GuardText(system)).Append('\n');
            sb.Append("1 Clash 运行：").Append(OnOff(result.Marks[(int)DnsItem.Clash])).Append('\n');
            sb.Append("2 虚拟网卡：").Append(OnOff(result.Marks[(int)DnsItem.Tun])).Append('\n');
            sb.Append("3 严格路由：").Append(OnOff(result.Marks[(int)DnsItem.StrictRoute])).Append('\n');
            sb.Append("4 IPv6 关闭：").Append(OnOff(result.Marks[(int)DnsItem.Ipv6])).Append('\n');
            sb.Append("5 没有从旁边漏出去：").Append(OnOff(result.Marks[(int)DnsItem.Bypass])).Append('\n');
            sb.Append("6 占用 DNS 的程序：").Append(OccupierText(result.OccupiedBy)).Append('\n');
            sb.Append("7 实测查询：").Append(OnOff(result.Marks[(int)DnsItem.Query])).Append('\n');
            sb.Append("已经做的修复：").Append(FixesText(fixes)).Append('\n');
            sb.Append("故障代号：").Append(result.ShortCode ?? "").Append('\n');
            return sb.ToString();
        }

        private static string TimeText(ISystem system)
        {
            try
            {
                return system.UtcNow.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);
            }
            catch { return "-"; }
        }

        private static string WindowsLabel()
        {
            try
            {
                Version v = Environment.OSVersion.Version;
                if (v == null) return "Windows";
                if (v.Major == 10 && v.Build >= 22000)
                    return "Windows 11 (" + v.Build.ToString(CultureInfo.InvariantCulture) + ")";
                if (v.Major == 10)
                    return "Windows 10 (" + v.Build.ToString(CultureInfo.InvariantCulture) + ")";
                return "Windows " + v.Major.ToString(CultureInfo.InvariantCulture) + "." +
                    v.Minor.ToString(CultureInfo.InvariantCulture) + " (" +
                    v.Build.ToString(CultureInfo.InvariantCulture) + ")";
            }
            catch { return "Windows"; }
        }

        private static string ClashText(ISystem system, string clashExe)
        {
            if (clashExe == null) return "未安装，没有运行";
            string version = "未知";
            try
            {
                string v = system.ClashVersion(clashExe);
                if (!string.IsNullOrEmpty(v) && v.Trim().Length > 0) version = CleanVersion(v.Trim());
            }
            catch { }
            bool running = false;
            try { running = system.ProcessRunning("clash-verge"); }
            catch { }
            return version + (running ? "，正在运行" : "，没有运行");
        }

        private static string CleanVersion(string text)
        {
            StringBuilder sb = new StringBuilder();
            foreach (char c in text)
            {
                if (char.IsLetterOrDigit(c) || c == '.' || c == '-' || c == '_') sb.Append(c);
            }
            return sb.Length == 0 ? "未知" : sb.ToString();
        }

        private static string GuardText(ISystem system)
        {
            bool installed = false;
            try { installed = ClashDetect.GuardPresent(system); }
            catch { }
            if (!installed) return "没有安装";
            bool blocking = true;
            try
            {
                Dictionary<string, object> config =
                    Json.TryObject(system.ReadText(system.Layout.GuardConfigFile) ?? string.Empty);
                object enabled;
                blocking = config == null || !config.TryGetValue("enabled", out enabled) || !false.Equals(enabled);
            }
            catch { blocking = true; }
            return blocking ? "已安装，保护中" : "已安装，未保护";
        }

        private static string OnOff(DnsMark mark)
        {
            return mark == DnsMark.Good ? "好" : "不好";
        }

        private static string OccupierText(string value)
        {
            if (value == null) return "没有";
            if (value.Length == 0) return "不清楚";
            return value;
        }

        private static string FixesText(List<string> fixes)
        {
            if (fixes == null || fixes.Count == 0) return "没有";
            return string.Join("、", fixes.ToArray());
        }
    }
}
