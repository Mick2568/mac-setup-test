using System;

namespace Twmac.WinSetup
{
    // DNS 檢查與修復的共用型別（規格 docs/spec-20261230-win-dns-repair.md）。順序固定，介面與剪貼簿都照這個順序。
    internal enum DnsItem { Clash, Tun, StrictRoute, Ipv6, Bypass, Occupied, Query }

    internal enum DnsMark { Waiting, Running, Good, Bad }

    internal enum DnsPhase { Checking, Repairing, Rechecking }

    internal enum DnsQuestion { FixSettings, StopTailscaleDns }

    // Clean＝本來就好；Fixed＝修好了；CloseOther＝要客人先關別的程式；NotFixed＝找客服；NoClash＝沒有 Clash Verge。
    internal enum DnsOutcome { Clean, Fixed, CloseOther, NotFixed, NoClash, Cancelled }

    internal sealed class DnsResult
    {
        public DnsOutcome Outcome;
        public readonly DnsMark[] Marks = new DnsMark[7];
        public string OccupiedBy;  // 占用 DNS 的程式名稱；不知道是誰回空字串，沒有就是 null
        public string ShortCode;   // 例如 D5-0002：第幾項沒過＋原因編號；過了是 D0-0000
        public string Summary;     // 給客服的去識別化文字（簡體），介面負責複製
    }

    internal interface IDnsFlow
    {
        // 檢查，有不對就修，再查一次。回呼都在背景執行緒；ask 會等客人回答，回 false＝先不要。
        // 回傳 false 代表已經在跑。
        bool Start(Action<DnsPhase> phase, Action<DnsItem, DnsMark> progress, Func<DnsQuestion, bool> ask,
            Action<DnsResult> done);

        // 只檢查不修，同步執行；一鍵安裝做完時用。
        DnsResult CheckOnly();

        // 客人關窗：盡快停下；Clash 已經被我們關掉時，要先開回來才會呼叫 done。
        void Cancel();
    }
}
