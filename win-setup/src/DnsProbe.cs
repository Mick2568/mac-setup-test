using System;
using System.Collections.Generic;
using System.Globalization;
using System.Net;
using System.Net.NetworkInformation;
using System.Text;

namespace Twmac.WinSetup
{
    // DNS 檢查用到的純計算：網卡分類、VPN 名稱、假 IP 範圍、UDP 查詢封包。
    internal static class DnsProbe
    {
        private static readonly string[] VirtualWords =
        {
            "loopback", "teredo", "isatap", "6to4", "npcap", "virtualbox host-only",
            "vmware network adapter vmnet"
        };

        // 已接上的實體網卡才做旁路實測；Clash、VPN、回送、通道類與常見虛擬交換器都排除。
        // 寬頻撥號與行動網路也是客人真正上網的線路。Hyper-V 網卡有閘道時（外部交換器）就是上網的那張，WSL 用的沒有閘道。
        public static bool IsPhysicalAdapter(NetworkInterfaceType type, OperationalStatus status,
            string name, string description, bool hasGateway)
        {
            if (status != OperationalStatus.Up) return false;
            if (type != NetworkInterfaceType.Ethernet && type != NetworkInterfaceType.Wireless80211 &&
                type != NetworkInterfaceType.Ppp && type != NetworkInterfaceType.Wwanpp &&
                type != NetworkInterfaceType.Wwanpp2) return false;
            if (string.IsNullOrEmpty(name)) name = "";
            if (string.IsNullOrEmpty(description)) description = "";
            if (MachineBase.IsTunAdapter(name, description)) return false;
            if (VpnLabel(name, description) != null) return false;
            string text = (name + "|" + description).ToLowerInvariant();
            if (!hasGateway && text.IndexOf("hyper-v virtual ethernet adapter", StringComparison.Ordinal) >= 0) return false;
            foreach (string word in VirtualWords)
            {
                if (text.IndexOf(word, StringComparison.Ordinal) >= 0) return false;
            }
            return true;
        }

        // 用網卡描述辨認常見 VPN，回固定名稱；不認得回 null（不把描述或 IP 帶出去）。
        public static string VpnLabel(string name, string description)
        {
            string text = ((name ?? "") + "|" + (description ?? "")).ToLowerInvariant();
            if (text.IndexOf("tailscale", StringComparison.Ordinal) >= 0) return "Tailscale";
            if (text.IndexOf("nordlynx", StringComparison.Ordinal) >= 0 ||
                text.IndexOf("nordvpn", StringComparison.Ordinal) >= 0) return "NordLynx";
            if (text.IndexOf("wireguard", StringComparison.Ordinal) >= 0) return "WireGuard";
            if (text.IndexOf("openvpn", StringComparison.Ordinal) >= 0 ||
                text.IndexOf("tap-windows", StringComparison.Ordinal) >= 0 ||
                text.IndexOf("tap-win32", StringComparison.Ordinal) >= 0 ||
                text.IndexOf("ovpn", StringComparison.Ordinal) >= 0) return "OpenVPN";
            if (text.IndexOf("zerotier", StringComparison.Ordinal) >= 0) return "ZeroTier";
            if (text.IndexOf("cisco", StringComparison.Ordinal) >= 0 ||
                text.IndexOf("anyconnect", StringComparison.Ordinal) >= 0) return "Cisco AnyConnect";
            if (text.IndexOf("fortinet", StringComparison.Ordinal) >= 0 ||
                text.IndexOf("fortissl", StringComparison.Ordinal) >= 0 ||
                text.IndexOf("forticlient", StringComparison.Ordinal) >= 0) return "Fortinet";
            if (text.IndexOf("cloudflare warp", StringComparison.Ordinal) >= 0 ||
                text.IndexOf("cflwarp", StringComparison.Ordinal) >= 0) return "Cloudflare WARP";
            if (text.IndexOf("protonvpn", StringComparison.Ordinal) >= 0 ||
                text.IndexOf("proton vpn", StringComparison.Ordinal) >= 0) return "ProtonVPN";
            if (text.IndexOf("expressvpn", StringComparison.Ordinal) >= 0) return "ExpressVPN";
            if (text.IndexOf("surfshark", StringComparison.Ordinal) >= 0) return "Surfshark";
            if (text.IndexOf("mullvad", StringComparison.Ordinal) >= 0) return "Mullvad";
            if (text.IndexOf("softether", StringComparison.Ordinal) >= 0) return "SoftEther VPN";
            return null;
        }

        // 198.18.0.0/15（規格第 7 項）。
        public static bool IsFakeIp(string address)
        {
            IPAddress ip;
            if (!IPAddress.TryParse(address ?? "", out ip)) return false;
            if (ip.AddressFamily != System.Net.Sockets.AddressFamily.InterNetwork) return false;
            byte[] b = ip.GetAddressBytes();
            return b.Length == 4 && b[0] == 198 && (b[1] == 18 || b[1] == 19);
        }

        public static byte[] BuildDnsQuery(string host, ushort id)
        {
            string clean = (host ?? "").TrimEnd('.');
            List<byte> body = new List<byte>();
            int start = 0;
            for (int i = 0; i <= clean.Length; i++)
            {
                if (i < clean.Length && clean[i] != '.') continue;
                string label = clean.Substring(start, i - start);
                if (label.Length == 0 || label.Length > 63) return new byte[0];
                body.Add((byte)label.Length);
                for (int k = 0; k < label.Length; k++) body.Add((byte)label[k]);
                start = i + 1;
            }
            if (body.Count + 16 > 512) return new byte[0];
            body.Add(0);                       // 根
            body.Add(0); body.Add(1);          // QTYPE A
            body.Add(0); body.Add(1);          // QCLASS IN
            byte[] packet = new byte[12 + body.Count];
            packet[0] = (byte)(id >> 8);
            packet[1] = (byte)(id & 0xFF);
            packet[2] = 0x01;                  // RD
            packet[5] = 1;                     // QDCOUNT = 1
            body.CopyTo(packet, 12);
            return packet;
        }

        // 只看交易編號與長度：任何相符的回應都算漏，不看答案內容。
        public static bool IsResponseFor(byte[] data, int length, ushort id)
        {
            if (data == null || length < 12 || data.Length < length) return false;
            return data[0] == (byte)(id >> 8) && data[1] == (byte)(id & 0xFF);
        }

        public static ushort RandomId()
        {
            byte[] bytes = new byte[2];
            using (System.Security.Cryptography.RandomNumberGenerator rng =
                System.Security.Cryptography.RandomNumberGenerator.Create()) rng.GetBytes(bytes);
            ushort id = (ushort)((bytes[0] << 8) | bytes[1]);
            return id == 0 ? (ushort)1 : id;
        }

        public static string RandomHost()
        {
            return "twmac-" + ClashSettings.RandomHex(6) + ".example.com";
        }
    }
}
