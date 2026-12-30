using System;
using System.Collections.Generic;
using System.Text;

namespace Twmac.WinSetup
{
    // 設定檔逐行編輯：只改目標鍵的值（沒有就補在正確位置），其他文字、註解、換行與 BOM 原樣保留。
    // tun: {…} 單行寫法只在能安全拆解時修改，否則回 null，不動原檔。
    internal static class YamlEdit
    {
        private struct Span
        {
            public bool Empty;
            public int Start;
            public int End;
            public char Quote;
            public string Value;
        }

        public static string GetTop(string text, string key)
        {
            if (text == null || key == null) return null;
            string body = StripBom(text);
            List<string> lines = SplitLines(body);
            int index = FindTopKey(lines, key);
            if (index < 0) return null;
            string content = Content(lines[index]);
            Span span;
            if (!TryParseValue(content, key.Length, out span)) return null;
            return span.Empty ? null : span.Value;
        }

        public static string GetTun(string text, string key)
        {
            if (text == null || key == null) return null;
            List<string> lines = SplitLines(StripBom(text));
            int tun = FindTopKey(lines, "tun");
            if (tun < 0) return null;
            string content = Content(lines[tun]);
            string after = content.Substring(4).TrimStart(' ', '\t');
            if (after.StartsWith("{", StringComparison.Ordinal)) return GetInline(content, key);
            if (after.Length != 0 && after[0] != '#') return null;
            int end = BlockEnd(lines, tun);
            for (int i = tun + 1; i < end; i++)
            {
                string line = Content(lines[i]);
                string trimmed = line.TrimStart(' ', '\t');
                if (trimmed.Length == 0 || trimmed[0] == '#' || line.Length == trimmed.Length) continue;
                if (!trimmed.StartsWith(key + ":", StringComparison.Ordinal)) continue;
                int colon = line.Length - trimmed.Length + key.Length;
                Span span;
                if (!TryParseValue(line, colon, out span)) return null;
                return span.Empty ? null : span.Value;
            }
            return null;
        }

        public static string SetTop(string text, string key, string value)
        {
            if (text == null || key == null || value == null) return null;
            bool bom;
            string body = SplitBom(text, out bom);
            List<string> lines = SplitLines(body);
            int index = FindTopKey(lines, key);
            if (index >= 0)
            {
                string eol = Eol(lines[index]);
                string content = Content(lines[index]);
                Span span;
                if (!TryParseValue(content, key.Length, out span)) return null;
                lines[index] = PutValue(content, key.Length, span, value) + eol;
            }
            else
            {
                AppendLine(lines, key + ": " + value, DetectEol(body));
            }
            return (bom ? "\uFEFF" : "") + Join(lines);
        }

        public static string SetTun(string text, string key, string value)
        {
            if (text == null || key == null || value == null) return null;
            bool bom;
            string body = SplitBom(text, out bom);
            List<string> lines = SplitLines(body);
            string eol = DetectEol(body);
            int tun = FindTopKey(lines, "tun");
            if (tun < 0)
            {
                AppendLine(lines, "tun:", eol);
                AppendLine(lines, "  " + key + ": " + value, eol);
                return (bom ? "\uFEFF" : "") + Join(lines);
            }
            string content = Content(lines[tun]);
            string after = content.Substring(4).TrimStart(' ', '\t');
            if (after.StartsWith("{", StringComparison.Ordinal))
            {
                string changed = SetInline(content, key, value);
                if (changed == null) return null;
                lines[tun] = changed + Eol(lines[tun]);
                return (bom ? "\uFEFF" : "") + Join(lines);
            }
            if (after.Length != 0 && after[0] != '#') return null;
            string result = SetBlock(lines, body, tun, key, value, eol);
            if (result == null) return null;
            return (bom ? "\uFEFF" : "") + result;
        }

