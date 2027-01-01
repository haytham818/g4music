namespace G4 {

    public class SpectrumCalculator : Object {
        public const int NUM_BANDS = 32;
        private const uint FFT_BANDS = 512;
        private const double MIN_FREQ = 40.0;
        private const double MAX_FREQ = 14000.0;
        //  GStreamer spectrum normalizes FFT bins so a 0.25 sine peaks near -24 dB.
        //  Gate fade [-62..-58] ends exactly where the display window starts (-58),
        //  so gate and window never double-penalize quiet musical transients.
        private const double NOISE_DB = -58.0;
        private const double FULL_DB = -10.0;
        private const double GATE_DB = -62.0;
        private const double GATE_KNEE_DB = 4.0;
        private const double MAX_TILT_DB = 9.0;
        private const double RESPONSE_POW = 1.2;

        private Gst.Element? _spectrum = null;
        private int _sample_rate = 48000;
        private Gst.Caps? _cached_caps = null;
        private float[] _bands = new float[NUM_BANDS];
        private bool _debug = false;
        private uint _msg_count = 0;

        construct {
            _debug = Environment.get_variable ("G4MUSIC_DEBUG_SPECTRUM") != null;
        }

        public void clear () {
            for (var i = 0; i < NUM_BANDS; i++)
                _bands[i] = 0;
        }

        public void get_bands (float[] out_bands) {
            var n = int.min (out_bands.length, NUM_BANDS);
            for (var i = 0; i < n; i++)
                out_bands[i] = _bands[i];
        }

        //  Build audioconvert -> capsfilter -> spectrum -> downstream inside sink_bin.
        //  Returns the entry element to connect the ghost pad to, or null on fallback.
        public Gst.Element? setup_chain (Gst.Bin sink_bin, Gst.Element downstream) {
            _spectrum = null;
            _cached_caps = null;
            _sample_rate = 48000;
            clear ();

            var convert = Gst.ElementFactory.make ("audioconvert", "spectrum-convert");
            var filter = Gst.ElementFactory.make ("capsfilter", "spectrum-filter");
            var spectrum = Gst.ElementFactory.make ("spectrum", "spectrum-analyzer");
            if (convert == null || filter == null || spectrum == null) {
                warning ("Spectrum analyzer elements unavailable, falling back to plain audio sink\n");
                return null;
            }
            dynamic Gst.Element conv = (!) convert;
            dynamic Gst.Element filt = (!) filter;
            dynamic Gst.Element spec = (!) spectrum;

            var caps = new Gst.Caps.simple ("audio/x-raw",
                "format", Type.STRING, "S16LE",
                "layout", Type.STRING, "interleaved", null);
            filt.caps = caps;

            spec.bands = FFT_BANDS;
            spec.interval = (uint64) 33000000;
            spec.threshold = -80;
            spec.message_phase = false;
            spec.message_magnitude = true;
            spec.post_messages = true;

            sink_bin.add (conv);
            sink_bin.add (filt);
            sink_bin.add (spec);

            if (!conv.link (filt) || !filt.link (spec) || !spec.link (downstream)) {
                warning ("Failed to link spectrum analyzer chain, using direct sink\n");
                sink_bin.remove (conv);
                sink_bin.remove (filt);
                sink_bin.remove (spec);
                return null;
            }

            _spectrum = spec;
            return conv;
        }

        public void handle_message (Gst.Message message) {
            if (_spectrum == null)
                return;

            unowned Gst.Structure? structure = message.get_structure ();
            if (structure == null)
                return;
            unowned Gst.Structure st = (!) structure;
            if (st.get_name () != "spectrum")
                return;

            var mag_val = st.get_value ("magnitude");
            if (mag_val == null)
                return;
            unowned GLib.Value mag = (!) mag_val;

            var size = Gst.ValueList.get_size (mag);
            if (size < 2)
                return;

            var rate = get_sample_rate ();
            var dbs = new float[size];
            var powers = new double[size];
            for (uint k = 0; k < size; k++) {
                var item = Gst.ValueList.get_value (mag, k);
                var db = item != null ? ((!) item).get_float () : -80f;
                dbs[k] = db;
                powers[k] = Math.pow (10.0, db / 10.0);
            }

            for (var b = 0; b < NUM_BANDS; b++) {
                var f_low = MIN_FREQ * Math.pow (MAX_FREQ / MIN_FREQ, (double) b / NUM_BANDS);
                var f_high = MIN_FREQ * Math.pow (MAX_FREQ / MIN_FREQ, (double) (b + 1) / NUM_BANDS);
                var f_center = Math.sqrt (f_low * f_high);

                //  Floating-point bin bounds: bin k spans [k-0.5, k+0.5] in frequency-index space
                var bin_scale = 2.0 * size / rate;
                var k_lo = f_low * bin_scale;
                var k_hi = f_high * bin_scale;
                var span = k_hi - k_lo;

                double band_db;
                if (span < 1.0) {
                    //  Sub-bin band: interpolate power at the band's center so narrow bands stay independent
                    var pos = (f_center * bin_scale).clamp (0.0, (double) size - 1.001);
                    var i0 = (int) Math.floor (pos);
                    var frac = pos - i0;
                    var p_interp = powers[i0] * (1.0 - frac) + powers[i0 + 1] * frac;
                    band_db = p_interp > 1e-12 ? 10.0 * Math.log10 (p_interp) : -80.0;
                } else {
                    //  Fractional coverage overlap weights each FFT bin by how much of it the band covers
                    double sum_w = 0, sum_p = 0, max_db = -80.0, edge_max_db = -80.0;
                    var k_first = (int) Math.floor (k_lo - 0.5).clamp (0.0, (double) size - 1.0);
                    var k_last = (int) Math.ceil (k_hi + 0.5).clamp (0.0, (double) size - 1.0);
                    for (var k = k_first; k <= k_last; k++) {
                        var w = double.min ((double) k + 0.5, k_hi) - double.max ((double) k - 0.5, k_lo);
                        if (w <= 0)
                            continue;
                        sum_w += w;
                        sum_p += w * powers[k];
                        if (dbs[k] > edge_max_db)
                            edge_max_db = dbs[k];
                        if (w >= 0.25 && dbs[k] > max_db)
                            max_db = dbs[k];
                    }
                    if (max_db <= -79.9)
                        max_db = edge_max_db;
                    if (sum_w <= 0)
                        sum_w = 1;
                    var avg_db = sum_p > 1e-12 ? 10.0 * Math.log10 (sum_p / sum_w) : -80.0;
                    band_db = max_db * 0.8 + avg_db * 0.2;
                }

                //  Noise gate on untilted band_db before applying any tilt (prevents lifting noise floor)
                var gate = ((band_db - GATE_DB) / GATE_KNEE_DB).clamp (0.0, 1.0);
                //  Gentle high-frequency compensation: 0 dB at 100 Hz up to MAX_TILT_DB near 8.5 kHz
                var u = ((Math.log10 (f_center) - Math.log10 (100.0)) / (Math.log10 (8500.0) - Math.log10 (100.0))).clamp (0.0, 1.0);
                var tilt_db = MAX_TILT_DB * u;
                var norm = (band_db + tilt_db - NOISE_DB) / (FULL_DB - NOISE_DB) * gate;
                _bands[b] = (float) Math.pow (norm.clamp (0.0, 1.0), RESPONSE_POW);
            }

            if (_debug) {
                _msg_count++;
                if (_msg_count % 45 == 1 || _msg_count == 10) {
                    int active = 0;
                    double total = 0;
                    var sb = new StringBuilder ();
                    for (var i = 0; i < NUM_BANDS; i++) {
                        total += _bands[i];
                        if (_bands[i] > 0.05f)
                            active++;
                        sb.append_printf ("%.2f ", _bands[i]);
                    }
                    print ("SPECTRUM_MSG count=%u rate=%d size=%u active=%d/32 avg=%.3f bands=[%s]\n",
                        _msg_count, rate, size, active, total / NUM_BANDS, sb.str.strip ());
                }
            }
        }

        private int get_sample_rate () {
            if (_spectrum == null)
                return _sample_rate;
            var spec = (!) _spectrum;
            var pad = spec.get_static_pad ("src");
            var caps = pad?.get_current_caps ();
            if (caps != null && caps != _cached_caps) {
                _cached_caps = caps;
                unowned Gst.Structure st = ((!) caps).get_structure (0);
                int rate = 0;
                if (st.get_int ("rate", out rate) && rate > 0)
                    _sample_rate = rate;
            }
            return _sample_rate;
        }
    }
}
