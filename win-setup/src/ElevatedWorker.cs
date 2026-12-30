using System;
using System.IO;

namespace Twmac.WinSetup
{
    // 提升權限行程做的事。通道只收固定幾個字，任何路徑或指令都不從通道來。
    internal sealed class ElevatedWorker
    {
        private const int ConnectedTimeoutMs = 5 * 60 * 1000;
        private const int ClashSetupTimeoutMs = 10 * 60 * 1000;
        private const int VcRedistTimeoutMs = 5 * 60 * 1000;
        private const int ExitNewerInstalled = 1638; // 已有更新版本
        private const int ExitRebootNeeded = 3010;   // 重開機後才完全生效（不代客人重開）
        private const int ServiceTimeoutMs = 3 * 60 * 1000;
        private const int GuardTimeoutMs = 3 * 60 * 1000;
        private const int ToolTimeoutMs = 60 * 1000;
        private const int StopAttempts = 20;
        private const int ServiceWaitSeconds = 30;

        // 各階段最壞情況（子行程逾時加上等待）；介面等待的上限由這三個推算。
        internal const int ShutdownMaxMs = 4 * ToolTimeoutMs + (ServiceWaitSeconds + StopAttempts) * 1000;
        internal const int ClashStageMaxMs = VcRedistTimeoutMs + ClashSetupTimeoutMs + ServiceTimeoutMs +
            2 * ToolTimeoutMs + ServiceWaitSeconds * 1000 + ShutdownMaxMs;
        internal const int GuardStageMaxMs = 3 * GuardTimeoutMs + // 安裝、開啟保護、移除
            2 * ToolTimeoutMs + ServiceWaitSeconds * 1000 + ShutdownMaxMs;

        private readonly IAdminSystem _system;
        private readonly IChannel _channel;
        private bool _owns;        // 確認過 Clash 是我們裝的；沒確認前絕不停任何東西
        private bool _closeClash;  // 失敗時是否要把我們的 Clash 關掉
        private string _freshGuard; // 原本沒有守護、這次正在裝：失敗要用它移除

        public ElevatedWorker(IAdminSystem system, IChannel channel)
        {
            _system = system;
            _channel = channel;
        }

        // mode：full＝裝 Clash 再裝守護；guard＝只裝守護。回 0 代表守護裝好了。
        public int Run(string mode)
        {
            bool full = mode == "full";
            string stage = full ? "clash" : "guard";
            try
            {
                if (full)
                {
                    _closeClash = true;
                    string failure = InstallClash();
                    if (failure != null) return Fail(stage, failure);
                    _channel.Send("clash:ok");
                }
                else
                {
                    _channel.Send("ready");
                }

                // 沒收到「已連上」（逾時、斷線、回報失敗）就結束，絕不裝守護。
                if (_channel.Receive(ConnectedTimeoutMs) != "connected" || !_system.ParentAlive())
                    return Abort();

                stage = "guard";
                bool guardExisted = ClashDetect.GuardPresent(_system);
                _closeClash = full && !guardExisted;
                string problem = InstallGuard(full, guardExisted);
                if (problem != null) return Fail(stage, problem);
                _owns = false; // 全部完成，之後不可再關 Clash、不可移除守護
                _freshGuard = null;
                _channel.Send("guard:ok");
                return 0;
            }
            catch
            {
                return Fail(stage, "unexpected");
            }
            finally
            {
                _system.Cleanup();
            }
        }

        // 沒連上或介面不在了：關掉我們的 Clash，讓客人能上網。
        private int Abort()
        {
            if (_owns) Channel.TrySend(_channel, ShutdownClash() ? "clash:stopped" : "clash:running");
            return 2;
        }

