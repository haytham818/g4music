namespace G4 {

    [GtkTemplate (ui = "/com/github/neithern/g4music/gtk/lyrics-view.ui")]
    public class LyricsView : Gtk.Widget {
        [GtkChild]
        private unowned Gtk.ScrolledWindow scrolled;
        [GtkChild]
        private unowned Gtk.Box top_spacer;
        [GtkChild]
        private unowned Gtk.ListBox list_box;
        [GtkChild]
        private unowned Gtk.Box bottom_spacer;
        [GtkChild]
        private unowned Gtk.Box status_box;
        [GtkChild]
        private unowned Gtk.Spinner spinner;
        [GtkChild]
        private unowned Gtk.Label status_label;

        public bool compact { get; construct; }
        public signal void seek_requested (int64 position_us);

        private LyricsManager? _manager = null;
        private GenericArray<Gtk.ListBoxRow> _rows = new GenericArray<Gtk.ListBoxRow> ();
        private bool _synced = false;
        private int _active_index = -1;
        private Adw.TimedAnimation? _scroll_animation = null;
        private int64 _scroll_paused_until = 0;
        private bool _applying_scroll = false;
        private bool _scroll_retry = false;
        private bool _scroll_pending = false;
        private bool _scroll_animate = false;

        public LyricsView (bool compact) {
            Object (compact: compact);
        }

        construct {
            add_css_class ("lyrics-view");
            if (compact)
                add_css_class ("lyrics-view-compact");
            scrolled.vadjustment.value_changed.connect (on_scroll_changed);
            scrolled.vadjustment.notify["page-size"].connect (on_page_size_changed);
            list_box.notify["height"].connect (() => on_list_box_allocated ());
            list_box.row_activated.connect (on_row_activated);
        }

        public void bind (LyricsManager manager) {
            var old = _manager;
            if (old != null) {
                ((!)old).lyrics_changed.disconnect (on_lyrics_changed);
                ((!)old).line_changed.disconnect (on_line_changed);
                ((!)old).notify["loading"].disconnect (on_loading_changed);
            }
            _manager = manager;
            manager.lyrics_changed.connect (on_lyrics_changed);
            manager.line_changed.connect (on_line_changed);
            manager.notify["loading"].connect (on_loading_changed);

            rebuild (manager.lyric);
            update_active (manager.current_index, false);
            request_scroll (false);
        }

        public override void snapshot (Gtk.Snapshot snapshot) {
#if GTK_4_10
            var width = get_width ();
            var height = get_height ();
            var fade = compact ? 14.0 : 22.0;
            if (width > 0 && height > 0 && height > fade * 2) {
                var rect = Graphene.Rect ();
                rect.init (0, 0, width, height);
                var start = Graphene.Point ();
                start.init (0, 0);
                var end = Graphene.Point ();
                end.init (0, height);
                Gsk.ColorStop[] stops = {
                    { 0.0f, mask_color (0) },
                    { (float) (fade / height), mask_color (1) },
                    { (float) (1 - fade / height), mask_color (1) },
                    { 1.0f, mask_color (0) }
                };
                snapshot.push_mask (Gsk.MaskMode.ALPHA);
                snapshot.append_linear_gradient (rect, start, end, stops);
                snapshot.pop ();
                base.snapshot (snapshot);
                snapshot.pop ();
                return;
            }
#endif
            base.snapshot (snapshot);
        }

        private static Gdk.RGBA mask_color (float alpha) {
            var color = Gdk.RGBA ();
            color.red = color.green = color.blue = 1;
            color.alpha = alpha;
            return color;
        }

        private void on_lyrics_changed (Music? music, Lyric? lyric) {
            rebuild (lyric);
            var manager = _manager;
            update_active (manager != null ? ((!)manager).current_index : -1, false);
            request_scroll (false);
        }

        private void on_line_changed (int index) {
            update_active (index, true);
        }

        private void on_loading_changed (Object obj, ParamSpec pspec) {
            update_status ();
        }

        private void rebuild (Lyric? lyric) {
            clear_rows ();
            _synced = false;

            if (lyric != null) {
                var data = (!)lyric;
                if (data.synced && data.lines.length () > 0) {
                    _synced = true;
                    foreach (var line in data.lines) {
                        var row = create_line_row (line);
                        list_box.append (row);
                        _rows.add (row);
                    }
                } else {
                    var text = data.plain?.strip () ?? "";
                    if (text.length > 0) {
                        var row = create_plain_row (text);
                        list_box.append (row);
                        _rows.add (row);
                    }
                }
            }

            scrolled.visible = _rows.length > 0;
            if (!_synced) {
                set_spacers (compact ? 16 : 32);
                if (_rows.length > 0) {
                    _applying_scroll = true;
                    scrolled.vadjustment.value = 0;
                    _applying_scroll = false;
                }
            }
            update_status ();
        }

        private void clear_rows () {
            if (_scroll_animation != null) {
                ((!)_scroll_animation).pause ();
                _scroll_animation = null;
            }
            while (true) {
                var child = list_box.get_first_child ();
                if (child == null)
                    break;
                list_box.remove ((!)child);
            }
            _rows = new GenericArray<Gtk.ListBoxRow> ();
            _active_index = -1;
        }

        private void update_status () {
            if (scrolled.visible) {
                status_box.visible = false;
                spinner.stop ();
                return;
            }

            status_box.visible = true;
            var loading = _manager != null && ((!)_manager).loading;
            spinner.visible = loading;
            if (loading) {
                spinner.start ();
                status_label.label = _("Searching lyrics…");
            } else {
                spinner.stop ();
                status_label.label = _("No lyrics");
            }
        }

        private Gtk.ListBoxRow create_line_row (LyricLine line) {
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 1);
            box.halign = Gtk.Align.FILL;
            box.hexpand = true;

            var main = new Gtk.Label (line.text);
            main.add_css_class ("lyrics-main");
            main.halign = Gtk.Align.FILL;
            main.xalign = 0.5f;
            main.justify = Gtk.Justification.CENTER;
            if (compact) {
                main.lines = 1;
                main.ellipsize = Pango.EllipsizeMode.END;
                main.tooltip_text = line.text;
            } else {
                main.wrap = true;
                main.wrap_mode = Pango.WrapMode.WORD_CHAR;
            }
            box.append (main);

            var trans = line.trans;
            if (!compact && trans != null && ((!)trans).strip ().length > 0) {
                var label = new Gtk.Label (((!)trans).strip ());
                label.add_css_class ("lyrics-trans");
                label.add_css_class ("dim-label");
                label.halign = Gtk.Align.FILL;
                label.xalign = 0.5f;
                label.justify = Gtk.Justification.CENTER;
                label.lines = 1;
                label.ellipsize = Pango.EllipsizeMode.END;
                label.tooltip_text = ((!)trans).strip ();
                label.visible = false;
                box.append (label);
            }

            var row = new Gtk.ListBoxRow ();
            row.activatable = true;
            row.child = box;
            row.add_css_class ("lyrics-line");
            return row;
        }

        private Gtk.ListBoxRow create_plain_row (string text) {
            var label = new Gtk.Label (text);
            label.add_css_class ("lyrics-main");
            label.halign = Gtk.Align.FILL;
            label.xalign = 0.5f;
            label.justify = Gtk.Justification.CENTER;
            label.wrap = true;
            label.wrap_mode = Pango.WrapMode.WORD_CHAR;

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            box.append (label);

            var row = new Gtk.ListBoxRow ();
            row.activatable = false;
            row.selectable = false;
            row.child = box;
            row.add_css_class ("lyrics-plain");
            return row;
        }

        private void set_translation_visible (Gtk.ListBoxRow row, bool visible) {
            if (compact)
                return;
            var box = row.child as Gtk.Box;
            if (box == null)
                return;
            var child = ((!)box).get_last_child ();
            if (child != null && ((!)child).has_css_class ("lyrics-trans"))
                ((!)child).visible = visible;
        }

        private void update_active (int index, bool animate) {
            if (!_synced || _rows.length == 0) {
                _active_index = -1;
                return;
            }
            if (index >= _rows.length)
                index = (int) _rows.length - 1;
            if (index < -1)
                index = -1;

            _active_index = index;
            for (var i = 0; i < _rows.length; i++) {
                var row = _rows[i];
                row.remove_css_class ("lyrics-line-active");
                row.remove_css_class ("lyrics-line-near");

                var readable = index >= 0 && i >= index - 1 && i <= index + 1;
                row.opacity = readable ? 1.0 : 0.0;
                row.activatable = readable;
                row.can_focus = readable;
                if (index >= 0) {
                    if (i == index)
                        row.add_css_class ("lyrics-line-active");
                    else if (i == index - 1 || i == index + 1)
                        row.add_css_class ("lyrics-line-near");
                }
                set_translation_visible (row, index >= 0 && i == index);
            }

            if (animate && index >= 0)
                request_scroll (true);
        }

        private void on_scroll_changed () {
            if (_applying_scroll)
                return;
            _scroll_paused_until = get_monotonic_time () + 3 * 1000000;
        }

        private void on_page_size_changed () {
            if (_synced)
                request_scroll (false);
            else
                set_spacers (compact ? 16 : 32);
        }

        private void request_scroll (bool animate) {
            _scroll_animate = animate;
            _scroll_pending = true;
            run_timeout_once (60, () => {
                if (_scroll_pending) {
                    _scroll_pending = false;
                    scroll_to_active (_scroll_animate);
                }
            });
        }

        private void on_list_box_allocated () {
            if (!_scroll_pending)
                return;
            _scroll_pending = false;
            run_idle_once (() => scroll_to_active (_scroll_animate));
        }

        private bool set_spacers (int padding) {
            if (top_spacer.height_request == padding && bottom_spacer.height_request == padding)
                return false;
            _applying_scroll = true;
            top_spacer.height_request = padding;
            bottom_spacer.height_request = padding;
            _applying_scroll = false;
            return true;
        }

        private void scroll_to_active (bool animate, bool retry = true) {
            if (!_synced || _active_index < 0 || _active_index >= _rows.length)
                return;
            if (animate && get_monotonic_time () < _scroll_paused_until)
                return;

            var adjustment = scrolled.vadjustment;
            var page = (int) adjustment.page_size;
            if (page <= 0)
                return;
            if (list_box.get_height () <= 0) {
                //  The rows have not been allocated yet; try once more next frame.
                if (retry && !_scroll_retry) {
                    _scroll_retry = true;
                    run_timeout_once (40, () => {
                        _scroll_retry = false;
                        scroll_to_active (false, false);
                    });
                }
                return;
            }

            if (_scroll_animation != null) {
                ((!)_scroll_animation).pause ();
                _scroll_animation = null;
            }

            //  Keep the current line in the middle; only its neighbours are visible.
            if (set_spacers (page / 2)) {
                //  Wait for the new spacers to be allocated before measuring.
                if (retry)
                    run_timeout_once (30, () => scroll_to_active (false, false));
                return;
            }

            var row = _rows[_active_index];
            Gtk.Widget target_widget = row;
            var box = row.child as Gtk.Box;
            if (box != null) {
                var main = ((!)box).get_first_child ();
                if (main != null && ((!)main).has_css_class ("lyrics-main"))
                    target_widget = (!)main;
            }

            Graphene.Rect bounds;
            if (!target_widget.compute_bounds (list_box, out bounds) || bounds.get_height () <= 0)
                return;

            var target = top_spacer.height_request + bounds.get_y () + bounds.get_height () / 2.0 - page / 2.0;
            target = target.clamp (adjustment.lower, double.max (adjustment.lower, adjustment.upper - adjustment.page_size));
            var current = adjustment.value;

            if (!animate || Math.fabs (target - current) < 0.5) {
                _applying_scroll = true;
                adjustment.value = target;
                _applying_scroll = false;
                return;
            }

            var animation = new Adw.TimedAnimation (scrolled, current, target, 300,
                new Adw.CallbackAnimationTarget ((value) => {
                    _applying_scroll = true;
                    adjustment.value = value;
                    _applying_scroll = false;
                }));
            animation.easing = Adw.Easing.EASE_OUT_CUBIC;
            animation.follow_enable_animations_setting = true;
            animation.done.connect (() => {
                if (_scroll_animation == animation)
                    _scroll_animation = null;
            });
            _scroll_animation = animation;
            animation.play ();
        }

        private void on_row_activated (Gtk.ListBoxRow row) {
            if (!_synced)
                return;
            var manager = _manager;
            if (manager == null)
                return;
            var data = ((!)manager).lyric;
            if (data == null || !((!)data).synced)
                return;
            var index = row.get_index ();
            if (index < 0 || index >= (int) ((!)data).lines.length ())
                return;
            var distance = index - _active_index;
            if (_active_index < 0 || distance < -1 || distance > 1)
                return;
            seek_requested (((!)data).lines.nth_data ((uint) index).time_us);
        }
    }
}
