namespace G4 {

    //  Credential storage for Last.fm (API key/secret + session) and
    //  ListenBrainz (user token + username).
    //
    //  Three modes:
    //   - keyring mode (default): libsecret async API; Last.fm and ListenBrainz
    //     use separate keyring entries. On failure values stay in memory only
    //     and `persistent` becomes false. Never writes plaintext files.
    //   - file mode: forced by constructor, G4MUSIC_LASTFM_KEYRING=0 or
    //     G4MUSIC_KEYRING=0; stores both services' values in one JSON file
    //     (parent 0700, file 0600). Old Last.fm-only files remain readable.
    public class LastfmCredentials : Object {
        public signal void changed ();

        private string _api_key = "";
        private string _api_secret = "";
        private string _session_key = "";
        private string _username = "";
        private string _listenbrainz_token = "";
        private string _listenbrainz_username = "";
        private bool _persistent = true;
        private bool _loaded = false;

        private File _file;
        private bool _file_mode = false;
        private bool _keyring_available = true;
        private bool _force_keyring_failure = false;
        private Secret.Schema? _schema = null;

        public string api_key { get { return _api_key; } }
        public string api_secret { get { return _api_secret; } }
        public string session_key { get { return _session_key; } }
        public string username { get { return _username; } }
        public string listenbrainz_token { get { return _listenbrainz_token; } }
        public string listenbrainz_username { get { return _listenbrainz_username; } }
        public bool persistent { get { return _persistent; } }
        public bool loaded { get { return _loaded; } }

        public LastfmCredentials (File file_path, bool force_disable_keyring = false,
                                  bool force_keyring_failure = false) {
            _file = file_path;
            string env_lf = Environment.get_variable ("G4MUSIC_LASTFM_KEYRING") ?? "";
            string env_general = Environment.get_variable ("G4MUSIC_KEYRING") ?? "";
            _file_mode = force_disable_keyring || env_lf == "0" || env_general == "0";
            _force_keyring_failure = force_keyring_failure;
            if (_force_keyring_failure)
                _keyring_available = false;
        }

        public bool file_mode {
            get {
                return _file_mode;
            }
        }

        public async bool load_async (Cancellable? cancellable = null) {
            if (_loaded)
                return true;
            if (_file_mode) {
                load_file_all ();
                _loaded = true;
                return true;
            }
            if (_force_keyring_failure || !_keyring_available) {
                _keyring_available = false;
                _persistent = false;
                _loaded = true;
                changed ();
                return true;
            }

            try {
                string? lf_stored = yield keyring_lookup_lf_async (cancellable);
                if (lf_stored != null && ((string) lf_stored).length > 0)
                    load_lf_from_json ((string) lf_stored);
                string? lb_stored = yield keyring_lookup_lb_async (cancellable);
                if (lb_stored != null && ((string) lb_stored).length > 0)
                    load_lb_from_json ((string) lb_stored);
                _persistent = true;
            } catch (Error e) {
                //  Keyring unavailable: keep everything in memory only.
                _keyring_available = false;
                _persistent = false;
            }
            _loaded = true;
            changed ();
            return true;
        }

        public async bool save_api_credentials_async (string api_key, string api_secret,
                                                      Cancellable? cancellable = null) {
            _api_key = api_key;
            _api_secret = api_secret;
            bool ok = yield persist_lf_async (cancellable);
            changed ();
            return ok;
        }

        public async bool save_session_async (string session_key, string username,
                                              Cancellable? cancellable = null) {
            _session_key = session_key;
            _username = username;
            bool ok = yield persist_lf_async (cancellable);
            changed ();
            return ok;
        }

        public async bool clear_session_async (Cancellable? cancellable = null) {
            _session_key = "";
            _username = "";
            bool ok = yield persist_lf_async (cancellable);
            changed ();
            return ok;
        }

        //  Clears Last.fm credentials only; ListenBrainz credentials are kept.
        public async bool clear_all_async (Cancellable? cancellable = null) {
            _api_key = "";
            _api_secret = "";
            _session_key = "";
            _username = "";
            bool ok;
            if (_file_mode) {
                if (_listenbrainz_token.length == 0 && _listenbrainz_username.length == 0) {
                    try {
                        if (_file.query_exists (cancellable))
                            _file.delete (cancellable);
                        _persistent = true;
                        ok = true;
                    } catch (Error e) {
                        _persistent = false;
                        ok = false;
                    }
                } else {
                    ok = write_file_all (cancellable);
                }
            } else if (_keyring_available) {
                try {
                    bool cleared = yield keyring_clear_lf_async (cancellable);
                    if (!cleared)
                        throw new IOError.FAILED ("Last.fm keyring clear failed");
                    _persistent = true;
                    ok = true;
                } catch (Error e) {
                    _persistent = false;
                    ok = true;
                }
            } else {
                _persistent = false;
                ok = true;
            }
            _loaded = true;
            changed ();
            return ok;
        }

