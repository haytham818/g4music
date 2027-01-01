namespace G4 {

    public class AudioVisualizer : Gtk.Widget {
        private const int BAND_COUNT = 32;
        private const int HEIGHT_PX = 20;
        private const float BAR_SPACING = 2.0f;

        private int _style = 0;
        private float[] _targets = new float[BAND_COUNT];
        private float[] _levels = new float[BAND_COUNT];
        private float[] _peaks = new float[BAND_COUNT];
        private float[] _peak_hold = new float[BAND_COUNT];
        private float[] _peak_vel = new float[BAND_COUNT];
        private bool _clearing = false;

        private uint _tick_id = 0;
        private int64 _last_tick = 0;
        private ulong _accent_handler = 0;

        public int style {
            get {
                return _style;
            }
            set {
                var next = value.clamp (0, 2);
                if (_style != next) {
                    _style = next;
                    queue_draw ();
                }
            }
        }

        construct {
            halign = Gtk.Align.CENTER;
            valign = Gtk.Align.CENTER;
            update_accent_handler ();
        }

        private void update_accent_handler () {
            if (_accent_handler == 0) {
                _accent_handler = Adw.StyleManager.get_default ().notify["accent-color"].connect (() => {
                    queue_draw ();
                });
            }
        }

        public override void realize () {
            base.realize ();
            update_accent_handler ();
        }

        public override void unrealize () {
            stop_tick ();
            if (_accent_handler != 0) {
                ((GLib.Object) Adw.StyleManager.get_default ()).disconnect (_accent_handler);
                _accent_handler = 0;
            }
            base.unrealize ();
        }

        public override void map () {
            base.map ();
            if (!_clearing || !is_settled ())
                ensure_tick ();
        }

        public override void unmap () {
            stop_tick ();
            base.unmap ();
        }

        public override void measure (Gtk.Orientation orientation, int for_size, out int minimum, out int natural, out int minimum_baseline, out int natural_baseline) {
            minimum_baseline = natural_baseline = -1;
            if (orientation == Gtk.Orientation.VERTICAL) {
                minimum = natural = HEIGHT_PX;
            } else {
                minimum = natural = for_size > 0 ? for_size : 160;
            }
        }

        public void update_spectrum (float[] bands) {
            var n = int.min (bands.length, BAND_COUNT);
            for (var i = 0; i < BAND_COUNT; i++) {
                var v = i < n ? bands[i] : 0f;
                _targets[i] = v.clamp (0f, 1f);
            }
            _clearing = false;
            ensure_tick ();
        }

        public void clear () {
            for (var i = 0; i < BAND_COUNT; i++)
                _targets[i] = 0;
            _clearing = true;
            if (!is_settled ())
                ensure_tick ();
        }

        private bool is_settled () {
            for (var i = 0; i < BAND_COUNT; i++) {
                if (_levels[i] > 0.0005f || _targets[i] > 0.0005f)
                    return false;
                if (_peaks[i] > 0.0005f)
                    return false;
            }
            return true;
        }

        private void ensure_tick () {
            if (_tick_id == 0 && get_mapped ()) {
                _last_tick = get_monotonic_time ();
                _tick_id = add_tick_callback (on_tick);
            }
        }

        private void stop_tick () {
            if (_tick_id != 0) {
                remove_tick_callback (_tick_id);
                _tick_id = 0;
            }
        }

        private bool on_tick (Gtk.Widget widget, Gdk.FrameClock clock) {
            var now = get_monotonic_time ();
            var dt = (now - _last_tick) / 1e6;
            _last_tick = now;
            dt = dt.clamp (0.0001, 0.05);

            var attack_alpha = (float) (1.0 - Math.exp (-dt / 0.012));
            var release_alpha = (float) (1.0 - Math.exp (-dt / (_clearing ? 0.08 : 0.12)));

            for (var i = 0; i < BAND_COUNT; i++) {
                var target = _targets[i];
                var level = _levels[i];
                if (target > level) {
                    level += (target - level) * attack_alpha;
                } else {
                    level += (target - level) * release_alpha;
                    if (_clearing)
                        level -= (float) (dt * 1.4);
                    if (level < 0.006f && (target < 0.006f || _clearing))
                        level = 0;
                }
                level = level.clamp (0f, 1f);
                _levels[i] = level;

                //  Peak caps: jump to new peaks immediately, hold, then fall with gravity
                if (level >= _peaks[i] - 0.002f) {
                    _peaks[i] = level;
                    _peak_hold[i] = 0.35f;
                    _peak_vel[i] = 0;
                } else {
                    _peak_hold[i] -= (float) dt;
                    if (_peak_hold[i] <= 0) {
                        _peak_vel[i] += (float) (4.2 * dt);
                        _peaks[i] -= _peak_vel[i] * (float) dt;
                        if (_peaks[i] <= level) {
                            _peaks[i] = level;
                            _peak_vel[i] = 0;
                        }
                    }
                    if (_peaks[i] < 0.005f) {
                        _peaks[i] = 0;
                        _peak_vel[i] = 0;
                    }
                }
            }

            if (is_settled ()) {
                for (var i = 0; i < BAND_COUNT; i++) {
                    _levels[i] = 0;
                    _peaks[i] = 0;
                    _peak_vel[i] = 0;
                }
                _tick_id = 0;
                queue_draw ();
                return false;
            }

            queue_draw ();
            return true;
        }

        private Gdk.RGBA accent_color () {
#if ADW_1_6
            return Adw.StyleManager.get_default ().accent_color.to_rgba ();
#else
#if GTK_4_10
            return get_color ();
#else
            return get_style_context ().get_color ();
#endif
#endif
        }

        public override void snapshot (Gtk.Snapshot snapshot) {
            base.snapshot (snapshot);
            var width = (float) get_width ();
            var height = (float) get_height ();
            if (width <= 2 || height <= 2)
                return;

            var accent = accent_color ();
            switch (_style) {
            case 0:
                draw_bars (snapshot, width, height, accent);
                break;
            case 1:
                draw_mirror (snapshot, width, height, accent);
                break;
            default:
                draw_curve (snapshot, width, height, accent);
                break;
            }
        }

        //  Perceptual display curve: 0 below quiet floor (1.5%), lifts low/moderate levels into view, 1.0 full height
        private static float display_level (float v) {
            var norm = ((v - 0.015f) / 0.985f).clamp (0f, 1f);
            return (float) Math.pow (norm, 0.48);
        }

        private static float sample_array (float[] values, float pos) {
            pos = pos.clamp (0f, BAND_COUNT - 1);
            var i0 = (int) Math.floor (pos);
            var i1 = int.min (i0 + 1, BAND_COUNT - 1);
            var frac = pos - i0;
            return values[i0] * (1f - frac) + values[i1] * frac;
        }

        private void draw_bars (Gtk.Snapshot snapshot, float width, float height, Gdk.RGBA accent) {
            var count = ((int) Math.round (width / 7.5)).clamp (20, 40);
            var bar_w = (width - (count - 1) * BAR_SPACING) / count;
            if (bar_w < 1)
                return;

            var body_color = accent;
            body_color.alpha = 0.64f;

            var cap_color = accent;
            cap_color.alpha = 1.0f;

            var max_bar_h = height - 3.0f; // 2px cap + 1px top margin
            for (var i = 0; i < count; i++) {
                var pos = count > 1 ? (float) i * (BAND_COUNT - 1) / (count - 1) : 0f;
                var level = display_level (sample_array (_levels, pos));
                var x = i * (bar_w + BAR_SPACING);

                var bh = level * max_bar_h;
                if (bh >= 0.75f) {
                    fill_rounded (snapshot, x, height - bh, bar_w, bh, bar_w * 0.5f, body_color);
                }

                var peak = display_level (sample_array (_peaks, pos));
                if (peak > 0.04f) {
                    //  Cap bottom sits right at peak height: flush on bar when in sync, floats above after decay
                    var cap_y = height - peak * max_bar_h - 2.0f;
                    fill_rounded (snapshot, x, cap_y, bar_w, 2.0f, 1.0f, cap_color);
                }
            }
        }

        private void draw_mirror (Gtk.Snapshot snapshot, float width, float height, Gdk.RGBA accent) {
            var count = ((int) Math.round (width / 7.5)).clamp (20, 40);
            var bar_w = (width - (count - 1) * BAR_SPACING) / count;
            if (bar_w < 1)
                return;

            var color = accent;
            color.alpha = 0.88f;

            var cy = height * 0.5f;
            var max_h = height - 2f;
            for (var i = 0; i < count; i++) {
                var pos = count > 1 ? (float) i * (BAND_COUNT - 1) / (count - 1) : 0f;
                var level = display_level (sample_array (_levels, pos));
                var bh = level * max_h;
                if (level > 0.025f)
                    bh = float.max (bh, 1.8f);
                if (bh < 1.2f)
                    continue;
                var x = i * (bar_w + BAR_SPACING);
                fill_rounded (snapshot, x, cy - bh * 0.5f, bar_w, bh, bar_w * 0.5f, color);
            }
        }

        private void draw_curve (Gtk.Snapshot snapshot, float width, float height, Gdk.RGBA accent) {
            float[] xs, ys;
            sample_smooth_curve (width, height, out xs, out ys);

#if GTK_4_14
            var line_builder = new Gsk.PathBuilder ();
            line_builder.move_to (xs[0], ys[0]);
            for (var j = 1; j < xs.length; j++)
                line_builder.line_to (xs[j], ys[j]);
            var line_path = line_builder.to_path ();

            var fill_builder = new Gsk.PathBuilder ();
            fill_builder.move_to (xs[0], ys[0]);
            for (var j = 1; j < xs.length; j++)
                fill_builder.line_to (xs[j], ys[j]);
            fill_builder.line_to (xs[xs.length - 1], height);
            fill_builder.line_to (xs[0], height);
            fill_builder.close ();
            var fill_path = fill_builder.to_path ();

            var top_color = accent;
            top_color.alpha = 0.50f;
            var bottom_color = accent;
            bottom_color.alpha = 0.12f;

            Gsk.ColorStop[] stops = { { 0f, top_color }, { 1f, bottom_color } };
            var bounds = Graphene.Rect ();
            bounds.init (0, 0, width, height);
            var start_pt = Graphene.Point ();
            start_pt.init (0, 0);
            var end_pt = Graphene.Point ();
            end_pt.init (0, height);

            var grad_node = new Gsk.LinearGradientNode (bounds, start_pt, end_pt, stops);
            snapshot.append_node (new Gsk.FillNode (grad_node, fill_path, Gsk.FillRule.WINDING));

            var stroke = new Gsk.Stroke (2.0f);
            stroke.set_line_cap (Gsk.LineCap.ROUND);
            stroke.set_line_join (Gsk.LineJoin.ROUND);
            snapshot.append_stroke (line_path, stroke, accent);
#else
            //  GTK < 4.14 fallback: tiled vertical columns with two-tone fill + opaque top line
            var n = xs.length;
            var step_w = width / (n - 1);
            var fill_hi = accent;
            fill_hi.alpha = 0.42f;
            var fill_lo = accent;
            fill_lo.alpha = 0.14f;
            for (var j = 0; j < n; j++) {
                var x = (float) j * step_w;
                var top = ys[j].clamp (0.0f, height - 2.0f);
                var mid = top + (height - top) * 0.45f;
                var r_hi = Graphene.Rect ();
                r_hi.init (x, top, step_w, mid - top);
                snapshot.append_color (fill_hi, r_hi);
                var r_lo = Graphene.Rect ();
                r_lo.init (x, mid, step_w, height - mid);
                snapshot.append_color (fill_lo, r_lo);
            }
            for (var j = 0; j < n; j++) {
                var x = (float) j * step_w - 0.35f;
                var w = j == n - 1 ? step_w + 0.35f : step_w + 0.7f;
                var top = ys[j].clamp (0.5f, height - 2.5f);
                fill_rounded (snapshot, x, top, w, 2.0f, 1.0f, accent);
            }
#endif
        }

        //  Interpolate 32 band levels into 80 smooth points along a Catmull-Rom spline
        private void sample_smooth_curve (float width, float height, out float[] xs, out float[] ys) {
            const int SAMPLE_COUNT = 80;
            xs = new float[SAMPLE_COUNT];
            ys = new float[SAMPLE_COUNT];

            float[] levels = new float[BAND_COUNT];
            for (var i = 0; i < BAND_COUNT; i++)
                levels[i] = display_level (_levels[i]);

            var bottom = height - 1.0f;
            var max_h = height - 2.5f;
            for (var j = 0; j < SAMPLE_COUNT; j++) {
                var pos = (float) j * (BAND_COUNT - 1) / (SAMPLE_COUNT - 1);
                var i = int.min ((int) Math.floor (pos), BAND_COUNT - 2);
                var t = pos - i;
                var p0 = levels[int.max (0, i - 1)];
                var p1 = levels[i];
                var p2 = levels[i + 1];
                var p3 = levels[int.min (BAND_COUNT - 1, i + 2)];
                var v = 0.5f * ((2f * p1) + (-p0 + p2) * t +
                    (2f * p0 - 5f * p1 + 4f * p2 - p3) * t * t +
                    (-p0 + 3f * p1 - 3f * p2 + p3) * t * t * t);
                v = v.clamp (0f, 1f);
                xs[j] = 1f + (width - 2f) * pos / (BAND_COUNT - 1);
                ys[j] = bottom - v * max_h;
            }
        }

        private static void fill_rounded (Gtk.Snapshot snapshot, float x, float y, float w, float h, float radius, Gdk.RGBA color) {
            if (w <= 0.05f || h <= 0.05f)
                return;
            var rect = Graphene.Rect ();
            rect.init (x, y, w, h);
            var rrect = Gsk.RoundedRect ();
            rrect.init_from_rect (rect, float.min (radius, float.min (w, h) * 0.5f));
            snapshot.push_rounded_clip (rrect);
            snapshot.append_color (color, rect);
            snapshot.pop ();
        }
    }
}
