namespace G4 {

    public class LyricsManager : Object {
        public signal void lyrics_changed (Music? music, Lyric? lyric);
        public signal void line_changed (int index);

        private Application _app;
        private Settings _settings;
        private GstPlayer _player;
        private LyricsCache _cache = new LyricsCache ();
        private HashTable<string, LyricsSource> _sources = new HashTable<string, LyricsSource> (str_hash, str_equal);

        private Lyric? _lyric = null;
        private Lyric? _local_lyric = null;
        private int _current_index = -1;
        private bool _loading = false;
        private string _uri = "";
        private int64 _duration_us = 0;
        private int64 _position_us = -1;
        private uint _generation = 0;
        private bool _chain_started = false;
        private Cancellable? _chain_cancellable = null;
        private Cancellable? _local_cancellable = null;

        public LyricsManager (Application app) {
            _app = app;
            _settings = app.settings;
            _player = app.player;

            _sources["local"] = new LocalLyricsSource ();
            _sources["lrclib"] = new LrclibLyricsSource ();
            _sources["netease"] = new NeteaseLyricsSource ();
            _sources["qq"] = new QqLyricsSource ();
            _sources["kugou"] = new KugouLyricsSource ();

            migrate_lyrics_sources ();

            app.music_changed.connect (on_music_changed);
            //  The full chain starts on the first duration_changed for the song:
            //  duration is only available once the stream is open, and the tags
            //  (including embedded lyrics) have been parsed by then. music_changed
            //  only resets the state and starts the local sidecar lookup.
            _player.duration_changed.connect (on_duration_changed);
            _player.state_changed.connect (on_player_state_changed);
            _player.tag_parsed.connect (on_tag_parsed);
            _player.position_updated.connect (on_position_updated);

            _settings.changed["lyrics-enabled"].connect (on_settings_changed);
            _settings.changed["lyrics-sources"].connect (on_settings_changed);
            _settings.changed["lyrics-prefer-synced"].connect (on_settings_changed);
            _settings.changed["lyrics-offset-ms"].connect (on_offset_changed);
        }

        public Lyric? lyric {
            get {
                return _lyric;
            }
        }

        public int current_index {
            get {
                return _current_index;
            }
        }

        private static string[] default_source_order () {
            string[] ids = { "local", "lrclib", "netease", "qq", "kugou" };
            return ids;
        }

        //  Older releases stored ['local', 'lrclib']. Append newly added known ids
        //  without reordering what the user already chose.
        private void migrate_lyrics_sources () {
            var ids = _settings.get_strv ("lyrics-sources");
            var merged = new GenericArray<string> (ids.length + 5);
            foreach (var id in ids)
                merged.add (id);

            var changed = false;
            foreach (var id in default_source_order ()) {
                var found = false;
                for (var i = 0; i < merged.length; i++) {
                    if (merged.get (i) == id) {
                        found = true;
                        break;
                    }
                }
                if (!found) {
                    merged.add (id);
                    changed = true;
                }
            }
            if (!changed)
                return;

            var updated = new string[merged.length];
            for (var i = 0; i < merged.length; i++)
                updated[i] = merged.get (i);
            _settings.set_strv ("lyrics-sources", updated);
        }

        public bool loading {
            get {
                return _loading;
            }
        }

        public void reload () {
            if (!_settings.get_boolean ("lyrics-enabled")) {
                reset ();
                apply_lyric (_app.current_music, null);
                return;
            }

            var music = _app.current_music;
            if (music == null)
                return;

            reset ();
            _uri = ((!)music).uri;
            _chain_started = true;
            start_chain ((!)music, true);
        }

        private void on_music_changed (Music? music) {
            if (!_settings.get_boolean ("lyrics-enabled"))
                return;

            var uri = music?.uri ?? "";
            if (uri == _uri)
                return;

            reset ();
            _uri = uri;
            _duration_us = 0;
            line_changed (-1);
            lyrics_changed (music, null);
            if (music != null) {
                start_local ((!)music);
                //  duration_changed may already have been emitted before
                //  music_changed (the pipeline opens the stream first), so the
                //  chain has to be retried once the current music is known.
                run_timeout_once (500, () => maybe_start_chain ());
            }
        }

