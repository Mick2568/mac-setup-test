using System;
using System.Runtime.InteropServices;

namespace Twmac.WinSetup
{
    // 程式一開始就把之後的 DLL 載入限制在系統資料夾。
    internal static class Hardening
    {
        private const uint SearchSystem32 = 0x00000800;

        public static void Apply()
        {
            try
            {
                SetDllDirectory(string.Empty);
                SetDefaultDllDirectories(SearchSystem32);
            }
            catch (EntryPointNotFoundException)
            {
                // 沒有更新過的 Windows 7：畫面只會顯示「装不了」。
            }
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool SetDllDirectory(string path);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetDefaultDllDirectories(uint flags);
    }
}