        private static string SetBlock(List<string> lines, string body, int tun, string key, string value, string eol)
        {
            int end = BlockEnd(lines, tun);
            for (int i = tun + 1; i < end; i++)
            {
                string line = Content(lines[i]);
                string trimmed = line.TrimStart(' ', '\t');
                if (trimmed.Length == 0 || trimmed[0] == '#' || line.Length == trimmed.Length) continue;
                if (!trimmed.StartsWith(key + ":", StringComparison.Ordinal)) continue;
                int colon = line.Length - trimmed.Length + key.Length;
                Span span;
                if (!TryParseValue(line, colon, out span)) return null;
                string saved = Eol(lines[i]);
                lines[i] = PutValue(line, colon, span, value) + saved;
                return Join(lines);
            }
            string indent = "  ";
            for (int i = tun + 1; i < end; i++)
            {
                string line = Content(lines[i]);
                string trimmed = line.TrimStart(' ', '\t');
                if (trimmed.Length == 0 || trimmed[0] == '#' || line.Length == trimmed.Length) continue;
                indent = line.Substring(0, line.Length - trimmed.Length);
                break;
            }
            InsertLine(lines, end, indent + key + ": " + value, eol);
            return Join(lines);
        }

        private static string SetInline(string content, string key, string value)
        {
            int open = content.IndexOf('{', 4);
            if (open < 0) return null;
            int close = FindInlineClose(content, open);
            if (close < 0) return null;
            string tail = content.Substring(close + 1).TrimStart(' ', '\t');
            if (tail.Length != 0 && tail[0] != '#') return null;
            string inner = content.Substring(open + 1, close - open - 1);
            List<string> parts;
            if (!SplitFlow(inner, out parts)) return null;
            bool matched = false;
            for (int i = 0; i < parts.Count; i++)
            {
                string changed;
                bool hit;
                if (!TryEditFlowPart(parts[i], key, value, out changed, out hit)) return null;
                if (hit && !matched) { parts[i] = changed; matched = true; }
                else if (hit) return null; // 重複鍵不猜
            }
            string newInner = matched ? string.Join(",", parts.ToArray()) : AddFlowPart(inner, key, value);
            if (newInner == null) return null;
            return content.Substring(0, open + 1) + newInner + content.Substring(close);
        }

        private static string GetInline(string content, string key)
        {
            int open = content.IndexOf('{', 4);
            if (open < 0) return null;
            int close = FindInlineClose(content, open);
            if (close < 0) return null;
            string inner = content.Substring(open + 1, close - open - 1);
            List<string> parts;
            if (!SplitFlow(inner, out parts)) return null;
            string found = null;
            foreach (string part in parts)
            {
                int colon = FindFlowColon(part);
                if (colon < 0) continue;
                if (UnquoteKey(part.Substring(0, colon).Trim()) != key) continue;
                Span span;
                if (!TryParseFlowValue(part, colon, out span) || span.Empty) return null;
                if (found != null) return null;
                found = span.Value;
            }
            return found;
        }

        private static int FindInlineClose(string text, int open)
        {
            char quote = '\0';
            for (int i = open + 1; i < text.Length; i++)
            {
                char c = text[i];
                if (quote != '\0')
                {
                    if (quote == '"' && c == '\\') { i++; continue; }
                    if (c == quote) quote = '\0';
                    continue;
                }
                if (c == '"' || c == '\'') { quote = c; continue; }
                if (c == '{' || c == '[' || c == ']') return -1; // 巢狀不碰
                if (c == '}') return i;
                if (c == '\r' || c == '\n') return -1;
            }
            return -1;
        }

        private static bool SplitFlow(string inner, out List<string> parts)
        {
            parts = new List<string>();
            char quote = '\0';
            int start = 0;
            for (int i = 0; i < inner.Length; i++)
            {
                char c = inner[i];
                if (quote != '\0')
                {
                    if (quote == '"' && c == '\\') { i++; continue; }
                    if (c == quote)
                    {
                        if (quote == '\'' && i + 1 < inner.Length && inner[i + 1] == '\'') { i++; continue; }
                        quote = '\0';
                    }
                    continue;
                }
                if (c == '"' || c == '\'') { quote = c; continue; }
                if (c == '{' || c == '}' || c == '[' || c == ']') return false;
                if (c == ',') { parts.Add(inner.Substring(start, i - start)); start = i + 1; }
            }
            if (quote != '\0') return false;
            parts.Add(inner.Substring(start));
            return true;
        }

