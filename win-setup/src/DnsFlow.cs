using System;
using System.Collections.Generic;
using System.Globalization;
using System.Threading;

namespace Twmac.WinSetup
{
    // 故障代號原因表（客服對照，格式 D<第一個沒過的項 1～7>-<原因 4 位>；全過是 D0-0000）：
    // 0000 正常（七項都過）
    // 0001 一般
    // 0002 客人選先不要
    // 0003 改檔失敗（備份、關 Clash 或寫檔失敗）
    // 0004 Clash 重開失敗（含等虛擬網卡超過 40 秒）
    // 0005 設定被蓋掉（改完重開後實際使用的設定仍不對）
    // 0006 Tailscale 關不掉
    // 0007 被其他程式占用（含查得到規則但不知道是誰）
    // 0008 沒有 Clash Verge（含別家用戶端）
    // 0009 意外錯誤
    internal static class DnsFault
    {
        public const int Ok = 0;
        public const int General = 1;
        public const int Declined = 2;
        public const int EditFailed = 3;
        public const int RestartFailed = 4;
        public const int Overridden = 5;
        public const int TailscaleFailed = 6;
        public const int Occupied = 7;
        public const int NoClash = 8;
        public const int Unexpected = 9;

        public static string Code(int item, int reason)
        {
            return string.Format(CultureInfo.InvariantCulture, "D{0}-{1:0000}", item, reason);
        }
    }

    internal sealed class DnsFlow : IDnsFlow
    {
        private const int OpenWaitSeconds = 20;
        private const int RestartWaitSeconds = 40;
        private const int StableWaitSeconds = 20;
        private const int StableTimes = 3;
        private const int PollMs = 500;

        private sealed class RepairState
        {
            public string ClashExe;
            public bool EditFailed;
            public bool RestartFailed;
            public bool Declined;
            public bool TailscaleFailed;
            public bool SettingsChanged;
            public bool Reopened;
            public bool Cancelled;
            public readonly List<string> Fixes = new List<string>();

            public void AddFix(string text)
            {
                if (!Fixes.Contains(text)) Fixes.Add(text);
            }
        }

        private readonly ISystem _system;
        private int _running;
        private volatile bool _cancel;
        private volatile bool _clashClosed;

        public DnsFlow(ISystem system) { _system = system; }

        public bool Start(Action<DnsPhase> phase, Action<DnsItem, DnsMark> progress,
            Func<DnsQuestion, bool> ask, Action<DnsResult> done)
        {
            if (Interlocked.CompareExchange(ref _running, 1, 0) != 0) return false;
            _cancel = false;
            _clashClosed = false;
            Thread thread = new Thread(delegate()
            {
                DnsResult result;
                try { result = RunFlow(phase, progress, ask); }
                catch
                {
                    if (_clashClosed) SafeReopen();
                    result = ErrorResult();
                }
                Interlocked.Exchange(ref _running, 0);
                if (done != null) done(result);
            });
            thread.IsBackground = true;
            thread.Start();
            return true;
        }

        public DnsResult CheckOnly()
        {
            try
            {
                RepairState st = new RepairState();
                DnsResult result = new DnsResult();
                CheckAll(result, null, st, false);
                if (AllGood(result)) return Finish(result, DnsOutcome.Clean, st, DnsFault.Ok);
                if (st.ClashExe == null) return Finish(result, DnsOutcome.NoClash, st, DnsFault.NoClash);
                int reason = result.OccupiedBy != null ? DnsFault.Occupied : DnsFault.General;
                return Finish(result, DnsOutcome.NotFixed, st, reason);
            }
            catch { return ErrorResult(); }
        }

        public void Cancel() { _cancel = true; }

