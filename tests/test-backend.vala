using GLib;
using G4;

//  Backend unit tests (GLib GTest). No Gtk/Gst/Application dependency.

private int _temp_seq = 0;

private string temp_dir (string name) {
    int64 stamp = get_monotonic_time ();
    _temp_seq++;
    string root = "/tmp/opencode/neiro-backend-tests";
    DirUtils.create_with_parents (root, 0700);
    string path = @"$root/$name-$stamp-$(_temp_seq)";
    DirUtils.create_with_parents (path, 0700);
    return path;
}

private TrackInfo make_track (string uri, string title = "Title", string artist = "Artist",
                              string album = "Album", string album_artist = "Album Artist") {
    var t = new TrackInfo ();
    t.uri = uri;
    t.title = title;
    t.artist = artist;
    t.album = album;
    t.album_artist = album_artist;
    t.individual_artists = new string[] { artist };
    return t;
}

private ListenRecord make_record (string uri, string title, string artist, string album,
                                  string album_artist, string[] artists, int64 duration_ms,
                                  int64 listened_ms, int64 started_at) {
    var r = new ListenRecord ();
    r.uri = uri;
    r.title = title;
    r.artist = artist;
    r.album = album;
    r.album_artist = album_artist;
    r.individual_artists = artists;
    r.duration_ms = duration_ms;
    r.listened_ms = listened_ms;
    r.started_at = started_at;
    r.ended_at = started_at + listened_ms / 1000;
    return r;
}

private class LongValue : Object {
    public int64 value;
    public LongValue (int64 v) { value = v; }
}

private class TrackerCapture : Object {
    public GenericArray<string> started_keys = new GenericArray<string> ();
    public GenericArray<LongValue> started_at = new GenericArray<LongValue> ();
    public GenericArray<ListenRecord> validated = new GenericArray<ListenRecord> ();
    public GenericArray<ListenRecord> updated = new GenericArray<ListenRecord> ();
    public GenericArray<ListenRecord> settled = new GenericArray<ListenRecord> ();
    public GenericArray<string> settled_keys = new GenericArray<string> ();
    public int metadata_updates = 0;

    public TrackerCapture (PlaybackTracker tracker) {
        tracker.track_started.connect ((key, track, at) => {
            started_keys.add (key);
            started_at.add (new LongValue (at));
        });
        tracker.track_metadata_updated.connect ((key, track) => {
            metadata_updates++;
        });
        tracker.play_validated.connect ((key, record) => {
            validated.add (record);
        });
        tracker.play_updated.connect ((key, record) => {
            updated.add (record);
        });
        tracker.session_settled.connect ((key, record) => {
            settled_keys.add (key);
            settled.add (record);
        });
    }
}

private void feed_ticks (PlaybackTracker tracker, ref int64 mono, ref int64 wall_s,
                         ref int64 pos, int64 tick_ms, int ticks) {
    for (int i = 0; i < ticks; i++) {
        mono += tick_ms * 1000;
        wall_s += tick_ms / 1000;
        pos += tick_ms;
        tracker.update (true, pos, 0, mono, wall_s);
    }
}

private void test_thresholds () {
    assert (!PlaybackTracker.meets_play_threshold (30000, 30000));
    assert (!PlaybackTracker.meets_play_threshold (30000, 300000));
    assert (!PlaybackTracker.meets_play_threshold (30001, 15000));
    assert (PlaybackTracker.meets_play_threshold (30001, 15001));
    assert (!PlaybackTracker.meets_play_threshold (100000, 49999));
    assert (PlaybackTracker.meets_play_threshold (100000, 50000));
    assert (!PlaybackTracker.meets_play_threshold (600000, 239999));
    assert (PlaybackTracker.meets_play_threshold (600000, 240000));
    assert (PlaybackTracker.meets_play_threshold (1000000, 240000));
}

private void test_tracker_threshold_boundaries () {
    //  30000ms exact: never validates even if fully listened.
    var tracker = new PlaybackTracker ();
    var cap = new TrackerCapture (tracker);
    int64 mono = 0;
    int64 wall_s = 1700000000;
    int64 pos = 0;
    tracker.set_track (make_track ("file:///a.mp3"), mono, wall_s, true, 0, 30000);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 30);
    assert (cap.validated.length == 0);
    assert (cap.settled.length == 0);
    assert (tracker.has_active_session);
    assert (tracker.active_record != null);
    assert (((!) tracker.active_record).listened_ms == 30000);
    tracker.on_track_ended (mono, wall_s);
    assert (cap.settled.length == 1);
    assert (cap.settled[0].listened_ms == 30000);
    assert (cap.validated.length == 0);

    //  30001ms: half is 15000.5ms, 15000 does not validate, 15001 does.
    tracker = new PlaybackTracker ();
    cap = new TrackerCapture (tracker);
    mono = 0;
    wall_s = 1700000000;
    pos = 0;
    tracker.set_track (make_track ("file:///b.mp3"), mono, wall_s, true, 0, 30001);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 15);
    assert (cap.validated.length == 0);
    mono += 1000;
    wall_s += 1;
    pos += 1;
    tracker.update (true, pos, 0, mono, wall_s);
    assert (cap.validated.length == 1);
    assert (cap.validated[0].listened_ms == 15001);
    assert (cap.validated[0].started_at == 1700000000);
    assert (cap.validated[0].duration_ms == 30001);
    //  Only validates once; continue playing updates listened.
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 5);
    assert (cap.validated.length == 1);
    assert (cap.updated.length > 0);
    assert (cap.updated[cap.updated.length - 1].listened_ms == 20001);
    tracker.on_track_ended (mono, wall_s);
    assert (cap.settled.length == 1);
    assert (cap.settled[0].listened_ms == 20001);

    //  Half duration vs 4 minute cap.
    tracker = new PlaybackTracker ();
    cap = new TrackerCapture (tracker);
    mono = 0;
    wall_s = 100;
    pos = 0;
    tracker.set_track (make_track ("file:///c.mp3"), mono, wall_s, true, 0, 600000);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 2000, 119); // 238000
    assert (cap.validated.length == 0);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 2000, 1); // 240000
    assert (cap.validated.length == 1);
    assert (cap.validated[0].listened_ms == 240000);
}

private void test_tracker_pause_seek () {
    var tracker = new PlaybackTracker ();
    var cap = new TrackerCapture (tracker);
    int64 mono = 0;
    int64 wall_s = 5000;
    int64 pos = 0;
    tracker.set_track (make_track ("file:///pause.mp3"), mono, wall_s, true, 0, 100000);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 10); // 10000
    //  Pause: long wall time must not count.
    tracker.update (false, pos, 0, mono + 5000000, wall_s + 5);
    assert (tracker.active_record != null);
    assert (((!) tracker.active_record).listened_ms == 10000);
    //  Paused updates with position changes count nothing.
    tracker.update (false, pos + 30000, 0, mono + 10000000, wall_s + 15);
    //  Resume: baseline reset, started_at untouched.
    tracker.update (true, pos, 0, mono + 20000000, wall_s + 25);
    assert (((!) tracker.active_record).listened_ms == 10000);
    assert (((!) tracker.active_record).started_at == 5000);
    mono += 20000000 + 1000000;
    wall_s += 26;
    pos += 1000;
    tracker.update (true, pos, 0, mono, wall_s);
    assert (((!) tracker.active_record).listened_ms == 11000);
    assert (((!) tracker.active_record).started_at == 5000);

    //  Seek forward jump (60s) does not add time.
    pos += 60000;
    mono += 1000000;
    wall_s += 1;
    tracker.update (true, pos, 0, mono, wall_s);
    assert (((!) tracker.active_record).listened_ms == 11000);
    //  Seek backward jump does not add time.
    pos = 1000;
    mono += 1000000;
    wall_s += 1;
    tracker.update (true, pos, 0, mono, wall_s);
    assert (((!) tracker.active_record).listened_ms == 11000);
    //  Normal progress after seek counts again.
    pos += 1000;
    mono += 1000000;
    wall_s += 1;
    tracker.update (true, pos, 0, mono, wall_s);
    assert (((!) tracker.active_record).listened_ms == 12000);
    //  Huge wall delta (system stall/sleep) is capped by position delta.
    pos += 1000;
    mono += 300000000; // 300s
    wall_s += 300;
    tracker.update (true, pos, 0, mono, wall_s);
    assert (((!) tracker.active_record).listened_ms == 13000);
    tracker.on_track_ended (mono, wall_s);
    assert (cap.settled.length == 1);
    assert (cap.settled[0].listened_ms == 13000);
    assert (cap.settled[0].started_at == 5000);
    assert (cap.validated.length == 0);
}

private void test_tracker_switch_loop_metadata () {
    //  Track switch before threshold: settled but not validated.
    var tracker = new PlaybackTracker ();
    var cap = new TrackerCapture (tracker);
    int64 mono = 0;
    int64 wall_s = 1000;
    int64 pos = 0;
    tracker.set_track (make_track ("file:///one.mp3"), mono, wall_s, true, 0, 100000);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 10);
    assert (cap.validated.length == 0);
    int64 mono2 = mono;
    int64 unix2 = wall_s;
    tracker.set_track (make_track ("file:///two.mp3"), mono2, unix2, true, 0, 100000);
    assert (cap.settled.length == 1);
    assert (cap.settled[0].uri == "file:///one.mp3");
    assert (cap.settled[0].listened_ms == 10000);
    assert (cap.validated.length == 0);
    assert (cap.started_keys.length == 2);

    //  Single loop: each round gets a new started_at and session key.
    //  The same stream's duration must carry into the next round because
    //  GStreamer does not emit duration_changed again for a seek-to-zero loop.
    tracker = new PlaybackTracker ();
    cap = new TrackerCapture (tracker);
    mono = 0;
    wall_s = 2000;
    pos = 0;
    tracker.set_track (make_track ("file:///loop.mp3"), mono, wall_s, true, 0, 100000);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 50); // 50000 -> valid
    assert (cap.validated.length == 1);
    string first_key = cap.started_keys[0];
    int64 first_started = cap.started_at[0].value;
    tracker.on_track_ended (mono, wall_s);
    assert (cap.settled.length == 1);
    //  New round starts at position 0 while still playing.
    mono += 1000000;
    wall_s += 1;
    tracker.update (true, 0, 0, mono, wall_s);
    assert (cap.started_keys.length == 2);
    string second_key = cap.started_keys[1];
    int64 second_started = cap.started_at[1].value;
    assert (first_key != second_key);
    assert (second_started > first_started);
    pos = 0;
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 50);
    assert (cap.validated.length == 2);
    assert (cap.validated[1].started_at == second_started);
    tracker.on_track_ended (mono, wall_s);
    assert (cap.settled.length == 2);

    //  Same-URI metadata update must not reset timing or started_at.
    tracker = new PlaybackTracker ();
    cap = new TrackerCapture (tracker);
    mono = 0;
    wall_s = 3000;
    pos = 0;
    tracker.set_track (make_track ("file:///meta.mp3", "Old", "", "", ""), mono, wall_s, true, 0, 100000);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 10); // 10000
    tracker.set_track (make_track ("file:///meta.mp3", "New", "Artist", "Album", "AA"),
        mono, wall_s, true, 100000, 0);
    assert (cap.started_keys.length == 1);
    assert (cap.metadata_updates == 1);
    assert (tracker.active_record != null);
    assert (((!) tracker.active_record).listened_ms == 10000);
    assert (((!) tracker.active_record).started_at == 3000);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 40); // total 50000 -> valid
    assert (cap.validated.length == 1);
    assert (cap.validated[0].title == "New");
    assert (cap.validated[0].artist == "Artist");
    assert (cap.validated[0].started_at == 3000);
    tracker.on_track_ended (mono, wall_s);
    assert (cap.settled[0].listened_ms == 50000);
}

private void test_tracker_duration_freshness () {
    //  New URI starts with duration 0; a stale duration is not inherited.
    var tracker = new PlaybackTracker ();
    var cap = new TrackerCapture (tracker);
    int64 mono = 0;
    int64 wall_s = 4000;
    int64 pos = 0;
    tracker.set_track (make_track ("file:///d1.mp3"), mono, wall_s, true, 0, 100000);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 10);
    tracker.on_track_ended (mono, wall_s);
    tracker.set_track (make_track ("file:///d2.mp3"), mono, wall_s, true, 0, 0);
    pos = 0;
    assert (tracker.active_record != null);
    assert (((!) tracker.active_record).duration_ms == 0);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 20); // listened 20000, no duration
    assert (cap.validated.length == 0);
    tracker.on_duration (40000);
    assert (cap.validated.length == 1);
    assert (cap.validated[0].duration_ms == 40000);
    assert (cap.validated[0].listened_ms == 20000);
}


