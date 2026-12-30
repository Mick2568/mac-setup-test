using System.Collections.Generic;
using System.IO;
using System.Security.AccessControl;

namespace Twmac.WinSetup
{
    // 解出內附檔案、核對指紋、按住不讓人改，用完刪掉。
    internal sealed class PayloadStore
    {
        private readonly string _directory;
        private readonly List<FileStream> _locks = new List<FileStream>();

        // security 為 null 時沿用上層權限（測試用）。
        public PayloadStore(string directory, DirectorySecurity security)
        {
            _directory = directory;
            if (security == null) Directory.CreateDirectory(directory);
            else Directory.CreateDirectory(directory, security);
        }

        public string PathOf(string name) { return Path.Combine(_directory, name); }

        // 指紋不符回 null，檔案立刻刪掉。
        public string Extract(Stream source, string name, string sha256)
        {
            if (source == null) return null;
            string path = PathOf(name);
            using (FileStream target = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                source.CopyTo(target);
            }
            // 只分享讀取：執行期間別的程式不能改、改名或刪除。
            FileStream held = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
            if (MachineBase.Sha256(held) != sha256)
            {
                held.Dispose();
                File.Delete(path);
                return null;
            }
            _locks.Add(held);
            return path;
        }

        public void Delete()
        {
            foreach (FileStream held in _locks) held.Dispose();
            _locks.Clear();
            DeleteDirectory(_directory);
        }

        // 子行程剛結束時檔案可能還被佔著，重試幾次；刪不掉下次執行再清。
        public static void DeleteDirectory(string directory)
        {
            for (int i = 0; i < 5; i++)
            {
                try
                {
                    if (Directory.Exists(directory)) Directory.Delete(directory, true);
                    return;
                }
                catch (IOException) { System.Threading.Thread.Sleep(500); }
                catch (System.UnauthorizedAccessException) { System.Threading.Thread.Sleep(500); }
            }
        }
    }
}
