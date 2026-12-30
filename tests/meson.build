src_root = meson.project_source_root()
test_backend_sources = [
  join_paths(src_root, 'src/utils/listening-types.vala'),
  join_paths(src_root, 'src/utils/playback-tracker.vala'),
  join_paths(src_root, 'src/utils/scrobble-queue.vala'),
  join_paths(src_root, 'src/utils/stats-store.vala'),
  join_paths(src_root, 'src/utils/lastfm-client.vala'),
  join_paths(src_root, 'src/utils/lastfm-auth-server.vala'),
  join_paths(src_root, 'src/utils/lastfm-credentials.vala'),
  join_paths(src_root, 'src/utils/legacy-migration.vala'),
  join_paths(src_root, 'src/utils/listenbrainz-client.vala'),
  join_paths(src_root, 'tests/test-backend.vala'),
]

valac_test = meson.get_compiler('vala')
test_deps = [
  dependency('glib-2.0'),
  dependency('gobject-2.0'),
  dependency('gio-2.0'),
  dependency('json-glib-1.0'),
  dependency('libsoup-3.0'),
  dependency('sqlite3'),
  dependency('libsecret-1'),
  valac_test.find_library('posix', required: false),
]

test_backend = executable(
  'test-backend',
  test_backend_sources,
  vala_args: [
    '--enable-experimental-non-null',
  ],
  dependencies: test_deps,
  install: false,
)

test(
  'listening backend', test_backend,
  suite: ['unit'],
  env: ['GSETTINGS_BACKEND=memory'],
)