private void test_tracker_stall_and_rounds () {
    //  Main-loop stall: wall=3000ms and position advances 3000ms -> count it.
    var tracker = new PlaybackTracker ();
    var cap = new TrackerCapture (tracker);
    int64 mono = 0;
    int64 wall_s = 1700000000;
    int64 pos = 0;
    tracker.set_track (make_track ("file:///stall.mp3"), mono, wall_s, true, 0, 120000);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 10);
    assert (((!) tracker.active_record).listened_ms == 10000);
    mono += 3000000;
    wall_s += 3;
    pos += 3000;
    tracker.update (true, pos, 0, mono, wall_s);
    assert (((!) tracker.active_record).listened_ms == 13000);
    //  Forward seek +30s while only 100ms of wall time passed: do not count.
    pos += 30000;
    mono += 100000;
    tracker.update (true, pos, 0, mono, wall_s);
    assert (((!) tracker.active_record).listened_ms == 13000);
    //  Backward seek: do not add time.
    pos = 1000;
    mono += 100000;
    tracker.update (true, pos, 0, mono, wall_s);
    assert (((!) tracker.active_record).listened_ms == 13000);
    //  Normal progress after the seek counts again.
    pos += 1000;
    mono += 1000000;
    wall_s += 1;
    tracker.update (true, pos, 0, mono, wall_s);
    assert (((!) tracker.active_record).listened_ms == 14000);

    //  track_ended: first position sample at 2500ms still starts a new round.
    tracker = new PlaybackTracker ();
    cap = new TrackerCapture (tracker);
    mono = 0;
    wall_s = 2000000000;
    pos = 0;
    tracker.set_track (make_track ("file:///round.mp3"), mono, wall_s, true, 0, 100000);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 10);
    tracker.on_track_ended (mono, wall_s);
    assert (cap.settled.length == 1);
    assert (tracker.awaiting_new_round);
    mono += 1000000;
    wall_s += 1;
    tracker.update (true, 2500, 0, mono, wall_s);
    assert (cap.started_keys.length == 2);
    assert (tracker.active_record != null);
    assert (((!) tracker.active_record).listened_ms == 0);
    assert (((!) tracker.active_record).started_at == wall_s);
    assert (!tracker.awaiting_new_round);
    //  Next tick advances from the 2500ms baseline.
    mono += 1000000;
    wall_s += 1;
    tracker.update (true, 3500, 0, mono, wall_s);
    assert (((!) tracker.active_record).listened_ms == 1000);

    //  track_ended -> paused at 5000ms -> resume at 5000ms starts a new round.
    tracker = new PlaybackTracker ();
    cap = new TrackerCapture (tracker);
    mono = 0;
    wall_s = 2100000000;
    pos = 0;
    tracker.set_track (make_track ("file:///resume.mp3"), mono, wall_s, true, 0, 100000);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 10);
    tracker.on_track_ended (mono, wall_s);
    mono += 1000000;
    wall_s += 1;
    tracker.update (false, 5000, 0, mono, wall_s);
    assert (cap.started_keys.length == 1);
    assert (tracker.awaiting_new_round);
    assert (cap.validated.length == 0);
    mono += 1000000;
    wall_s += 1;
    tracker.update (true, 5000, 0, mono, wall_s);
    assert (cap.started_keys.length == 2);
    assert (((!) tracker.active_record).listened_ms == 0);
    assert (((!) tracker.active_record).started_at == wall_s);

    //  Three continuous single-track loop rounds each record one session.
    tracker = new PlaybackTracker ();
    cap = new TrackerCapture (tracker);
    mono = 0;
    wall_s = 2200000000;
    pos = 0;
    tracker.set_track (make_track ("file:///loop3.mp3"), mono, wall_s, true, 0, 60000);
    for (int round = 0; round < 3; round++) {
        if (round > 0) {
            mono += 1000000;
            wall_s += 1;
            //  Deliberately not near zero: any playing sample starts the round.
            tracker.update (true, 1200 + round * 100, 0, mono, wall_s);
        }
        assert (cap.started_keys.length == round + 1);
        int64 local_pos = round == 0 ? 0 : (int64) (1200 + round * 100);
        feed_ticks (tracker, ref mono, ref wall_s, ref local_pos, 1000, 40);
        assert (cap.validated.length == round + 1);
        tracker.on_track_ended (mono, wall_s);
        assert (cap.settled.length == round + 1);
        assert (cap.settled[round].listened_ms == 40000);
    }
}

private void test_tracker_no_replay_eos () {
    //  EOS without replay: the player briefly stays PLAYING and emits
    //  position frames at the end position. No ghost session may start.
    var tracker = new PlaybackTracker ();
    var cap = new TrackerCapture (tracker);
    int64 mono = 0;
    int64 wall_s = 2300000000;
    int64 pos = 0;
    tracker.set_track (make_track ("file:///ghost.mp3"), mono, wall_s, true, 0, 180000);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 180); // pos=180000
    assert (cap.validated.length == 1);
    tracker.on_track_ended (mono, wall_s);
    assert (cap.settled.length == 1);
    assert (tracker.awaiting_new_round);
    mono += 1000000;
    wall_s += 1;
    tracker.update (true, 180000, 0, mono, wall_s);
    mono += 1000000;
    wall_s += 1;
    tracker.update (true, 180100, 0, mono, wall_s);
    assert (cap.started_keys.length == 1);
    assert (cap.settled.length == 1);
    assert (tracker.awaiting_new_round);
    assert (!tracker.has_active_session);

    //  ended_pos=180000 then first replay sample at 2500ms -> new session.
    tracker.on_track_ended (mono, wall_s); // keep awaiting with ended_pos intact
    mono += 1000000;
    wall_s += 1;
    tracker.update (true, 2500, 0, mono, wall_s);
    assert (cap.started_keys.length == 2);
    assert (cap.started_keys[1] != cap.started_keys[0]);
    assert (tracker.has_active_session);
    assert (!tracker.awaiting_new_round);
    assert (((!) tracker.active_record).listened_ms == 0);
    assert (((!) tracker.active_record).started_at == wall_s);

    //  Pause after track_ended, then resume at 5000ms -> new session.
    tracker = new PlaybackTracker ();
    cap = new TrackerCapture (tracker);
    mono = 0;
    wall_s = 2400000000;
    pos = 0;
    tracker.set_track (make_track ("file:///pause-resume.mp3"), mono, wall_s, true, 0, 180000);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 180);
    tracker.on_track_ended (mono, wall_s);
    assert (tracker.awaiting_new_round);
    mono += 1000000;
    wall_s += 1;
    tracker.update (false, 5000, 0, mono, wall_s);
    assert (cap.started_keys.length == 1);
    assert (tracker.awaiting_new_round);
    mono += 1000000;
    wall_s += 1;
    tracker.update (true, 5000, 0, mono, wall_s);
    assert (cap.started_keys.length == 2);
    assert (((!) tracker.active_record).listened_ms == 0);

    //  Same URI, two loop rounds: each round counted once; after the second
    //  EOS a non-replaying end frame must not add a third session.
    tracker = new PlaybackTracker ();
    cap = new TrackerCapture (tracker);
    mono = 0;
    wall_s = 2500000000;
    pos = 0;
    tracker.set_track (make_track ("file:///same-uri.mp3"), mono, wall_s, true, 0, 60000);
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 40);
    assert (cap.validated.length == 1);
    tracker.on_track_ended (mono, wall_s);
    assert (cap.settled.length == 1);
    mono += 1000000;
    wall_s += 1;
    tracker.update (true, 1200, 0, mono, wall_s);
    assert (cap.started_keys.length == 2);
    pos = 1200;
    feed_ticks (tracker, ref mono, ref wall_s, ref pos, 1000, 40);
    assert (cap.validated.length == 2);
    tracker.on_track_ended (mono, wall_s);
    assert (cap.settled.length == 2);
    assert (cap.settled[0].uri == "file:///same-uri.mp3");
    assert (cap.settled[1].uri == "file:///same-uri.mp3");
    assert (cap.settled[0].listened_ms == 40000);
    assert (cap.settled[1].listened_ms == 40000);
    assert (cap.settled[0].started_at != cap.settled[1].started_at);
    assert (cap.settled_keys[0] != cap.settled_keys[1]);
    mono += 1000000;
    wall_s += 1;
    tracker.update (true, 41200, 0, mono, wall_s);
    assert (cap.started_keys.length == 2);
    assert (cap.settled.length == 2);
}

private void test_store_calendar_edges () {
    string dir = temp_dir ("store-calendar");
    string path = dir + "/stats.db";
    var store = new StatsStore.with_path (path);
    assert (store.open ());
    int64 now = fixed_day (0, 12, 0).to_unix ();
    //  YEAR window starts 2025-12-31 local midnight for 2026-12-30.
    insert_simple_play (store, "dec31", "file:///dec31", "A", "Al", "A",
        new DateTime.local (2025, 12, 31, 12, 0, 0).to_unix ());
    insert_simple_play (store, "jan1", "file:///jan1", "A", "Al", "A",
        new DateTime.local (2026, 1, 1, 12, 0, 0).to_unix ());
    insert_simple_play (store, "jun", "file:///jun", "A", "Al", "A",
        new DateTime.local (2026, 6, 15, 12, 0, 0).to_unix ());
    insert_simple_play (store, "dec30", "file:///dec30", "A", "Al", "A",
        fixed_day (0, 12, 0).to_unix ());
    //  Outside the 365-day YEAR window.
    insert_simple_play (store, "dec15", "file:///dec15", "A", "Al", "A",
        new DateTime.local (2025, 12, 15, 12, 0, 0).to_unix ());

    var year = store.query_summary (StatsPeriod.YEAR, now);
    assert (year.total_plays == 4);
    assert (year.trend_buckets.length == 13);
    assert (year.trend_labels[0] == "2025-12");
    assert (year.trend_labels[1] == "2026-01");
    assert (year.trend_labels[12] == "2026-12");
    assert (year.trend_buckets[0] == 1);   // 2025-12-31 stays in Dec
    assert (year.trend_buckets[1] == 1);   // only 2026-01-01
    assert (year.trend_buckets[6] == 1);   // 2026-06
    assert (year.trend_buckets[12] == 1);  // 2026-12-30
    int64 total = 0;
    for (int i = 0; i < year.trend_buckets.length; i++)
        total += year.trend_buckets[i];
    assert (total == 4);

    //  QUARTER's final weekly bucket ends at today's local end, not tomorrow.
    var quarter = store.query_summary (StatsPeriod.QUARTER, now);
    assert (quarter.trend_buckets.length == 13);
    assert (quarter.trend_tooltips[12].contains ("2026-12-30"));
    assert (!quarter.trend_tooltips[12].contains ("2026-12-31"));
    assert (!quarter.trend_tooltips[12].contains ("2027-01-01"));
    store.close ();
}

private void test_auth_generation_helper () {
    uint g = 0;
    uint g1 = AuthGeneration.advance (g);
    assert (g1 == 1);
    uint g2 = AuthGeneration.advance (g1);
    assert (g2 == 2);
    assert (AuthGeneration.is_current (g1, g1));
    assert (AuthGeneration.is_current (g2, g2));
    assert (!AuthGeneration.is_current (g1, g2));
    assert (!AuthGeneration.is_current (g2, g1));
}

//  --- StatsStore tests ------------------------------------------------

private DateTime fixed_day (int days_ago, int hour, int minute) {
    var base_dt = new DateTime.local (2026, 12, 30, hour, minute, 0);
    var d = base_dt.add_days (-days_ago);
    return new DateTime.local (d.get_year (), d.get_month (), d.get_day_of_month (), hour, minute, 0);
}

private void insert_simple_play (StatsStore store, string key, string uri, string artist,
                                 string album, string album_artist, int64 started) {
    var r = make_record (uri, "Title " + key, artist, album, album_artist,
        new string[] { artist }, 100000, 100000, started);
    int64 id = store.insert_play (r, key);
    assert (id > 0);
}

