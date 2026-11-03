namespace G4 {

    //  NetEase Cloud Music (网易云音乐): cloud search plus the per-song lyric API.
    public class NeteaseLyricsSource : OnlineLyricsSource {
        private const string URL_SEARCH = "https://music.163.com/api/cloudsearch/pc";
        private const string URL_LYRIC = "https://music.163.com/api/song/lyric";
        private const int MAX_LYRIC_ATTEMPTS = 3;

        public NeteaseLyricsSource () {
            base ("netease");
        }

        public override async Lyric? fetch (Music music, int64 duration_us, Settings settings, Cancellable? cancellable) throws Error {
            var title = music.title.strip ();
            if (title.length == 0)
                return null;

            var url = URL_SEARCH + "?s=" + Uri.escape_string (search_keyword (music))
                + "&type=1&limit=10&offset=0";
            var response = yield get_async (url, cancellable);
            if (is_cancelled (cancellable) || response == null)
                return null;
            if (((!)(response)).status != 200) {
                warning ("NetEase search failed: %u\n", ((!)(response)).status);
                return null;
            }

            var root = parse_object (((!)(response)).body);
            if (root == null)
                return null;
            var result = object_member ((!)(root), "result");
            if (result == null)
                return null;
            var songs = array_member ((!)(result), "songs");
            if (songs == null)
                return null;

            var candidates = new List<RankedCandidate> ();
            var count = ((!)(songs)).get_length ();
            for (uint i = 0; i < count; i++) {
                unowned var node = ((!)(songs)).get_element (i);
                if (node.get_node_type () != Json.NodeType.OBJECT)
                    continue;
                var song = node.get_object ();
                if (song == null)
                    continue;
                //  "dt" is the duration in milliseconds. "ar" holds the artists.
                var score = candidate_score (music, duration_us,
                    json_string ((!)(song), "name") ?? "",
                    artist_names (array_member ((!)(song), "ar")),
                    json_int ((!)(song), "dt") * 1000);
                if (score < 0)
                    continue;
                candidates.append (new RankedCandidate (score, (!)(song)));
            }
            sort_by_score (candidates);

            var attempts = 0;
            foreach (unowned var candidate in candidates) {
                if (attempts >= MAX_LYRIC_ATTEMPTS)
                    break;
                attempts++;
                var id = json_int (candidate.object, "id");
                if (id <= 0)
                    continue;
                var lyric = yield fetch_lyric (id, cancellable);
                if (is_cancelled (cancellable))
                    return null;
                if (lyric != null)
                    return lyric;
            }
            return null;
        }

        private async Lyric? fetch_lyric (int64 id, Cancellable? cancellable) {
            var url = URL_LYRIC + "?id=" + id.to_string () + "&lv=-1&kv=-1&tv=-1&rv=-1";
            var response = yield get_async (url, cancellable);
            if (is_cancelled (cancellable) || response == null || ((!)(response)).status != 200)
                return null;

            var root = parse_object (((!)(response)).body);
            if (root == null)
                return null;
            var lrc = object_member ((!)(root), "lrc");
            if (lrc == null)
                return null;

            var trans = "";
            var tlyric = object_member ((!)(root), "tlyric");
            if (tlyric != null)
                trans = json_string ((!)(tlyric), "lyric") ?? "";

            return build_lyric (json_string ((!)(lrc), "lyric"), trans, name);
        }
    }

    //  QQ Music (QQ音乐): soso search plus the GetPlayLyricInfo API, whose
    //  lyric and translation fields are base64 encoded UTF-8 LRC.
    public class QqLyricsSource : OnlineLyricsSource {
        private const string URL_SEARCH = "https://c.y.qq.com/soso/fcgi-bin/client_search_cp";
        private const string URL_LYRIC = "https://u.y.qq.com/cgi-bin/musicu.fcg";
        private const string REFERER = "https://y.qq.com/";
        private const int MAX_LYRIC_ATTEMPTS = 3;

        public QqLyricsSource () {
            base ("qq");
        }

        public override async Lyric? fetch (Music music, int64 duration_us, Settings settings, Cancellable? cancellable) throws Error {
            var title = music.title.strip ();
            if (title.length == 0)
                return null;

            var url = URL_SEARCH + "?p=1&n=10&w=" + Uri.escape_string (search_keyword (music))
                + "&format=json&t=0";
            var response = yield get_async (url, cancellable, REFERER);
            if (is_cancelled (cancellable) || response == null)
                return null;
            if (((!)(response)).status != 200) {
                warning ("QQ Music search failed: %u\n", ((!)(response)).status);
                return null;
            }

            var root = parse_object (((!)(response)).body);
            if (root == null)
                return null;
            var data = object_member ((!)(root), "data");
            if (data == null)
                return null;
            var song = object_member ((!)(data), "song");
            if (song == null)
                return null;
            var list = array_member ((!)(song), "list");
            if (list == null)
                return null;

            var candidates = new List<RankedCandidate> ();
            var count = ((!)(list)).get_length ();
            for (uint i = 0; i < count; i++) {
                unowned var node = ((!)(list)).get_element (i);
                if (node.get_node_type () != Json.NodeType.OBJECT)
                    continue;
                var item = node.get_object ();
                if (item == null)
                    continue;
                //  "interval" is the duration in seconds. "singer" holds the artists.
                var score = candidate_score (music, duration_us,
                    json_string ((!)(item), "songname") ?? "",
                    artist_names (array_member ((!)(item), "singer")),
                    json_int ((!)(item), "interval") * 1000000);
                if (score < 0)
                    continue;
                candidates.append (new RankedCandidate (score, (!)(item)));
            }
            sort_by_score (candidates);

            var attempts = 0;
            foreach (unowned var candidate in candidates) {
                if (attempts >= MAX_LYRIC_ATTEMPTS)
                    break;
                attempts++;
                var id = json_int (candidate.object, "songid");
                if (id <= 0)
                    continue;
                var lyric = yield fetch_lyric (id, cancellable);
                if (is_cancelled (cancellable))
                    return null;
                if (lyric != null)
                    return lyric;
            }
            return null;
        }

        private async Lyric? fetch_lyric (int64 song_id, Cancellable? cancellable) {
            var payload = "{\"comm\":{\"ct\":\"19\",\"cv\":\"1859\",\"uin\":\"0\"},"
                + "\"req\":{\"method\":\"GetPlayLyricInfo\","
                + "\"module\":\"music.musichallSong.PlayLyricInfo\","
                + "\"param\":{\"format\":\"json\",\"crypt\":0,\"ct\":19,\"cv\":1873,"
                + "\"interval\":0,\"lrc_t\":0,\"qrc\":0,\"qrc_t\":0,\"roma\":1,\"roma_t\":0,"
                + "\"songID\":" + song_id.to_string () + ",\"trans\":1,\"trans_t\":0,\"type\":-1}}}";

            var response = yield post_async (URL_LYRIC, payload, cancellable, REFERER);
            if (is_cancelled (cancellable) || response == null || ((!)(response)).status != 200)
                return null;

            var root = parse_object (((!)(response)).body);
            if (root == null)
                return null;
            var req = object_member ((!)(root), "req");
            if (req == null || json_int ((!)(req), "code") != 0)
                return null;
            var data = object_member ((!)(req), "data");
            if (data == null)
                return null;

            var raw = decode_base64 (json_string ((!)(data), "lyric"));
            var trans = decode_base64 (json_string ((!)(data), "trans"));
            return build_lyric (raw, trans, name);
        }
    }

    //  Kugou (酷狗): song search, then the lyric search/download pair. Lyrics are
    //  base64 UTF-8 LRC (explicitly fmt=lrc, the KRC format is not used here).
    public class KugouLyricsSource : OnlineLyricsSource {
        private const string URL_SEARCH = "https://songsearch.kugou.com/song_search_v2";
        private const string URL_LYRIC_SEARCH = "https://lyrics.kugou.com/search";
        private const string URL_LYRIC_DOWNLOAD = "https://lyrics.kugou.com/download";
        private const int MAX_LYRIC_ATTEMPTS = 3;

        public KugouLyricsSource () {
            base ("kugou");
        }

        public override async Lyric? fetch (Music music, int64 duration_us, Settings settings, Cancellable? cancellable) throws Error {
            var title = music.title.strip ();
            if (title.length == 0)
                return null;

            var url = URL_SEARCH + "?platform=AndroidFilter&iscorrection=1&hifiquality=0"
                + "&pagesize=10&PrivilegeFilter=0&page=1&keyword="
                + Uri.escape_string (search_keyword (music));
            var response = yield get_async (url, cancellable);
            if (is_cancelled (cancellable) || response == null)
                return null;
            if (((!)(response)).status != 200) {
                warning ("Kugou search failed: %u\n", ((!)(response)).status);
                return null;
            }

            var root = parse_object (((!)(response)).body);
            if (root == null)
                return null;
            var data = object_member ((!)(root), "data");
            if (data == null)
                return null;
            var lists = array_member ((!)(data), "lists");
            if (lists == null)
                return null;

            var candidates = new List<RankedCandidate> ();
            var count = ((!)(lists)).get_length ();
            for (uint i = 0; i < count; i++) {
                unowned var node = ((!)(lists)).get_element (i);
                if (node.get_node_type () != Json.NodeType.OBJECT)
                    continue;
                var item = node.get_object ();
                if (item == null)
                    continue;
                var hash = json_string ((!)(item), "FileHash");
                if (hash == null || ((!)(hash)).length == 0)
                    continue;
                //  "Duration" is the duration in seconds. "Singers" holds the artists.
                var score = candidate_score (music, duration_us,
                    json_string ((!)(item), "SongName") ?? "",
                    artist_names (array_member ((!)(item), "Singers")),
                    json_int ((!)(item), "Duration") * 1000000);
                if (score < 0)
                    continue;
                candidates.append (new RankedCandidate (score, (!)(item)));
            }
            sort_by_score (candidates);

            var attempts = 0;
            foreach (unowned var candidate in candidates) {
                if (attempts >= MAX_LYRIC_ATTEMPTS)
                    break;
                attempts++;
                var lyric = yield fetch_lyric (candidate.object, cancellable);
                if (is_cancelled (cancellable))
                    return null;
                if (lyric != null)
                    return lyric;
            }
            return null;
        }

        private async Lyric? fetch_lyric (Json.Object song, Cancellable? cancellable) {
            var hash = json_string (song, "FileHash");
            var song_name = json_string (song, "SongName");
            if (hash == null || song_name == null)
                return null;
            var time_length = json_int (song, "Duration") * 1000;

            var url = URL_LYRIC_SEARCH + "?ver=1&man=yes&client=pc&keyword="
                + Uri.escape_string ((!)(song_name)) + "&hash=" + (!)(hash)
                + "&timelength=" + time_length.to_string () + "&lrctxt=1";
            var response = yield get_async (url, cancellable);
            if (is_cancelled (cancellable) || response == null || ((!)(response)).status != 200)
                return null;

            var root = parse_object (((!)(response)).body);
            if (root == null)
                return null;
            var candidates = array_member ((!)(root), "candidates");
            if (candidates == null || ((!)(candidates)).get_length () == 0)
                return null;

            unowned var node = ((!)(candidates)).get_element (0);
            if (node.get_node_type () != Json.NodeType.OBJECT)
                return null;
            var candidate = node.get_object ();
            if (candidate == null)
                return null;
            var id = json_int ((!)(candidate), "id");
            var accesskey = json_string ((!)(candidate), "accesskey");
            if (id <= 0 || accesskey == null || ((!)(accesskey)).length == 0)
                return null;

            var download_url = URL_LYRIC_DOWNLOAD + "?ver=1&client=pc&id=" + id.to_string ()
                + "&accesskey=" + (!)(accesskey) + "&fmt=lrc&charset=utf8";
            response = yield get_async (download_url, cancellable);
            if (is_cancelled (cancellable) || response == null || ((!)(response)).status != 200)
                return null;

            root = parse_object (((!)(response)).body);
            if (root == null)
                return null;
            return build_lyric (decode_base64 (json_string ((!)(root), "content")), null, name);
        }
    }
}
