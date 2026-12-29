namespace G4 {

    //  Shared data types for local listening history, statistics and scrobbling.
    //  Keep this file free of Gtk/Gst/Application dependencies so it can be
    //  compiled into the unit test binary as well as the main application.

    public enum StatsPeriod {
        WEEK,       // last 7 local calendar days including today
        MONTH,      // last 30 local calendar days including today
        QUARTER,    // last 90 local calendar days including today
        YEAR,       // last 365 local calendar days including today
        ALL         // all recorded history
    }


    //  Small pure helper for request/token generation guards. A stale async
    //  completion can compare its captured generation against the current one
    //  without touching shared UI/authentication state.
    public class AuthGeneration : Object {
        public static uint advance (uint current) {
            uint next = current + 1;
            if (next == 0)
                next = 1;
            return next;
        }

        public static bool is_current (uint captured, uint current) {
            return captured == current;
        }
    }

    public class ListenRecord : Object {
        public int64 id = 0;
        public string uri = "";
        public string title = "";
        public string artist = "";           // raw artist tag
        public string album = "";
        public string album_artist = "";
        public string[] individual_artists = new string[0]; // get_individual_artists() snapshot
        public int64 duration_ms = 0;
        public int64 listened_ms = 0;
        public int64 started_at = 0;         // Unix UTC seconds, session start
        public int64 ended_at = 0;           // Unix UTC seconds, last update/finalize
    }

    public class RankItem : Object {
        public string key = "";              // uri for tracks; album key for albums; individual artist for artists
        public string title = "";            // track title / album title / artist name
        public string subtitle = "";         // track: artist · album; album: album_artist; artist: ""
        public string uri = "";              // representative track uri (cover lookup / track playback)
        public string album = "";            // representative album title (album navigation)
        public string album_artist = "";     // representative album artist (album navigation)
        public string artist = "";           // representative individual/raw artist (artist navigation)
        public int64 plays = 0;
        public int64 listened_ms = 0;
    }

    public class HistorySummary : Object {
        public int64 total_plays = 0;
        public int64 total_listened_ms = 0;
        public int64 active_days = 0;
        public double avg_plays_per_active_day = 0.0;
        public int64 distinct_artists = 0;
        public int64 distinct_albums = 0;
        public GenericArray<RankItem> top_tracks = new GenericArray<RankItem> ();
        public GenericArray<RankItem> top_albums = new GenericArray<RankItem> ();
        public GenericArray<RankItem> top_artists = new GenericArray<RankItem> ();
        public GenericArray<ListenRecord> recent_plays = new GenericArray<ListenRecord> (); // latest 8 overall, not period-limited
        public int64[] trend_buckets = new int64[0];
        public string[] trend_labels = new string[0];    // axis label (sparse labels chosen by UI or full labels)
        public string[] trend_tooltips = new string[0];  // hover tooltip per bar
        public int64[] hourly_plays = new int64[24];     // index 0..23 local hour
        public int64[] weekday_plays = new int64[7];     // index 0=Monday .. 6=Sunday
        public string date_range_label = "";             // human readable range description
        public string peak_hour_label = "";              // e.g. "21:00" or "" when empty
    }
}
