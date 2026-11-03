namespace G4 {

    //  Lyrics cache layout, one set of files per song uri (MD5 of the uri):
    //    <key>.lrc   the lyric text (regenerated minimal LRC when synced)
    //    <key>.json  { source, synced, fetched_at, trans? }
    //    <key>.none  fetch timestamp, marks a negative result for 24 hours
    public class LyricsCache : Object {
        private const int64 NEGATIVE_TTL_SECONDS = 24 * 60 * 60;

        private File _dir;

        public LyricsCache () {
            _dir = File.new_build_filename (Environment.get_user_cache_dir (), Config.APP_ID, "lyrics");
        }

        public new Lyric? get (string uri) {
            var key = key_for (uri);
            var text = read_text (_dir.get_child (key + ".lrc"));
            if (text == null || ((!)text).strip ().length == 0)
                return null;

            var source = "local";
            Json.Object? meta = null;
            var meta_text = read_text (_dir.get_child (key + ".json"));
            if (meta_text != null) {
                try {
                    var parser = new Json.Parser ();
                    parser.load_from_data ((!)meta_text);
                    var root = parser.get_root ();
                    if (root != null)
                        meta = ((!)root).get_object ();
                } catch (Error e) {
                }
            }
            if (meta != null) {
                var saved_source = json_string ((!)meta, "source");
                if (saved_source != null && ((!)saved_source).length > 0)
                    source = (!)saved_source;
            }

            var lyric = LyricParser.parse ((!)text, source);
            if (meta != null)
                apply_trans (lyric, (!)meta);
            if (!lyric.synced && (lyric.plain == null || ((!)lyric.plain).strip ().length == 0))
                return null;
            return lyric;
        }

        public void put (Lyric lyric, string uri) {
            write_put_async.begin (key_for (uri), lyric_to_lrc (lyric), meta_to_json (lyric));
        }

        public void put_negative (string uri) {
            var now = (int64) new DateTime.now_utc ().to_unix ();
            write_negative_async.begin (key_for (uri), now.to_string ());
        }

        public bool is_negative (string uri) {
            var text = read_text (_dir.get_child (key_for (uri) + ".none"));
            if (text == null)
                return false;
            var timestamp = int64.parse (((!)text).strip ());
            if (timestamp <= 0)
                return true;
            var now = (int64) new DateTime.now_utc ().to_unix ();
            return now - timestamp < NEGATIVE_TTL_SECONDS;
        }

        public void clear () {
            clear_async.begin ();
        }

        //  Async helpers keep the task delegate alive while run_async() is awaiting;
        //  run_async() copies delegates and does not ref their targets.
        private async void write_put_async (string key, string text, string meta) {
            yield run_async<bool> (() => {
                try {
                    ensure_dir ();
                    write_text (_dir.get_child (key + ".lrc"), text);
                    write_text (_dir.get_child (key + ".json"), meta);
                    var negative = _dir.get_child (key + ".none");
                    if (negative.query_exists ())
                        negative.delete (null);
                } catch (Error e) {
                }
                return true;
            }, false, true);
        }

        private async void write_negative_async (string key, string value) {
            yield run_async<bool> (() => {
                try {
                    ensure_dir ();
                    var lrc = _dir.get_child (key + ".lrc");
                    if (lrc.query_exists ())
                        lrc.delete (null);
                    var meta = _dir.get_child (key + ".json");
                    if (meta.query_exists ())
                        meta.delete (null);
                    write_text (_dir.get_child (key + ".none"), value);
                } catch (Error e) {
                }
                return true;
            }, false, true);
        }

        private async void clear_async () {
            yield run_async<bool> (() => {
                try {
                    var enumerator = _dir.enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NONE, null);
                    var names = new GenericArray<string> ();
                    FileInfo? info = null;
                    while ((info = enumerator.next_file (null)) != null)
                        names.add (((!)info).get_name ());
                    for (var i = 0; i < names.length; i++) {
                        var child = _dir.get_child (names[i]);
                        try {
                            child.delete (null);
                        } catch (Error e) {
                        }
                    }
                } catch (Error e) {
                }
                return true;
            }, false, true);
        }

        private static string key_for (string uri) {
            return Checksum.compute_for_string (ChecksumType.MD5, uri);
        }

        private void ensure_dir () throws Error {
            if (!_dir.query_exists ())
                _dir.make_directory_with_parents (null);
        }

        private static string? read_text (File file) {
            try {
                uint8[] data;
                string? etag = null;
                if (file.load_contents (null, out data, out etag))
                    return LyricParser.decode (data);
            } catch (Error e) {
            }
            return null;
        }

        private static void write_text (File file, string text) throws Error {
            unowned uint8[] data = (uint8[]) text;
            file.replace_contents (data[0:text.length], null, false, FileCreateFlags.REPLACE_DESTINATION, null, null);
        }

        private static string lyric_to_lrc (Lyric lyric) {
            if (!lyric.synced)
                return lyric.plain ?? "";

            var buffer = new StringBuilder ();
            foreach (var line in lyric.lines) {
                var time = line.time_us < 0 ? 0 : line.time_us;
                var minutes = (int) (time / 60000000);
                var seconds = (int) ((time / 1000000) % 60);
                var millis = (int) ((time / 1000) % 1000);
                buffer.append_printf ("[%02d:%02d.%03d]%s\n", minutes, seconds, millis, line.text);
            }
            return buffer.str;
        }

        private static string meta_to_json (Lyric lyric) {
            var builder = new Json.Builder ();
            builder.begin_object ();
            builder.set_member_name ("source");
            builder.add_string_value (lyric.source);
            builder.set_member_name ("synced");
            builder.add_boolean_value (lyric.synced);
            builder.set_member_name ("fetched_at");
            builder.add_int_value ((int64) new DateTime.now_utc ().to_unix ());

            var has_trans = false;
            foreach (var line in lyric.lines) {
                if (line.trans != null) {
                    has_trans = true;
                    break;
                }
            }
            if (has_trans) {
                builder.set_member_name ("trans");
                builder.begin_array ();
                foreach (var line in lyric.lines) {
                    if (line.trans == null)
                        continue;
                    builder.begin_object ();
                    builder.set_member_name ("time_us");
                    builder.add_int_value (line.time_us);
                    builder.set_member_name ("text");
                    builder.add_string_value ((!)line.trans);
                    builder.end_object ();
                }
                builder.end_array ();
            }
            builder.end_object ();

            var generator = new Json.Generator ();
            var root = builder.get_root ();
            if (root == null)
                return "{}";
            generator.set_root ((!)root);
            size_t length = 0;
            return generator.to_data (out length);
        }

        private static void apply_trans (Lyric lyric, Json.Object meta) {
            unowned var trans = meta.get_array_member ("trans");
            if (trans == null)
                return;
            var array = (!)trans;
            var count = array.get_length ();
            for (uint i = 0; i < count; i++) {
                unowned var node = array.get_element (i);
                if (node.get_node_type () != Json.NodeType.OBJECT)
                    continue;
                var object = node.get_object ();
                if (object == null)
                    continue;
                var time = json_int ((!)object, "time_us");
                var text = json_string ((!)object, "text");
                if (text == null)
                    continue;
                foreach (var line in lyric.lines) {
                    var delta = line.time_us > time ? line.time_us - time : time - line.time_us;
                    if (delta <= 1000) {
                        line.trans = (!)text;
                        break;
                    }
                }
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

        private static int64 json_int (Json.Object obj, string name) {
            unowned Json.Node? node = obj.get_member (name);
            if (node == null)
                return 0;
            unowned var n = (!)node;
            if (n.get_node_type () != Json.NodeType.VALUE)
                return 0;
            return n.get_int ();
        }
    }
}
