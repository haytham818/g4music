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

    private class HttpResult : Object {
        public uint status = 0;
        public string body = "";
    }

    public class LrclibLyricsSource : LyricsSource {
        private const string URL_GET = "https://lrclib.net/api/get";
        private const string URL_SEARCH = "https://lrclib.net/api/search";
        private const int64 CLOSE_DURATION_US = 2 * 1000000;
        private const int64 FAR_DURATION_US = 8 * 1000000;

        private Soup.Session _session;

        public LrclibLyricsSource () {
            base ("lrclib");
            _session = new Soup.Session ();
            _session.user_agent = "G4Music/4.6.2 (https://github.com/haytham818/g4music)";
            _session.timeout = 8;
            _session.idle_timeout = 30;
        }

        public override async Lyric? fetch (Music music, int64 duration_us, Settings settings, Cancellable? cancellable) throws Error {
            var title = music.title.strip ();
            if (title.length == 0)
                return null;
            var prefer_synced = settings.get_boolean ("lyrics-prefer-synced");

            var result = yield request_async (build_get_url (music, duration_us), cancellable);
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

            result = yield request_async (build_search_url (music), cancellable);
            if (is_cancelled (cancellable) || result == null)
                return null;
            response = (!)result;
            if (response.status != 200) {
                warning ("LRCLIB /search failed: %u\n", response.status);
                return null;
            }
            return best_match (response.body, music, duration_us, prefer_synced);
        }

        private async HttpResult? request_async (string url, Cancellable? cancellable) {
            for (var attempt = 0; attempt < 2; attempt++) {
                try {
                    var msg = new Soup.Message ("GET", url);
                    msg.request_headers.append ("Accept", "application/json");
                    var bytes = yield _session.send_and_read_async (msg, Priority.DEFAULT, cancellable);
                    var result = new HttpResult ();
                    result.status = msg.status_code;
                    var data = bytes.get_data ();
                    if (data != null)
                        result.body = LyricParser.decode ((!)data);

                    if (attempt == 0 && (result.status == 429 || result.status == 503)) {
                        //  Respect Retry-After (seconds), capped, with a little jitter
                        var retry_after = msg.response_headers.get_one ("Retry-After");
                        uint seconds = 1;
                        if (retry_after != null && int.parse (((!)(retry_after)).strip ()) > 0)
                            seconds = (uint) int.parse (((!)(retry_after)).strip ());
                        if (seconds > 5)
                            seconds = 5;
                        var delay = seconds * 1000 + (uint) Random.int_range (0, 500);
                        yield wait_async (delay);
                        continue;
                    }
                    return result;
                } catch (Error e) {
                    if (is_cancelled (cancellable))
                        return null;
                    warning ("LRCLIB request failed: %s\n", e.message);
                    return null;
                }
            }
            return null;
        }

        private async void wait_async (uint delay_ms) {
            Timeout.add (delay_ms, wait_async.callback);
            yield;
        }

        private static bool is_cancelled (Cancellable? cancellable) {
            return cancellable != null && ((!)(cancellable)).is_cancelled ();
        }

        private static string build_get_url (Music music, int64 duration_us) {
            var url = new StringBuilder (URL_GET);
            url.append ("?track_name=");
            url.append (Uri.escape_string (music.title.strip ()));

            var artist = music.artist == UNKNOWN_ARTIST ? "" : music.artist.strip ();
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
            var artist = music.artist == UNKNOWN_ARTIST ? "" : music.artist.strip ();
            if (artist.length > 0) {
                return URL_SEARCH + "?track_name=" + Uri.escape_string (title)
                    + "&artist_name=" + Uri.escape_string (artist);
            }
            return URL_SEARCH + "?q=" + Uri.escape_string (title);
        }

        private Lyric? best_match (string body, Music music, int64 duration_us, bool prefer_synced) {
            Json.Array? records = null;
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (body);
                var root = parser.get_root ();
                if (root != null)
                    records = ((!)root).get_array ();
            } catch (Error e) {
                return null;
            }
            if (records == null)
                return null;
            var array = (!)records;

            var count = array.get_length ();
            if (count == 0)
                return null;

            var target_title = normalize (music.title);
            var target_artist = music.artist == UNKNOWN_ARTIST ? "" : normalize (music.artist);

            //  The same song may be returned as several versions (radio edit, live,
            //  album). Find the closest duration first so clearly wrong versions can
            //  be dropped instead of winning on a fuzzy title match.
            double min_delta = 1e30;
            for (uint i = 0; i < count; i++) {
                unowned var node = array.get_element (i);
                if (node.get_node_type () != Json.NodeType.OBJECT)
                    continue;
                var obj = node.get_object ();
                if (obj == null)
                    continue;
                var duration = json_double ((!)obj, "duration");
                if (duration_us > 0 && duration > 0) {
                    var delta = abs_double (duration * 1000000.0 - duration_us);
                    if (delta < min_delta)
                        min_delta = delta;
                }
            }

            var candidates = new List<Candidate> ();
            for (uint i = 0; i < count; i++) {
                unowned var node = array.get_element (i);
                if (node.get_node_type () != Json.NodeType.OBJECT)
                    continue;
                var obj = node.get_object ();
                if (obj == null)
                    continue;

                var duration = json_double ((!)obj, "duration");
                double duration_score = 500;
                if (duration_us > 0 && duration > 0) {
                    var delta = abs_double (duration * 1000000.0 - duration_us);
                    //  A record much longer/shorter than the playing file is never right
                    if (min_delta <= FAR_DURATION_US && delta > FAR_DURATION_US)
                        continue;
                    if (delta <= CLOSE_DURATION_US) {
                        duration_score = 1000;
                    } else {
                        duration_score = 1000.0 * (1.0 - (delta - CLOSE_DURATION_US) / (double) (FAR_DURATION_US - CLOSE_DURATION_US));
                        if (duration_score < 0)
                            duration_score = 0;
                    }
                }

                var score = duration_score
                    + 100.0 * similarity (target_title, normalize (json_string ((!)obj, "trackName") ?? ""))
                    + (target_artist.length > 0
                        ? 50.0 * similarity (target_artist, normalize (json_string ((!)obj, "artistName") ?? ""))
                        : 0.0);
                candidates.append (new Candidate (score, (!)obj));
            }

            candidates.sort ((a, b) => {
                if (a.score > b.score)
                    return -1;
                if (a.score < b.score)
                    return 1;
                return 0;
            });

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

        private static Json.Object? parse_object (string body) {
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (body);
                var root = parser.get_root ();
                if (root == null)
                    return null;
                return ((!)root).get_object ();
            } catch (Error e) {
                return null;
            }
        }

        private static string? json_string (Json.Object obj, string name) {
            unowned Json.Node? node = obj.get_member (name);
            if (node == null)
                return null;
            unowned var n = (!)node;
            if (n.get_node_type () != Json.NodeType.VALUE || n.get_value_type () != typeof (string))
                return null;
            return n.get_string ();
        }

        private static double json_double (Json.Object obj, string name) {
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

        private static bool json_bool (Json.Object obj, string name) {
            unowned Json.Node? node = obj.get_member (name);
            if (node == null)
                return false;
            unowned var n = (!)node;
            if (n.get_node_type () != Json.NodeType.VALUE || n.get_value_type () != typeof (bool))
                return false;
            return n.get_boolean ();
        }

        private static double abs_double (double value) {
            return value < 0 ? -value : value;
        }

        //  NFKC-ish normalization for matching: lower case, drop bracketed suffixes
        //  ("(Live)", "(Remastered 2011)", ...), cut after "feat.", collapse spaces.
        private static string normalize (string value) {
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

        private static double similarity (string a, string b) {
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

        private class Candidate : Object {
            public double score;
            public Json.Object object;

            public Candidate (double score, Json.Object object) {
                this.score = score;
                this.object = object;
            }
        }
    }
}