        public async bool save_listenbrainz_token_async (string token, string username,
                                                         Cancellable? cancellable = null) {
            _listenbrainz_token = token;
            _listenbrainz_username = username;
            bool ok = yield persist_lb_async (cancellable);
            changed ();
            return ok;
        }

        //  Clears ListenBrainz credentials only; Last.fm credentials are kept.
        public async bool clear_listenbrainz_async (Cancellable? cancellable = null) {
            _listenbrainz_token = "";
            _listenbrainz_username = "";
            bool ok;
            if (_file_mode) {
                if (_api_key.length == 0 && _api_secret.length == 0
                        && _session_key.length == 0 && _username.length == 0) {
                    try {
                        if (_file.query_exists (cancellable))
                            _file.delete (cancellable);
                        _persistent = true;
                        ok = true;
                    } catch (Error e) {
                        _persistent = false;
                        ok = false;
                    }
                } else {
                    ok = write_file_all (cancellable);
                }
            } else if (_keyring_available) {
                try {
                    bool cleared = yield keyring_clear_lb_async (cancellable);
                    if (!cleared)
                        throw new IOError.FAILED ("ListenBrainz keyring clear failed");
                    _persistent = true;
                    ok = true;
                } catch (Error e) {
                    _persistent = false;
                    ok = true;
                }
            } else {
                _persistent = false;
                ok = true;
            }
            _loaded = true;
            changed ();
            return ok;
        }

        private async bool persist_lf_async (Cancellable? cancellable) {
            if (_file_mode)
                return write_file_all (cancellable);
            if (!_keyring_available) {
                _persistent = false;
                return true;
            }
            string json = encode_lf_json ();
            try {
                bool stored = yield keyring_store_lf_async (json, cancellable);
                if (!stored)
                    throw new IOError.FAILED ("Last.fm keyring store failed");
                _persistent = true;
                return true;
            } catch (Error e) {
                //  Degrade to memory only; do not silently write plaintext.
                _keyring_available = false;
                _persistent = false;
                return true;
            }
        }

        private async bool persist_lb_async (Cancellable? cancellable) {
            if (_file_mode)
                return write_file_all (cancellable);
            if (!_keyring_available) {
                _persistent = false;
                return true;
            }
            string json = encode_lb_json ();
            try {
                bool stored = yield keyring_store_lb_async (json, cancellable);
                if (!stored)
                    throw new IOError.FAILED ("ListenBrainz keyring store failed");
                _persistent = true;
                return true;
            } catch (Error e) {
                _keyring_available = false;
                _persistent = false;
                return true;
            }
        }

        private void load_file_all () {
            try {
                if (!_file.query_exists ())
                    return;
                uint8[] data;
                string? etag = null;
                _file.load_contents (null, out data, out etag);
                string text = "";
                if (data.length > 0) {
                    var sb = new StringBuilder ();
                    sb.append_len ((string) data, data.length);
                    text = sb.str;
                }
                load_all_from_json (text);
                _persistent = true;
            } catch (Error e) {
                _persistent = false;
            }
        }

        private bool write_file_all (Cancellable? cancellable) {
            try {
                var parent = _file.get_parent ();
                if (parent != null) {
                    var p = (!) parent;
                    if (!p.query_exists ())
                        p.make_directory_with_parents (cancellable);
                    try {
                        p.set_attribute_uint32 (FileAttribute.UNIX_MODE, 0700,
                            FileQueryInfoFlags.NONE, cancellable);
                    } catch (Error e) {
                    }
                }
                string json = encode_all_json ();
                uint8[] payload = new uint8[json.length];
                for (int i = 0; i < json.length; i++)
                    payload[i] = (uint8) json[i];
                string? etag = null;
                _file.replace_contents (payload, null, false, FileCreateFlags.PRIVATE,
                    out etag, cancellable);
                try {
                    _file.set_attribute_uint32 (FileAttribute.UNIX_MODE, 0600,
                        FileQueryInfoFlags.NONE, cancellable);
                } catch (Error e) {
                }
                _persistent = true;
                return true;
            } catch (Error e) {
                warning ("LastfmCredentials: could not write credentials: %s\n", e.message);
                _persistent = false;
                return false;
            }
        }

        private string encode_lf_json () {
            var builder = new Json.Builder ();
            builder.begin_object ();
            builder.set_member_name ("api_key");
            builder.add_string_value (_api_key);
            builder.set_member_name ("api_secret");
            builder.add_string_value (_api_secret);
            builder.set_member_name ("session_key");
            builder.add_string_value (_session_key);
            builder.set_member_name ("username");
            builder.add_string_value (_username);
            builder.end_object ();
            return finish_json (builder);
        }

        private string encode_lb_json () {
            var builder = new Json.Builder ();
            builder.begin_object ();
            builder.set_member_name ("listenbrainz_token");
            builder.add_string_value (_listenbrainz_token);
            builder.set_member_name ("listenbrainz_username");
            builder.add_string_value (_listenbrainz_username);
            builder.end_object ();
            return finish_json (builder);
        }