private void test_store_ranges_and_persistence () {
    string dir = temp_dir ("store-range");
    string path = dir + "/stats.db";
    var store = new StatsStore.with_path (path);
    assert (store.open ());
    assert (store.schema_version () == 2);

    int64 now = fixed_day (0, 12, 0).to_unix ();
    int days[] = { 0, 1, 6, 7, 29, 30, 89, 90, 364, 365, 400 };
    for (int i = 0; i < days.length; i++) {
        int64 ts = fixed_day (days[i], 12, 0).to_unix ();
        insert_simple_play (store, "s" + i.to_string (), "file:///r" + i.to_string (),
            "Artist", "Album", "AA", ts);
    }
    assert (store.get_play_count () == 11);

    var week = store.query_summary (StatsPeriod.WEEK, now);
    assert (week.total_plays == 3);
    assert (week.active_days == 3);
    assert (week.avg_plays_per_active_day == 1.0);
    assert (week.recent_plays.length == 8);
    assert (week.trend_buckets.length == 7);
    int64 sum = 0;
    for (int i = 0; i < week.trend_buckets.length; i++)
        sum += week.trend_buckets[i];
    assert (sum == week.total_plays);

    var month = store.query_summary (StatsPeriod.MONTH, now);
    assert (month.total_plays == 5);
    assert (month.trend_buckets.length == 30);
    var quarter = store.query_summary (StatsPeriod.QUARTER, now);
    assert (quarter.total_plays == 7);
    assert (quarter.trend_buckets.length == 13);
    var year = store.query_summary (StatsPeriod.YEAR, now);
    assert (year.total_plays == 9);
    assert (year.trend_buckets.length == 13);
    int64 ysum_all = 0;
    for (int i = 0; i < year.trend_buckets.length; i++)
        ysum_all += year.trend_buckets[i];
    assert (ysum_all == year.total_plays);
    assert (year.trend_labels[0] == "2025-12");
    assert (year.trend_labels[12] == "2026-12");
    var all = store.query_summary (StatsPeriod.ALL, now);
    assert (all.total_plays == 11);
    assert (all.recent_plays.length == 8);
    assert (all.date_range_label.length > 0);
    assert (all.date_range_label.contains ("2026-12-30"));
    assert (week.date_range_label.contains ("2026-12-24"));
    //  Reopen persistence and dedup by session key.
    store.close ();
    store = new StatsStore.with_path (path);
    assert (store.open ());
    assert (store.schema_version () == 2);
    assert (store.get_play_count () == 11);
    var dup = make_record ("file:///r0", "Title s0", "Artist", "Album", "AA",
        new string[] { "Artist" }, 100000, 100000, now);
    int64 dup_id = store.insert_play (dup, "s0");
    assert (dup_id > 0);
    assert (store.get_play_count () == 11);
    store.close ();

    //  Recent plays are not period-limited even when period is empty.
    string dir2 = temp_dir ("store-recent");
    var store2 = new StatsStore.with_path (dir2 + "/stats.db");
    assert (store2.open ());
    insert_simple_play (store2, "old1", "file:///old1", "A", "Al", "A",
        fixed_day (20, 10, 0).to_unix ());
    insert_simple_play (store2, "old2", "file:///old2", "A", "Al", "A",
        fixed_day (25, 10, 0).to_unix ());
    var empty_week = store2.query_summary (StatsPeriod.WEEK, now);
    assert (empty_week.total_plays == 0);
    assert (empty_week.recent_plays.length == 2);
    assert (empty_week.recent_plays[0].uri == "file:///old1");
    store2.close ();

    //  ALL trend switches to yearly buckets for >24 months.
    string dir3 = temp_dir ("store-all-years");
    var store3 = new StatsStore.with_path (dir3 + "/stats.db");
    assert (store3.open ());
    insert_simple_play (store3, "y2020", "file:///y2020", "A", "Al", "A",
        new DateTime.local (2020, 6, 1, 12, 0, 0).to_unix ());
    insert_simple_play (store3, "y2026", "file:///y2026", "A", "Al", "A",
        fixed_day (0, 12, 0).to_unix ());
    var all_long = store3.query_summary (StatsPeriod.ALL, now);
    assert (all_long.total_plays == 2);
    assert (all_long.trend_buckets.length == 7);
    int64 ysum = 0;
    for (int i = 0; i < all_long.trend_buckets.length; i++)
        ysum += all_long.trend_buckets[i];
    assert (ysum == 2);
    store3.close ();
}

private void test_store_top_and_breakdown () {
    string dir = temp_dir ("store-top");
    string path = dir + "/stats.db";
    var store = new StatsStore.with_path (path);
    assert (store.open ());
    int64 now = fixed_day (0, 23, 0).to_unix ();
    int64 today10 = fixed_day (0, 10, 0).to_unix ();
    int64 today21 = fixed_day (0, 21, 0).to_unix ();
    int64 yesterday21 = fixed_day (1, 21, 30).to_unix ();

    var r1 = make_record ("file:///r1", "Song1", "Au/Ra; Alan Walker", "Collab", "VA",
        new string[] { "Au/Ra", "Alan Walker" }, 100000, 100000, today10);
    var r2 = make_record ("file:///r2", "Song2", "Au/Ra", "Solo", "Au/Ra",
        new string[] { "Au/Ra" }, 100000, 200000, today21);
    var r3 = make_record ("file:///r3", "Song3", "Other", "AlbumX", "Other",
        new string[] { "Other" }, 100000, 50000, yesterday21);
    assert (store.insert_play (r1, "k1") > 0);
    assert (store.insert_play (r2, "k2") > 0);
    assert (store.insert_play (r3, "k3") > 0);

    var s = store.query_summary (StatsPeriod.WEEK, now);
    assert (s.total_plays == 3);
    assert (s.total_listened_ms == 350000);
    assert (s.distinct_artists == 3);
    assert (s.distinct_albums == 3);
    assert (s.active_days == 2);
    assert (s.avg_plays_per_active_day == 1.5);
    assert (s.top_artists.length == 3);
    assert (s.top_artists[0].title == "Au/Ra");
    assert (s.top_artists[0].plays == 2);
    assert (s.top_artists[0].uri == "file:///r2");
    bool saw_alan = false;
    bool saw_other = false;
    bool saw_combined = false;
    for (uint i = 0; i < s.top_artists.length; i++) {
        var item = s.top_artists[i];
        if (item.title == "Alan Walker") {
            saw_alan = true;
            assert (item.plays == 1);
        } else if (item.title == "Other") {
            saw_other = true;
            assert (item.plays == 1);
        } else if (item.title == "Au/Ra; Alan Walker") {
            saw_combined = true;
        }
    }
    assert (saw_alan && saw_other && !saw_combined);
    assert (s.top_albums.length == 3);
    assert (s.top_albums[0].title == "Solo");
    assert (s.top_albums[0].subtitle == "Au/Ra");
    assert (s.top_tracks.length == 3);
    assert (s.top_tracks[0].title == "Song2");
    assert (s.top_tracks[0].subtitle.contains ("Au/Ra"));
    assert (s.hourly_plays.length == 24);
    assert (s.hourly_plays[10] == 1);
    assert (s.hourly_plays[21] == 2);
    assert (s.peak_hour_label == "21:00");
    assert (s.weekday_plays.length == 7);
    //  2026-12-30 is Wednesday (index 2); 2026-12-29 is Tuesday
    //  (index 1). Assert fixed indices rather than re-deriving the formula.
    assert (s.weekday_plays[2] == 2);
    assert (s.weekday_plays[1] == 1);
    for (int i = 0; i < 7; i++) {
        if (i != 1 && i != 2)
            assert (s.weekday_plays[i] == 0);
    }

    //  clear_history does not clear scrobble queue.
    var entry = new ScrobbleEntry ();
    entry.session_key = "k1";
    entry.artist = "Au/Ra";
    entry.track = "Song1";
    entry.timestamp = today10;
    assert (store.enqueue_scrobble (entry) > 0);
    store.clear_history ();
    assert (store.get_play_count () == 0);
    assert (store.get_scrobble_count () == 1);
    store.clear_scrobbles ();
    assert (store.get_scrobble_count () == 0);
    store.close ();
}

private ScrobbleEntry make_scrobble (string key, int64 ts) {
    var e = new ScrobbleEntry ();
    e.session_key = key;
    e.artist = "Artist";
    e.track = "Track " + key;
    e.album = "Album";
    e.album_artist = "AA";
    e.duration_s = 200;
    e.timestamp = ts;
    return e;
}

private void test_store_queue_and_limits () {
    string dir = temp_dir ("store-queue");
    string path = dir + "/stats.db";
    var store = new StatsStore.with_path (path);
    assert (store.open ());
    //  FIFO by timestamp then id.
    assert (store.enqueue_scrobble (make_scrobble ("q1", 200)) > 0);
    assert (store.enqueue_scrobble (make_scrobble ("q2", 100)) > 0);
    var due = store.get_due_scrobbles (1000, 50);
    assert (due.length == 2);
    assert (due[0].session_key == "q2");
    assert (due[1].session_key == "q1");
    //  Retry backoff filter and reset.
    assert (store.update_scrobble_retry (due[0].id, 2, 5000, "err"));
    due = store.get_due_scrobbles (1000, 50);
    assert (due.length == 1);
    assert (due[0].session_key == "q1");
    store.reset_scrobble_backoff ();
    due = store.get_due_scrobbles (1000, 50);
    assert (due.length == 2);
    //  Persistence across close/reopen.
    store.close ();
    store = new StatsStore.with_path (path);
    assert (store.open ());
    assert (store.get_scrobble_count () == 2);
    //  Batch limit <= 50.
    for (int i = 0; i < 55; i++)
        assert (store.enqueue_scrobble (make_scrobble ("b" + i.to_string (), 300 + i)) > 0);
    assert (store.get_scrobble_count () == 57);
    var batch = store.get_due_scrobbles (100000, 50);
    assert (batch.length == 50);
    assert (batch[0].session_key == "q2");
    //  Delete specific ids.
    assert (store.delete_scrobble (batch[0].id));
    assert (store.get_scrobble_count () == 56);
    store.clear_scrobbles ();
    assert (store.get_scrobble_count () == 0);

    //  5000 cap drops oldest entries.
    for (int i = 0; i < 5005; i++)
        assert (store.enqueue_scrobble (make_scrobble ("cap" + i.to_string (), i)) > 0);
    assert (store.get_scrobble_count () == (int64) StatsStore.MAX_SCROBBLE_QUEUE);
    var oldest = store.get_scrobbles (1);
    assert (oldest.length == 1);
    assert (oldest[0].session_key == "cap5");
    assert (store.last_queue_dropped > 0);
    //  A duplicate/early-return enqueue must clear the stale dropped flag.
    assert (store.enqueue_scrobble (make_scrobble ("cap5", 5)) > 0);
    assert (store.last_queue_dropped == 0);
    //  Service-specific dropped flag is likewise reset independently.
    var lb_drop = make_scrobble ("lbcap0", 10);
    lb_drop.service = "listenbrainz";
    assert (store.enqueue_scrobble (lb_drop) > 0);
    for (int i = 1; i <= 5005; i++) {
        var e = make_scrobble ("lbcap" + i.to_string (), 10 + i);
        e.service = "listenbrainz";
        assert (store.enqueue_scrobble (e) > 0);
    }
    assert (store.last_queue_dropped_for_service ("listenbrainz") > 0);
    assert (store.last_queue_dropped == 0);
    var lb_dup = make_scrobble ("lbcap5005", 5015);
    lb_dup.service = "listenbrainz";
    assert (store.enqueue_scrobble (lb_dup) > 0);
    assert (store.last_queue_dropped_for_service ("listenbrainz") == 0);
    //  Last.fm dropped flag was not disturbed by ListenBrainz enqueues.
    assert (store.last_queue_dropped == 0);
    store.close ();
}

//  --- Policy tests ----------------------------------------------------

