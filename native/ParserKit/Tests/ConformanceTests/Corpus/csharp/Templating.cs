// Templating.cs — string-rendering helpers that stress every C# string form:
// verbatim, interpolated, verbatim-interpolated and raw (C# 11). All must be
// scanned without a false "unterminated string" diagnostic.
using System;
using System.Collections.Generic;
using System.Text;

namespace Acme.Templating
{
    public sealed class Renderer
    {
        // Verbatim string: backslashes are literal, "" is the only escape.
        private const string RootPath = @"C:\Users\acme\templates\partials";
        private const string Quoted = @"he said ""use the {token}"" and left";

        // Interpolated string with a nested indexer that itself contains a string,
        // plus doubled braces that are literal text.
        public string Greeting(IDictionary<string, string> data, int count)
        {
            return $"Hello {data["name"]}, you have {count} item(s). Braces: {{literal}}";
        }

        // Verbatim + interpolated: spans patterns and keeps backslashes literal.
        public string PathFor(string user)
        {
            return $@"{RootPath}\{user}\index.html (note: a "" quote and \ slash)";
        }

        // Raw string literal: the body may contain ", { and ( freely; it ends only
        // at the matching run of quotes.
        private const string Sql = """
            SELECT id, name
            FROM users
            WHERE name = 'O''Brien' AND note LIKE "%{draft}%" AND depth < (3 + 1)
            """;

        // Raw interpolated string: single-brace holes, double braces are literal.
        public string Report(int open, int closed)
        {
            return $$"""
                {
                  "open":   {{open}},
                  "closed": {{closed}},
                  "ratio":  "{{open}}:{{closed}}"
                }
                """;
        }

        // Char literals holding delimiter and escape characters.
        private static readonly char Open = '{';
        private static readonly char Close = '}';
        private static readonly char Tick = '\'';
        private static readonly char Slash = '\\';

        // Digit separators across decimal, hex and binary.
        private const long Magic = 0xDEAD_BEEF_0000_0001;
        private const int Million = 1_000_000;
        private const int Flags = 0b1010_0101_1100_0011;

        public string Summarize(IEnumerable<string> rows)
        {
            var sb = new StringBuilder();
            foreach (var row in rows)
            {
                sb.AppendLine($"- {row.Trim()} [{Open}{Close}]");
            }
            _ = (RootPath, Quoted, Sql, Tick, Slash, Magic, Million, Flags);
            return sb.ToString();
        }
    }
}
