namespace Twmac.WinSetup
{
    // 沒連上、失敗或取消時，介面這一側的收尾：結束我們開的 Clash，並確認虛擬網卡已消失。
    // 只在一鍵安裝（確定 Clash 是我們裝的）時使用；「只裝守護」不可呼叫。
    internal sealed class ClashCleanup
    {
        internal const int ReplyTimeoutMs = ElevatedWorker.ShutdownMaxMs + 60 * 1000;
        private const int GoneSeconds = 20;
        internal static readonly string[] Processes =
            { "clash-verge", "verge-mihomo", "verge-mihomo-alpha", "clash-verge-service" };

        private readonly ISystem _system;

        public ClashCleanup(ISystem system) { _system = system; }

        // session 不為 null 時請提升行程停核心服務（介面的權限停不了）。回 true＝一般上網已恢復。
        public bool Run(IElevatedSession session, bool settingsWritten)
        {
            StopOwn();
            string reply = null;
            if (session != null && Channel.TrySend(session, "abort")) reply = session.Receive(ReplyTimeoutMs);
            if (settingsWritten) TurnOffSettings();
            return WaitGone() && reply != "clash:running";
        }

        // 介面與它自己開的核心（非服務模式時）；服務開的核心要靠提升行程。
        private void StopOwn()
        {
            foreach (string name in Processes) _system.StopProcess(name);
        }

        private void TurnOffSettings()
        {
            try
            {
                StopOwn();
                _system.WriteText(_system.Layout.VergeYaml, ClashSettings.VergeYaml(false));
                _system.RemoveRunValue(Pins.RunValueName);
            }
            catch
            {
                // 寫不進去時仍要繼續確認虛擬網卡是否已消失。
            }
        }

        private bool WaitGone()
        {
            System.DateTime started = _system.UtcNow;
            while (true)
            {
                if (IsGone(_system)) return true;
                if ((_system.UtcNow - started).TotalSeconds >= GoneSeconds) return false;
                _system.Sleep(1000);
            }
        }

        public static bool IsGone(IMachine machine)
        {
            foreach (string name in Processes)
            {
                if (machine.ProcessRunning(name)) return false;
            }
            return !machine.HasTunAdapter();
        }
    }
}
