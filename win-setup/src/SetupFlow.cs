using System;
using System.Collections.Generic;
using System.Threading;
using Twmac.NetGuard;

namespace Twmac.WinSetup
{
    // 介面只透過這個類別做事。回呼在背景執行緒，介面要自己切回畫面執行緒。
    internal sealed class SetupFlow
    {
        // 要比提升行程的最壞情況長，否則它還在收尾介面就先放棄了。
        private const int StageMarginMs = 3 * 60 * 1000;
        internal const int ClashInstallTimeoutMs = ElevatedWorker.ClashStageMaxMs + StageMarginMs;
        internal const int GuardTimeoutMs = ElevatedWorker.GuardStageMaxMs + StageMarginMs;
        private const int ReadyTimeoutMs = 60 * 1000;
        private const int GuardOnlyConnectSeconds = 30;

        private readonly ISystem _system;
        private string _url; // 只放記憶體；不顯示、不記錄。
        private int _running;
        private volatile bool _cancel;
        private StepTracker _steps;
        private bool _settingsWritten;
        private bool _connectedSent;
        private bool _guardFailed; // 提升行程回報守護那一步失敗

        public SetupFlow() : this(new RealSystem()) { }

        public SetupFlow(ISystem system) { _system = system; }

        public bool HasSubscription { get { return _url != null; } }

        public bool IsRunning { get { return _running != 0; } }

        public SetupStep? CurrentStep { get { return _steps == null ? null : _steps.Current; } }

        public InspectResult Inspect()
        {
            return ClashDetect.Inspect(_system);
        }

        // 用檔名代碼向伺服器換訂閱網址。會連網，介面請放背景呼叫。
        public bool ResolveSubscription()
        {
            string code = Inputs.CodeFromPath(_system.CodeSourcePath);
            if (code == null) return false;
            string response = _system.HttpPostJson(Pins.ClaimUrl, "{\"code\":" + Json.Quote(code) + "}");
            Dictionary<string, object> body = Json.TryObject(response ?? string.Empty);
            return SetManualUrl(Json.GetString(body, "url"));
        }

        public bool SetManualUrl(string text)
        {
            string url = Inputs.SubscriptionUrl(text);
            if (url != null) _url = url;
            return url != null;
        }

        // 回傳 false 代表已經在跑。
        public bool Start(Action<SetupStep, StepState> progress, Action<SetupResult> done)
        {
            return Background(delegate { return Run(progress); }, done);
        }

        // 給已有 Clash 的客人：不寫任何 Clash 設定、不關 Clash，確認已連到台灣才裝守護。
        public bool InstallGuardOnly(Action<SetupStep, StepState> progress, Action<SetupResult> done)
        {
            return Background(delegate { return RunGuardOnly(progress); }, done);
        }

        // 客人要關窗時呼叫，等 done 回來再關：會先結束我們開的 Clash。裝守護那一步不中斷。
        public void Cancel()
        {
            _cancel = true;
        }

        private bool Background(Func<SetupResult> work, Action<SetupResult> done)
        {
            if (Interlocked.CompareExchange(ref _running, 1, 0) != 0) return false;
            Thread thread = new Thread(delegate()
            {
                SetupResult result = work();
                Interlocked.Exchange(ref _running, 0);
                if (done != null) done(result);
            });
            thread.IsBackground = true; // 視窗被強制關掉時，提升行程收到斷線後自己收尾。
            thread.Start();
            return true;
        }

        public SetupResult Run(Action<SetupStep, StepState> progress)
        {
            Reset(progress);
            _steps.Waiting(SetupStep.InstallClash, SetupStep.WriteSettings, SetupStep.Connect,
                SetupStep.InstallGuard);
            return Guarded(InstallAll);
        }

        public SetupResult RunGuardOnly(Action<SetupStep, StepState> progress)
        {
            Reset(progress);
            _steps.Waiting(SetupStep.Connect, SetupStep.InstallGuard);
            return Guarded(GuardOnly);
        }

        private void Reset(Action<SetupStep, StepState> progress)
        {
            _steps = new StepTracker(progress);
            _cancel = false;
            _settingsWritten = false;
            _connectedSent = false;
            _guardFailed = false;
        }

