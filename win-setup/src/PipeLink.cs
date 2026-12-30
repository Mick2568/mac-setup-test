using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;
using Microsoft.Win32.SafeHandles;

namespace Twmac.WinSetup
{
    // 具名管道上的逐行訊息。
    internal sealed class LineChannel : IChannel
    {
        private const int MaxLine = 200;

        private readonly PipeStream _pipe;
        private readonly byte[] _one = new byte[1];
        private readonly List<byte> _line = new List<byte>();
        private IAsyncResult _pending;

        public LineChannel(PipeStream pipe) { _pipe = pipe; }

        public void Send(string message)
        {
            byte[] data = Encoding.UTF8.GetBytes(message + "\n");
            _pipe.Write(data, 0, data.Length);
            _pipe.Flush();
        }

        public string Receive(int timeoutMs)
        {
            DateTime deadline = DateTime.UtcNow.AddMilliseconds(timeoutMs);
            try
            {
                while (true)
                {
                    if (_pending == null) _pending = _pipe.BeginRead(_one, 0, 1, null, null);
                    int left = (int)Math.Max(0, (deadline - DateTime.UtcNow).TotalMilliseconds);
                    if (!_pending.AsyncWaitHandle.WaitOne(left)) return null;
                    int count = _pipe.EndRead(_pending);
                    _pending = null;
                    if (count == 0 || _line.Count > MaxLine) return null;
                    if (_one[0] != (byte)'\n')
                    {
                        _line.Add(_one[0]);
                        continue;
                    }
                    string text = Encoding.UTF8.GetString(_line.ToArray());
                    _line.Clear();
                    return text;
                }
            }
            catch (IOException) { return null; }
            catch (ObjectDisposedException) { return null; }
            catch (InvalidOperationException) { return null; }
        }
    }

    // 通道規則：提升行程開伺服端；兩邊都用系統回報的行程編號確認對方是誰。
    internal static class PipeLink
    {
        private const string Prefix = "twmac-setup-";

        private static readonly Regex Name =
            new Regex(@"\A" + Prefix + @"[0-9a-f]{32}\z", RegexOptions.CultureInvariant);

        public static string NewName() { return Prefix + ClashSettings.RandomHex(16); }

        public static bool ValidName(string name) { return name != null && Name.IsMatch(name); }

        // 只允許本機、指定的那個使用者；同名管道已存在時建立會失敗（執行個體上限 1）。
        public static NamedPipeServerStream CreateServer(string name, SecurityIdentifier user)
        {
            PipeSecurity security = new PipeSecurity();
            security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.NetworkSid, null),
                PipeAccessRights.FullControl, AccessControlType.Deny));
            security.AddAccessRule(new PipeAccessRule(user,
                PipeAccessRights.ReadWrite | PipeAccessRights.Synchronize, AccessControlType.Allow));
            security.AddAccessRule(new PipeAccessRule(
                new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null),
                PipeAccessRights.FullControl, AccessControlType.Allow));
            security.AddAccessRule(new PipeAccessRule(
                new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null),
                PipeAccessRights.FullControl, AccessControlType.Allow));
            return new NamedPipeServerStream(name, PipeDirection.InOut, 1, PipeTransmissionMode.Byte,
                PipeOptions.Asynchronous, 1024, 1024, security);
        }

        // 連上來的行程編號不是預期的介面行程就拒絕。
        public static bool Accept(NamedPipeServerStream server, int expectedPid, int timeoutMs)
        {
            IAsyncResult waiting = server.BeginWaitForConnection(null, null);
            if (!waiting.AsyncWaitHandle.WaitOne(timeoutMs)) return false;
            server.EndWaitForConnection(waiting);
            uint pid;
            return GetNamedPipeClientProcessId(server.SafePipeHandle, out pid) && pid == (uint)expectedPid;
        }

        public static bool ServerIs(PipeStream client, int expectedPid)
        {
            uint pid;
            return GetNamedPipeServerProcessId(client.SafePipeHandle, out pid) && pid == (uint)expectedPid;
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetNamedPipeClientProcessId(SafePipeHandle pipe, out uint processId);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetNamedPipeServerProcessId(SafePipeHandle pipe, out uint processId);
    }
}