        private int Fail(string stage, string code)
        {
            // 要先移除守護再關 Clash，否則擋網規則還在。
            bool restored = _freshGuard == null || RemoveGuard(_freshGuard);
            _freshGuard = null;
            if (_owns && _closeClash)
            {
                _owns = false;
                restored = ShutdownClash() && restored;
            }
            Channel.TrySend(_channel, stage + ":fail:" + code + (restored ? string.Empty : "!"));
            return 1;
        }

        // 只解除保護不夠：守護服務開機時預設會再開保護，沒有 Clash 就斷網。整個移除。
        private bool RemoveGuard(string installer)
        {
            // 根本沒裝上（沒有服務也沒有程式）就沒東西可移除。
            if (!ClashDetect.GuardPresent(_system)) return true;
            bool removed = _system.Run(installer, "uninstall", GuardTimeoutMs) == 0 &&
                Await(delegate { return !_system.ServiceExists(Pins.GuardServiceName); });
            // 移除不掉時至少解除目前的擋網；仍回報沒恢復。
            if (!removed && _system.FileExists(_system.Layout.GuardExe))
                _system.Run(_system.Layout.GuardExe, "restore", ToolTimeoutMs);
            return removed;
        }

        // 背景服務會記住「核心要開著」，重啟（含開機）時自己拉回來，所以要改手動啟動再停掉。
        private bool ShutdownClash()
        {
            bool service = _system.ServiceExists(Pins.ClashServiceName);
            bool manual = !service || StopClashService();
            for (int i = 0; i < StopAttempts; i++)
            {
                foreach (string name in ClashCleanup.Processes) _system.StopProcess(name);
                if (ClashCleanup.IsGone(_system) &&
                    (!service || _system.ServiceStopped(Pins.ClashServiceName)))
                {
                    // 虛擬網卡開著時查到的位址不可再用。
                    _system.Run(Path.Combine(Environment.SystemDirectory, "ipconfig.exe"), "/flushdns", ToolTimeoutMs);
                    return manual;
                }
                _system.Sleep(1000);
            }
            return false;
        }

        private bool StopClashService()
        {
            bool manual = Sc("config " + Pins.ClashServiceName + " start= demand") == 0;
            // 官方服務設了「異常結束就自動重啟」，下面若得強制結束行程，它會回來把核心拉起。
            // 先清掉重啟動作；下次安裝時服務安裝程式會設回去。
            // 這個指令的結束碼不算數：網路恢復與否只看服務真的停了、行程真的沒了。
            Sc("failure " + Pins.ClashServiceName + " reset= 0 actions= \"\"");
            Sc("stop " + Pins.ClashServiceName);
            // 等服務自己停好（它會收掉核心）再結束行程。
            Await(delegate { return _system.ServiceStopped(Pins.ClashServiceName); });
            return manual;
        }

        private bool Await(Func<bool> done)
        {
            for (int i = 0; i < ServiceWaitSeconds && !done(); i++) _system.Sleep(1000);
            return done();
        }

        private int Sc(string arguments)
        {
            return _system.Run(Path.Combine(Environment.SystemDirectory, "sc.exe"), arguments, ToolTimeoutMs);
        }

        private string InstallClash()
        {
            Layout layout = _system.Layout;
            string state = ClashDetect.ReadState(_system, layout);
            bool ours = ClashDetect.OursUnfinished(state);
            if (!ours && ClashDetect.MachineHasClash(_system, layout)) return "clash-exists";

            InstalledClash installed = ClashDetect.CheckInstalled(_system, layout);
            if (state == ClashDetect.StateInstalled && installed == InstalledClash.Different) return "clash-changed";
            // 提升端自己再查一次，不能只信介面。
            if (ours && !StillOursForEveryUser(state)) return "clash-exists";
            _owns = true;
            string runtime = EnsureVcRuntime();
            if (runtime != null) return runtime;
            if (installed != InstalledClash.Official)
            {
                string setup = _system.ExtractVerified(Payload.ClashSetup);
                if (setup == null) return "payload";
                _system.WriteState(ClashDetect.StateInstalling);
                // /D 必須放最後且不加引號（NSIS 規定）。
                // 缺 WebView2 時官方安裝檔會自己裝，裝不起來就在複製檔案前中止。
                if (_system.Run(setup, "/S /D=" + layout.ClashDir, ClashSetupTimeoutMs) != 0)
                    return _system.HasWebView2() ? "installer" : "webview2";
                if (ClashDetect.CheckInstalled(_system, layout) != InstalledClash.Official) return "verify";
            }
            return InstallService(layout);
        }