        private SetupResult Guarded(Func<SetupResult> work)
        {
            SetupResult result;
            try
            {
                string blocked = Precheck();
                result = blocked != null ? SetupResult.Failed(blocked) : work();
            }
            catch
            {
                // 例外訊息可能帶路徑或網址，一律不外傳。
                result = SetupResult.Failed("unexpected");
            }
            if (result.Outcome != SetupOutcome.Completed)
            {
                result.Step = _steps.Current;
                _steps.Fail();
            }
            _system.Log(result.Code);
            _system.Log(result.ShortCode);
            return result;
        }

        private string Precheck()
        {
            if (_system.UnsupportedSystem() != null) return "unsupported";
            if (_system.IsExplicitlyElevated()) return "run-normally";
            if (!_system.IsLaunchFolderSafe()) return "unsafe-folder";
            return null;
        }

        private IElevatedSession StartElevated(string mode, out SetupResult problem)
        {
            problem = null;
            try
            {
                IElevatedSession session = _system.StartElevated(mode);
                if (session == null) problem = SetupResult.Declined();
                return session;
            }
            catch
            {
                problem = SetupResult.Failed("elevated-start");
                return null;
            }
        }

        private SetupResult InstallAll()
        {
            if (_url == null) return SetupResult.Failed("no-subscription");
            if (Inspect().Status != MachineStatus.CanInstall) return SetupResult.Failed("has-clash");

            // 先留記號：之後這個使用者的 Clash 設定算我們的半成品。
            _system.WriteText(_system.Layout.UserMarker, "TWMac Setup\n");
            bool guardExisted = ClashDetect.GuardPresent(_system);
            SetupResult problem;
            using (IElevatedSession session = StartElevated("full", out problem))
            {
                if (session == null) return problem;
                SetupResult result;
                try { result = InstallSteps(session); }
                catch { result = SetupResult.Failed("unexpected"); }
                if (result.Outcome != SetupOutcome.Completed)
                {
                    try { CleanUp(session, result, guardExisted); }
                    catch { result.NetworkNotRestored = true; } // 收尾沒做完，不能說網路已恢復
                }
                return result;
            }
        }

        private SetupResult InstallSteps(IElevatedSession session)
        {
            // Windows 按了「是」之後才進安裝中畫面。
            _steps.Begin(SetupStep.InstallClash);
            SetupResult problem = Expect(session, "clash:ok", "clash:fail:", ClashInstallTimeoutMs);
            if (problem != null) return problem;
            _steps.Done();
            if (_cancel) return SetupResult.Failed("cancelled");

            _steps.Begin(SetupStep.WriteSettings);
            if (!WriteSettings()) return SetupResult.Failed("has-clash");
            _steps.Done();

            _steps.Begin(SetupStep.Connect);
            string why = new ClashConnector(_system, delegate { return _cancel; }).Connect(_url);
            if (why == "cancelled") return SetupResult.Failed(why);
            if (why != null) return SetupResult.NotConnected(why);
            // 連上了才登記開機自啟：沒連上時下次開機不可以又把網路卡住。
            _system.SetRunValue(Pins.RunValueName, "\"" + _system.Layout.ClashExe + "\"");
            _steps.Done();

            _steps.Begin(SetupStep.InstallGuard);
            return InstallGuard(session);
        }

        // 介面側收尾：請提升行程停核心服務（它已結束時送不出去，只做本機確認）。
        private void CleanUp(IElevatedSession session, SetupResult result, bool guardExisted)
        {
            if (result.Code == "clash-exists" || result.Code == "clash-changed") return; // 不是我們的
            if (_connectedSent)
            {
                // 已確認連到台灣。只有新裝的守護失敗才收掉 Clash（提升行程已先解除守護）；
                // 原本就有守護的電腦關掉 Clash 反而會斷網，保持連線。
                if (guardExisted || !_guardFailed) return;
                session = null;
            }
            if (!new ClashCleanup(_system).Run(session, _settingsWritten)) result.NetworkNotRestored = true;
            // 原本就有守護又開著保護：我們的 Clash 收掉後，客人實際上仍被擋著。
            if (guardExisted && GuardBlocking(_system)) result.NetworkNotRestored = true;
        }

        // 讀不到設定當作開著保護。
        internal static bool GuardBlocking(ISystem system)
        {
            Dictionary<string, object> config =
                Json.TryObject(system.ReadText(system.Layout.GuardConfigFile) ?? string.Empty);
            object enabled;
            return config == null || !config.TryGetValue("enabled", out enabled) || !false.Equals(enabled);
        }

