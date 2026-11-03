namespace G4 {

    [DBus (name = "org.kde.StatusNotifierItem")]
    public class StatusNotifierItem : Object {
        private string _app_id;
        private string _title;
        private string _icon_name;
        private string _tooltip_subtitle = "";

        public StatusNotifierItem (string app_id, string title, string icon_name) {
            _app_id = app_id;
            _title = title;
            _icon_name = icon_name;
        }

        public string category {
            get {
                return "ApplicationStatus";
            }
        }

        public string id {
            get {
                return _app_id;
            }
        }

        public string title {
            get {
                return _title;
            }
        }

        public string status {
            get {
                return "Active";
            }
        }

        public int window_id {
            get {
                return 0;
            }
        }

        public string icon_name {
            get {
                return _icon_name;
            }
        }

        [DBus (signature = "a(iiay)")]
        public Variant icon_pixmap {
            owned get {
                return empty_icon_pixmap ();
            }
        }

        public bool item_is_menu {
            get {
                return false;
            }
        }

        public ObjectPath menu {
            owned get {
                return new ObjectPath ("/StatusNotifierItem/Menu");
            }
        }

        [DBus (signature = "(sa(iiay)ss)")]
        public Variant tool_tip {
            owned get {
                var builder = new VariantBuilder (new VariantType ("(sa(iiay)ss)"));
                builder.add ("s", _icon_name);
                builder.open (new VariantType ("a(iiay)"));
                builder.close ();
                builder.add ("s", _title);
                builder.add ("s", _tooltip_subtitle);
                return builder.end ();
            }
        }

        [DBus (name = "NewTitle")]
        public signal void new_title ();

        [DBus (name = "NewIcon")]
        public signal void new_icon ();

        [DBus (name = "NewToolTip")]
        public signal void new_tooltip ();

        [DBus (name = "NewStatus")]
        public signal void new_status (string status);

        [DBus (name = "NewMenu")]
        public signal void new_menu ();

        [DBus (visible = false)]
        public signal void activate_requested ();
        [DBus (visible = false)]
        public signal void secondary_activate_requested ();
        [DBus (visible = false)]
        public signal void context_menu_requested ();

        public void activate (int x, int y) throws DBusError, IOError {
            activate_requested ();
        }

        public void secondary_activate (int x, int y) throws DBusError, IOError {
            secondary_activate_requested ();
        }

        public void context_menu (int x, int y) throws DBusError, IOError {
            context_menu_requested ();
        }

        public void scroll (int delta, string orientation) throws DBusError, IOError {
        }

        [DBus (visible = false)]
        public void set_tooltip (string subtitle) {
            _tooltip_subtitle = subtitle;
            new_tooltip ();
        }

        private Variant empty_icon_pixmap () {
            var builder = new VariantBuilder (new VariantType ("a(iiay)"));
            return builder.end ();
        }
    }

    [DBus (name = "com.canonical.dbusmenu")]
    public class TrayMenu : Object {
        public delegate void ActionFunc (int item_id);

        private uint _revision = 1;
        private string _play_label = _("Play");
        private string _window_label = _("Hide Window");
        private ActionFunc? _action = null;

        public uint version {
            get {
                return 3;
            }
        }

        public string text_direction {
            get {
                return "ltr";
            }
        }

        public string status {
            get {
                return "normal";
            }
        }

        public string[] icon_theme_path {
            owned get {
                return new string[0];
            }
        }

        [DBus (name = "LayoutUpdated")]
        public signal void layout_updated (uint revision, int parent);

        [DBus (name = "ItemsPropertiesUpdated")]
        public signal void items_properties_updated ([DBus (signature = "a(ia{sv})")] Variant updated,
            [DBus (signature = "a(ias)")] Variant removed);

        public void get_layout (int parent_id, int recursion_depth, string[] property_names,
                out uint revision, [DBus (signature = "(ia{sv}av)")] out Variant layout) throws DBusError, IOError {
            revision = _revision;
            layout = parent_id == 0 ? build_root_item () : build_item (parent_id, "", "");
        }

        public void get_group_properties (int[] ids, string[] property_names,
                [DBus (signature = "a(ia{sv})")] out Variant properties) throws DBusError, IOError {
            var builder = new VariantBuilder (new VariantType ("a(ia{sv})"));
            for (var i = 0; i < ids.length; i++) {
                var id = ids[i];
                builder.open (new VariantType ("(ia{sv})"));
                builder.add ("i", id);
                add_properties (builder, id);
                builder.close ();
            }
            properties = builder.end ();
        }

        [DBus (name = "GetProperty")]
        public void get_menu_property (int id, string name,
                [DBus (signature = "v")] out Variant value) throws DBusError, IOError {
            switch (name) {
                case "label":
                    value = new Variant.string (get_item_label (id));
                    break;
                case "enabled":
                case "visible":
                    value = new Variant.boolean (true);
                    break;
                case "type":
                    value = new Variant.string (get_item_type (id));
                    break;
                default:
                    value = new Variant.string ("");
                    break;
            }
        }

        public void event (int id, string event_id, [DBus (signature = "v")] Variant data, uint timestamp) throws DBusError, IOError {
            if (event_id == "clicked")
                invoke_action (id);
        }

        public void event_group (int[] ids, string[] event_ids, [DBus (signature = "v")] Variant data, uint timestamp) throws DBusError, IOError {
            if (event_ids.length > 0 && event_ids[0] == "clicked") {
                for (var i = 0; i < ids.length; i++)
                    invoke_action (ids[i]);
            }
        }

        public bool about_to_show (int id) throws DBusError, IOError {
            return false;
        }

        public void about_to_show_group (int[] ids, out int[] updates_needed, out int[] id_errors) throws DBusError, IOError {
            updates_needed = new int[0];
            id_errors = new int[0];
        }

        [DBus (visible = false)]
        public void set_action (owned ActionFunc? action) {
            _action = (owned) action;
        }

        [DBus (visible = false)]
        public void set_play_label (string label) {
            _play_label = label;
            update_revision ();
        }

        [DBus (visible = false)]
        public void set_window_label (string label) {
            _window_label = label;
            update_revision ();
        }

        private void invoke_action (int id) {
            if (_action != null)
                _action (id);
        }

        private void update_revision () {
            _revision++;
            layout_updated (_revision, 0);
        }

        private string get_item_label (int id) {
            switch (id) {
                case 1:
                    return _play_label;
                case 2:
                    return _("Previous");
                case 3:
                    return _("Next");
                case 4:
                    return "";
                case 5:
                    return _window_label;
                case 6:
                    return _("Quit");
                default:
                    return "";
            }
        }

        private string get_item_type (int id) {
            return id == 4 ? "separator" : "";
        }

        private Variant build_item (int id, string label, string type) {
            var builder = new VariantBuilder (new VariantType ("(ia{sv}av)"));
            builder.add ("i", id);
            add_item_properties (builder, id, label, type);
            builder.open (new VariantType ("av"));
            builder.close ();
            return builder.end ();
        }

        private void add_properties (VariantBuilder builder, int id) {
            add_item_properties (builder, id, get_item_label (id), get_item_type (id));
        }

        private void add_item_properties (VariantBuilder builder, int id, string label, string type) {
            builder.open (new VariantType ("a{sv}"));
            builder.add ("{sv}", "label", new Variant.string (label));
            builder.add ("{sv}", "enabled", new Variant.boolean (true));
            builder.add ("{sv}", "visible", new Variant.boolean (true));
            if (type.length > 0)
                builder.add ("{sv}", "type", new Variant.string (type));
            builder.close ();
        }

        private Variant build_root_item () {
            var builder = new VariantBuilder (new VariantType ("(ia{sv}av)"));
            builder.add ("i", 0);
            builder.open (new VariantType ("a{sv}"));
            builder.close ();
            builder.open (new VariantType ("av"));
            builder.add ("v", build_item (1, _play_label, ""));
            builder.add ("v", build_item (2, _("Previous"), ""));
            builder.add ("v", build_item (3, _("Next"), ""));
            builder.add ("v", build_item (4, "", "separator"));
            builder.add ("v", build_item (5, _window_label, ""));
            builder.add ("v", build_item (6, _("Quit"), ""));
            builder.close ();
            return builder.end ();
        }
    }

    public class TrayIcon : Object {
        private const string WATCHER_NAME = "org.kde.StatusNotifierWatcher";
        private const string WATCHER_PATH = "/StatusNotifierWatcher";
        private const string ITEM_PATH = "/StatusNotifierItem";
        private const string MENU_PATH = "/StatusNotifierItem/Menu";

        private StatusNotifierItem _item;
        private TrayMenu _menu;
        private uint _watch_id = 0;
        private uint _item_reg_id = 0;
        private uint _menu_reg_id = 0;
        private DBusConnection? _connection = null;
        private bool _registered = false;
        private bool _playing = false;
        private bool _window_visible = true;

        public signal void show_window ();
        public signal void play_pause ();
        public signal void previous ();
        public signal void next ();
        public signal void toggle_window ();
        public signal void quit_requested ();

        public TrayIcon (string app_id, string title, string icon_name) {
            _menu = new TrayMenu ();
            _menu.set_action (on_menu_action);
            _item = new StatusNotifierItem (app_id, title, icon_name);
            _item.activate_requested.connect (() => show_window ());
            _item.secondary_activate_requested.connect (() => play_pause ());
            _watch_id = Bus.watch_name (BusType.SESSION, WATCHER_NAME, BusNameWatcherFlags.NONE,
                on_watcher_appeared, on_watcher_vanished);
        }

        public void set_playing (bool playing) {
            if (_playing == playing)
                return;
            _playing = playing;
            _menu.set_play_label (playing ? _("Pause") : _("Play"));
        }

        public void set_song (string? song_title, string? artist) {
            var subtitle = "";
            if (song_title != null && ((!) song_title).length > 0) {
                var title = (!) song_title;
                var artist_name = artist ?? "";
                if (artist_name.length > 0 && artist_name != title)
                    subtitle = artist_name.contains (title) ? artist_name : @"$title - $artist_name";
                else
                    subtitle = title;
            } else {
                subtitle = artist ?? "";
            }
            _item.set_tooltip (subtitle);
        }

        public void set_window_visible (bool visible) {
            if (_window_visible == visible)
                return;
            _window_visible = visible;
            _menu.set_window_label (visible ? _("Hide Window") : _("Show Window"));
        }

        public void destroy () {
            if (_watch_id != 0) {
                Bus.unwatch_name (_watch_id);
                _watch_id = 0;
            }
            unregister_objects ();
            _connection = null;
        }

        private void on_menu_action (int id) {
            switch (id) {
                case 1:
                    play_pause ();
                    break;
                case 2:
                    previous ();
                    break;
                case 3:
                    next ();
                    break;
                case 5:
                    toggle_window ();
                    break;
                case 6:
                    quit_requested ();
                    break;
            }
        }

        private void on_watcher_appeared (DBusConnection connection, string name, string name_owner) {
            if (_registered)
                return;
            try {
                _connection = connection;
                _item_reg_id = connection.register_object (ITEM_PATH, _item);
                _menu_reg_id = connection.register_object (MENU_PATH, _menu);
            } catch (Error e) {
                unregister_objects ();
                _connection = null;
                return;
            }
            _registered = true;

            var conn = connection;
            conn.call.begin (WATCHER_NAME, WATCHER_PATH, WATCHER_NAME, "RegisterStatusNotifierItem",
                new Variant ("(s)", ITEM_PATH), null, DBusCallFlags.NONE, -1, null, (obj, res) => {
                    try {
                        conn.call.end (res);
                    } catch (Error e) {
                    }
                });
        }

        private void on_watcher_vanished (DBusConnection connection, string name) {
            if (!_registered)
                return;
            unregister_objects ();
            _connection = null;
        }

        private void unregister_objects () {
            var connection = _connection;
            if (connection != null) {
                if (_item_reg_id != 0)
                    ((!) connection).unregister_object (_item_reg_id);
                if (_menu_reg_id != 0)
                    ((!) connection).unregister_object (_menu_reg_id);
            }
            _item_reg_id = 0;
            _menu_reg_id = 0;
            _registered = false;
        }
    }
}
