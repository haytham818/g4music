namespace G4 {
    namespace BlurMode {
        public const uint NEVER = 0;
        public const uint ALWAYS = 1;
        public const uint ART_ONLY = 2;
    }

    [GtkTemplate (ui = "/io/github/haytham818/neiro/gtk/preferences.ui")]
    public class PreferencesWindow : Adw.PreferencesWindow {
        [GtkChild]
        unowned Adw.ComboRow blur_row;
        [GtkChild]
        unowned Gtk.Switch compact_btn;
        [GtkChild]
        unowned Gtk.Switch grid_btn;
        [GtkChild]
        unowned Gtk.Switch artist_songs_btn;
        [GtkChild]
        unowned Gtk.Switch single_btn;
        [GtkChild]
        unowned Gtk.Button music_dir_btn;
        [GtkChild]
        unowned Gtk.Switch monitor_btn;
        [GtkChild]
        unowned Gtk.Switch thumbnail_btn;
        [GtkChild]
        unowned Gtk.Switch playbkgnd_btn;
        [GtkChild]
        unowned Gtk.Switch rotate_btn;
        [GtkChild]
        unowned Gtk.Switch gapless_btn;
        [GtkChild]
        unowned Adw.ComboRow replaygain_row;
        [GtkChild]
        unowned Adw.ComboRow audiosink_row;
        [GtkChild]
        unowned Adw.ExpanderRow peak_row;
        [GtkChild]
        unowned Adw.ComboRow peak_style_row;
        [GtkChild]
        unowned Gtk.Switch lyrics_btn;
        [GtkChild]
        unowned Gtk.ListBox lyrics_sources_list;
        [GtkChild]
        unowned Gtk.Switch lyrics_synced_btn;
        [GtkChild]
        unowned Gtk.Switch lyrics_single_btn;
        [GtkChild]
        unowned Gtk.Switch lyrics_translation_btn;
        [GtkChild]
        unowned Adw.SpinRow lyrics_offset_row;
        [GtkChild]
        unowned Gtk.Switch stats_tracking_btn;
        [GtkChild]
        unowned Gtk.Button clear_history_btn;
        [GtkChild]
        unowned Adw.ActionRow lastfm_account_row;
        [GtkChild]
        unowned Adw.ActionRow lastfm_enable_row;
        [GtkChild]
        unowned Gtk.Switch lastfm_enabled_btn;
        [GtkChild]
        unowned Gtk.Switch lastfm_now_playing_btn;
        [GtkChild]
        unowned Adw.ActionRow lastfm_queue_row;
        [GtkChild]
        unowned Gtk.Button lastfm_retry_btn;
        [GtkChild]
        unowned Adw.ActionRow lastfm_clear_queue_row;
        [GtkChild]
        unowned Gtk.Button lastfm_clear_queue_btn;
        [GtkChild]
        unowned Adw.ActionRow lastfm_connection_row;
        [GtkChild]
        unowned Gtk.Button lastfm_connect_btn;
        [GtkChild]
        unowned Gtk.Button lastfm_revoke_btn;
        [GtkChild]
        unowned Adw.ExpanderRow lastfm_api_expander;
        [GtkChild]
        unowned Adw.EntryRow lastfm_api_key_row;
        [GtkChild]
        unowned Adw.PasswordEntryRow lastfm_api_secret_row;
        [GtkChild]
        unowned Adw.ActionRow lastfm_callback_row;
        [GtkChild]
        unowned Gtk.Button lastfm_copy_callback_btn;
        [GtkChild]
        unowned Gtk.Button lastfm_open_api_btn;
        [GtkChild]
        unowned Gtk.Button lastfm_save_btn;
        [GtkChild]
        unowned Adw.ActionRow lastfm_now_playing_row;
        [GtkChild]
        unowned Gtk.Button listenbrainz_open_settings_btn;
        [GtkChild]
        unowned Gtk.Button listenbrainz_create_account_btn;
        [GtkChild]
        unowned Adw.ActionRow listenbrainz_account_row;
        [GtkChild]
        unowned Adw.ExpanderRow listenbrainz_token_expander;
        [GtkChild]
        unowned Adw.PasswordEntryRow listenbrainz_token_row;
        [GtkChild]
        unowned Gtk.Spinner listenbrainz_spinner;
        [GtkChild]
        unowned Gtk.Button listenbrainz_connect_btn;
        [GtkChild]
        unowned Adw.ActionRow listenbrainz_feedback_row;
        [GtkChild]
        unowned Adw.ActionRow listenbrainz_enable_row;
        [GtkChild]
        unowned Gtk.Switch listenbrainz_enabled_btn;
        [GtkChild]
        unowned Adw.ActionRow listenbrainz_now_playing_row;
        [GtkChild]
        unowned Gtk.Switch listenbrainz_now_playing_btn;
        [GtkChild]
        unowned Adw.ActionRow listenbrainz_queue_row;
        [GtkChild]
        unowned Gtk.Button listenbrainz_retry_btn;
        [GtkChild]
        unowned Adw.ActionRow listenbrainz_clear_queue_row;
        [GtkChild]
        unowned Gtk.Button listenbrainz_clear_queue_btn;
        [GtkChild]
        unowned Adw.ActionRow listenbrainz_connection_row;
        [GtkChild]
        unowned Gtk.Button listenbrainz_revoke_btn;
        [GtkChild]
        unowned Gtk.Button listenbrainz_disconnect_btn;

        private const string LASTFM_API_URL = "https://www.last.fm/api/accounts";
        private const string LASTFM_APPS_URL = "https://www.last.fm/settings/applications";
        private const string LISTENBRAINZ_SETTINGS_URL = "https://listenbrainz.org/settings/";
        private const string LISTENBRAINZ_HOME_URL = "https://listenbrainz.org/";

        private GenericArray<Gst.ElementFactory> _audio_sinks = new GenericArray<Gst.ElementFactory> (8);
        private Settings _settings;
        private ListeningManager _manager;
        private LastfmConnectDialog? _connect_dialog = null;
        private ulong _lastfm_state_handler = 0;
        private ulong _lastfm_auth_handler = 0;
        private ulong _listenbrainz_state_handler = 0;
        private ulong _lyrics_sources_handler = 0;
        private bool _signals_cleaned = false;
        private bool _closed = false;
        private bool _lb_connecting_ui = false;
        private bool _lb_connected_seen = false;
        private bool _lb_reauth_seen = false;
        private GLib.WeakRef _confirm_ref = GLib.WeakRef (null);

        public PreferencesWindow (Application app) {
            var settings = app.settings;
            _settings = settings;
            _manager = app.listening;

            blur_row.model = new Gtk.StringList ({_("Never"), _("Always"), _("Art Only")});
            settings.bind ("blur-mode", blur_row, "selected", SettingsBindFlags.DEFAULT);

            settings.bind ("compact-playlist", compact_btn, "active", SettingsBindFlags.DEFAULT);
            settings.bind ("grid-mode", grid_btn, "active", SettingsBindFlags.DEFAULT);
            settings.bind ("artist-page-songs", artist_songs_btn, "active", SettingsBindFlags.DEFAULT);
            settings.bind ("single-click-activate", single_btn, "active", SettingsBindFlags.DEFAULT);

            music_dir_btn.label = get_display_name (app.music_folder);
            music_dir_btn.clicked.connect (() => {
                pick_music_folder (app, this, (dir) => {
                    if (_closed)
                        return;
                    music_dir_btn.label = get_display_name (app.music_folder);
                });
            });

            settings.bind ("monitor-changes", monitor_btn, "active", SettingsBindFlags.DEFAULT);

            settings.bind ("remote-thumbnail", thumbnail_btn, "active", SettingsBindFlags.DEFAULT);

            settings.bind ("play-background", playbkgnd_btn, "active", SettingsBindFlags.DEFAULT);

            settings.bind ("rotate-cover", rotate_btn, "active", SettingsBindFlags.DEFAULT);

            replaygain_row.model = new Gtk.StringList ({_("Never"), _("Track"), _("Album")});
            settings.bind ("replay-gain", replaygain_row, "selected", SettingsBindFlags.DEFAULT);

            settings.bind ("gapless-playback", gapless_btn, "active", SettingsBindFlags.DEFAULT);

            settings.bind ("show-peak", peak_row, "enable_expansion", SettingsBindFlags.DEFAULT);
            peak_style_row.model = new Gtk.StringList ({_("Spectrum bars"), _("Mirrored spectrum"), _("Spectrum curve")});
            settings.bind ("peak-style", peak_style_row, "selected", SettingsBindFlags.DEFAULT);

            GstPlayer.get_audio_sinks (_audio_sinks);
            var sink_names = new string[_audio_sinks.length];
            for (var i = 0; i < _audio_sinks.length; i++)
                sink_names[i] = get_audio_sink_name (_audio_sinks[i]);
            audiosink_row.model = new Gtk.StringList (sink_names);
            this.bind_property ("audio_sink", audiosink_row, "selected", BindingFlags.SYNC_CREATE | BindingFlags.BIDIRECTIONAL);

            settings.bind ("lyrics-enabled", lyrics_btn, "active", SettingsBindFlags.DEFAULT);
            settings.bind ("lyrics-prefer-synced", lyrics_synced_btn, "active", SettingsBindFlags.DEFAULT);
            settings.bind ("lyrics-single-line", lyrics_single_btn, "active", SettingsBindFlags.DEFAULT);
            settings.bind ("lyrics-translation-primary", lyrics_translation_btn, "active", SettingsBindFlags.DEFAULT);
            settings.bind ("lyrics-offset-ms", lyrics_offset_row, "value", SettingsBindFlags.DEFAULT);

            _lyrics_sources_handler = settings.changed["lyrics-sources"].connect (rebuild_lyrics_sources);
            rebuild_lyrics_sources ();

            settings.bind ("stats-tracking", stats_tracking_btn, "active", SettingsBindFlags.DEFAULT);
            settings.bind ("lastfm-enabled", lastfm_enabled_btn, "active", SettingsBindFlags.DEFAULT);
            settings.bind ("lastfm-now-playing", lastfm_now_playing_btn, "active", SettingsBindFlags.DEFAULT);

            clear_history_btn.clicked.connect (on_clear_history_clicked);
            lastfm_connect_btn.clicked.connect (on_lastfm_connect_clicked);
            lastfm_revoke_btn.clicked.connect (() => open_external_uri (LASTFM_APPS_URL, this));
            lastfm_open_api_btn.clicked.connect (() => open_external_uri (LASTFM_API_URL, this));
            lastfm_copy_callback_btn.clicked.connect (on_copy_callback_clicked);
            lastfm_retry_btn.clicked.connect (on_retry_clicked);
            lastfm_clear_queue_btn.clicked.connect (on_clear_queue_clicked);
            lastfm_save_btn.clicked.connect (() => save_credentials_async.begin ());

            Gtk.Editable key_entry = lastfm_api_key_row;
            key_entry.text = normalize_stat_text (_manager.lastfm_saved_api_key);

            settings.bind ("listenbrainz-enabled", listenbrainz_enabled_btn, "active", SettingsBindFlags.DEFAULT);
            settings.bind ("listenbrainz-now-playing", listenbrainz_now_playing_btn, "active", SettingsBindFlags.DEFAULT);
            listenbrainz_open_settings_btn.clicked.connect (() => open_external_uri (LISTENBRAINZ_SETTINGS_URL, this));
            listenbrainz_create_account_btn.clicked.connect (() => open_external_uri (LISTENBRAINZ_HOME_URL, this));
            listenbrainz_connect_btn.clicked.connect (() => connect_listenbrainz_ui_async.begin ());
            listenbrainz_token_row.entry_activated.connect (() => connect_listenbrainz_ui_async.begin ());
            listenbrainz_retry_btn.clicked.connect (on_lb_retry_clicked);
            listenbrainz_clear_queue_btn.clicked.connect (on_lb_clear_queue_clicked);
            listenbrainz_revoke_btn.clicked.connect (() => open_external_uri (LISTENBRAINZ_SETTINGS_URL, this));
            listenbrainz_disconnect_btn.clicked.connect (on_lb_disconnect_clicked);

            _lastfm_state_handler = _manager.lastfm_state_changed.connect (on_lastfm_state_changed);
            _lastfm_auth_handler = _manager.lastfm_auth_finished.connect (on_lastfm_auth_finished);
            _listenbrainz_state_handler = _manager.listenbrainz_state_changed.connect (on_listenbrainz_state_changed);
            this.close_request.connect (on_pref_close_request);
            Gtk.Widget self_widget = this;
            self_widget.destroy.connect (cleanup_signals);
            update_lastfm_ui ();
            update_listenbrainz_ui ();
        }

        private void rebuild_lyrics_sources () {
            while (true) {
                var child = lyrics_sources_list.get_first_child ();
                if (child == null)
                    break;
                lyrics_sources_list.remove ((!)child);
            }

            var order = _settings.get_strv ("lyrics-sources");
            for (var i = 0; i < order.length; i++)
                lyrics_sources_list.append (create_lyrics_source_row (order[i], i, order.length));
        }

        private Gtk.ListBoxRow create_lyrics_source_row (string source, int index, int count) {
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            box.margin_top = 4;
            box.margin_bottom = 4;

            var label = new Gtk.Label (get_lyrics_source_name (source));
            label.xalign = 0;
            label.hexpand = true;
            box.append (label);

            var up_btn = create_lyrics_source_button ("go-up-symbolic", _("Move up"));
            up_btn.sensitive = index > 0;
            up_btn.clicked.connect (() => swap_lyrics_sources (index, index - 1));
            box.append (up_btn);

            var down_btn = create_lyrics_source_button ("go-down-symbolic", _("Move down"));
            down_btn.sensitive = index < count - 1;
            down_btn.clicked.connect (() => swap_lyrics_sources (index, index + 1));
            box.append (down_btn);

            var row = new Gtk.ListBoxRow ();
            row.activatable = false;
            row.child = box;
            return row;
        }

        private static Gtk.Button create_lyrics_source_button (string icon_name, string tooltip) {
            var button = new Gtk.Button.from_icon_name (icon_name);
            button.add_css_class ("flat");
            button.tooltip_text = tooltip;
            button.valign = Gtk.Align.CENTER;
            return button;
        }

        private void swap_lyrics_sources (int from, int to) {
            var order = _settings.get_strv ("lyrics-sources");
            if (from < 0 || from >= order.length || to < 0 || to >= order.length)
                return;
            var source = order[from];
            order[from] = order[to];
            order[to] = source;
            _settings.set_strv ("lyrics-sources", order);
        }

        private static string get_lyrics_source_name (string source) {
            switch (source) {
                case "local":
                    return _("Local files and tags");
                case "lrclib":
                    return _("LRCLIB");
                case "netease":
                    return _("NetEase Cloud Music");
                case "qq":
                    return _("QQ Music");
                case "kugou":
                    return _("Kugou Music");
                default:
                    return source;
            }
        }

        private bool is_valid_api_key (string key) {
            if (key.length != 32)
                return false;
            string hex = "0123456789abcdefABCDEF";
            for (var i = 0; i < key.length; i++) {
                if (hex.index_of_char (key[i]) < 0)
                    return false;
            }
            return true;
        }

        private bool on_pref_close_request () {
            cleanup_signals ();
            return false;
        }

        private void cleanup_signals () {
            if (_signals_cleaned)
                return;
            _signals_cleaned = true;
            _closed = true;
            if (_lastfm_state_handler != 0) {
                ((GLib.Object)_manager).disconnect (_lastfm_state_handler);
                _lastfm_state_handler = 0;
            }
            if (_lastfm_auth_handler != 0) {
                ((GLib.Object)_manager).disconnect (_lastfm_auth_handler);
                _lastfm_auth_handler = 0;
            }
            if (_listenbrainz_state_handler != 0) {
                ((GLib.Object)_manager).disconnect (_listenbrainz_state_handler);
                _listenbrainz_state_handler = 0;
            }
            if (_lyrics_sources_handler != 0) {
                ((GLib.Object)_settings).disconnect (_lyrics_sources_handler);
                _lyrics_sources_handler = 0;
            }
            var confirm_obj = _confirm_ref.get ();
            _confirm_ref.set (null);
            var confirm = confirm_obj as ConfirmDialog;
            if (confirm != null)
                ((!)confirm).close ();
            var dialog = _connect_dialog;
            _connect_dialog = null;
            if (dialog != null)
                ((!)dialog).close ();
        }

        private void on_lastfm_state_changed () {
            if (!_closed)
                update_lastfm_ui ();
        }

        private void on_lastfm_auth_finished (bool success, string message) {
            if (_closed)
                return;
            if (success)
                add_toast (new Adw.Toast (_("Connected to Last.fm")));
            update_lastfm_ui ();
        }

        private void update_lastfm_ui () {
            if (_closed)
                return;
            var m = _manager;
            var needs_reauth = m.lastfm_needs_reauth;
            var connected = m.lastfm_connected && !needs_reauth;
            var user = normalize_stat_text (m.lastfm_username);
            var status = normalize_stat_text (m.lastfm_status_text);
            if (needs_reauth) {
                status = _("Session expired — sign in again");
            } else if (status.length == 0) {
                if (connected) {
                    status = user.length > 0
                        ? _("Connected as %s").printf (user)
                        : _("Connected");
                } else {
                    status = _("Not connected");
                }
            }
            if (!m.lastfm_credentials_persistent)
                status += "\n" + _("System keyring unavailable — sign-in lasts for this session only");
            lastfm_account_row.subtitle = status;
            lastfm_account_row.tooltip_text = status;

            lastfm_enabled_btn.sensitive = connected;
            lastfm_enable_row.subtitle = connected
                ? _("Send completed plays to your Last.fm profile.")
                : (needs_reauth ? _("Sign in again first.") : _("Connect Last.fm first."));
            lastfm_now_playing_btn.sensitive = connected;
            lastfm_now_playing_row.subtitle = connected
                ? _("Show the current track on your Last.fm profile while it plays.")
                : (needs_reauth ? _("Sign in again first.") : _("Connect Last.fm first."));

            var pending = m.lastfm_pending_count;
            var pending_text = ngettext ("Pending: %s track", "Pending: %s tracks", (ulong) pending)
                .printf (format_stat_count (pending));
            var err = normalize_stat_text (m.lastfm_last_error);
            var extra = err;
            if (extra.length == 0 && m.lastfm_syncing)
                extra = _("Syncing…");
            if (extra.length == 0)
                extra = needs_reauth ? _("Sign in again to continue")
                    : normalize_stat_text (m.lastfm_status_text);
            if (extra.length > 0)
                pending_text += " · " + extra;
            lastfm_queue_row.subtitle = pending_text;
            lastfm_queue_row.tooltip_text = pending_text;
            lastfm_retry_btn.sensitive = connected && !m.lastfm_syncing;
            lastfm_clear_queue_row.visible = pending > 0;
            lastfm_clear_queue_row.sensitive = pending > 0;
            lastfm_clear_queue_btn.sensitive = pending > 0;

            lastfm_connect_btn.label = needs_reauth ? _("Sign in Again")
                : (connected ? _("Disconnect…") : _("Connect Last.fm"));
            lastfm_revoke_btn.visible = m.lastfm_connected && !needs_reauth;
            lastfm_connection_row.subtitle = needs_reauth
                ? _("Your Last.fm session expired. Sign in again to reconnect.")
                : (connected
                    ? _("Your session is saved on this device.")
                    : _("Last.fm uses your own API key and a browser sign-in."));

            Gtk.Editable key_entry = lastfm_api_key_row;
            var saved_key = normalize_stat_text (m.lastfm_saved_api_key);
            if (saved_key.length > 0 && normalize_stat_text (key_entry.text).length == 0)
                key_entry.text = saved_key;

            var callback_url = normalize_stat_text (m.lastfm_callback_url);
            lastfm_callback_row.subtitle = callback_url;
            lastfm_callback_row.tooltip_text = callback_url;
            lastfm_copy_callback_btn.sensitive = callback_url.length > 0;
            lastfm_api_expander.subtitle = m.lastfm_has_api_credentials
                ? _("API key saved. The shared secret is stored in the system keyring.")
                : _("Use your own Last.fm API key and shared secret.");
        }

        private void on_clear_history_clicked () {
            var dialog = new ConfirmDialog (
                _("Clear Listening History"),
                _("Delete all local listening history? This cannot be undone. Scrobbles waiting to be sent to Last.fm are not affected."),
                _("Clear"), null, false, true);
            _confirm_ref.set (dialog);
            dialog.result.connect ((confirmed, checked) => {
                if (_closed || !confirmed)
                    return;
                _manager.clear_history ();
                add_toast (new Adw.Toast (_("Listening history cleared")));
            });
            dialog.present (this);
        }

        private void on_clear_queue_clicked () {
            var dialog = new ConfirmDialog (
                _("Clear Scrobble Queue"),
                _("Delete scrobbles waiting to be sent to Last.fm? This cannot be undone."),
                _("Clear"), null, false, true);
            _confirm_ref.set (dialog);
            dialog.result.connect ((confirmed, checked) => {
                if (_closed || !confirmed)
                    return;
                _manager.clear_scrobble_queue ();
                update_lastfm_ui ();
                add_toast (new Adw.Toast (_("Scrobble queue cleared")));
            });
            dialog.present (this);
        }

        private void on_retry_clicked () {
            lastfm_retry_btn.sensitive = false;
            _manager.retry_scrobbles_async.begin (null, (obj, res) => {
                _manager.retry_scrobbles_async.end (res);
                if (_closed)
                    return;
                update_lastfm_ui ();
            });
        }

        private void on_copy_callback_clicked () {
            var url = normalize_stat_text (_manager.lastfm_callback_url);
            if (url.length == 0)
                return;
            get_clipboard ().set_text (url);
            add_toast (new Adw.Toast (_("Copied")));
        }

        private async void save_credentials_async () {
            if (_closed)
                return;
            Gtk.Editable key_entry = lastfm_api_key_row;
            Gtk.Editable secret_entry = lastfm_api_secret_row;
            var key = normalize_stat_text (key_entry.text).strip ();
            var secret = normalize_stat_text (secret_entry.text).strip ();
            if (key.length == 0 || secret.length == 0) {
                add_toast (new Adw.Toast (_("Enter the API key and shared secret first")));
                return;
            }
            if (!is_valid_api_key (key)) {
                add_toast (new Adw.Toast (_("The API key must be 32 hexadecimal characters")));
                return;
            }
            var prev_error = normalize_stat_text (_manager.lastfm_last_error);
            lastfm_save_btn.sensitive = false;
            var ok = yield _manager.save_api_credentials_async (key, secret);
            if (_closed)
                return;
            lastfm_save_btn.sensitive = true;
            if (ok) {
                key_entry.text = key;
                secret_entry.text = "";
                add_toast (new Adw.Toast (_("API credentials saved")));
                update_lastfm_ui ();
            } else {
                var msg = _("Could not save API credentials");
                var err = normalize_stat_text (_manager.lastfm_last_error);
                if (err.length > 0 && err != prev_error)
                    msg = _("Could not save API credentials") + ": " + err;
                add_toast (new Adw.Toast (msg));
            }
        }

        private void on_lastfm_connect_clicked () {
            if (_closed)
                return;
            if (_manager.lastfm_connected && !_manager.lastfm_needs_reauth) {
                show_disconnect_dialog ();
                return;
            }
            if (!_manager.lastfm_has_api_credentials) {
                lastfm_api_expander.expanded = true;
                lastfm_api_key_row.grab_focus ();
                add_toast (new Adw.Toast (_("Enter your Last.fm API key and shared secret first")));
                update_lastfm_ui ();
                return;
            }
            var existing = _connect_dialog;
            if (existing != null) {
                ((!)existing).present (this);
                return;
            }
            var dialog = new LastfmConnectDialog (_manager, this);
            _connect_dialog = dialog;
            dialog.closed.connect (() => {
                _connect_dialog = null;
            });
            dialog.present (this);
            dialog.start ();
        }

        private void show_disconnect_dialog () {
            var pending = _manager.lastfm_pending_count;
            string? check_label = null;
            if (pending > 0) {
                check_label = ngettext ("Also clear %s pending scrobble",
                    "Also clear %s pending scrobbles", (ulong) pending)
                    .printf (format_stat_count (pending));
            }
            var dialog = new ConfirmDialog (
                _("Disconnect Last.fm"),
                _("Signing out removes the Last.fm session saved on this device. You can sign in again at any time."),
                _("Disconnect"), check_label, false, true);
            _confirm_ref.set (dialog);
            dialog.result.connect ((confirmed, checked) => {
                if (_closed || !confirmed)
                    return;
                _manager.sign_out_lastfm_async.begin (checked, null, (obj, res) => {
                    _manager.sign_out_lastfm_async.end (res);
                    if (_closed)
                        return;
                    update_lastfm_ui ();
                    add_toast (new Adw.Toast (_("Disconnected from Last.fm")));
                });
            });
            dialog.present (this);
        }

        private void on_listenbrainz_state_changed () {
            if (!_closed)
                update_listenbrainz_ui ();
        }

        private void show_lb_feedback (string message, bool error) {
            listenbrainz_feedback_row.title = error ? _("Connection Failed") : _("Connection Status");
            listenbrainz_feedback_row.subtitle = message;
            listenbrainz_feedback_row.tooltip_text = message;
            listenbrainz_feedback_row.visible = message.length > 0;
        }

        private void update_lb_busy () {
            var busy = _lb_connecting_ui || _manager.listenbrainz_connecting;
            listenbrainz_spinner.visible = busy;
            if (busy)
                listenbrainz_spinner.start ();
            else
                listenbrainz_spinner.stop ();
            listenbrainz_connect_btn.sensitive = !busy;
            listenbrainz_token_row.sensitive = !busy;
        }

        private void update_listenbrainz_ui () {
            if (_closed)
                return;
            var m = _manager;
            var needs_reauth = m.listenbrainz_needs_reauth;
            var connected = m.listenbrainz_connected && !needs_reauth;
            var user = normalize_stat_text (m.listenbrainz_username);
            var status = normalize_stat_text (m.listenbrainz_status_text);
            if (needs_reauth) {
                status = _("Token expired — paste a new User Token to reconnect");
            } else if (status.length == 0) {
                if (connected) {
                    status = user.length > 0
                        ? _("Connected as %s").printf (user)
                        : _("Connected");
                } else {
                    status = _("Not connected");
                }
            }
            listenbrainz_account_row.subtitle = status;
            listenbrainz_account_row.tooltip_text = status;

            if (connected != _lb_connected_seen || needs_reauth != _lb_reauth_seen) {
                _lb_connected_seen = connected;
                _lb_reauth_seen = needs_reauth;
                listenbrainz_token_expander.expanded = !connected || needs_reauth;
            }
            listenbrainz_token_expander.subtitle = connected
                ? _("Connected as %s").printf (user.length > 0 ? user : _("Connected"))
                : (needs_reauth
                    ? _("Token expired — paste a new User Token below.")
                    : _("Paste your personal ListenBrainz User Token below."));

            listenbrainz_enabled_btn.sensitive = connected;
            listenbrainz_enable_row.subtitle = connected
                ? _("Send completed plays to ListenBrainz.")
                : (needs_reauth ? _("Paste a new User Token to reconnect.") : _("Connect ListenBrainz first."));
            listenbrainz_now_playing_btn.sensitive = connected;
            listenbrainz_now_playing_row.subtitle = connected
                ? _("Show the current track on your ListenBrainz profile while it plays.")
                : (needs_reauth ? _("Paste a new User Token to reconnect.") : _("Connect ListenBrainz first."));

            var pending = m.listenbrainz_pending_count;
            var pending_text = ngettext ("Pending: %s listen", "Pending: %s listens", (ulong) pending)
                .printf (format_stat_count (pending));
            var err = normalize_stat_text (m.listenbrainz_last_error);
            var extra = err;
            if (extra.length == 0 && m.listenbrainz_syncing)
                extra = _("Syncing…");
            if (extra.length == 0)
                extra = needs_reauth ? _("Paste a new User Token to continue")
                    : normalize_stat_text (m.listenbrainz_status_text);
            if (extra.length > 0)
                pending_text += " · " + extra;
            listenbrainz_queue_row.subtitle = pending_text;
            listenbrainz_queue_row.tooltip_text = pending_text;
            listenbrainz_retry_btn.sensitive = connected && !m.listenbrainz_syncing;
            listenbrainz_clear_queue_row.visible = pending > 0;
            listenbrainz_clear_queue_row.sensitive = pending > 0;
            listenbrainz_clear_queue_btn.sensitive = pending > 0;

            listenbrainz_connection_row.visible = m.listenbrainz_connected || needs_reauth;
            listenbrainz_revoke_btn.visible = m.listenbrainz_connected && !needs_reauth;
            listenbrainz_disconnect_btn.visible = m.listenbrainz_connected || needs_reauth;
            listenbrainz_disconnect_btn.label = needs_reauth ? _("Reconnect…")
                : (connected ? _("Disconnect…") : _("Reconnect"));
            listenbrainz_connection_row.subtitle = needs_reauth
                ? _("Your ListenBrainz token expired. Paste a new token to reconnect.")
                : (connected
                    ? _("Your ListenBrainz token is saved on this device.")
                    : _("Paste a new User Token above to reconnect."));

            update_lb_busy ();
        }

        private async void connect_listenbrainz_ui_async () {
            if (_closed || _lb_connecting_ui || _manager.listenbrainz_connecting)
                return;
            Gtk.Editable token_entry = listenbrainz_token_row;
            var token = normalize_stat_text (token_entry.text).strip ();
            if (token.length == 0) {
                listenbrainz_token_expander.expanded = true;
                show_lb_feedback (_("Enter your ListenBrainz User Token first"), true);
                listenbrainz_token_row.grab_focus ();
                return;
            }
            _lb_connecting_ui = true;
            show_lb_feedback ("", false);
            update_lb_busy ();
            var ok = yield _manager.connect_listenbrainz_async (token);
            _lb_connecting_ui = false;
            if (_closed)
                return;
            if (ok) {
                token_entry.text = "";
                show_lb_feedback ("", false);
                var user = normalize_stat_text (_manager.listenbrainz_username);
                var msg = user.length > 0
                    ? _("Connected to ListenBrainz as %s").printf (user)
                    : _("Connected to ListenBrainz");
                add_toast (new Adw.Toast (msg));
            } else {
                var err = normalize_stat_text (_manager.listenbrainz_last_error);
                if (err.length == 0)
                    err = _("Could not connect to ListenBrainz");
                show_lb_feedback (err, true);
            }
            update_listenbrainz_ui ();
        }

        private void on_lb_retry_clicked () {
            listenbrainz_retry_btn.sensitive = false;
            _manager.retry_listenbrainz_async.begin (null, (obj, res) => {
                _manager.retry_listenbrainz_async.end (res);
                if (_closed)
                    return;
                update_listenbrainz_ui ();
            });
        }

        private void on_lb_clear_queue_clicked () {
            var dialog = new ConfirmDialog (
                _("Clear ListenBrainz Queue"),
                _("Delete listens waiting to be sent to ListenBrainz? This cannot be undone."),
                _("Clear"), null, false, true);
            _confirm_ref.set (dialog);
            dialog.result.connect ((confirmed, checked) => {
                if (_closed || !confirmed)
                    return;
                _manager.clear_listenbrainz_queue ();
                update_listenbrainz_ui ();
                add_toast (new Adw.Toast (_("ListenBrainz queue cleared")));
            });
            dialog.present (this);
        }

        private void on_lb_disconnect_clicked () {
            if (_closed)
                return;
            if (!_manager.listenbrainz_connected || _manager.listenbrainz_needs_reauth) {
                listenbrainz_token_expander.expanded = true;
                listenbrainz_token_row.grab_focus ();
                return;
            }
            var pending = _manager.listenbrainz_pending_count;
            string? check_label = null;
            if (pending > 0) {
                check_label = ngettext ("Also clear %s pending listen",
                    "Also clear %s pending listens", (ulong) pending)
                    .printf (format_stat_count (pending));
            }
            var dialog = new ConfirmDialog (
                _("Disconnect ListenBrainz"),
                _("Signing out removes the ListenBrainz token saved on this device. You can connect again by pasting a token."),
                _("Disconnect"), check_label, false, true);
            _confirm_ref.set (dialog);
            dialog.result.connect ((confirmed, checked) => {
                if (_closed || !confirmed)
                    return;
                _manager.disconnect_listenbrainz_async.begin (checked, null, (obj, res) => {
                    _manager.disconnect_listenbrainz_async.end (res);
                    if (_closed)
                        return;
                    update_listenbrainz_ui ();
                    add_toast (new Adw.Toast (_("Disconnected from ListenBrainz")));
                });
            });
            dialog.present (this);
        }

        public uint audio_sink {
            get {
                var app = (Application) GLib.Application.get_default ();
                var sink_name = app.player.audio_sink;
                for (int i = 0; i < _audio_sinks.length; i++) {
                    if (sink_name == _audio_sinks[i].name)
                        return i;
                }
                return _audio_sinks.length > 0 ? 0 : -1;
            }
            set {
                if (value < _audio_sinks.length) {
                    var app = (Application) GLib.Application.get_default ();
                    app.player.audio_sink = _audio_sinks[value].name;
                }
            }
        }
    }

    public class ConfirmDialog : Dialog {
        public signal void result (bool confirmed, bool checked);

        private Gtk.CheckButton? _check = null;
        private bool _confirmed = false;
        private bool _checked = false;
        private bool _done = false;

        public ConfirmDialog (string heading, string body, string confirm_label,
                              string? check_label, bool check_default, bool destructive) {
            var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            content.margin_top = 24;
            content.margin_bottom = 24;
            content.margin_start = 24;
            content.margin_end = 24;

            var title = new Gtk.Label (heading);
            title.halign = Gtk.Align.START;
            title.wrap = true;
            title.xalign = 0;
            title.max_width_chars = 44;
            title.add_css_class ("title-large");
            content.append (title);

            var body_label = new Gtk.Label (body);
            body_label.halign = Gtk.Align.START;
            body_label.wrap = true;
            body_label.xalign = 0;
            body_label.max_width_chars = 48;
            body_label.add_css_class ("dim-label");
            content.append (body_label);

            if (check_label != null && ((!)check_label).length > 0) {
                var check = new Gtk.CheckButton.with_label ((!)check_label);
                check.active = check_default;
                _checked = check_default;
                check.toggled.connect (() => _checked = check.active);
                _check = check;
                content.append (check);
            }

            var buttons = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            buttons.halign = Gtk.Align.END;
            buttons.margin_top = 4;
            var cancel_btn = new Gtk.Button.with_label (_("Cancel"));
            cancel_btn.add_css_class ("flat");
            cancel_btn.clicked.connect (() => close ());
            var confirm_btn = new Gtk.Button.with_label (confirm_label);
            confirm_btn.add_css_class (destructive ? "destructive-action" : "suggested-action");
            confirm_btn.clicked.connect (() => {
                _confirmed = true;
                close ();
            });
            buttons.append (cancel_btn);
            buttons.append (confirm_btn);
            content.append (buttons);

            this.child = content;
            this.closed.connect (on_closed);
        }

        private void on_closed () {
            if (_done)
                return;
            _done = true;
            result (_confirmed, _checked);
        }
    }

    public class LastfmConnectDialog : Dialog {
        private ListeningManager _manager;
        private weak Gtk.Window? _parent_window;
        private Gtk.Label _status_label = new Gtk.Label ("");
        private Gtk.Label _error_label = new Gtk.Label ("");
        private Gtk.Spinner _spinner = new Gtk.Spinner ();
        private Gtk.Button _reopen_btn = new Gtk.Button.with_label (_("Reopen Browser"));
        private Gtk.Button _authorize_btn = new Gtk.Button.with_label (_("I Have Authorized"));
        private Gtk.Button _cancel_btn = new Gtk.Button.with_label (_("Cancel"));
        private bool _completing = false;
        private bool _closed = false;
        private bool _closing = false;
        private bool _succeeded = false;
        private ulong _state_handler = 0;
        private ulong _auth_handler = 0;

        public LastfmConnectDialog (ListeningManager manager, Gtk.Window? parent) {
            _manager = manager;
            _parent_window = parent;
            this.title = _("Connect Last.fm");

            var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            content.margin_top = 20;
            content.margin_bottom = 20;
            content.margin_start = 20;
            content.margin_end = 20;

            var heading = new Gtk.Label (_("Connect Last.fm"));
            heading.halign = Gtk.Align.START;
            heading.add_css_class ("title-large");
            content.append (heading);

            var status_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            _spinner.width_request = 16;
            _spinner.height_request = 16;
            _spinner.valign = Gtk.Align.CENTER;
            _spinner.visible = false;
            status_box.append (_spinner);
            _status_label.wrap = true;
            _status_label.xalign = 0;
            _status_label.halign = Gtk.Align.START;
            _status_label.hexpand = true;
            _status_label.max_width_chars = 50;
            status_box.append (_status_label);
            content.append (status_box);

            _error_label.wrap = true;
            _error_label.xalign = 0;
            _error_label.halign = Gtk.Align.START;
            _error_label.max_width_chars = 50;
            _error_label.visible = false;
            _error_label.add_css_class ("error");
            content.append (_error_label);

            var buttons = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            buttons.halign = Gtk.Align.END;
            buttons.margin_top = 4;
            _reopen_btn.add_css_class ("flat");
            _reopen_btn.clicked.connect (on_reopen_clicked);
            _cancel_btn.add_css_class ("flat");
            _cancel_btn.clicked.connect (on_cancel_clicked);
            _authorize_btn.add_css_class ("suggested-action");
            _authorize_btn.clicked.connect (() => complete_auth_async.begin ());
            buttons.append (_reopen_btn);
            buttons.append (_cancel_btn);
            buttons.append (_authorize_btn);
            content.append (buttons);

            this.child = content;
            _state_handler = _manager.lastfm_state_changed.connect (on_state_changed);
            _auth_handler = _manager.lastfm_auth_finished.connect (on_auth_finished);
            this.closed.connect (on_closed);
        }

        public void start () {
            show_error ("");
            update_ui ();
            begin_auth_async.begin ();
        }

        private async void begin_auth_async () {
            _status_label.label = _("Starting sign-in…");
            var ok = yield _manager.begin_lastfm_auth_async ();
            if (_closed)
                return;
            if (ok) {
                var url = normalize_stat_text (_manager.lastfm_auth_url);
                if (url.length > 0)
                    open_external_uri (url, _parent_window);
                update_ui ();
            } else {
                var msg = normalize_stat_text (_manager.lastfm_auth_message);
                if (msg.length == 0)
                    msg = _("Could not start Last.fm sign-in");
                show_error (msg);
                update_ui ();
            }
        }

        private void on_reopen_clicked () {
            var url = normalize_stat_text (_manager.lastfm_auth_url);
            if (url.length > 0)
                open_external_uri (url, _parent_window);
        }

        private void close_dialog () {
            if (_closed || _closing)
                return;
            _closing = true;
            close ();
        }

        private void finish_success () {
            if (_closed)
                return;
            _succeeded = true;
            close_dialog ();
        }

        private void on_cancel_clicked () {
            _manager.cancel_lastfm_auth ();
            close_dialog ();
        }

        private async void complete_auth_async () {
            if (_completing || _closed)
                return;
            _completing = true;
            update_ui ();
            var ok = yield _manager.complete_lastfm_auth_async ();
            _completing = false;
            if (_closed)
                return;
            if (ok) {
                finish_success ();
            } else {
                var msg = normalize_stat_text (_manager.lastfm_auth_message);
                if (msg.length == 0)
                    msg = _("Authorization is not complete yet");
                show_error (msg);
                update_ui ();
            }
        }

        private void on_state_changed () {
            if (!_closed)
                update_ui ();
        }

        private void on_auth_finished (bool success, string message) {
            if (_closed)
                return;
            if (success) {
                finish_success ();
                return;
            }
            var msg = normalize_stat_text (message);
            if (msg.length == 0)
                msg = normalize_stat_text (_manager.lastfm_auth_message);
            if (msg.length == 0)
                msg = _("Last.fm authorization failed");
            show_error (msg);
            _completing = false;
            update_ui ();
        }

        private void show_error (string message) {
            _error_label.label = message;
            _error_label.visible = message.length > 0;
        }

        private void update_ui () {
            var status = normalize_stat_text (_manager.lastfm_auth_status_text);
            if (status.length == 0)
                status = normalize_stat_text (_manager.lastfm_status_text);
            if (status.length == 0)
                status = _("Waiting for authorization in your browser…");
            _status_label.label = status;
            var busy = _completing || _manager.lastfm_authorizing;
            _spinner.visible = busy;
            if (busy)
                _spinner.start ();
            else
                _spinner.stop ();
            var url = normalize_stat_text (_manager.lastfm_auth_url);
            _reopen_btn.sensitive = url.length > 0;
            _authorize_btn.sensitive = !_completing;
            _cancel_btn.sensitive = true;
            var msg = normalize_stat_text (_manager.lastfm_auth_message);
            if (msg.length > 0)
                show_error (msg);
        }

        private void on_closed () {
            if (_closed)
                return;
            _closed = true;
            _closing = true;
            if (_state_handler != 0) {
                ((GLib.Object)_manager).disconnect (_state_handler);
                _state_handler = 0;
            }
            if (_auth_handler != 0) {
                ((GLib.Object)_manager).disconnect (_auth_handler);
                _auth_handler = 0;
            }
            if (!_succeeded)
                _manager.cancel_lastfm_auth ();
        }
    }

    public string get_audio_sink_name (Gst.ElementFactory factory) {
        var name = factory.get_metadata ("long-name") ?? factory.name;
        name = name.replace ("Audio sink", "")
                    .replace ("Audio Sink", "")
                    .replace ("sink", "")
                    .replace ("(", "").replace (")", "");
        return name.strip ();
    }

    public delegate void FolderPicked (File dir);

    public void pick_music_folder (Application app, Gtk.Window? parent, FolderPicked picked) {
        var music_dir = File.new_for_uri (app.music_folder);
        show_select_folder_dialog.begin (parent, music_dir, (obj, res) => {
            var dir = show_select_folder_dialog.end (res);
            if (dir != null) {
                var uri = ((!)dir).get_uri ();
                if (app.music_folder != uri)
                    app.music_folder = uri;
                picked ((!)dir);
            }
        });
    }
}
