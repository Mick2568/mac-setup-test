using System;
using System.Collections.Generic;

namespace Twmac.WinSetup
{
    // 只讀 Clash 的 profiles.yaml 需要的欄位（current、每項的 uid／type／url）。
    internal sealed class ClashProfiles
    {
        private sealed class Item
        {
            public string Uid;
            public string Type;
            public string Url;
        }

        // Clash 自己產生的附屬項目類型。
        private static readonly string[] GeneratedTypes = { "merge", "script", "rules", "proxies", "groups" };

        private string _current;
        private readonly List<Item> _items = new List<Item>();

        public static ClashProfiles Parse(string text)
        {
            ClashProfiles result = new ClashProfiles();
            if (text == null) return result;
            Item item = null;
            foreach (string raw in text.Split('\n'))
            {
                string line = raw.TrimEnd('\r');
                if (line.StartsWith("current:", StringComparison.Ordinal))
                {
                    result._current = Value(line, "current:");
                }
                else if (line.StartsWith("- ", StringComparison.Ordinal))
                {
                    item = new Item();
                    result._items.Add(item);
                    Assign(item, line.Substring(2));
                }
                else if (item != null && line.StartsWith("  ", StringComparison.Ordinal) &&
                    line.Length > 2 && line[2] != ' ')
                {
                    Assign(item, line.Substring(2));
                }
            }
            return result;
        }

        private static void Assign(Item item, string field)
        {
            if (field.StartsWith("uid:", StringComparison.Ordinal)) item.Uid = Value(field, "uid:");
            else if (field.StartsWith("type:", StringComparison.Ordinal)) item.Type = Value(field, "type:");
            else if (field.StartsWith("url:", StringComparison.Ordinal)) item.Url = Value(field, "url:");
        }

        private static string Value(string line, string key)
        {
            string value = line.Substring(key.Length).Trim().Trim('\'', '"');
            return value.Length == 0 || value == "null" || value == "~" ? null : value;
        }

        public bool Has(string url)
        {
            return _items.Exists(delegate(Item i) { return i.Url == url; });
        }

        public bool IsCurrent(string url)
        {
            return _current != null &&
                _items.Exists(delegate(Item i) { return i.Uid == _current && i.Url == url; });
        }

        public bool HasRemote
        {
            get { return _items.Exists(delegate(Item i) { return i.Type == "remote"; }); }
        }

        // 不是我們匯入的東西（本機設定檔、別家訂閱、看不懂的類型）就算客人自己的。
        public bool HasForeign
        {
            get
            {
                return _items.Exists(delegate(Item i)
                {
                    if (i.Type == "remote") return Inputs.SubscriptionUrl(i.Url) == null;
                    return Array.IndexOf(GeneratedTypes, i.Type) < 0;
                });
            }
        }
    }
}