        private static int FindFlowColon(string part)
        {
            char quote = '\0';
            for (int i = 0; i < part.Length; i++)
            {
                char c = part[i];
                if (quote != '\0')
                {
                    if (quote == '"' && c == '\\') { i++; continue; }
                    if (c == quote) quote = '\0';
                    continue;
                }
                if (c == '"' || c == '\'') { quote = c; continue; }
                if (c == ':') return i;
            }
            return -1;
        }

        private static bool TryEditFlowPart(string part, string key, string value, out string changed, out bool hit)
        {
            changed = null;
            hit = false;
            if (part.Trim().Length == 0) return true;
            int colon = FindFlowColon(part);
            if (colon < 0) return false;
            if (UnquoteKey(part.Substring(0, colon).Trim()) != key) return true;
            Span span;
            if (!TryParseFlowValue(part, colon, out span)) return false;
            changed = PutValue(part, colon, span, value);
            hit = true;
            return true;
        }

        // 單行流程映射內的值：只允許簡單純量或單層引號，不容許巢狀。
        private static bool TryParseFlowValue(string part, int colon, out Span span)
        {
            span = new Span();
            int start = colon + 1;
            while (start < part.Length && (part[start] == ' ' || part[start] == '\t')) start++;
            int end = part.Length;
            while (end > start && (part[end - 1] == ' ' || part[end - 1] == '\t')) end--;
            if (start >= end) { span.Empty = true; span.Start = start; span.End = start; return true; }
            char c = part[start];
            if (c == '"' || c == '\'')
            {
                int j = start + 1;
                while (j < end)
                {
                    if (c == '"' && part[j] == '\\') { j += 2; continue; }
                    if (part[j] == c)
                    {
                        if (c == '\'' && j + 1 < end && part[j + 1] == '\'') { j += 2; continue; }
                        break;
                    }
                    j++;
                }
                if (j >= end || part[j] != c) return false;
                if (j + 1 != end) return false;
                span.Start = start; span.End = end; span.Quote = c;
                span.Value = part.Substring(start + 1, j - start - 1);
                return true;
            }
            span.Start = start; span.End = end; span.Quote = '\0';
            span.Value = part.Substring(start, end - start);
            return true;
        }

        private static string AddFlowPart(string inner, string key, string value)
        {
            string entry = key + ": " + value;
            if (inner.Trim().Length == 0) return " " + entry + " ";
            int trailing = 0;
            while (trailing < inner.Length && (inner[inner.Length - 1 - trailing] == ' ' ||
                inner[inner.Length - 1 - trailing] == '\t')) trailing++;
            string head = inner.Substring(0, inner.Length - trailing);
            string tail = inner.Substring(inner.Length - trailing);
            if (head.TrimEnd().EndsWith(",", StringComparison.Ordinal)) return head + " " + entry + tail;
            return head + ", " + entry + tail;
        }

        private static string UnquoteKey(string key)
        {
            if (key.Length >= 2)
            {
                char a = key[0], b = key[key.Length - 1];
                if ((a == '"' || a == '\'') && a == b) return key.Substring(1, key.Length - 2);
            }
            return key;
        }

        private static string PutValue(string content, int colon, Span span, string value)
        {
            if (span.Empty)
            {
                bool gap = content.Length > colon + 1 && (content[colon + 1] == ' ' || content[colon + 1] == '\t');
                if (span.Start >= content.Length) return content + (gap ? "" : " ") + value;
                if (content[span.Start] == '#')
                {
                    bool before = span.Start > 0 && (content[span.Start - 1] == ' ' || content[span.Start - 1] == '\t');
                    return content.Substring(0, span.Start) + (before ? "" : " ") + value + " " +
                        content.Substring(span.Start);
                }
                return content.Substring(0, span.Start) + value + content.Substring(span.Start);
            }
            string token = span.Quote != '\0' ? span.Quote + value + span.Quote : value;
            return content.Substring(0, span.Start) + token + content.Substring(span.End);
        }

