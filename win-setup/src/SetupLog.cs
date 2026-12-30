using System;
using System.Globalization;
using System.IO;
using System.Text.RegularExpressions;

namespace Twmac.WinSetup
{
    // 紀錄檔只收固定格式的代號；網址、安裝代碼、路徑不符格式，寫不進來。
    internal static class SetupLog
    {
        private static readonly Regex Allowed =
            new Regex(@"\A([a-z][a-z-]{0,23}|C[0-4]-[0-9]{4})\z", RegexOptions.CultureInvariant);

        public static bool IsAllowed(string code)
        {
            return code != null && Allowed.IsMatch(code);
        }

        public static void Write(string path, string code)
        {
            if (!IsAllowed(code)) return;
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(path));
                File.AppendAllText(path, DateTime.UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ",
                    CultureInfo.InvariantCulture) + " " + code + "\r\n");
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }
}
