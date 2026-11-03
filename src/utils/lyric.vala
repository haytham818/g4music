namespace G4 {

    public class LyricLine : Object {
        public int64 time_us;
        public string text = "";
        public string? trans = null;

        public LyricLine (int64 time_us, string text) {
            this.time_us = time_us;
            this.text = text;
        }
    }

    public class Lyric : Object {
        public string source = "";
        public bool synced = false;
        public List<LyricLine> lines = new List<LyricLine> ();
        public string? plain = null;

        public int index_at (int64 position_us) {
            var count = (int) lines.length ();
            if (count == 0 || position_us < lines.nth_data (0).time_us)
                return -1;
            var low = 0;
            var high = count - 1;
            while (low < high) {
                var mid = low + (high - low + 1) / 2;
                if (lines.nth_data ((uint) mid).time_us <= position_us)
                    low = mid;
                else
                    high = mid - 1;
            }
            return low;
        }
    }

    public class LyricParser : Object {
        //  LRC timestamps: [mm:ss], [mm:ss.xx], [mm:ss.xxx], [mm:ss:xx]
        private const string TIME_PATTERN = "\\[(\\d{1,4}):(\\d{1,3})(?:[.:](\\d{1,4}))?\\]";
        //  Enhanced LRC word timing: <mm:ss.xx>
        private const string WORD_TIME_PATTERN = "<\\d{1,4}:\\d{1,3}(?:[.:]\\d{1,4})?>";
        private const string OFFSET_PATTERN = "\\[\\s*offset\\s*:\\s*([+-]?\\d+)\\s*\\]";

        //  Decode raw bytes as UTF-8, falling back to GB18030 (a common LRC encoding
        //  in Chinese music libraries), then Latin-1 so decoding can never fail.
        public static string decode (uint8[] data) {
            var len = (ssize_t) data.length;
            while (len > 0 && data[len - 1] == 0)
                len--;
            if (len <= 0)
                return "";

            unowned string raw = (string) data;
            try {
                //  g_convert validates the byte sequence when converting UTF-8 to UTF-8
                return GLib.convert (raw, len, "UTF-8", "UTF-8");
            } catch (Error e) {
            }
            try {
                return GLib.convert (raw, len, "UTF-8", "GB18030");
            } catch (Error e) {
            }
            try {
                return GLib.convert (raw, len, "UTF-8", "GBK");
            } catch (Error e) {
            }
            try {
                return GLib.convert (raw, len, "UTF-8", "ISO-8859-1");
            } catch (Error e) {
            }
            return "";
        }

        public static Lyric parse (string raw, string source) {
            var lyric = new Lyric ();
            lyric.source = source;
            var text = normalize_text (raw);
            if (text.length == 0)
                return lyric;

            var offset_us = (int64) parse_offset (text) * 1000;
            var parsed = new List<LyricLine> ();
            var has_timestamp = false;
            foreach (var line in text.split ("\n")) {
                var items = parse_line (line, offset_us);
                if (items == null)
                    continue;
                has_timestamp = true;
                foreach (unowned var item in (!)items)
                    parsed.append (item);
            }

            if (!has_timestamp) {
                lyric.synced = false;
                lyric.plain = text.strip ();
                return lyric;
            }

            //  GLib's list sort is stable, so equal timestamps keep the original order
            parsed.sort ((a, b) => {
                if (a.time_us < b.time_us)
                    return -1;
                if (a.time_us > b.time_us)
                    return 1;
                return 0;
            });
            lyric.synced = true;
            lyric.lines = (owned) parsed;
            return lyric;
        }

        public static void merge_translation (Lyric lyric, string? trans_raw) {
            if (trans_raw == null)
                return;
            var value = ((!)trans_raw).strip ();
            if (value.length == 0 || lyric.lines.length () == 0)
                return;

            var trans = parse ((!)trans_raw, lyric.source);
            if (!trans.synced || trans.lines.length () == 0)
                return;

            foreach (var line in lyric.lines) {
                LyricLine? best = null;
                int64 best_delta = 100001;
                foreach (var tline in trans.lines) {
                    var delta = tline.time_us > line.time_us
                        ? tline.time_us - line.time_us
                        : line.time_us - tline.time_us;
                    if (delta <= 100000 && delta < best_delta) {
                        best_delta = delta;
                        best = tline;
                    }
                }
                if (best != null && line.trans == null)
                    line.trans = ((!)best).text;
            }
        }

        private static string normalize_text (string raw) {
            var text = raw.replace ("\r\n", "\n").replace ("\r", "\n");
            if (text.has_prefix ("\uFEFF"))
                text = text.substring (3);
            return text;
        }

        private static int parse_offset (string text) {
            var offset_ms = 0;
            try {
                var regex = new Regex (OFFSET_PATTERN, RegexCompileFlags.CASELESS);
                MatchInfo info;
                if (regex.match (text, 0, out info)) {
                    do {
                        var value = info.fetch (1);
                        if (value != null)
                            offset_ms = int.parse ((!)value);
                    } while (info.next ());
                }
            } catch (RegexError e) {
            }
            return offset_ms;
        }

        private static List<LyricLine>? parse_line (string line, int64 offset_us) {
            int64[] times = {};
            var text_start = 0;
            try {
                var regex = new Regex (TIME_PATTERN);
                MatchInfo info;
                var start = 0;
                while (regex.match_full (line, -1, start, 0, out info)) {
                    int begin = 0, end = 0;
                    if (!info.fetch_pos (0, out begin, out end))
                        break;

                    var minutes = int.parse (info.fetch (1) ?? "0");
                    var seconds = int.parse (info.fetch (2) ?? "0");
                    var fraction = info.fetch (3);
                    int64 time_us = (int64) minutes * 60000000 + (int64) seconds * 1000000;
                    if (fraction != null) {
                        var digits = ((!)fraction).length;
                        var value = (int64) int.parse ((!)fraction);
                        if (digits == 1)
                            time_us += value * 100000;
                        else if (digits == 2)
                            time_us += value * 10000;
                        else if (digits == 3)
                            time_us += value * 1000;
                        else
                            time_us += value * 1000 / 10;
                    }
                    time_us -= offset_us;
                    if (time_us < 0)
                        time_us = 0;
                    times += time_us;
                    text_start = end;
                    start = end;
                }
            } catch (RegexError e) {
            }
            if (times.length == 0)
                return null;

            var text = line.substring (text_start).strip ();
            if (text.length > 0) {
                try {
                    var word_regex = new Regex (WORD_TIME_PATTERN);
                    text = word_regex.replace_literal (text, -1, 0, "", 0);
                } catch (RegexError e) {
                }
                text = text.strip ();
            }
            var result = new List<LyricLine> ();
            if (text.length == 0)
                return result;

            for (var i = 0; i < times.length; i++)
                result.append (new LyricLine (times[i], text));
            return result;
        }
    }
}
