using System;
using System.Globalization;
using System.Text;
using System.Threading;

namespace Twmac.WinSetup
{
    // 測試機用主控台小程式（施工單 B）：跟 win-setup/src 的邏輯一起編譯，跑真的 DnsFlow。
    // 參數：check、repair yes、repair no；固定回 0，結果全部寫在標準輸出，一行一個欄位。
    internal static class LiveDns
    {
        private const int RepairTimeoutMs = 150 * 1000;

        private static int Main(string[] args)
        {
            try { Console.OutputEncoding = new UTF8Encoding(false); }
            catch { }
            try
            {
                if (args != null && args.Length == 1 && args[0] == "check")
                {
                    IDnsFlow flow = new DnsFlow(new RealSystem());
                    Print(flow.CheckOnly());
                    return 0;
                }
                if (args != null && args.Length == 2 && args[0] == "repair" &&
                    (args[1] == "yes" || args[1] == "no"))
                {
                    RunRepair(args[1] == "yes");
                    return 0;
                }
                Console.WriteLine("ERROR=usage");
                return 0;
            }
            catch
            {
                Console.WriteLine("ERROR=unexpected");
                return 0;
            }
        }

        private static void RunRepair(bool answerYes)
        {
            IDnsFlow flow = new DnsFlow(new RealSystem());
            ManualResetEvent finished = new ManualResetEvent(false);
            DnsResult result = null;
            Action<DnsResult> done = delegate(DnsResult value)
            {
                result = value;
                finished.Set();
            };
            Func<DnsQuestion, bool> ask = delegate(DnsQuestion question) { return answerYes; };
            bool started = flow.Start(delegate(DnsPhase phase) { },
                delegate(DnsItem item, DnsMark mark) { }, ask, done);
            if (!started)
            {
                Console.WriteLine("ERROR=already_running");
                return;
            }
            if (!finished.WaitOne(RepairTimeoutMs))
            {
                try { flow.Cancel(); }
                catch { }
                Console.WriteLine("ERROR=timeout");
                return;
            }
            if (result == null)
            {
                Console.WriteLine("ERROR=no_result");
                return;
            }
            Print(result);
        }

        private static void Print(DnsResult result)
        {
            if (result == null)
            {
                Console.WriteLine("ERROR=no_result");
                return;
            }
            for (int i = 0; i < 7; i++)
            {
                DnsMark mark = result.Marks != null && i < result.Marks.Length
                    ? result.Marks[i] : DnsMark.Waiting;
                Console.WriteLine("ITEM" + (i + 1).ToString(CultureInfo.InvariantCulture) + "=" + mark);
            }
            Console.WriteLine("OUTCOME=" + result.Outcome);
            Console.WriteLine("CODE=" + (result.ShortCode ?? string.Empty));
            string occupied = result.OccupiedBy == null ? "none" : (result.OccupiedBy.Length == 0 ? "unknown" : result.OccupiedBy);
            Console.WriteLine("OCCUPIED=" + occupied);
            String summary = (result.Summary ?? string.Empty).Replace("\r\n", "\n").Replace("\r", "\n");
            Console.WriteLine("SUMMARY=" + summary.Replace("\n", "\\n"));
        }
    }
}
