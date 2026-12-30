using System;
using System.IO;

namespace Twmac.WinSetup
{
    internal static class Channel
    {
        // 對方已經不在時回 false，不丟例外。
        public static bool TrySend(IChannel channel, string message)
        {
            try
            {
                channel.Send(message);
                return true;
            }
            catch (IOException) { return false; }
            catch (ObjectDisposedException) { return false; }
            catch (InvalidOperationException) { return false; }
        }
    }
}
