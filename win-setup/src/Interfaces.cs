using System;
using System.Collections.Generic;

namespace Twmac.WinSetup
{
    // 所有會碰到系統的呼叫都走這幾個介面，測試時換成假的。
    internal interface IMachine
    {
        Layout Layout { get; }
        bool UninstallEntryExists(string name);
        bool ServiceExists(string name);
        bool FileExists(string path);
        bool DirectoryHasContent(string path); // 資料夾存在且裡面有東西
        string FileSha256(string path);        // 讀不到回 null
        string ReadText(string path);          // 不存在或讀不到回 null
        bool ProcessRunning(string name);
        void StopProcess(string name);         // 一般權限只停目前登入工作階段的
        bool HasTunAdapter();
        DateTime UtcNow { get; }
        void Sleep(int milliseconds);
    }

    // 與另一個行程的逐行訊息。
    internal interface IChannel
    {
        void Send(string message);        // 對方已不在時丟例外
        string Receive(int timeoutMs);    // 逾時或斷線回 null
    }

    internal interface IElevatedSession : IChannel, IDisposable
    {
    }

    // 一般權限介面行程使用。
    internal interface ISystem : IMachine
    {
        string UnsupportedSystem();    // 支援回 null
        bool IsExplicitlyElevated();   // 使用者用「以管理员身份运行」開的
        bool IsLaunchFolderSafe();     // 安裝檔旁邊沒有可被拿來冒充系統元件的檔案
        string CodeSourcePath { get; } // 自己的完整路徑（代碼在檔名裡）
        bool StartProcess(string path, string argument);
        void WriteText(string path, string text);
        void MoveAside(string path, string backupPath);
        void SetRunValue(string name, string command);
        void RemoveRunValue(string name);
        string HttpGetDirect(string url);              // 不走系統代理；失敗回 null
        string HttpPostJson(string url, string body);  // 失敗回 null
        bool LocalInstanceReady(int port, string token);
        IElevatedSession StartElevated(string mode);   // 使用者按「否」回 null
        void Log(string code);

        // DNS 檢查與修復（規格 docs/spec-20261230-win-dns-repair.md）。
        string FindClashExe();                          // Clash Verge 的 clash-verge.exe；找不到回 null
        string ClashVersion(string exePath);            // 讀不到回空字串
        string[] ResolveHost(string host, int timeoutMs); // 系統方式查 IPv4；逾時或失敗回空陣列
        bool IsDnsBypassLeaking();                      // 旁路實測：收到任何相符回答回 true
        string FindDnsOccupier();                       // 占用程式名稱；""＝有規則但不知道誰；null＝沒有
        bool StopTailscaleDns();                        // 只關 Tailscale 的 DNS 接管
        void FlushDnsCache();                           // 清系統 DNS 暫存
        string BackupFile(string path);                 // 同資料夾原樣備份，檔名加時間；失敗回 null
        string ReadTextExact(string path);              // 同 ReadText，但 UTF-8 BOM 保留成開頭 \uFEFF
        void WriteTextExact(string path, string text);  // 原子整檔替換；開頭 \uFEFF 寫成 UTF-8 BOM
    }

    internal enum Payload { ClashSetup, Guard, VcRedist }

    // 提升權限行程使用。
    internal interface IAdminSystem : IMachine
    {
        bool HasVcRuntimeFiles();                  // System32 裡兩個 DLL 都在
        bool HasVcRuntimeRecord();                 // 登錄檔記著裝過
        bool HasWebView2();
        bool ServiceRunning(string name);
        bool ServiceStopped(string name);          // 查不到狀態回 false
        IList<Layout> UserLayouts();               // 目前帳號與這台電腦所有使用者帳號的資料夾
        void WriteState(string state);
        void SaveLicenses();                       // 把開源授權與原始碼取得方式留在電腦上
        string ExtractVerified(Payload payload);   // 解到只限管理員寫入的資料夾並核對指紋；失敗回 null
        string WorkFile(string name);
        int Run(string exe, string arguments, int timeoutMs); // 逾時或啟動失敗回 -1
        bool ParentAlive();
        void Cleanup();
    }
}
