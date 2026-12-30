using System.ComponentModel;
using System.Diagnostics;
using System.IO;

namespace Twmac.WinSetup
{
    internal static class ProcessRunner
    {
        // TEMP／TMP 指到受保護資料夾：官方安裝檔解出的外掛與下載的元件不會落在使用者可改的暫存區。
        // 回傳結束碼；逾時或啟動失敗回 -1。
        public static int Run(string exe, string arguments, string tempDirectory, int timeoutMs)
        {
            try
            {
                ProcessStartInfo info = new ProcessStartInfo(exe, arguments);
                info.UseShellExecute = false;
                info.CreateNoWindow = true;
                info.WorkingDirectory = tempDirectory;
                info.EnvironmentVariables["TEMP"] = tempDirectory;
                info.EnvironmentVariables["TMP"] = tempDirectory;
                using (Process process = Process.Start(info))
                {
                    if (process == null) return -1;
                    if (process.WaitForExit(timeoutMs)) return process.ExitCode;
                    process.Kill();
                    return -1;
                }
            }
            catch (Win32Exception) { return -1; }
            catch (FileNotFoundException) { return -1; }
            catch (System.InvalidOperationException) { return -1; }
        }
    }
}
