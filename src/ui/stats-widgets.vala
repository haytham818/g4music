namespace G4 {

    public string normalize_stat_text (string? text) {
        return text ?? "";
    }

    public string format_stat_count (int64 value) {
        var s = value.to_string ();
        var sb = new StringBuilder ();
        var len = s.length;
        for (var i = 0; i < len; i++) {
            if (i > 0 && (len - i) % 3 == 0)
                sb.append_c (',');
            sb.append (s.substring (i, 1));
        }
        return sb.str;
    }

    public string format_stat_duration (int64 ms) {
        if (ms <= 0)
            return _("0 min");
        var total_min = (ms + 30000) / 60000;
        if (total_min <= 0)
            return _("0 min");
        var days = total_min / 1440;
        var hours = (total_min % 1440) / 60;
        var mins = total_min % 60;
        if (days > 0)
            return _("%s d %s h").printf (days.to_string (), hours.to_string ());
        if (hours > 0)
            return _("%s h %s min").printf (hours.to_string (), mins.to_string ());
        return _("%s min").printf (mins.to_string ());
    }

    public string format_stat_relative_time (int64 timestamp) {
        var now = (int64) (get_real_time () / 1000000);
        var diff = now - timestamp;
        if (diff < 0)
            diff = 0;
        if (diff < 60)
            return _("Just now");
        if (diff < 3600) {
            var mins = (int) (diff / 60);
            return ngettext ("%d min ago", "%d min ago", (ulong) mins).printf (mins);
        }
        var dt = new DateTime.from_unix_local (timestamp);
        var now_dt = new DateTime.now_local ();
        var today = new DateTime.local (now_dt.get_year (), now_dt.get_month (),
            now_dt.get_day_of_month (), 0, 0, 0);
        var then_day = new DateTime.local (dt.get_year (), dt.get_month (),
            dt.get_day_of_month (), 0, 0, 0);
        var day_diff = today.difference (then_day) / TimeSpan.DAY;
        if (day_diff <= 0)
            return dt.format ("%H:%M");
        if (day_diff == 1)
            return _("Yesterday %s").printf (dt.format ("%H:%M"));
        return dt.format ("%x");
    }

    public string get_stat_weekday_name (int index) {
        //  2024-01-01 was a Monday.
        var monday = new DateTime.local (2024, 1, 1, 0, 0, 0);
        var day = (index % 7 + 7) % 7;
        return monday.add_days (day).format ("%a");
    }

    public void open_external_uri (string uri, Gtk.Window? parent = null) {
        if (uri.length == 0)
            return;
#if GTK_4_10
        var launcher = new Gtk.UriLauncher (uri);
        launcher.launch.begin (parent, null, (obj, res) => {
            try {
                launcher.launch.end (res);
            } catch (Error e) {
                Window.get_default ()?.show_toast (e.message);
            }
        });
#else
        try {
            AppInfo.launch_default_for_uri (uri, null);
        } catch (Error e) {
            Window.get_default ()?.show_toast (e.message);
        }
#endif
    }

    public class StatCard : Gtk.Box {
        public Gtk.Label value_label = new Gtk.Label ("0");
        public Gtk.Label sub_label = new Gtk.Label ("");

        public StatCard (string title, string subtitle) {
            orientation = Gtk.Orientation.VERTICAL;
            spacing = 2;
            hexpand = true;
            add_css_class ("card");
            add_css_class ("stats-card");

            var title_label = new Gtk.Label (title);
            title_label.halign = Gtk.Align.START;
            title_label.xalign = 0.0f;
            title_label.ellipsize = Pango.EllipsizeMode.END;
            title_label.add_css_class ("dim-label");
            title_label.add_css_class ("stats-subtitle");
            append (title_label);

            value_label.halign = Gtk.Align.START;
            value_label.xalign = 0.0f;
            value_label.ellipsize = Pango.EllipsizeMode.END;
            value_label.add_css_class ("stats-metric-value");
            value_label.add_css_class ("stats-num");
            append (value_label);

            sub_label.halign = Gtk.Align.START;
            sub_label.xalign = 0.0f;
            sub_label.ellipsize = Pango.EllipsizeMode.END;
            sub_label.add_css_class ("dim-label");
            sub_label.add_css_class ("stats-subtitle");
            sub_label.label = subtitle;
            append (sub_label);
        }
    }

    public class BarChart : Gtk.DrawingArea {
        private int64[] _values = new int64[0];
        private string[] _tooltips = new string[0];
        private int _hover = -1;

        public BarChart (int bar_height = 120) {
            height_request = bar_height;
            hexpand = true;
            add_css_class ("stats-chart");
            has_tooltip = true;
            set_draw_func (on_draw);
            var motion = new Gtk.EventControllerMotion ();
            motion.motion.connect (on_motion);
            motion.leave.connect (() => {
                if (_hover != -1) {
                    _hover = -1;
                    queue_draw ();
                }
            });
            add_controller (motion);
            query_tooltip.connect (on_query_tooltip);
        }

        public void set_values (int64[] values, string[] tooltips) {
            _values = values;
            _tooltips = tooltips;
            _hover = -1;
            queue_draw ();
        }

        private int bar_index_at (double x) {
            var count = _values.length;
            if (count <= 0)
                return -1;
            var width = get_width ();
            if (width <= 0)
                return -1;
            var index = (int) (x * count / width);
            if (index < 0)
                index = 0;
            if (index >= count)
                index = count - 1;
            return index;
        }

        private void on_motion (double x, double y) {
            var index = bar_index_at (x);
            if (index != _hover) {
                _hover = index;
                queue_draw ();
                trigger_tooltip_query ();
            }
        }

        private bool on_query_tooltip (int x, int y, bool keyboard_mode, Gtk.Tooltip tooltip) {
            var index = bar_index_at ((double) x);
            if (index < 0 || index >= _values.length)
                return false;
            var text = index < _tooltips.length ? _tooltips[index] : "";
            if (text.length == 0)
                text = ngettext ("%s play", "%s plays", (ulong) _values[index])
                    .printf (format_stat_count (_values[index]));
            tooltip.set_text (text);
            return true;
        }

        private static void rounded_rect (Cairo.Context cr, double x, double y,
                                          double width, double height, double radius) {
            radius = double.min (radius, double.min (width, height) * 0.5);
            cr.new_sub_path ();
            cr.arc (x + width - radius, y + radius, radius, -Math.PI * 0.5, 0);
            cr.arc (x + width - radius, y + height - radius, radius, 0, Math.PI * 0.5);
            cr.arc (x + radius, y + height - radius, radius, Math.PI * 0.5, Math.PI);
            cr.arc (x + radius, y + radius, radius, Math.PI, Math.PI * 1.5);
            cr.close_path ();
        }

        private void on_draw (Gtk.DrawingArea area, Cairo.Context cr, int width, int height) {
            if (width <= 0 || height <= 0)
                return;
#if GTK_4_10
            var color = get_color ();
#else
            var color = get_style_context ().get_color ();
#endif
            cr.set_source_rgba (color.red, color.green, color.blue, 0.18);
            cr.rectangle (0, height - 1, width, 1);
            cr.fill ();

            var count = _values.length;
            if (count <= 0)
                return;
            int64 max_value = 0;
            for (var i = 0; i < count; i++) {
                if (_values[i] > max_value)
                    max_value = _values[i];
            }
            if (max_value <= 0)
                return;

            var slot = (double) width / count;
            var bar_width = double.max (2.0, slot * 0.66);
            if (bar_width > slot - 1.0 && slot > 3.0)
                bar_width = slot - 1.0;
            var max_height = double.max (2.0, height - 4.0);
            for (var i = 0; i < count; i++) {
                var value = _values[i];
                if (value <= 0)
                    continue;
                var bar_height = double.max (2.0, (double) value / max_value * max_height);
                var x = i * slot + (slot - bar_width) * 0.5;
                var y = height - bar_height;
                var radius = double.min (3.0, bar_width * 0.5);
                cr.set_source_rgba (color.red, color.green, color.blue,
                    i == _hover ? 1.0 : 0.78);
                rounded_rect (cr, x, y, bar_width, bar_height, radius);
                cr.fill ();
            }
        }
    }
}