        private string encode_all_json () {
            var builder = new Json.Builder ();
            builder.begin_object ();
            builder.set_member_name ("api_key");
            builder.add_string_value (_api_key);
            builder.set_member_name ("api_secret");
            builder.add_string_value (_api_secret);
            builder.set_member_name ("session_key");
            builder.add_string_value (_session_key);
            builder.set_member_name ("username");
            builder.add_string_value (_username);
            builder.set_member_name ("listenbrainz_token");
            builder.add_string_value (_listenbrainz_token);
            builder.set_member_name ("listenbrainz_username");
            builder.add_string_value (_listenbrainz_username);
            builder.end_object ();
            return finish_json (builder);
        }

        private static string finish_json (Json.Builder builder) {
            var root = builder.get_root ();
            if (root == null)
                return "{}";
            var generator = new Json.Generator ();
            generator.set_root ((!) root);
            size_t length = 0;
            return generator.to_data (out length);
        }

        private void load_all_from_json (string json) {
            load_lf_from_json (json);
            load_lb_from_json (json);
        }

        private void load_lf_from_json (string json) {
            var obj = parse_json_object (json);
            if (obj == null)
                return;
            unowned var o = (!) obj;
            _api_key = get_string (o, "api_key");
            _api_secret = get_string (o, "api_secret");
            _session_key = get_string (o, "session_key");
            _username = get_string (o, "username");
        }

        private void load_lb_from_json (string json) {
            var obj = parse_json_object (json);
            if (obj == null)
                return;
            unowned var o = (!) obj;
            _listenbrainz_token = get_string (o, "listenbrainz_token");
            _listenbrainz_username = get_string (o, "listenbrainz_username");
        }

        private static Json.Object? parse_json_object (string json) {
            if (json.strip ().length == 0)
                return null;
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (json);
                var node = parser.get_root ();
                if (node == null || ((!) node).get_node_type () != Json.NodeType.OBJECT)
                    return null;
                unowned var obj = ((!) node).get_object ();
                if (obj == null)
                    return null;
                return ((!) node).dup_object ();
            } catch (Error e) {
                return null;
            }
        }

        private static string get_string (Json.Object obj, string name) {
            unowned Json.Node? node = obj.get_member (name);
            if (node == null || ((!) node).is_null ())
                return "";
            if (((!) node).get_node_type () != Json.NodeType.VALUE)
                return "";
            return ((!) node).get_string () ?? "";
        }

        //  Intentionally keep the legacy keyring schema and service attributes:
        //  they identify already-stored secrets in KWallet/Gnome Keyring, not branding.
        private Secret.Schema schema {
            get {
                if (_schema == null) {
                    _schema = new Secret.Schema ("com.github.neithern.g4music.lastfm",
                        Secret.SchemaFlags.NONE,
                        "service", Secret.SchemaAttributeType.STRING,
                        "key", Secret.SchemaAttributeType.STRING,
                        "account", Secret.SchemaAttributeType.STRING,
                        null);
                }
                return (!) _schema;
            }
        }

        private static HashTable<string, string> make_lf_attributes () {
            var attrs = new HashTable<string, string> (str_hash, str_equal);
            attrs["service"] = "g4music";
            attrs["key"] = "lastfm-credentials";
            return attrs;
        }

        private static HashTable<string, string> make_lb_attributes () {
            var attrs = new HashTable<string, string> (str_hash, str_equal);
            attrs["service"] = "g4music";
            attrs["account"] = "listenbrainz";
            attrs["key"] = "listenbrainz-credentials";
            return attrs;
        }

        private async string? keyring_lookup_lf_async (Cancellable? cancellable) throws Error {
            var attrs = make_lf_attributes ();
            string? stored = yield Secret.password_lookupv (schema, attrs, cancellable);
            return stored;
        }

        private async bool keyring_store_lf_async (string json, Cancellable? cancellable) throws Error {
            var attrs = make_lf_attributes ();
            return yield Secret.password_storev (schema, attrs, null,
                "Neiro Last.fm credentials", json, cancellable);
        }

        private async bool keyring_clear_lf_async (Cancellable? cancellable) throws Error {
            var attrs = make_lf_attributes ();
            return yield Secret.password_clearv (schema, attrs, cancellable);
        }

        private async string? keyring_lookup_lb_async (Cancellable? cancellable) throws Error {
            var attrs = make_lb_attributes ();
            string? stored = yield Secret.password_lookupv (schema, attrs, cancellable);
            return stored;
        }

        private async bool keyring_store_lb_async (string json, Cancellable? cancellable) throws Error {
            var attrs = make_lb_attributes ();
            return yield Secret.password_storev (schema, attrs, null,
                "Neiro ListenBrainz credentials", json, cancellable);
        }

        private async bool keyring_clear_lb_async (Cancellable? cancellable) throws Error {
            var attrs = make_lb_attributes ();
            return yield Secret.password_clearv (schema, attrs, cancellable);
        }
    }
}