        private void on_player_state_changed (Gst.State state) {
            if (state == Gst.State.PLAYING)
                maybe_start_chain ();
        }

        private void on_duration_changed (Gst.ClockTime duration) {
            var native = (int64) duration;
            _duration_us = duration == Gst.CLOCK_TIME_NONE || native < 0 ? 0 : native / 1000;
            maybe_start_chain ();
        }

        private void on_tag_parsed (string? uri, Gst.TagList? tags) {
            if (tags == null || _lyric != null || !_settings.get_boolean ("lyrics-enabled"))
                return;
            unowned string? text = null;
            if (!((!)tags).peek_string_index (Gst.Tags.LYRICS, 0, out text) || text == null)
                return;

            var music = _app.current_music;
            var tag_uri = uri ?? "";
            if (music == null || ((!)music).uri != tag_uri)
                return;

            //  Tags can arrive after the first chain started, and embedded
            //  lyrics are only readable once they are here.
            _chain_started = false;
            maybe_start_chain (true);
        }

        private void maybe_start_chain (bool force = false) {
            if (_chain_started || !_settings.get_boolean ("lyrics-enabled"))
                return;

            var music = _app.current_music;
            if (music == null)
                return;
            var uri = ((!)music).uri;
            if (uri != _uri || !is_player_uri (uri))
                return;

            //  Duration is only queryable once the pipeline opened the stream
            var duration = (int64) _player.duration;
            if (duration > 0)
                _duration_us = duration / 1000;
            _chain_started = true;
            start_chain ((!)music, force);
        }

        private void on_position_updated (Gst.ClockTime position) {
            if (!_settings.get_boolean ("lyrics-enabled"))
                return;
            _position_us = (int64) position / 1000;
            update_index ();
        }

        private void on_settings_changed (string key) {
            reload ();
        }

        private void on_offset_changed (string key) {
            update_index ();
        }

        private void reset () {
            _generation++;
            if (_chain_cancellable != null) {
                ((!)_chain_cancellable).cancel ();
                _chain_cancellable = null;
            }
            if (_local_cancellable != null) {
                ((!)_local_cancellable).cancel ();
                _local_cancellable = null;
            }
            _lyric = null;
            _local_lyric = null;
            _current_index = -1;
            _position_us = -1;
            _chain_started = false;
            set_loading (false);
        }

        private void set_loading (bool loading) {
            if (_loading != loading) {
                _loading = loading;
                notify_property ("loading");
            }
        }

        private void start_local (Music music) {
            if (_local_cancellable != null)
                ((!)_local_cancellable).cancel ();
            var cancellable = new Cancellable ();
            _local_cancellable = cancellable;
            load_local_async.begin (music, _generation, cancellable);
        }

        private async void load_local_async (Music music, uint generation, Cancellable cancellable) {
            var source = find_source ("local");
            Lyric? lyric = null;
            if (source != null) {
                try {
                    lyric = yield ((!)source).fetch (music, 0, _settings, cancellable);
                } catch (Error e) {
                }
            }
            if (music.uri != _uri)
                return;

            _local_lyric = lyric;
            if (generation != _generation || cancellable.is_cancelled () || lyric == null || _lyric != null)
                return;

            apply_lyric (music, lyric);
        }

        private void start_chain (Music music, bool force) {
            _generation++;
            var generation = _generation;
            if (_chain_cancellable != null)
                ((!)_chain_cancellable).cancel ();
            var cancellable = new Cancellable ();
            _chain_cancellable = cancellable;
            load_chain_async.begin (music, force, generation, cancellable);
        }

        private async void load_chain_async (Music music, bool force, uint generation, Cancellable cancellable) {
            var lyric = yield find_lyric_async (music, force, generation, cancellable);
            if (generation != _generation || cancellable.is_cancelled () || music.uri != _uri)
                return;

            set_loading (false);
            if (lyric != null) {
                _cache.put ((!)lyric, music.uri);
                apply_lyric (music, lyric);
            } else {
                if (has_online_source ())
                    _cache.put_negative (music.uri);
                apply_lyric (music, null);
            }
        }

