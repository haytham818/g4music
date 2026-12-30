namespace G4 {

    //  One-time, non-destructive migration from the upstream Gapless identity
    //  (com.github.neithern.g4music) to Neiro. Legacy directories are never
    //  deleted, and a marker prevents re-importing stale preferences over new ones.
    public class LegacyMigration {

        public const string LEGACY_APP_ID = "com.github.neithern.g4music";

        public static void migrate (string new_app_id,
                                    string legacy_app_id = LEGACY_APP_ID,
                                    string? data_base = null,
                                    string? cache_base = null,
                                    SettingsSchemaSource? schema_source = null,
                                    Settings? target_settings = null) {
            string data_root = data_base ?? Environment.get_user_data_dir ();
            string cache_root = cache_base ?? Environment.get_user_cache_dir ();
            string new_data_dir = data_root + "/" + new_app_id;
            string marker_path = new_data_dir + "/.gsettings-migrated";

            if (!FileUtils.test (marker_path, FileTest.EXISTS)) {
                migrate_settings (new_app_id, legacy_app_id, new_data_dir, marker_path,
                                  schema_source, target_settings);
            }

            //  Listening stats.db (+ WAL/SHM) and file-based credential fallback.
            copy_missing_files (data_root + "/" + legacy_app_id, new_data_dir, null);

            //  Saved play queue only; lyrics/cover caches are regenerable and skipped.
            string[] queue_files = { "playing.m3u" };
            copy_missing_files (cache_root + "/" + legacy_app_id, cache_root + "/" + new_app_id,
                                queue_files);
        }

        private static void migrate_settings (string new_app_id,
                                              string legacy_app_id,
                                              string new_data_dir,
                                              string marker_path,
                                              SettingsSchemaSource? schema_source,
                                              Settings? target_settings) {
            try {
                DirUtils.create_with_parents (new_data_dir, 0700);
                var source = (!) (schema_source ?? SettingsSchemaSource.get_default ());
                var legacy_schema = source.lookup (legacy_app_id, true);
                if (legacy_schema != null) {
                    var ls = (!) legacy_schema;
                    var dst = target_settings != null ? ((!) target_settings) : new Settings (new_app_id);
                    var target_schema = source.lookup (new_app_id, true);
                    string[] dst_keys = target_schema != null
                        ? ((!) target_schema).list_keys ()
                        : ls.list_keys ();
                    var src_settings = new Settings.full (ls, null, null);
                    foreach (var key in ls.list_keys ()) {
                        bool supported = false;
                        foreach (var dst_key in dst_keys) {
                            if (dst_key == key) {
                                supported = true;
                                break;
                            }
                        }
                        if (supported)
                            dst.set_value (key, src_settings.get_value (key));
                    }
                }
                FileUtils.set_contents (marker_path, "1");
            } catch (Error e) {
                warning ("LegacyMigration: settings migration failed: %s", e.message);
            }
        }

        private static void copy_missing_files (string src_dir, string dst_dir, string[]? only_names) {
            if (!File.new_for_path (src_dir).query_exists ())
                return;

            try {
                DirUtils.create_with_parents (dst_dir, 0755);
                var dir = Dir.open (src_dir);
                string? raw_name;
                while ((raw_name = dir.read_name ()) != null) {
                    string name = (!) raw_name;
                    if (name.has_prefix ("."))
                        continue;
                    if (only_names != null) {
                        bool wanted = false;
                        foreach (var allowed in only_names) {
                            if (allowed == name) {
                                wanted = true;
                                break;
                            }
                        }
                        if (!wanted)
                            continue;
                    }
                    var src = File.new_for_path (src_dir + "/" + name);
                    var dst = File.new_for_path (dst_dir + "/" + name);
                    if (dst.query_exists ())
                        continue;
                    try {
                        if (src.query_file_type (FileQueryInfoFlags.NOFOLLOW_SYMLINKS) == FileType.REGULAR)
                            src.copy (dst, FileCopyFlags.NONE);
                    } catch (Error e) {
                        warning ("LegacyMigration: failed to copy %s: %s", name, e.message);
                    }
                }
            } catch (Error e) {
                warning ("LegacyMigration: failed to read %s: %s", src_dir, e.message);
            }
        }
    }
}
