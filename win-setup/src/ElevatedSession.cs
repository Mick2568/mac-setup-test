using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.IO.Pipes;
using System.Security.Principal;

namespace Twmac.WinSetup
{
    // 介面這一側：用 runas 啟動自己的提升模式並接上管道。整個流程只跳一次詢問。
    internal sealed class ElevatedSession : IElevatedSession
    {
        private const int UserDeclined = 1223;
        private const int ConnectSeconds = 60;

        private readonly FileStream _selfLock;
        private readonly NamedPipeClientStream _pipe;
        private readonly LineChannel _channel;

        private ElevatedSession(FileStream selfLock, NamedPipeClientStream pipe)
        {
            _selfLock = selfLock;
            _pipe = pipe;
            _channel = new LineChannel(pipe);
        }

        // 使用者按「否」回 null；其他失敗丟例外。
        public static IElevatedSession Start(string mode, string selfPath)
        {
            string name = PipeLink.NewName();
            // 按住自己的檔案：提升權限完成前，別的程式不能改名再放一個假的上來。
            FileStream selfLock = new FileStream(selfPath, FileMode.Open, FileAccess.Read, FileShare.Read);
            bool connected = false;
            try
            {
                using (Process process = Launch(selfPath, Arguments(mode, name)))
                {
                    if (process == null) return null;
                    NamedPipeClientStream pipe = Connect(name, process);
                    connected = true;
                    return new ElevatedSession(selfLock, pipe);
                }
            }
            finally
            {
                if (!connected) selfLock.Dispose();
            }
        }

        private static string Arguments(string mode, string pipeName)
        {
            using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
            using (Process self = Process.GetCurrentProcess())
            {
                return ElevatedArgs.Flag + " " + mode + " " + pipeName + " " +
                    self.Id.ToString(CultureInfo.InvariantCulture) + " " + identity.User.Value;
            }
        }

        private static Process Launch(string selfPath, string arguments)
        {
            ProcessStartInfo info = new ProcessStartInfo(selfPath, arguments);
            info.UseShellExecute = true;
            info.Verb = "runas";
            info.WorkingDirectory = Environment.SystemDirectory;
            try
            {
                Process process = Process.Start(info);
                if (process == null) throw new InvalidOperationException("no process");
                return process;
            }
            catch (Win32Exception ex)
            {
                if (ex.NativeErrorCode == UserDeclined) return null;
                throw;
            }
        }

        private static NamedPipeClientStream Connect(string name, Process process)
        {
            // Anonymous：就算連到假的伺服端，對方也不能借用我們的身分。
            NamedPipeClientStream pipe = new NamedPipeClientStream(".", name, PipeDirection.InOut,
                PipeOptions.Asynchronous, TokenImpersonationLevel.Anonymous);
            DateTime deadline = DateTime.UtcNow.AddSeconds(ConnectSeconds);
            while (!pipe.IsConnected)
            {
                try { pipe.Connect(500); }
                catch (TimeoutException) { }
                catch (IOException) { System.Threading.Thread.Sleep(200); }
                if (!pipe.IsConnected && (process.HasExited || DateTime.UtcNow > deadline))
                {
                    pipe.Dispose();
                    throw new IOException("elevated process not ready");
                }
            }
            if (PipeLink.ServerIs(pipe, process.Id)) return pipe;
            pipe.Dispose();
            throw new IOException("unexpected pipe server");
        }

        public void Send(string message) { _channel.Send(message); }

        public string Receive(int timeoutMs) { return _channel.Receive(timeoutMs); }

        public void Dispose()
        {
            _pipe.Dispose();
            _selfLock.Dispose();
        }
    }
}