private void test_policy () {
    var p = new ScrobblePolicy ();
    p.jitter_fraction = 0.0;
    assert (p.base_delay_for_attempt (1) == 15);
    assert (p.base_delay_for_attempt (2) == 30);
    assert (p.base_delay_for_attempt (3) == 60);
    assert (p.base_delay_for_attempt (4) == 120);
    assert (p.base_delay_for_attempt (5) == 300);
    assert (p.base_delay_for_attempt (6) == 900);
    assert (p.base_delay_for_attempt (7) == 1800);
    assert (p.base_delay_for_attempt (8) == 3600);
    assert (p.base_delay_for_attempt (9) == 3600);
    assert (p.delay_for_error (8, false, 200, 1) == 15);
    assert (p.delay_for_error (11, false, 200, 2) == 30);
    assert (p.delay_for_error (16, false, 200, 3) == 60);
    assert (p.delay_for_error (0, true, 0, 1) == 15);
    assert (p.delay_for_error (0, false, 502, 2) == 30);
    assert (p.delay_for_error (29, false, 200, 1) == 300);
    assert (p.delay_for_error (0, false, 429, 1) == 300);
    assert (p.delay_for_error (9, false, 200, 1) == 0);
    assert (p.delay_for_error (10, false, 200, 1) == 0);
    assert (p.delay_for_error (13, false, 200, 1) == 0);
    assert (p.delay_for_error (26, false, 200, 1) == 0);
    assert (p.delay_for_error (32, false, 200, 1) == 0);
    assert (p.delay_for_error (33, false, 200, 1) == 0);
    assert (p.delay_for_error (0, false, 400, 1) == 15);
    assert (p.delay_for_error (0, false, 404, 1) == 15);
    assert (p.delay_for_error (0, false, 408, 1) == 15);
    assert (p.delay_for_error (0, false, 425, 2) == 30);
    assert (ScrobblePolicy.is_needs_reauth (9));
    assert (!ScrobblePolicy.is_needs_reauth (10));
    assert (ScrobblePolicy.is_rate_limit (29, 200));
    assert (ScrobblePolicy.is_rate_limit (0, 429));
    assert (ScrobblePolicy.is_retryable_transport (8, false, 200));
    assert (ScrobblePolicy.is_retryable_transport (0, false, 503));
    assert (ScrobblePolicy.is_retryable_transport (0, true, 0));
    assert (ScrobblePolicy.is_retryable_transport (0, false, 408));
    assert (ScrobblePolicy.is_retryable_transport (0, false, 425));
    assert (ScrobblePolicy.is_config_error (10, false, 200));
    assert (ScrobblePolicy.is_config_error (13, false, 200));
    assert (ScrobblePolicy.is_config_error (26, false, 200));
    assert (ScrobblePolicy.is_config_error (32, false, 200));
    assert (ScrobblePolicy.is_config_error (33, false, 200));
    assert (ScrobblePolicy.is_config_error (0, false, 401));
    assert (ScrobblePolicy.is_config_error (0, false, 403));
    assert (!ScrobblePolicy.is_config_error (0, false, 400));
    assert (!ScrobblePolicy.is_config_error (0, false, 404));
    assert (!ScrobblePolicy.is_config_error (0, false, 408));
    assert (!ScrobblePolicy.is_config_error (0, false, 413));
    assert (!ScrobblePolicy.is_config_error (0, false, 422));
    assert (!ScrobblePolicy.is_config_error (0, false, 425));
    assert (!ScrobblePolicy.is_config_error (9, false, 200));
    assert (!ScrobblePolicy.is_config_error (29, false, 200));
    assert (ScrobblePolicy.classify_failure (9, false, 200) == ScrobbleFailureKind.NEEDS_REAUTH);
    assert (ScrobblePolicy.classify_failure (10, false, 200) == ScrobbleFailureKind.CONFIG_ERROR);
    assert (ScrobblePolicy.classify_failure (13, false, 200) == ScrobbleFailureKind.CONFIG_ERROR);
    assert (ScrobblePolicy.classify_failure (29, false, 200) == ScrobbleFailureKind.RATE_LIMIT);
    assert (ScrobblePolicy.classify_failure (8, false, 200) == ScrobbleFailureKind.RETRYABLE);
    assert (ScrobblePolicy.classify_failure (0, true, 0) == ScrobbleFailureKind.RETRYABLE);
    assert (ScrobblePolicy.classify_failure (0, false, 502) == ScrobbleFailureKind.RETRYABLE);
    assert (ScrobblePolicy.classify_failure (0, false, 408) == ScrobbleFailureKind.RETRYABLE);
    assert (ScrobblePolicy.classify_failure (0, false, 425) == ScrobbleFailureKind.RETRYABLE);
    assert (ScrobblePolicy.classify_failure (0, false, 404) == ScrobbleFailureKind.RETRYABLE);
    assert (ScrobblePolicy.classify_failure (0, false, 422) == ScrobbleFailureKind.RETRYABLE);
    assert (ScrobblePolicy.classify_failure (10, false, 200) == ScrobbleFailureKind.CONFIG_ERROR);
    assert (ScrobblePolicy.classify_failure (26, false, 200) == ScrobbleFailureKind.CONFIG_ERROR);
    assert (ScrobblePolicy.classify_failure (32, false, 200) == ScrobbleFailureKind.CONFIG_ERROR);
    assert (ScrobblePolicy.classify_failure (33, false, 200) == ScrobbleFailureKind.CONFIG_ERROR);
    for (int i = 0; i <= 4; i++) {
        assert (ScrobblePolicy.ignored_should_delete (i));
        assert (!ScrobblePolicy.ignored_should_defer_daily_limit (i));
    }
    assert (!ScrobblePolicy.ignored_should_delete (5));
    assert (ScrobblePolicy.ignored_should_defer_daily_limit (5));
    for (int i = -2; i <= 8; i++) {
        bool expected_unknown = i < 0 || i > 5;
        assert (ScrobblePolicy.ignored_code_is_unknown (i) == expected_unknown);
        if (expected_unknown) {
            assert (!ScrobblePolicy.ignored_should_delete (i));
            assert (!ScrobblePolicy.ignored_should_defer_daily_limit (i));
        }
    }
    assert (p.delay_for_unknown_ignored (1) == 15);
    assert (p.delay_for_unknown_ignored (2) == 30);
    p.rate_limit_delay_s = 10;
    assert (p.delay_for_error (29, false, 200, 1) == 60);
    p.jitter_fraction = 0.2;
    int64 d = p.base_delay_for_attempt (1);
    assert (d >= 12 && d <= 18);
}

private void test_policy_reschedule () {
    //  No again flag + finite backoff -> defer to next_at, never immediate.
    bool flag = false;
    var action = ScrobblePolicy.decide_flush_reschedule (ref flag, 1000, false, 0, true, 1015);
    assert (action == FlushReschedule.AT_NEXT);
    assert (!flag);
    //  No flag and no scheduled follow-up -> nothing.
    action = ScrobblePolicy.decide_flush_reschedule (ref flag, 1000, false, 0, false, 0);
    assert (action == FlushReschedule.NONE);
    //  Again flag -> immediate and consumed.
    flag = true;
    action = ScrobblePolicy.decide_flush_reschedule (ref flag, 1000, false, 0, false, 0);
    assert (action == FlushReschedule.IMMEDIATE);
    assert (!flag);
    //  Consumed flag does not fire a second time.
    action = ScrobblePolicy.decide_flush_reschedule (ref flag, 1000, false, 0, false, 0);
    assert (action == FlushReschedule.NONE);
    //  Rate-limit cooldown wins over the again flag; flag still consumed.
    flag = true;
    action = ScrobblePolicy.decide_flush_reschedule (ref flag, 1000, true, 1300, false, 0);
    assert (action == FlushReschedule.AT_RATE_LIMIT);
    assert (!flag);
    //  schedule_next already in the past -> immediate (zero-delay timer).
    flag = false;
    action = ScrobblePolicy.decide_flush_reschedule (ref flag, 1000, false, 0, true, 900);
    assert (action == FlushReschedule.IMMEDIATE);
    //  Expired rate-limit window falls back to normal scheduling.
    flag = false;
    action = ScrobblePolicy.decide_flush_reschedule (ref flag, 1000, false, 900, true, 1015);
    assert (action == FlushReschedule.AT_NEXT);
    //  Again flag with backoff pending still runs immediately.
    flag = true;
    action = ScrobblePolicy.decide_flush_reschedule (ref flag, 1000, false, 0, true, 1300);
    assert (action == FlushReschedule.IMMEDIATE);
    assert (!flag);
}

//  --- Last.fm client / auth / credentials tests ------------------------

private string bytes_to_text (Bytes bytes) {
    var data = bytes.get_data ();
    if (data == null || data.length == 0)
        return "";
    var sb = new StringBuilder ();
    sb.append_len ((string) data, data.length);
    return sb.str;
}

private string url_decode (string value) {
    var sb = new StringBuilder ();
    for (int i = 0; i < value.length; i++) {
        char c = value[i];
        if (c == '+') {
            sb.append_c (' ');
        } else if (c == '%' && i + 2 < value.length) {
            string hex = value.substring (i + 1, 2);
            int v = 0;
            if (int.try_parse (hex, out v, null, 16)) {
                sb.append_c ((char) v);
                i += 2;
            } else {
                sb.append_c (c);
            }
        } else {
            sb.append_c (c);
        }
    }
    return sb.str;
}

private HashTable<string, string> decode_form (string body) {
    var result = new HashTable<string, string> (str_hash, str_equal);
    string[] parts = body.split ("&");
    for (int i = 0; i < parts.length; i++) {
        string part = parts[i];
        if (part.length == 0)
            continue;
        int eq = part.index_of_char ('=');
        string key = eq >= 0 ? url_decode (part.substring (0, eq)) : url_decode (part);
        string val = eq >= 0 ? url_decode (part.substring (eq + 1)) : "";
        result[key] = val;
    }
    return result;
}

private class MockLastfmServer : Object {
    public Soup.Server server;
    public uint port = 0;
    public string response_body = "{}";
    public uint response_status = 200;
    public int request_count = 0;
    public string last_content_type = "";
    public string last_body = "";
    public HashTable<string, string> last_params = new HashTable<string, string> (str_hash, str_equal);

    public MockLastfmServer () {
        server = new Soup.Server ("server-header", "mock-lastfm");
        server.add_handler (null, handle_request);
        try {
            server.listen_local (0, Soup.ServerListenOptions.IPV4_ONLY);
        } catch (Error e) {
            assert (false);
        }
        var uris = server.get_uris ();
        assert (uris.length () > 0);
        port = uris.data.get_port ();
    }

    public void set_response (uint status, string body) {
        response_status = status;
        response_body = body;
    }

    public string base_url () {
        return "http://127.0.0.1:%u/2.0/".printf (port);
    }

    public bool signature_valid (string secret) {
        string expected = LastfmClient.compute_signature (last_params, secret);
        if (!last_params.contains ("api_sig"))
            return false;
        string actual = last_params["api_sig"];
        return expected == actual;
    }

    public void stop () {
        server.disconnect ();
    }

    private void handle_request (Soup.Server srv, Soup.ServerMessage msg, string path,
                                 HashTable<string, string>? query) {
        request_count++;
        string? ct = msg.get_request_headers ().get_one ("Content-Type");
        last_content_type = ct ?? "";
        var bytes = msg.get_request_body ().flatten ();
        last_body = bytes_to_text (bytes);
        last_params = decode_form (last_body);
        msg.set_status (response_status, null);
        var data = new uint8[response_body.length];
        Memory.copy (data, response_body, response_body.length);
        msg.set_response ("application/json; charset=utf-8", Soup.MemoryUse.COPY, data);
    }
}

private uint find_free_port () {
    try {
        var sock = new Socket (SocketFamily.IPV4, SocketType.STREAM, SocketProtocol.TCP);
        var addr = new InetSocketAddress (new InetAddress.loopback (SocketFamily.IPV4), 0);
        sock.bind (addr, true);
        var local = sock.get_local_address () as InetSocketAddress;
        assert (local != null);
        uint port = ((!) local).get_port ();
        sock.close ();
        return port;
    } catch (Error e) {
        assert (false);
        return 0;
    }
}

private class AsyncState : Object {
    public MainLoop loop = new MainLoop ();
    public bool done = false;
    public AsyncState () {
    }
    public void finish () {
        done = true;
        loop.quit ();
    }
}

