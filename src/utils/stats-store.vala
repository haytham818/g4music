namespace G4 {

    //  SQLite-backed local listening history and Last.fm retry queue.
    //  Deliberately independent of Gtk/GStreamer/Application; paths and times are
    //  passed in by callers so it can be tested against a temporary database.
    public class StatsStore : Object {
        private class TimeStamp : Object {
            public int64 value;
            public TimeStamp (int64 v) {
                value = v;
            }
        }

        private const int SCHEMA_VERSION = 2;
        public const uint MAX_SCROBBLE_QUEUE = 5000;
        public const string SERVICE_LASTFM = "lastfm";
        public const string SERVICE_LISTENBRAINZ = "listenbrainz";

        private string _path = "";
        private Sqlite.Database? _db = null;
        private bool _opened = false;
        private int64 _last_queue_dropped_lastfm = 0;
        private int64 _last_queue_dropped_listenbrainz = 0;

        public StatsStore (File db_file) {
            _path = db_file.get_path () ?? db_file.get_parse_name ();
        }

        public StatsStore.with_path (string path) {
            _path = path;
        }

        public bool opened {
            get {
                return _opened;
            }
        }

        public int64 last_queue_dropped {
            get {
                return _last_queue_dropped_lastfm;
            }
        }

        public int64 last_queue_dropped_for_service (string service) {
            return normalize_service (service) == SERVICE_LISTENBRAINZ
                ? _last_queue_dropped_listenbrainz : _last_queue_dropped_lastfm;
        }

        public bool open () {
            if (_opened)
                return true;
            if (_path.length == 0)
                return false;

            var file = File.new_for_path (_path);
            var parent = file.get_parent ();
            if (parent != null && !((!) parent).query_exists ()) {
                try {
                    ((!) parent).make_directory_with_parents (null);
                } catch (Error e) {
                    warning ("StatsStore: create directory failed: %s\n", e.message);
                    return false;
                }
            }

            Sqlite.Database db;
            int rc = Sqlite.Database.open_v2 (_path, out db,
                Sqlite.OPEN_READWRITE | Sqlite.OPEN_CREATE, null);
            if (rc != Sqlite.OK) {
                warning ("StatsStore: open database failed (%d)\n", rc);
                return false;
            }
            _db = (owned) db;
            _opened = true;
            ((!) _db).busy_timeout (5000);

            if (!exec_sql ("PRAGMA foreign_keys = ON;")) {
                close ();
                return false;
            }
            if (!migrate ()) {
                close ();
                return false;
            }
            return true;
        }

        public void close () {
            if (_db != null) {
                _db = null;
            }
            _opened = false;
        }

        public string db_path {
            get {
                return _path;
            }
        }

        public int schema_version () {
            return (int) query_scalar ("PRAGMA user_version");
        }

        //  --- Plays ---------------------------------------------------------

        public int64 insert_play (ListenRecord record, string session_key) {
            if (!_opened || _db == null)
                return 0;
            string key = session_key;
            if (key.length == 0)
                return 0;

            unowned Sqlite.Database db = (!) _db;
            if (!exec_sql ("BEGIN IMMEDIATE;"))
                return 0;

            string[] artists = normalized_artists (record);
            int64 existing_id = find_play_id (key);
            if (existing_id > 0) {
                exec_sql ("COMMIT;");
                return existing_id;
            }

            Sqlite.Statement? stmt = prepare (
                "INSERT OR IGNORE INTO plays " +
                "(session_key, uri, title, artist, album, album_artist, individual_artists_json, " +
                "duration_ms, listened_ms, started_at, ended_at, created_at) " +
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)");
            if (stmt == null) {
                exec_sql ("ROLLBACK;");
                return 0;
            }
            bind_text ((!) stmt, 1, key);
            bind_text ((!) stmt, 2, record.uri);
            bind_text ((!) stmt, 3, record.title);
            bind_text ((!) stmt, 4, record.artist);
            bind_text ((!) stmt, 5, record.album);
            bind_text ((!) stmt, 6, record.album_artist);
            bind_text ((!) stmt, 7, encode_string_array (artists));
            ((!) stmt).bind_int64 (8, record.duration_ms);
            ((!) stmt).bind_int64 (9, record.listened_ms);
            ((!) stmt).bind_int64 (10, record.started_at);
            ((!) stmt).bind_int64 (11, record.ended_at);
            ((!) stmt).bind_int64 (12, current_unix ());

            int rc = ((!) stmt).step ();
            bool inserted = rc == Sqlite.DONE && db.changes () > 0;
            if (rc != Sqlite.DONE) {
                exec_sql ("ROLLBACK;");
                return 0;
            }

            int64 play_id = inserted ? db.last_insert_rowid () : find_play_id (key);
            if (play_id <= 0) {
                exec_sql ("ROLLBACK;");
                return 0;
            }
            if (inserted) {
                for (var i = 0; i < artists.length; i++) {
                    string artist = artists[i];
                    if (artist.length == 0)
                        continue;
                    Sqlite.Statement? astmt = prepare (
                        "INSERT OR IGNORE INTO play_artists (play_id, artist) VALUES (?, ?)");
                    if (astmt == null)
                        continue;
                    ((!) astmt).bind_int64 (1, play_id);
                    bind_text ((!) astmt, 2, artist);
                    ((!) astmt).step ();
                }
            }
            if (!exec_sql ("COMMIT;")) {
                exec_sql ("ROLLBACK;");
                return 0;
            }
            return play_id;
        }

        public bool update_play (int64 play_id, int64 listened_ms, int64 ended_at, int64 duration_ms = -1) {
            if (!_opened || _db == null || play_id <= 0)
                return false;
            Sqlite.Statement? stmt = prepare (
                "UPDATE plays SET listened_ms = ?, ended_at = ?, " +
                "duration_ms = CASE WHEN ? > 0 THEN ? ELSE duration_ms END WHERE id = ?");
            if (stmt == null)
                return false;
            ((!) stmt).bind_int64 (1, listened_ms);
            ((!) stmt).bind_int64 (2, ended_at);
            ((!) stmt).bind_int64 (3, duration_ms);
            ((!) stmt).bind_int64 (4, duration_ms);
            ((!) stmt).bind_int64 (5, play_id);
            int rc = ((!) stmt).step ();
            if (rc != Sqlite.DONE)
                return false;
            return ((!) _db).changes () > 0;
        }

        public int64 get_play_count () {
            return query_scalar ("SELECT COUNT(*) FROM plays");
        }

        public void clear_history () {
            if (!_opened || _db == null)
                return;
            exec_sql ("BEGIN IMMEDIATE;");
            exec_sql ("DELETE FROM play_artists;");
            exec_sql ("DELETE FROM plays;");
            exec_sql ("COMMIT;");
        }

        public HistorySummary query_summary (StatsPeriod period, int64 now_unix) {
            var summary = new HistorySummary ();
            if (!_opened || _db == null) {
                summary.hourly_plays = new int64[24];
                summary.weekday_plays = new int64[7];
                return summary;
            }

            int64 from_unix = 0;
            bool filtered = false;
            DateTime from_dt;
            DateTime today_dt;
            compute_period_bounds (period, now_unix, out from_unix, out filtered, out from_dt, out today_dt);

            string where = filtered ? "p.started_at >= ?" : "1=1";

            //  Totals.
            Sqlite.Statement? stmt = prepare (
                "SELECT COUNT(*), COALESCE(SUM(listened_ms), 0) FROM plays p WHERE " + where);
            if (stmt != null) {
                if (filtered)
                    ((!) stmt).bind_int64 (1, from_unix);
                if (((! ) stmt).step () == Sqlite.ROW) {
                    summary.total_plays = ((!) stmt).column_int64 (0);
                    summary.total_listened_ms = ((!) stmt).column_int64 (1);
                }
            }

            //  Active local days.
            var day_set = new GenericSet<string> (str_hash, str_equal);
            stmt = prepare ("SELECT p.started_at FROM plays p WHERE " + where);
            if (stmt != null) {
                if (filtered)
                    ((!) stmt).bind_int64 (1, from_unix);
                while (((!) stmt).step () == Sqlite.ROW) {
                    int64 ts = ((!) stmt).column_int64 (0);
                    var dt = new DateTime.from_unix_local (ts);
                    day_set.add (dt.format ("%Y-%m-%d"));
                }
            }
            summary.active_days = (int64) day_set.length;
            summary.avg_plays_per_active_day = summary.active_days > 0
                ? (double) summary.total_plays / (double) summary.active_days : 0.0;

            //  Distinct artists / albums in period.
            stmt = prepare (
                "SELECT COUNT(DISTINCT pa.artist) FROM play_artists pa " +
                "JOIN plays p ON p.id = pa.play_id WHERE " + where);
            if (stmt != null) {
                if (filtered)
                    ((!) stmt).bind_int64 (1, from_unix);
                if (((!) stmt).step () == Sqlite.ROW)
                    summary.distinct_artists = ((!) stmt).column_int64 (0);
            }
            stmt = prepare (
                "SELECT COUNT(DISTINCT p.album || char(31) || p.album_artist) " +
                "FROM plays p WHERE " + where);
            if (stmt != null) {
                if (filtered)
                    ((!) stmt).bind_int64 (1, from_unix);
                if (((!) stmt).step () == Sqlite.ROW)
                    summary.distinct_albums = ((!) stmt).column_int64 (0);
            }

            query_top_tracks (summary, filtered, from_unix, where);
            query_top_albums (summary, filtered, from_unix, where);
            query_top_artists (summary, filtered, from_unix, where);
            query_recent_plays (summary);
            compute_trends_and_breakdown (summary, period, now_unix, from_unix, filtered, from_dt, today_dt);

            //  Human readable range.
            if (period == StatsPeriod.ALL) {
                int64 min_ts = 0, max_ts = 0;
                stmt = prepare ("SELECT MIN(started_at), MAX(started_at) FROM plays");
                if (stmt != null && ((!) stmt).step () == Sqlite.ROW) {
                    if (((!) stmt).column_type (0) != Sqlite.NULL)
                        min_ts = ((!) stmt).column_int64 (0);
                    if (((!) stmt).column_type (1) != Sqlite.NULL)
                        max_ts = ((!) stmt).column_int64 (1);
                }
                if (min_ts > 0 && max_ts > 0) {
                    var a = new DateTime.from_unix_local (min_ts);
                    var b = new DateTime.from_unix_local (max_ts);
                    summary.date_range_label = _("%s – %s").printf (a.format ("%Y-%m-%d"), b.format ("%Y-%m-%d"));
                } else {
                    summary.date_range_label = "";
                }
            } else {
                summary.date_range_label = _("%s – %s").printf (
                    from_dt.format ("%Y-%m-%d"), today_dt.format ("%Y-%m-%d"));
            }

            return summary;
        }

        //  --- Scrobble queue (isolated per service) -------------------------

        public int64 enqueue_scrobble (ScrobbleEntry entry) {
            string svc = entry.service.length > 0 ? entry.service : SERVICE_LASTFM;
            return enqueue_scrobble_for_service (entry, svc);
        }

        public int64 enqueue_scrobble_for_service (ScrobbleEntry entry, string service) {
            string svc = normalize_service (service);
            if (svc == SERVICE_LISTENBRAINZ)
                _last_queue_dropped_listenbrainz = 0;
            else
                _last_queue_dropped_lastfm = 0;
            if (!_opened || _db == null)
                return 0;
            string key = entry.session_key;
            if (key.length == 0)
                return 0;

            int64 existing = find_scrobble_id_for_service (svc, key);
            if (existing > 0)
                return existing;

            Sqlite.Statement? stmt = prepare (
                "INSERT OR IGNORE INTO scrobble_queue " +
                "(service, session_key, artist, track, album, album_artist, duration_s, timestamp, " +
                "attempts, next_retry_at, last_error, created_at) " +
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)");
            if (stmt == null)
                return 0;
            bind_text ((!) stmt, 1, svc);
            bind_text ((!) stmt, 2, key);
            bind_text ((!) stmt, 3, entry.artist);
            bind_text ((!) stmt, 4, entry.track);
            bind_text ((!) stmt, 5, entry.album);
            bind_text ((!) stmt, 6, entry.album_artist);
            ((!) stmt).bind_int64 (7, entry.duration_s);
            ((!) stmt).bind_int64 (8, entry.timestamp);
            ((!) stmt).bind_int64 (9, entry.attempts);
            ((!) stmt).bind_int64 (10, entry.next_retry_at);
            bind_text ((!) stmt, 11, entry.last_error);
            ((!) stmt).bind_int64 (12, entry.created_at > 0 ? entry.created_at : current_unix ());
            int rc = ((!) stmt).step ();
            if (rc != Sqlite.DONE)
                return 0;
            int64 id = ((!) _db).changes () > 0 ? ((!) _db).last_insert_rowid () : find_scrobble_id_for_service (svc, key);
            trim_scrobble_queue_for_service (svc);
            return id;
        }

        public GenericArray<ScrobbleEntry> get_due_scrobbles (int64 now_unix, uint limit = 50) {
            return get_due_scrobbles_for_service (SERVICE_LASTFM, now_unix, limit);
        }

        public GenericArray<ScrobbleEntry> get_due_scrobbles_for_service (string service, int64 now_unix,
                                                                           uint limit = 50) {
            string svc = normalize_service (service);
            return query_scrobbles (
                "SELECT id, service, session_key, artist, track, album, album_artist, duration_s, " +
                "timestamp, attempts, next_retry_at, last_error, created_at " +
                "FROM scrobble_queue WHERE service = ? AND next_retry_at <= ? " +
                "ORDER BY timestamp ASC, id ASC LIMIT ?",
                svc, now_unix, limit, true);
        }

        public GenericArray<ScrobbleEntry> get_scrobbles (uint limit = 50) {
            return get_scrobbles_for_service (SERVICE_LASTFM, limit);
        }

        public GenericArray<ScrobbleEntry> get_scrobbles_for_service (string service, uint limit = 50) {
            string svc = normalize_service (service);
            return query_scrobbles (
                "SELECT id, service, session_key, artist, track, album, album_artist, duration_s, " +
                "timestamp, attempts, next_retry_at, last_error, created_at " +
                "FROM scrobble_queue WHERE service = ? ORDER BY timestamp ASC, id ASC LIMIT ?",
                svc, 0, limit, false);
        }

        public int64 get_scrobble_count () {
            return get_scrobble_count_for_service (SERVICE_LASTFM);
        }

        public int64 get_scrobble_count_for_service (string service) {
            if (!_opened || _db == null)
                return 0;
            Sqlite.Statement? stmt = prepare ("SELECT COUNT(*) FROM scrobble_queue WHERE service = ?");
            if (stmt == null)
                return 0;
            bind_text ((!) stmt, 1, normalize_service (service));
            if (((!) stmt).step () == Sqlite.ROW &&
                    ((!) stmt).column_type (0) != Sqlite.NULL)
                return ((!) stmt).column_int64 (0);
            return 0;
        }

        public int64 get_next_scrobble_retry_at () {
            return get_next_scrobble_retry_at_for_service (SERVICE_LASTFM);
        }

        public int64 get_next_scrobble_retry_at_for_service (string service) {
            if (!_opened || _db == null)
                return 0;
            Sqlite.Statement? stmt = prepare (
                "SELECT MIN(next_retry_at) FROM scrobble_queue WHERE service = ?");
            if (stmt == null)
                return 0;
            bind_text ((!) stmt, 1, normalize_service (service));
            if (((!) stmt).step () == Sqlite.ROW &&
                    ((!) stmt).column_type (0) != Sqlite.NULL)
                return ((!) stmt).column_int64 (0);
            return 0;
        }

        public bool update_scrobble_retry (int64 id, int64 attempts, int64 next_retry_at,
                                           string last_error) {
            return update_scrobble_retry_for_service (SERVICE_LASTFM, id, attempts, next_retry_at, last_error);
        }

        public bool update_scrobble_retry_for_service (string service, int64 id, int64 attempts,
                                                       int64 next_retry_at, string last_error) {
            if (!_opened || _db == null || id <= 0)
                return false;
            Sqlite.Statement? stmt = prepare (
                "UPDATE scrobble_queue SET attempts = ?, next_retry_at = ?, last_error = ? " +
                "WHERE id = ? AND service = ?");
            if (stmt == null)
                return false;
            ((!) stmt).bind_int64 (1, attempts);
            ((!) stmt).bind_int64 (2, next_retry_at);
            bind_text ((!) stmt, 3, last_error);
            ((!) stmt).bind_int64 (4, id);
            bind_text ((!) stmt, 5, normalize_service (service));
            return ((!) stmt).step () == Sqlite.DONE && ((!) _db).changes () > 0;
        }

        public bool delete_scrobble (int64 id) {
            return delete_scrobble_for_service (SERVICE_LASTFM, id);
        }

        public bool delete_scrobble_for_service (string service, int64 id) {
            if (!_opened || _db == null || id <= 0)
                return false;
            Sqlite.Statement? stmt = prepare (
                "DELETE FROM scrobble_queue WHERE id = ? AND service = ?");
            if (stmt == null)
                return false;
            ((!) stmt).bind_int64 (1, id);
            bind_text ((!) stmt, 2, normalize_service (service));
            return ((!) stmt).step () == Sqlite.DONE && ((!) _db).changes () > 0;
        }

        public void delete_scrobbles (int64[] ids) {
            delete_scrobbles_for_service (SERVICE_LASTFM, ids);
        }

        public void delete_scrobbles_for_service (string service, int64[] ids) {
            if (!_opened || _db == null || ids.length == 0)
                return;
            exec_sql ("BEGIN IMMEDIATE;");
            for (var i = 0; i < ids.length; i++)
                delete_scrobble_for_service (service, ids[i]);
            exec_sql ("COMMIT;");
        }

        public void clear_scrobbles () {
            clear_scrobbles_for_service (SERVICE_LASTFM);
        }

        public void clear_scrobbles_for_service (string service) {
            if (!_opened || _db == null)
                return;
            Sqlite.Statement? stmt = prepare ("DELETE FROM scrobble_queue WHERE service = ?");
            if (stmt == null)
                return;
            bind_text ((!) stmt, 1, normalize_service (service));
            ((!) stmt).step ();
        }

        public void reset_scrobble_backoff () {
            reset_scrobble_backoff_for_service (SERVICE_LASTFM);
        }

        public void reset_scrobble_backoff_for_service (string service) {
            if (!_opened || _db == null)
                return;
            Sqlite.Statement? stmt = prepare (
                "UPDATE scrobble_queue SET next_retry_at = 0 WHERE service = ?");
            if (stmt == null)
                return;
            bind_text ((!) stmt, 1, normalize_service (service));
            ((!) stmt).step ();
        }

        public void trim_scrobble_queue () {
            trim_scrobble_queue_for_service (SERVICE_LASTFM);
        }

        public void trim_scrobble_queue_for_service (string service) {
            string svc = normalize_service (service);
            if (svc == SERVICE_LISTENBRAINZ)
                _last_queue_dropped_listenbrainz = 0;
            else
                _last_queue_dropped_lastfm = 0;
            if (!_opened || _db == null)
                return;
            int64 count = get_scrobble_count_for_service (svc);
            if (count <= (int64) MAX_SCROBBLE_QUEUE)
                return;
            int64 excess = count - (int64) MAX_SCROBBLE_QUEUE;
            Sqlite.Statement? stmt = prepare (
                "DELETE FROM scrobble_queue WHERE id IN (" +
                "SELECT id FROM scrobble_queue WHERE service = ? ORDER BY id ASC LIMIT ?)");
            if (stmt == null)
                return;
            bind_text ((!) stmt, 1, svc);
            ((!) stmt).bind_int64 (2, excess);
            if (((!) stmt).step () == Sqlite.DONE) {
                if (svc == SERVICE_LISTENBRAINZ)
                    _last_queue_dropped_listenbrainz = excess;
                else
                    _last_queue_dropped_lastfm = excess;
            }
        }

        //  --- Meta ----------------------------------------------------------

        public string get_meta (string key) {
            if (!_opened || _db == null)
                return "";
            Sqlite.Statement? stmt = prepare ("SELECT value FROM meta WHERE key = ?");
            if (stmt == null)
                return "";
            bind_text ((!) stmt, 1, key);
            if (((!) stmt).step () == Sqlite.ROW)
                return column_string ((!) stmt, 0);
            return "";
        }

        public bool set_meta (string key, string value) {
            if (!_opened || _db == null)
                return false;
            Sqlite.Statement? stmt = prepare (
                "INSERT INTO meta (key, value) VALUES (?, ?) " +
                "ON CONFLICT(key) DO UPDATE SET value = excluded.value");
            if (stmt == null)
                return false;
            bind_text ((!) stmt, 1, key);
            bind_text ((!) stmt, 2, value);
            return ((!) stmt).step () == Sqlite.DONE;
        }

        //  --- Internal helpers ---------------------------------------------

        private void compute_period_bounds (StatsPeriod period, int64 now_unix,
                                            out int64 from_unix, out bool filtered,
                                            out DateTime from_dt, out DateTime today_dt) {
            today_dt = new DateTime.from_unix_local (now_unix);
            from_dt = new DateTime.local (today_dt.get_year (), today_dt.get_month (),
                today_dt.get_day_of_month (), 0, 0, 0);
            filtered = period != StatsPeriod.ALL;
            if (!filtered) {
                from_unix = 0;
                return;
            }
            int days = 0;
            switch (period) {
                case StatsPeriod.WEEK: days = 6; break;
                case StatsPeriod.MONTH: days = 29; break;
                case StatsPeriod.QUARTER: days = 89; break;
                case StatsPeriod.YEAR: days = 364; break;
                default: days = 0; break;
            }
            from_dt = from_dt.add_days (-days);
            from_unix = from_dt.to_unix ();
        }

        private void query_top_tracks (HistorySummary summary, bool filtered, int64 from_unix, string where) {
            Sqlite.Statement? stmt = prepare (
                "SELECT p.uri, COUNT(*) AS plays, COALESCE(SUM(p.listened_ms), 0) AS listened, " +
                "MAX(p.started_at) AS last_played FROM plays p WHERE " + where + " " +
                "GROUP BY p.uri ORDER BY plays DESC, listened DESC, last_played DESC, p.uri ASC LIMIT 10");
            if (stmt == null)
                return;
            if (filtered)
                ((!) stmt).bind_int64 (1, from_unix);
            while (((!) stmt).step () == Sqlite.ROW) {
                string uri = column_string ((!) stmt, 0);
                var item = new RankItem ();
                item.key = uri;
                item.uri = uri;
                item.plays = ((!) stmt).column_int64 (1);
                item.listened_ms = ((!) stmt).column_int64 (2);

                Sqlite.Statement? rep = prepare (
                    "SELECT title, artist, album, album_artist FROM plays p " +
                    "WHERE p.uri = ? AND " + where + " " +
                    "ORDER BY p.started_at DESC, p.id DESC LIMIT 1");
                if (rep != null) {
                    bind_text ((!) rep, 1, uri);
                    if (filtered)
                        ((!) rep).bind_int64 (2, from_unix);
                    if (((!) rep).step () == Sqlite.ROW) {
                        item.title = column_string ((!) rep, 0);
                        item.artist = column_string ((!) rep, 1);
                        item.album = column_string ((!) rep, 2);
                        item.album_artist = column_string ((!) rep, 3);
                    }
                }
                if (item.title.length == 0)
                    item.title = uri;
                if (item.artist.length > 0 && item.album.length > 0)
                    item.subtitle = _("%s · %s").printf (item.artist, item.album);
                else if (item.artist.length > 0)
                    item.subtitle = item.artist;
                else
                    item.subtitle = item.album;
                summary.top_tracks.add (item);
            }
        }

        private void query_top_albums (HistorySummary summary, bool filtered, int64 from_unix, string where) {
            Sqlite.Statement? stmt = prepare (
                "SELECT p.album, p.album_artist, COUNT(*) AS plays, COALESCE(SUM(p.listened_ms), 0) AS listened, " +
                "MAX(p.started_at) AS last_played FROM plays p WHERE " + where + " " +
                "GROUP BY p.album, p.album_artist " +
                "ORDER BY plays DESC, listened DESC, last_played DESC, p.album ASC, p.album_artist ASC LIMIT 10");
            if (stmt == null)
                return;
            if (filtered)
                ((!) stmt).bind_int64 (1, from_unix);
            while (((!) stmt).step () == Sqlite.ROW) {
                string album = column_string ((!) stmt, 0);
                string album_artist = column_string ((!) stmt, 1);
                var item = new RankItem ();
                item.key = album + "\x1f" + album_artist;
                item.title = album;
                item.album = album;
                item.album_artist = album_artist;
                item.subtitle = album_artist;
                item.plays = ((!) stmt).column_int64 (2);
                item.listened_ms = ((!) stmt).column_int64 (3);

                Sqlite.Statement? rep = prepare (
                    "SELECT uri, artist FROM plays p WHERE p.album = ? AND p.album_artist = ? AND " + where + " " +
                    "ORDER BY p.started_at DESC, p.id DESC LIMIT 1");
                if (rep != null) {
                    bind_text ((!) rep, 1, album);
                    bind_text ((!) rep, 2, album_artist);
                    if (filtered)
                        ((!) rep).bind_int64 (3, from_unix);
                    if (((!) rep).step () == Sqlite.ROW) {
                        item.uri = column_string ((!) rep, 0);
                        item.artist = column_string ((!) rep, 1);
                    }
                }
                summary.top_albums.add (item);
            }
        }

        private void query_top_artists (HistorySummary summary, bool filtered, int64 from_unix, string where) {
            Sqlite.Statement? stmt = prepare (
                "SELECT pa.artist, COUNT(*) AS plays, COALESCE(SUM(p.listened_ms), 0) AS listened, " +
                "MAX(p.started_at) AS last_played FROM play_artists pa " +
                "JOIN plays p ON p.id = pa.play_id WHERE " + where + " " +
                "GROUP BY pa.artist ORDER BY plays DESC, listened DESC, last_played DESC, pa.artist ASC LIMIT 10");
            if (stmt == null)
                return;
            if (filtered)
                ((!) stmt).bind_int64 (1, from_unix);
            while (((!) stmt).step () == Sqlite.ROW) {
                string artist = column_string ((!) stmt, 0);
                var item = new RankItem ();
                item.key = artist;
                item.title = artist;
                item.artist = artist;
                item.subtitle = "";
                item.plays = ((!) stmt).column_int64 (1);
                item.listened_ms = ((!) stmt).column_int64 (2);

                Sqlite.Statement? rep = prepare (
                    "SELECT p.uri, p.artist, p.album, p.album_artist FROM play_artists pa " +
                    "JOIN plays p ON p.id = pa.play_id WHERE pa.artist = ? AND " + where + " " +
                    "ORDER BY p.started_at DESC, p.id DESC LIMIT 1");
                if (rep != null) {
                    bind_text ((!) rep, 1, artist);
                    if (filtered)
                        ((!) rep).bind_int64 (2, from_unix);
                    if (((!) rep).step () == Sqlite.ROW) {
                        item.uri = column_string ((!) rep, 0);
                        item.artist = artist;
                        item.album = column_string ((!) rep, 2);
                        item.album_artist = column_string ((!) rep, 3);
                    }
                }
                summary.top_artists.add (item);
            }
        }

        private void query_recent_plays (HistorySummary summary) {
            Sqlite.Statement? stmt = prepare (
                "SELECT id, uri, title, artist, album, album_artist, individual_artists_json, " +
                "duration_ms, listened_ms, started_at, ended_at FROM plays " +
                "ORDER BY started_at DESC, id DESC LIMIT 8");
            if (stmt == null)
                return;
            while (((!) stmt).step () == Sqlite.ROW) {
                var record = new ListenRecord ();
                record.id = ((!) stmt).column_int64 (0);
                record.uri = column_string ((!) stmt, 1);
                record.title = column_string ((!) stmt, 2);
                record.artist = column_string ((!) stmt, 3);
                record.album = column_string ((!) stmt, 4);
                record.album_artist = column_string ((!) stmt, 5);
                record.individual_artists = decode_string_array (column_string ((!) stmt, 6));
                record.duration_ms = ((!) stmt).column_int64 (7);
                record.listened_ms = ((!) stmt).column_int64 (8);
                record.started_at = ((!) stmt).column_int64 (9);
                record.ended_at = ((!) stmt).column_int64 (10);
                summary.recent_plays.add (record);
            }
        }

        private void compute_trends_and_breakdown (HistorySummary summary, StatsPeriod period,
                                                   int64 now_unix, int64 from_unix, bool filtered,
                                                   DateTime from_dt, DateTime today_dt) {
            summary.hourly_plays = new int64[24];
            summary.weekday_plays = new int64[7];

            //  Fetch timestamps in range once; personal history scale is small.
            var timestamps = new GenericArray<TimeStamp> ();
            string where = filtered ? "p.started_at >= ?" : "1=1";
            Sqlite.Statement? stmt = prepare ("SELECT p.started_at FROM plays p WHERE " + where);
            if (stmt != null) {
                if (filtered)
                    ((!) stmt).bind_int64 (1, from_unix);
                while (((!) stmt).step () == Sqlite.ROW)
                    timestamps.add (new TimeStamp (((!) stmt).column_int64 (0)));
            }

            for (uint _ti = 0; _ti < timestamps.length; _ti++) {
                int64 ts = timestamps[_ti].value;
                var dt = new DateTime.from_unix_local (ts);
                int hour = dt.get_hour ();
                if (hour >= 0 && hour < 24)
                    summary.hourly_plays[hour] += 1;
                int weekday = dt.get_day_of_week () - 1; // GLib 1=Monday..7=Sunday
                if (weekday >= 0 && weekday < 7)
                    summary.weekday_plays[weekday] += 1;
            }

            int peak_hour = -1;
            int64 peak_count = 0;
            for (var i = 0; i < 24; i++) {
                if (summary.hourly_plays[i] > peak_count) {
                    peak_count = summary.hourly_plays[i];
                    peak_hour = i;
                }
            }
            summary.peak_hour_label = peak_hour >= 0
                ? "%02d:00".printf (peak_hour) : "";

            if (period == StatsPeriod.WEEK) {
                build_daily_trend (summary, timestamps, from_dt, 7);
            } else if (period == StatsPeriod.MONTH) {
                build_daily_trend (summary, timestamps, from_dt, 30);
            } else if (period == StatsPeriod.QUARTER) {
                build_weekly_trend (summary, timestamps, from_dt, 13, today_dt);
            } else if (period == StatsPeriod.YEAR) {
                build_monthly_rolling_trend (summary, timestamps, from_dt, today_dt);
            } else {
                build_all_trend (summary, timestamps, today_dt);
            }
        }

        private void build_daily_trend (HistorySummary summary, GenericArray<TimeStamp> timestamps,
                                        DateTime start_dt, int buckets) {
            var counts = new int64[buckets];
            var starts = new int64[buckets];
            for (var i = 0; i < buckets; i++) {
                starts[i] = start_dt.add_days (i).to_unix ();
            }
            for (uint _ti = 0; _ti < timestamps.length; _ti++) {
                int64 ts = timestamps[_ti].value;
                int index = 0;
                for (var i = buckets - 1; i >= 0; i--) {
                    if (ts >= starts[i]) {
                        index = i;
                        break;
                    }
                }
                counts[index] += 1;
            }
            summary.trend_buckets = counts;
            var labels = new string[buckets];
            var tooltips = new string[buckets];
            for (var i = 0; i < buckets; i++) {
                var day = start_dt.add_days (i);
                labels[i] = day.format ("%m-%d");
                tooltips[i] = _("%s: %lld plays").printf (day.format ("%Y-%m-%d"), (long) counts[i]);
            }
            summary.trend_labels = labels;
            summary.trend_tooltips = tooltips;
        }

        private void build_weekly_trend (HistorySummary summary, GenericArray<TimeStamp> timestamps,
                                         DateTime start_dt, int buckets, DateTime today_dt) {
            var counts = new int64[buckets];
            var starts = new int64[buckets];
            for (var i = 0; i < buckets; i++) {
                starts[i] = start_dt.add_days (i * 7).to_unix ();
            }
            int64 today_end_unix = new DateTime.local (today_dt.get_year (),
                today_dt.get_month (), today_dt.get_day_of_month (), 23, 59, 59).to_unix ();
            for (uint _ti = 0; _ti < timestamps.length; _ti++) {
                int64 ts = timestamps[_ti].value;
                int index = 0;
                for (var i = buckets - 1; i >= 0; i--) {
                    if (ts >= starts[i]) {
                        index = i;
                        break;
                    }
                }
                counts[index] += 1;
            }
            summary.trend_buckets = counts;
            var labels = new string[buckets];
            var tooltips = new string[buckets];
            for (var i = 0; i < buckets; i++) {
                var a = start_dt.add_days (i * 7);
                var b_end = start_dt.add_days (i * 7 + 7).add_seconds (-1);
                if (b_end.to_unix () > today_end_unix) {
                    b_end = new DateTime.local (today_dt.get_year (),
                        today_dt.get_month (), today_dt.get_day_of_month (), 23, 59, 59);
                }
                labels[i] = a.format ("%m-%d");
                tooltips[i] = _("%s – %s: %lld plays").printf (
                    a.format ("%Y-%m-%d"), b_end.format ("%Y-%m-%d"), (long) counts[i]);
            }
            summary.trend_labels = labels;
            summary.trend_tooltips = tooltips;
        }

        private void build_monthly_rolling_trend (HistorySummary summary, GenericArray<TimeStamp> timestamps,
                                                  DateTime from_dt, DateTime today_dt) {
            //  YEAR covers 365 local days and can span 13 calendar months.
            //  Build a bucket for every real calendar month from the window
            //  start month through today's month; never clamp older rows into
            //  the first bucket.
            var first = new DateTime.local (from_dt.get_year (), from_dt.get_month (), 1, 0, 0, 0);
            int first_ym = first.get_year () * 12 + (first.get_month () - 1);
            int today_ym = today_dt.get_year () * 12 + (today_dt.get_month () - 1);
            int buckets = today_ym - first_ym + 1;
            if (buckets < 1)
                buckets = 1;
            var starts = new int64[buckets];
            var ends = new int64[buckets];
            int64 today_end_exclusive = new DateTime.local (today_dt.get_year (),
                today_dt.get_month (), today_dt.get_day_of_month (), 0, 0, 0).add_days (1).to_unix ();
            for (var i = 0; i < buckets; i++) {
                var m = first.add_months (i);
                starts[i] = m.to_unix ();
                ends[i] = m.add_months (1).to_unix ();
            }
            if (ends[buckets - 1] > today_end_exclusive)
                ends[buckets - 1] = today_end_exclusive;

            var counts = new int64[buckets];
            for (uint _ti = 0; _ti < timestamps.length; _ti++) {
                int64 ts = timestamps[_ti].value;
                var dt = new DateTime.from_unix_local (ts);
                int ym = dt.get_year () * 12 + (dt.get_month () - 1);
                int index = ym - first_ym;
                if (index < 0 || index >= buckets)
                    continue;
                if (ts >= starts[index] && ts < ends[index])
                    counts[index] += 1;
            }
            summary.trend_buckets = counts;
            var labels = new string[buckets];
            var tooltips = new string[buckets];
            for (var i = 0; i < buckets; i++) {
                var m = first.add_months (i);
                labels[i] = m.format ("%Y-%m");
                tooltips[i] = _("%s: %lld plays").printf (m.format ("%Y-%m"), (long) counts[i]);
            }
            summary.trend_labels = labels;
            summary.trend_tooltips = tooltips;
        }

        private void build_all_trend (HistorySummary summary, GenericArray<TimeStamp> timestamps, DateTime today_dt) {
            if (timestamps.length == 0) {
                summary.trend_buckets = new int64[0];
                summary.trend_labels = new string[0];
                summary.trend_tooltips = new string[0];
                return;
            }
            int64 earliest = timestamps[0].value;
            for (uint i = 1; i < timestamps.length; i++) {
                if (timestamps[i].value < earliest)
                    earliest = timestamps[i].value;
            }
            var first_dt = new DateTime.from_unix_local (earliest);
            var first_month = new DateTime.local (first_dt.get_year (), first_dt.get_month (), 1, 0, 0, 0);
            int first_ym = first_month.get_year () * 12 + (first_month.get_month () - 1);
            int today_ym = today_dt.get_year () * 12 + (today_dt.get_month () - 1);
            int months = today_ym - first_ym + 1;
            if (months <= 24) {
                if (months < 1)
                    months = 1;
                var counts = new int64[months];
                for (uint _ti = 0; _ti < timestamps.length; _ti++) {
                int64 ts = timestamps[_ti].value;
                    var dt = new DateTime.from_unix_local (ts);
                    int ym = dt.get_year () * 12 + (dt.get_month () - 1);
                    int index = ym - first_ym;
                    if (index < 0)
                        index = 0;
                    if (index >= months)
                        index = months - 1;
                    counts[index] += 1;
                }
                summary.trend_buckets = counts;
                var labels = new string[months];
                var tooltips = new string[months];
                for (var i = 0; i < months; i++) {
                    var m = first_month.add_months (i);
                    labels[i] = m.format ("%Y-%m");
                    tooltips[i] = _("%s: %lld plays").printf (m.format ("%Y-%m"), (long) counts[i]);
                }
                summary.trend_labels = labels;
                summary.trend_tooltips = tooltips;
            } else {
                int first_year = first_dt.get_year ();
                int last_year = today_dt.get_year ();
                int years = last_year - first_year + 1;
                if (years < 1)
                    years = 1;
                var counts = new int64[years];
                for (uint _ti = 0; _ti < timestamps.length; _ti++) {
                int64 ts = timestamps[_ti].value;
                    var dt = new DateTime.from_unix_local (ts);
                    int index = dt.get_year () - first_year;
                    if (index < 0)
                        index = 0;
                    if (index >= years)
                        index = years - 1;
                    counts[index] += 1;
                }
                summary.trend_buckets = counts;
                var labels = new string[years];
                var tooltips = new string[years];
                for (var i = 0; i < years; i++) {
                    labels[i] = "%d".printf (first_year + i);
                    tooltips[i] = _("%d: %lld plays").printf (first_year + i, (long) counts[i]);
                }
                summary.trend_labels = labels;
                summary.trend_tooltips = tooltips;
            }
        }

        private GenericArray<ScrobbleEntry> query_scrobbles (string sql, string service,
                                                              int64 now_unix, uint limit, bool due) {
            var result = new GenericArray<ScrobbleEntry> ();
            Sqlite.Statement? stmt = prepare (sql);
            if (stmt == null)
                return result;
            if (due) {
                bind_text ((!) stmt, 1, service);
                ((!) stmt).bind_int64 (2, now_unix);
                ((!) stmt).bind_int64 (3, (int64) limit);
            } else {
                bind_text ((!) stmt, 1, service);
                ((!) stmt).bind_int64 (2, (int64) limit);
            }
            while (((!) stmt).step () == Sqlite.ROW) {
                var entry = new ScrobbleEntry ();
                entry.id = ((!) stmt).column_int64 (0);
                entry.service = column_string ((!) stmt, 1);
                entry.session_key = column_string ((!) stmt, 2);
                entry.artist = column_string ((!) stmt, 3);
                entry.track = column_string ((!) stmt, 4);
                entry.album = column_string ((!) stmt, 5);
                entry.album_artist = column_string ((!) stmt, 6);
                entry.duration_s = ((!) stmt).column_int64 (7);
                entry.timestamp = ((!) stmt).column_int64 (8);
                entry.attempts = ((!) stmt).column_int64 (9);
                entry.next_retry_at = ((!) stmt).column_int64 (10);
                entry.last_error = column_string ((!) stmt, 11);
                entry.created_at = ((!) stmt).column_int64 (12);
                result.add (entry);
            }
            return result;
        }

        private static string normalize_service (string service) {
            string svc = service.strip ();
            if (svc.length == 0)
                return SERVICE_LASTFM;
            return svc;
        }

        private bool create_base_tables () {
            return exec_sql (
                "CREATE TABLE IF NOT EXISTS plays (" +
                "id INTEGER PRIMARY KEY AUTOINCREMENT, " +
                "session_key TEXT NOT NULL UNIQUE, " +
                "uri TEXT NOT NULL DEFAULT '', " +
                "title TEXT NOT NULL DEFAULT '', " +
                "artist TEXT NOT NULL DEFAULT '', " +
                "album TEXT NOT NULL DEFAULT '', " +
                "album_artist TEXT NOT NULL DEFAULT '', " +
                "individual_artists_json TEXT NOT NULL DEFAULT '[]', " +
                "duration_ms INTEGER NOT NULL DEFAULT 0, " +
                "listened_ms INTEGER NOT NULL DEFAULT 0, " +
                "started_at INTEGER NOT NULL DEFAULT 0, " +
                "ended_at INTEGER NOT NULL DEFAULT 0, " +
                "created_at INTEGER NOT NULL DEFAULT 0);" +
                "CREATE INDEX IF NOT EXISTS idx_plays_started_at ON plays(started_at);" +
                "CREATE INDEX IF NOT EXISTS idx_plays_uri ON plays(uri);" +
                "CREATE TABLE IF NOT EXISTS play_artists (" +
                "play_id INTEGER NOT NULL, " +
                "artist TEXT NOT NULL, " +
                "PRIMARY KEY (play_id, artist));" +
                "CREATE INDEX IF NOT EXISTS idx_play_artists_artist ON play_artists(artist);" +
                "CREATE TABLE IF NOT EXISTS meta (" +
                "key TEXT PRIMARY KEY, " +
                "value TEXT NOT NULL DEFAULT '');");
        }

        private bool create_queue_v2_table (string table_name) {
            return exec_sql (
                "CREATE TABLE IF NOT EXISTS " + table_name + " (" +
                "id INTEGER PRIMARY KEY AUTOINCREMENT, " +
                "service TEXT NOT NULL DEFAULT 'lastfm', " +
                "session_key TEXT NOT NULL, " +
                "artist TEXT NOT NULL DEFAULT '', " +
                "track TEXT NOT NULL DEFAULT '', " +
                "album TEXT NOT NULL DEFAULT '', " +
                "album_artist TEXT NOT NULL DEFAULT '', " +
                "duration_s INTEGER NOT NULL DEFAULT 0, " +
                "timestamp INTEGER NOT NULL DEFAULT 0, " +
                "attempts INTEGER NOT NULL DEFAULT 0, " +
                "next_retry_at INTEGER NOT NULL DEFAULT 0, " +
                "last_error TEXT NOT NULL DEFAULT '', " +
                "created_at INTEGER NOT NULL DEFAULT 0, " +
                "UNIQUE(service, session_key));");
        }

        private bool create_queue_indexes () {
            return exec_sql (
                "CREATE INDEX IF NOT EXISTS idx_scrobble_queue_retry " +
                "ON scrobble_queue(next_retry_at, id);" +
                "CREATE INDEX IF NOT EXISTS idx_scrobble_queue_service_retry " +
                "ON scrobble_queue(service, next_retry_at, id);");
        }

        private bool migrate () {
            int version = (int) query_scalar ("PRAGMA user_version");
            if (version < 1) {
                if (!exec_sql ("BEGIN IMMEDIATE;"))
                    return false;
                if (!create_base_tables () ||
                        !create_queue_v2_table ("scrobble_queue") ||
                        !create_queue_indexes ()) {
                    exec_sql ("ROLLBACK;");
                    return false;
                }
                if (!exec_sql ("PRAGMA user_version = " + SCHEMA_VERSION.to_string () + ";") ||
                        !exec_sql ("COMMIT;")) {
                    exec_sql ("ROLLBACK;");
                    return false;
                }
                return true;
            }
            if (version == 1) {
                //  v1 -> v2: add service column and change UNIQUE(session_key)
                //  to UNIQUE(service, session_key); preserve all old rows as
                //  Last.fm entries.
                if (!exec_sql ("BEGIN IMMEDIATE;"))
                    return false;
                if (!create_base_tables ()) {
                    exec_sql ("ROLLBACK;");
                    return false;
                }
                //  If the v1 table is somehow absent, create the v2 table.
                bool has_old = query_scalar (
                    "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'scrobble_queue'") > 0;
                if (has_old) {
                    if (!create_queue_v2_table ("scrobble_queue_v2") ||
                            !exec_sql (
                                "INSERT INTO scrobble_queue_v2 " +
                                "(id, service, session_key, artist, track, album, album_artist, " +
                                "duration_s, timestamp, attempts, next_retry_at, last_error, created_at) " +
                                "SELECT id, 'lastfm', session_key, artist, track, album, album_artist, " +
                                "duration_s, timestamp, attempts, next_retry_at, last_error, created_at " +
                                "FROM scrobble_queue;") ||
                            !exec_sql ("DROP TABLE scrobble_queue;") ||
                            !exec_sql ("ALTER TABLE scrobble_queue_v2 RENAME TO scrobble_queue;")) {
                        exec_sql ("ROLLBACK;");
                        return false;
                    }
                } else {
                    if (!create_queue_v2_table ("scrobble_queue")) {
                        exec_sql ("ROLLBACK;");
                        return false;
                    }
                }
                if (!create_queue_indexes ()) {
                    exec_sql ("ROLLBACK;");
                    return false;
                }
                if (!exec_sql ("PRAGMA user_version = " + SCHEMA_VERSION.to_string () + ";") ||
                        !exec_sql ("COMMIT;")) {
                    exec_sql ("ROLLBACK;");
                    return false;
                }
            }
            return true;
        }

        private int64 find_play_id (string session_key) {
            if (!_opened || _db == null)
                return 0;
            Sqlite.Statement? stmt = prepare ("SELECT id FROM plays WHERE session_key = ?");
            if (stmt == null)
                return 0;
            bind_text ((!) stmt, 1, session_key);
            if (((!) stmt).step () == Sqlite.ROW)
                return ((!) stmt).column_int64 (0);
            return 0;
        }

        private int64 find_scrobble_id_for_service (string service, string session_key) {
            if (!_opened || _db == null)
                return 0;
            Sqlite.Statement? stmt = prepare (
                "SELECT id FROM scrobble_queue WHERE service = ? AND session_key = ?");
            if (stmt == null)
                return 0;
            bind_text ((!) stmt, 1, normalize_service (service));
            bind_text ((!) stmt, 2, session_key);
            if (((!) stmt).step () == Sqlite.ROW)
                return ((!) stmt).column_int64 (0);
            return 0;
        }

        private int64 query_scalar (string sql) {
            if (!_opened || _db == null)
                return 0;
            Sqlite.Statement? stmt = prepare (sql);
            if (stmt == null)
                return 0;
            if (((!) stmt).step () == Sqlite.ROW) {
                if (((!) stmt).column_type (0) == Sqlite.NULL)
                    return 0;
                return ((!) stmt).column_int64 (0);
            }
            return 0;
        }

        private bool exec_sql (string sql) {
            if (_db == null)
                return false;
            string? errmsg = null;
            int rc = ((!) _db).exec (sql, null, out errmsg);
            if (rc != Sqlite.OK) {
                warning ("StatsStore: SQL failed (%d): %s\n", rc, errmsg ?? "");
                return false;
            }
            return true;
        }

        private Sqlite.Statement? prepare (string sql) {
            if (_db == null)
                return null;
            Sqlite.Statement stmt;
            int rc = ((!) _db).prepare_v2 (sql, -1, out stmt);
            if (rc != Sqlite.OK)
                return null;
            return stmt;
        }

        private static void bind_text (Sqlite.Statement stmt, int index, string value) {
            stmt.bind_text (index, value.dup (), -1, GLib.g_free);
        }

        private static string column_string (Sqlite.Statement stmt, int column) {
            if (stmt.column_type (column) == Sqlite.NULL)
                return "";
            unowned string? text = stmt.column_text (column);
            return text != null ? ((!) text).dup () : "";
        }

        private static string[] normalized_artists (ListenRecord record) {
            var seen = new GenericSet<string> (str_hash, str_equal);
            var list = new GenericArray<string> ();
            for (var i = 0; i < record.individual_artists.length; i++) {
                string name = record.individual_artists[i].strip ();
                if (name.length > 0 && !seen.contains (name)) {
                    seen.add (name);
                    list.add (name);
                }
            }
            if (list.length == 0) {
                string fallback = (record.artist).strip ();
                if (fallback.length > 0 && !seen.contains (fallback)) {
                    seen.add (fallback);
                    list.add (fallback);
                }
            }
            var result = new string[list.length];
            for (var i = 0; i < list.length; i++)
                result[i] = list[i];
            return result;
        }

        private static string encode_string_array (string[] values) {
            var builder = new Json.Builder ();
            builder.begin_array ();
            for (var i = 0; i < values.length; i++)
                builder.add_string_value (values[i]);
            builder.end_array ();
            var root = builder.get_root ();
            if (root == null)
                return "[]";
            var generator = new Json.Generator ();
            generator.set_root ((!) root);
            size_t length = 0;
            return generator.to_data (out length);
        }

        private static string[] decode_string_array (string json) {
            if (json.strip ().length == 0)
                return new string[0];
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (json);
                var node = parser.get_root ();
                if (node == null || ((!) node).get_node_type () != Json.NodeType.ARRAY)
                    return new string[0];
                var arr = ((!) node).get_array ();
                if (arr == null)
                    return new string[0];
                var array = (!) arr;
                uint count = array.get_length ();
                var result = new string[count];
                for (uint i = 0; i < count; i++) {
                    var element = array.get_element (i);
                    if (element.get_node_type () == Json.NodeType.VALUE)
                        result[i] = element.get_string () ?? "";
                    else
                        result[i] = "";
                }
                return result;
            } catch (Error e) {
                return new string[0];
            }
        }

        private static int64 current_unix () {
            return new DateTime.now_utc ().to_unix ();
        }
    }
}