        private SetupResult GuardOnly()
        {
            _steps.Begin(SetupStep.Connect);
            DateTime started = _system.UtcNow;
            string why;
            while (true)
            {
                why = !_system.HasTunAdapter() ? "no-tun" : ClashConnector.SeesTaiwan(_system) ? null : "not-tw";
                if (why == null || _cancel ||
                    (_system.UtcNow - started).TotalSeconds >= GuardOnlyConnectSeconds) break;
                _system.Sleep(2000);
            }
            if (_cancel) return SetupResult.Failed("cancelled");
            if (why != null) return SetupResult.NotConnected(why);
            _steps.Done();

            SetupResult problem;
            using (IElevatedSession session = StartElevated("guard", out problem))
            {
                if (session == null) return problem;
                _steps.Begin(SetupStep.InstallGuard);
                problem = Expect(session, "ready", "guard:fail:", ReadyTimeoutMs);
                if (problem != null) return problem;
                // 按「是」花了時間，裝之前再確認一次。
                if (!ClashConnector.SeesTaiwan(_system))
                {
                    Channel.TrySend(session, "abort");
                    return SetupResult.NotConnected("not-tw");
                }
                return InstallGuard(session);
            }
        }

        private SetupResult InstallGuard(IElevatedSession session)
        {
            if (!Channel.TrySend(session, "connected")) return SetupResult.Failed("elevated-lost");
            _connectedSent = true;
            SetupResult problem = Expect(session, "guard:ok", "guard:fail:", GuardTimeoutMs);
            if (problem != null)
            {
                _guardFailed = problem.Code != "elevated-lost";
                return problem;
            }
            _steps.Done();
            _system.StartProcess(_system.Layout.GuardUiExe, "tray"); // 開不起來下次登入也會自己出現
            SetupResult done = SetupResult.Ok();
            try { done.Dns = CheckDnsStable(); }
            catch { } // DNS 檢查出錯不可改變安裝成功結果，也不可拆守護
            return done;
        }

        // 安裝完成後只查 DNS：先等網卡穩定，沒過再重查，總共最多 20 秒。
        private DnsResult CheckDnsStable()
        {
            const int totalSeconds = 20;
            DateTime started = _system.UtcNow;
            _system.Sleep(2000);
            while (true)
            {
                DnsResult result = null;
                try { result = new DnsFlow(_system).CheckOnly(); }
                catch { }
                if (result != null && result.Outcome == DnsOutcome.Clean) return result;
                double elapsed = (_system.UtcNow - started).TotalSeconds;
                if (_cancel || elapsed >= totalSeconds) return result;
                int wait = (int)Math.Min(2000, (totalSeconds - elapsed) * 1000);
                if (wait < 1) wait = 1;
                _system.Sleep(wait);
                if ((_system.UtcNow - started).TotalSeconds >= totalSeconds) return result;
            }
        }

        // 失敗訊息結尾的「!」＝提升行程沒能把 Clash 關掉。
        private static SetupResult Expect(IChannel channel, string ok, string failPrefix, int timeoutMs)
        {
            string reply = channel.Receive(timeoutMs);
            if (reply == ok) return null;
            if (reply == null || !reply.StartsWith(failPrefix, StringComparison.Ordinal))
                return SetupResult.Failed("elevated-lost");
            string code = reply.Substring(failPrefix.Length);
            SetupResult result = SetupResult.Failed(code.TrimEnd('!'));
            result.NetworkNotRestored = code.EndsWith("!", StringComparison.Ordinal);
            return result;
        }

        // 只在「可以安裝」（含我們的半成品）時走到這裡。
        private bool WriteSettings()
        {
            Layout layout = _system.Layout;
            ClashProfiles profiles = ClashProfiles.Parse(_system.ReadText(layout.ProfilesYaml));
            if (profiles.HasForeign) return false; // 安裝期間客人自己加了東西
            if (_system.ProcessRunning("clash-verge")) _system.StopProcess("clash-verge");
            // 上次留下的舊訂閱會讓新匯入的不被選用：移開，讓這次匯入自動選上。
            if (profiles.HasRemote && !profiles.IsCurrent(_url))
                _system.MoveAside(layout.ProfilesYaml, layout.ProfilesYaml + ".twmac-bak");
            _settingsWritten = true;
            _system.WriteText(layout.VergeYaml, ClashSettings.VergeYaml(true));
            _system.WriteText(layout.ConfigYaml, ClashSettings.ConfigYaml(ClashSettings.RandomHex(16)));
            return true;
        }
    }
}
