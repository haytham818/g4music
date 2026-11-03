namespace G4 {

    public class LyricsSource : Object {
        public string name = "";

        public LyricsSource (string name) {
            this.name = name;
        }

        public virtual async Lyric? fetch (Music music, int64 duration_us, Settings settings, Cancellable? cancellable) throws Error {
            return null;
        }
    }

    //  Reads "<song>.lrc" (or "<song>.LRC") next to the music file.
    public class LocalLyricsSource : LyricsSource {
        public LocalLyricsSource () {
            base ("local");
        }

        public override async Lyric? fetch (Music music, int64 duration_us, Settings settings, Cancellable? cancellable) throws Error {
            var file = File.new_for_uri (music.uri);
            if (!file.is_native ())
                return null;
            var parent = file.get_parent ();
            var basename = file.get_basename ();
            if (parent == null || basename == null || ((!)basename).length == 0)
                return null;

            //  Sidecar naming: both "<file name>.lrc" (song.flac.lrc) and
            //  "<file stem>.lrc" (song.lrc) are in the wild, plus upper-case variants.
            var names = new GenericArray<string> (6);
            var name = (!)basename;
            names.add (name + ".lrc");
            var dot = name.last_index_of_char ('.');
            if (dot > 0)
                names.add (name.substring (0, dot) + ".lrc");
            var count = names.length;
            for (var i = 0; i < count; i++)
                names.add (names[i].substring (0, names[i].length - 4) + ".LRC");

            for (var i = 0; i < names.length; i++) {
                var lrc = ((!)parent).get_child (names[i]);
                uint8[] data;
                string? etag = null;
                try {
                    yield lrc.load_contents_async (cancellable, out data, out etag);
                } catch (Error e) {
                    if (cancellable != null && ((!)(cancellable)).is_cancelled ())
                        return null;
                    continue;
                }
                var text = LyricParser.decode (data);
                if (text.strip ().length == 0)
                    return null;
                return LyricParser.parse (text, "local");
            }

            //  No sidecar: embedded lyrics (Lyrics3v2 / MP4 "_lyr"). The project
            //  already parses those, GStreamer does not expose them on the player.
            var tags = yield run_async<Gst.TagList?> (() => parse_gst_tags (file));
            if (tags == null)
                return null;
            unowned string? embedded = null;
            if (!((!)(!)(tags)).peek_string_index (Gst.Tags.LYRICS, 0, out embedded)
                    || embedded == null || ((!)embedded).strip ().length == 0)
                return null;
            return LyricParser.parse ((!)embedded, "local");
        }
    }

    public class HttpResult : Object {
        public uint status = 0;
        public string body = "";
    }

    public class RankedCandidate : Object {
        public double score;
        public Json.Object object;

        public RankedCandidate (double score, Json.Object object) {
            this.score = score;
            this.object = object;
        }
    }

    //  Shared plumbing for HTTP lyric providers: one cancellable session per
    //  source, GET/POST helpers, JSON accessors and the title/artist/duration
    //  matcher every provider uses to reject the wrong song.
    public class OnlineLyricsSource : LyricsSource {
        //  Both durations are known: inside CLOSE_DURATION_US is a match, beyond
        //  MAX_DURATION_US the candidate is a different recording.
        protected const int64 CLOSE_DURATION_US = 2 * 1000000;
        protected const int64 MAX_DURATION_US = 10 * 1000000;
        //  LRCLIB drops records far from the closest duration it saw.
        protected const int64 FAR_DURATION_US = 8 * 1000000;
        protected const double MIN_TITLE_SIMILARITY = 0.5;
        protected const double MIN_ARTIST_SIMILARITY = 0.4;
        protected const double TITLE_WEIGHT = 100.0;
        protected const double ARTIST_WEIGHT = 50.0;
        protected const double DURATION_WEIGHT = 1000.0;

        private const string USER_AGENT = "G4Music/4.6.2 (https://github.com/haytham818/g4music)";

        private Soup.Session _session;

        protected OnlineLyricsSource (string name) {
            base (name);
            _session = new Soup.Session ();
            _session.user_agent = USER_AGENT;
            _session.timeout = 8;
            _session.idle_timeout = 30;
        }

        protected async HttpResult? get_async (string url, Cancellable? cancellable, string? referer = null) {
            for (var attempt = 0; attempt < 2; attempt++) {
                var msg = new Soup.Message ("GET", url);
                msg.request_headers.append ("Accept", "application/json");
                if (referer != null)
                    msg.request_headers.append ("Referer", (!)referer);
                var result = yield send_async (msg, cancellable);
                if (result == null)
                    return null;
                //  Respect Retry-After (seconds), capped, with a little jitter
                if (attempt == 0 && (((!)(result)).status == 429 || ((!)(result)).status == 503)) {
                    yield wait_async (retry_delay_ms (msg));
                    continue;
                }
                return result;
            }
            return null;
        }

        protected async HttpResult? post_async (string url, string payload, Cancellable? cancellable, string? referer = null) {
            var msg = new Soup.Message ("POST", url);
            msg.request_headers.append ("Accept", "application/json");
            if (referer != null)
                msg.request_headers.append ("Referer", (!)referer);
            msg.set_request_body_from_bytes ("application/json", new Bytes ((uint8[]) payload.data));
            return yield send_async (msg, cancellable);
        }

        private async HttpResult? send_async (Soup.Message msg, Cancellable? cancellable) {
            if (is_cancelled (cancellable))
                return null;
            try {
                var bytes = yield _session.send_and_read_async (msg, Priority.DEFAULT, cancellable);
                var result = new HttpResult ();
                result.status = msg.status_code;
                var data = bytes.get_data ();
                if (data != null)
                    result.body = LyricParser.decode ((!)(data));
                return result;
            } catch (Error e) {
                if (is_cancelled (cancellable))
                    return null;
                warning ("%s request failed: %s\n", name, e.message);
                return null;
            }
        }

        private static uint retry_delay_ms (Soup.Message msg) {
            uint seconds = 1;
            var retry_after = msg.response_headers.get_one ("Retry-After");
            if (retry_after != null && int.parse (((!)(retry_after)).strip ()) > 0)
                seconds = (uint) int.parse (((!)(retry_after)).strip ());
            if (seconds > 5)
                seconds = 5;
            return seconds * 1000 + (uint) Random.int_range (0, 500);
        }

        private async void wait_async (uint delay_ms) {
            Timeout.add (delay_ms, wait_async.callback);
            yield;
        }

        protected static bool is_cancelled (Cancellable? cancellable) {
            return cancellable != null && ((!)(cancellable)).is_cancelled ();
        }

        //  Search keywords: title plus artist, artist omitted when unknown.
        protected static string search_keyword (Music music) {
            var title = music.title.strip ();
            var artist = known_artist (music.artist);
            if (artist.length == 0)
                return title;
            return title + " " + artist;
        }

        protected static string known_artist (string artist) {
            return artist == UNKNOWN_ARTIST ? "" : artist.strip ();
        }

        //  Score a search result against the playing song. A negative score means
        //  the candidate must be rejected: clearly different title, clearly
        //  different artist (when both sides know one), or a duration more than
        //  MAX_DURATION_US away.
        protected static double candidate_score (Music music, int64 duration_us,
                string candidate_title, string candidate_artist, int64 candidate_duration_us) {
            var target_title = normalize (music.title);
            if (target_title.length == 0)
                return -1;

            var title_similarity = similarity (target_title, normalize (candidate_title));
            if (title_similarity < MIN_TITLE_SIMILARITY)
                return -1;

            var score = TITLE_WEIGHT * title_similarity;

            var target_artist = normalize (known_artist (music.artist));
            var artist = normalize (candidate_artist);
            if (target_artist.length > 0 && artist.length > 0) {
                var artist_similarity = similarity (target_artist, artist);
                //  The same act is often romanised in tags ("Yorushika") and
                //  native on the platform ("ヨルシカ"); a script mismatch is not
                //  evidence of a different artist.
                if (artist_similarity < MIN_ARTIST_SIMILARITY
                        && !different_script (target_artist, artist))
                    return -1;
                score += ARTIST_WEIGHT * artist_similarity;
            }

            if (duration_us > 0 && candidate_duration_us > 0) {
                var delta = duration_us > candidate_duration_us
                    ? duration_us - candidate_duration_us
                    : candidate_duration_us - duration_us;
                if (delta > MAX_DURATION_US)
                    return -1;
                if (delta <= CLOSE_DURATION_US) {
                    score += DURATION_WEIGHT;
                } else {
                    score += DURATION_WEIGHT * (1.0 - (double) (delta - CLOSE_DURATION_US)
                        / (double) (MAX_DURATION_US - CLOSE_DURATION_US));
                }
            } else {
                //  One side does not know the duration: weaker check, neutral score.
                score += DURATION_WEIGHT / 2;
            }
            return score;
        }

        protected static void sort_by_score (List<RankedCandidate> candidates) {
            candidates.sort ((a, b) => {
                if (a.score > b.score)
                    return -1;
                if (a.score < b.score)
                    return 1;
                return 0;
            });
        }

        //  Parse an LRC payload (and optional translation LRC) from a provider.
        protected static Lyric? build_lyric (string? raw, string? trans_raw, string source) {
            if (raw == null)
                return null;
            var text = ((!)(raw)).strip ();
            if (text.length == 0 || is_instrumental_notice (text))
                return null;

            var lyric = LyricParser.parse (text, source);
            if (!lyric.synced || lyric.lines.length () == 0)
                return null;

            if (trans_raw != null && ((!)(trans_raw)).strip ().length > 0)
                LyricParser.merge_translation (lyric, (!)(trans_raw));

            //  QQ marks untranslated lines with "//"; show nothing for those.
            foreach (var line in lyric.lines) {
                if (line.trans != null && ((!)(line.trans)).replace ("/", "").strip ().length == 0)
                    line.trans = null;
            }
            return lyric;
        }

        private static bool is_instrumental_notice (string text) {
            return text.contains ("此歌曲为没有填词的纯音乐")
                || text.contains ("纯音乐，请欣赏")
                || text.contains ("纯音乐, 请欣赏")
                || text.contains ("纯音乐，請欣賞");
        }

        protected static string decode_base64 (string? encoded) {
            if (encoded == null)
                return "";
            var text = ((!)(encoded)).strip ();
            if (text.length == 0)
                return "";
            return LyricParser.decode (Base64.decode (text));
        }

        protected static string artist_names (Json.Array? array) {
            if (array == null)
                return "";
            var builder = new StringBuilder ();
            var count = ((!)(array)).get_length ();
            for (uint i = 0; i < count; i++) {
                unowned var node = ((!)(array)).get_element (i);
                if (node.get_node_type () != Json.NodeType.OBJECT)
                    continue;
                var object = node.get_object ();
                if (object == null)
                    continue;
                var name = json_string ((!)(object), "name");
                if (name == null || ((!)(name)).strip ().length == 0)
                    continue;
                if (builder.str.length > 0)
                    builder.append (", ");
                builder.append ((!)(name));
            }
            return builder.str;
        }

        protected static Json.Node? parse_root (string body) {
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (body);
                return parser.get_root ();
            } catch (Error e) {
                return null;
            }
        }

        protected static Json.Object? parse_object (string body) {
            var root = parse_root (body);
            if (root == null || ((!)(root)).get_node_type () != Json.NodeType.OBJECT)
                return null;
            return ((!)(root)).get_object ();
        }

        protected static Json.Array? parse_array (string body) {
            var root = parse_root (body);
            if (root == null || ((!)(root)).get_node_type () != Json.NodeType.ARRAY)
                return null;
            return ((!)(root)).get_array ();
        }

        protected static Json.Object? object_member (Json.Object obj, string name) {
            unowned Json.Node? node = obj.get_member (name);
            if (node == null || ((!)(node)).get_node_type () != Json.NodeType.OBJECT)
                return null;
            return ((!)(node)).get_object ();
        }

        protected static Json.Array? array_member (Json.Object obj, string name) {
            unowned Json.Node? node = obj.get_member (name);
            if (node == null || ((!)(node)).get_node_type () != Json.NodeType.ARRAY)
                return null;
            return ((!)(node)).get_array ();
        }

        protected static string? json_string (Json.Object obj, string name) {
            unowned Json.Node? node = obj.get_member (name);
            if (node == null)
                return null;
            unowned var n = (!)node;
            if (n.get_node_type () != Json.NodeType.VALUE || n.get_value_type () != typeof (string))
                return null;
            return n.get_string ();
        }

        protected static int64 json_int (Json.Object obj, string name) {
            unowned Json.Node? node = obj.get_member (name);
            if (node == null)
                return 0;
            unowned var n = (!)node;
            if (n.get_node_type () != Json.NodeType.VALUE)
                return 0;
            var type = n.get_value_type ();
            if (type == typeof (int64) || type == typeof (int))
                return n.get_int ();
            if (type == typeof (double))
                return (int64) n.get_double ();
            //  Some providers (Kugou) return numeric ids as strings.
            if (type == typeof (string)) {
                var text = n.get_string ();
                return text != null ? int64.parse (((!)(text)).strip ()) : 0;
            }
            return 0;
        }

        protected static double json_double (Json.Object obj, string name) {
            unowned Json.Node? node = obj.get_member (name);
            if (node == null)
                return 0;
            unowned var n = (!)node;
            if (n.get_node_type () != Json.NodeType.VALUE)
                return 0;
            var type = n.get_value_type ();
            if (type != typeof (double) && type != typeof (int64) && type != typeof (int))
                return 0;
            return n.get_double ();
        }

        protected static bool json_bool (Json.Object obj, string name) {
            unowned Json.Node? node = obj.get_member (name);
            if (node == null)
                return false;
            unowned var n = (!)node;
            if (n.get_node_type () != Json.NodeType.VALUE || n.get_value_type () != typeof (bool))
                return false;
            return n.get_boolean ();
        }

        protected static double abs_double (double value) {
            return value < 0 ? -value : value;
        }

        //  NFKC-ish normalization for matching: lower case, drop bracketed suffixes
        //  ("(Live)", "(Remastered 2011)", ...), cut after "feat.", collapse spaces.
        protected static string normalize (string value) {
            var text = value.strip ().down ();
            foreach (var marker in new string[] { " feat.", " feat ", " ft.", " ft ", " featuring " }) {
                var index = text.index_of (marker);
                if (index > 0) {
                    text = text.substring (0, index);
                    break;
                }
            }

            var buf = new StringBuilder ();
            var depth = 0;
            var i = 0;
            unichar c;
            while (text.get_next_char (ref i, out c)) {
                if (c == '(' || c == '[' || c == '【' || c == '（') {
                    depth++;
                } else if (c == ')' || c == ']' || c == '】' || c == '）') {
                    if (depth > 0)
                        depth--;
                } else if (depth == 0) {
                    buf.append_unichar (c);
                }
            }

            var result = new StringBuilder ();
            foreach (var word in buf.str.split_set (" \t\r\n")) {
                if (word.length == 0)
                    continue;
                if (result.str.length > 0)
                    result.append_c (' ');
                result.append (word);
            }
            return result.str;
        }

        protected static double similarity (string a, string b) {
            if (a.length == 0 || b.length == 0)
                return 0;
            if (a == b)
                return 1;
            var tokens_a = a.split_set (" \t-_/&,.;:!?");
            var tokens_b = b.split_set (" \t-_/&,.;:!?");
            if (tokens_a.length == 0 || tokens_b.length == 0)
                return 0;

            var set = new GenericSet<string> (str_hash, str_equal);
            foreach (var token in tokens_b)
                set.add (token);
            var common = 0;
            foreach (var token in tokens_a) {
                if (set.contains (token))
                    common++;
            }
            var jaccard = (double) common / (double) (tokens_a.length + tokens_b.length - common);
            var contain = (a.contains (b) || b.contains (a)) ? 0.6 : 0.0;
            return jaccard > contain ? jaccard : contain;
        }

        //  One name written in kana/hanzi/hangul and the other only in Latin
        //  letters: the same act under two spellings, so the names cannot be
        //  compared token by token.
        protected static bool different_script (string a, string b) {
            return has_cjk (a) != has_cjk (b);
        }

        private static bool has_cjk (string text) {
            var i = 0;
            unichar c;
            while (text.get_next_char (ref i, out c)) {
                if ((c >= 0x3040 && c <= 0x30ff)      // kana
                        || (c >= 0x3400 && c <= 0x9fff)  // han
                        || (c >= 0xac00 && c <= 0xd7af)  // hangul
                        || (c >= 0xf900 && c <= 0xfaff))
                    return true;
            }
            return false;
        }
    }

    public class LrclibLyricsSource : OnlineLyricsSource {
        private const string URL_GET = "https://lrclib.net/api/get";
        private const string URL_SEARCH = "https://lrclib.net/api/search";

        public LrclibLyricsSource () {
            base ("lrclib");
        }

        public override async Lyric? fetch (Music music, int64 duration_us, Settings settings, Cancellable? cancellable) throws Error {
            var title = music.title.strip ();
            if (title.length == 0)
                return null;
            var prefer_synced = settings.get_boolean ("lyrics-prefer-synced");

            var result = yield get_async (build_get_url (music, duration_us), cancellable);
            if (is_cancelled (cancellable))
                return null;
            if (result == null)
                return null;
            var response = (!)result;
            if (response.status == 200) {
                var lyric = lyric_from_record (parse_object (response.body), prefer_synced);
                if (lyric != null)
                    return lyric;
                return null;
            }
            if (response.status != 404) {
                warning ("LRCLIB /get failed: %u\n", response.status);
                return null;
            }

            result = yield get_async (build_search_url (music), cancellable);
            if (is_cancelled (cancellable) || result == null)
                return null;
            response = (!)result;
            if (response.status != 200) {
                warning ("LRCLIB /search failed: %u\n", response.status);
                return null;
            }
            return best_match (response.body, music, duration_us, prefer_synced);
        }

        private static string build_get_url (Music music, int64 duration_us) {
            var url = new StringBuilder (URL_GET);
            url.append ("?track_name=");
            url.append (Uri.escape_string (music.title.strip ()));

            var artist = known_artist (music.artist);
            if (artist.length > 0) {
                url.append ("&artist_name=");
                url.append (Uri.escape_string (artist));
            }

            var album = music.album == UNKNOWN_ALBUM ? "" : music.album.strip ();
            if (album.length > 0) {
                url.append ("&album_name=");
                url.append (Uri.escape_string (album));
            }

            if (duration_us > 0) {
                url.append ("&duration=");
                url.append (((duration_us + 500000) / 1000000).to_string ());
            }
            return url.str;
        }

        private static string build_search_url (Music music) {
            var title = music.title.strip ();
            var artist = known_artist (music.artist);
            if (artist.length > 0) {
                return URL_SEARCH + "?track_name=" + Uri.escape_string (title)
                    + "&artist_name=" + Uri.escape_string (artist);
            }
            return URL_SEARCH + "?q=" + Uri.escape_string (title);
        }

        private Lyric? best_match (string body, Music music, int64 duration_us, bool prefer_synced) {
            var array = parse_array (body);
            if (array == null)
                return null;

            var count = ((!)(array)).get_length ();
            if (count == 0)
                return null;

            //  The same song may be returned as several versions (radio edit, live,
            //  album). Find the closest duration first so clearly wrong versions can
            //  be dropped instead of winning on a fuzzy title match.
            double min_delta = 1e30;
            for (uint i = 0; i < count; i++) {
                unowned var node = ((!)(array)).get_element (i);
                if (node.get_node_type () != Json.NodeType.OBJECT)
                    continue;
                var obj = node.get_object ();
                if (obj == null)
                    continue;
                var duration = json_double ((!)(obj), "duration");
                if (duration_us > 0 && duration > 0) {
                    var delta = abs_double (duration * 1000000.0 - duration_us);
                    if (delta < min_delta)
                        min_delta = delta;
                }
            }

            var candidates = new List<RankedCandidate> ();
            for (uint i = 0; i < count; i++) {
                unowned var node = ((!)(array)).get_element (i);
                if (node.get_node_type () != Json.NodeType.OBJECT)
                    continue;
                var obj = node.get_object ();
                if (obj == null)
                    continue;

                var duration = json_double ((!)(obj), "duration");
                //  A record much longer/shorter than the playing file is never right
                if (duration_us > 0 && duration > 0 && min_delta <= FAR_DURATION_US) {
                    var delta = abs_double (duration * 1000000.0 - duration_us);
                    if (delta > FAR_DURATION_US)
                        continue;
                }

                var score = candidate_score (music, duration_us,
                    json_string ((!)(obj), "trackName") ?? "",
                    json_string ((!)(obj), "artistName") ?? "",
                    (int64) (duration * 1000000.0));
                if (score < 0)
                    continue;
                candidates.append (new RankedCandidate (score, (!)(obj)));
            }
            sort_by_score (candidates);

            foreach (unowned var candidate in candidates) {
                var lyric = lyric_from_record (candidate.object, prefer_synced);
                if (lyric != null)
                    return lyric;
            }
            return null;
        }

        private static Lyric? lyric_from_record (Json.Object? object, bool prefer_synced) {
            if (object == null)
                return null;
            var obj = (!)object;
            if (json_bool (obj, "instrumental"))
                return null;

            var synced_raw = json_string (obj, "syncedLyrics");
            var plain_raw = json_string (obj, "plainLyrics");

            if (prefer_synced) {
                var lyric = parse_synced (synced_raw);
                if (lyric != null)
                    return lyric;
                lyric = parse_any (plain_raw);
                if (lyric != null)
                    return lyric;
            } else {
                var lyric = parse_any (plain_raw);
                if (lyric != null)
                    return lyric;
                lyric = parse_synced (synced_raw);
                if (lyric != null)
                    return lyric;
            }
            return null;
        }

        private static Lyric? parse_synced (string? raw) {
            if (raw == null || ((!)raw).strip ().length == 0)
                return null;
            var lyric = LyricParser.parse ((!)raw, "lrclib");
            if (lyric.synced && lyric.lines.length () > 0)
                return lyric;
            return null;
        }

        private static Lyric? parse_any (string? raw) {
            if (raw == null || ((!)raw).strip ().length == 0)
                return null;
            var lyric = LyricParser.parse ((!)raw, "lrclib");
            if (lyric.synced && lyric.lines.length () > 0)
                return lyric;
            if (lyric.plain != null && ((!)lyric.plain).strip ().length > 0)
                return lyric;
            return null;
        }
    }
}
