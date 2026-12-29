namespace G4 {

    namespace SearchMode {
        public const uint ANY = 0;
        public const uint ALBUM = 1;
        public const uint ARTIST = 2;
        public const uint TITLE = 3;
    }

    public const string[] SORT_MODE_ICONS = {
        "media-optical-cd-audio-symbolic",  // ALBUM
        "system-users-symbolic",            // ARTIST
        "avatar-default-symbolic",          // ARTIST_ALBUM
        "folder-music-symbolic",            // TITLE
        "document-open-recent-symbolic",    // RECENT
        "media-playlist-shuffle-symbolic",  // SHUFFLE
    };

    namespace StackFlags {
        public const uint FIRST = 1;
        public const uint ARTISTS = 1;
        public const uint ALBUMS = 2;
        public const uint PLAYLISTS = 3;
        public const uint LAST = 4;
    }

    [GtkTemplate (ui = "/com/github/neithern/g4music/gtk/store-panel.ui")]
    public class StorePanel : Gtk.Box, SizeWatcher {
        [GtkChild]
        public unowned Gtk.HeaderBar header_bar;
        [GtkChild]
        public unowned Gtk.Label indicator;
        [GtkChild]
        private unowned Gtk.MenuButton sort_btn;
        [GtkChild]
        private unowned Gtk.ToggleButton search_btn;
        [GtkChild]
        private unowned Gtk.SearchBar search_bar;
        [GtkChild]
        private unowned Gtk.SearchEntry search_entry;
        [GtkChild]
        private unowned Gtk.Stack stack_view;

        private Stack _album_stack = new Stack ();
        private Stack _artist_stack = new Stack ();
        private Stack _playlist_stack = new Stack ();
        private MiniBar _mini_bar = new MiniBar ();
        private Gtk.StackSwitcher _switcher_top = new Gtk.StackSwitcher ();
        private Gtk.StackSwitcher _switcher_btm = new Gtk.StackSwitcher ();

        private Application _app;
        private Leaflet _leaflet;
        private LyricsView _lyrics_view_wide = new LyricsView ();
        private LyricsView _lyrics_view_narrow = new LyricsView ();
        private Gtk.Revealer _lyrics_revealer_wide;
        private Gtk.Revealer _lyrics_revealer_narrow;
        private MusicList _album_list;
        private MusicList _artist_list;
        private MusicList _current_list;
        private LibraryMusicList _library_list;
        private QueueMusicList _queue_list;
        private StatsPage _stats_page;
        private MusicLibrary _library;
        private string? _library_uri = null;
        private Gdk.Paintable _loading_paintable;
        private uint _search_mode = SearchMode.ANY;
        private string _search_text = "";
        private bool _size_allocated = false;
        private uint _sort_mode = -1;
        private bool _updating_store = false;

        public StorePanel (Application app, Window win, Leaflet leaflet) {
            _app = app;
            _leaflet = leaflet;
            _library = app.loader.library;
            margin_bottom = 6;

            var thumbnailer = app.thumbnailer;
            thumbnailer.pango_context = get_pango_context ();
            thumbnailer.scale_factor = this.scale_factor;
            _loading_paintable = thumbnailer.create_simple_text_paintable ("...", Thumbnailer.ICON_SIZE);

            search_btn.toggled.connect (on_search_btn_toggled);
            search_bar.key_capture_widget = win.content;
            search_entry.search_changed.connect (on_search_text_changed);

            _library_list = create_library_music_list ();
            _library_list.update_store ();
            _current_list = _library_list;
            stack_view.add_titled (_library_list, PageName.PLAYING, _("Library")).icon_name = "user-home-symbolic";

            _queue_list = create_queue_music_list ();
            _playlist_stack.add (_queue_list, PageName.PLAYLIST);
            _playlist_stack.bind_property ("visible-child", this, "visible-child");
            stack_view.add_titled (_playlist_stack.widget, PageName.PLAYLIST, _("Playlists")).icon_name = "view-list-symbolic";

            _artist_list = create_artist_list ();
            _artist_stack.add (_artist_list, PageName.ARTIST);
            _artist_stack.bind_property ("visible-child", this, "visible-child");
            stack_view.add_titled (_artist_stack.widget, PageName.ARTIST, _("Artists")).icon_name = "system-users-symbolic";

            _album_list = create_album_list ();
            _album_stack.add (_album_list, PageName.ALBUM);
            _album_stack.bind_property ("visible-child", this, "visible-child");
            stack_view.add_titled (_album_stack.widget, PageName.ALBUM, _("Albums")).icon_name = "drive-multidisk-symbolic";

            _stats_page = new StatsPage (app);
            stack_view.add_titled (_stats_page, PageName.STATS, _("Stats")).icon_name = "document-open-recent-symbolic";

            stack_view.transition_type = Gtk.StackTransitionType.SLIDE_LEFT_RIGHT;
            stack_view.bind_property ("visible-child", this, "visible-child");

            _lyrics_view_wide.bind (app.lyrics);
            _lyrics_view_narrow.bind (app.lyrics);
            //  Only the strips follow this preference; the playing page keeps
            //  its three-line context.
            app.settings.bind ("lyrics-single-line", _lyrics_view_wide, "single-line", SettingsBindFlags.DEFAULT);
            app.settings.bind ("lyrics-single-line", _lyrics_view_narrow, "single-line", SettingsBindFlags.DEFAULT);
            //  The role swap applies to every surface: the strips bind it here,
            //  the playing page binds it in its own panel.
            app.settings.bind ("lyrics-translation-primary", _lyrics_view_wide, "translation-primary", SettingsBindFlags.DEFAULT);
            app.settings.bind ("lyrics-translation-primary", _lyrics_view_narrow, "translation-primary", SettingsBindFlags.DEFAULT);
            _lyrics_view_wide.seek_requested.connect ((position) => _app.player.seek ((Gst.ClockTime) (position * 1000)));
            _lyrics_view_narrow.seek_requested.connect ((position) => _app.player.seek ((Gst.ClockTime) (position * 1000)));

            _lyrics_revealer_wide = create_lyrics_revealer (_lyrics_view_wide, 184);
            append (_lyrics_revealer_wide);
            _lyrics_revealer_narrow = create_lyrics_revealer (_lyrics_view_narrow, 168);
            append (_lyrics_revealer_narrow);
            leaflet.notify["folded"].connect (update_lyrics_views);
            app.settings.changed["lyrics-enabled"].connect (update_lyrics_views);
            app.lyrics.lyrics_changed.connect (on_lyrics_changed);
            app.lyrics.notify["loading"].connect (on_lyrics_loading_changed);

            var mini_revealer = new Gtk.Revealer ();
            mini_revealer.child = _mini_bar;
            mini_revealer.transition_type = Gtk.RevealerTransitionType.SLIDE_UP;
            _mini_bar.activated.connect (leaflet.push);
            append (mini_revealer);
            leaflet.bind_property ("folded", mini_revealer, "reveal-child", BindingFlags.SYNC_CREATE);
            leaflet.bind_property ("folded", header_bar, "show-title-buttons");

            var top_revealer = new NarrowBar ();
            top_revealer.child = _switcher_top;
            _switcher_top.stack = stack_view;
            fix_switcher_style (_switcher_top);
            header_bar.pack_end (top_revealer);

            var btm_revealer = new Gtk.Revealer ();
            btm_revealer.child = _switcher_btm;
            btm_revealer.transition_type = Gtk.RevealerTransitionType.SLIDE_UP;
            append (btm_revealer);
            top_revealer.bind_property ("reveal", btm_revealer, "reveal-child", BindingFlags.INVERT_BOOLEAN);

            _switcher_btm.margin_top = 2;
            _switcher_btm.margin_start = 6;
            _switcher_btm.margin_end = 6;
            _switcher_btm.stack = stack_view;
            fix_switcher_style (_switcher_btm);

            app.music_changed.connect (on_music_changed);
            app.music_library_changed.connect (on_music_library_changed);
            app.playlist_added.connect (on_playlist_added);
            app.thumbnail_changed.connect (on_thumbnail_changed);
            app.settings.changed["artist-page-songs"].connect (refresh_artist_root_pages);

            var settings = app.settings;
            settings.bind ("sort-mode", this, "sort-mode", SettingsBindFlags.DEFAULT);
            _library_uri = settings.get_string ("library-uri");
            initialize_library_page ();
            update_lyrics_views ();
        }

        public MusicList current_list {
            get {
                return _current_list;
            }
        }

        public bool modified {
            get {
                return _current_list.modified;
            }
            set {
                indicator.visible = _current_list.modified;
                root.action_set_enabled (ACTION_WIN + ACTION_SAVE_LIST, _current_list.modified);
            }
        }

        public uint sort_mode {
            get {
                return _sort_mode;
            }
            set {
                _sort_mode = value;
                if (value < SORT_MODE_ICONS.length)
                    sort_btn.set_icon_name (SORT_MODE_ICONS[value]);
                if (_library_list.get_height () > 0)
                    _library_list.create_factory ();
                sort_music_store (_library_list.data_store, value);
            }
        }

        public Gtk.Widget visible_child {
            set {
                if (_size_allocated) {
                    update_visible_stack ();
                }
                save_if_modified (true);

                if (value == stack_view.visible_child) {
                    var stack = get_current_stack ();
                    if (stack != null)
                        value = ((!)stack).visible_child;
                }
                if (value is MusicList) {
                    var list = _current_list = (MusicList) value;
                    search_btn.visible = true;
                    indicator.visible = _current_list.modified;
                    sort_btn.visible = _current_list == _library_list;
                    _search_mode = SearchMode.ANY;
                    on_search_btn_toggled ();

                    var scroll = !_overlayed_lists.remove (list);
                    set_to_current_music (scroll);
                } else if (value == _stats_page) {
                    sort_btn.visible = false;
                    search_btn.visible = false;
                    indicator.visible = false;
                    if (search_btn.active)
                        search_btn.active = false;
                }
                save_current_page ();
            }
        }

        public void first_allocated () {
            // Delay set model after the window size allocated to avoid showing slowly
            _size_allocated = true;
        }

        public void remove_from_list (Music music) {
            uint position = -1;
            if (_current_list.data_store.find (music, out position)) {
                _current_list.data_store.remove (position);
                _current_list.modified = true;
            }
        }

        public bool save_if_modified (bool prompt = true, VoidFunc? done = null) {
            if (_app.list_modified)
                _queue_list.modified = true;
            if (_current_list != _queue_list) {
                _queue_list.save_if_modified.begin (false, (obj, res) => _queue_list.save_if_modified.end (res));
            }
            if (_current_list.modified) {
                _current_list.save_if_modified.begin (prompt, (obj, res) => {
                    var ret = _current_list.save_if_modified.end (res);
                    if (ret != Result.FAILED) {
                        _current_list.modified = false;
                        if (done != null)
                            ((!)done) ();
                    }
                });
                return true;
            }
            return false;
        }

        public void set_mini_cover (Gdk.Paintable? cover) {
            _mini_bar.cover = cover;
        }

        public void size_to_change (int width, int height) {
        }

        public void start_search (string text, uint mode = SearchMode.ANY) {
            if (stack_view.visible_child == _stats_page)
                return;
            switch (mode) {
                case SearchMode.ALBUM:
                    stack_view.visible_child = _album_stack.widget;
                    break;
                case SearchMode.ARTIST:
                    stack_view.visible_child = _artist_stack.widget;
                    break;
                case SearchMode.TITLE:
                    stack_view.visible_child = _library_list;
                    break;
            }

#if GTK_4_10
            var delay = search_entry.search_delay;
            search_entry.search_delay = 0;
            run_idle_once (() => search_entry.search_delay = delay);
#endif
            search_entry.text = text;
            search_entry.select_region (0, -1);
            search_btn.active = true;
            _search_mode = mode;
        }

        public bool toggle_search () {
            if (stack_view.visible_child == _stats_page)
                return false;
            search_btn.active = ! search_btn.active;
            return search_btn.active;
        }

        private Gtk.Revealer create_lyrics_revealer (LyricsView view, int height) {
            view.height_request = height;
            view.hexpand = true;
            view.margin_start = 12;
            view.margin_end = 12;
            var revealer = new Gtk.Revealer ();
            revealer.child = view;
            revealer.transition_type = Gtk.RevealerTransitionType.SLIDE_UP;
            revealer.transition_duration = 200;
            return revealer;
        }

        private void update_lyrics_views () {
            var enabled = _app.settings.get_boolean ("lyrics-enabled");
            var show = enabled && (_app.lyrics.lyric != null || _app.lyrics.loading);
            var folded = _leaflet.folded;
            _lyrics_revealer_wide.set_reveal_child (show && !folded);
            _lyrics_revealer_narrow.set_reveal_child (show && folded);
        }

        private void on_lyrics_changed (Music? music, Lyric? lyric) {
            update_lyrics_views ();
        }

        private void on_lyrics_loading_changed (Object obj, ParamSpec pspec) {
            update_lyrics_views ();
        }

        private void bind_music_list_properties (MusicList list, bool editable = false) {
            _app.settings.bind ("compact-playlist", list, "compact-list", SettingsBindFlags.DEFAULT);
            _app.settings.bind ("single-click-activate", list, "single-click-activate", SettingsBindFlags.DEFAULT);
            if (list.item_type != typeof (Music))
                _app.settings.bind ("grid-mode", list, "grid-mode", SettingsBindFlags.DEFAULT);
            if (editable)
                list.bind_property ("modified", this, "modified");
        }

        private MusicList create_album_list (Artist? artist = null) {
            var list = new MusicList (_app, typeof (Album), artist);
            list.item_activated.connect ((position, obj) => create_stack_page (artist, obj as Album));
            list.item_binded.connect ((item) => {
                var cell = (MusicWidget) item.child;
                var album = (Album) item.item;
                var album_artist = album.album_artist;
                cell.music = album;
                cell.paintable = _loading_paintable;
                cell.title = album.album;
                var subtitle = album.get_date_string ();
                if (artist == null && album_artist.length > 0)
                    subtitle = album_artist + " " + subtitle;
                cell.subtitle = subtitle.length > 0 ? subtitle : " ";
            });
            bind_music_list_properties (list);
            return list;
        }

        private MusicList create_artist_list () {
            var list = new MusicList (_app, typeof (Artist));
            list.item_activated.connect ((position, obj) => create_stack_page (obj as Artist));
            list.item_binded.connect ((item) => {
                var cell = (MusicWidget) item.child;
                var artist = (Artist) item.item;
                cell.cover.ratio = 0.5;
                cell.music = artist;
                cell.paintable = _loading_paintable;
                cell.title = artist.artist;
                cell.subtitle = "";
            });
            bind_music_list_properties (list);
            return list;
        }

        private MusicList create_music_list (Album album, bool from_artist = false) {
            var is_playlist = album is Playlist;
            var is_artist_playlist = is_playlist && from_artist;
            var sort_mode = is_artist_playlist ? SortMode.ALBUM : SortMode.TITLE;
            var list = new MusicList (_app, typeof (Music), album, is_playlist);
            list.item_activated.connect ((position, obj) => play_current_list ((int) position));
            list.item_binded.connect ((item) => {
                var entry = (MusicEntry) item.child;
                var music = (Music) item.item;
                entry.paintable = _loading_paintable;
                entry.set_titles (music, sort_mode);
            });
            bind_music_list_properties (list, is_playlist);
            return list;
        }

        private LibraryMusicList create_library_music_list () {
            var list = new LibraryMusicList (_app);
            list.item_activated.connect ((position, obj) => play_current_list ((int) position));
            list.item_binded.connect ((item) => {
                var entry = (MusicEntry) item.child;
                var music = (Music) item.item;
                entry.paintable = _loading_paintable;
                entry.set_titles (music, _sort_mode);
            });
            bind_music_list_properties (list);
            return list;
        }

        private QueueMusicList create_queue_music_list () {
            var list = new QueueMusicList (_app);
            list.item_activated.connect ((position, obj) => play_current_list ((int) position, obj));
            list.item_binded.connect ((item) => {
                var entry = (MusicEntry) item.child;
                var music = (Music) item.item;
                entry.paintable = _loading_paintable;
                entry.set_titles (music, _sort_mode);
            });
            bind_music_list_properties (list, true);
            return list;
        }

        private Gtk.Box create_title_bar (string title, string? icon_name = null, Playlist? plist = null) {
            var label = new Gtk.Label (title);
            label.ellipsize = Pango.EllipsizeMode.MIDDLE;
            var icon = new Gtk.Image.from_icon_name (icon_name);
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            box.halign = Gtk.Align.CENTER;
            box.hexpand = true;
            box.append (icon);
            box.append (label);
            if (plist != null && ((!)plist).list_uri.length > 0) {
                var playlist = (!)plist;
                var entry = new Gtk.Entry ();
                entry.max_width_chars = 1024;
                entry.text = title;
                entry.visible = false;
                entry.activate.connect (() => {
                    entry.visible = false;
                    label.visible = true;
                    var text = entry.text;
                    if (text.length > 0 && text != playlist.title) {
                        _app.rename_playlist_async.begin (playlist, text, (obj, res) => {
                            var ret = _app.rename_playlist_async.end (res);
                            if (ret)
                                label.label = playlist.title;
                        });
                    }
                });
                var event = new Gtk.EventControllerKey ();
                event.key_pressed.connect ((keyval, keycode, state) => {
                    if (keyval == Gdk.Key.Escape) {
                        entry.visible = false;
                        label.visible = true;
                        return true;
                    }
                    return false;
                });
                entry.add_controller (event);
                make_widget_clickable (label).released.connect (() => {
                    entry.text = label.label;
                    entry.visible = true;
                    entry.grab_focus ();
                    label.visible = false;
                });
                box.append (entry);
            }

            var header = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            header.hexpand = true;
            header.add_css_class ("flat");
            header.add_css_class ("toolbar");
            header.append (box);
            return header;
        }

        private GenericSet<unowned MusicList> _overlayed_lists = new GenericSet<unowned MusicList> (direct_hash, direct_equal);

        private MusicList create_artist_music_list (Artist artist) {
            var list = new ArtistMusicList (_app, artist);
            list.item_activated.connect ((position, obj) => play_current_list ((int) position));
            list.item_binded.connect ((item) => {
                var entry = (MusicEntry) item.child;
                var music = (Music) item.item;
                entry.paintable = _loading_paintable;
                entry.set_titles (music, SortMode.TITLE);
            });
            bind_music_list_properties (list);
            return list;
        }

        private void update_artist_view_toggle_icon (Gtk.ToggleButton btn) {
            btn.icon_name = btn.active ? "view-list-symbolic" : "media-optical-cd-audio-symbolic";
        }

        private MusicList create_artist_root_page (Artist artist) {
            var songs_mode = _app.settings.get_boolean ("artist-page-songs");
            var mlist = songs_mode ? create_artist_music_list (artist) : create_album_list (artist);
            mlist.update_store ();

            var header = create_title_bar (artist.title, "system-users-symbolic");
            var back_btn = new Gtk.Button.from_icon_name ("go-previous-symbolic");
            back_btn.tooltip_text = _("Back");
            back_btn.clicked.connect (_artist_stack.pop);
            header.prepend (back_btn);

            var split_btn = new Adw.SplitButton ();
            split_btn.icon_name = "media-playback-start-symbolic";
            split_btn.tooltip_text = _("Play");
            split_btn.clicked.connect (() => open_page (build_library_uri (artist, null), true));
            split_btn.menu_model = create_menu_for_artist (artist);
            (split_btn.menu_model as Menu)?.remove (0); // Play
            header.append (split_btn);

            var view_btn = new Gtk.ToggleButton ();
            view_btn.add_css_class ("flat");
            view_btn.valign = Gtk.Align.CENTER;
            view_btn.tooltip_text = _("Switch between songs and albums");
            _app.settings.bind ("artist-page-songs", view_btn, "active", SettingsBindFlags.DEFAULT);
            update_artist_view_toggle_icon (view_btn);
            view_btn.notify["active"].connect (() => update_artist_view_toggle_icon (view_btn));
            header.append (view_btn);

            mlist.prepend (header);
            return mlist;
        }

        private void refresh_artist_root_pages () {
            var children = _artist_stack.get_children ();
            foreach (var child in children) {
                var mlist = child as MusicList;
                if (mlist != null && ((!)mlist).music_node is Artist) {
                    var m = (!)mlist;
                    var ar = m.music_node as Artist;
                    if (ar != null)
                        _artist_stack.replace_child (m, create_artist_root_page ((!)ar));
                }
            }
        }

        private void create_stack_page (Artist? artist, Album? album = null) {
            if (artist != null && album == null) {
                var artist_mlist = create_artist_root_page ((!)artist);
                if (_artist_stack.animate_transitions && _artist_stack.visible_child == _current_list)
                    _overlayed_lists.add (_current_list);
                _artist_stack.add (artist_mlist, artist?.artist_name);
                return;
            }

            var album_mode = album != null;
            var artist_mode = artist != null;
            var playlist_mode = album is Playlist;
            var mlist = create_music_list ((!)album, artist_mode);
            mlist.update_store ();

            var icon_name = (album is Playlist) ? "x-office-document-symbolic" : "media-optical-cd-audio-symbolic";
            var title = (album_mode ? album?.title : artist?.title) ?? "";
            var header = create_title_bar (title, icon_name, album as Playlist);
            mlist.prepend (header);

            var stack = artist_mode ? _artist_stack : playlist_mode ? _playlist_stack : _album_stack;
            var back_btn = new Gtk.Button.from_icon_name ("go-previous-symbolic");
            back_btn.tooltip_text = _("Back");
            back_btn.clicked.connect (stack.pop);
            header.prepend (back_btn);

            var key_length = album?.album_key?.length ?? 0;
            if (artist_mode || key_length > 0) {
                var split_btn = new Adw.SplitButton ();
                split_btn.icon_name = "media-playback-start-symbolic";
                split_btn.tooltip_text = _("Play");
                split_btn.clicked.connect (() => open_page (build_library_uri (artist, album), true));
                if (artist != null)
                    split_btn.menu_model = (album == null || album is Playlist) ? create_menu_for_artist ((!)artist) : create_menu_for_album ((!)album);
                else if (album != null)
                    split_btn.menu_model = create_menu_for_album ((!)album);
                (split_btn.menu_model as Menu)?.remove (0); // Play
                header.append (split_btn);
            }

            if (stack.animate_transitions && stack.visible_child == _current_list)
                _overlayed_lists.add (_current_list);
            stack.add (mlist, album_mode ? album?.album_key : artist?.artist_name);
        }

        private Stack? get_current_stack () {
            var child = stack_view.visible_child;
            if (_artist_stack.widget == child)
                return _artist_stack;
            else if (_album_stack.widget == child)
                return _album_stack;
            else if (_playlist_stack.widget == child)
                return _playlist_stack;
            return null;
        }

        private void initialize_library_page () {
            if (_library_uri != null) {
                open_page ((!)_library_uri);
                if (!_library.empty) {
                    _library_uri = null;
                    set_to_current_music ();
                }
            }
        }

        private void save_current_page () {
            var paths = new GenericArray<string> (4);
            var stack = get_current_stack ();
            if (stack != null) {
                ((!)stack).get_visible_names (paths);
            } else {
                paths.add (stack_view.get_visible_child_name () ?? "");
            }
            var uri = build_library_uri_from_sa (paths.data);
            _app.settings.set_string ("library-uri", uri);
        }

        public bool open_page (string uri, bool play_now = false, bool shuffle = false) {
            string? ar = null, al = null, pl = null, page = null;
            if (parse_library_uri (uri, out ar, out al, out pl, out page)) {
                stack_view.transition_type = Gtk.StackTransitionType.NONE;
                stack_view.visible_child_name = (!)page;
                stack_view.transition_type = Gtk.StackTransitionType.SLIDE_LEFT_RIGHT;
                if ((!)page == PageName.STATS)
                    return true;
                var stk = get_current_stack ();
                if (stk != null) {
                    var stack = (!)stk;
                    stack.animate_transitions = false;
                    Artist? artist = null;
                    Album? album = null;
                    if (ar != null) {
                        artist = _library.get_artist ((!)ar);
                        if (artist != null) {
                            if (stack.get_child_by_name (((!)artist).artist) == null) {
                                create_stack_page (artist);
                            }
                            if (al != null && ((!)al).length > 0) {
                                album = ((!)artist)[(!)al];
                            } else {
                                //  The artist root page shows either songs or albums per setting.
                                var root_list = stack.get_child_by_name (((!)artist).artist) as MusicList;
                                if (root_list != null) {
                                    var rl = (!)root_list;
                                    rl.update_store ();
                                    if (play_now && rl.playable) {
                                        if (shuffle)
                                            sort_music_store (rl.data_store, SortMode.SHUFFLE);
                                        stack.visible_child = rl;
                                        _current_list = rl;
                                        play_current_list ();
                                    }
                                }
                                if (play_now && (root_list == null || !((!)root_list).playable)) {
                                    var playlist = ((!)artist).to_playlist ();
                                    if (shuffle) {
                                        Music.shuffle_order (playlist.items);
                                        playlist.items.sort (Music.compare_by_order);
                                    }
                                    _app.current_item = _app.insert_after_current (playlist);
                                    if (!_app.player.playing)
                                        _app.player.play ();
                                }
                            }
                        }
                    } else if (al != null) {
                        album = _library.get_album ((!)al);
                    } else if (pl != null) {
                        album = _library.get_playlist ((!)pl);
                    }
                    if (album != null && stack.get_child_by_name (((!)album).album_key) == null) {
                        var visible = stack.visible_child;
                        if (visible != _queue_list && ((visible as MusicList)?.playable ?? false))
                            stack.pop ();
                        create_stack_page (artist, album);
                    }
                    ((!)stack).animate_transitions = true;
                    if (album != null) {
                        if (shuffle) {
                            sort_music_store (_current_list.data_store, SortMode.SHUFFLE);
                        } else {
                            ((!)album).overwrite_to (_current_list.data_store);
                        }
                        if (play_now) {
                            play_current_list ();
                        }
                    }
                    return true;
                }
            }
            return false;
        }

        public int open_next_playable_page () {
            var stk = get_current_stack ();
            if (stk != null && !_updating_store && _current_list != _queue_list) {
                var stack = (!)stk;
                if (_current_list.music_node is Playlist) {
                    pop_page_without_animation (stack);
                    if (_current_list.music_node is Artist)
                        pop_page_without_animation (stack);
                } else if (_current_list.set_to_current_item (false) >= (int) _current_list.visible_count - 1) {
                    pop_page_without_animation (stack);
                    if (_current_list.set_to_current_item (false) >= (int) _current_list.visible_count - 1) {
                        pop_page_without_animation (stack);
                    }
                }
                if (!_current_list.playable) {
                    var index = _current_list.set_to_current_item ();
                    _current_list.activate_item (index < (int) _current_list.visible_count - 1 ? index + 1 : 0);
                    if (!_current_list.playable)
                        _current_list.activate_item (0);
                }
                if (_current_list.playable) {
                    var playlist = _current_list.get_as_playlist ();
                    _app.insert_to_queue (playlist);
                }
            }

            var index = _app.current_item + 1;
            return index < (int) _app.current_list.get_n_items () ? index : 0;
        }

        public void open_playing_page () {
            var on_queue = stack_view.visible_child == _playlist_stack.widget && _current_list == _queue_list;
            if (_playlist_stack.visible_child != _queue_list)
                _playlist_stack.visible_child = _queue_list;
            if (stack_view.visible_child != _playlist_stack.widget)
                stack_view.visible_child = _playlist_stack.widget;
            if (on_queue)
                set_to_current_music ();
        }

        private void on_music_changed (Music? music) {
            if (_current_list.playable) {
                _current_list.current_node = music;
            } else if (_current_list.item_type == typeof (Artist)) {
                Artist? artist = null;
                if (music != null) {
                    foreach (var artist_name in ((!)music).get_individual_artists ()) {
                        artist = _library.get_artist (artist_name);
                        if (artist != null)
                            break;
                    }
                }
                _current_list.current_node = artist;
            } else if (_current_list.item_type == typeof (Album)) {
                var album = music?.album_key ?? "";
                var artist = _current_list.music_node as Artist;
                _current_list.current_node = artist != null ? ((!)artist)[album] : _library.get_album (album);
            }
            _mini_bar.title = music?.title ?? "";

            var scroll = _current_list.dropping_item == -1 && !_current_list.multi_selection;
            _current_list.set_to_current_item (scroll);
        }

        private Gtk.Bitset _changing_stacks = new Gtk.Bitset.empty ();

        private void on_music_library_changed (bool external) {
            _queue_list.modified |= _app.list_modified;
            if (external) {
                _library_list.update_store ();
                _changing_stacks.add_range (StackFlags.FIRST, StackFlags.LAST - StackFlags.FIRST);
                if (_size_allocated) {
                    update_visible_stack ();
                    initialize_library_page ();
                }
            }
        }

        private void on_playlist_added (Playlist playlist) {
            var children = _playlist_stack.get_children ();
            for (var i = 0; i < children.length; i++) {
                var list = children[i] as MusicList;
                if (list == null)
                    continue;
                var node = ((!)list).music_node;
                if (node != null && node is Playlist) {
                    var pl = (Playlist) node;
                    if (strcmp (playlist.list_uri, pl.list_uri) == 0)
                        playlist.overwrite_to (((!)list).data_store);
                }
            }
        }

        private void on_search_btn_toggled () {
            if (search_btn.active) {
                search_entry.grab_focus ();
            }
            on_search_text_changed ();
        }

        private bool on_search_match (Object obj) {
            unowned var music = (Music) obj;
            unowned var text = _search_text;
            switch (_search_mode) {
                case SearchMode.ALBUM:
                    return Search.match (text, music.album);
                case SearchMode.ARTIST:
                    return Search.match (text, music.artist)
                        || Search.match (text, music.album_artist)
                        || ((music as Artist)?.find_by_partial_artist (text) != null);
                case SearchMode.TITLE:
                    return Search.match (text, music.title);
                default:
                    return Search.match (text, music.album)
                        || Search.match (text, music.album_artist)
                        || Search.match (text, music.artist)
                        || Search.match (text, music.title);
            }
        }

        private void on_search_text_changed () {
            _search_text = search_entry.text;
            parse_search_mode (ref _search_text, ref _search_mode);
            if (_current_list == _album_list) {
                _search_mode = SearchMode.ALBUM;
            } else if (_current_list == _artist_list) {
                _search_mode = SearchMode.ARTIST;
            }

            var model = _current_list.filter_model;
            if (search_btn.active && model.get_filter () == null) {
                model.set_filter (new Gtk.CustomFilter (on_search_match));
            } else if (!search_btn.active && model.get_filter () != null) {
                model.set_filter (null);
            }
            model.get_filter ()?.changed (Gtk.FilterChange.DIFFERENT);
        }

        private void on_thumbnail_changed (Music music, Gdk.Paintable paintable) {
            _current_list.update_item_cover (music, paintable);
        }

        private void play_current_list (int index = 0, Object? obj = null) {
            if (_current_list == _queue_list) {
                var music = obj as Music;
                if (music != null) {
                    var model = _app.current_list;
                    var count = (int) model.get_n_items ();
                    for (var i = 0; i < count; i++) {
                        if (model.get_item ((uint) i) == music) {
                            _app.play_queue_item (i);
                            break;
                        }
                    }
                }
            } else if (_current_list.playable) {
                var playlist = _current_list.get_as_playlist ();
                _app.current_item = _app.insert_after_current (playlist) + index;
            }
            if (!_app.player.playing) {
                _app.player.play ();
            }
        }

        private void pop_page_without_animation (Stack stack) {
            var animate = stack.animate_transitions;
            stack.animate_transitions = false;
            stack.pop ();
            stack.animate_transitions = animate;
        }

        private void set_to_current_music (bool scroll = true) {
            on_music_changed (_app.current_music);
            _current_list.set_to_current_item (scroll);
        }

        private void update_stack_pages (Stack stack) {
            var children = stack.get_children ();
            for (var i = children.length - 1; i >= 0; i--) {
                var mlist = (MusicList) children[i];
                if (mlist.music_node != null && mlist.update_store () == 0)
                    pop_page_without_animation (stack);
            }
        }

        private void update_visible_stack () {
            _updating_store = true;
            var child = stack_view.visible_child;
            if (child == _album_stack.widget && _changing_stacks.remove (StackFlags.ALBUMS)) {
                update_stack_pages (_album_stack);
                _library.overwrite_albums_to (_album_list.data_store);
            } else if (child == _artist_stack.widget && _changing_stacks.remove (StackFlags.ARTISTS)) {
                update_stack_pages (_artist_stack);
                _library.overwrite_artists_to (_artist_list.data_store);
            } else if (child == _playlist_stack.widget && _changing_stacks.remove (StackFlags.PLAYLISTS)) {
                update_stack_pages (_playlist_stack);
            }
            _updating_store = false;
        }
    }

    public void fix_switcher_style (Gtk.StackSwitcher switcher) {
        var layout = switcher.get_layout_manager () as Gtk.BoxLayout;
        layout?.set_spacing (4);
        switcher.remove_css_class ("linked");
        for (var child = switcher.get_first_child (); child != null; child = child?.get_next_sibling ()) {
            child?.add_css_class ("flat");
            ((!)child).width_request = 48;
        }
    }

    public void parse_search_mode (ref string text, ref uint mode) {
        if (text.ascii_ncasecmp ("album:", 6) == 0) {
            mode = SearchMode.ALBUM;
            text = text.substring (6);
        } else if (text.ascii_ncasecmp ("artist:", 7) == 0) {
            mode = SearchMode.ARTIST;
            text = text.substring (7);
        } else if (text.ascii_ncasecmp ("title:", 6) == 0) {
            mode = SearchMode.TITLE;
            text = text.substring (6);
        }
    }
}