private void test_signature_and_encoding () {
    var params = new HashTable<string, string> (str_hash, str_equal);
    params["method"] = "track.scrobble";
    params["api_key"] = "0123456789abcdef0123456789abcdef";
    params["sk"] = "session_key_123";
    params["artist[1]"] = "周杰伦";
    params["artist[10]"] = "Au/Ra";
    params["track[1]"] = "晴天";
    params["track[10]"] = "Panic";
    params["timestamp[1]"] = "1700000000";
    params["timestamp[10]"] = "1700000001";
    params["format"] = "json";
    params["callback"] = "ignored";
    string expected = "267fe2ff013aa53e18c67cf7740c7674";
    assert (LastfmClient.compute_signature (params, "secret_abc") == expected);

    var p2 = new HashTable<string, string> (str_hash, str_equal);
    p2["method"] = "auth.getToken";
    p2["api_key"] = "0123456789abcdef0123456789abcdef";
    assert (LastfmClient.compute_signature (p2, "secret_abc") == "ccd0e84feb0f1ed12e4378c5ac747cff");

    string enc = LastfmClient.form_urlencode ("周杰伦");
    assert (enc == "%E5%91%A8%E6%9D%B0%E4%BC%A6");
    assert (LastfmClient.form_urlencode ("Au/Ra") == "Au%2FRa");
    var encoded_params = new HashTable<string, string> (str_hash, str_equal);
    encoded_params["artist"] = "周杰伦";
    encoded_params["track"] = "Au/Ra";
    string body = LastfmClient.encode_params (encoded_params);
    var decoded = decode_form (body);
    assert (decoded["artist"] == "周杰伦");
    assert (decoded["track"] == "Au/Ra");
}

private async void test_client_token_session_async (AsyncState state) {
    var mock = new MockLastfmServer ();
    mock.set_response (200, "{\"token\":\"tok_123\"}");
    const string secret = "secret_abc";
    var client = new LastfmClient ("0123456789abcdef0123456789abcdef", secret, mock.base_url (), "test-agent", 0);
    var tr = yield client.fetch_token_async ();
    assert (tr.success);
    assert (tr.token == "tok_123");
    assert (mock.request_count == 1);
    assert (mock.last_params["method"] == "auth.getToken");
    assert (mock.last_params["api_key"] == "0123456789abcdef0123456789abcdef");
    assert (mock.last_content_type.contains ("application/x-www-form-urlencoded"));
    assert (mock.last_content_type.contains ("charset=utf-8"));
    assert (mock.signature_valid (secret));

    mock.set_response (200, "{\"session\":{\"name\":\"alice\",\"key\":\"sk_abc\",\"subscriber\":0}}");
    var sr = yield client.fetch_session_async ("tok_123");
    assert (sr.success);
    assert (sr.session_key == "sk_abc");
    assert (sr.username == "alice");
    assert (mock.request_count == 2);
    assert (mock.last_params["method"] == "auth.getSession");
    assert (mock.last_params["token"] == "tok_123");
    assert (mock.signature_valid (secret));

    mock.set_response (200, "{\"nowplaying\":{}}");
    var item = new ScrobbleItem ();
    item.artist = "Au/Ra";
    item.track = "Song";
    item.album = "Album";
    item.album_artist = "AA";
    item.duration_s = 123;
    var nr = yield client.update_now_playing_async ("sk_abc", item);
    assert (nr.success);
    assert (mock.last_params["method"] == "track.updateNowPlaying");
    assert (mock.last_params["artist"] == "Au/Ra");
    assert (mock.last_params["track"] == "Song");
    assert (mock.last_params["sk"] == "sk_abc");
    assert (mock.signature_valid (secret));

    //  Failure is returned to caller; client itself doesn't retry.
    int before = mock.request_count;
    mock.set_response (200, "{\"error\":8,\"message\":\"Operation failed\"}");
    var fail = yield client.update_now_playing_async ("sk_abc", item);
    assert (!fail.success);
    assert (fail.error_code == 8);
    assert (mock.request_count == before + 1);
    mock.stop ();
    state.finish ();
}

private async void test_loopback_auth_server_async (AsyncState state) {
    var mock = new MockLastfmServer ();
    const string secret = "secret_abc";
    var client = new LastfmClient ("0123456789abcdef0123456789abcdef", secret, mock.base_url (), "test-agent", 0);
    mock.set_response (200, "{\"token\":\"tok_loop\"}");
    var tr = yield client.fetch_token_async ();
    assert (tr.success && tr.token == "tok_loop");

    uint port = find_free_port ();
    var server = new LastfmAuthServer (port);
    server.set_expected_token ("tok_loop");
    string[] received = { "" };
    server.token_received.connect ((token) => {
        received[0] = token;
    });
    string err = "";
    assert (server.start (out err));
    assert (server.callback_url == "http://127.0.0.1:%u/lastfm/callback".printf (port));

    var http = new Soup.Session ();
    //  Wrong token -> 400, no signal.
    var bad_msg = new Soup.Message ("GET", server.callback_url + "?token=wrong");
    yield http.send_and_read_async (bad_msg, Priority.DEFAULT, null);
    assert (bad_msg.status_code == 400);
    assert (received[0] == "");
    //  Correct token -> 200 + signal.
    var ok_msg = new Soup.Message ("GET", server.callback_url + "?token=tok_loop");
    yield http.send_and_read_async (ok_msg, Priority.DEFAULT, null);
    assert (ok_msg.status_code == 200);
    assert (received[0] == "tok_loop");
    server.stop ();

    mock.set_response (200, "{\"session\":{\"name\":\"bob\",\"key\":\"sk_loop\"}}");
    var sr = yield client.fetch_session_async (received[0]);
    assert (sr.success);
    assert (sr.session_key == "sk_loop");
    assert (sr.username == "bob");
    assert (mock.last_params["token"] == "tok_loop");
    assert (mock.signature_valid (secret));
    mock.stop ();
    state.finish ();
}

private async void test_client_scrobble_parsing_async (AsyncState state) {
    var mock = new MockLastfmServer ();
    const string secret = "secret_abc";
    var client = new LastfmClient ("0123456789abcdef0123456789abcdef", secret, mock.base_url (), "test-agent", 0);

    var items = new GenericArray<ScrobbleItem> ();
    for (int i = 0; i < 6; i++) {
        var it = new ScrobbleItem ();
        it.artist = "Artist" + i.to_string ();
        it.track = "Track" + i.to_string ();
        it.album = "Album" + i.to_string ();
        it.album_artist = "AA";
        it.duration_s = 180;
        it.timestamp = 1700000000 + i;
        it.queue_id = 100 + i;
        items.add (it);
    }
    mock.set_response (200,
        "{\"scrobbles\":{\"scrobble\":[" +
        "{\"artist\":\"A\",\"track\":\"T\",\"ignoredMessage\":{\"code\":\"0\",\"#text\":\"\"},\"corrected\":\"0\"}," +
        "{\"artist\":\"A\",\"track\":\"T\",\"ignoredMessage\":{\"code\":\"1\",\"#text\":\"Artist ignored\"},\"corrected\":\"0\"}," +
        "{\"artist\":\"A\",\"track\":\"T\",\"ignoredMessage\":{\"code\":\"2\",\"#text\":\"Track ignored\"},\"corrected\":\"0\"}," +
        "{\"artist\":\"A\",\"track\":\"T\",\"ignoredMessage\":{\"code\":\"3\",\"#text\":\"Album ignored\"},\"corrected\":\"0\"}," +
        "{\"artist\":\"A\",\"track\":\"T\",\"ignoredMessage\":{\"code\":\"4\",\"#text\":\"Timestamp ignored\"},\"corrected\":\"0\"}," +
        "{\"artist\":\"A\",\"track\":\"T\",\"ignoredMessage\":{\"code\":\"5\",\"#text\":\"Daily limit\"},\"corrected\":\"1\"}" +
        "]},\"@attr\":{\"accepted\":1,\"ignored\":5}}");
    var batch = yield client.scrobble_async ("sk_abc", items);
    assert (batch.success);
    assert (batch.items.length == 6);
    for (int i = 0; i < 6; i++) {
        assert (batch.items[i].queue_id == 100 + i);
        assert (batch.items[i].ignored_code == i);
        assert (batch.items[i].accepted == (i == 0));
    }
    assert (batch.items[5].corrected);
    assert (batch.items[1].ignored_message == "Artist ignored");
    assert (batch.items[5].ignored_message == "Daily limit");
    assert (mock.last_params["method"] == "track.scrobble");
    assert (mock.last_params["sk"] == "sk_abc");
    assert (mock.last_params["artist[0]"] == "Artist0");
    assert (mock.last_params["artist[5]"] == "Artist5");
    assert (mock.last_params["timestamp[0]"] == "1700000000");
    assert (mock.signature_valid (secret));

    //  Single scrobble as an object (not array); also one item.
    var single = new GenericArray<ScrobbleItem> ();
    var it = new ScrobbleItem ();
    it.artist = "Only";
    it.track = "One";
    it.timestamp = 1700000010;
    it.queue_id = 777;
    single.add (it);
    mock.set_response (200,
        "{\"scrobbles\":{\"scrobble\":{\"artist\":\"Only\",\"track\":\"One\",\"ignoredMessage\":{\"code\":0,\"#text\":\"\"},\"corrected\":\"0\"}},\"@attr\":{\"accepted\":1,\"ignored\":0}}");
    var one = yield client.scrobble_async ("sk_abc", single);
    assert (one.success);
    assert (one.items.length == 1);
    assert (one.items[0].queue_id == 777);
    assert (one.items[0].accepted);
    assert (mock.last_params["artist[0]"] == "Only");
    assert (mock.signature_valid (secret));
    mock.stop ();
    state.finish ();
}

private async void test_client_errors_and_throttle_async (AsyncState state) {
    var mock = new MockLastfmServer ();
    var client = new LastfmClient ("0123456789abcdef0123456789abcdef", "secret_abc", mock.base_url (), "test-agent", 0);

    //  HTTP 200 with JSON error.
    mock.set_response (200, "{\"error\":9,\"message\":\"Invalid session key\"}");
    var r = yield client.fetch_token_async ();
    assert (!r.success);
    assert (r.error_code == 9);
    assert (r.http_status == 200);
    assert (r.error_message == "Invalid session key");

    //  HTTP 200 rate limit error.
    mock.set_response (200, "{\"error\":29,\"message\":\"Rate limit exceeded\"}");
    var r2 = yield client.fetch_token_async ();
    assert (!r2.success);
    assert (r2.error_code == 29);
    var policy = new ScrobblePolicy ();
    policy.jitter_fraction = 0.0;
    assert (ScrobblePolicy.is_rate_limit (r2.error_code, r2.http_status));
    assert (policy.delay_for_error (r2.error_code, false, r2.http_status, 1) == 300);

    //  HTTP 500 retryable transport failure.
    mock.set_response (500, "server error");
    var r3 = yield client.fetch_token_async ();
    assert (!r3.success);
    assert (r3.http_status == 500);
    assert (ScrobblePolicy.is_retryable_transport (r3.error_code, r3.network_error, r3.http_status));
    assert (policy.delay_for_error (r3.error_code, r3.network_error, r3.http_status, 1) == 15);

    //  Error 10/13 are config errors.
    mock.set_response (200, "{\"error\":10,\"message\":\"Invalid API key\"}");
    var r4 = yield client.fetch_token_async ();
    assert (!r4.success);
    assert (r4.error_code == 10);
    assert (ScrobblePolicy.is_config_error (r4.error_code, r4.network_error, r4.http_status));
    mock.set_response (200, "{\"error\":13,\"message\":\"Invalid method signature\"}");
    var r5 = yield client.fetch_token_async ();
    assert (!r5.success && r5.error_code == 13);
    assert (ScrobblePolicy.is_config_error (r5.error_code, r5.network_error, r5.http_status));

    //  Throttle: two sequential requests with min interval 120ms.
    mock.set_response (200, "{\"token\":\"ok\"}");
    var slow = new LastfmClient ("0123456789abcdef0123456789abcdef", "secret_abc", mock.base_url (), "test-agent", 120);
    int before = mock.request_count;
    int64 start = get_monotonic_time ();
    var a = yield slow.fetch_token_async ();
    var b = yield slow.fetch_token_async ();
    int64 elapsed_ms = (get_monotonic_time () - start) / 1000;
    assert (a.success && b.success);
    assert (mock.request_count == before + 2);
    assert (elapsed_ms >= 100);
    mock.stop ();

    //  Network error (closed port).
    var dead = new LastfmClient ("0123456789abcdef0123456789abcdef", "secret_abc",
        "http://127.0.0.1:1/2.0/", "test-agent", 0);
    var nr = yield dead.fetch_token_async ();
    assert (!nr.success);
    assert (nr.network_error || nr.error_code != 0);
    state.finish ();
}