        private DnsResult RunFlow(Action<DnsPhase> phase, Action<DnsItem, DnsMark> progress,
            Func<DnsQuestion, bool> ask)
        {
            RepairState st = new RepairState();
            DnsResult result = new DnsResult();
            CallPhase(phase, DnsPhase.Checking);
            CheckAll(result, progress, st, true);
            if (_cancel) return Finish(result, DnsOutcome.Cancelled, st, DnsFault.General);
            if (AllGood(result)) return Finish(result, DnsOutcome.Clean, st, DnsFault.Ok);
            if (st.ClashExe == null) return Finish(result, DnsOutcome.NoClash, st, DnsFault.NoClash);

            CallPhase(phase, DnsPhase.Repairing);
            Repair(result, progress, ask, st);
            if (_cancel)
            {
                if (_clashClosed) SafeReopen();
                return Finish(result, DnsOutcome.Cancelled, st, DnsFault.General);
            }
            CallPhase(phase, DnsPhase.Rechecking);
            bool settled = WaitUntilStable(st);
            CheckAll(result, progress, st, true);
            if (settled && !_cancel && !AllGood(result))
            {
                // 穩定後又變壞：多半是 Clash 剛好在換核心，等它換完再查一次。
                WaitUntilStable(st);
                CheckAll(result, progress, st, true);
            }
            if (_cancel)
            {
                if (_clashClosed) SafeReopen();
                return Finish(result, DnsOutcome.Cancelled, st, DnsFault.General);
            }
            bool overridden = st.SettingsChanged && (!EffectiveOk(EffectiveText()) || !WrittenFilesOk());
            if (AllGood(result)) return Finish(result, DnsOutcome.Fixed, st, DnsFault.Ok);
            int reason = ChooseReason(result, st, overridden);
            bool closeOther = result.OccupiedBy != null && result.OccupiedBy.Length > 0 &&
                result.OccupiedBy != "Tailscale";
            DnsOutcome outcome = closeOther ? DnsOutcome.CloseOther : DnsOutcome.NotFixed;
            return Finish(result, outcome, st, reason);
        }

        private int ChooseReason(DnsResult result, RepairState st, bool overridden)
        {
            if (overridden) return DnsFault.Overridden;
            if (st.RestartFailed) return DnsFault.RestartFailed;
            if (st.EditFailed) return DnsFault.EditFailed;
            if (st.TailscaleFailed) return DnsFault.TailscaleFailed;
            if (st.Declined) return DnsFault.Declined;
            if (result.OccupiedBy != null && result.OccupiedBy != "Tailscale")
                return DnsFault.Occupied;
            return DnsFault.General;
        }

        private void Repair(DnsResult initial, Action<DnsItem, DnsMark> progress,
            Func<DnsQuestion, bool> ask, RepairState st)
        {
            if (!ClashRunning(st))
            {
                if (!TryStart(st.ClashExe))
                {
                    st.RestartFailed = true;
                    return;
                }
                st.Reopened = WaitForTun(OpenWaitSeconds);
                st.AddFix("打开了 Clash");
                if (_cancel) { st.Cancelled = true; return; }
            }
            if (SettingsNeedFix())
            {
                bool yes = ask != null && ask(DnsQuestion.FixSettings);
                if (!yes) st.Declined = true;
                else
                {
                    bool ok = ApplySettings(st);
                    if (_cancel) { st.Cancelled = true; return; }
                    if (ok)
                    {
                        st.SettingsChanged = true;
                        st.AddFix("Clash 设置改好了");
                    }
                }
            }
            if (_cancel) { st.Cancelled = true; return; }
            // 改完設定就好了的，不必再動 Tailscale。
            if (initial.OccupiedBy == "Tailscale" && !WaitUntilStable(st))
            {
                bool yes = ask != null && ask(DnsQuestion.StopTailscaleDns);
                if (!yes) st.Declined = true;
                else
                {
                    bool ok = false;
                    try { ok = _system.StopTailscaleDns(); }
                    catch { ok = false; }
                    if (ok) st.AddFix("Tailscale 不再接管 DNS");
                    else st.TailscaleFailed = true;
                }
            }
            if (_cancel) { st.Cancelled = true; return; }
            try { _system.FlushDnsCache(); }
            catch { }
            st.AddFix("清理了 DNS 缓存");
        }