        private async Lyric? find_lyric_async (Music music, bool force, uint generation, Cancellable cancellable) {
            //  Embedded USLT / Lyrics3v2 / _lyr lyrics: gst/tag-parser.vala already
            //  puts them in Gst.Tags.LYRICS, so only consume the tag here.
            var tags = _player.tag_list;
            if (is_player_uri (music.uri) && tags != null) {
                unowned string? embedded = null;
                if (((!)tags).peek_string_index (Gst.Tags.LYRICS, 0, out embedded)
                        && embedded != null && ((!)embedded).strip ().length > 0) {
                    return LyricParser.parse ((!)embedded, "local");
                }
            }

            //  A local sidecar wins over a cached online result: the file may
            //  have been dropped next to the song after the online fetch.
            if (!force && _local_lyric != null && is_first_source ("local"))
                return _local_lyric;

            if (!force) {
                var cached = _cache.get (music.uri);
                if (cached != null)
                    return cached;
            }

            var ids = _settings.get_strv ("lyrics-sources");
            if (ids.length == 0)
                ids = default_source_order ();
            var negative = !force && _cache.is_negative (music.uri);
            var online_started = false;

            foreach (var id in ids) {
                var source = find_source (id);
                if (source == null)
                    continue;
                //  A negative cache entry only blocks online sources: a local
                //  sidecar may have appeared since the last search.
                if (id != "local" && negative)
                    continue;

                Lyric? lyric = null;
                if (id == "local" && _local_lyric != null) {
                    lyric = _local_lyric;
                } else {
                    if (id != "local" && !online_started) {
                        online_started = true;
                        set_loading (true);
                    }
                    try {
                        lyric = yield ((!)source).fetch (music, _duration_us, _settings, cancellable);
                    } catch (Error e) {
                        if (cancellable.is_cancelled ())
                            return null;
                        warning ("Lyrics source %s failed: %s\n", id, e.message);
                    }
                }
                if (generation != _generation || cancellable.is_cancelled ())
                    return null;
                if (lyric != null) {
                    if (id == "local")
                        _local_lyric = lyric;
                    return lyric;
                }
            }
            return null;
        }

        //  Comparing a nullable string against a non-null one degrades to a
        //  reference comparison here, so normalize before comparing.
        private bool is_player_uri (string uri) {
            string player_uri = _player.uri ?? "";
            return player_uri == uri;
        }

        private unowned LyricsSource? find_source (string id) {
            if (!_sources.contains (id))
                return null;
            return _sources[id];
        }

        private bool is_first_source (string id) {
            var ids = _settings.get_strv ("lyrics-sources");
            if (ids.length == 0)
                ids = default_source_order ();
            return ids[0] == id;
        }

        private bool has_online_source () {
            var ids = _settings.get_strv ("lyrics-sources");
            if (ids.length == 0)
                return true;
            foreach (var id in ids) {
                if (id != "local" && find_source (id) != null)
                    return true;
            }
            return false;
        }

        private void apply_lyric (Music? music, Lyric? lyric) {
            _lyric = lyric;
            _current_index = -1;
            if (lyric != null && ((!)lyric).synced)
                _current_index = index_for ((!)lyric, current_position ());
            lyrics_changed (music, lyric);
            line_changed (_current_index);
        }

        private void update_index () {
            var lyric = _lyric;
            if (lyric == null || !((!)lyric).synced) {
                if (_current_index != -1) {
                    _current_index = -1;
                    line_changed (-1);
                }
                return;
            }
            var index = index_for ((!)lyric, current_position ());
            if (index != _current_index) {
                _current_index = index;
                line_changed (index);
            }
        }

        private int64 current_position () {
            if (_position_us >= 0)
                return _position_us;
            var position = (int64) _player.position / 1000;
            return position >= 0 ? position : 0;
        }

        private int index_for (Lyric lyric, int64 position_us) {
            //  Positive offset makes the lyrics appear earlier, like [offset:n]
            var offset_us = (int64) _settings.get_int ("lyrics-offset-ms") * 1000;
            return lyric.index_at (position_us - offset_us);
        }
    }
}
