using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;

namespace Twmac.NetGuard
{
    // 極簡 JSON：只為 config 與管道/命令列輸出使用，不引入外部程式庫。
    internal static class Json
    {
        public static string Quote(string value)
        {
            return "\"" + Escape(value) + "\"";
        }

        public static string Escape(string value)
        {
            if (value == null) return string.Empty;
            StringBuilder sb = new StringBuilder(value.Length + 8);
            for (int i = 0; i < value.Length; i++)
            {
                char c = value[i];
                switch (c)
                {
                    case '"': sb.Append("\\\""); break;
                    case '\\': sb.Append("\\\\"); break;
                    case '\b': sb.Append("\\b"); break;
                    case '\f': sb.Append("\\f"); break;
                    case '\n': sb.Append("\\n"); break;
                    case '\r': sb.Append("\\r"); break;
                    case '\t': sb.Append("\\t"); break;
                    default:
                        if (c < 0x20 || c > 0x7E)
                        {
                            sb.Append("\\u");
                            sb.Append(((int)c).ToString("x4", CultureInfo.InvariantCulture));
                        }
                        else
                        {
                            sb.Append(c);
                        }
                        break;
                }
            }
            return sb.ToString();
        }

        public static Dictionary<string, object> TryObject(string text)
        {
            try
            {
                return Parse(text) as Dictionary<string, object>;
            }
            catch
            {
                return null;
            }
        }

        public static string GetString(Dictionary<string, object> obj, string key)
        {
            object value;
            if (obj != null && obj.TryGetValue(key, out value) && value is string) return (string)value;
            return null;
        }

        public static bool GetBool(Dictionary<string, object> obj, string key, bool fallback)
        {
            object value;
            if (obj != null && obj.TryGetValue(key, out value) && value is bool) return (bool)value;
            return fallback;
        }

        public static List<object> GetArray(Dictionary<string, object> obj, string key)
        {
            object value;
            if (obj != null && obj.TryGetValue(key, out value)) return value as List<object>;
            return null;
        }

        public static object Parse(string text)
        {
            if (text == null) throw new FormatException("空的 JSON");
            int index = 0;
            object value = ParseValue(text, ref index);
            SkipWhitespace(text, ref index);
            if (index != text.Length) throw new FormatException("JSON 尾部有多餘內容");
            return value;
        }

        private static object ParseValue(string text, ref int index)
        {
            SkipWhitespace(text, ref index);
            if (index >= text.Length) throw new FormatException("JSON 意外結束");
            char c = text[index];
            if (c == '{') return ParseObject(text, ref index);
            if (c == '[') return ParseArray(text, ref index);
            if (c == '"') return ParseString(text, ref index);
            if (c == 't') { Expect(text, ref index, "true"); return true; }
            if (c == 'f') { Expect(text, ref index, "false"); return false; }
            if (c == 'n') { Expect(text, ref index, "null"); return null; }
            if (c == '-' || (c >= '0' && c <= '9')) return ParseNumber(text, ref index);
            throw new FormatException("無法解析 JSON 字元");
        }

        private static Dictionary<string, object> ParseObject(string text, ref int index)
        {
            Dictionary<string, object> obj = new Dictionary<string, object>();
            index++;
            SkipWhitespace(text, ref index);
            if (index < text.Length && text[index] == '}') { index++; return obj; }
            while (true)
            {
                SkipWhitespace(text, ref index);
                string key = ParseString(text, ref index);
                SkipWhitespace(text, ref index);
                if (index >= text.Length || text[index] != ':') throw new FormatException("JSON 缺少冒號");
                index++;
                obj[key] = ParseValue(text, ref index);
                SkipWhitespace(text, ref index);
                if (index >= text.Length) throw new FormatException("JSON 物件未結束");
                if (text[index] == ',') { index++; continue; }
                if (text[index] == '}') { index++; return obj; }
                throw new FormatException("JSON 物件格式錯誤");
            }
        }

        private static List<object> ParseArray(string text, ref int index)
        {
            List<object> list = new List<object>();
            index++;
            SkipWhitespace(text, ref index);
            if (index < text.Length && text[index] == ']') { index++; return list; }
            while (true)
            {
                list.Add(ParseValue(text, ref index));
                SkipWhitespace(text, ref index);
                if (index >= text.Length) throw new FormatException("JSON 陣列未結束");
                if (text[index] == ',') { index++; continue; }
                if (text[index] == ']') { index++; return list; }
                throw new FormatException("JSON 陣列格式錯誤");
            }
        }

        private static string ParseString(string text, ref int index)
        {
            if (index >= text.Length || text[index] != '"') throw new FormatException("JSON 缺少字串");
            index++;
            StringBuilder sb = new StringBuilder();
            while (index < text.Length)
            {
                char c = text[index++];
                if (c == '"') return sb.ToString();
                if (c == '\\')
                {
                    if (index >= text.Length) throw new FormatException("JSON 跳脫字元未結束");
                    char e = text[index++];
                    switch (e)
                    {
                        case '"': sb.Append('"'); break;
                        case '\\': sb.Append('\\'); break;
                        case '/': sb.Append('/'); break;
                        case 'b': sb.Append('\b'); break;
                        case 'f': sb.Append('\f'); break;
                        case 'n': sb.Append('\n'); break;
                        case 'r': sb.Append('\r'); break;
                        case 't': sb.Append('\t'); break;
                        case 'u':
                            if (index + 4 > text.Length) throw new FormatException("JSON Unicode 跳脫不完整");
                            sb.Append((char)int.Parse(text.Substring(index, 4), NumberStyles.HexNumber,
                                CultureInfo.InvariantCulture));
                            index += 4;
                            break;
                        default: throw new FormatException("不支援的 JSON 跳脫");
                    }
                }
                else
                {
                    sb.Append(c);
                }
            }
            throw new FormatException("JSON 字串未結束");
        }

        private static double ParseNumber(string text, ref int index)
        {
            int start = index;
            if (index < text.Length && text[index] == '-') index++;
            while (index < text.Length && ((text[index] >= '0' && text[index] <= '9') ||
                   text[index] == '.' || text[index] == 'e' || text[index] == 'E' ||
                   text[index] == '+' || text[index] == '-'))
            {
                index++;
            }
            return double.Parse(text.Substring(start, index - start), CultureInfo.InvariantCulture);
        }

        private static void Expect(string text, ref int index, string word)
        {
            if (index + word.Length > text.Length ||
                string.CompareOrdinal(text, index, word, 0, word.Length) != 0)
            {
                throw new FormatException("JSON 常值錯誤");
            }
            index += word.Length;
        }

        private static void SkipWhitespace(string text, ref int index)
        {
            while (index < text.Length && (text[index] == ' ' || text[index] == '\t' ||
                   text[index] == '\r' || text[index] == '\n'))
            {
                index++;
            }
        }
    }
}
