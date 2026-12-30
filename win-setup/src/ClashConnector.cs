using System;
using System.Collections.Generic;
using Twmac.NetGuard;

namespace Twmac.WinSetup
{
    // 開 Clash、匯入訂閱、確認真的連到台灣。全部在一般權限下做。
    internal sealed class ClashConnector
    {
        private const int ReadySeconds = 60;
        private const int ConnectSeconds = 90;
        private const int ResendSeconds = 30;
        private const int PollMs = 2000;

        private readonly ISystem _system;
        private readonly Func<bool> _cancelled;

        public ClashConnector(ISystem system, Func<bool> cancelled)
        {
            _system = system;
            _cancelled = cancelled;
        }

        // 成功回 null，否則回沒過的那一項代號。
        public string Connect(string url)
        {
            if (!_system.StartProcess(_system.Layout.ClashExe, null)) return "app-start";
            if (!WaitReady()) return _cancelled() ? "cancelled" : "app-not-ready";
            bool resent = Profiles().Has(url);
            if (!resent && !Import(url)) return "import";
            resent = false;

            DateTime started = _system.UtcNow;
            while (true)
            {
                if (_cancelled()) return "cancelled";
                string why = Check(url);
                if (why == null) return null;
                double waited = (_system.UtcNow - started).TotalSeconds;
                if (waited >= ConnectSeconds) return why;
                // 第一次下載訂閱可能失敗（國內直連不穩），沒出現才再送一次。
                if (!resent && waited >= ResendSeconds && !Profiles().Has(url))
                {
                    resent = true;
                    Import(url);
                }
                _system.Sleep(PollMs);
            }
        }

        private string Check(string url)
        {
            if (!Profiles().IsCurrent(url)) return "no-profile";
            if (!_system.HasTunAdapter()) return "no-tun";
            return SeesTaiwan(_system) ? null : "not-tw";
        }

        public static bool SeesTaiwan(ISystem system)
        {
            Dictionary<string, object> body = Json.TryObject(system.HttpGetDirect(Pins.WhereUrl) ?? string.Empty);
            return Json.GetString(body, "country") == "TW";
        }

        private ClashProfiles Profiles()
        {
            return ClashProfiles.Parse(_system.ReadText(_system.Layout.ProfilesYaml));
        }

        private bool Import(string url)
        {
            // Clash 已在執行時，第二個行程會把參數交給它後自行結束。
            return _system.StartProcess(_system.Layout.ClashExe,
                "clash://install-config?url=" + Uri.EscapeDataString(url));
        }

        // 等 Clash 的單一執行個體服務回應（server.rs：沒就緒回 503）。
        private bool WaitReady()
        {
            DateTime started = _system.UtcNow;
            while (!_cancelled() && (_system.UtcNow - started).TotalSeconds < ReadySeconds)
            {
                Dictionary<string, object> record =
                    Json.TryObject(_system.ReadText(_system.Layout.InstanceRecord) ?? string.Empty);
                string token = Json.GetString(record, "token");
                int port = Port(record);
                if (port > 0 && token != null && _system.LocalInstanceReady(port, token)) return true;
                _system.Sleep(PollMs);
            }
            return false;
        }

        private static int Port(Dictionary<string, object> record)
        {
            object value;
            if (record == null || !record.TryGetValue("port", out value) || value == null) return 0;
            int port;
            return int.TryParse(Convert.ToString(value, System.Globalization.CultureInfo.InvariantCulture), out port)
                && port > 0 && port <= 65535 ? port : 0;
        }
    }
}
