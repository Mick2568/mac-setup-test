using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.IO.Pipes;
using System.Security.Principal;
using System.Threading;

namespace Twmac.WinSetup
{
    // 提升模式的命令列。任何一項格式不對就不做事。
    internal sealed class ElevatedArgs
    {
        public const string Flag = "--elevated";

        public readonly string Mode;
        public readonly string PipeName;
        public readonly int ParentPid;
        public readonly SecurityIdentifier User;

        private ElevatedArgs(string mode, string pipeName, int parentPid, SecurityIdentifier user)
        {
            Mode = mode;
            PipeName = pipeName;
            ParentPid = parentPid;
            User = user;
        }

        public static ElevatedArgs Parse(string[] args)
        {
            if (args == null || args.Length != 5 || args[0] != Flag) return null;
            if (args[1] != "full" && args[1] != "guard") return null;
            if (!PipeLink.ValidName(args[2])) return null;
            int pid;
            if (!int.TryParse(args[3], NumberStyles.None, CultureInfo.InvariantCulture, out pid) || pid <= 0)
                return null;
            if (!args[4].StartsWith("S-1-", StringComparison.Ordinal)) return null;
            try { return new ElevatedArgs(args[1], args[2], pid, new SecurityIdentifier(args[4])); }
            catch (ArgumentException) { return null; }
        }
    }

    internal static class ElevatedHost
    {
        private const int AcceptTimeoutMs = 60 * 1000;

        public static int Run(string[] args)
        {
            ElevatedArgs parsed = ElevatedArgs.Parse(args);
            if (parsed == null) return 64;
            if (!IsAdmin()) return 65;
            bool created;
            using (Mutex only = new Mutex(true, @"Global\TWMacSetupElevated", out created))
            {
                return created ? Serve(parsed) : 66;
            }
        }

        private static bool IsAdmin()
        {
            using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
            {
                return new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator);
            }
        }

        private static int Serve(ElevatedArgs parsed)
        {
            // 介面行程必須是同一支執行檔；先拿住它的控制代碼，避免編號被重用。
            using (Process parent = Process.GetProcessById(parsed.ParentPid))
            {
                IntPtr held = parent.Handle;
                if (held == IntPtr.Zero || !SamePath(parent.MainModule.FileName,
                    System.Reflection.Assembly.GetExecutingAssembly().Location)) return 67;
                using (NamedPipeServerStream server = PipeLink.CreateServer(parsed.PipeName, parsed.User))
                {
                    if (!PipeLink.Accept(server, parsed.ParentPid, AcceptTimeoutMs)) return 68;
                    ElevatedWorker worker = new ElevatedWorker(new RealAdminSystem(parent),
                        new LineChannel(server));
                    return worker.Run(parsed.Mode);
                }
            }
        }

        private static bool SamePath(string left, string right)
        {
            return string.Equals(Path.GetFullPath(left), Path.GetFullPath(right),
                StringComparison.OrdinalIgnoreCase);
        }
    }
}
