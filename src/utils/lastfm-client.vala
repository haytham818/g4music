namespace G4 {

    public class ScrobbleItem : Object {
        public string session_key = "";
        public string artist = "";
        public string track = "";
        public string album = "";
        public string album_artist = "";
        public int64 duration_s = 0;
        public int64 timestamp = 0;
        public int64 queue_id = 0;
    }

    public class ScrobbleItemResult : Object {
        public int64 queue_id = 0;
        public int index = 0;
        public bool accepted = false;
        public int ignored_code = 0;
        public string ignored_message = "";
        public bool corrected = false;
    }

    public class ScrobbleBatchResult : Object {
        public bool success = false;
        public bool network_error = false;
        public bool cancelled = false;
        public uint http_status = 0;
        public int error_code = 0;
        public string error_message = "";
        public GenericArray<ScrobbleItemResult> items = new GenericArray<ScrobbleItemResult> ();
    }

    public class LastfmCallResult : Object {
        public bool success = false;
        public bool network_error = false;
        public bool cancelled = false;
        public uint http_status = 0;
        public int error_code = 0;
        public string error_message = "";
        public string token = "";
        public string session_key = "";
        public string username = "";
    }

    private class LastfmHttpResponse : Object {
        public uint http_status = 0;
        public string body = "";
        public bool network_error = false;
        public bool cancelled = false;
        public string error_message = "";
    }

    //  Last.fm 2.0 Web API client.
    //  All authentication/scrobble methods are serialized through one internal
    //  lock and throttled to `min_request_interval_ms` so the service can never
    //  send overlapping batches. Constructor parameters make it easy to point at
    //  a local mock server in tests.
    public class LastfmClient : Object {
        public const string DEFAULT_BASE_URL = "https://ws.audioscrobbler.com/2.0/";

        public string api_key = "";
        public string api_secret = "";
        public string base_url = DEFAULT_BASE_URL;
        public string user_agent = "G4Music/4.6.2";
        public uint min_request_interval_ms = 1000;

        private Soup.Session _session;
        private bool _locked = false;
        private int64 _last_request_ms = -1;

        public LastfmClient (string api_key = "", string api_secret = "",
                             string base_url = DEFAULT_BASE_URL,
                             string user_agent = "G4Music/4.6.2",
                             uint min_request_interval_ms = 1000) {
            this.api_key = api_key;
            this.api_secret = api_secret;
            this.base_url = base_url.length > 0 ? base_url : DEFAULT_BASE_URL;
            this.user_agent = user_agent;
            this.min_request_interval_ms = min_request_interval_ms;
            _session = new Soup.Session ();
            _session.user_agent = user_agent;
            _session.timeout = 15;
            _session.idle_timeout = 30;
        }

        //  --- Public static helpers -----------------------------------------

        public static string form_urlencode (string value) {
            var sb = new StringBuilder ();
            int len = value.length;
            for (var i = 0; i < len; i++) {
                uint8 b = (uint8) value[i];
                if ((b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z')
                        || (b >= '0' && b <= '9') || b == '-' || b == '.'
                        || b == '_' || b == '~') {
                    sb.append_c ((char) b);
                } else {
                    string hex = "0123456789ABCDEF";
                    sb.append_c ('%');
                    sb.append_c (hex[b >> 4]);
                    sb.append_c (hex[b & 15]);
                }
            }
            return sb.str;
        }

        public static string encode_params (HashTable<string, string> params) {
            var keys = new GenericArray<string> ();
            params.foreach ((key, value) => {
                keys.add (key);
            });
            keys.sort ((a, b) => {
                return strcmp (a, b);
            });
            var sb = new StringBuilder ();
            for (var i = 0; i < keys.length; i++) {
                string key = keys[i];
                if (i > 0)
                    sb.append_c ('&');
                sb.append (form_urlencode (key));
                sb.append_c ('=');
                sb.append (form_urlencode (params[key]));
            }
            return sb.str;
        }

        //  Last.fm api_sig: sort all participating parameters by raw key bytes,
        //  concatenate key+raw value, append api_secret, MD5 lowercase hex.
        //  `format` and `callback` are excluded even if present in `params`.
        public static string compute_signature (HashTable<string, string> params, string api_secret) {
            var keys = new GenericArray<string> ();
            params.foreach ((key, value) => {
                if (key != "format" && key != "callback" && key != "api_sig")
                    keys.add (key);
            });
            keys.sort ((a, b) => {
                return strcmp (a, b);
            });
            var sb = new StringBuilder ();
            for (var i = 0; i < keys.length; i++) {
                string key = keys[i];
                sb.append (key);
                sb.append (params[key]);
            }
            sb.append (api_secret);
            string text = sb.str;
            return Checksum.compute_for_string (ChecksumType.MD5, text, text.length);
        }

        //  --- API methods ---------------------------------------------------

        public async LastfmCallResult fetch_token_async (Cancellable? cancellable = null) {
            var params = new HashTable<string, string> (str_hash, str_equal);
            params["method"] = "auth.getToken";
            params["api_key"] = api_key;
            var response = yield perform_api_call_async (params, cancellable);
            var result = new LastfmCallResult ();
            Json.Object? root = null;
            if (!prepare_call_result (response, result, out root))
                return result;
            unowned var obj = (!) root;
            string token = node_to_string (obj.get_member ("token"));
            if (token.length == 0) {
                result.error_message = _("Invalid response from Last.fm");
                return result;
            }
            result.token = token;
            result.success = true;
            return result;
        }

        public async LastfmCallResult fetch_session_async (string token, Cancellable? cancellable = null) {
            var params = new HashTable<string, string> (str_hash, str_equal);
            params["method"] = "auth.getSession";
            params["api_key"] = api_key;
            params["token"] = token;
            var response = yield perform_api_call_async (params, cancellable);
            var result = new LastfmCallResult ();
            Json.Object? root = null;
            if (!prepare_call_result (response, result, out root))
                return result;
            unowned var obj = (!) root;
            unowned Json.Node? session_node = obj.get_member ("session");
            if (session_node == null || ((!) session_node).get_node_type () != Json.NodeType.OBJECT) {
                result.error_message = _("Invalid response from Last.fm");
                return result;
            }
            unowned var session = ((!) session_node).get_object ();
            if (session == null) {
                result.error_message = _("Invalid response from Last.fm");
                return result;
            }
            unowned var sess = (!) session;
            string key = node_to_string (sess.get_member ("key"));
            if (key.length == 0) {
                result.error_message = _("Invalid response from Last.fm");
                return result;
            }
            result.session_key = key;
            result.username = node_to_string (sess.get_member ("name"));
            result.success = true;
            return result;
        }

        public async LastfmCallResult update_now_playing_async (string session_key, ScrobbleItem item,
                                                                 Cancellable? cancellable = null) {
            var params = new HashTable<string, string> (str_hash, str_equal);
            params["method"] = "track.updateNowPlaying";
            params["api_key"] = api_key;
            params["sk"] = session_key;
            params["artist"] = item.artist;
            params["track"] = item.track;
            if (item.album.length > 0)
                params["album"] = item.album;
            if (item.album_artist.length > 0)
                params["albumArtist"] = item.album_artist;
            if (item.duration_s > 0)
                params["duration"] = item.duration_s.to_string ();

            var response = yield perform_api_call_async (params, cancellable);
            var result = new LastfmCallResult ();
            Json.Object? root = null;
            if (!prepare_call_result (response, result, out root))
                return result;
            result.success = true;
            return result;
        }

        public async ScrobbleBatchResult scrobble_async (string session_key,
                                                          GenericArray<ScrobbleItem> items,
                                                          Cancellable? cancellable = null) {
            var batch = new ScrobbleBatchResult ();
            if (items.length == 0) {
                batch.success = true;
                return batch;
            }
            int count = items.length > 50 ? 50 : (int) items.length;
            var params = new HashTable<string, string> (str_hash, str_equal);
            params["method"] = "track.scrobble";
            params["api_key"] = api_key;
            params["sk"] = session_key;
            for (var i = 0; i < count; i++) {
                var item = items[i];
                params[@"artist[$i]"] = item.artist;
                params[@"track[$i]"] = item.track;
                params[@"timestamp[$i]"] = item.timestamp.to_string ();
                if (item.album.length > 0)
                    params[@"album[$i]"] = item.album;
                if (item.album_artist.length > 0)
                    params[@"albumArtist[$i]"] = item.album_artist;
                if (item.duration_s > 0)
                    params[@"duration[$i]"] = item.duration_s.to_string ();
            }
            var response = yield perform_api_call_async (params, cancellable);
            if (!prepare_batch_result (response, batch))
                return batch;

            //  Parse the scrobbles.scrobble object/array response.
            var root = parse_json_object (response.body);
            if (root == null) {
                batch.success = false;
                batch.error_message = _("Invalid response from Last.fm");
                return batch;
            }
            unowned var obj = (!) root;
            unowned Json.Node? scrobbles_node = obj.get_member ("scrobbles");
            if (scrobbles_node == null || ((!) scrobbles_node).get_node_type () != Json.NodeType.OBJECT) {
                batch.success = false;
                batch.error_message = _("Invalid response from Last.fm");
                return batch;
            }
            unowned var scrobbles_obj = ((!) scrobbles_node).get_object ();
            if (scrobbles_obj == null) {
                batch.success = false;
                batch.error_message = _("Invalid response from Last.fm");
                return batch;
            }
            unowned var scrobble_node = ((!) scrobbles_obj).get_member ("scrobble");
            if (scrobble_node == null) {
                batch.success = false;
                batch.error_message = _("Invalid response from Last.fm");
                return batch;
            }
            var node_type = ((!) scrobble_node).get_node_type ();
            if (node_type == Json.NodeType.OBJECT) {
                unowned var single = ((!) scrobble_node).get_object ();
                if (single == null) {
                    batch.success = false;
                    batch.error_message = _("Invalid response from Last.fm");
                    return batch;
                }
                append_scrobble_result ((!) single, 0, items, batch);
            } else if (node_type == Json.NodeType.ARRAY) {
                unowned var arr = ((!) scrobble_node).get_array ();
                if (arr == null) {
                    batch.success = false;
                    batch.error_message = _("Invalid response from Last.fm");
                    return batch;
                }
                uint length = ((!) arr).get_length ();
                for (uint i = 0; i < length; i++) {
                    var element = ((!) arr).get_element (i);
                    if (element.get_node_type () == Json.NodeType.OBJECT) {
                        unowned var single = element.get_object ();
                        if (single != null)
                            append_scrobble_result ((!) single, (int) i, items, batch);
                    }
                }
            } else {
                batch.success = false;
                batch.error_message = _("Invalid response from Last.fm");
                return batch;
            }
            batch.success = true;
            return batch;
        }

        //  --- Request plumbing ----------------------------------------------

        private async LastfmHttpResponse perform_api_call_async (HashTable<string, string> params,
                                                                 Cancellable? cancellable) {
            var response = new LastfmHttpResponse ();
            var full = new HashTable<string, string> (str_hash, str_equal);
            params.foreach ((key, value) => {
                full[key] = value;
            });
            string signature = compute_signature (params, api_secret);
            full["api_sig"] = signature;
            full["format"] = "json";
            string encoded = encode_params (full);

            var message = new Soup.Message ("POST", base_url);
            message.set_request_body_from_bytes (
                "application/x-www-form-urlencoded; charset=utf-8",
                new Bytes ((uint8[]) encoded.data));
            message.request_headers.append ("Accept", "application/json");

            yield lock_async ();
            try {
                if (min_request_interval_ms > 0 && _last_request_ms >= 0) {
                    int64 now_ms = get_monotonic_time () / 1000;
                    int64 wait_ms = _last_request_ms + (int64) min_request_interval_ms - now_ms;
                    if (wait_ms > 0)
                        yield timeout_async ((uint) wait_ms);
                }
                try {
                    var bytes = yield _session.send_and_read_async (message, Priority.DEFAULT, cancellable);
                    response.http_status = message.status_code;
                    response.body = bytes_to_string (bytes);
                } catch (Error e) {
                    if (cancellable != null && ((!) cancellable).is_cancelled ()) {
                        response.cancelled = true;
                        response.error_message = _("Request cancelled");
                    } else {
                        response.network_error = true;
                        response.error_message = e.message;
                    }
                }
                _last_request_ms = get_monotonic_time () / 1000;
            } finally {
                release_lock ();
            }
            return response;
        }

        private bool prepare_call_result (LastfmHttpResponse response, LastfmCallResult result,
                                          out Json.Object? root) {
            root = null;
            if (response.cancelled) {
                result.cancelled = true;
                result.error_message = response.error_message;
                return false;
            }
            if (response.network_error) {
                result.network_error = true;
                result.error_message = response.error_message.length > 0
                    ? response.error_message : _("Network error");
                return false;
            }
            result.http_status = response.http_status;
            root = parse_json_object (response.body);
            if (root != null) {
                int code = 0;
                string message = "";
                if (extract_error ((!) root, out code, out message)) {
                    result.error_code = code;
                    result.error_message = message.length > 0
                        ? message : _("Last.fm error %d").printf (code);
                    root = null;
                    return false;
                }
            }
            if (response.http_status < 200 || response.http_status >= 300) {
                result.error_message = _("Last.fm request failed (HTTP %u)").printf (response.http_status);
                root = null;
                return false;
            }
            if (root == null) {
                result.error_message = _("Invalid response from Last.fm");
                return false;
            }
            return true;
        }

        private bool prepare_batch_result (LastfmHttpResponse response, ScrobbleBatchResult result) {
            if (response.cancelled) {
                result.cancelled = true;
                result.error_message = response.error_message;
                return false;
            }
            if (response.network_error) {
                result.network_error = true;
                result.error_message = response.error_message.length > 0
                    ? response.error_message : _("Network error");
                return false;
            }
            result.http_status = response.http_status;
            var root = parse_json_object (response.body);
            if (root != null) {
                int code = 0;
                string message = "";
                if (extract_error ((!) root, out code, out message)) {
                    result.error_code = code;
                    result.error_message = message.length > 0
                        ? message : _("Last.fm error %d").printf (code);
                    return false;
                }
            }
            if (response.http_status < 200 || response.http_status >= 300) {
                result.error_message = _("Last.fm request failed (HTTP %u)").printf (response.http_status);
                return false;
            }
            if (root == null) {
                result.error_message = _("Invalid response from Last.fm");
                return false;
            }
            return true;
        }

        private static void append_scrobble_result (Json.Object obj, int index,
                                                    GenericArray<ScrobbleItem> items,
                                                    ScrobbleBatchResult batch) {
            var item = new ScrobbleItemResult ();
            item.index = index;
            if (index >= 0 && index < (int) items.length)
                item.queue_id = items[index].queue_id;

            int ignored_code = 0;
            string ignored_message = "";
            unowned Json.Node? ignored_node = obj.get_member ("ignoredMessage");
            if (ignored_node != null) {
                unowned Json.Object? ignored_obj = null;
                if (((!) ignored_node).get_node_type () == Json.NodeType.OBJECT) {
                    ignored_obj = ((!) ignored_node).get_object ();
                } else if (((!) ignored_node).get_node_type () == Json.NodeType.ARRAY) {
                    unowned var arr = ((!) ignored_node).get_array ();
                    if (arr != null && ((!) arr).get_length () > 0) {
                        var first = ((!) arr).get_element (0);
                        if (first.get_node_type () == Json.NodeType.OBJECT)
                            ignored_obj = first.get_object ();
                    }
                }
                if (ignored_obj != null) {
                    unowned var io = (!) ignored_obj;
                    ignored_code = (int) node_to_int (io.get_member ("code"));
                    ignored_message = node_to_string (io.get_member ("#text"));
                }
            }
            item.ignored_code = ignored_code;
            item.ignored_message = ignored_message;
            item.accepted = ignored_code == 0;

            unowned Json.Node? corrected_node = obj.get_member ("corrected");
            if (corrected_node != null) {
                if (((!) corrected_node).get_node_type () == Json.NodeType.VALUE) {
                    string text = node_to_string (corrected_node);
                    item.corrected = text == "1" || text == "true";
                }
            }
            batch.items.add (item);
        }

        private static Json.Object? parse_json_object (string body) {
            if (body.strip ().length == 0)
                return null;
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (body);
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

        private static bool extract_error (Json.Object root, out int code, out string message) {
            code = 0;
            message = "";
            unowned Json.Node? error_node = root.get_member ("error");
            if (error_node == null)
                return false;
            if (((!) error_node).get_node_type () != Json.NodeType.VALUE)
                return false;
            code = (int) node_to_int (error_node);
            message = node_to_string (root.get_member ("message"));
            return code != 0 || message.length > 0;
        }

        private static int64 node_to_int (Json.Node? node) {
            if (node == null || ((!) node).is_null ())
                return 0;
            var type = ((!) node).get_value_type ();
            if (type == typeof (string)) {
                string text = ((!) node).get_string () ?? "";
                int value = 0;
                return int.try_parse (text.strip (), out value) ? value : 0;
            }
            if (type == typeof (bool))
                return ((!) node).get_boolean () ? 1 : 0;
            if (type == typeof (int64))
                return ((!) node).get_int ();
            if (type == typeof (double))
                return (int64) ((!) node).get_double ();
            return 0;
        }

        private static string node_to_string (Json.Node? node) {
            if (node == null || ((!) node).is_null ())
                return "";
            var type = ((!) node).get_value_type ();
            if (type == typeof (string))
                return ((!) node).get_string () ?? "";
            if (type == typeof (int64))
                return ((!) node).get_int ().to_string ();
            if (type == typeof (double))
                return ((!) node).get_double ().to_string ();
            if (type == typeof (bool))
                return ((!) node).get_boolean () ? "true" : "false";
            return "";
        }

        private static string bytes_to_string (GLib.Bytes bytes) {
            var data = bytes.get_data ();
            if (data == null || data.length == 0)
                return "";
            var builder = new StringBuilder ();
            builder.append_len ((string) data, data.length);
            return builder.str;
        }

        private async void lock_async () {
            while (_locked)
                yield timeout_async (10);
            _locked = true;
        }

        private void release_lock () {
            _locked = false;
        }

        private static async void timeout_async (uint ms) {
            Timeout.add (ms, timeout_async.callback);
            yield;
        }
    }
}