private async void test_credentials_file_async (AsyncState state) {
    string dir = temp_dir ("credentials");
    string cred_path = dir + "/lastfm-credentials.json";
    var file = File.new_for_path (cred_path);
    var cred = new LastfmCredentials (file, true);
    assert (cred.file_mode);
    assert (yield cred.load_async ());
    assert (cred.persistent);
    assert (cred.api_key == "");
    assert (yield cred.save_api_credentials_async ("0123456789abcdef0123456789abcdef", "secret_abc"));
    assert (yield cred.save_session_async ("sk_123", "alice"));
    assert (cred.persistent);
    assert (file.query_exists ());

    var info = file.query_info (FileAttribute.UNIX_MODE, FileQueryInfoFlags.NONE);
    assert ((info.get_attribute_uint32 (FileAttribute.UNIX_MODE) & 0777) == 0600);
    var dir_file = File.new_for_path (dir);
    var dir_info = dir_file.query_info (FileAttribute.UNIX_MODE, FileQueryInfoFlags.NONE);
    assert ((dir_info.get_attribute_uint32 (FileAttribute.UNIX_MODE) & 0777) == 0700);
    var parent = file.get_parent ();
    assert (parent != null);
    var pinfo = ((!) parent).query_info (FileAttribute.UNIX_MODE, FileQueryInfoFlags.NONE);
    assert ((pinfo.get_attribute_uint32 (FileAttribute.UNIX_MODE) & 0777) == 0700);

    //  New instance reloads persisted credentials and session.
    var cred2 = new LastfmCredentials (file, true);
    assert (yield cred2.load_async ());
    assert (cred2.api_key == "0123456789abcdef0123456789abcdef");
    assert (cred2.api_secret == "secret_abc");
    assert (cred2.session_key == "sk_123");
    assert (cred2.username == "alice");

    //  Sign out (clear session) keeps API key/secret.
    assert (yield cred2.clear_session_async ());
    var cred3 = new LastfmCredentials (file, true);
    assert (yield cred3.load_async ());
    assert (cred3.api_key == "0123456789abcdef0123456789abcdef");
    assert (cred3.api_secret == "secret_abc");
    assert (cred3.session_key == "");
    assert (cred3.username == "");

    assert (yield cred3.clear_all_async ());
    var cred4 = new LastfmCredentials (file, true);
    assert (yield cred4.load_async ());
    assert (cred4.api_key == "" && cred4.session_key == "");

    //  Environment override forces file mode.
    string dir2 = temp_dir ("credentials-env");
    var file2 = File.new_for_path (dir2 + "/cred.json");
    string old = Environment.get_variable ("G4MUSIC_LASTFM_KEYRING") ?? "";
    Environment.set_variable ("G4MUSIC_LASTFM_KEYRING", "0", true);
    var cred5 = new LastfmCredentials (file2, false);
    assert (cred5.file_mode);
    if (old.length == 0)
        Environment.unset_variable ("G4MUSIC_LASTFM_KEYRING");
    else
        Environment.set_variable ("G4MUSIC_LASTFM_KEYRING", old, true);
    state.finish ();
}

private async void test_credentials_memory_fallback_async (AsyncState state) {
    string dir = temp_dir ("credentials-memory");
    var file = File.new_for_path (dir + "/should-not-exist.json");
    string old_keyring = Environment.get_variable ("G4MUSIC_LASTFM_KEYRING") ?? "";
    Environment.unset_variable ("G4MUSIC_LASTFM_KEYRING");
    var cred = new LastfmCredentials (file, false, true);
    assert (!cred.file_mode);
    yield cred.load_async ();
    yield cred.save_api_credentials_async ("0123456789abcdef0123456789abcdef", "secret_abc");
    assert (cred.api_key == "0123456789abcdef0123456789abcdef");
    assert (cred.api_secret == "secret_abc");
    assert (!cred.persistent);
    assert (!file.query_exists ());
    if (old_keyring.length == 0)
        Environment.unset_variable ("G4MUSIC_LASTFM_KEYRING");
    else
        Environment.set_variable ("G4MUSIC_LASTFM_KEYRING", old_keyring, true);
    state.finish ();
}

private void run_state_loop (AsyncState state) {
    uint timeout_id = Timeout.add_seconds (15, () => {
        state.loop.quit ();
        return false;
    });
    state.loop.run ();
    if (state.done)
        Source.remove (timeout_id);
    assert (state.done);
}

private void end_token_session (Object? obj, AsyncResult res) {
    test_client_token_session_async.end (res);
}
private void test_case_token_session () {
    var state = new AsyncState ();
    test_client_token_session_async.begin (state, end_token_session);
    run_state_loop (state);
}

private void end_loopback (Object? obj, AsyncResult res) {
    test_loopback_auth_server_async.end (res);
}
private void test_case_loopback () {
    var state = new AsyncState ();
    test_loopback_auth_server_async.begin (state, end_loopback);
    run_state_loop (state);
}

private void end_scrobble (Object? obj, AsyncResult res) {
    test_client_scrobble_parsing_async.end (res);
}
private void test_case_scrobble () {
    var state = new AsyncState ();
    test_client_scrobble_parsing_async.begin (state, end_scrobble);
    run_state_loop (state);
}

private void end_errors (Object? obj, AsyncResult res) {
    test_client_errors_and_throttle_async.end (res);
}
private void test_case_errors () {
    var state = new AsyncState ();
    test_client_errors_and_throttle_async.begin (state, end_errors);
    run_state_loop (state);
}

private void end_credentials_file (Object? obj, AsyncResult res) {
    test_credentials_file_async.end (res);
}
private void test_case_credentials_file () {
    var state = new AsyncState ();
    test_credentials_file_async.begin (state, end_credentials_file);
    run_state_loop (state);
}

private void end_credentials_memory (Object? obj, AsyncResult res) {
    test_credentials_memory_fallback_async.end (res);
}
private void test_case_credentials_memory () {
    var state = new AsyncState ();
    test_credentials_memory_fallback_async.begin (state, end_credentials_memory);
    run_state_loop (state);
}


//  --- ListenBrainz tests ------------------------------------------------

private class MockListenBrainzServer : Object {
    public Soup.Server server;
    public uint port = 0;
    public string response_body = "{}";
    public uint response_status = 200;
    public HashTable<string, string> response_headers = new HashTable<string, string> (str_hash, str_equal);
    public int request_count = 0;
    public string last_method = "";
    public string last_path = "";
    public string last_authorization = "";
    public string last_user_agent = "";
    public string last_content_type = "";
    public string last_body = "";

    public MockListenBrainzServer () {
        server = new Soup.Server ("server-header", "mock-listenbrainz");
        server.add_handler (null, handle_request);
        try {
            server.listen_local (0, Soup.ServerListenOptions.IPV4_ONLY);
        } catch (Error e) {
            assert (false);
        }
        var uris = server.get_uris ();
        assert (uris.length () > 0);
        port = uris.data.get_port ();
    }

    public void set_response (uint status, string body) {
        response_status = status;
        response_body = body;
    }

    public void clear_headers () {
        response_headers.remove_all ();
    }

    public void set_header (string name, string value) {
        response_headers[name] = value;
    }

    public string base_url () {
        return "http://127.0.0.1:%u".printf (port);
    }

    public void stop () {
        server.disconnect ();
    }

    private void handle_request (Soup.Server srv, Soup.ServerMessage msg, string path,
                                 HashTable<string, string>? query) {
        request_count++;
        last_method = msg.get_method ();
        last_path = path;
        last_authorization = header (msg.get_request_headers (), "Authorization");
        last_user_agent = header (msg.get_request_headers (), "User-Agent");
        last_content_type = header (msg.get_request_headers (), "Content-Type");
        var bytes = msg.get_request_body ().flatten ();
        last_body = bytes_to_text (bytes);
        msg.set_status (response_status, null);
        var response_headers_obj = msg.get_response_headers ();
        response_headers.foreach ((key, value) => {
            response_headers_obj.append (key, value);
        });
        var data = new uint8[response_body.length];
        Memory.copy (data, response_body, response_body.length);
        msg.set_response ("application/json", Soup.MemoryUse.COPY, data);
    }

    private static string header (Soup.MessageHeaders headers, string name) {
        string? value = headers.get_one (name);
        return value != null ? (string) value : "";
    }
}

private Json.Object? parse_json_obj (string body) {
    try {
        var parser = new Json.Parser ();
        parser.load_from_data (body);
        var node = parser.get_root ();
        if (node == null || ((!) node).get_node_type () != Json.NodeType.OBJECT)
            return null;
        unowned var obj = ((!) node).get_object ();
        if (obj == null)
            return null;
        return ((!) node).dup_object ();
    } catch (Error e) {
        return null;
    }
}

private void test_lb_policy_and_headers () {
    var client = new ListenBrainzClient ("ua", "http://127.0.0.1:1", 0, 10, 100, 0.0);
    assert (client.compute_backoff_seconds (1, 0, 0, 0) == 10);
    assert (client.compute_backoff_seconds (2, 0, 0, 0) == 20);
    assert (client.compute_backoff_seconds (3, 0, 0, 0) == 40);
    assert (client.compute_backoff_seconds (4, 0, 0, 0) == 80);
    assert (client.compute_backoff_seconds (5, 0, 0, 0) == 100);
    assert (client.compute_backoff_seconds (1, 429, 30, 120) == 120);
    assert (client.compute_backoff_seconds (1, 429, 90, 0) == 90);
    assert (client.compute_backoff_seconds (1, 429, 0, 0) == 60);
    assert (ListenBrainzClient.MIN_TIMESTAMP == 1033430400);
}

