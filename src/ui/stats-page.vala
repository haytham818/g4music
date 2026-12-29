namespace G4 {

    public class StatsPage : Adw.BreakpointBin {
        private const string RANGE_KEY = "stats-range";
        private const string TRACKING_KEY = "stats-tracking";
        private const string[] RANGE_VALUES = { "7d", "30d", "90d", "1y", "all" };
        private static bool _style_loaded = false;

        private const string STATS_CSS = """
.stats-card {
    padding: 14px 16px;
    border-radius: 12px;
}
.stats-card-title {
    font-weight: 600;
    font-size: 106%;
}
.stats-metric-value {
    font-weight: 700;
    font-size: 160%;
}
.stats-subtitle {
    font-size: 92%;
}
.stats-num {
    font-feature-settings: "tnum";
}
.stats-rank {
    min-width: 24px;
    font-weight: 600;
}
.stats-rank-top {
    color: @accent_color;
    font-weight: 700;
}
.stats-list,
.stats-list row {
    background: transparent;
}
.stats-list row:hover {
    background-color: alpha(@window_fg_color, 0.06);
}
.stats-row {
    border-radius: 8px;
}
.stats-chart {
    color: @accent_bg_color;
}
.stats-chip {
    border-radius: 999px;
    padding: 3px 10px;
}
.stats-cover-placeholder {
    border-radius: 6px;
    background-color: alpha(@window_fg_color, 0.06);
}
.stats-dot {
    min-width: 7px;
    min-height: 7px;
    border-radius: 4px;
    background-color: @accent_bg_color;
}
.stats-dot-off {
    background-color: alpha(@window_fg_color, 0.35);
}
.stats-dot-warn {
    background-color: @warning_color;
}
.stats-notice {
    padding: 8px 14px;
    border-radius: 10px;
}
.stats-range > button {
    padding: 4px 10px;
}
.stats-segments > button {
    padding: 3px 10px;
}
.stats-axis {
    min-height: 16px;
}
""";

        private Application _app;
        private ListeningManager _manager;
        private Settings _settings;
        private Thumbnailer _thumbnailer;

        private Gtk.Box _root_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
        private Gtk.Stack _stack;
        private Gtk.ScrolledWindow _scrolled;
        private Gtk.Box _data_box;
        private Gtk.Label _date_label;
        private Gtk.ToggleButton[] _range_btns = new Gtk.ToggleButton[0];
        private Gtk.MenuButton _info_btn;
        private Gtk.Label? _info_label = null;
        private string _info_text = "";
        private Gtk.Button _lastfm_chip;
        private Gtk.Box _chip_box;
        private Gtk.Box _chip_dot;
        private Gtk.Spinner _chip_spinner = new Gtk.Spinner ();
        private Gtk.Label _chip_label = new Gtk.Label ("");

        private Adw.StatusPage _empty_page;
        private Gtk.Button _empty_primary_btn;
        private Gtk.Button _empty_secondary_btn;
        private bool _empty_tracking_off = false;

        private Gtk.Grid _summary_grid;
        private StatCard _plays_card;
        private StatCard _time_card;
        private StatCard _days_card;
        private StatCard _avg_card;
        private Gtk.Widget[] _cards = new Gtk.Widget[0];
        private bool _cards_wide = false;
        private bool _cards_placed = false;

        private Gtk.Box _range_notice;
        private Gtk.Box _main_columns;
        private Gtk.Box _right_column;
        private bool _wide = false;

        private Gtk.Box _top_card;
        private Gtk.ListBox _top_list;
        private Gtk.Label _top_empty_label;
        private Gtk.ToggleButton _top_track_btn = new Gtk.ToggleButton ();
        private Gtk.ToggleButton _top_album_btn = new Gtk.ToggleButton ();
        private Gtk.ToggleButton _top_artist_btn = new Gtk.ToggleButton ();
        private GenericArray<RankItem> _top_items = new GenericArray<RankItem> ();
        private int _top_mode = 0;
        private bool _updating_top = false;

        private BarChart _trend_chart;
        private BarChart _clock_chart;
        private Gtk.Label _trend_empty_label;
        private Gtk.Label _clock_empty_label;
        private Gtk.Box _trend_labels_box;
        private Gtk.Box _clock_labels_box;
        private Gtk.Label _clock_summary;

        private Gtk.ListBox _recent_list;
        private Gtk.Label _recent_empty_label;
        private GenericArray<ListenRecord> _recent_items = new GenericArray<ListenRecord> ();

        private HistorySummary? _summary = null;
        private bool _updating_range = false;
        private uint _refresh_timeout = 0;
        private bool _destroyed = false;

        private ulong _history_handler = 0;
        private ulong _library_handler = 0;
        private ulong _state_handler = 0;
        private ulong _lb_state_handler = 0;
        private ulong _range_handler = 0;
        private ulong _tracking_handler = 0;
        private ulong _map_handler = 0;
        private ulong _unmap_handler = 0;
        private ulong _destroy_handler = 0;

        public StatsPage (Application app) {
            _app = app;
            _manager = app.listening;
            _settings = app.settings;
            _thumbnailer = app.thumbnailer;

            hexpand = true;
            vexpand = true;
            width_request = 200;
            height_request = 150;
            add_css_class ("stats-page");
            load_style ();

            if (_thumbnailer.pango_context == null)
                _thumbnailer.pango_context = get_pango_context ();
            if (_thumbnailer.scale_factor <= 0)
                _thumbnailer.scale_factor = 1;

            this.child = _root_box;
            build_ui ();
            setup_breakpoints ();
            connect_signals ();
            sync_range_buttons ();
            update_status_chip ();
            refresh ();
        }

        private static void load_style () {
            if (_style_loaded)
                return;
            var display = Gdk.Display.get_default ();
            if (display == null)
                return;
            _style_loaded = true;
            var provider = new Gtk.CssProvider ();
            provider.load_from_string (STATS_CSS);
            Gtk.StyleContext.add_provider_for_display ((!)display, provider,
                (uint) Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
        }

        private static GLib.Value bool_value (bool value) {
            var result = GLib.Value (typeof (bool));
            result.set_boolean (value);
            return result;
        }

        private void setup_breakpoints () {
#if ADW_1_4
            var full_bp = new Adw.Breakpoint (new Adw.BreakpointCondition.length (
                Adw.BreakpointConditionLengthType.MIN_WIDTH, 840, Adw.LengthUnit.PX));
            full_bp.add_setter (this, "wide", bool_value (true));
            full_bp.add_setter (this, "cards-wide", bool_value (true));
            add_breakpoint (full_bp);

            var mid_bp = new Adw.Breakpoint (new Adw.BreakpointCondition.and (
                new Adw.BreakpointCondition.length (
                    Adw.BreakpointConditionLengthType.MIN_WIDTH, 780, Adw.LengthUnit.PX),
                new Adw.BreakpointCondition.length (
                    Adw.BreakpointConditionLengthType.MAX_WIDTH, 839.99, Adw.LengthUnit.PX)));
            mid_bp.add_setter (this, "wide", bool_value (true));
            add_breakpoint (mid_bp);
#else
            wide = true;
            cards_wide = true;
#endif
        }

        public bool wide {
            get { return _wide; }
            set {
                if (_wide == value)
                    return;
                _wide = value;
                update_wide_layout ();
            }
        }

        public bool cards_wide {
            get { return _cards_wide; }
            set {
                if (_cards_wide == value)
                    return;
                _cards_wide = value;
                place_cards (!value);
                _cards_placed = true;
            }
        }

        private void update_wide_layout () {
            _main_columns.orientation = _wide
                ? Gtk.Orientation.HORIZONTAL : Gtk.Orientation.VERTICAL;
            _right_column.width_request = _wide ? 390 : -1;
            _right_column.hexpand = !_wide;
        }

        private void build_ui () {
            _root_box.append (build_toolbar ());

            _stack = new Gtk.Stack ();
            _stack.vexpand = true;
            _stack.hexpand = true;
            _stack.add_named (build_empty_page (), "empty");
            _stack.add_named (build_data_page (), "data");
            _root_box.append (_stack);
        }

        private Gtk.Box build_toolbar () {
            var toolbar = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            toolbar.add_css_class ("stats-toolbar");
            toolbar.margin_top = 10;
            toolbar.margin_bottom = 4;
            toolbar.margin_start = 12;
            toolbar.margin_end = 12;

            var range_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            range_row.hexpand = true;
            var range_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            range_box.add_css_class ("linked");
            range_box.add_css_class ("stats-range");
            string[] labels = {
                _("7 Days"),
                _("30 Days"),
                _("90 Days"),
                _("1 Year"),
                _("All Time"),
            };
            var buttons = new Gtk.ToggleButton[labels.length];
            var first = new Gtk.ToggleButton.with_label (labels[0]);
            buttons[0] = first;
            range_box.append (first);
            for (var i = 1; i < labels.length; i++) {
                var btn = new Gtk.ToggleButton.with_label (labels[i]);
                btn.set_group (first);
                buttons[i] = btn;
                range_box.append (btn);
            }
            for (var i = 0; i < buttons.length; i++) {
                var btn = buttons[i];
                var index = i;
                btn.toggled.connect (() => on_range_button_toggled (index, btn));
            }
            _range_btns = buttons;
            range_row.append (range_box);
            toolbar.append (range_row);

            var meta_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            _date_label = new Gtk.Label ("");
            _date_label.halign = Gtk.Align.START;
            _date_label.xalign = 0.0f;
            _date_label.hexpand = true;
            _date_label.ellipsize = Pango.EllipsizeMode.END;
            _date_label.add_css_class ("dim-label");
            _date_label.add_css_class ("stats-subtitle");
            _date_label.visible = false;
            meta_row.append (_date_label);
            var meta_spacer = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            meta_spacer.hexpand = true;
            meta_row.append (meta_spacer);

            _info_btn = new Gtk.MenuButton ();
            _info_btn.icon_name = "dialog-information-symbolic";
            _info_btn.tooltip_text = _("How plays are counted");
            _info_btn.add_css_class ("flat");
            _info_btn.valign = Gtk.Align.CENTER;
            _info_btn.set_create_popup_func (create_info_popup);
            meta_row.append (_info_btn);

            _lastfm_chip = new Gtk.Button ();
            _lastfm_chip.add_css_class ("flat");
            _lastfm_chip.add_css_class ("stats-chip");
            _lastfm_chip.valign = Gtk.Align.CENTER;
            _lastfm_chip.clicked.connect (on_lastfm_chip_clicked);
            _chip_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            _chip_box.valign = Gtk.Align.CENTER;
            _chip_dot = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            _chip_dot.add_css_class ("stats-dot");
            _chip_dot.valign = Gtk.Align.CENTER;
            _chip_box.append (_chip_dot);
            _chip_spinner.width_request = 14;
            _chip_spinner.height_request = 14;
            _chip_spinner.valign = Gtk.Align.CENTER;
            _chip_label.xalign = 0.0f;
            _chip_label.ellipsize = Pango.EllipsizeMode.END;
            _chip_box.append (_chip_label);
            _lastfm_chip.child = _chip_box;
            meta_row.append (_lastfm_chip);
            toolbar.append (meta_row);

            return toolbar;
        }

        private Gtk.Widget build_empty_page () {
            _empty_page = new Adw.StatusPage ();
            _empty_page.vexpand = true;
            _empty_page.hexpand = true;
            _empty_page.icon_name = "audio-x-generic-symbolic";
            _empty_page.title = _("No Listening History Yet");
            _empty_page.description = "";

            var buttons = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            buttons.halign = Gtk.Align.CENTER;
            _empty_primary_btn = new Gtk.Button.with_label (_("Browse Library"));
            _empty_primary_btn.add_css_class ("pill");
            _empty_primary_btn.add_css_class ("suggested-action");
            _empty_primary_btn.clicked.connect (on_empty_primary_clicked);
            buttons.append (_empty_primary_btn);

            _empty_secondary_btn = new Gtk.Button.with_label (_("Last.fm Settings"));
            _empty_secondary_btn.add_css_class ("pill");
            _empty_secondary_btn.clicked.connect (() => open_preferences ());
            buttons.append (_empty_secondary_btn);

            _empty_page.child = buttons;
            return _empty_page;
        }

        private Gtk.Widget build_data_page () {
            _scrolled = new Gtk.ScrolledWindow ();
            _scrolled.hscrollbar_policy = Gtk.PolicyType.NEVER;
            _scrolled.vscrollbar_policy = Gtk.PolicyType.AUTOMATIC;
            _scrolled.hexpand = true;
            _scrolled.vexpand = true;

            var clamp = new Adw.Clamp ();
            clamp.maximum_size = 1100;
            clamp.tightening_threshold = 780;
            _data_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 14);
            _data_box.margin_start = 12;
            _data_box.margin_end = 12;
            _data_box.margin_top = 10;
            _data_box.margin_bottom = 18;
            clamp.child = _data_box;

            var viewport = new Gtk.Viewport (null, _scrolled.vadjustment);
            viewport.child = clamp;
            _scrolled.child = viewport;

            _summary_grid = new Gtk.Grid ();
            _summary_grid.column_homogeneous = true;
            _summary_grid.row_homogeneous = false;
            _summary_grid.column_spacing = 12;
            _summary_grid.row_spacing = 12;
            _summary_grid.hexpand = true;
            _plays_card = new StatCard (_("Plays"), _("0 artists · 0 albums"));
            _time_card = new StatCard (_("Listening Time"), _("Actual time played"));
            _days_card = new StatCard (_("Active Days"), _("Days with plays"));
            _avg_card = new StatCard (_("Daily Average"), _("Plays per active day"));
            _cards = { _plays_card, _time_card, _days_card, _avg_card };
            place_cards (true);
            _cards_placed = true;
            _data_box.append (_summary_grid);

            _range_notice = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            _range_notice.add_css_class ("card");
            _range_notice.add_css_class ("stats-notice");
            var notice_label = new Gtk.Label (_("No plays in this time range"));
            notice_label.hexpand = true;
            notice_label.halign = Gtk.Align.START;
            notice_label.add_css_class ("dim-label");
            _range_notice.append (notice_label);
            var show_all_btn = new Gtk.Button.with_label (_("Show All Time"));
            show_all_btn.add_css_class ("flat");
            show_all_btn.clicked.connect (() => {
                _settings.set_string (RANGE_KEY, "all");
            });
            _range_notice.append (show_all_btn);
            _range_notice.visible = false;
            _data_box.append (_range_notice);

            _main_columns = new Gtk.Box (Gtk.Orientation.VERTICAL, 14);
            _main_columns.hexpand = true;
            _top_card = build_top_card ();
            _right_column = new Gtk.Box (Gtk.Orientation.VERTICAL, 14);
            _right_column.hexpand = true;
            _right_column.append (build_activity_card ());
            _right_column.append (build_clock_card ());
            _right_column.append (build_recent_card ());
            _main_columns.append (_top_card);
            _main_columns.append (_right_column);
            _data_box.append (_main_columns);

            return _scrolled;
        }

        private static Gtk.Box create_card () {
            var card = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            card.add_css_class ("card");
            card.add_css_class ("stats-card");
            card.hexpand = true;
            return card;
        }

        private Gtk.Box build_top_card () {
            _top_card = create_card ();
            var header = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            var title = new Gtk.Label (_("Top"));
            title.add_css_class ("stats-card-title");
            title.halign = Gtk.Align.START;
            title.xalign = 0.0f;
            header.append (title);
            var spacer = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            spacer.hexpand = true;
            header.append (spacer);

            var segments = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            segments.add_css_class ("linked");
            segments.add_css_class ("stats-segments");
            _top_track_btn.label = _("Tracks");
            _top_album_btn.label = _("Albums");
            _top_artist_btn.label = _("Artists");
            _top_album_btn.set_group (_top_track_btn);
            _top_artist_btn.set_group (_top_track_btn);
            _top_track_btn.active = true;
            segments.append (_top_track_btn);
            segments.append (_top_album_btn);
            segments.append (_top_artist_btn);
            _top_track_btn.toggled.connect (() => on_top_mode_toggled (0, _top_track_btn));
            _top_album_btn.toggled.connect (() => on_top_mode_toggled (1, _top_album_btn));
            _top_artist_btn.toggled.connect (() => on_top_mode_toggled (2, _top_artist_btn));
            header.append (segments);
            _top_card.append (header);

            _top_list = new Gtk.ListBox ();
            _top_list.selection_mode = Gtk.SelectionMode.NONE;
            _top_list.activate_on_single_click = true;
            _top_list.add_css_class ("stats-list");
            _top_list.row_activated.connect (on_top_row_activated);
            _top_card.append (_top_list);

            _top_empty_label = new Gtk.Label (_("No plays in this time range"));
            _top_empty_label.halign = Gtk.Align.START;
            _top_empty_label.xalign = 0.0f;
            _top_empty_label.margin_top = 8;
            _top_empty_label.margin_bottom = 8;
            _top_empty_label.margin_start = 4;
            _top_empty_label.add_css_class ("dim-label");
            _top_empty_label.visible = false;
            _top_card.append (_top_empty_label);
            return _top_card;
        }

        private Gtk.Box build_activity_card () {
            var card = create_card ();
            var header = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            var title = new Gtk.Label (_("Listening Activity"));
            title.add_css_class ("stats-card-title");
            header.append (title);
            card.append (header);

            var overlay = new Gtk.Overlay ();
            _trend_chart = new BarChart (130);
            overlay.child = _trend_chart;
            _trend_empty_label = new Gtk.Label (_("No plays in this time range"));
            _trend_empty_label.halign = Gtk.Align.CENTER;
            _trend_empty_label.valign = Gtk.Align.CENTER;
            _trend_empty_label.add_css_class ("dim-label");
            _trend_empty_label.visible = false;
            overlay.add_overlay (_trend_empty_label);
            card.append (overlay);

            _trend_labels_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            _trend_labels_box.homogeneous = true;
            _trend_labels_box.add_css_class ("stats-axis");
            card.append (_trend_labels_box);
            return card;
        }

        private Gtk.Box build_clock_card () {
            var card = create_card ();
            var header = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            var title = new Gtk.Label (_("Listening Clock"));
            title.add_css_class ("stats-card-title");
            title.xalign = 0.0f;
            header.append (title);
            var spacer = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            spacer.hexpand = true;
            header.append (spacer);
            _clock_summary = new Gtk.Label ("");
            _clock_summary.halign = Gtk.Align.END;
            _clock_summary.xalign = 1.0f;
            _clock_summary.valign = Gtk.Align.CENTER;
            _clock_summary.ellipsize = Pango.EllipsizeMode.END;
            _clock_summary.max_width_chars = 18;
            _clock_summary.add_css_class ("dim-label");
            _clock_summary.add_css_class ("stats-subtitle");
            _clock_summary.visible = false;
            header.append (_clock_summary);
            card.append (header);

            var overlay = new Gtk.Overlay ();
            _clock_chart = new BarChart (100);
            overlay.child = _clock_chart;
            _clock_empty_label = new Gtk.Label (_("No plays in this time range"));
            _clock_empty_label.halign = Gtk.Align.CENTER;
            _clock_empty_label.valign = Gtk.Align.CENTER;
            _clock_empty_label.add_css_class ("dim-label");
            _clock_empty_label.visible = false;
            overlay.add_overlay (_clock_empty_label);
            card.append (overlay);

            _clock_labels_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            _clock_labels_box.homogeneous = true;
            _clock_labels_box.add_css_class ("stats-axis");
            card.append (_clock_labels_box);
            return card;
        }

        private Gtk.Box build_recent_card () {
            var card = create_card ();
            var title = new Gtk.Label (_("Recently Played"));
            title.halign = Gtk.Align.START;
            title.xalign = 0.0f;
            title.add_css_class ("stats-card-title");
            card.append (title);
            var sub = new Gtk.Label (_("Latest plays (all time)"));
            sub.halign = Gtk.Align.START;
            sub.xalign = 0.0f;
            sub.add_css_class ("dim-label");
            sub.add_css_class ("stats-subtitle");
            card.append (sub);

            _recent_list = new Gtk.ListBox ();
            _recent_list.selection_mode = Gtk.SelectionMode.NONE;
            _recent_list.activate_on_single_click = true;
            _recent_list.add_css_class ("stats-list");
            _recent_list.row_activated.connect (on_recent_row_activated);
            card.append (_recent_list);

            _recent_empty_label = new Gtk.Label (_("No plays yet"));
            _recent_empty_label.halign = Gtk.Align.START;
            _recent_empty_label.xalign = 0.0f;
            _recent_empty_label.margin_top = 4;
            _recent_empty_label.margin_bottom = 4;
            _recent_empty_label.add_css_class ("dim-label");
            _recent_empty_label.visible = false;
            card.append (_recent_empty_label);
            return card;
        }

        private void connect_signals () {
            _history_handler = _manager.history_changed.connect (on_history_changed);
            _library_handler = _app.music_library_changed.connect (on_music_library_changed);
            _state_handler = _manager.lastfm_state_changed.connect (update_status_chip);
            _lb_state_handler = _manager.listenbrainz_state_changed.connect (update_status_chip);
            _range_handler = _settings.changed[RANGE_KEY].connect (on_range_setting_changed);
            _tracking_handler = _settings.changed[TRACKING_KEY].connect (on_tracking_setting_changed);
            _map_handler = map.connect (on_map);
            _unmap_handler = unmap.connect (on_unmap);
            _destroy_handler = destroy.connect (on_destroy);
        }

        private void on_map () {
            refresh ();
        }

        private void on_unmap () {
            cancel_refresh_timeout ();
        }

        private void on_destroy () {
            if (_destroyed)
                return;
            _destroyed = true;
            cancel_refresh_timeout ();
            if (_history_handler != 0) {
                ((GLib.Object)_manager).disconnect (_history_handler);
                _history_handler = 0;
            }
            if (_library_handler != 0) {
                ((GLib.Object)_app).disconnect (_library_handler);
                _library_handler = 0;
            }
            if (_state_handler != 0) {
                ((GLib.Object)_manager).disconnect (_state_handler);
                _state_handler = 0;
            }
            if (_lb_state_handler != 0) {
                ((GLib.Object)_manager).disconnect (_lb_state_handler);
                _lb_state_handler = 0;
            }
            if (_range_handler != 0) {
                ((GLib.Object)_settings).disconnect (_range_handler);
                _range_handler = 0;
            }
            if (_tracking_handler != 0) {
                ((GLib.Object)_settings).disconnect (_tracking_handler);
                _tracking_handler = 0;
            }
        }

        private void on_history_changed () {
            schedule_refresh ();
        }

        private void on_music_library_changed (bool external) {
            schedule_refresh ();
        }

        private void schedule_refresh () {
            if (_destroyed || !get_mapped ())
                return;
            cancel_refresh_timeout ();
            _refresh_timeout = Timeout.add (500, () => {
                _refresh_timeout = 0;
                if (!_destroyed && get_mapped ())
                    refresh ();
                return false;
            });
        }

        private void cancel_refresh_timeout () {
            if (_refresh_timeout != 0) {
                Source.remove (_refresh_timeout);
                _refresh_timeout = 0;
            }
        }

        private void on_range_setting_changed () {
            sync_range_buttons ();
            refresh ();
        }

        private void on_tracking_setting_changed () {
            refresh ();
        }

        private void sync_range_buttons () {
            var range = normalize_stat_text (_settings.get_string (RANGE_KEY));
            if (range.length == 0)
                range = "30d";
            var index = 1;
            for (var i = 0; i < RANGE_VALUES.length; i++) {
                if (RANGE_VALUES[i] == range) {
                    index = i;
                    break;
                }
            }
            if (_range_btns.length != RANGE_VALUES.length)
                return;
            _updating_range = true;
            _range_btns[index].active = true;
            _updating_range = false;
        }

        private void on_range_button_toggled (int index, Gtk.ToggleButton btn) {
            if (_updating_range || !btn.active)
                return;
            if (index < 0 || index >= RANGE_VALUES.length)
                return;
            var value = RANGE_VALUES[index];
            if (normalize_stat_text (_settings.get_string (RANGE_KEY)) != value)
                _settings.set_string (RANGE_KEY, value);
        }

        private static StatsPeriod period_for_range (string range) {
            switch (range) {
                case "7d":
                    return StatsPeriod.WEEK;
                case "90d":
                    return StatsPeriod.QUARTER;
                case "1y":
                    return StatsPeriod.YEAR;
                case "all":
                    return StatsPeriod.ALL;
                default:
                    return StatsPeriod.MONTH;
            }
        }

        private void create_info_popup (Gtk.MenuButton button) {
            var popover = new Gtk.Popover ();
            popover.has_arrow = true;
            var info_content = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            info_content.margin_top = 12;
            info_content.margin_bottom = 12;
            info_content.margin_start = 12;
            info_content.margin_end = 12;
            var label = new Gtk.Label (_info_text);
            label.wrap = true;
            label.max_width_chars = 52;
            label.xalign = 0.0f;
            label.halign = Gtk.Align.START;
            info_content.append (label);
            popover.set_child (info_content);
            _info_label = label;
            button.popover = popover;
        }

        private void update_info_popover (bool tracking) {
            var text = _("A play counts once a track is longer than 30 seconds and you have listened to half of it or 4 minutes, whichever comes first. Pausing and seeking do not add listening time.\n\nRepeat-one counts each loop as a new play. Times are shown in your local timezone.\n\nCollaborative tracks count toward each individual artist (matching the Artists page), so artist totals may add up to more than total plays.\n\nStored only on this device. Plays from before this feature was enabled are not imported, and local history is not uploaded retroactively to Last.fm.");
            if (!tracking)
                text += "\n\n" + _("Local listening history recording is currently turned off.");
            _info_text = text;
            var label = _info_label;
            if (label != null)
                ((!)label).label = text;
        }

        private static void append_tooltip_line (StringBuilder sb, string line) {
            if (line.length == 0)
                return;
            if (sb.len > 0)
                sb.append_c ('\n');
            sb.append (line);
        }

        private string build_status_chip_tooltip (bool lf, string lf_user,
                                                  bool lb, string lb_user, bool lf_reauth, bool lb_reauth) {
            var sb = new StringBuilder ();
            if (lf_reauth)
                append_tooltip_line (sb, _("Last.fm: Sign in again"));
            if (lb_reauth)
                append_tooltip_line (sb, _("ListenBrainz: Sign in again"));
            if (lf)
                append_tooltip_line (sb, _("Last.fm: %s").printf (
                    lf_user.length > 0 ? lf_user : _("Connected")));
            if (lb)
                append_tooltip_line (sb, _("ListenBrainz: %s").printf (
                    lb_user.length > 0 ? lb_user : _("Connected")));
            if (sb.len == 0) {
                var tip = normalize_stat_text (_manager.lastfm_status_text);
                if (tip.length == 0)
                    tip = normalize_stat_text (_manager.listenbrainz_status_text);
                if (tip.length == 0)
                    tip = _("Open scrobbling settings");
                append_tooltip_line (sb, tip);
            }
            return sb.str;
        }

        private void update_status_chip () {
            var lf_reauth = _manager.lastfm_needs_reauth;
            var lb_reauth = _manager.listenbrainz_needs_reauth;
            var lf = _manager.lastfm_connected && !lf_reauth;
            var lb = _manager.listenbrainz_connected && !lb_reauth;
            var lf_user = normalize_stat_text (_manager.lastfm_username);
            var lb_user = normalize_stat_text (_manager.listenbrainz_username);
            var syncing = _manager.lastfm_syncing || _manager.lastfm_authorizing
                || _manager.listenbrainz_syncing || _manager.listenbrainz_connecting;
            string text;
            if (lf_reauth || lb_reauth) {
                text = _("Scrobbling: Sign in again");
            } else if (lf && lb) {
                text = _("Last.fm + ListenBrainz");
            } else if (lb) {
                text = lb_user.length > 0
                    ? _("ListenBrainz · %s").printf (lb_user)
                    : _("ListenBrainz · Connected");
            } else if (lf) {
                text = lf_user.length > 0
                    ? _("Last.fm · %s").printf (lf_user)
                    : _("Last.fm · Connected");
            } else {
                text = _("Scrobbling: Not connected");
            }
            _chip_label.label = text;
            if (syncing) {
                if (_chip_spinner.get_parent () == null) {
                    _chip_spinner.width_request = 14;
                    _chip_spinner.height_request = 14;
                    _chip_spinner.valign = Gtk.Align.CENTER;
                    _chip_box.prepend (_chip_spinner);
                }
                _chip_spinner.start ();
            } else {
                _chip_spinner.stop ();
                if (_chip_spinner.get_parent () != null)
                    _chip_box.remove (_chip_spinner);
            }
            _chip_dot.visible = !syncing;
            _chip_dot.remove_css_class ("stats-dot-off");
            _chip_dot.remove_css_class ("stats-dot-warn");
            if (!lf && !lb) {
                if (_manager.lastfm_needs_reauth || _manager.listenbrainz_needs_reauth)
                    _chip_dot.add_css_class ("stats-dot-warn");
                else
                    _chip_dot.add_css_class ("stats-dot-off");
            }
            _lastfm_chip.tooltip_text = build_status_chip_tooltip (lf, lf_user, lb, lb_user,
                lf_reauth, lb_reauth);
        }

        private void on_lastfm_chip_clicked () {
            open_preferences ();
        }

        private void open_preferences () {
            if (_app.lookup_action (ACTION_PREFS) != null)
                _app.activate_action (ACTION_PREFS, null);
        }

        private void update_empty_state (bool tracking) {
            _empty_tracking_off = !tracking;
            if (!tracking) {
                _empty_page.title = _("Listening History Is Off");
                _empty_page.description = _("Listening history is recorded only on this device. Past plays are not imported. Turn it on to start keeping track of what you listen to.");
                _empty_primary_btn.label = _("Enable Local History");
                _empty_secondary_btn.visible = false;
            } else {
                _empty_page.title = _("No Listening History Yet");
                _empty_page.description = _("Plays count once a track is longer than 30 seconds and you have listened to half of it or 4 minutes, whichever comes first. Listening history is kept only on this device.");
                _empty_primary_btn.label = _("Browse Library");
                _empty_secondary_btn.visible = true;
            }
        }

        private void on_empty_primary_clicked () {
            if (_empty_tracking_off) {
                _settings.set_boolean (TRACKING_KEY, true);
                refresh ();
            } else {
                var win = Window.get_default ();
                if (win != null)
                    ((!)win).open_page (build_library_uri (null, null), false);
            }
        }

        private void on_top_mode_toggled (int mode, Gtk.ToggleButton btn) {
            if (_updating_top || !btn.active)
                return;
            if (_top_mode == mode)
                return;
            _top_mode = mode;
            var summary = _summary;
            if (summary != null)
                rebuild_top_list ((!)summary);
        }

        public void refresh () {
            if (_destroyed)
                return;
            var range = normalize_stat_text (_settings.get_string (RANGE_KEY));
            if (range.length == 0)
                range = "30d";
            var period = period_for_range (range);
            var tracking = _settings.get_boolean (TRACKING_KEY);
            var summary = _manager.query_summary (period);
            var all_summary = period == StatsPeriod.ALL ? summary : _manager.query_summary (StatsPeriod.ALL);
            update_info_popover (tracking);
            update_status_chip ();

            var date_text = normalize_stat_text (summary.date_range_label);
            _date_label.label = date_text;
            _date_label.visible = date_text.length > 0;

            if (all_summary.total_plays <= 0) {
                update_empty_state (tracking);
                _stack.set_visible_child_name ("empty");
                return;
            }
            _stack.set_visible_child_name ("data");

            _plays_card.value_label.label = format_stat_count (summary.total_plays);
            _plays_card.sub_label.label = _("%s artists · %s albums").printf (
                format_stat_count (summary.distinct_artists),
                format_stat_count (summary.distinct_albums));
            _time_card.value_label.label = format_stat_duration (summary.total_listened_ms);
            _time_card.sub_label.label = _("Actual time played");
            _days_card.value_label.label = format_stat_count (summary.active_days);
            _days_card.sub_label.label = _("Days with plays");
            _avg_card.value_label.label = "%.1f".printf (summary.avg_plays_per_active_day);
            _avg_card.sub_label.label = _("Plays per active day");

            var range_empty = summary.total_plays <= 0;
            _range_notice.visible = range_empty;
            _summary = summary;

            rebuild_top_list (summary);
            update_activity (summary, range_empty);
            update_clock (summary, range_empty);
            rebuild_recent_list (summary);
        }

        private void rebuild_top_list (HistorySummary summary) {
            while (true) {
                var child = _top_list.get_first_child ();
                if (child == null)
                    break;
                _top_list.remove ((!)child);
            }
            GenericArray<RankItem> items = summary.top_tracks;
            switch (_top_mode) {
                case 1:
                    items = summary.top_albums;
                    break;
                case 2:
                    items = summary.top_artists;
                    break;
            }
            _top_items = items;
            var limit = int.min (items.length, 10);
            for (var i = 0; i < limit; i++)
                _top_list.append (create_rank_row (i + 1, items[i], _top_mode));
            _top_list.visible = limit > 0;
            _top_empty_label.visible = limit == 0;
            _top_empty_label.label = summary.total_plays > 0
                ? _("Nothing to show here")
                : _("No plays in this time range");
        }

        private Gtk.ListBoxRow create_rank_row (int rank, RankItem item, int mode) {
            var row = new Gtk.ListBoxRow ();
            row.activatable = true;
            row.add_css_class ("stats-row");

            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            box.margin_top = 4;
            box.margin_bottom = 4;
            box.margin_start = 4;
            box.margin_end = 6;

            var rank_label = new Gtk.Label (rank.to_string ());
            rank_label.width_request = 26;
            rank_label.halign = Gtk.Align.CENTER;
            rank_label.xalign = 0.5f;
            rank_label.add_css_class ("stats-num");
            if (rank <= 3)
                rank_label.add_css_class ("stats-rank-top");
            else {
                rank_label.add_css_class ("stats-rank");
                rank_label.add_css_class ("dim-label");
            }
            box.append (rank_label);

            Music? music = null;
            if (mode == 1) {
                var album = resolve_rank_album (item);
                if (album != null)
                    music = album;
            } else if (mode == 2) {
                var artist = _app.loader.library.get_artist (item.key);
                if (artist == null)
                    artist = _app.loader.library.get_artist (item.title);
                if (artist != null)
                    music = artist;
            }
            if (music == null)
                music = _app.loader.find_cache (item.uri);
            box.append (create_cover_image (music, 40));

            var text_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 1);
            text_box.hexpand = true;
            text_box.valign = Gtk.Align.CENTER;
            var title_text = normalize_stat_text (item.title);
            if (title_text.length == 0)
                title_text = _("Unknown");
            var title_label = new Gtk.Label (title_text);
            title_label.halign = Gtk.Align.START;
            title_label.xalign = 0.0f;
            title_label.ellipsize = Pango.EllipsizeMode.END;
            title_label.add_css_class ("title-leading");
            text_box.append (title_label);
            var subtitle = normalize_stat_text (item.subtitle);
            if (subtitle.length > 0) {
                var subtitle_label = new Gtk.Label (subtitle);
                subtitle_label.halign = Gtk.Align.START;
                subtitle_label.xalign = 0.0f;
                subtitle_label.ellipsize = Pango.EllipsizeMode.END;
                subtitle_label.add_css_class ("dim-label");
                subtitle_label.add_css_class ("stats-subtitle");
                text_box.append (subtitle_label);
            }
            box.append (text_box);

            var right_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 1);
            right_box.valign = Gtk.Align.CENTER;
            var plays_label = new Gtk.Label (
                ngettext ("%s play", "%s plays", (ulong) item.plays)
                    .printf (format_stat_count (item.plays)));
            plays_label.halign = Gtk.Align.END;
            plays_label.xalign = 1.0f;
            plays_label.add_css_class ("stats-num");
            plays_label.add_css_class ("title-leading");
            right_box.append (plays_label);
            var duration_label = new Gtk.Label (format_stat_duration (item.listened_ms));
            duration_label.halign = Gtk.Align.END;
            duration_label.xalign = 1.0f;
            duration_label.add_css_class ("dim-label");
            duration_label.add_css_class ("stats-subtitle");
            duration_label.add_css_class ("stats-num");
            right_box.append (duration_label);
            box.append (right_box);

            row.child = box;
            return row;
        }

        private static Gtk.Image create_cover_placeholder (int size) {
            var placeholder = new Gtk.Image.from_icon_name ("audio-x-generic-symbolic");
            placeholder.pixel_size = size >= 40 ? 20 : 16;
            placeholder.width_request = size;
            placeholder.height_request = size;
            placeholder.halign = Gtk.Align.CENTER;
            placeholder.valign = Gtk.Align.CENTER;
            placeholder.add_css_class ("stats-cover-placeholder");
            placeholder.add_css_class ("dim-label");
            return placeholder;
        }

        private Gtk.Widget create_cover_image (Music? music, int size) {
            var image = new Gtk.Image ();
            image.pixel_size = size;
            image.halign = Gtk.Align.CENTER;
            image.valign = Gtk.Align.CENTER;
            var rp = new RoundPaintable (null, 6.0 / size);
            image.paintable = rp;
            rp.queue_draw.connect (image.queue_draw);
            image.visible = false;

            var placeholder = create_cover_placeholder (size);
            var holder = new Gtk.Overlay ();
            holder.width_request = size;
            holder.height_request = size;
            holder.halign = Gtk.Align.CENTER;
            holder.valign = Gtk.Align.CENTER;
            holder.child = placeholder;
            holder.add_overlay (image);

            if (music != null) {
                var m = (!)music;
                var paintable = _thumbnailer.find (m, Thumbnailer.ICON_SIZE);
                if (paintable != null) {
                    rp.paintable = paintable;
                    image.visible = true;
                    placeholder.visible = false;
                } else if (m.uri.has_prefix ("file://")) {
                    _thumbnailer.load_async.begin (m, Thumbnailer.ICON_SIZE, (obj, res) => {
                        if (_destroyed || holder.get_parent () == null)
                            return;
                        var loaded = _thumbnailer.load_async.end (res);
                        if (loaded == null)
                            loaded = _thumbnailer.find (m, Thumbnailer.ICON_SIZE);
                        if (loaded != null) {
                            rp.paintable = (!)loaded;
                            image.visible = true;
                            placeholder.visible = false;
                        }
                    });
                }
            }
            return holder;
        }

        private void update_activity (HistorySummary summary, bool range_empty) {
            var values = summary.trend_buckets;
            var count = values.length;
            var tooltips = new string[count];
            var any = false;
            for (var i = 0; i < count; i++) {
                var tip = i < summary.trend_tooltips.length
                    ? normalize_stat_text (summary.trend_tooltips[i])
                    : "";
                if (tip.length == 0)
                    tip = ngettext ("%s play", "%s plays", (ulong) values[i])
                        .printf (format_stat_count (values[i]));
                tooltips[i] = tip;
                if (values[i] > 0)
                    any = true;
            }
            _trend_chart.set_values (values, tooltips);
            _trend_empty_label.visible = range_empty || !any;
            populate_axis (_trend_labels_box, summary.trend_labels, count);
        }

        private static GenericArray<string> choose_axis_labels (string[] labels) {
            var chosen = new GenericArray<string> ();
            var non_empty = new GenericArray<string> ();
            for (var i = 0; i < labels.length; i++) {
                var s = normalize_stat_text (labels[i]);
                if (s.length > 0)
                    non_empty.add (s);
            }
            if (non_empty.length == 0)
                return chosen;
            if (non_empty.length <= 7) {
                for (var i = 0; i < non_empty.length; i++)
                    chosen.add (non_empty[i]);
                return chosen;
            }
            var n = non_empty.length;
            chosen.add (non_empty[0]);
            chosen.add (non_empty[n / 4]);
            chosen.add (non_empty[n / 2]);
            chosen.add (non_empty[n * 3 / 4]);
            chosen.add (non_empty[n - 1]);
            return chosen;
        }

        private static void populate_axis (Gtk.Box box, string[] labels, int count) {
            while (true) {
                var child = box.get_first_child ();
                if (child == null)
                    break;
                box.remove ((!)child);
            }
            var chosen = choose_axis_labels (labels);
            if (chosen.length == 0) {
                box.visible = false;
                return;
            }
            box.visible = true;
            for (var i = 0; i < chosen.length; i++) {
                var label = new Gtk.Label (chosen[i]);
                label.halign = Gtk.Align.CENTER;
                label.ellipsize = Pango.EllipsizeMode.END;
                label.hexpand = true;
                label.add_css_class ("dim-label");
                label.add_css_class ("stats-subtitle");
                box.append (label);
            }
        }

        private void update_clock (HistorySummary summary, bool range_empty) {
            var hourly = summary.hourly_plays;
            var count = hourly.length;
            var tooltips = new string[count];
            string[] labels = new string[count];
            var any = false;
            for (var i = 0; i < count; i++) {
                var hour_text = "%02d:00".printf (i);
                tooltips[i] = _("%s · %s").printf (hour_text,
                    ngettext ("%s play", "%s plays", (ulong) hourly[i])
                        .printf (format_stat_count (hourly[i])));
                if (i == 0 || i == 6 || i == 12 || i == 18 || i == count - 1)
                    labels[i] = hour_text;
                else
                    labels[i] = "";
                if (hourly[i] > 0)
                    any = true;
            }
            _clock_chart.set_values (hourly, tooltips);
            _clock_empty_label.visible = range_empty || !any;
            populate_axis (_clock_labels_box, labels, count);

            var peak = normalize_stat_text (summary.peak_hour_label);
            var text = "";
            if (peak.length > 0)
                text = _("Peak hour: %s").printf (peak);
            var weekdays = summary.weekday_plays;
            var best_day = -1;
            int64 best = 0;
            for (var i = 0; i < weekdays.length && i < 7; i++) {
                if (weekdays[i] > best) {
                    best = weekdays[i];
                    best_day = i;
                }
            }
            if (best > 0 && best_day >= 0) {
                var day_name = get_stat_weekday_name (best_day);
                if (text.length > 0)
                    text += " · " + day_name;
                else
                    text = _("Busiest day: %s").printf (day_name);
            }
            _clock_summary.label = text;
            _clock_summary.visible = text.length > 0;
        }

        private void rebuild_recent_list (HistorySummary summary) {
            while (true) {
                var child = _recent_list.get_first_child ();
                if (child == null)
                    break;
                _recent_list.remove ((!)child);
            }
            var records = summary.recent_plays;
            _recent_items = records;
            var limit = int.min (records.length, 8);
            for (var i = 0; i < limit; i++)
                _recent_list.append (create_recent_row (records[i]));
            _recent_list.visible = limit > 0;
            _recent_empty_label.visible = limit == 0;
        }

        private Gtk.ListBoxRow create_recent_row (ListenRecord record) {
            var row = new Gtk.ListBoxRow ();
            row.activatable = true;
            row.add_css_class ("stats-row");

            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            box.margin_top = 3;
            box.margin_bottom = 3;
            box.margin_start = 4;
            box.margin_end = 4;

            var music = _app.loader.find_cache (record.uri);
            box.append (create_cover_image (music, 32));

            var text_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 1);
            text_box.hexpand = true;
            text_box.valign = Gtk.Align.CENTER;
            var title_text = normalize_stat_text (record.title);
            if (title_text.length == 0)
                title_text = _("Unknown");
            var title_label = new Gtk.Label (title_text);
            title_label.halign = Gtk.Align.START;
            title_label.xalign = 0.0f;
            title_label.ellipsize = Pango.EllipsizeMode.END;
            title_label.max_width_chars = 22;
            title_label.add_css_class ("title-leading");
            text_box.append (title_label);
            var artist_text = normalize_stat_text (record.artist);
            if (artist_text.length > 0) {
                var artist_label = new Gtk.Label (artist_text);
                artist_label.halign = Gtk.Align.START;
                artist_label.xalign = 0.0f;
                artist_label.ellipsize = Pango.EllipsizeMode.END;
                artist_label.max_width_chars = 22;
                artist_label.add_css_class ("dim-label");
                artist_label.add_css_class ("stats-subtitle");
                text_box.append (artist_label);
            }
            box.append (text_box);

            var timestamp = record.started_at > 0 ? record.started_at : record.ended_at;
            var time_label = new Gtk.Label (format_stat_relative_time (timestamp));
            time_label.halign = Gtk.Align.END;
            time_label.xalign = 1.0f;
            time_label.valign = Gtk.Align.CENTER;
            time_label.add_css_class ("dim-label");
            time_label.add_css_class ("stats-subtitle");
            time_label.add_css_class ("stats-num");
            box.append (time_label);

            row.child = box;
            return row;
        }

        private void on_top_row_activated (Gtk.ListBoxRow row) {
            var index = row.get_index ();
            if (index < 0 || index >= _top_items.length)
                return;
            var item = _top_items[index];
            if (_top_mode == 0) {
                var uri = item.key.length > 0 ? item.key : item.uri;
                play_track_uri (uri);
            } else if (_top_mode == 1) {
                open_rank_album (item);
            } else {
                open_artist_key (item.key);
            }
        }

        private void on_recent_row_activated (Gtk.ListBoxRow row) {
            var index = row.get_index ();
            if (index < 0 || index >= _recent_items.length)
                return;
            play_track_uri (_recent_items[index].uri);
        }

        private void play_track_uri (string uri) {
            if (uri.length == 0) {
                show_toast (_("This track is no longer in your library"));
                return;
            }
            var music = _app.loader.find_cache (uri);
            if (music == null) {
                show_toast (_("This track is no longer in your library"));
                return;
            }
            var playlist = new Playlist ("");
            playlist.add_music ((!)music);
            _app.insert_to_queue (playlist, uint.MAX, true);
        }

        private Album? resolve_rank_album (RankItem item) {
            var library = _app.loader.library;
            var cached = _app.loader.find_cache (item.uri);
            if (cached != null) {
                var music = (!)cached;
                var key = music.album_key;
                if (key.length > 0) {
                    var album = library.get_album (key);
                    if (album != null)
                        return album;
                }
            }
            var want_album = normalize_stat_text (item.album);
            if (want_album.length == 0)
                want_album = normalize_stat_text (item.title);
            var want_artist = normalize_stat_text (item.album_artist);
            var albums = new ListStore (typeof (Album));
            library.overwrite_albums_to (albums);
            var count = albums.get_n_items ();
            Album? title_match = null;
            for (var i = 0; i < count; i++) {
                var obj = albums.get_item (i) as Album;
                if (obj == null)
                    continue;
                var album = (!)obj;
                var album_title = normalize_stat_text (album.album);
                if (album_title != want_album)
                    continue;
                var tracks = new GenericArray<Music> ();
                album.get_sorted_musics (tracks);
                var matched = want_artist.length == 0;
                if (!matched) {
                    var album_aa = normalize_stat_text (album.album_artist);
                    if (album_aa == want_artist) {
                        matched = true;
                    } else {
                        for (var j = 0; j < tracks.length; j++) {
                            var aa = normalize_stat_text (tracks[j].album_artist);
                            if (aa == want_artist) {
                                matched = true;
                                break;
                            }
                        }
                    }
                }
                if (matched)
                    return album;
                if (title_match == null)
                    title_match = album;
            }
            return title_match;
        }

        private void open_rank_album (RankItem item) {
            var album = resolve_rank_album (item);
            if (album == null) {
                show_toast (_("This album is no longer in your library"));
                return;
            }
            var win = Window.get_default ();
            if (win != null)
                ((!)win).open_page (build_library_uri (null, (!)album), false);
        }

        private void open_artist_key (string key) {
            var artist = _app.loader.library.get_artist (key);
            if (artist == null) {
                show_toast (_("This artist is no longer in your library"));
                return;
            }
            var win = Window.get_default ();
            if (win != null)
                ((!)win).open_page (build_library_uri ((!)artist, null), false);
        }

        private void show_toast (string message) {
            var win = Window.get_default ();
            if (win != null)
                ((!)win).show_toast (message);
        }

        private void place_cards (bool narrow) {
            if (_cards_placed) {
                for (var i = 0; i < _cards.length; i++)
                    _summary_grid.remove (_cards[i]);
            }
            for (var i = 0; i < _cards.length; i++) {
                if (narrow)
                    _summary_grid.attach (_cards[i], i % 2, i / 2, 1, 1);
                else
                    _summary_grid.attach (_cards[i], i, 0, 1, 1);
            }
        }


    }
}
