using System.IO;

namespace Twmac.WinSetup
{
    // 安裝檔多半躺在「下载」資料夾。旁邊若有會被搶先載入的檔案就不提升權限。
    internal static class LaunchSafety
    {
        public static bool IsSafe(string selfPath, string systemDirectory)
        {
            // .config 可讓 .NET 載入別人的組件；.local 會改 DLL 搜尋順序。
            if (File.Exists(selfPath + ".config")) return false;
            if (File.Exists(selfPath + ".local") || Directory.Exists(selfPath + ".local")) return false;
            try
            {
                foreach (string dll in Directory.GetFiles(Path.GetDirectoryName(selfPath), "*.dll"))
                {
                    if (File.Exists(Path.Combine(systemDirectory, Path.GetFileName(dll)))) return false;
                }
                return true;
            }
            catch (IOException) { return false; }
            catch (System.UnauthorizedAccessException) { return false; }
        }
    }
}