private async void test_lb_client_async (AsyncState state) {
    var mock = new MockListenBrainzServer ();
    string token = "lb_secret_token";
    var client = new ListenBrainzClient ("neiro/4.6.2 ( https://github.com/haytham818/neiro )",
        mock.base_url (), 0, 15, 3600, 0.0);

    //  validate-token success: GET, Token auth, user_name parsed.
    mock.set_response (200, "{\"code\":200,\"message\":\"Token valid\",\"valid\":true,\"user_name\":\"lbuser\"}");
    var vr = yield client.validate_token_async (token);
    assert (vr.valid);
    assert (vr.username == "lbuser");
    assert (vr.status == 200);
    assert (vr.error_message == "");
    assert (!vr.transient_error);
    assert (mock.request_count == 1);
    assert (mock.last_method == "GET");
    assert (mock.last_path == "/1/validate-token");
    assert (mock.last_authorization == "Token " + token);
    assert (mock.last_user_agent.contains ("neiro"));
    assert (mock.last_user_agent.contains ("github.com/haytham818/neiro"));

    //  invalid token HTTP 401.
    mock.set_response (401, "{\"code\":401,\"message\":\"Invalid token\",\"valid\":false}");
    vr = yield client.validate_token_async (token);
    assert (!vr.valid);
    assert (vr.status == 401);
    assert (!vr.transient_error);
    assert (vr.error_message.length > 0);

    //  valid=false with HTTP 200.
    mock.set_response (200, "{\"valid\":false,\"message\":\"Token invalid\"}");
    vr = yield client.validate_token_async (token);
    assert (!vr.valid);
    assert (vr.status == 200);
    assert (!vr.transient_error);
    assert (vr.error_message.length > 0);

    //  playing_now body: JSON, no listened_at anywhere, release_name present.
    mock.set_response (200, "{\"status\":\"ok\"}");
    var pr = yield client.submit_now_playing_async (token, "Artist", "Track", "Album");
    assert (pr.success);
    assert (pr.status == 200);
    assert (!pr.transient_error);
    assert (pr.rate_limited == false);
    assert (mock.last_method == "POST");
    assert (mock.last_path == "/1/submit-listens");
    assert (mock.last_authorization == "Token " + token);
    assert (mock.last_user_agent.contains ("neiro"));
    assert (mock.last_content_type.contains ("application/json"));
    assert (!mock.last_body.contains ("listened_at"));
    var root = parse_json_obj (mock.last_body);
    assert (root != null);
    var ro = (!) root;
    assert (node_string (ro.get_member ("listen_type")) == "playing_now");
    var payload_node = ro.get_member ("payload");
    assert (payload_node != null);
    var payload_opt = ((!) payload_node).get_array ();
    assert (payload_opt != null);
    var payload = (!) payload_opt;
    assert (payload.get_length () == 1);
    var listen_node = payload.get_element (0);
    var listen_obj_opt = listen_node.get_object ();
    assert (listen_obj_opt != null);
    var listen_obj = (!) listen_obj_opt;
    assert (listen_obj.get_member ("listened_at") == null);
    var meta_node = listen_obj.get_member ("track_metadata");
    assert (meta_node != null);
    var meta_opt = ((!) meta_node).get_object ();
    assert (meta_opt != null);
    var meta = (!) meta_opt;
    assert (node_string (meta.get_member ("artist_name")) == "Artist");
    assert (node_string (meta.get_member ("track_name")) == "Track");
    assert (node_string (meta.get_member ("release_name")) == "Album");

    //  playing_now with empty album omits release_name.
    mock.set_response (200, "{\"status\":\"ok\"}");
    pr = yield client.submit_now_playing_async (token, "Artist", "Track", "");
    assert (pr.success);
    assert (!mock.last_body.contains ("release_name"));
    assert (!mock.last_body.contains ("listened_at"));

    //  single listen exact listened_at and release_name.
    mock.set_response (200, "{\"status\":\"ok\"}");
    int64 started = 1700001234;
    var sr = yield client.submit_single_listen_async (token, "Artist", "Track", "Album", started);
    assert (sr.success);
    assert (!mock.last_body.contains ("playing_now"));
    root = parse_json_obj (mock.last_body);
    assert (root != null);
    ro = (!) root;
    assert (node_string (ro.get_member ("listen_type")) == "single");
    payload_node = ro.get_member ("payload");
    assert (payload_node != null);
    payload_opt = ((!) payload_node).get_array ();
    assert (payload_opt != null);
    payload = (!) payload_opt;
    listen_node = payload.get_element (0);
    listen_obj_opt = listen_node.get_object ();
    assert (listen_obj_opt != null);
    listen_obj = (!) listen_obj_opt;
    assert (node_int (listen_obj.get_member ("listened_at")) == started);
    meta_node = listen_obj.get_member ("track_metadata");
    assert (meta_node != null);
    meta_opt = ((!) meta_node).get_object ();
    assert (meta_opt != null);
    meta = (!) meta_opt;
    assert (node_string (meta.get_member ("artist_name")) == "Artist");
    assert (node_string (meta.get_member ("track_name")) == "Track");
    assert (node_string (meta.get_member ("release_name")) == "Album");

    //  429 with rate-limit headers parsed and cooldown recommendation.
    mock.clear_headers ();
    mock.set_header ("X-RateLimit-Remaining", "0");
    mock.set_header ("X-RateLimit-Reset-In", "120");
    mock.set_header ("X-RateLimit-Reset", "1700000500");
    mock.set_header ("Retry-After", "30");
    mock.set_response (429, "{\"error\":\"Rate limit exceeded\"}");
    sr = yield client.submit_single_listen_async (token, "Artist", "Track", "Album", started);
    assert (!sr.success);
    assert (sr.status == 429);
    assert (sr.rate_limited);
    assert (sr.transient_error);
    assert (sr.error_message.length > 0);
    assert (sr.rate_limit_remaining == "0");
    assert (sr.rate_limit_reset_in == "120");
    assert (sr.rate_limit_reset == "1700000500");
    assert (sr.retry_after == "30");
    assert (sr.reset_in_seconds == 120);
    assert (sr.retry_after_seconds == 30);
    assert (sr.rate_limit_reset_unix == 1700000500);
    assert (client.compute_backoff_seconds (1, 429, sr.retry_after_seconds, sr.reset_in_seconds) == 120);

    //  401 submit result is non-transient (manager maps to needs_reauth).
    mock.clear_headers ();
    mock.set_response (401, "{\"error\":\"Invalid token\"}");
    sr = yield client.submit_single_listen_async (token, "Artist", "Track", "Album", started);
    assert (!sr.success);
    assert (sr.status == 401);
    assert (!sr.transient_error);
    assert (sr.error_message.length > 0);

    //  5xx is retryable.
    mock.set_response (503, "{\"error\":\"unavailable\"}");
    sr = yield client.submit_single_listen_async (token, "Artist", "Track", "Album", started);
    assert (!sr.success);
    assert (sr.status == 503);
    assert (sr.transient_error);

    //  network failure is transient and doesn't leak the token.
    var bad_client = new ListenBrainzClient ("agent", "http://127.0.0.1:1", 0);
    var bad = yield bad_client.validate_token_async (token);
    assert (!bad.valid);
    assert (bad.transient_error);
    assert (bad.status == 0);
    assert (bad.error_message.length > 0);
    assert (!bad.error_message.contains (token));
    mock.stop ();
    state.finish ();
}

private string node_string (Json.Node? node) {
    if (node == null)
        return "";
    return ((!) node).get_string () ?? "";
}

private int64 node_int (Json.Node? node) {
    if (node == null)
        return 0;
    return ((!) node).get_int ();
}

private void create_legacy_v1_db (string path) {
    Sqlite.Database db;
    int rc = Sqlite.Database.open_v2 (path, out db,
        Sqlite.OPEN_READWRITE | Sqlite.OPEN_CREATE, null);
    assert (rc == Sqlite.OK);
    string? err = null;
    rc = db.exec (
        "CREATE TABLE scrobble_queue (" +
        "id INTEGER PRIMARY KEY AUTOINCREMENT, " +
        "session_key TEXT NOT NULL UNIQUE, " +
        "artist TEXT NOT NULL DEFAULT '', " +
        "track TEXT NOT NULL DEFAULT '', " +
        "album TEXT NOT NULL DEFAULT '', " +
        "album_artist TEXT NOT NULL DEFAULT '', " +
        "duration_s INTEGER NOT NULL DEFAULT 0, " +
        "timestamp INTEGER NOT NULL DEFAULT 0, " +
        "attempts INTEGER NOT NULL DEFAULT 0, " +
        "next_retry_at INTEGER NOT NULL DEFAULT 0, " +
        "last_error TEXT NOT NULL DEFAULT '', " +
        "created_at INTEGER NOT NULL DEFAULT 0);" +
        "CREATE INDEX idx_scrobble_queue_retry ON scrobble_queue(next_retry_at, id);" +
        "INSERT INTO scrobble_queue " +
        "(session_key, artist, track, album, album_artist, duration_s, timestamp, attempts, " +
        "next_retry_at, last_error, created_at) VALUES " +
        "('legacy', 'OldArtist', 'OldTrack', 'OldAlbum', 'OldAA', 200, 1000000000, 2, 0, '', 123);" +
        "PRAGMA user_version = 1;", null, out err);
    assert (rc == Sqlite.OK);
}

private void test_queue_service_isolation_and_migration () {
    string dir = temp_dir ("queue-services");
    string path = dir + "/stats.db";
    var store = new StatsStore.with_path (path);
    assert (store.open ());
    assert (store.schema_version () == 2);

    var lf = make_scrobble ("same_key", 111);
    lf.artist = "LF Artist";
    var lb = make_scrobble ("same_key", 222);
    lb.artist = "LB Artist";
    lb.service = "listenbrainz";
    int64 lf_id = store.enqueue_scrobble (lf);
    int64 lb_id = store.enqueue_scrobble (lb);
    assert (lf_id > 0 && lb_id > 0 && lf_id != lb_id);
    assert (store.get_scrobble_count () == 1);
    assert (store.get_scrobble_count_for_service ("lastfm") == 1);
    assert (store.get_scrobble_count_for_service ("listenbrainz") == 1);

    var lf_rows = store.get_scrobbles (10);
    assert (lf_rows.length == 1);
    assert (lf_rows[0].service == "lastfm");
    assert (lf_rows[0].artist == "LF Artist");
    var lb_rows = store.get_scrobbles_for_service ("listenbrainz", 10);
    assert (lb_rows.length == 1);
    assert (lb_rows[0].service == "listenbrainz");
    assert (lb_rows[0].artist == "LB Artist");

    //  Due/filter/index by service; retry updates are service-scoped.
    assert (store.get_due_scrobbles_for_service ("lastfm", 1000, 50).length == 1);
    assert (store.get_due_scrobbles_for_service ("listenbrainz", 1000, 50).length == 1);
    assert (!store.update_scrobble_retry_for_service ("lastfm", lb_id, 1, 0, "wrong"));
    assert (store.update_scrobble_retry_for_service ("listenbrainz", lb_id, 3, 5000, "lb err"));
    assert (store.get_next_scrobble_retry_at_for_service ("lastfm") == 0);
    assert (store.get_next_scrobble_retry_at_for_service ("listenbrainz") == 5000);
    assert (store.get_due_scrobbles_for_service ("listenbrainz", 1000, 50).length == 0);
    assert (store.get_due_scrobbles_for_service ("lastfm", 1000, 50).length == 1);
    store.reset_scrobble_backoff_for_service ("lastfm");
    assert (store.get_due_scrobbles_for_service ("listenbrainz", 1000, 50).length == 0);
    store.reset_scrobble_backoff_for_service ("listenbrainz");
    assert (store.get_due_scrobbles_for_service ("listenbrainz", 1000, 50).length == 1);
    assert (!store.delete_scrobble_for_service ("lastfm", lb_id));
    assert (store.delete_scrobble_for_service ("listenbrainz", lb_id));
    assert (store.get_scrobble_count_for_service ("listenbrainz") == 0);
    assert (store.get_scrobble_count_for_service ("lastfm") == 1);
    store.clear_scrobbles ();
    assert (store.get_scrobble_count_for_service ("lastfm") == 0);
    lb = make_scrobble ("lb2", 333);
    lb.service = "listenbrainz";
    assert (store.enqueue_scrobble (lb) > 0);
    store.clear_scrobbles_for_service ("listenbrainz");
    assert (store.get_scrobble_count_for_service ("listenbrainz") == 0);
    //  The default old wrapper methods must not touch ListenBrainz rows.
    lb = make_scrobble ("lb3", 444);
    lb.service = "listenbrainz";
    assert (store.enqueue_scrobble (lb) > 0);
    store.clear_scrobbles ();
    assert (store.get_scrobble_count_for_service ("listenbrainz") == 1);
    store.close ();

    //  v1 -> v2 migration keeps old Last.fm rows and adds service column.
    string old_dir = temp_dir ("queue-migration");
    string old_path = old_dir + "/stats.db";
    create_legacy_v1_db (old_path);
    var migrated = new StatsStore.with_path (old_path);
    assert (migrated.open ());
    assert (migrated.schema_version () == 2);
    assert (migrated.get_scrobble_count_for_service ("lastfm") == 1);
    assert (migrated.get_scrobble_count_for_service ("listenbrainz") == 0);
    var migrated_rows = migrated.get_scrobbles (10);
    assert (migrated_rows.length == 1);
    assert (migrated_rows[0].service == "lastfm");
    assert (migrated_rows[0].session_key == "legacy");
    assert (migrated_rows[0].artist == "OldArtist");
    assert (migrated_rows[0].track == "OldTrack");
    assert (migrated_rows[0].attempts == 2);
    //  Same session_key can now coexist for ListenBrainz.
    var migrated_lb = make_scrobble ("legacy", 555);
    migrated_lb.service = "listenbrainz";
    migrated_lb.artist = "New LB Artist";
    assert (migrated.enqueue_scrobble (migrated_lb) > 0);
    assert (migrated.get_scrobble_count_for_service ("lastfm") == 1);
    assert (migrated.get_scrobble_count_for_service ("listenbrainz") == 1);
    //  Reopen is still at version 2 and keeps both.
    migrated.close ();
    migrated = new StatsStore.with_path (old_path);
    assert (migrated.open ());
    assert (migrated.schema_version () == 2);
    assert (migrated.get_scrobble_count_for_service ("lastfm") == 1);
    assert (migrated.get_scrobble_count_for_service ("listenbrainz") == 1);
    migrated.close ();
}