        private bool StillOursForEveryUser(string state)
        {
            foreach (Layout user in _system.UserLayouts())
            {
                if (!ClashDetect.StillOurs(_system, user, state)) return false;
            }
            return true;
        }

        // 官方安裝檔缺元件時會自己上網抓，抓不到也照裝；所以先用內附的微軟原檔補好。
        // 「缺」的條件照 installer.nsi；不缺的電腦完全不動。
        private string EnsureVcRuntime()
        {
            if (_system.HasVcRuntimeFiles() && _system.HasVcRuntimeRecord()) return null;
            string redist = _system.ExtractVerified(Payload.VcRedist);
            if (redist == null) return "payload";
            int exit = _system.Run(redist, "/install /quiet /norestart", VcRedistTimeoutMs);
            if (exit != 0 && exit != ExitNewerInstalled && exit != ExitRebootNeeded) return "runtime";
            return _system.HasVcRuntimeFiles() ? null : "runtime";
        }

        // 照 installer.nsi 的 ReinstallVergeService；指紋已由 CheckInstalled 比對過安裝後的檔案。
        private string InstallService(Layout layout)
        {
            string arguments = "--install-service" +
                Core(layout, Pins.CoreExe) + Core(layout, Pins.CoreAlphaExe);
            string installer = Path.Combine(layout.ClashDir, Pins.ServiceInstallerExe);
            if (_system.Run(installer, arguments, ServiceTimeoutMs) != 0) return "service";
            if (!_system.ServiceExists(Pins.ClashServiceName)) return "service";
            // 先設手動啟動：連線途中關機或行程被砍，開機時服務不會自己把虛擬網卡拉回來。
            // 確認連上台灣後才改回開機啟動。
            if (Sc("config " + Pins.ClashServiceName + " start= demand") != 0) return "service";
            // 服務安裝程式通常已啟動它（這時 sc 回「已在執行」），所以看實際狀態。
            Sc("start " + Pins.ClashServiceName);
            if (!Await(delegate { return _system.ServiceRunning(Pins.ClashServiceName); })) return "service";
            _system.WriteState(ClashDetect.StateInstalled);
            _system.SaveLicenses();
            return null;
        }

        private static string Core(Layout layout, string name)
        {
            return " --install-core \"" + Path.Combine(layout.ClashDir, name) + "\" --sha256 \"" +
                Pins.InstalledSha256[name] + "\"";
        }

        private string InstallGuard(bool full, bool existed)
        {
            if (full && Sc("config " + Pins.ClashServiceName + " start= auto") != 0) return "service";
            string guard = _system.ExtractVerified(Payload.Guard);
            if (guard == null) return "payload";
            string result = _system.WorkFile("guard-result.txt");
            if (!existed) _freshGuard = guard;
            if (_system.Run(guard, "install --result \"" + result + "\"", GuardTimeoutMs) != 0) return "guard";

            string text = _system.ReadText(result);
            text = text == null ? null : text.Trim();
            if (text == "protection-off")
            {
                // 以前裝過且關著保護時，守護的安裝會沿用關閉；這裡要打開。
                if (_system.Run(_system.Layout.GuardExe, "enable", GuardTimeoutMs) != 0) return "guard-enable";
            }
            else if (text != "protection-on")
            {
                return "guard";
            }
            if (full) _system.WriteState(ClashDetect.StateDone);
            return null;
        }
    }
}
