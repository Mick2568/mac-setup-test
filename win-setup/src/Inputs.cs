using System.IO;
using System.Text.RegularExpressions;

namespace Twmac.WinSetup
{
    // 外部輸入的格式檢查：檔名代碼與訂閱網址。
    internal static class Inputs
    {
        private static readonly Regex CodeInName =
            new Regex(@"(?i:TWMac-Setup-)([A-Z2-7]{20,32})(?![A-Za-z0-9])", RegexOptions.CultureInvariant);

        // 只收我們自己的訂閱網域，不收埠、帳號、查詢字串。
        private static readonly Regex Subscription = new Regex(
            @"\Ahttps://" + Regex.Escape(Pins.SubscriptionHost) + @"/s/[A-Za-z0-9_-]{20,128}\z",
            RegexOptions.CultureInvariant);

        public static string CodeFromPath(string path)
        {
            if (string.IsNullOrEmpty(path)) return null;
            Match match = CodeInName.Match(Path.GetFileNameWithoutExtension(path));
            return match.Success ? match.Groups[1].Value : null;
        }

        public static string SubscriptionUrl(string text)
        {
            if (text == null) return null;
            string trimmed = text.Trim();
            return Subscription.IsMatch(trimmed) ? trimmed : null;
        }
    }
}