private async void test_credentials_listenbrainz_async (AsyncState state) {
    string dir = temp_dir ("creds-lb");
    string file_path = dir + "/lastfm-credentials.json";
    var file = File.new_for_path (file_path);
    var cred = new LastfmCredentials (file, true);
    assert (yield cred.load_async ());
    assert (yield cred.save_api_credentials_async ("0123456789abcdef0123456789abcdef", "lfsecret"));
    assert (yield cred.save_session_async ("lf_session", "lfuser"));
    assert (yield cred.save_listenbrainz_token_async ("lb_token_abc", "lbuser"));
    var text = "";
    uint8[] data;
    string? etag = null;
    file.load_contents (null, out data, out etag);
    var sb = new StringBuilder ();
    sb.append_len ((string) data, data.length);
    text = sb.str;
    assert (text.contains ("\"api_key\""));
    assert (text.contains ("\"listenbrainz_token\""));
    assert (text.contains ("lbuser"));
    var info = file.query_info (FileAttribute.UNIX_MODE, FileQueryInfoFlags.NONE);
    assert ((info.get_attribute_uint32 (FileAttribute.UNIX_MODE) & 0777) == 0600);
    var dir_file = File.new_for_path (dir);
    var dir_info = dir_file.query_info (FileAttribute.UNIX_MODE, FileQueryInfoFlags.NONE);
    assert ((dir_info.get_attribute_uint32 (FileAttribute.UNIX_MODE) & 0777) == 0700);

    var cred2 = new LastfmCredentials (file, true);
    assert (yield cred2.load_async ());
    assert (cred2.api_key == "0123456789abcdef0123456789abcdef");
    assert (cred2.session_key == "lf_session");
    assert (cred2.username == "lfuser");
    assert (cred2.listenbrainz_token == "lb_token_abc");
    assert (cred2.listenbrainz_username == "lbuser");

    //  Last.fm disconnect keeps ListenBrainz credentials.
    assert (yield cred2.clear_session_async ());
    var cred3 = new LastfmCredentials (file, true);
    assert (yield cred3.load_async ());
    assert (cred3.session_key == "");
    assert (cred3.api_key == "0123456789abcdef0123456789abcdef");
    assert (cred3.listenbrainz_token == "lb_token_abc");
    assert (cred3.listenbrainz_username == "lbuser");

    //  ListenBrainz disconnect keeps Last.fm credentials.
    assert (yield cred3.clear_listenbrainz_async ());
    var cred4 = new LastfmCredentials (file, true);
    assert (yield cred4.load_async ());
    assert (cred4.listenbrainz_token == "");
    assert (cred4.listenbrainz_username == "");
    assert (cred4.api_key == "0123456789abcdef0123456789abcdef");
    assert (cred4.api_secret == "lfsecret");

    //  Generic G4MUSIC_KEYRING=0 also selects file mode.
    string old_keyring = Environment.get_variable ("G4MUSIC_KEYRING") ?? "";
    string old_lf = Environment.get_variable ("G4MUSIC_LASTFM_KEYRING") ?? "";
    Environment.unset_variable ("G4MUSIC_LASTFM_KEYRING");
    Environment.set_variable ("G4MUSIC_KEYRING", "0", true);
    string dir2 = temp_dir ("creds-lb-env");
    var env_cred = new LastfmCredentials (File.new_for_path (dir2 + "/cred.json"));
    assert (env_cred.file_mode);
    if (old_keyring.length == 0)
        Environment.unset_variable ("G4MUSIC_KEYRING");
    else
        Environment.set_variable ("G4MUSIC_KEYRING", old_keyring, true);
    if (old_lf.length == 0)
        Environment.unset_variable ("G4MUSIC_LASTFM_KEYRING");
    else
        Environment.set_variable ("G4MUSIC_LASTFM_KEYRING", old_lf, true);

    //  Memory fallback covers ListenBrainz saves too and never writes a file.
    string dir3 = temp_dir ("creds-lb-memory");
    var nofile = File.new_for_path (dir3 + "/none.json");
    var mem = new LastfmCredentials (nofile, false, true);
    assert (yield mem.load_async ());
    assert (yield mem.save_listenbrainz_token_async ("tok", "user"));
    assert (mem.listenbrainz_token == "tok");
    assert (!mem.persistent);
    assert (!nofile.query_exists ());
    state.finish ();
}

private void end_lb_client (Object? obj, AsyncResult res) {
    test_lb_client_async.end (res);
}
private void test_case_lb_client () {
    var state = new AsyncState ();
    test_lb_client_async.begin (state, end_lb_client);
    run_state_loop (state);
}

private void end_credentials_lb (Object? obj, AsyncResult res) {
    test_credentials_listenbrainz_async.end (res);
}
private void test_case_credentials_lb () {
    var state = new AsyncState ();
    test_credentials_listenbrainz_async.begin (state, end_credentials_lb);
    run_state_loop (state);
}

private string write_text_file (string path, string content) {
    try {
        FileUtils.set_contents (path, content);
    } catch (Error e) {
        error ("write %s failed: %s", path, e.message);
    }
    return path;
}

private void test_legacy_migration () {
    string root = temp_dir ("migration");
    string data_base = root + "/data";
    string cache_base = root + "/cache";
    string legacy_id = "com.example.neiro.test.legacy";
    string new_id = "com.example.neiro.test.new";

    //  Fake legacy user files and caches.
    string legacy_data = data_base + "/" + legacy_id;
    string legacy_cache = cache_base + "/" + legacy_id;
    DirUtils.create_with_parents (legacy_data + "/subdir", 0700);
    DirUtils.create_with_parents (legacy_cache + "/lyrics", 0700);
    write_text_file (legacy_data + "/stats.db", "STATS-DB-V1");
    write_text_file (legacy_data + "/stats.db-wal", "WAL-FRAMES");
    write_text_file (legacy_data + "/lastfm-credentials.json", "{\"token\":\"abc\"}");
    write_text_file (legacy_data + "/.hidden-marker", "hidden");
    write_text_file (legacy_cache + "/playing.m3u", "file:///track1.mp3\n");
    write_text_file (legacy_cache + "/lyrics/ignore.txt", "cached lyric");

    //  Compile legacy and target GSettings schemas into an isolated source directory.
    string schema_dir = root + "/schemas";
    DirUtils.create_with_parents (schema_dir, 0700);
    string xml =
        "<schemalist>" +
        "<schema id=\"" + legacy_id + "\" path=\"/com/example/neiro/test/legacy/\">" +
        "<key name=\"music-dir\" type=\"s\"><default>''</default><summary>d</summary></key>" +
        "<key name=\"compact-playlist\" type=\"b\"><default>false</default><summary>d</summary></key>" +
        "<key name=\"legacy-only-key\" type=\"s\"><default>''</default><summary>d</summary></key>" +
        "</schema>" +
        "<schema id=\"" + new_id + "\" path=\"/com/example/neiro/test/new/\">" +
        "<key name=\"music-dir\" type=\"s\"><default>''</default><summary>d</summary></key>" +
        "<key name=\"compact-playlist\" type=\"b\"><default>false</default><summary>d</summary></key>" +
        "</schema></schemalist>";
    write_text_file (schema_dir + "/schemas.gschema.xml", xml);
    try {
        int status = 0;
        bool ok = Process.spawn_command_line_sync ("glib-compile-schemas \"" + schema_dir + "\"", null, null, out status);
        assert (ok && status == 0);
    } catch (Error e) {
        error ("glib-compile-schemas failed: %s", e.message);
    }

    var source = new SettingsSchemaSource.from_directory (schema_dir, null, true);
    var legacy_schema = source.lookup (legacy_id, true);
    var new_schema = source.lookup (new_id, true);
    assert (legacy_schema != null && new_schema != null);

    var legacy_settings = new Settings.full ((!) legacy_schema, null, null);
    legacy_settings.set_string ("music-dir", "/home/test/Music");
    legacy_settings.set_boolean ("compact-playlist", true);

    var target = new Settings.full ((!) new_schema, null, null);
    LegacyMigration.migrate (new_id, legacy_id, data_base, cache_base, source, target);

    //  1. Settings values migrated, unknown legacy-only key ignored safely.
    assert (target.get_string ("music-dir") == "/home/test/Music");
    assert (target.get_boolean ("compact-playlist"));

    //  2. Stats DB, WAL and credential fallback copied; hidden files and cache subdirs skipped.
    string new_data = data_base + "/" + new_id;
    string copied_db = "";
    FileUtils.get_contents (new_data + "/stats.db", out copied_db);
    assert (copied_db == "STATS-DB-V1");
    assert (FileUtils.test (new_data + "/stats.db-wal", FileTest.EXISTS));
    assert (FileUtils.test (new_data + "/lastfm-credentials.json", FileTest.EXISTS));
    assert (!FileUtils.test (new_data + "/.hidden-marker", FileTest.EXISTS));

    string new_cache = cache_base + "/" + new_id;
    string copied_m3u = "";
    FileUtils.get_contents (new_cache + "/playing.m3u", out copied_m3u);
    assert (copied_m3u.has_prefix ("file:///track1.mp3"));
    assert (!File.new_for_path (new_cache + "/lyrics").query_exists ());

    //  3. Idempotency: marker prevents old settings from overwriting later changes,
    //     and an existing target stats.db is never overwritten.
    target.set_string ("music-dir", "/home/test/NewMusic");
    legacy_settings.set_string ("music-dir", "/changed/again");
    write_text_file (new_data + "/stats.db", "STATS-DB-NEW");
    write_text_file (legacy_data + "/stats.db", "STATS-DB-OLD-2");
    LegacyMigration.migrate (new_id, legacy_id, data_base, cache_base, source, target);
    assert (target.get_string ("music-dir") == "/home/test/NewMusic");
    string after_db = "";
    FileUtils.get_contents (new_data + "/stats.db", out after_db);
    assert (after_db == "STATS-DB-NEW");

    //  4. Running with no legacy install present succeeds cleanly.
    LegacyMigration.migrate ("com.example.neiro.test.nonexistent", "com.example.missing.legacy",
                             root + "/empty_data", root + "/empty_cache", source, target);
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/migration/legacy_gapless", test_legacy_migration);
    Test.add_func ("/listen/thresholds", test_thresholds);
    Test.add_func ("/listen/tracker/threshold", test_tracker_threshold_boundaries);
    Test.add_func ("/listen/tracker/pause_seek", test_tracker_pause_seek);
    Test.add_func ("/listen/tracker/switch_loop_metadata", test_tracker_switch_loop_metadata);
    Test.add_func ("/listen/tracker/duration", test_tracker_duration_freshness);
    Test.add_func ("/listen/tracker/stall_rounds", test_tracker_stall_and_rounds);
    Test.add_func ("/listen/tracker/no_replay_eos", test_tracker_no_replay_eos);
    Test.add_func ("/listen/store/ranges", test_store_ranges_and_persistence);
    Test.add_func ("/listen/store/top", test_store_top_and_breakdown);
    Test.add_func ("/listen/store/queue", test_store_queue_and_limits);
    Test.add_func ("/listen/store/calendar_edges", test_store_calendar_edges);
    Test.add_func ("/listen/policy", test_policy);
    Test.add_func ("/listen/policy/reschedule", test_policy_reschedule);
    Test.add_func ("/listen/signature", test_signature_and_encoding);
    Test.add_func ("/listen/auth_generation", test_auth_generation_helper);
    Test.add_func ("/lastfm/client/token_session", test_case_token_session);
    Test.add_func ("/lastfm/auth/loopback", test_case_loopback);
    Test.add_func ("/lastfm/client/scrobble", test_case_scrobble);
    Test.add_func ("/lastfm/client/errors_throttle", test_case_errors);
    Test.add_func ("/lastfm/credentials/file", test_case_credentials_file);
    Test.add_func ("/lastfm/credentials/memory_fallback", test_case_credentials_memory);
    Test.add_func ("/lastfm/policy/headers", test_lb_policy_and_headers);
    Test.add_func ("/listenbrainz/client", test_case_lb_client);
    Test.add_func ("/listenbrainz/queue_isolation_migration", test_queue_service_isolation_and_migration);
    Test.add_func ("/listenbrainz/credentials", test_case_credentials_lb);
    return Test.run ();
}
