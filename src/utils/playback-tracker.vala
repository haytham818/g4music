namespace G4 {

    //  Immutable-ish snapshot of the metadata needed to record a play.
    //  Kept independent of Music so the tracker can be unit tested without Gtk/Gst.
    public class TrackInfo : Object {
        public string uri = "";
        public string title = "";
        public string artist = "";
        public string album = "";
        public string album_artist = "";
        public string[] individual_artists = new string[0];

        public TrackInfo () {
        }

        public TrackInfo copy () {
            var other = new TrackInfo ();
            other.uri = uri;
            other.title = title;
            other.artist = artist;
            other.album = album;
            other.album_artist = album_artist;
            other.individual_artists = new string[individual_artists.length];
            for (var i = 0; i < individual_artists.length; i++)
                other.individual_artists[i] = individual_artists[i];
            return other;
        }
    }

    //  Pure playback session state machine.
    //
    //  The caller feeds it only externally observable events (track changes,
    //  playing state, player position, duration, track-ended and monotonic/wall
    //  timestamps). It deliberately knows nothing about GStreamer, GTK or the
    //  Application; this makes threshold and single-loop behaviour deterministic
    //  and testable.
    public class PlaybackTracker : Object {
        public signal void track_started (string session_key, TrackInfo track, int64 started_at);
        public signal void track_metadata_updated (string session_key, TrackInfo track);
        public signal void play_validated (string session_key, ListenRecord record);
        public signal void play_updated (string session_key, ListenRecord record);
        public signal void session_settled (string session_key, ListenRecord record);

        private static int64 _global_session_seq = 0;

        private TrackInfo? _current_track = null;
        private bool _has_session = false;
        private string _session_key = "";
        private ListenRecord? _record = null;
        private bool _validated = false;
        private bool _playing = false;
        private bool _awaiting_new_round = false;
        private int64 _last_pos_ms = 0;
        private int64 _last_mono_us = 0;
        private int64 _pending_duration_ms = 0;
        private int64 _ended_pos_ms = 0;
        private bool _left_playing_since_end = false;

        public PlaybackTracker () {
        }

        public bool has_active_session {
            get {
                return _has_session;
            }
        }

        public string active_session_key {
            get {
                return _session_key;
            }
        }

        public ListenRecord? active_record {
            owned get {
                if (_record == null)
                    return null;
                return snapshot_record ((!) _record);
            }
        }

        public TrackInfo? current_track {
            owned get {
                if (_current_track == null)
                    return null;
                return ((!) _current_track).copy ();
            }
        }

        public bool awaiting_new_round {
            get {
                return _awaiting_new_round;
            }
        }

        //  Shared threshold rule for both local history validation and Last.fm:
        //  duration strictly longer than 30s and listened >= min(duration/2, 4min).
        public static bool meets_play_threshold (int64 duration_ms, int64 listened_ms) {
            if (duration_ms <= 30000 || listened_ms <= 0)
                return false;
            double half = (double) duration_ms / 2.0;
            double limit = half < 240000.0 ? half : 240000.0;
            return (double) listened_ms >= limit;
        }

        public void set_track (TrackInfo track, int64 now_mono_us, int64 now_unix, bool playing,
                               int64 position_ms = 0, int64 duration_ms = 0) {
            string new_uri = track.uri;
            string old_uri = _current_track != null ? ((!) _current_track).uri : "";
            bool has_current = _current_track != null;

            if (has_current && old_uri == new_uri) {
                update_metadata (track);
                if (duration_ms > 0)
                    on_duration (duration_ms);
                if (_awaiting_new_round && playing
                        && (position_ms < _ended_pos_ms || _left_playing_since_end)) {
                    _awaiting_new_round = false;
                    start_session (now_mono_us, now_unix, position_ms, duration_ms);
                } else if (!_has_session && !_awaiting_new_round && playing) {
                    start_session (now_mono_us, now_unix, position_ms, duration_ms);
                }
                return;
            }

            //  A new URI replaces the current track; settle the old session first.
            if (_has_session)
                settle_active (now_unix);

            _current_track = track.copy ();
            _pending_duration_ms = duration_ms > 0 ? duration_ms : 0;
            _awaiting_new_round = false;
            _playing = false;
            _has_session = false;
            _session_key = "";
            _record = null;
            _validated = false;
            _last_pos_ms = position_ms > 0 ? position_ms : 0;
            _last_mono_us = now_mono_us;
            _ended_pos_ms = 0;
            _left_playing_since_end = false;

            if (playing)
                start_session (now_mono_us, now_unix, position_ms, duration_ms);
        }

        public void update_metadata (TrackInfo track) {
            string new_uri = track.uri;
            if (_current_track == null) {
                _current_track = track.copy ();
                return;
            }
            string old_uri = ((!) _current_track).uri;
            if (old_uri != new_uri) {
                set_track (track, _last_mono_us, 0, false, _last_pos_ms, 0);
                return;
            }
            _current_track = track.copy ();
            if (_has_session && _record != null) {
                var record = (!) _record;
                record.uri = track.uri;
                record.title = track.title;
                record.artist = track.artist;
                record.album = track.album;
                record.album_artist = track.album_artist;
                record.individual_artists = copy_strings (track.individual_artists);
            }
            emit_track_metadata_updated ();
        }

        public void clear_track (int64 now_unix) {
            if (_has_session)
                settle_active (now_unix);
            _current_track = null;
            _awaiting_new_round = false;
            _playing = false;
            _pending_duration_ms = 0;
            _has_session = false;
            _session_key = "";
            _record = null;
            _validated = false;
            _last_pos_ms = 0;
            _last_mono_us = 0;
            _ended_pos_ms = 0;
            _left_playing_since_end = false;
        }

        public void on_duration (int64 duration_ms) {
            if (duration_ms <= 0)
                return;
            if (_has_session && _record != null) {
                var record = (!) _record;
                record.duration_ms = duration_ms;
                check_threshold ();
            } else if (_current_track != null) {
                _pending_duration_ms = duration_ms;
            }
        }

        //  Feed a state/position sample. `duration_ms` is optional (pass 0 to
        //  leave the current session duration unchanged).
        public void update (bool playing, int64 position_ms, int64 duration_ms,
                            int64 now_mono_us, int64 now_unix) {
            if (position_ms < 0)
                position_ms = 0;

            if (duration_ms > 0) {
                if (_has_session) {
                    var record = _record;
                    if (record != null)
                        ((!) record).duration_ms = duration_ms;
                } else if (_current_track != null) {
                    _pending_duration_ms = duration_ms;
                }
            }

            if (_current_track == null) {
                _playing = playing;
                return;
            }

            if (_awaiting_new_round) {
                if (!playing) {
                    _playing = false;
                    _left_playing_since_end = true;
                    _last_pos_ms = position_ms;
                    _last_mono_us = now_mono_us;
                    return;
                }
                //  Only a real replay starts the next round: the position has
                //  to move back from where playback ended, or playback must
                //  have actually left PLAYING and resumed since track_ended.
                //  A stream that keeps sitting at its end position (shuffle
                //  exhausted, error without a next track) must not create a
                //  ghost session.
                if (position_ms < _ended_pos_ms || _left_playing_since_end) {
                    _awaiting_new_round = false;
                    start_session (now_mono_us, now_unix, position_ms, duration_ms);
                } else {
                    _playing = true;
                    _last_pos_ms = position_ms;
                    _last_mono_us = now_mono_us;
                }
                return;
            }

            if (!_has_session) {
                if (playing) {
                    start_session (now_mono_us, now_unix, position_ms, duration_ms);
                } else {
                    _playing = false;
                    _last_pos_ms = position_ms;
                    _last_mono_us = now_mono_us;
                }
                return;
            }

            var record = (!) _record;
            if (playing) {
                if (!_playing) {
                    //  Resume from pause: do not credit the paused interval and
                    //  keep the original session start time.
                    _playing = true;
                    _last_pos_ms = position_ms;
                    _last_mono_us = now_mono_us;
                    return;
                }

                int64 wall_delta_ms = (now_mono_us - _last_mono_us) / 1000;
                int64 pos_delta = position_ms - _last_pos_ms;
                //  Natural playback can advance more than 2s between samples
                //  when the main loop stalls. Accept it as long as position
                //  did not jump far ahead of the real monotonic elapsed time;
                //  a forward seek (>1500ms ahead of wall time) is ignored.
                if (wall_delta_ms > 0 && pos_delta > 0
                        && (pos_delta - wall_delta_ms) <= 1500) {
                    int64 delta = pos_delta < wall_delta_ms ? pos_delta : wall_delta_ms;
                    if (delta > 0)
                        add_listened (delta, now_unix);
                }
                //  Backward seeks, stalled positions and forward jumps simply
                //  re-base for the next sample without crediting time.
                _last_pos_ms = position_ms;
                _last_mono_us = now_mono_us;
            } else {
                if (_playing) {
                    _playing = false;
                    _last_pos_ms = position_ms;
                    _last_mono_us = now_mono_us;
                    record.ended_at = now_unix;
                    if (_validated)
                        emit_play_updated ();
                } else {
                    _last_pos_ms = position_ms;
                    _last_mono_us = now_mono_us;
                }
            }
        }

        public void on_track_ended (int64 now_mono_us, int64 now_unix) {
            int64 ended_duration = _record != null
                ? ((!) _record).duration_ms : _pending_duration_ms;
            int64 ended_pos = _last_pos_ms;
            if (_has_session)
                settle_active (now_unix);
            _awaiting_new_round = _current_track != null;
            _ended_pos_ms = ended_pos > 0 ? ended_pos : 0;
            _left_playing_since_end = false;
            //  The next playing update starts the next round for a single-track
            //  loop; set_track() with a new URI replaces it instead.
            _playing = false;
            _last_pos_ms = 0;
            _last_mono_us = now_mono_us;
            //  A SINGLE loop restarts the same stream, so keep its known
            //  duration for the next round. set_track() for a different URI
            //  resets this before starting the new session.
            _pending_duration_ms = _awaiting_new_round ? ended_duration : 0;
        }

        public void flush (int64 now_unix) {
            if (_has_session)
                settle_active (now_unix);
            _awaiting_new_round = false;
            _playing = false;
        }

        public void reset () {
            _has_session = false;
            _session_key = "";
            _record = null;
            _validated = false;
            _current_track = null;
            _playing = false;
            _awaiting_new_round = false;
            _last_pos_ms = 0;
            _last_mono_us = 0;
            _pending_duration_ms = 0;
            _ended_pos_ms = 0;
            _left_playing_since_end = false;
        }

        private void start_session (int64 now_mono_us, int64 now_unix, int64 position_ms, int64 duration_ms) {
            if (_current_track == null)
                return;
            var track = (!) _current_track;
            _global_session_seq++;
            _awaiting_new_round = false;
            _left_playing_since_end = false;
            _last_pos_ms = position_ms > 0 ? position_ms : 0;
            _last_mono_us = now_mono_us;
            _has_session = true;
            _validated = false;
            _playing = true;

            var record = new ListenRecord ();
            record.uri = track.uri;
            record.title = track.title;
            record.artist = track.artist;
            record.album = track.album;
            record.album_artist = track.album_artist;
            record.individual_artists = copy_strings (track.individual_artists);
            record.duration_ms = duration_ms > 0 ? duration_ms : _pending_duration_ms;
            record.listened_ms = 0;
            record.started_at = now_unix;
            record.ended_at = now_unix;
            _record = record;

            string uri = record.uri;
            _session_key = "%s|%lld|%lld|%lld".printf (uri, (long) now_unix,
                (long) now_mono_us, (long) _global_session_seq);

            track_started (_session_key, track.copy (), now_unix);
        }

        private void add_listened (int64 delta_ms, int64 now_unix) {
            if (delta_ms <= 0 || _record == null)
                return;
            var record = (!) _record;
            record.listened_ms += delta_ms;
            record.ended_at = now_unix;
            bool was_validated = _validated;
            check_threshold ();
            if (was_validated && _validated)
                emit_play_updated ();
        }

        private void check_threshold () {
            if (_validated || !_has_session || _record == null)
                return;
            var record = (!) _record;
            if (!meets_play_threshold (record.duration_ms, record.listened_ms))
                return;
            _validated = true;
            play_validated (_session_key, snapshot_record (record));
        }

        private void settle_active (int64 now_unix) {
            if (!_has_session)
                return;
            var record = _record;
            if (record != null) {
                ((!) record).ended_at = now_unix;
                var snapshot = snapshot_record ((!) record);
                string key = _session_key;
                _has_session = false;
                _session_key = "";
                _record = null;
                _validated = false;
                session_settled (key, snapshot);
            } else {
                _has_session = false;
                _session_key = "";
                _record = null;
                _validated = false;
            }
        }

        private void emit_track_metadata_updated () {
            if (_current_track != null)
                track_metadata_updated (_has_session ? _session_key : "", ((!) _current_track).copy ());
        }

        private void emit_play_updated () {
            if (_record != null)
                play_updated (_session_key, snapshot_record ((!) _record));
        }

        private static ListenRecord snapshot_record (ListenRecord record) {
            var copy = new ListenRecord ();
            copy.id = record.id;
            copy.uri = record.uri;
            copy.title = record.title;
            copy.artist = record.artist;
            copy.album = record.album;
            copy.album_artist = record.album_artist;
            copy.individual_artists = copy_strings (record.individual_artists);
            copy.duration_ms = record.duration_ms;
            copy.listened_ms = record.listened_ms;
            copy.started_at = record.started_at;
            copy.ended_at = record.ended_at;
            return copy;
        }

        private static string[] copy_strings (string[] source) {
            var copy = new string[source.length];
            for (var i = 0; i < source.length; i++)
                copy[i] = source[i];
            return copy;
        }
    }
}