        private bool ApplySettings(RepairState st)
        {
            Layout layout = _system.Layout;
            string vergeOrig = _system.ReadTextExact(layout.VergeYaml);
            string configOrig = _system.ReadTextExact(layout.ConfigYaml);
            if ((vergeOrig == null && _system.FileExists(layout.VergeYaml)) ||
                (configOrig == null && _system.FileExists(layout.ConfigYaml)))
            {
                st.EditFailed = true;
                return false;
            }
            string vergeNew, configNew;
            if (!BuildNewSettings(vergeOrig, configOrig, out vergeNew, out configNew))
            {
                st.EditFailed = true;
                return false;
            }
            if ((vergeOrig != null && _system.BackupFile(layout.VergeYaml) == null) ||
                (configOrig != null && _system.BackupFile(layout.ConfigYaml) == null))
            {
                st.EditFailed = true;
                return false;
            }
            if (_cancel) { st.Cancelled = true; return false; }
            if (!StopClash(st)) return false;
            if (!WriteBoth(layout, vergeOrig, configOrig, vergeNew, configNew, st))
            {
                ReopenAfterFail(st);
                return false;
            }
            // 開不起來再試一次：Clash 關著，裝了守護的客人會停在斷網。
            if (!TryStart(st.ClashExe))
            {
                _system.Sleep(2000);
                if (!TryStart(st.ClashExe))
                {
                    st.RestartFailed = true;
                    return false;
                }
            }
            _clashClosed = false;
            if (_cancel) { st.Cancelled = true; return false; }
            if (!WaitForTun(RestartWaitSeconds))
            {
                if (_cancel) st.Cancelled = true;
                else st.RestartFailed = true;
                return false;
            }
            st.Reopened = true;
            return true;
        }

        private bool TryStart(string exe)
        {
            try { return _system.StartProcess(exe, null); }
            catch { return false; }
        }

        private bool StopClash(RepairState st)
        {
            foreach (string name in ClashCleanup.Processes)
            {
                try { _system.StopProcess(name); }
                catch { }
            }
            bool running = false;
            try { running = _system.ProcessRunning("clash-verge"); }
            catch { }
            if (running)
            {
                st.EditFailed = true;
                return false;
            }
            _clashClosed = true;
            if (_cancel)
            {
                st.Cancelled = true;
                ReopenAfterFail(st);
                return false;
            }
            return true;
        }

        private bool WriteBoth(Layout layout, string vergeOrig, string configOrig,
            string vergeNew, string configNew, RepairState st)
        {
            bool wroteVerge = false;
            try
            {
                _system.WriteTextExact(layout.VergeYaml, vergeNew);
                wroteVerge = true;
                _system.WriteTextExact(layout.ConfigYaml, configNew);
                return true;
            }
            catch
            {
                if (wroteVerge && vergeOrig != null)
                {
                    try { _system.WriteTextExact(layout.VergeYaml, vergeOrig); }
                    catch { }
                }
                st.EditFailed = true;
                return false;
            }
        }

        private void ReopenAfterFail(RepairState st)
        {
            try
            {
                if (_system.StartProcess(st.ClashExe, null)) _clashClosed = false;
            }
            catch { }
        }

        private void SafeReopen()
        {
            try
            {
                string exe = _system.FindClashExe();
                if (exe != null) _system.StartProcess(exe, null);
                _clashClosed = false;
            }
            catch { }
        }

        private bool BuildNewSettings(string vergeOrig, string configOrig,
            out string vergeNew, out string configNew)
        {
            vergeNew = null;
            configNew = null;
            if (vergeOrig == null) vergeNew = ClashSettings.VergeYaml(true);
            else
            {
                string t = YamlEdit.SetTop(vergeOrig, "enable_tun_mode", "true");
                if (t != null) t = YamlEdit.SetTop(t, "enable_dns_settings", "false");
                if (t == null) return false;
                vergeNew = t;
            }
            if (configOrig == null) configNew = ClashSettings.ConfigYaml(ClashSettings.RandomHex(16));
            else
            {
                string t = YamlEdit.SetTop(configOrig, "ipv6", "false");
                if (t != null) t = YamlEdit.SetTun(t, "strict-route", "true");
                if (t == null) return false;
                configNew = t;
            }
            return true;
        }

        private bool SettingsNeedFix()
        {
            string verge, config;
            if (!ReadConfig(_system.Layout.VergeYaml, out verge)) return true;
            if (!ReadConfig(_system.Layout.ConfigYaml, out config)) return true;
            if (verge == null || config == null) return true;
            if (!ValuesOk(verge, config)) return true;
            if (!EffectiveOk(EffectiveText())) return true;
            return !_system.HasTunAdapter();
        }

        private bool ReadConfig(string path, out string text)
        {
            text = _system.ReadTextExact(path);
            if (text != null) return true;
            return !_system.FileExists(path);
        }

