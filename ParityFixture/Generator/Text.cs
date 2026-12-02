using System;
using System.Collections.Generic;
using System.Text;
using Newtonsoft.Json.Linq;

/// <summary>Input string expansion and output checks shared by the vector sections and the scenarios.</summary>
internal static class Text {
    /// <summary>A string, null, or an array of parts: each part a string or {"repeat": s, "count": n}.</summary>
    public static string Expand(JToken token) {
        if (token == null || token.Type == JTokenType.Null) {
            return null;
        }
        if (token.Type == JTokenType.String) {
            return (string)token;
        }
        if (!(token is JArray parts)) {
            throw new FormatException("expected a string, null or an array of parts at " + token.Path);
        }
        var sb = new StringBuilder();
        foreach (JToken part in parts) {
            if (part.Type == JTokenType.String) {
                sb.Append((string)part);
                continue;
            }
            var repeat = (JObject)part;
            string unit = (string)repeat["repeat"];
            int count = (int)repeat["count"];
            for (int i = 0; i < count; i++) {
                sb.Append(unit);
            }
        }
        return sb.ToString();
    }

    public static JToken ExpandedValue(JToken token) {
        string text = Expand(token);
        if (text == null) {
            return JValue.CreateNull();
        }
        return text;
    }

    public static JArray Utf16Units(string value) {
        var units = new JArray();
        foreach (char c in value) {
            units.Add((int)c);
        }
        return units;
    }

    public static string Utf8Hex(string value) {
        var sb = new StringBuilder();
        foreach (byte b in Encoding.UTF8.GetBytes(value)) {
            sb.Append(b.ToString("x2"));
        }
        return sb.ToString();
    }

    public static bool HasLoneSurrogate(string value) {
        if (value == null) {
            return false;
        }
        for (int i = 0; i < value.Length; i++) {
            if (char.IsHighSurrogate(value[i])) {
                if (i + 1 < value.Length && char.IsLowSurrogate(value[i + 1])) {
                    i++;
                    continue;
                }
                return true;
            }
            if (char.IsLowSurrogate(value[i])) {
                return true;
            }
        }
        return false;
    }

    public static void AssertNoLoneSurrogates(JToken token, string path) {
        switch (token) {
            case JObject obj:
                foreach (KeyValuePair<string, JToken> pair in obj) {
                    if (HasLoneSurrogate(pair.Key)) {
                        throw new InvalidOperationException("lone surrogate in a key at " + path);
                    }
                    AssertNoLoneSurrogates(pair.Value, path + "." + pair.Key);
                }
                break;
            case JArray array:
                for (int i = 0; i < array.Count; i++) {
                    AssertNoLoneSurrogates(array[i], path + "[" + i + "]");
                }
                break;
            case JValue value when value.Type == JTokenType.String:
                if (HasLoneSurrogate((string)value)) {
                    throw new InvalidOperationException("lone surrogate in a string at " + path);
                }
                break;
        }
    }
}
