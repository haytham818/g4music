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

        public signal void seek_requested (int64 position_us);
        //  True when the view is tall enough for the full page layout.
        public bool page { get; private set; }

        //  A short view can give the current line the whole bar instead of
        //  showing its neighbours. The tall playing page always keeps its
        //  context, so this only takes effect on the strips.
        public bool single_line {
            get { return _single_line; }
            set {
                if (_single_line == value)
                    return;
                _single_line = value;
                update_single_line_class ();
                update_visibility ();
                if (_synced)
                    request_scroll (false);
            }
        }

        //  The user can swap the two voices: the translation then takes the
        //  primary styles and the original line becomes the quiet one beneath.
        public bool translation_primary {
            get { return _translation_primary; }
            set {
                if (_translation_primary == value)
                    return;
                _translation_primary = value;
                var manager = _manager;
                if (manager == null)
                    return;
                var lyric = ((!)manager).lyric;
                if (lyric == null)
                    return;
                //  The roles live in the labels themselves, so the rows are
                //  built again and the current line is brought back to the
                //  centre of the view.
                rebuild ((!)lyric);
                update_active (((!)manager).current_index, false);
                request_scroll (false);
            }
        }

        //  A short view (the strips under the list) shows the current line and
        //  its neighbours; a tall one (the playing page) shows a wider context.
        private const int PAGE_MIN_HEIGHT = 300;
        private const double BROWSE_OPACITY = 0.75;

        private LyricsManager? _manager = null;
        private GenericArray<Gtk.ListBoxRow> _rows = new GenericArray<Gtk.ListBoxRow> ();
        private bool _synced = false;
        private bool _single_line = false;
        private bool _translation_primary = false;
        private int _active_index = -1;
        private int _radius = 1;
        private bool _mode_ready = false;
        private bool _browsing = false;
        private Adw.TimedAnimation? _scroll_animation = null;
        private int64 _scroll_paused_until = 0;
        private int64 _scroll_locked_until = 0;
        private bool _applying_scroll = false;
        private bool _scroll_retry = false;
        private bool _scroll_pending = false;
        private bool _scroll_animate = false;
        private static bool _style_loaded = false;

        construct {
            load_style ();
            add_css_class ("lyrics-view");
            scrolled.vadjustment.value_changed.connect (on_scroll_changed);
            scrolled.vadjustment.notify["page-size"].connect (on_page_size_changed);
            list_box.notify["height"].connect (() => on_list_box_allocated ());
            list_box.row_activated.connect (on_row_activated);
        }

        //  The lyrics sit on the artwork, so they are themed separately from
        //  the rest of the window: the user's gtk.css is applied at USER
        //  priority and would paint a background under the lines.
        private static void load_style () {
            if (_style_loaded)
                return;
            var display = Gdk.Display.get_default ();
            if (display == null)
                return;
            _style_loaded = true;
            var provider = new Gtk.CssProvider ();
            provider.load_from_resource ("/com/github/neithern/g4music/lyrics.css");
            Gtk.StyleContext.add_provider_for_display ((!)display, provider,
                (uint) (Gtk.STYLE_PROVIDER_PRIORITY_USER + 1));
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
            //  The fade follows the view height so it never swallows a line.
            var fade = height * 0.08;
            fade = fade.clamp (10.0, 26.0);
            if (width > 0 && height > fade * 3) {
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
                set_spacers (28);
                if (_rows.length > 0) {
                    _applying_scroll = true;
                    scrolled.vadjustment.value = 0;
                    _applying_scroll = false;
                }
            }
            update_visibility ();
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
            _browsing = false;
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
            var text = line.text.strip ();
            var trans_text = line.trans?.strip () ?? "";
            //  The two labels are chosen by role, not by content: one is the
            //  primary line and the other the quiet one beneath it. A line
            //  without a translation keeps its original text primary, and a
            //  translation without an original never leaves an empty primary.
            var primary_text = text;
            var secondary_text = trans_text;
            if (_translation_primary && trans_text.length > 0) {
                primary_text = trans_text;
                secondary_text = text;
            } else if (text.length == 0) {
                primary_text = trans_text;
                secondary_text = "";
            }

            var primary = create_line_label (primary_text, "lyrics-primary");

            //  The secondary label only exists on rows that have one, so the
            //  others keep exactly the height they had before.
            Gtk.Label? secondary = null;
            if (secondary_text.length > 0)
                secondary = create_line_label (secondary_text, "lyrics-secondary");

            //  The accent rule under the current line; it keeps its space in
            //  every row (transparent) so the rows never change height. It stays
            //  the last child, below the primary line and its secondary.
            var marker = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            marker.add_css_class ("lyrics-marker");
            marker.halign = Gtk.Align.CENTER;
            marker.opacity = 0;

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            box.halign = Gtk.Align.FILL;
            box.hexpand = true;
            box.append (primary);
            if (secondary != null)
                box.append ((!)secondary);
            box.append (marker);

            var row = new Gtk.ListBoxRow ();
            row.activatable = true;
            row.can_focus = false;
            row.child = box;
            row.add_css_class ("lyrics-line");
            row.set_cursor_from_name ("pointer");
            return row;
        }

        private static Gtk.Label create_line_label (string text, string css_class) {
            var label = new Gtk.Label (text);
            label.add_css_class (css_class);
            label.halign = Gtk.Align.FILL;
            label.xalign = 0.5f;
            label.justify = Gtk.Justification.CENTER;
            label.wrap = true;
            label.wrap_mode = Pango.WrapMode.WORD_CHAR;
            label.lines = 1;
            label.ellipsize = Pango.EllipsizeMode.END;
            return label;
        }

        private Gtk.ListBoxRow create_plain_row (string text) {
            var label = new Gtk.Label (text);
            label.add_css_class ("lyrics-primary");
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
            row.opacity = 0.88;
            return row;
        }

        private void update_mode (int height) {
            if (height <= 0)
                return;
            var is_page = height >= PAGE_MIN_HEIGHT;
            var radius = is_page ? (height >= 430 ? 4 : height >= 340 ? 3 : 2) : 1;
            if (_mode_ready && is_page == page && radius == _radius)
                return;
            _mode_ready = true;
            page = is_page;
            _radius = radius;
            if (is_page)
                add_css_class ("lyrics-view-page");
            else
                remove_css_class ("lyrics-view-page");
            update_single_line_class ();
            update_visibility ();
            if (_synced)
                request_scroll (false);
        }

        //  The strips take the class only; the playing page never does, even
        //  if the property is set on it.
        private void update_single_line_class () {
            if (_single_line && !page)
                add_css_class ("lyrics-view-single");
            else
                remove_css_class ("lyrics-view-single");
        }

        private void update_visibility () {
            if (!_synced)
                return;

            //  Rewrapping a line changes the content height, which can clamp
            //  the adjustment; that is not the reader scrolling.
            _scroll_locked_until = int64.max (_scroll_locked_until, get_monotonic_time () + 400000);

            //  In single-line mode only the current row shows; browsing (a
            //  manual scroll) still brings every line back so it can be read
            //  and seeked to.
            var single = _single_line && !page && !_browsing;

            //  Before the first timestamp the first line is the one being
            //  centred, but it is not highlighted as playing.
            var anchor = _rows.length > 0 ? int.max (_active_index, 0) : -1;
            for (var i = 0; i < _rows.length; i++) {
                var row = _rows[i];
                var distance = anchor >= 0 ? int.max (anchor - i, i - anchor) : 0;
                var opacity = 0.0;
                if (anchor >= 0) {
                    if (_browsing)
                        opacity = BROWSE_OPACITY;
                    else if (single)
                        opacity = distance == 0 ? 1.0 : 0.0;
                    else if (distance <= _radius)
                        opacity = opacity_for_distance (distance);
                }
                row.opacity = opacity;
                row.activatable = opacity > 0;

                var active = i == _active_index;
                if (active)
                    row.add_css_class ("lyrics-line-active");
                else
                    row.remove_css_class ("lyrics-line-active");
                shape_line (row, active);
                set_marker_visible (row, active);
            }
        }

        //  How much a line gives way to the current one, by distance from it;
        //  `_radius` limits how many steps a view uses.
        private static double opacity_for_distance (int distance) {
            switch (distance) {
            case 0:
                return 1.0;
            case 1:
                return 0.55;
            case 2:
                return 0.35;
            case 3:
                return 0.2;
            case 4:
                return 0.1;
            default:
                return 0.0;
            }
        }

        //  The active line wraps so a long line stays readable; every other
        //  line stays on one row and ellipsizes. The marker is the last child,
        //  so the primary label is the first child and the secondary its
        //  sibling.
        private void shape_line (Gtk.ListBoxRow row, bool active) {
            var box = row.child as Gtk.Box;
            if (box == null)
                return;
            var primary = ((!)(box)).get_first_child () as Gtk.Label;
            if (primary == null || !((!)primary).has_css_class ("lyrics-primary"))
                return;
            //  The single-line strip has the bar to itself, so the current
            //  line may use three rows; the normal strip keeps two.
            var single = _single_line && !page;
            ((!)primary).lines = active ? (page || single ? 3 : 2) : 1;

            var secondary = ((!)primary).get_next_sibling () as Gtk.Label;
            if (secondary == null || !((!)secondary).has_css_class ("lyrics-secondary"))
                return;
            //  The playing page gives the active secondary two lines; the
            //  strips only have room for one. Three translated lines ride the
            //  fade in a 168px strip, so there only the current line shows its
            //  secondary and the others keep the plain row height.
            ((!)secondary).lines = active && page ? 2 : 1;
            ((!)secondary).visible = page || active;
        }

        //  The accent rule is the last child by construction, below the
        //  primary line and its optional secondary.
        private void set_marker_visible (Gtk.ListBoxRow row, bool visible) {
            var box = row.child as Gtk.Box;
            if (box == null)
                return;
            var marker = ((!)(box)).get_last_child ();
            if (marker != null && ((!)marker).has_css_class ("lyrics-marker"))
                ((!)marker).opacity = visible ? 1.0 : 0.0;
        }

        private void update_active (int index, bool animate) {
            if (!_synced || _rows.length == 0) {
                _active_index = -1;
                update_visibility ();
                return;
            }
            if (index >= _rows.length)
                index = (int) _rows.length - 1;
            if (index < -1)
                index = -1;

            _active_index = index;
            update_visibility ();

            if (animate && index >= 0)
                request_scroll (true);
        }

        private void on_scroll_changed () {
            if (_applying_scroll || get_monotonic_time () < _scroll_locked_until)
                return;
            _scroll_paused_until = get_monotonic_time () + 3 * 1000000;
            //  While the reader browses, every line is legible again.
            if (!_browsing) {
                _browsing = true;
                update_visibility ();
            }
        }

        private void on_page_size_changed () {
            //  The view uses a layout manager, so GTK does not call
            //  size_allocate; the viewport height is the allocation we need.
            update_mode ((int) scrolled.vadjustment.page_size);
            if (_synced)
                request_scroll (false);
            else
                set_spacers (28);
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
            _scroll_locked_until = get_monotonic_time () + 500000;
            return true;
        }

        private void scroll_to_active (bool animate, bool retry = true) {
            if (!_synced || _rows.length == 0)
                return;
            var anchor = int.max (_active_index, 0);
            if (anchor >= _rows.length)
                return;
            if (animate && get_monotonic_time () < _scroll_paused_until)
                return;
            if (_browsing) {
                _browsing = false;
                update_visibility ();
            }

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

            //  Keep the current block in the middle; the spacers let the first
            //  and last lines reach the centre as well.
            if (set_spacers (page / 2)) {
                //  Wait for the new spacers to be allocated before measuring.
                if (retry)
                    run_timeout_once (30, () => scroll_to_active (false, false));
                return;
            }

            //  Centre the text block, not the row: the accent rule hangs
            //  below it and should not pull the line upwards. The single-line
            //  strip shows the secondary line and rule too, so there its whole
            //  block is centred and the rule cannot fall into the bottom fade.
            Gtk.Widget target_widget = _rows[anchor];
            var box = _rows[anchor].child as Gtk.Box;
            if (box != null) {
                if (_single_line && !this.page) {
                    target_widget = (!)box;
                } else {
                    var primary = ((!)(box)).get_first_child ();
                    if (primary != null && ((!)(primary)).has_css_class ("lyrics-primary"))
                        target_widget = (!)primary;
                }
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
                _scroll_locked_until = get_monotonic_time () + 500000;
                return;
            }

            _scroll_locked_until = get_monotonic_time () + 600000;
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
            seek_requested (((!)data).lines.nth_data ((uint) index).time_us);
        }
    }
}