        private static bool ValuesOk(string verge, string config)
        {
            return IsTrue(YamlEdit.GetTop(verge, "enable_tun_mode")) &&
                IsFalse(YamlEdit.GetTop(verge, "enable_dns_settings")) &&
                IsFalse(YamlEdit.GetTop(config, "ipv6")) &&
                IsTrue(YamlEdit.GetTun(config, "strict-route"));
        }

        private bool WrittenFilesOk()
        {
            string verge = _system.ReadTextExact(_system.Layout.VergeYaml);
            string config = _system.ReadTextExact(_system.Layout.ConfigYaml);
            return verge != null && config != null && ValuesOk(verge, config);
        }

        private bool EffectiveOk(string text)
        {
            if (text == null) return false;
            return IsFalse(YamlEdit.GetTop(text, "ipv6")) &&
                IsTrue(YamlEdit.GetTun(text, "strict-route"));
        }

        private string EffectiveText()
        {
            Layout layout = _system.Layout;
            string text = _system.ReadTextExact(layout.ClashVergeYaml);
            if (text != null) return text;
            if (_system.FileExists(layout.ClashVergeYaml)) return null;
            return _system.ReadTextExact(layout.ConfigYaml);
        }

        private static bool IsTrue(string value)
        {
            return value != null && string.Equals(value.Trim(), "true", StringComparison.OrdinalIgnoreCase);
        }

        private static bool IsFalse(string value)
        {
            return value != null && string.Equals(value.Trim(), "false", StringComparison.OrdinalIgnoreCase);
        }

        private bool ClashRunning(RepairState st)
        {
            if (st.ClashExe == null) return false;
            return _system.ProcessRunning("clash-verge") &&
                (_system.ProcessRunning("verge-mihomo") || _system.ProcessRunning("verge-mihomo-alpha"));
        }

        private bool WaitForTun(int seconds)
        {
            DateTime started = _system.UtcNow;
            while (true)
            {
                if (_system.HasTunAdapter()) return true;
                if (_cancel) return false;
                if ((_system.UtcNow - started).TotalSeconds >= seconds) return false;
                _system.Sleep(PollMs);
            }
        }

        // Clash 重開後網卡會先出現，DNS 要再幾秒才接手，中間還會換一次核心；
        // 連續幾次都正常才算穩定，免得把修好的報成沒修好。
        private bool WaitUntilStable(RepairState st)
        {
            if (!st.Reopened) return false;
            DateTime started = _system.UtcNow;
            int good = 0;
            while (!_cancel && (_system.UtcNow - started).TotalSeconds < StableWaitSeconds)
            {
                bool ok = _system.HasTunAdapter() && EffectiveOk(EffectiveText()) &&
                    ResolvesToFakeIp(DnsProbe.RandomHost()) && !_system.IsDnsBypassLeaking();
                good = ok ? good + 1 : 0;
                if (good >= StableTimes) return true;
                _system.Sleep(1000);
            }
            return false;
        }

        private void CheckAll(DnsResult result, Action<DnsItem, DnsMark> progress,
            RepairState st, bool honorCancel)
        {
            result.OccupiedBy = null;
            st.ClashExe = _system.FindClashExe();
            Begin(progress, DnsItem.Clash);
            bool clash = ClashRunning(st);
            Report(result, progress, DnsItem.Clash, clash ? DnsMark.Good : DnsMark.Bad);

            Begin(progress, DnsItem.Tun);
            bool tun = _system.HasTunAdapter();
            Report(result, progress, DnsItem.Tun, tun ? DnsMark.Good : DnsMark.Bad);

            string effective = EffectiveText();
            Begin(progress, DnsItem.StrictRoute);
            bool strict = IsTrue(YamlEdit.GetTun(effective, "strict-route"));
            Report(result, progress, DnsItem.StrictRoute, strict ? DnsMark.Good : DnsMark.Bad);
            Begin(progress, DnsItem.Ipv6);
            bool ipv6 = IsFalse(YamlEdit.GetTop(effective, "ipv6"));
            Report(result, progress, DnsItem.Ipv6, ipv6 ? DnsMark.Good : DnsMark.Bad);

            if (honorCancel && _cancel) return;
            Begin(progress, DnsItem.Bypass);
            bool leak = _system.IsDnsBypassLeaking();
            Report(result, progress, DnsItem.Bypass, leak ? DnsMark.Bad : DnsMark.Good);
            if (honorCancel && _cancel) return;

            CheckOccupiedAndQuery(result, progress, leak, honorCancel);
        }

