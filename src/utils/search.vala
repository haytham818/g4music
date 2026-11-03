namespace G4 {

    //  Phonetic matching for search: pinyin (full syllables and initials), kana
    //  (hiragana/katakana/halfwidth are equivalent) and Hepburn romaji.
    [Compact]
    public class Search {

        //  Kana rows: "<kana>|<romaji syllables>"
        private const string[] KANA_ROWS = {
            "あいうえお|a i u e o",
            "かきくけこ|ka ki ku ke ko",
            "がぎぐげご|ga gi gu ge go",
            "さしすせそ|sa shi su se so",
            "ざじずぜぞ|za ji zu ze zo",
            "たちつてと|ta chi tsu te to",
            "だぢづでど|da ji zu de do",
            "なにぬねの|na ni nu ne no",
            "はひふへほ|ha hi fu he ho",
            "ばびぶべぼ|ba bi bu be bo",
            "ぱぴぷぺぽ|pa pi pu pe po",
            "まみむめも|ma mi mu me mo",
            "やゆよ|ya yu yo",
            "らりるれろ|ra ri ru re ro",
            "わをん|wa wo n",
            "ゔ|vu",
            "ゐ|i",
            "ゑ|e",
        };

        //  Digraphs, keyed by two kana runes: "<kana>|<romaji>"
        private const string[] KANA_DIGRAPHS = {
            "きゃ|kya", "きゅ|kyu", "きょ|kyo",
            "ぎゃ|gya", "ぎゅ|gyu", "ぎょ|gyo",
            "しゃ|sha", "しゅ|shu", "しょ|sho",
            "じゃ|ja", "じゅ|ju", "じょ|jo",
            "ちゃ|cha", "ちゅ|chu", "ちょ|cho",
            "にゃ|nya", "にゅ|nyu", "にょ|nyo",
            "ひゃ|hya", "ひゅ|hyu", "ひょ|hyo",
            "びゃ|bya", "びゅ|byu", "びょ|byo",
            "ぴゃ|pya", "ぴゅ|pyu", "ぴょ|pyo",
            "みゃ|mya", "みゅ|myu", "みょ|myo",
            "りゃ|rya", "りゅ|ryu", "りょ|ryo",
            "ふぁ|fa", "ふぃ|fi", "ふぇ|fe", "ふぉ|fo",
            "ゔぁ|va", "ゔぃ|vi", "ゔぇ|ve", "ゔぉ|vo",
            "うぃ|wi", "うぇ|we", "うぉ|wo",
            "てぃ|ti", "でぃ|di",
            "しぇ|she", "じぇ|je", "ちぇ|che",
        };

        private static HashTable<string, string> _kana_cache;
        private static HashTable<string, string> _romaji_cache;
        private static HashTable<string, string> _pinyin_cache;
        private static HashTable<string, string> _kana_romaji;

        private static bool _initialized = false;

        private static void ensure_initialized () {
            if (_initialized)
                return;

            _kana_cache = new HashTable<string, string> (str_hash, str_equal);
            _romaji_cache = new HashTable<string, string> (str_hash, str_equal);
            _pinyin_cache = new HashTable<string, string> (str_hash, str_equal);
            _kana_romaji = new HashTable<string, string> (str_hash, str_equal);

            for (var i = 0; i < KANA_ROWS.length; i++) {
                var row = KANA_ROWS[i];
                var separator = row.index_of ("|");
                var kana = row.substring (0, separator);
                var romaji = row.substring (separator + 1);
                var kana_index = 0;
                var romaji_index = 0;
                unichar c = 0;
                while (kana.get_next_char (ref kana_index, out c)) {
                    var end = romaji.index_of (" ", romaji_index);
                    if (end < 0)
                        end = romaji.length;
                    _kana_romaji[c.to_string ()] = romaji.substring (romaji_index, end - romaji_index);
                    romaji_index = end + 1;
                }
            }
            for (var i = 0; i < KANA_DIGRAPHS.length; i++) {
                var row = KANA_DIGRAPHS[i];
                var separator = row.index_of ("|");
                _kana_romaji[row.substring (0, separator)] = row.substring (separator + 1);
            }

            _initialized = true;
        }

        public static bool match (string term, string text) {
            ensure_initialized ();

            if (term.match_string (text, true))
                return true;

            var query = term.strip ();
            if (query.length == 0)
                return false;

            if (has_kana (query)) {
                var kana = kana_key (query);
                if (kana.length > 0 && kana_key (text).contains (kana))
                    return true;
            }

            var latin = latin_key (query);
            if (latin.length < 2)
                return false;

            if (romaji_key (text).contains (latin))
                return true;

            if (has_han (text)) {
                var pinyin = pinyin_key (text);
                var split = pinyin.index_of ("\n");
                if (split > 0
                        && (pinyin.substring (0, split).contains (latin)
                            || pinyin.substring (split + 1).contains (latin)))
                    return true;
            }

            return false;
        }

        private static bool has_kana (string text) {
            var index = 0;
            unichar c;
            while (text.get_next_char (ref index, out c)) {
                if ((c >= 0x3040 && c <= 0x309f)          // hiragana
                        || (c >= 0x30a0 && c <= 0x30ff)   // katakana
                        || (c >= 0xff66 && c <= 0xff9d))  // halfwidth katakana
                    return true;
            }
            return false;
        }

        private static bool has_han (string text) {
            var index = 0;
            unichar c;
            while (text.get_next_char (ref index, out c)) {
                if ((c >= 0x3400 && c <= 0x4dbf)
                        || (c >= 0x4e00 && c <= 0x9fff)
                        || (c >= 0xf900 && c <= 0xfaff))
                    return true;
            }
            return false;
        }

        //  NFKC, then katakana to hiragana.
        private static string kana_key (string text) {
            unowned string? cached = _kana_cache.lookup (text);
            if (cached != null)
                return (!)cached;

            var normalized = text.make_valid ().normalize (-1, GLib.NormalizeMode.NFKC);
            var builder = new StringBuilder ();
            var index = 0;
            unichar c;
            while (normalized.get_next_char (ref index, out c)) {
                if ((c >= 0x30a1 && c <= 0x30f6) || (c >= 0x30fd && c <= 0x30ff))
                    c -= 0x60;
                builder.append_unichar (c);
            }

            var key = builder.str;
            _kana_cache[text] = key;
            return key;
        }

        //  NFKD, keep ASCII letters only, lower case: strips accents, tone marks,
        //  fullwidth forms, spaces, digits and punctuation.
        private static string latin_key (string text) {
            var normalized = text.make_valid ().normalize (-1, GLib.NormalizeMode.NFKD);
            var builder = new StringBuilder ();
            var index = 0;
            unichar c;
            while (normalized.get_next_char (ref index, out c)) {
                if (c >= 0x41 && c <= 0x5a)
                    builder.append_c ((char) (c + 0x20));
                else if (c >= 0x61 && c <= 0x7a)
                    builder.append_c ((char) c);
            }
            return builder.str;
        }

        private static string romaji_key (string text) {
            unowned string? cached = _romaji_cache.lookup (text);
            if (cached != null)
                return (!)cached;

            var kana = kana_key (text);
            var builder = new StringBuilder ();
            var index = 0;
            var double_next = false;
            unichar c;
            while (kana.get_next_char (ref index, out c)) {
                if (c == 0x3063) {  // っ: double the next consonant
                    double_next = true;
                    continue;
                }
                if (c == 0x30fc) {  // ー: repeat the last vowel
                    append_last_vowel (builder);
                    continue;
                }

                var next_index = index;
                unichar next_c;
                if (kana.get_next_char (ref next_index, out next_c)) {
                    unowned string? digraph = _kana_romaji.lookup (c.to_string () + next_c.to_string ());
                    if (digraph != null) {
                        index = next_index;
                        if (double_next) {
                            builder.append (double_consonant ((!)digraph));
                            double_next = false;
                        } else {
                            builder.append ((!)digraph);
                        }
                        continue;
                    }
                }

                unowned string? romaji = _kana_romaji.lookup (c.to_string ());
                if (romaji != null) {
                    if (double_next) {
                        builder.append (double_consonant ((!)romaji));
                        double_next = false;
                    } else {
                        builder.append ((!)romaji);
                    }
                }
            }

            var key = builder.str;
            _romaji_cache[text] = key;
            return key;
        }

        private static string double_consonant (string romaji) {
            var c = romaji[0];
            if (c < 0x61 || c > 0x7a)
                return romaji;
            if (c == 0x61 || c == 0x69 || c == 0x75 || c == 0x65 || c == 0x6f)
                return romaji;
            return ((char) c).to_string () + romaji;
        }

        private static void append_last_vowel (StringBuilder builder) {
            var text = builder.str;
            for (var i = text.length - 1; i >= 0; i--) {
                var c = text[i];
                if (c == 0x61 || c == 0x69 || c == 0x75 || c == 0x65 || c == 0x6f) {
                    builder.append_c ((char) c);
                    return;
                }
            }
        }

        private static string pinyin_key (string text) {
            unowned string? cached = _pinyin_cache.lookup (text);
            if (cached != null)
                return (!)cached;

            var key = Pinyin.convert (text) ?? "";
            _pinyin_cache[text] = key;
            return key;
        }
    }
}
