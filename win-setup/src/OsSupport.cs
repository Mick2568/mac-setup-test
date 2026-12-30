namespace Twmac.WinSetup
{
    // 只支援 x64 的 Windows 10 以後。回 null＝支援，否則回畫面要顯示的系統名稱。
    internal static class OsSupport
    {
        public static string Unsupported(int major, int minor, int build, bool is64Bit, bool isArm)
        {
            if (isArm) return "ARM 版 Windows";
            if (major >= 10)
            {
                if (is64Bit) return null;
                return build >= 22000 ? "32 位 Windows 11" : "32 位 Windows 10";
            }
            if (major == 6 && minor == 3) return "Windows 8.1";
            if (major == 6 && minor == 2) return "Windows 8";
            if (major == 6 && minor == 1) return "Windows 7";
            return "不是 64 位 Windows 10 / 11";
        }
    }
}
