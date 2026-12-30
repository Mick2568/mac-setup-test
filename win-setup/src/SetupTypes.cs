using System;
using System.Collections.Generic;
using System.Globalization;

namespace Twmac.WinSetup
{
    internal enum MachineStatus { Unsupported, HasClash, CanInstall }

    internal sealed class InspectResult
    {
        public readonly MachineStatus Status;
        public readonly bool Resume;       // 上次是我們裝到一半
        public readonly string SystemName; // 不支援時給畫面顯示，如「32 位 Windows 10」

        public InspectResult(MachineStatus status, bool resume) : this(status, resume, null) { }

        public InspectResult(MachineStatus status, bool resume, string systemName)
        {
            Status = status;
            Resume = resume;
            SystemName = systemName;
        }
    }

    // 順序固定，介面照這個順序畫四個步驟。
    internal enum SetupStep { InstallClash, WriteSettings, Connect, InstallGuard }

    internal enum StepState { Waiting, Running, Done, Failed }

    internal enum SetupOutcome { Completed, Declined, NotConnected, Failed }

    // Code 是固定代號（小寫與連字號），ShortCode 是給客人抄給客服的短代號；
    // 兩者都不含網址、安裝代碼、路徑或例外訊息。
    internal sealed class SetupResult
    {
        // 短代號的原因編號：只新增，不重用。
        private static readonly Dictionary<string, int> Reasons = new Dictionary<string, int>
        {
            { "ok", 0 }, { "unsupported", 1 }, { "run-normally", 2 }, { "unsafe-folder", 3 },
            { "no-subscription", 4 }, { "has-clash", 5 }, { "declined", 6 },
            { "clash-exists", 10 }, { "clash-changed", 11 }, { "payload", 12 }, { "installer", 13 },
            { "verify", 14 }, { "runtime", 15 }, { "service", 16 }, { "webview2", 17 },
            { "elevated-lost", 20 }, { "unexpected", 21 }, { "cancelled", 22 }, { "elevated-start", 23 },
            { "app-start", 30 }, { "app-not-ready", 31 }, { "import", 32 }, { "no-profile", 33 },
            { "no-tun", 34 }, { "not-tw", 35 },
            { "guard", 40 }, { "guard-enable", 41 }
        };

        public readonly SetupOutcome Outcome;
        public readonly string Code;
        public SetupStep? Step;          // 停在哪一步；開始前就停下是 null
        // true＝我們開的 Clash 或虛擬網卡沒能關掉，畫面不可寫「照常上网」。
        public bool NetworkNotRestored;

        // 一鍵安裝完成後的 DNS 檢查結果；只檢查、不影響安裝結果（查不到或出錯可為 null 或未通過）。
        public DnsResult Dns;

        public SetupResult(SetupOutcome outcome, string code)
        {
            Outcome = outcome;
            Code = code;
        }

        // 最多 8 字，例如 C3-0035：第幾步（0＝還沒開始）＋原因編號。
        public string ShortCode
        {
            get
            {
                int reason;
                if (!Reasons.TryGetValue(Code, out reason)) reason = 99;
                int step = Step.HasValue ? (int)Step.Value + 1 : 0;
                return string.Format(CultureInfo.InvariantCulture, "C{0}-{1:0000}", step, reason);
            }
        }

        public static SetupResult Ok() { return new SetupResult(SetupOutcome.Completed, "ok"); }
        public static SetupResult Declined() { return new SetupResult(SetupOutcome.Declined, "declined"); }
        public static SetupResult NotConnected(string code) { return new SetupResult(SetupOutcome.NotConnected, code); }
        public static SetupResult Failed(string code) { return new SetupResult(SetupOutcome.Failed, code); }
    }

    // 記住目前進行到哪一步，失敗時把那一步標成失敗。
    internal sealed class StepTracker
    {
        private readonly Action<SetupStep, StepState> _report;
        private SetupStep? _current;

        public StepTracker(Action<SetupStep, StepState> report) { _report = report; }

        public SetupStep? Current { get { return _current; } }

        public void Waiting(params SetupStep[] steps)
        {
            foreach (SetupStep step in steps) Report(step, StepState.Waiting);
        }

        public void Begin(SetupStep step)
        {
            _current = step;
            Report(step, StepState.Running);
        }

        public void Done()
        {
            if (_current.HasValue) Report(_current.Value, StepState.Done);
            _current = null;
        }

        public void Fail()
        {
            if (_current.HasValue) Report(_current.Value, StepState.Failed);
            _current = null;
        }

        private void Report(SetupStep step, StepState state)
        {
            if (_report != null) _report(step, state);
        }
    }
}
