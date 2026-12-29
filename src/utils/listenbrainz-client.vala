namespace G4 {

    public class ListenBrainzTokenResult : Object {
        public bool valid = false;
        public string username = "";
        public int status = 0;
        public string error_message = "";
        public bool transient_error = false;
        public bool cancelled = false;
    }

    public class ListenBrainzSubmitResult : Object {
        public bool success = false;
        public bool transient_error = false;
        public bool rate_limited = false;
        public bool cancelled = false;
        public int status = 0;
        public string error_message = "";
        public string rate_limit_remaining = "";
        public string rate_limit_reset_in = "";
        public string rate_limit_reset = "";
        public string retry_after = "";
        public int64 reset_in_seconds = 0;
        public int64 retry_after_seconds = 0;
        public int64 rate_limit_reset_unix = 0;
    }

    private class LbHttpResponse : Object {
        public uint status = 0;
        public string body = "";
        public bool network_error = false;
        public bool cancelled = false;
        public string error_message = "";
        public string rate_limit_remaining = "";
        public string rate_limit_reset_in = "";
        public string rate_limit_reset = "";
        public string retry_after = "";
        public int64 reset_in_seconds = 0;
        public int64 retry_after_seconds = 0;
        public int64 rate_limit_reset_unix = 0;
    }

    //  ListenBrainz 1.x API client (validate-token + submit-listens).
    //  Pure GLib/Soup/Json: no Config/Application/Gtk/Gst references so tests can
    //  point base_url at a local mock server.
    public class ListenBrainzClient : Object {
        public const string DEFAULT_BASE_URL = "https://api.listenbrainz.org";
        public const string DEFAULT_USER_AGENT = "g4music/4.6.2 ( https://github.com/haytham818/g4music )";
        public const int64 MIN_TIMESTAMP = 1033430400;

        public string user_agent = DEFAULT_USER_AGENT;
        public string base_url = DEFAULT_BASE_URL;
        public uint min_request_interval_ms = 1000;
        public int64 backoff_base_s = 15;
        public int64 backoff_max_s = 3600;
        public double backoff_jitter = 0.2;

        private Soup.Session _session;
        private bool _locked = false;
        private int64 _last_request_ms = -1;

        public ListenBrainzClient (string user_agent = DEFAULT_USER_AGENT,
                                   string base_url = DEFAULT_BASE_URL,
                                   uint min_request_interval_ms = 1000,
                                   int64 backoff_base_s = 15,
                                   int64 backoff_max_s = 3600,
                                   double backoff_jitter = 0.2) {
            this.user_agent = user_agent;
            this.base_url = base_url;
            this.min_request_interval_ms = min_request_interval_ms;
            this.backoff_base_s = backoff_base_s;
            this.backoff_max_s = backoff_max_s;
            this.backoff_jitter = backoff_jitter;
            _session = new Soup.Session ();
            _session.user_agent = user_agent;
            _session.timeout = 10;
            _session.idle_timeout = 30;
        }

        public async ListenBrainzTokenResult validate_token_async (string token,
                                                                    Cancellable? cancellable = null) {
            var result = new ListenBrainzTokenResult ();
            var response = yield send_async ("GET", "/1/validate-token", token, null, cancellable);
            if (response.cancelled) {
                result.cancelled = true;
                result.error_message = _("Request cancelled");
                return result;
            }
            if (response.network_error) {
                result.transient_error = true;
                result.error_message = response.error_message.length > 0
                    ? response.error_message : _("Network error");
                return result;
            }
            result.status = (int) response.status;
            var root = parse_json_object (response.body);
            if (response.status == 401 || response.status == 403) {
                result.valid = false;
                result.error_message = api_message (root, _("Invalid ListenBrainz token"));
                return result;
            }
            if (response.status == 429 || response.status >= 500) {
                result.transient_error = true;
                result.error_message = api_message (root,
                    _("ListenBrainz request failed (HTTP %u)").printf (response.status));
                return result;
            }
            if (response.status < 200 || response.status >= 300) {
                result.valid = false;
                result.error_message = api_message (root,
                    _("ListenBrainz request failed (HTTP %u)").printf (response.status));
                return result;
            }
            if (root == null) {
                result.error_message = _("Invalid response from ListenBrainz");
                return result;
            }
            unowned var obj = (!) root;
            bool valid = node_to_bool (obj.get_member ("valid"));
            if (!valid) {
                result.valid = false;
                result.error_message = api_message (root, _("Invalid ListenBrainz token"));
                return result;
            }
            result.valid = true;
            result.username = node_to_string (obj.get_member ("user_name"));
            result.error_message = "";
            return result;
        }

        public async ListenBrainzSubmitResult submit_now_playing_async (string token, string artist,
                                                                        string track, string album,
                                                                        Cancellable? cancellable = null) {
            string body = build_submit_json ("playing_now", artist, track, album, false, 0);
            return yield submit_json_async (token, body, cancellable);
        }

        public async ListenBrainzSubmitResult submit_single_listen_async (string token, string artist,
                                                                           string track, string album,
                                                                           int64 listened_at_unix,
                                                                           Cancellable? cancellable = null) {
            string body = build_submit_json ("single", artist, track, album, true, listened_at_unix);
            return yield submit_json_async (token, body, cancellable);
        }

        public int64 compute_backoff_seconds (int64 attempt_number, int status,
                                              int64 retry_after_s, int64 reset_in_s) {
            if (status == 429) {
                int64 header_wait = retry_after_s > reset_in_s ? retry_after_s : reset_in_s;
                if (header_wait > 0)
                    return header_wait;
                return 60;
            }
            int64 base_delay = backoff_base_s > 0 ? backoff_base_s : 15;
            int64 max_delay = backoff_max_s > 0 ? backoff_max_s : 3600;
            double value = (double) base_delay;
            int64 extra = attempt_number > 1 ? attempt_number - 1 : 0;
            for (int64 i = 0; i < extra && value < (double) max_delay; i++)
                value *= 2.0;
            int64 delay = (int64) value;
            if (delay > max_delay)
                delay = max_delay;
            if (delay < 1)
                delay = 1;
            if (backoff_jitter > 0.0) {
                double jitter = backoff_jitter;
                if (jitter > 0.9)
                    jitter = 0.9;
                double r = Random.next_double ();
                double factor = 1.0 + (r * 2.0 - 1.0) * jitter;
                delay = (int64) ((double) delay * factor);
                if (delay < 1)
                    delay = 1;
            }
            return delay;
        }

        //  --- Internals -----------------------------------------------------

        private async ListenBrainzSubmitResult submit_json_async (string token, string body,
                                                                   Cancellable? cancellable) {
            var result = new ListenBrainzSubmitResult ();
            var response = yield send_async ("POST", "/1/submit-listens", token, body, cancellable);
            copy_rate_headers (response, out result.rate_limit_remaining,
                out result.rate_limit_reset_in, out result.rate_limit_reset,
                out result.retry_after, out result.reset_in_seconds,
                out result.retry_after_seconds, out result.rate_limit_reset_unix);
            if (response.cancelled) {
                result.cancelled = true;
                result.error_message = _("Request cancelled");
                return result;
            }
            if (response.network_error) {
                result.transient_error = true;
                result.error_message = response.error_message.length > 0
                    ? response.error_message : _("Network error");
                return result;
            }
            result.status = (int) response.status;
            var root = parse_json_object (response.body);
            string msg = api_message (root, "");
            if (response.status == 429) {
                result.rate_limited = true;
                result.transient_error = true;
                result.error_message = msg.length > 0
                    ? msg : _("Rate limited by ListenBrainz");
                return result;
            }
            if (response.status >= 500) {
                result.transient_error = true;
                result.error_message = msg.length > 0
                    ? msg : _("ListenBrainz request failed (HTTP %u)").printf (response.status);
                return result;
            }
            if (response.status < 200 || response.status >= 300) {
                result.error_message = msg.length > 0
                    ? msg : _("ListenBrainz request failed (HTTP %u)").printf (response.status);
                return result;
            }
            //  HTTP 200 can still carry an API error payload.
            if (msg.length > 0) {
                result.error_message = msg;
                return result;
            }
            result.success = true;
            result.error_message = "";
            return result;
        }

        private async LbHttpResponse send_async (string method, string path, string token,
                                                 string? json_body, Cancellable? cancellable) {
            var response = new LbHttpResponse ();
            var message = new Soup.Message (method, url_for (path));
            if (token.length > 0)
                message.request_headers.append ("Authorization", "Token " + token);
            message.request_headers.append ("Accept", "application/json");
            if (json_body != null) {
                string body = (!) json_body;
                uint8[] payload = new uint8[body.length];
                for (int i = 0; i < body.length; i++)
                    payload[i] = (uint8) body[i];
                message.set_request_body_from_bytes ("application/json", new Bytes (payload));
            }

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
                    response.status = message.status_code;
                    response.body = bytes_to_text (bytes);
                    response.rate_limit_remaining = header_value (message, "X-RateLimit-Remaining");
                    response.rate_limit_reset_in = header_value (message, "X-RateLimit-Reset-In");
                    response.rate_limit_reset = header_value (message, "X-RateLimit-Reset");
                    response.retry_after = header_value (message, "Retry-After");
                    response.reset_in_seconds = parse_int64_or_zero (response.rate_limit_reset_in);
                    response.retry_after_seconds = parse_int64_or_zero (response.retry_after);
                    response.rate_limit_reset_unix = parse_int64_or_zero (response.rate_limit_reset);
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

        private string url_for (string path) {
            string base_part = base_url;
            while (base_part.length > 0 && base_part.has_suffix ("/"))
                base_part = base_part.substring (0, base_part.length - 1);
            string suffix = path.has_prefix ("/") ? path : "/" + path;
            return base_part + suffix;
        }

        private static string build_submit_json (string listen_type, string artist, string track,
                                                 string album, bool include_listened_at,
                                                 int64 listened_at_unix) {
            var builder = new Json.Builder ();
            builder.begin_object ();
            builder.set_member_name ("listen_type");
            builder.add_string_value (listen_type);
            builder.set_member_name ("payload");
            builder.begin_array ();
            builder.begin_object ();
            if (include_listened_at) {
                builder.set_member_name ("listened_at");
                builder.add_int_value (listened_at_unix);
            }
            builder.set_member_name ("track_metadata");
            builder.begin_object ();
            builder.set_member_name ("artist_name");
            builder.add_string_value (artist);
            builder.set_member_name ("track_name");
            builder.add_string_value (track);
            if (album.strip ().length > 0) {
                builder.set_member_name ("release_name");
                builder.add_string_value (album);
            }
            builder.end_object ();
            builder.end_object ();
            builder.end_array ();
            builder.end_object ();
            var root = builder.get_root ();
            if (root == null)
                return "{}";
            var generator = new Json.Generator ();
            generator.set_root ((!) root);
            size_t length = 0;
            return generator.to_data (out length);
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

        private static string api_message (Json.Object? root, string fallback) {
            if (root == null)
                return fallback;
            unowned var obj = (!) root;
            string error = node_to_string (obj.get_member ("error"));
            if (error.length > 0)
                return error;
            string message = node_to_string (obj.get_member ("message"));
            if (message.length > 0)
                return message;
            return fallback;
        }

        private static bool node_to_bool (Json.Node? node) {
            if (node == null || ((!) node).is_null ())
                return false;
            if (((!) node).get_node_type () != Json.NodeType.VALUE)
                return false;
            var type = ((!) node).get_value_type ();
            if (type == typeof (bool))
                return ((!) node).get_boolean ();
            if (type == typeof (string)) {
                string text = ((!) node).get_string () ?? "";
                return text == "true" || text == "1";
            }
            return false;
        }

        private static string node_to_string (Json.Node? node) {
            if (node == null || ((!) node).is_null ())
                return "";
            if (((!) node).get_node_type () != Json.NodeType.VALUE)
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

        private static string header_value (Soup.Message message, string name) {
            string? value = message.response_headers.get_one (name);
            return value != null ? (string) value : "";
        }

        private static int64 parse_int64_or_zero (string text) {
            string s = text.strip ();
            if (s.length == 0)
                return 0;
            int64 value = 0;
            return int64.try_parse (s, out value) ? value : 0;
        }

        private static void copy_rate_headers (LbHttpResponse response,
                                               out string remaining, out string reset_in,
                                               out string reset, out string retry_after,
                                               out int64 reset_in_s, out int64 retry_after_s,
                                               out int64 reset_unix) {
            remaining = response.rate_limit_remaining;
            reset_in = response.rate_limit_reset_in;
            reset = response.rate_limit_reset;
            retry_after = response.retry_after;
            reset_in_s = response.reset_in_seconds;
            retry_after_s = response.retry_after_seconds;
            reset_unix = response.rate_limit_reset_unix;
        }

        private static string bytes_to_text (Bytes bytes) {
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