        private void CheckOccupiedAndQuery(DnsResult result, Action<DnsItem, DnsMark> progress,
            bool leak, bool honorCancel)
        {
            if (leak)
            {
                Begin(progress, DnsItem.Occupied);
                string occ = LookupOccupier();
                Report(result, progress, DnsItem.Occupied, occ == null ? DnsMark.Good : DnsMark.Bad);
                result.OccupiedBy = occ;
                Begin(progress, DnsItem.Query);
                bool query = QueryFakeIp(honorCancel);
                Report(result, progress, DnsItem.Query, query ? DnsMark.Good : DnsMark.Bad);
                return;
            }
            Begin(progress, DnsItem.Query);
            bool ok = QueryFakeIp(honorCancel);
            Begin(progress, DnsItem.Occupied);
            string occupier = null;
            if (!ok) occupier = LookupOccupier();
            Report(result, progress, DnsItem.Occupied, occupier == null ? DnsMark.Good : DnsMark.Bad);
            result.OccupiedBy = occupier;
            Report(result, progress, DnsItem.Query, ok ? DnsMark.Good : DnsMark.Bad);
        }

        private string LookupOccupier()
        {
            string raw = _system.FindDnsOccupier();
            if (raw == null) return null;
            if (raw.Length == 0) return "";
            string text = raw.Trim();
            if (text.Length == 0 || text.Length > 40) return "";
            foreach (char c in text)
            {
                if (char.IsLetterOrDigit(c) || c == ' ' || c == '-') continue;
                return "";
            }
            return text;
        }

        private bool QueryFakeIp(bool honorCancel)
        {
            string host = DnsProbe.RandomHost();
            for (int i = 0; i < 3; i++)
            {
                if (honorCancel && _cancel) return false;
                if (ResolvesToFakeIp(host)) return true;
            }
            return false;
        }

        private bool ResolvesToFakeIp(string host)
        {
            string[] addrs = _system.ResolveHost(host, 4000);
            if (addrs == null) return false;
            foreach (string addr in addrs)
            {
                if (DnsProbe.IsFakeIp(addr)) return true;
            }
            return false;
        }

        private static void CallPhase(Action<DnsPhase> phase, DnsPhase value)
        {
            if (phase != null) phase(value);
        }

        private static void Begin(Action<DnsItem, DnsMark> progress, DnsItem item)
        {
            if (progress != null) progress(item, DnsMark.Running);
        }

        private static void Report(DnsResult result, Action<DnsItem, DnsMark> progress,
            DnsItem item, DnsMark mark)
        {
            result.Marks[(int)item] = mark;
            if (progress != null) progress(item, mark);
        }

        private static bool AllGood(DnsResult result)
        {
            foreach (DnsMark mark in result.Marks)
            {
                if (mark != DnsMark.Good) return false;
            }
            return true;
        }

        private static int FirstBad(DnsResult result)
        {
            for (int i = 0; i < result.Marks.Length; i++)
            {
                if (result.Marks[i] != DnsMark.Good) return i + 1;
            }
            return 0;
        }

        private DnsResult Finish(DnsResult result, DnsOutcome outcome, RepairState st, int reason)
        {
            result.Outcome = outcome;
            if (AllGood(result) && (outcome == DnsOutcome.Clean || outcome == DnsOutcome.Fixed))
                result.ShortCode = DnsFault.Code(0, DnsFault.Ok);
            else
                result.ShortCode = DnsFault.Code(FirstBad(result), reason);
            try
            {
                result.Summary = DnsSummary.Build(_system, result, st.ClashExe, st.Fixes);
            }
            catch
            {
                result.Summary = "TWMac DNS 检查结果\n故障代号：" + result.ShortCode;
            }
            return result;
        }

        private DnsResult ErrorResult()
        {
            DnsResult result = new DnsResult();
            for (int i = 0; i < result.Marks.Length; i++) result.Marks[i] = DnsMark.Bad;
            RepairState st = new RepairState();
            try { st.ClashExe = _system.FindClashExe(); }
            catch { }
            return Finish(result, DnsOutcome.NotFixed, st, DnsFault.Unexpected);
        }
    }
}