        private static bool TryParseValue(string content, int colon, out Span span)
        {
            span = new Span();
            int i = colon + 1;
            while (i < content.Length && (content[i] == ' ' || content[i] == '\t')) i++;
            if (i >= content.Length || content[i] == '#')
            {
                span.Empty = true; span.Start = i; span.End = i;
                return true;
            }
            char c = content[i];
            if (c == '"' || c == '\'')
            {
                int j = i + 1;
                while (j < content.Length)
                {
                    if (c == '"' && content[j] == '\\') { j += 2; continue; }
                    if (content[j] == c)
                    {
                        if (c == '\'' && j + 1 < content.Length && content[j + 1] == '\'') { j += 2; continue; }
                        break;
                    }
                    j++;
                }
                if (j >= content.Length || content[j] != c) return false;
                int k = j + 1;
                while (k < content.Length && (content[k] == ' ' || content[k] == '\t')) k++;
                if (k < content.Length && content[k] != '#') return false;
                span.Start = i; span.End = j + 1; span.Quote = c;
                span.Value = content.Substring(i + 1, j - i - 1);
                return true;
            }
            int comment = content.Length;
            for (int k = i; k < content.Length; k++)
            {
                if (content[k] == '#' && (k == i || content[k - 1] == ' ' || content[k - 1] == '\t'))
                {
                    comment = k;
                    break;
                }
            }
            int end = comment;
            while (end > i && (content[end - 1] == ' ' || content[end - 1] == '\t')) end--;
            if (end == i) return false;
            span.Start = i; span.End = end; span.Quote = '\0';
            span.Value = content.Substring(i, end - i);
            return true;
        }

        private static int FindTopKey(List<string> lines, string key)
        {
            for (int i = 0; i < lines.Count; i++)
            {
                if (Content(lines[i]).StartsWith(key + ":", StringComparison.Ordinal)) return i;
            }
            return -1;
        }

        private static int BlockEnd(List<string> lines, int tun)
        {
            int i = tun + 1;
            for (; i < lines.Count; i++)
            {
                string content = Content(lines[i]);
                if (content.Trim().Length == 0) continue;
                if (content[0] == '#' || content[0] == ' ' || content[0] == '\t') continue;
                break;
            }
            return i;
        }

        private static void AppendLine(List<string> lines, string content, string eol)
        {
            if (lines.Count > 0 && Eol(lines[lines.Count - 1]).Length == 0)
                lines[lines.Count - 1] = lines[lines.Count - 1] + eol;
            lines.Add(content + eol);
        }

        private static void InsertLine(List<string> lines, int index, string content, string eol)
        {
            if (index >= lines.Count)
            {
                AppendLine(lines, content, eol);
                return;
            }
            lines.Insert(index, content + eol);
        }

        private static string SplitBom(string text, out bool bom)
        {
            bom = text.Length > 0 && text[0] == '\uFEFF';
            return bom ? text.Substring(1) : text;
        }

        private static string StripBom(string text) { return text.Length > 0 && text[0] == '\uFEFF' ? text.Substring(1) : text; }

        private static List<string> SplitLines(string text)
        {
            List<string> lines = new List<string>();
            int i = 0;
            while (i < text.Length)
            {
                int j = i;
                while (j < text.Length && text[j] != '\r' && text[j] != '\n') j++;
                if (j < text.Length)
                {
                    if (text[j] == '\r' && j + 1 < text.Length && text[j + 1] == '\n') j += 2;
                    else j++;
                }
                lines.Add(text.Substring(i, j - i));
                i = j;
            }
            return lines;
        }

        private static string Content(string line)
        {
            int end = line.Length;
            while (end > 0 && (line[end - 1] == '\r' || line[end - 1] == '\n')) end--;
            return line.Substring(0, end);
        }

        private static string Eol(string line)
        {
            int end = line.Length;
            while (end > 0 && (line[end - 1] == '\r' || line[end - 1] == '\n')) end--;
            return line.Substring(end);
        }

        private static string DetectEol(string text)
        {
            int crlf = text.IndexOf("\r\n", StringComparison.Ordinal);
            if (crlf >= 0) return "\r\n";
            if (text.IndexOf('\n') >= 0) return "\n";
            if (text.IndexOf('\r') >= 0) return "\r";
            return "\n";
        }

        private static string Join(List<string> lines)
        {
            StringBuilder sb = new StringBuilder();
            foreach (string line in lines) sb.Append(line);
            return sb.ToString();
        }
    }
}
