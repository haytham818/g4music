namespace G4 {

    //  Runtime facade for local listening history, statistics and Last.fm
    //  scrobbling. Implements the shared UI contract in listening-contract.vala.
    public class ListeningManager : Object {
        public signal void history_changed ();
        public signal void lastfm_state_changed ();
        public signal void listenbrainz_state_changed ();
        //  Emitted on loopback-callback auth completion (success or failure) and
        //  on successful manual completion. NOT emitted when manual
        //  complete_lastfm_auth_async fails with token-not-authorized (error 14).
        public signal void lastfm_auth_finished (bool success, string message);

        private Application _app;
        private Settings _settings;
        private GstPlayer _player;
        private StatsStore _store;
        private PlaybackTracker _tracker;
        private LastfmClient _client;
        private ListenBrainzClient _lb_client;
        private LastfmCredentials _credentials;
        private LastfmAuthServer? _auth_server = null;
        private unowned GLib.NetworkMonitor _network_monitor;

        //  Contract properties backing fields.
        private bool _lastfm_connected = false;
        private string _lastfm_username = "";
        private bool _lastfm_authorizing = false;
        private bool _lastfm_syncing = false;
        private uint _lastfm_pending_count = 0;
        private string _lastfm_status_text = "";
        private string _lastfm_last_error = "";
        private bool _lastfm_needs_reauth = false;
        private bool _lastfm_has_api_credentials = false;
        private string _lastfm_saved_api_key = "";
        private bool _lastfm_credentials_persistent = true;
        private string _lastfm_auth_url = "";
        private string _lastfm_auth_message = "";
        private string _lastfm_callback_url = "";
        private string _lastfm_auth_status_text = "";

        //  ListenBrainz contract properties backing fields.
        private bool _listenbrainz_connected = false;
        private string _listenbrainz_username = "";
        private bool _listenbrainz_connecting = false;
        private bool _listenbrainz_syncing = false;
        private uint _listenbrainz_pending_count = 0;
        private string _listenbrainz_status_text = "";
        private string _listenbrainz_last_error = "";
        private bool _listenbrainz_needs_reauth = false;

        //  Internal state.
        private bool _stats_tracking = true;
        private bool _lastfm_enabled = true;
        private bool _lastfm_now_playing_enabled = true;
        private bool _listenbrainz_enabled = true;
        private bool _listenbrainz_now_playing_enabled = true;
        private bool _credentials_loaded = false;
        private bool _credentials_load_started = false;
        private string _api_key = "";
        private string _api_secret = "";
        private string _session_key = "";
        private string _pending_token = "";
        private Cancellable? _auth_cancellable = null;
        private uint _auth_generation = 0;
        private bool _lastfm_manual_only = false;
        private bool _exchange_in_progress = false;
        private bool _lastfm_config_error = false;
        private uint _callback_port = 43841;

        private string _track_uri = "";
        private string _duration_uri = "";
        private int64 _duration_ms = 0;
        private bool _is_playing = false;
        private bool _now_playing_sent = false;
        private bool _lb_now_playing_sent = false;
        private int64 _active_play_id = 0;
        private string _active_session_key = "";
        private int64 _last_db_update_listened = 0;

        private uint _flush_timer_id = 0;
        private int64 _flush_timer_due_mono_ms = 0;
        private bool _flush_in_progress = false;
        private bool _lastfm_flush_again = false;
        private uint _flush_generation = 0;
        private Cancellable? _flush_cancellable = null;
        private int64 _rate_limit_until_unix = 0;

        //  ListenBrainz internal state.
        private string _lb_token = "";
        private bool _lb_config_error = false;
        private int64 _lb_rate_limit_until_unix = 0;
        private uint _lb_flush_timer_id = 0;
        private int64 _lb_flush_timer_due_mono_ms = 0;
        private bool _lb_flush_in_progress = false;
        private bool _lb_flush_again = false;
        private Cancellable? _lb_flush_cancellable = null;
        private uint _lb_flush_generation = 0;
        private Cancellable? _lb_connect_cancellable = null;
        private uint _lb_connect_generation = 0;

        public ListeningManager (Application app) {
            _app = app;
            _settings = app.settings;
            _player = app.player;

            _stats_tracking = read_setting_bool ("stats-tracking", true);
            _lastfm_enabled = read_setting_bool ("lastfm-enabled", true);
            _lastfm_now_playing_enabled = read_setting_bool ("lastfm-now-playing", true);
            _listenbrainz_enabled = read_setting_bool ("listenbrainz-enabled", true);
            _listenbrainz_now_playing_enabled = read_setting_bool ("listenbrainz-now-playing", true);

            _callback_port = parse_callback_port ();
            _lastfm_callback_url = @"http://127.0.0.1:$(_callback_port)/lastfm/callback";

            string db_path = Environment.get_user_data_dir () + "/" + Config.APP_ID + "/stats.db";
            _store = new StatsStore.with_path (db_path);
            if (!_store.open ())
                warning ("ListeningManager: failed to open history database\n");
            _update_pending_count ();
            _update_listenbrainz_pending_count ();

            _tracker = new PlaybackTracker ();
            _tracker.track_started.connect (on_track_started);
            _tracker.track_metadata_updated.connect (on_track_metadata_updated);
            _tracker.play_validated.connect (on_play_validated);
            _tracker.play_updated.connect (on_play_updated);
            _tracker.session_settled.connect (on_session_settled);

            string api_base = Environment.get_variable ("G4MUSIC_LASTFM_API_BASE") ?? "";
            if (api_base.length == 0)
                api_base = LastfmClient.DEFAULT_BASE_URL;
            uint min_interval = 1000;
            string interval_env = Environment.get_variable ("G4MUSIC_LASTFM_MIN_INTERVAL_MS") ?? "";
            uint parsed_interval = 0;
            if (interval_env.length > 0 && uint.try_parse (interval_env, out parsed_interval))
                min_interval = parsed_interval;
            _client = new LastfmClient ("", "", api_base,
                "G4Music/4.6.2 (https://github.com/haytham818/g4music)", min_interval);

            string lb_base = Environment.get_variable ("G4MUSIC_LISTENBRAINZ_API_BASE") ?? "";
            if (lb_base.length == 0)
                lb_base = ListenBrainzClient.DEFAULT_BASE_URL;
            uint lb_min_interval = 1000;
            string lb_interval_env = Environment.get_variable ("G4MUSIC_LISTENBRAINZ_MIN_INTERVAL_MS") ?? "";
            uint parsed_lb_interval = 0;
            if (lb_interval_env.length > 0 && uint.try_parse (lb_interval_env, out parsed_lb_interval))
                lb_min_interval = parsed_lb_interval;
            _lb_client = new ListenBrainzClient (
                "g4music/4.6.2 ( https://github.com/haytham818/g4music )",
                lb_base, lb_min_interval);

            string cred_path = Environment.get_user_data_dir () + "/" + Config.APP_ID
                + "/lastfm-credentials.json";
            _credentials = new LastfmCredentials (File.new_for_path (cred_path));
            _start_credentials_load ();

            _app.music_changed.connect (on_music_changed);
            _player.state_changed.connect (on_state_changed);
            _player.position_updated.connect (on_position_updated);
            _player.duration_changed.connect (on_duration_changed);
            _player.error.connect (on_player_error);
            _app.track_ended.connect (on_track_ended);

            _settings.changed.connect (on_settings_changed);
            _network_monitor = GLib.NetworkMonitor.get_default ();
            _network_monitor.network_changed.connect (on_network_changed);

            _update_status_texts ();
            _update_listenbrainz_status_texts ();
        }

        //  --- Contract read-only properties ---------------------------------

        public bool lastfm_connected { get { return _lastfm_connected; } }
        public string lastfm_username { get { return _lastfm_username; } }
        public bool lastfm_authorizing { get { return _lastfm_authorizing; } }
        public bool lastfm_syncing { get { return _lastfm_syncing; } }
        public uint lastfm_pending_count { get { return _lastfm_pending_count; } }
        public string lastfm_status_text { get { return _lastfm_status_text; } }
        public string lastfm_last_error { get { return _lastfm_last_error; } }
        public bool lastfm_needs_reauth { get { return _lastfm_needs_reauth; } }
        public bool lastfm_has_api_credentials { get { return _lastfm_has_api_credentials; } }
        public string lastfm_saved_api_key { get { return _lastfm_saved_api_key; } }
        public bool lastfm_credentials_persistent { get { return _lastfm_credentials_persistent; } }
        public string lastfm_auth_url { get { return _lastfm_auth_url; } }
        public string lastfm_callback_url { get { return _lastfm_callback_url; } }
        public string lastfm_auth_status_text { get { return _lastfm_auth_status_text; } }
        public string lastfm_auth_message { get { return _lastfm_auth_message; } }

        public bool listenbrainz_connected { get { return _listenbrainz_connected; } }
        public string listenbrainz_username { get { return _listenbrainz_username; } }
        public bool listenbrainz_connecting { get { return _listenbrainz_connecting; } }
        public bool listenbrainz_syncing { get { return _listenbrainz_syncing; } }
        public uint listenbrainz_pending_count { get { return _listenbrainz_pending_count; } }
        public string listenbrainz_status_text { get { return _listenbrainz_status_text; } }
        public string listenbrainz_last_error { get { return _listenbrainz_last_error; } }
        public bool listenbrainz_needs_reauth { get { return _listenbrainz_needs_reauth; } }

        public HistorySummary query_summary (StatsPeriod period) {
            if (!_store.opened)
                return new HistorySummary ();
            return _store.query_summary (period, now_unix ());
        }

        public void clear_history () {
            if (_store.opened)
                _store.clear_history ();
            _active_play_id = 0;
            _active_session_key = "";
            history_changed ();
        }

        public void flush () {
            cancel_flush_timer ();
            cancel_lb_flush_timer ();
            stop_auth_server ();
            _auth_generation = AuthGeneration.advance (_auth_generation);
            if (_auth_cancellable != null) {
                ((!) _auth_cancellable).cancel ();
                _auth_cancellable = null;
            }
            if (_flush_cancellable != null) {
                ((!) _flush_cancellable).cancel ();
                _flush_cancellable = null;
            }
            if (_lb_flush_cancellable != null) {
                ((!) _lb_flush_cancellable).cancel ();
                _lb_flush_cancellable = null;
            }
            if (_lb_connect_cancellable != null) {
                ((!) _lb_connect_cancellable).cancel ();
                _lb_connect_cancellable = null;
            }
            _flush_generation++;
            _lb_connect_generation++;
            _lb_flush_generation++;
            _flush_in_progress = false;
            _lastfm_syncing = false;
            _lastfm_flush_again = false;
            _lb_flush_in_progress = false;
            _lb_flush_again = false;
            _listenbrainz_connecting = false;
            _listenbrainz_syncing = false;
            int64 now = now_unix ();
            _tracker.flush (now);
            if (_active_play_id > 0 && _store.opened) {
                //  session_settled normally updated it; this is a safety net.
                _active_play_id = 0;
                _active_session_key = "";
            }
            _update_pending_count ();
            _update_status_texts ();
            _update_listenbrainz_pending_count ();
            _update_listenbrainz_status_texts ();
        }

        //  --- Last.fm API credentials / authorization ------------------------

        public async bool save_api_credentials_async (string api_key, string api_secret,
                                                       Cancellable? cancellable = null) {
            yield wait_credentials_loaded_async ();
            string key = api_key.strip ();
            string secret = api_secret.strip ();
            if (!is_valid_api_key (key)) {
                _lastfm_auth_message = _("Last.fm API key must be 32 hexadecimal characters.");
                _lastfm_last_error = _lastfm_auth_message;
                _update_status_texts ();
                lastfm_state_changed ();
                return false;
            }
            if (secret.length == 0) {
                _lastfm_auth_message = _("Last.fm API secret cannot be empty.");
                _lastfm_last_error = _lastfm_auth_message;
                _update_status_texts ();
                lastfm_state_changed ();
                return false;
            }

            bool changed = key != _credentials.api_key || secret != _credentials.api_secret;
            if (changed) {
                //  Changing API credentials invalidates any in-flight token
                //  flow even before a session existed.
                cancel_lastfm_auth ();
                if (_session_key.length > 0 || _credentials.session_key.length > 0) {
                    yield _credentials.clear_session_async (cancellable);
                    _session_key = "";
                    _lastfm_connected = false;
                    _lastfm_username = "";
                    _lastfm_needs_reauth = false;
                    _lastfm_config_error = false;
                    _lastfm_last_error = "";
                }
            }
            bool saved = yield _credentials.save_api_credentials_async (key, secret, cancellable);
            _api_key = key;
            _api_secret = secret;
            _client.api_key = key;
            _client.api_secret = secret;
            _lastfm_has_api_credentials = key.length > 0 && secret.length > 0;
            _lastfm_saved_api_key = key;
            _lastfm_credentials_persistent = _credentials.persistent;
            if (changed) {
                _lastfm_config_error = false;
                _lastfm_last_error = "";
                _lastfm_auth_message = "";
            }
            _update_status_texts ();
            lastfm_state_changed ();
            return saved;
        }

        public async bool begin_lastfm_auth_async (Cancellable? cancellable = null) {
            yield wait_credentials_loaded_async ();
            if (!_lastfm_has_api_credentials || _api_key.length == 0 || _api_secret.length == 0) {
                _lastfm_auth_message = _("Enter Last.fm API credentials first.");
                _lastfm_auth_status_text = _lastfm_auth_message;
                _update_status_texts ();
                lastfm_state_changed ();
                return false;
            }
            if (_lastfm_authorizing)
                cancel_lastfm_auth ();

            _auth_generation = AuthGeneration.advance (_auth_generation);
            uint generation = _auth_generation;
            var cancel = new Cancellable ();
            _auth_cancellable = cancel;
            _lastfm_authorizing = true;
            _pending_token = "";
            _lastfm_auth_url = "";
            _lastfm_auth_message = "";
            _lastfm_auth_status_text = _("Requesting a Last.fm authorization token…");
            _update_status_texts ();
            lastfm_state_changed ();

            var token_result = yield _client.fetch_token_async (cancel);
            if (!AuthGeneration.is_current (generation, _auth_generation)
                    || cancel.is_cancelled ())
                return false;
            if (!_lastfm_authorizing) {
                //  Cancelled while waiting for the token.
                _lastfm_auth_status_text = "";
                lastfm_state_changed ();
                return false;
            }
            if (!token_result.success) {
                _lastfm_authorizing = false;
                _lastfm_auth_message = readable_auth_error (token_result);
                _lastfm_auth_status_text = _lastfm_auth_message;
                _update_status_texts ();
                lastfm_state_changed ();
                return false;
            }

            _pending_token = token_result.token;
            _lastfm_auth_url = _("https://www.last.fm/api/auth/?api_key=%s&token=%s").printf (
                LastfmClient.form_urlencode (_api_key), LastfmClient.form_urlencode (_pending_token));

            stop_auth_server ();
            _lastfm_manual_only = false;
            var server = new LastfmAuthServer (_callback_port);
            server.set_expected_token (_pending_token);
            server.token_received.connect (on_loopback_token_received);
            string start_error = "";
            if (server.start (out start_error)) {
                _auth_server = server;
            } else {
                _lastfm_manual_only = true;
                _auth_server = null;
            }
            _lastfm_auth_status_text = _lastfm_manual_only
                ? _("Open the link in your browser, then choose Finish Sign-In.")
                : _("Open the link in your browser to authorize Last.fm.");
            _lastfm_auth_message = "";
            _update_status_texts ();
            lastfm_state_changed ();
            return true;
        }

        public async bool complete_lastfm_auth_async (Cancellable? cancellable = null) {
            yield wait_credentials_loaded_async ();
            if (_lastfm_connected && _session_key.length > 0)
                return true;
            while (_exchange_in_progress) {
                if (cancellable != null && ((!) cancellable).is_cancelled ())
                    return false;
                yield timeout_async (20);
            }
            if (_lastfm_connected && _session_key.length > 0)
                return true;
            if (_pending_token.length == 0) {
                _lastfm_auth_message = _("No Last.fm authorization is in progress.");
                _lastfm_auth_status_text = _lastfm_auth_message;
                _update_status_texts ();
                lastfm_state_changed ();
                return false;
            }
            return yield run_token_exchange_async (_pending_token, false, cancellable);
        }

        public void cancel_lastfm_auth () {
            _auth_generation = AuthGeneration.advance (_auth_generation);
            if (_auth_cancellable != null) {
                ((!) _auth_cancellable).cancel ();
                _auth_cancellable = null;
            }
            stop_auth_server ();
            _lastfm_authorizing = false;
            _pending_token = "";
            _lastfm_auth_url = "";
            _lastfm_auth_message = "";
            _lastfm_auth_status_text = "";
            _update_status_texts ();
            lastfm_state_changed ();
        }

        public async void sign_out_lastfm_async (bool clear_queue, Cancellable? cancellable = null) {
            yield wait_credentials_loaded_async ();
            cancel_flush_timer ();
            _flush_generation++;
            if (_flush_cancellable != null) {
                ((!) _flush_cancellable).cancel ();
                _flush_cancellable = null;
            }
            _flush_in_progress = false;
            _lastfm_syncing = false;
            _lastfm_flush_again = false;
            stop_auth_server ();
            _auth_generation = AuthGeneration.advance (_auth_generation);
            if (_auth_cancellable != null) {
                ((!) _auth_cancellable).cancel ();
                _auth_cancellable = null;
            }
            _pending_token = "";
            _lastfm_authorizing = false;
            _lastfm_auth_url = "";
            _session_key = "";
            _lastfm_connected = false;
            _lastfm_username = "";
            _lastfm_needs_reauth = false;
            _lastfm_config_error = false;
            _lastfm_last_error = "";
            _lastfm_auth_message = "";
            _lastfm_auth_status_text = "";
            _rate_limit_until_unix = 0;

            yield _credentials.clear_session_async (cancellable);
            _lastfm_credentials_persistent = _credentials.persistent;
            if (clear_queue && _store.opened) {
                _store.clear_scrobbles ();
            }
            _update_pending_count ();
            _update_status_texts ();
            lastfm_state_changed ();
        }

        public async void retry_scrobbles_async (Cancellable? cancellable = null) {
            yield wait_credentials_loaded_async ();
            if (!_lastfm_connected || _session_key.length == 0) {
                _lastfm_last_error = _("Not connected to Last.fm.");
                _update_status_texts ();
                lastfm_state_changed ();
                return;
            }
            if (_lastfm_needs_reauth) {
                _lastfm_last_error = _("Last.fm login expired. Please reconnect.");
                _update_status_texts ();
                lastfm_state_changed ();
                return;
            }
            if (!_lastfm_enabled) {
                _lastfm_last_error = _("Last.fm scrobbling is disabled.");
                _update_status_texts ();
                lastfm_state_changed ();
                return;
            }
            int64 now = now_unix ();
            if (_rate_limit_until_unix > now) {
                int64 remaining = _rate_limit_until_unix - now;
                _lastfm_last_error = _("Rate limited by Last.fm. Try again in %lld seconds.").printf ((long) remaining);
                _update_status_texts ();
                lastfm_state_changed ();
                return;
            }
            if (_rate_limit_until_unix > 0 && _rate_limit_until_unix <= now)
                _rate_limit_until_unix = 0;
            //  Manual retry lifts the config pause once and resets backoff so
            //  the user gets immediate feedback if the error still exists.
            _lastfm_config_error = false;
            _lastfm_last_error = "";
            if (_store.opened)
                _store.reset_scrobble_backoff ();
            yield flush_async (true, cancellable);
        }

        public void clear_scrobble_queue () {
            _flush_generation++;
            cancel_flush_timer ();
            if (_flush_cancellable != null) {
                ((!) _flush_cancellable).cancel ();
                _flush_cancellable = null;
            }
            _flush_in_progress = false;
            _lastfm_syncing = false;
            _lastfm_flush_again = false;
            if (_store.opened)
                _store.clear_scrobbles ();
            _update_pending_count ();
            _update_status_texts ();
            lastfm_state_changed ();
        }

        //  --- ListenBrainz API ----------------------------------------------

        public async bool connect_listenbrainz_async (string user_token,
                                                       Cancellable? cancellable = null) {
            yield wait_credentials_loaded_async ();
            string token = user_token.strip ();
            if (token.length == 0) {
                _listenbrainz_last_error = _("Enter your ListenBrainz user token.");
                _update_listenbrainz_status_texts ();
                listenbrainz_state_changed ();
                return false;
            }
            _lb_connect_generation++;
            uint generation = _lb_connect_generation;
            if (_lb_connect_cancellable != null) {
                ((!) _lb_connect_cancellable).cancel ();
                _lb_connect_cancellable = null;
            }
            var cancel = cancellable ?? new Cancellable ();
            _lb_connect_cancellable = cancel;
            _listenbrainz_connecting = true;
            _listenbrainz_last_error = "";
            _update_listenbrainz_status_texts ();
            listenbrainz_state_changed ();

            var validation = yield _lb_client.validate_token_async (token, cancel);
            if (generation != _lb_connect_generation)
                return false;
            _listenbrainz_connecting = false;
            _lb_connect_cancellable = null;

            if (!validation.valid) {
                if (validation.cancelled) {
                    _listenbrainz_last_error = _("ListenBrainz connection cancelled.");
                } else if (validation.transient_error) {
                    _listenbrainz_last_error = validation.error_message.length > 0
                        ? validation.error_message : _("Network error while contacting ListenBrainz.");
                } else {
                    _listenbrainz_last_error = _("Invalid ListenBrainz token. Copy the user token from listenbrainz.org/settings.");
                }
                _update_listenbrainz_status_texts ();
                listenbrainz_state_changed ();
                return false;
            }

            string username = validation.username;
            bool saved = yield _credentials.save_listenbrainz_token_async (token, username, cancel);
            if (generation != _lb_connect_generation)
                return false;
            if (!saved) {
                _listenbrainz_last_error = _("Could not save ListenBrainz credentials.");
                _update_listenbrainz_status_texts ();
                listenbrainz_state_changed ();
                return false;
            }
            _lb_token = token;
            _listenbrainz_username = username;
            _listenbrainz_connected = true;
            _listenbrainz_needs_reauth = false;
            _lb_config_error = false;
            _lb_rate_limit_until_unix = 0;
            _listenbrainz_last_error = "";
            _lb_now_playing_sent = false;
            handle_listenbrainz_session_owner ();
            _update_listenbrainz_pending_count ();
            _update_listenbrainz_status_texts ();
            listenbrainz_state_changed ();
            if (_listenbrainz_enabled && _listenbrainz_pending_count > 0)
                schedule_lb_flush (0);
            maybe_send_now_playing ();
            return true;
        }

        public async void disconnect_listenbrainz_async (bool clear_queue,
                                                          Cancellable? cancellable = null) {
            yield wait_credentials_loaded_async ();
            _lb_connect_generation++;
            if (_lb_connect_cancellable != null) {
                ((!) _lb_connect_cancellable).cancel ();
                _lb_connect_cancellable = null;
            }
            _lb_flush_generation++;
            cancel_lb_flush_timer ();
            if (_lb_flush_cancellable != null) {
                ((!) _lb_flush_cancellable).cancel ();
                _lb_flush_cancellable = null;
            }
            _listenbrainz_connecting = false;
            _listenbrainz_syncing = false;
            _lb_flush_in_progress = false;
            _lb_flush_again = false;
            _listenbrainz_connected = false;
            _listenbrainz_username = "";
            _lb_token = "";
            _listenbrainz_needs_reauth = false;
            _lb_config_error = false;
            _listenbrainz_last_error = "";
            _lb_rate_limit_until_unix = 0;
            _lb_now_playing_sent = false;

            yield _credentials.clear_listenbrainz_async (cancellable);
            if (clear_queue && _store.opened)
                _store.clear_scrobbles_for_service (StatsStore.SERVICE_LISTENBRAINZ);
            _update_listenbrainz_pending_count ();
            _update_listenbrainz_status_texts ();
            listenbrainz_state_changed ();
        }

        public async void retry_listenbrainz_async (Cancellable? cancellable = null) {
            yield wait_credentials_loaded_async ();
            if (!_listenbrainz_connected || _lb_token.length == 0) {
                _listenbrainz_last_error = _("Not connected to ListenBrainz.");
                _update_listenbrainz_status_texts ();
                listenbrainz_state_changed ();
                return;
            }
            if (_listenbrainz_needs_reauth) {
                _listenbrainz_last_error = _("ListenBrainz login expired. Please reconnect.");
                _update_listenbrainz_status_texts ();
                listenbrainz_state_changed ();
                return;
            }
            if (!_listenbrainz_enabled) {
                _listenbrainz_last_error = _("ListenBrainz syncing is disabled.");
                _update_listenbrainz_status_texts ();
                listenbrainz_state_changed ();
                return;
            }
            int64 now = now_unix ();
            if (_lb_rate_limit_until_unix > now) {
                int64 remaining = _lb_rate_limit_until_unix - now;
                _listenbrainz_last_error = _("Rate limited by ListenBrainz. Try again in %lld seconds.").printf ((long) remaining);
                _update_listenbrainz_status_texts ();
                listenbrainz_state_changed ();
                return;
            }
            if (_lb_rate_limit_until_unix > 0 && _lb_rate_limit_until_unix <= now)
                _lb_rate_limit_until_unix = 0;
            //  Manual retry lifts the config pause once and re-enables requests.
            _lb_config_error = false;
            _listenbrainz_last_error = "";
            if (_store.opened)
                _store.reset_scrobble_backoff_for_service (StatsStore.SERVICE_LISTENBRAINZ);
            yield flush_listenbrainz_async (true, cancellable);
        }

        public void clear_listenbrainz_queue () {
            _lb_flush_generation++;
            cancel_lb_flush_timer ();
            if (_lb_flush_cancellable != null) {
                ((!) _lb_flush_cancellable).cancel ();
                _lb_flush_cancellable = null;
            }
            _lb_flush_in_progress = false;
            _lb_flush_again = false;
            _listenbrainz_syncing = false;
            if (_store.opened)
                _store.clear_scrobbles_for_service (StatsStore.SERVICE_LISTENBRAINZ);
            _update_listenbrainz_pending_count ();
            _update_listenbrainz_status_texts ();
            listenbrainz_state_changed ();
        }

        //  --- Credentials loading -------------------------------------------

        private void _start_credentials_load () {
            if (_credentials_load_started)
                return;
            _credentials_load_started = true;
            load_credentials_async.begin ((obj, res) => {
                load_credentials_async.end (res);
            });
        }

        private async void load_credentials_async () {
            yield _credentials.load_async ();
            _credentials_loaded = true;
            _api_key = _credentials.api_key;
            _api_secret = _credentials.api_secret;
            _session_key = _credentials.session_key;
            _lastfm_username = _credentials.username;
            _lastfm_connected = _session_key.length > 0;
            _lastfm_has_api_credentials = _api_key.length > 0 && _api_secret.length > 0;
            _lastfm_saved_api_key = _api_key;
            _lastfm_credentials_persistent = _credentials.persistent;
            _client.api_key = _api_key;
            _client.api_secret = _api_secret;
            if (_lastfm_connected) {
                _lastfm_needs_reauth = false;
                _lastfm_config_error = false;
                handle_new_session_owner ();
            } else {
                _lastfm_username = "";
            }
            _update_pending_count ();
            _update_status_texts ();
            lastfm_state_changed ();
            if (_lastfm_connected && _lastfm_enabled)
                schedule_flush (0);

            _lb_token = _credentials.listenbrainz_token;
            _listenbrainz_username = _credentials.listenbrainz_username;
            _listenbrainz_connected = _lb_token.length > 0;
            if (_listenbrainz_connected) {
                _listenbrainz_needs_reauth = false;
                _lb_config_error = false;
                handle_listenbrainz_session_owner ();
            } else {
                _listenbrainz_username = "";
            }
            _update_listenbrainz_pending_count ();
            _update_listenbrainz_status_texts ();
            listenbrainz_state_changed ();
            if (_listenbrainz_connected && _listenbrainz_enabled
                    && _listenbrainz_pending_count > 0)
                schedule_lb_flush (0);
        }

        private async void wait_credentials_loaded_async () {
            while (!_credentials_loaded)
                yield timeout_async (10);
        }

        //  --- Authorization helpers -----------------------------------------

        private void on_loopback_token_received (string token) {
            if (!_lastfm_authorizing || _pending_token.length == 0 || token != _pending_token)
                return;
            run_loopback_exchange_async.begin (token);
        }

        private async void run_loopback_exchange_async (string token) {
            if (_exchange_in_progress)
                return;
            yield run_token_exchange_async (token, true, null);
        }

        private async bool run_token_exchange_async (string token, bool from_loopback,
                                                      Cancellable? cancellable) {
            uint generation = _auth_generation;
            if (_exchange_in_progress) {
                while (_exchange_in_progress) {
                    if (!AuthGeneration.is_current (generation, _auth_generation))
                        return false;
                    yield timeout_async (20);
                }
                return _lastfm_connected
                    && AuthGeneration.is_current (generation, _auth_generation);
            }
            _exchange_in_progress = true;
            LastfmCallResult? response = null;
            try {
                response = yield _client.fetch_session_async (token, cancellable);
            } finally {
                _exchange_in_progress = false;
            }
            if (!AuthGeneration.is_current (generation, _auth_generation))
                return false;
            if (cancellable != null && ((!) cancellable).is_cancelled ())
                return false;
            if (response == null)
                return false;
            var result = (!) response;
            if (result.success) {
                string key = result.session_key;
                string username = result.username;
                var save_cancel = cancellable ?? _auth_cancellable;
                if (!AuthGeneration.is_current (generation, _auth_generation)
                        || (save_cancel != null && ((!) save_cancel).is_cancelled ()))
                    return false;
                yield _credentials.save_session_async (key, username, save_cancel);
                if (!AuthGeneration.is_current (generation, _auth_generation)
                        || (save_cancel != null && ((!) save_cancel).is_cancelled ())) {
                    //  The session may already be on disk/in the keyring; clear
                    //  it (keeping API key/secret) so a restart cannot silently
                    //  restore a cancelled sign-in.
                    yield _credentials.clear_session_async (null);
                    _lastfm_credentials_persistent = _credentials.persistent;
                    return false;
                }
                _session_key = key;
                _lastfm_username = username;
                _lastfm_connected = true;
                _lastfm_authorizing = false;
                _lastfm_credentials_persistent = _credentials.persistent;
                _pending_token = "";
                _lastfm_auth_url = "";
                _lastfm_auth_message = "";
                _lastfm_last_error = "";
                _lastfm_needs_reauth = false;
                _lastfm_config_error = false;
                _rate_limit_until_unix = 0;
                stop_auth_server ();
                handle_new_session_owner ();
                _lastfm_auth_status_text = _("Last.fm connected.");
                _update_pending_count ();
                _update_status_texts ();
                lastfm_state_changed ();
                string message = username.length > 0
                    ? _("Connected to Last.fm as %s.").printf (username)
                    : _("Connected to Last.fm.");
                lastfm_auth_finished (true, message);
                if (_lastfm_enabled)
                    schedule_flush (0);
                return true;
            }

            if (result.cancelled)
                return false;
            string message = readable_auth_error (result);
            _lastfm_auth_message = message;
            int code = result.error_code;
            if (code == 14) {
                //  Not authorized in browser yet; keep the flow open.
                _lastfm_authorizing = true;
                _lastfm_auth_status_text = message;
                _update_status_texts ();
                if (from_loopback) {
                    stop_auth_server ();
                    lastfm_auth_finished (false, message);
                }
                lastfm_state_changed ();
                return false;
            }
            if (code == 4 || code == 15) {
                _pending_token = "";
                _lastfm_authorizing = false;
                _lastfm_auth_url = "";
                _lastfm_auth_status_text = message;
                stop_auth_server ();
                _update_status_texts ();
                if (from_loopback)
                    lastfm_auth_finished (false, message);
                lastfm_state_changed ();
                return false;
            }
            //  Other errors: keep the message sanitized and stop the loopback listener.
            _lastfm_authorizing = false;
            _lastfm_auth_status_text = message;
            stop_auth_server ();
            _update_status_texts ();
            if (from_loopback)
                lastfm_auth_finished (false, message);
            lastfm_state_changed ();
            return false;
        }

        private string readable_auth_error (LastfmCallResult result) {
            if (result.cancelled)
                return _("Last.fm authorization was cancelled.");
            if (result.network_error)
                return _("Network error while contacting Last.fm.");
            if (result.error_code == 14)
                return _("Authorization has not been completed in the browser yet.");
            if (result.error_code == 4 || result.error_code == 15)
                return _("The Last.fm authorization token is invalid or expired. Please connect again.");
            if (result.error_code != 0) {
                if (result.error_message.length > 0)
                    return _("Last.fm error (%d): %s").printf (result.error_code, result.error_message);
                return _("Last.fm error (%d).").printf (result.error_code);
            }
            if (result.error_message.length > 0)
                return result.error_message;
            return _("Last.fm authorization failed.");
        }

        private void stop_auth_server () {
            if (_auth_server != null) {
                ((!) _auth_server).stop ();
                _auth_server = null;
            }
            _lastfm_manual_only = false;
        }

        private static bool is_valid_api_key (string key) {
            if (key.length != 32)
                return false;
            for (var i = 0; i < key.length; i++) {
                char c = key[i];
                bool hex = (c >= '0' && c <= '9')
                    || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
                if (!hex)
                    return false;
            }
            return true;
        }

        private static uint parse_callback_port () {
            string env = Environment.get_variable ("G4MUSIC_LASTFM_CALLBACK_PORT") ?? "";
            uint port = 0;
            if (env.length > 0 && uint.try_parse (env, out port)) {
                if (port > 0 && port <= 65535)
                    return port;
            }
            return 43841;
        }

        //  --- Playback tracking ---------------------------------------------

        private void on_music_changed (Music? music) {
            int64 mono = get_monotonic_time ();
            int64 unix_ts = now_unix ();
            if (music == null) {
                _tracker.clear_track (unix_ts);
                _track_uri = "";
                _duration_uri = "";
                _duration_ms = 0;
                _now_playing_sent = false;
                _lb_now_playing_sent = false;
                return;
            }
            var m = (!) music;
            string uri = m.uri;
            if (uri != _track_uri) {
                _track_uri = uri;
                _now_playing_sent = false;
                _lb_now_playing_sent = false;
                bool playing = _player.state == Gst.State.PLAYING;
                _is_playing = playing;
                int64 dur = uri == _duration_uri ? _duration_ms : 0;
                _tracker.set_track (build_track_info (m), mono, unix_ts, playing, 0, dur);
            } else {
                _tracker.update_metadata (build_track_info (m));
            }
        }

        private void on_state_changed (Gst.State state) {
            int64 mono = get_monotonic_time ();
            int64 unix_ts = now_unix ();
            _is_playing = state == Gst.State.PLAYING;
            sync_current_music (mono, unix_ts, _is_playing);
            _tracker.update (_is_playing, current_position_ms (), 0, mono, unix_ts);
        }

        private void on_position_updated (Gst.ClockTime position) {
            int64 mono = get_monotonic_time ();
            int64 unix_ts = now_unix ();
            bool playing = _player.state == Gst.State.PLAYING;
            _is_playing = playing;
            sync_current_music (mono, unix_ts, playing);
            _tracker.update (playing, clocktime_to_ms (position), 0, mono, unix_ts);
        }

        private void on_duration_changed (Gst.ClockTime duration) {
            int64 mono = get_monotonic_time ();
            int64 unix_ts = now_unix ();
            var music = _app.current_music;
            if (music == null)
                return;
            var m = (!) music;
            string uri = m.uri;
            int64 ms = clocktime_to_ms (duration);
            if (ms <= 0)
                return;
            //  Keep duration associated with the current URI so a stale value
            //  from a previous stream cannot pollute a new track session.
            _duration_uri = uri;
            _duration_ms = ms;
            sync_current_music (mono, unix_ts, _player.state == Gst.State.PLAYING);
            if (_track_uri == uri)
                _tracker.on_duration (ms);
        }

        private void on_player_error (Error err) {
            //  Application's own error handler runs first and may synchronously
            //  advance to the next track, establishing a new session. Do NOT
            //  touch tracker playback state or feed a stale position here:
            //  only flush the already-validated active play's listened time.
            if (_active_play_id <= 0 || !_store.opened)
                return;
            string key = _tracker.active_session_key;
            if (key.length == 0 || key != _active_session_key)
                return;
            var record = _tracker.active_record;
            if (record == null)
                return;
            var rec = (!) record;
            if (rec.listened_ms <= _last_db_update_listened)
                return;
            _store.update_play (_active_play_id, rec.listened_ms, rec.ended_at, rec.duration_ms);
            _last_db_update_listened = rec.listened_ms;
        }

        private void on_track_ended () {
            int64 mono = get_monotonic_time ();
            int64 unix_ts = now_unix ();
            _tracker.on_track_ended (mono, unix_ts);
        }

        private void sync_current_music (int64 mono, int64 unix_ts, bool playing) {
            var music = _app.current_music;
            if (music == null) {
                if (_track_uri.length > 0) {
                    _tracker.clear_track (unix_ts);
                    _track_uri = "";
                    _duration_uri = "";
                    _duration_ms = 0;
                    _now_playing_sent = false;
                    _lb_now_playing_sent = false;
                }
                return;
            }
            var m = (!) music;
            string uri = m.uri;
            if (uri == _track_uri)
                return;
            _track_uri = uri;
            _now_playing_sent = false;
            _lb_now_playing_sent = false;
            int64 dur = uri == _duration_uri ? _duration_ms : 0;
            _tracker.set_track (build_track_info (m), mono, unix_ts, playing,
                playing ? current_position_ms () : 0, dur);
        }

        private TrackInfo build_track_info (Music music) {
            var info = new TrackInfo ();
            info.uri = music.uri;
            info.title = music.title;
            info.artist = music.artist;
            info.album = music.album;
            info.album_artist = music.album_artist;
            var artists = music.get_individual_artists ();
            var arr = new string[artists.length];
            for (uint i = 0; i < artists.length; i++)
                arr[i] = artists[i];
            info.individual_artists = arr;
            return info;
        }

        private int64 current_position_ms () {
            return clocktime_to_ms (_player.position);
        }

        private static int64 clocktime_to_ms (Gst.ClockTime time) {
            if (time == Gst.CLOCK_TIME_NONE)
                return 0;
            double seconds = (double) time / 1000000000.0;
            if (seconds <= 0 || seconds > 2147483647.0)
                return 0;
            return (int64) (seconds * 1000.0 + 0.5);
        }

        private void on_track_started (string session_key, TrackInfo track, int64 started_at) {
            _now_playing_sent = false;
            _lb_now_playing_sent = false;
            maybe_send_now_playing ();
        }

        private void on_track_metadata_updated (string session_key, TrackInfo track) {
            if (session_key.length > 0)
                maybe_send_now_playing ();
        }

        private void on_play_validated (string session_key, ListenRecord record) {
            if (_stats_tracking && _store.opened) {
                int64 id = _store.insert_play (record, session_key);
                if (id > 0) {
                    _active_play_id = id;
                    _active_session_key = session_key;
                    _last_db_update_listened = record.listened_ms;
                    history_changed ();
                }
            }
            if (_lastfm_enabled && _lastfm_connected && _session_key.length > 0 && _store.opened) {
                string artist = effective_scrobble_artist (record.artist, record.album_artist);
                string title = record.title.strip ();
                if (artist.length > 0 && title.length > 0) {
                    var entry = new ScrobbleEntry ();
                    entry.session_key = session_key;
                    entry.artist = artist;
                    entry.track = title;
                    entry.album = record.album;
                    entry.album_artist = record.album_artist;
                    entry.duration_s = record.duration_ms / 1000;
                    entry.timestamp = record.started_at;
                    entry.attempts = 0;
                    entry.next_retry_at = 0;
                    entry.last_error = "";
                    entry.created_at = now_unix ();
                    int64 qid = _store.enqueue_scrobble (entry);
                    if (qid > 0) {
                        if (_store.last_queue_dropped > 0)
                            _lastfm_last_error = _("The scrobble queue was full; oldest pending scrobbles were dropped.");
                        _update_pending_count ();
                        _update_status_texts ();
                        lastfm_state_changed ();
                        schedule_flush (0);
                    }
                }
            }
            if (_listenbrainz_enabled && _listenbrainz_connected
                    && _lb_token.length > 0 && _store.opened) {
                string artist = effective_scrobble_artist (record.artist, record.album_artist);
                string title = record.title.strip ();
                if (artist.length > 0 && title.length > 0) {
                    var entry = new ScrobbleEntry ();
                    entry.service = StatsStore.SERVICE_LISTENBRAINZ;
                    entry.session_key = session_key;
                    entry.artist = artist;
                    entry.track = title;
                    entry.album = record.album;
                    entry.album_artist = record.album_artist;
                    entry.duration_s = record.duration_ms / 1000;
                    entry.timestamp = record.started_at;
                    if (entry.timestamp < ListenBrainzClient.MIN_TIMESTAMP)
                        entry.timestamp = ListenBrainzClient.MIN_TIMESTAMP;
                    entry.attempts = 0;
                    entry.next_retry_at = 0;
                    entry.last_error = "";
                    entry.created_at = now_unix ();
                    int64 qid = _store.enqueue_scrobble_for_service (entry,
                        StatsStore.SERVICE_LISTENBRAINZ);
                    if (qid > 0) {
                        if (_store.last_queue_dropped_for_service (StatsStore.SERVICE_LISTENBRAINZ) > 0) {
                            _listenbrainz_last_error = _("The ListenBrainz queue was full; oldest pending listens were dropped.");
                        }
                        _update_listenbrainz_pending_count ();
                        _update_listenbrainz_status_texts ();
                        listenbrainz_state_changed ();
                        schedule_lb_flush (0);
                    }
                }
            }
        }

        private void on_play_updated (string session_key, ListenRecord record) {
            if (_active_play_id <= 0 || session_key != _active_session_key || !_store.opened)
                return;
            int64 delta = record.listened_ms - _last_db_update_listened;
            if (_is_playing && delta < 5000 && record.listened_ms > _last_db_update_listened)
                return;
            _store.update_play (_active_play_id, record.listened_ms, record.ended_at, record.duration_ms);
            _last_db_update_listened = record.listened_ms;
        }

        private void on_session_settled (string session_key, ListenRecord record) {
            if (_active_play_id > 0 && session_key == _active_session_key && _store.opened) {
                _store.update_play (_active_play_id, record.listened_ms, record.ended_at, record.duration_ms);
                history_changed ();
            }
            if (session_key == _active_session_key) {
                _active_play_id = 0;
                _active_session_key = "";
            }
        }

        private void maybe_send_now_playing () {
            var music = _app.current_music;
            if (music == null)
                return;
            var m = (!) music;
            if (_track_uri.length == 0 || m.uri != _track_uri)
                return;
            string artist = effective_scrobble_artist (m.artist, m.album_artist);
            string title = m.title.strip ();
            if (artist.length == 0 || title.length == 0)
                return;

            if (!_now_playing_sent && _lastfm_enabled && _lastfm_connected
                    && _lastfm_now_playing_enabled && _session_key.length > 0) {
                //  Mark as sent before the request: a failed Now Playing must not retry.
                _now_playing_sent = true;
                var item = new ScrobbleItem ();
                item.artist = artist;
                item.track = title;
                item.album = m.album;
                item.album_artist = m.album_artist;
                int64 dur_ms = _track_uri == _duration_uri ? _duration_ms : 0;
                item.duration_s = dur_ms > 0 ? dur_ms / 1000 : 0;
                _client.update_now_playing_async.begin (_session_key, item, null, (obj, res) => {
                    _client.update_now_playing_async.end (res);
                });
            }

            if (!_lb_now_playing_sent && _listenbrainz_enabled && _listenbrainz_connected
                    && _listenbrainz_now_playing_enabled && _lb_token.length > 0) {
                _lb_now_playing_sent = true;
                _lb_client.submit_now_playing_async.begin (_lb_token, artist, title, m.album, null,
                    (obj, res) => {
                        _lb_client.submit_now_playing_async.end (res);
                    });
            }
        }

        private static string effective_scrobble_artist (string artist, string album_artist) {
            string raw = artist.strip ();
            if (raw.length > 0 && raw != UNKNOWN_ARTIST)
                return raw;
            string fallback = album_artist.strip ();
            if (fallback.length > 0 && fallback != UNKNOWN_ARTIST)
                return fallback;
            return "";
        }

        //  --- Settings / network --------------------------------------------

        private void on_settings_changed (string key) {
            if (key == "stats-tracking") {
                _stats_tracking = read_setting_bool ("stats-tracking", true);
            } else if (key == "lastfm-enabled") {
                _lastfm_enabled = read_setting_bool ("lastfm-enabled", true);
                if (!_lastfm_enabled) {
                    cancel_flush_timer ();
                } else if (_lastfm_connected && !_lastfm_needs_reauth && !_lastfm_config_error) {
                    schedule_flush (0);
                }
                _update_status_texts ();
                lastfm_state_changed ();
            } else if (key == "lastfm-now-playing") {
                _lastfm_now_playing_enabled = read_setting_bool ("lastfm-now-playing", true);
            } else if (key == "listenbrainz-enabled") {
                _listenbrainz_enabled = read_setting_bool ("listenbrainz-enabled", true);
                if (!_listenbrainz_enabled) {
                    cancel_lb_flush_timer ();
                } else if (_listenbrainz_connected && !_listenbrainz_needs_reauth
                        && !_lb_config_error && _store.opened
                        && _store.get_scrobble_count_for_service (StatsStore.SERVICE_LISTENBRAINZ) > 0) {
                    schedule_lb_flush (0);
                }
                _update_listenbrainz_pending_count ();
                _update_listenbrainz_status_texts ();
                listenbrainz_state_changed ();
            } else if (key == "listenbrainz-now-playing") {
                _listenbrainz_now_playing_enabled = read_setting_bool ("listenbrainz-now-playing", true);
            }
        }

        private bool read_setting_bool (string key, bool fallback) {
            if (!_settings.settings_schema.has_key (key))
                return fallback;
            return _settings.get_boolean (key);
        }

        private void on_network_changed (bool available) {
            if (available && _lastfm_enabled && _lastfm_connected
                    && !_lastfm_needs_reauth && !_lastfm_config_error) {
                schedule_flush (0);
            }
            if (available && _listenbrainz_enabled && _listenbrainz_connected
                    && !_listenbrainz_needs_reauth && !_lb_config_error
                    && _store.opened
                    && _store.get_scrobble_count_for_service (StatsStore.SERVICE_LISTENBRAINZ) > 0) {
                schedule_lb_flush (0);
            }
        }

        //  --- Queue / flush -------------------------------------------------

        private void handle_new_session_owner () {
            if (!_store.opened)
                return;
            string username = _lastfm_username;
            if (username.length == 0) {
                _update_pending_count ();
                return;
            }
            string owner = _store.get_meta ("lastfm_queue_owner");
            if (owner.length > 0 && owner != username)
                _store.clear_scrobbles ();
            _store.set_meta ("lastfm_queue_owner", username);
            _update_pending_count ();
        }

        private void _update_pending_count () {
            int64 count = _store.opened ? _store.get_scrobble_count () : 0;
            if (count < 0)
                count = 0;
            if (count > (int64) uint.MAX)
                count = (int64) uint.MAX;
            _lastfm_pending_count = (uint) count;
        }

        private void _update_status_texts () {
            if (_lastfm_authorizing) {
                _lastfm_status_text = _lastfm_manual_only
                    ? _("Waiting for Last.fm authorization (manual).")
                    : _("Waiting for Last.fm authorization.");
            } else if (_lastfm_connected) {
                if (_lastfm_syncing)
                    _lastfm_status_text = _("Syncing scrobbles with Last.fm…");
                else if (_lastfm_needs_reauth)
                    _lastfm_status_text = _("Last.fm login expired. Please reconnect.");
                else if (_lastfm_last_error.length > 0)
                    _lastfm_status_text = _lastfm_last_error;
                else if (_lastfm_pending_count > 0) {
                    string name = _lastfm_username.length > 0 ? _lastfm_username : _("Last.fm");
                    _lastfm_status_text = _("Connected as %s · %u pending").printf (name, _lastfm_pending_count);
                } else {
                    _lastfm_status_text = _lastfm_username.length > 0
                        ? _("Connected as %s").printf (_lastfm_username)
                        : _("Connected to Last.fm");
                }
            } else if (_lastfm_has_api_credentials) {
                _lastfm_status_text = _("Not connected");
            } else {
                _lastfm_status_text = _("Last.fm not configured");
            }
        }

        private void handle_listenbrainz_session_owner () {
            if (!_store.opened)
                return;
            string username = _listenbrainz_username;
            if (username.length == 0) {
                _update_listenbrainz_pending_count ();
                return;
            }
            string owner = _store.get_meta ("listenbrainz_queue_owner");
            if (owner.length > 0 && owner != username
                    && _store.get_scrobble_count_for_service (StatsStore.SERVICE_LISTENBRAINZ) > 0) {
                _store.clear_scrobbles_for_service (StatsStore.SERVICE_LISTENBRAINZ);
            }
            _store.set_meta ("listenbrainz_queue_owner", username);
            _update_listenbrainz_pending_count ();
        }

        private void _update_listenbrainz_pending_count () {
            int64 count = _store.opened
                ? _store.get_scrobble_count_for_service (StatsStore.SERVICE_LISTENBRAINZ) : 0;
            if (count < 0)
                count = 0;
            if (count > (int64) uint.MAX)
                count = (int64) uint.MAX;
            _listenbrainz_pending_count = (uint) count;
        }

        private void _update_listenbrainz_status_texts () {
            if (_listenbrainz_connecting) {
                _listenbrainz_status_text = _("Connecting to ListenBrainz…");
            } else if (_listenbrainz_connected) {
                if (_listenbrainz_needs_reauth)
                    _listenbrainz_status_text = _("ListenBrainz login expired. Please reconnect.");
                else if (_listenbrainz_syncing)
                    _listenbrainz_status_text = _("Syncing listens with ListenBrainz…");
                else if (_listenbrainz_last_error.length > 0)
                    _listenbrainz_status_text = _listenbrainz_last_error;
                else if (_listenbrainz_pending_count > 0) {
                    string name = _listenbrainz_username.length > 0
                        ? _listenbrainz_username : _("ListenBrainz");
                    _listenbrainz_status_text = _("Connected as %s · %u pending").printf (name, _listenbrainz_pending_count);
                } else {
                    _listenbrainz_status_text = _listenbrainz_username.length > 0
                        ? _("Connected as %s").printf (_listenbrainz_username)
                        : _("Connected to ListenBrainz");
                }
            } else {
                _listenbrainz_status_text = _("Not connected");
            }
        }

        private void notify_listenbrainz_state () {
            _update_listenbrainz_pending_count ();
            _update_listenbrainz_status_texts ();
            listenbrainz_state_changed ();
        }

        private void schedule_lb_flush (uint delay_ms) {
            if (!_listenbrainz_enabled || !_listenbrainz_connected || _lb_token.length == 0)
                return;
            if (_listenbrainz_needs_reauth || _lb_config_error)
                return;
            if (!_store.opened)
                return;
            if (_store.get_scrobble_count_for_service (StatsStore.SERVICE_LISTENBRAINZ) == 0)
                return;
            if (_lb_flush_in_progress) {
                _lb_flush_again = true;
                return;
            }
            int64 now_ms = get_monotonic_time () / 1000;
            int64 due_ms = now_ms + (int64) delay_ms;
            if (_lb_flush_timer_id != 0) {
                if (due_ms >= _lb_flush_timer_due_mono_ms)
                    return;
                Source.remove (_lb_flush_timer_id);
                _lb_flush_timer_id = 0;
            }
            _lb_flush_timer_due_mono_ms = due_ms;
            _lb_flush_timer_id = Timeout.add (delay_ms, () => {
                _lb_flush_timer_id = 0;
                flush_listenbrainz_async.begin (false, null);
                return false;
            });
        }

        private void cancel_lb_flush_timer () {
            if (_lb_flush_timer_id != 0) {
                Source.remove (_lb_flush_timer_id);
                _lb_flush_timer_id = 0;
            }
        }

        private void schedule_lb_flush_at (int64 unix_sec) {
            int64 delay = unix_sec - now_unix ();
            if (delay < 0)
                delay = 0;
            if (delay > 7 * 24 * 3600)
                delay = 7 * 24 * 3600;
            uint ms = (uint) (delay * 1000);
            if (ms < 100)
                ms = 100;
            schedule_lb_flush (ms);
        }

        private void schedule_flush (uint delay_ms) {
            if (!_lastfm_enabled || !_lastfm_connected || _session_key.length == 0)
                return;
            if (_lastfm_needs_reauth || _lastfm_config_error)
                return;
            if (_flush_in_progress) {
                _lastfm_flush_again = true;
                return;
            }
            int64 now_ms = get_monotonic_time () / 1000;
            int64 due_ms = now_ms + (int64) delay_ms;
            if (_flush_timer_id != 0) {
                if (due_ms >= _flush_timer_due_mono_ms)
                    return;
                Source.remove (_flush_timer_id);
                _flush_timer_id = 0;
            }
            _flush_timer_due_mono_ms = due_ms;
            _flush_timer_id = Timeout.add (delay_ms, () => {
                _flush_timer_id = 0;
                flush_async.begin (false, null);
                return false;
            });
        }

        private void cancel_flush_timer () {
            if (_flush_timer_id != 0) {
                Source.remove (_flush_timer_id);
                _flush_timer_id = 0;
            }
        }

        private void schedule_flush_at (int64 unix_sec) {
            int64 delay = unix_sec - now_unix ();
            if (delay < 0)
                delay = 0;
            if (delay > 7 * 24 * 3600)
                delay = 7 * 24 * 3600;
            uint ms = (uint) (delay * 1000);
            if (ms < 100)
                ms = 100;
            schedule_flush (ms);
        }

        private async void flush_async (bool manual, Cancellable? caller_cancellable = null) {
            if (_flush_in_progress) {
                _lastfm_flush_again = true;
                return;
            }
            if (!_lastfm_enabled || !_lastfm_connected || _session_key.length == 0)
                return;
            if (_lastfm_needs_reauth || _lastfm_config_error)
                return;
            if (!_store.opened)
                return;
            cancel_flush_timer ();
            _flush_generation++;
            uint generation = _flush_generation;
            _flush_in_progress = true;
            _lastfm_flush_again = false;
            _lastfm_syncing = true;
            var cancel = caller_cancellable ?? new Cancellable ();
            _flush_cancellable = cancel;
            _update_status_texts ();
            lastfm_state_changed ();

            bool schedule_next = false;
            int64 next_at = 0;

            try {
                while (true) {
                    if (generation != _flush_generation)
                        break;
                    if (!_lastfm_enabled || !_lastfm_connected || _session_key.length == 0)
                        break;
                    if (_lastfm_needs_reauth || _lastfm_config_error)
                        break;
                    int64 now = now_unix ();
                    if (_rate_limit_until_unix > now) {
                        int64 remaining = _rate_limit_until_unix - now;
                        _lastfm_last_error = _("Rate limited by Last.fm. Try again in %lld seconds.").printf ((long) remaining);
                        schedule_next = true;
                        next_at = _rate_limit_until_unix;
                        break;
                    }
                    var entries = _store.get_due_scrobbles (now, 50);
                    if (entries.length == 0) {
                        int64 pending = _store.get_scrobble_count ();
                        if (pending > 0) {
                            int64 next_retry = _store.get_next_scrobble_retry_at ();
                            if (next_retry > now) {
                                schedule_next = true;
                                next_at = next_retry;
                            } else {
                                schedule_next = true;
                                next_at = now + 1;
                            }
                        }
                        break;
                    }

                    var items = new GenericArray<ScrobbleItem> ();
                    for (uint i = 0; i < entries.length; i++) {
                        var entry = entries[i];
                        var item = new ScrobbleItem ();
                        item.session_key = entry.session_key;
                        item.artist = entry.artist;
                        item.track = entry.track;
                        item.album = entry.album;
                        item.album_artist = entry.album_artist;
                        item.duration_s = entry.duration_s;
                        item.timestamp = entry.timestamp;
                        item.queue_id = entry.id;
                        items.add (item);
                    }

                    var result = yield _client.scrobble_async (_session_key, items, cancel);
                    if (generation != _flush_generation)
                        break;
                    if (result.cancelled)
                        break;

                    if (!result.success) {
                        string message = result.error_message.length > 0
                            ? result.error_message : _("Last.fm request failed");
                        int code = result.error_code;
                        var failure_kind = ScrobblePolicy.classify_failure (code,
                            result.network_error, result.http_status);
                        if (failure_kind == ScrobbleFailureKind.NEEDS_REAUTH) {
                            _lastfm_needs_reauth = true;
                            _lastfm_last_error = _("Last.fm login expired. Please reconnect.");
                            for (uint i = 0; i < entries.length; i++) {
                                var entry = entries[i];
                                _store.update_scrobble_retry (entry.id, entry.attempts + 1,
                                    entry.next_retry_at, _lastfm_last_error);
                            }
                            schedule_next = false;
                            break;
                        }
                        if (failure_kind == ScrobbleFailureKind.RATE_LIMIT) {
                            var policy = new ScrobblePolicy ();
                            int64 delay = policy.delay_for_error (code, false, result.http_status, 1);
                            if (delay < 60)
                                delay = 60;
                            _rate_limit_until_unix = now + delay;
                            _lastfm_last_error = _("Rate limited by Last.fm. Try again in %lld seconds.").printf ((long) delay);
                            for (uint i = 0; i < entries.length; i++) {
                                var entry = entries[i];
                                _store.update_scrobble_retry (entry.id, entry.attempts + 1,
                                    _rate_limit_until_unix, _lastfm_last_error);
                            }
                            schedule_next = true;
                            next_at = _rate_limit_until_unix;
                            break;
                        }
                        if (failure_kind == ScrobbleFailureKind.CONFIG_ERROR) {
                            _lastfm_config_error = true;
                            _lastfm_last_error = message;
                            for (uint i = 0; i < entries.length; i++) {
                                var entry = entries[i];
                                _store.update_scrobble_retry (entry.id, entry.attempts + 1,
                                    entry.next_retry_at, message);
                            }
                            schedule_next = false;
                            break;
                        }
                        //  Network / timeout / HTTP 5xx / HTTP 408,425 / API
                        //  8,11,16 and unknown 4xx use finite exponential backoff.
                        var policy = new ScrobblePolicy ();
                        int64 min_next = 0;
                        for (uint i = 0; i < entries.length; i++) {
                            var entry = entries[i];
                            int64 attempts = entry.attempts + 1;
                            int64 delay = policy.delay_for_error (code,
                                result.network_error, result.http_status, attempts);
                            if (delay <= 0) {
                                delay = policy.base_delay_for_attempt (attempts);
                                delay = policy.apply_jitter (delay);
                            }
                            int64 next_retry = now + delay;
                            _store.update_scrobble_retry (entry.id, attempts, next_retry, message);
                            if (min_next == 0 || next_retry < min_next)
                                min_next = next_retry;
                        }
                        _lastfm_last_error = message;
                        schedule_next = true;
                        next_at = min_next > 0 ? min_next : now + 15;
                        break;
                    }

                    //  Success: apply per-item accepted / ignored results.
                    bool saw_daily_limit = false;
                    int64 daily_next = 0;
                    bool saw_unknown_code = false;
                    int64 unknown_next = 0;
                    string unknown_error = "";
                    string ignored_note = "";
                    var handled = new GenericSet<string> (str_hash, str_equal);
                    for (uint i = 0; i < result.items.length; i++) {
                        var item_result = result.items[i];
                        int index = item_result.index;
                        int64 queue_id = item_result.queue_id;
                        if (queue_id <= 0 && index >= 0 && index < (int) entries.length)
                            queue_id = entries[index].id;
                        if (queue_id <= 0)
                            continue;
                        handled.add (queue_id.to_string ());
                        if (ScrobblePolicy.ignored_should_delete (item_result.ignored_code)) {
                            if (item_result.ignored_code >= 1 && item_result.ignored_code <= 4) {
                                string note = item_result.ignored_message.length > 0
                                    ? item_result.ignored_message : _("Last.fm ignored a scrobble.");
                                ignored_note = note;
                                _store.set_meta ("lastfm_last_ignored", note);
                            }
                            _store.delete_scrobble (queue_id);
                        } else if (ScrobblePolicy.ignored_should_defer_daily_limit (item_result.ignored_code)) {
                            saw_daily_limit = true;
                            var policy = new ScrobblePolicy ();
                            int64 delay = policy.daily_limit_delay_s;
                            if (delay < 6 * 3600)
                                delay = 6 * 3600;
                            int64 next_retry = now + delay;
                            if (daily_next == 0 || next_retry < daily_next)
                                daily_next = next_retry;
                            //  Find the entry to bump attempts/last_error.
                            for (uint j = 0; j < entries.length; j++) {
                                if (entries[j].id == queue_id) {
                                    _store.update_scrobble_retry (queue_id, entries[j].attempts + 1,
                                        next_retry, item_result.ignored_message.length > 0
                                            ? item_result.ignored_message : _("Daily scrobble limit reached"));
                                    break;
                                }
                            }
                        } else if (ScrobblePolicy.ignored_code_is_unknown (item_result.ignored_code)) {
                            //  Never leave an unknown ignored code at
                            //  next_retry_at=0 (immediate endless resend).
                            string err = item_result.ignored_message.length > 0
                                ? item_result.ignored_message
                                : _("Last.fm returned an unknown scrobble result (code %d).").printf (item_result.ignored_code);
                            var policy = new ScrobblePolicy ();
                            for (uint j = 0; j < entries.length; j++) {
                                if (entries[j].id == queue_id) {
                                    int64 attempts = entries[j].attempts + 1;
                                    int64 delay = policy.delay_for_unknown_ignored (attempts);
                                    if (delay < 1)
                                        delay = 1;
                                    int64 next_retry = now + delay;
                                    _store.update_scrobble_retry (queue_id, attempts, next_retry, err);
                                    if (unknown_next == 0 || next_retry < unknown_next)
                                        unknown_next = next_retry;
                                    saw_unknown_code = true;
                                    if (unknown_error.length == 0)
                                        unknown_error = err;
                                    break;
                                }
                            }
                        }
                    }
                    //  Any sent entry without an explicit result stays queued.
                    for (uint i = 0; i < entries.length; i++) {
                        var entry = entries[i];
                        string id_str = entry.id.to_string ();
                        if (!handled.contains (id_str)) {
                            string err = _("No scrobble result returned by Last.fm.");
                            int64 delay = 60;
                            int64 next_retry = now + delay;
                            _store.update_scrobble_retry (entry.id, entry.attempts + 1, next_retry, err);
                            if (!saw_daily_limit || next_retry < daily_next)
                                daily_next = next_retry;
                            saw_daily_limit = true; // reuse scheduling path
                        }
                    }
                    if (ignored_note.length > 0)
                        _store.set_meta ("lastfm_last_ignored", ignored_note);
                    _update_pending_count ();
                    if (saw_daily_limit || saw_unknown_code) {
                        if (saw_daily_limit) {
                            _lastfm_last_error = _("Daily scrobble limit reached. Will retry later.");
                            schedule_next = true;
                            next_at = daily_next > 0 ? daily_next : now + 6 * 3600;
                        }
                        if (saw_unknown_code) {
                            if (!saw_daily_limit || unknown_next < next_at) {
                                _lastfm_last_error = unknown_error;
                                schedule_next = true;
                                next_at = unknown_next;
                            }
                        }
                        _update_status_texts ();
                        lastfm_state_changed ();
                        break;
                    }
                    _lastfm_last_error = ignored_note;
                    _update_status_texts ();
                    lastfm_state_changed ();
                    //  Continue if more due entries remain; loop will check.
                }
            } finally {
                if (generation == _flush_generation) {
                    _flush_in_progress = false;
                    _lastfm_syncing = false;
                    _flush_cancellable = null;
                    _update_pending_count ();
                    _update_status_texts ();
                    lastfm_state_changed ();
                    bool can_schedule = _lastfm_enabled && _lastfm_connected
                        && _session_key.length > 0 && !_lastfm_needs_reauth
                        && !_lastfm_config_error && _store.opened;
                    if (can_schedule) {
                        int64 now = now_unix ();
                        bool flush_again = _lastfm_flush_again;
                        var action = ScrobblePolicy.decide_flush_reschedule (ref flush_again,
                            now, _rate_limit_until_unix > now, _rate_limit_until_unix,
                            schedule_next, next_at);
                        _lastfm_flush_again = flush_again;
                        if (action == FlushReschedule.AT_RATE_LIMIT) {
                            schedule_flush_at (_rate_limit_until_unix);
                        } else if (action == FlushReschedule.IMMEDIATE) {
                            if (_store.get_scrobble_count () > 0)
                                schedule_flush (0);
                        } else if (action == FlushReschedule.AT_NEXT) {
                            schedule_flush_at (next_at);
                        }
                    } else {
                        _lastfm_flush_again = false;
                    }
                }
            }
        }

        private async void flush_listenbrainz_async (bool manual, Cancellable? caller_cancellable = null) {
            if (!_listenbrainz_enabled || !_listenbrainz_connected || _lb_token.length == 0)
                return;
            if (_listenbrainz_needs_reauth || _lb_config_error)
                return;
            if (!_store.opened)
                return;
            if (_lb_flush_in_progress) {
                _lb_flush_again = true;
                return;
            }
            cancel_lb_flush_timer ();
            _lb_flush_in_progress = true;
            _lb_flush_again = false;
            _listenbrainz_syncing = true;
            var cancel = caller_cancellable ?? new Cancellable ();
            _lb_flush_cancellable = cancel;
            uint generation = _lb_flush_generation;
            _update_listenbrainz_pending_count ();
            _update_listenbrainz_status_texts ();
            listenbrainz_state_changed ();

            bool schedule_next = false;
            int64 next_at = 0;

            try {
                while (true) {
                    if (generation != _lb_flush_generation)
                        break;
                    if (!_listenbrainz_enabled || !_listenbrainz_connected || _lb_token.length == 0)
                        break;
                    if (_listenbrainz_needs_reauth || _lb_config_error)
                        break;
                    int64 now = now_unix ();
                    if (_lb_rate_limit_until_unix > now) {
                        int64 remaining = _lb_rate_limit_until_unix - now;
                        _listenbrainz_last_error = _("Rate limited by ListenBrainz. Try again in %lld seconds.").printf ((long) remaining);
                        schedule_next = true;
                        next_at = _lb_rate_limit_until_unix;
                        notify_listenbrainz_state ();
                        break;
                    }
                    var entries = _store.get_due_scrobbles_for_service (
                        StatsStore.SERVICE_LISTENBRAINZ, now, 50);
                    if (entries.length == 0) {
                        int64 pending = _store.get_scrobble_count_for_service (
                            StatsStore.SERVICE_LISTENBRAINZ);
                        if (pending > 0) {
                            int64 next_retry = _store.get_next_scrobble_retry_at_for_service (
                                StatsStore.SERVICE_LISTENBRAINZ);
                            schedule_next = true;
                            next_at = next_retry > now ? next_retry : now + 1;
                        }
                        break;
                    }
                    var entry = entries[0];
                    var result = yield _lb_client.submit_single_listen_async (
                        _lb_token, entry.artist, entry.track, entry.album,
                        entry.timestamp, cancel);
                    if (generation != _lb_flush_generation)
                        break;
                    if (result.cancelled)
                        break;
                    if (result.success) {
                        _store.delete_scrobble_for_service (
                            StatsStore.SERVICE_LISTENBRAINZ, entry.id);
                        _listenbrainz_last_error = "";
                        notify_listenbrainz_state ();
                        continue;
                    }
                    int status = result.status;
                    string message = result.error_message.length > 0
                        ? result.error_message : _("ListenBrainz request failed");
                    if (status == 400) {
                        //  Malformed / permanently rejected single listen: drop the
                        //  poison pill so it cannot block the whole queue.
                        _store.delete_scrobble_for_service (
                            StatsStore.SERVICE_LISTENBRAINZ, entry.id);
                        _store.set_meta ("listenbrainz_last_rejected", message);
                        _listenbrainz_last_error = _("ListenBrainz rejected a listen: %s").printf (message);
                        notify_listenbrainz_state ();
                        continue;
                    }
                    if (status == 401 || status == 403) {
                        if (status == 401) {
                            _listenbrainz_needs_reauth = true;
                            _listenbrainz_last_error = _("ListenBrainz login expired. Please reconnect.");
                        } else {
                            _lb_config_error = true;
                            _listenbrainz_last_error = message;
                        }
                        _store.update_scrobble_retry_for_service (
                            StatsStore.SERVICE_LISTENBRAINZ, entry.id, entry.attempts + 1,
                            entry.next_retry_at, _listenbrainz_last_error);
                        notify_listenbrainz_state ();
                        schedule_next = false;
                        break;
                    }
                    if (status == 429 || result.transient_error || status >= 500 || status == 0) {
                        int64 attempts = entry.attempts + 1;
                        int64 delay;
                        if (status == 429) {
                            int64 reset_in_s = result.reset_in_seconds;
                            if (reset_in_s <= 0 && result.rate_limit_reset_unix > now)
                                reset_in_s = result.rate_limit_reset_unix - now;
                            delay = _lb_client.compute_backoff_seconds (attempts, 429,
                                result.retry_after_seconds, reset_in_s);
                            if (delay < 1)
                                delay = 1;
                            _lb_rate_limit_until_unix = now + delay;
                            _listenbrainz_last_error = _("Rate limited by ListenBrainz. Try again in %lld seconds.").printf ((long) delay);
                        } else {
                            delay = _lb_client.compute_backoff_seconds (attempts, status, 0, 0);
                            if (delay < 1)
                                delay = 1;
                            _listenbrainz_last_error = result.error_message.length > 0
                                ? result.error_message : _("Network error while contacting ListenBrainz.");
                        }
                        int64 next_retry = now + delay;
                        _store.update_scrobble_retry_for_service (
                            StatsStore.SERVICE_LISTENBRAINZ, entry.id, attempts,
                            next_retry, _listenbrainz_last_error);
                        //  Stop this round and back off the other due entries
                        //  from this batch too, so a failed round does not
                        //  immediately hammer the service while a later newly
                        //  enqueued item can still take the immediate path.
                        for (uint i = 1; i < entries.length; i++) {
                            var other = entries[i];
                            if (other.next_retry_at <= now) {
                                _store.update_scrobble_retry_for_service (
                                    StatsStore.SERVICE_LISTENBRAINZ, other.id,
                                    other.attempts, next_retry, _listenbrainz_last_error);
                            }
                        }
                        schedule_next = true;
                        next_at = status == 429 ? _lb_rate_limit_until_unix : next_retry;
                        notify_listenbrainz_state ();
                        break;
                    }
                    //  Other permanent client errors: pause sending, keep queue.
                    _lb_config_error = true;
                    _listenbrainz_last_error = message;
                    _store.update_scrobble_retry_for_service (
                        StatsStore.SERVICE_LISTENBRAINZ, entry.id, entry.attempts + 1,
                        entry.next_retry_at, message);
                    notify_listenbrainz_state ();
                    schedule_next = false;
                    break;
                }
            } finally {
                if (generation == _lb_flush_generation) {
                    _lb_flush_in_progress = false;
                    _listenbrainz_syncing = false;
                    _lb_flush_cancellable = null;
                    _update_listenbrainz_pending_count ();
                    _update_listenbrainz_status_texts ();
                    listenbrainz_state_changed ();
                    bool can_schedule = _listenbrainz_enabled && _listenbrainz_connected
                        && _lb_token.length > 0 && !_listenbrainz_needs_reauth
                        && !_lb_config_error && _store.opened;
                    if (can_schedule) {
                        int64 now = now_unix ();
                        bool flush_again = _lb_flush_again;
                        var action = ScrobblePolicy.decide_flush_reschedule (ref flush_again,
                            now, _lb_rate_limit_until_unix > now, _lb_rate_limit_until_unix,
                            schedule_next, next_at);
                        _lb_flush_again = flush_again;
                        if (action == FlushReschedule.AT_RATE_LIMIT) {
                            schedule_lb_flush_at (_lb_rate_limit_until_unix);
                        } else if (action == FlushReschedule.IMMEDIATE) {
                            schedule_lb_flush (0);
                        } else if (action == FlushReschedule.AT_NEXT) {
                            schedule_lb_flush_at (next_at);
                        }
                    } else {
                        _lb_flush_again = false;
                    }
                }
            }
        }

        private static int64 now_unix () {
            return new DateTime.now_utc ().to_unix ();
        }

        private static async void timeout_async (uint ms) {
            Timeout.add (ms, timeout_async.callback);
            yield;
        }
    }
}
