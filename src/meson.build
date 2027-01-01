
sources = [
  'action-handles.vala',
  'application.vala',
  'config.vapi',
  'main.vala',
  'gst/ape-demux.c',
  'gst/gst-player.vala',
  'gst/peak-calculator.vala',
  'gst/spectrum-calculator.vala',
  'gst/tag-parser.vala',
  'ui/dialogs.vala',
  'ui/leaflet.vala',
  'ui/lyrics-view.vala',
  'ui/mini-bar.vala',
  'ui/music-list.vala',
  'ui/music-widgets.vala',
  'ui/narrow-bar.vala',
  'ui/paintables.vala',
  'ui/audio-visualizer.vala',
  'ui/play-bar.vala',
  'ui/play-panel.vala',
  'ui/playlist-dialog.vala',
  'ui/preferences.vala',
  'ui/stable-label.vala',
  'ui/stats-page.vala',
  'ui/stats-widgets.vala',
  'ui/store-panel.vala',
  'ui/taglist-dialog.vala',
  'ui/volume-button.vala',
  'ui/window.vala',
  'utils/async-task.vala',
  'utils/cover-cache.vala',
  'utils/data-io.vala',
  'utils/dir-cache.vala',
  'utils/dir-monitor.vala',
  'utils/lastfm-auth-server.vala',
  'utils/lastfm-client.vala',
  'utils/lastfm-credentials.vala',
  'utils/legacy-migration.vala',
  'utils/listenbrainz-client.vala',
  'utils/listening-manager.vala',
  'utils/listening-types.vala',
  'utils/lyric.vala',
  'utils/lyrics-cache.vala',
  'utils/lyrics-manager.vala',
  'utils/lyrics-source.vala',
  'utils/lyrics-source-cn.vala',
  'utils/mpris.vala',
  'utils/music.vala',
  'utils/music-library.vala',
  'utils/music-loader.vala',
  'utils/playback-tracker.vala',
  'utils/playlist-file.vala',
  'utils/portal.vala',
  'utils/scrobble-queue.vala',
  'utils/search.vala',
  'utils/shuffle-order.vala',
  'utils/stats-store.vala',
  'utils/tag-cache.vala',
  'utils/thumbnailer.vala',
  'utils/tray-icon.vala',
]

conf = configuration_data()
conf.set_quoted('APP_ID', app_id)
conf.set_quoted('CODE_NAME', meson.project_name())
conf.set_quoted('VERSION', version)
conf.set_quoted('LOCALEDIR', get_option('prefix') / get_option('localedir'))
conf.set_quoted('DATADIR', get_option('prefix') / get_option('datadir'))
configure_file(output: 'config.h', configuration: conf)

c_name = meson.project_name()
res_name = c_name + '-resources'

sources += gnome.compile_resources(res_name,
  'gresource.xml',
  c_name: c_name
)

add_project_arguments('-I' + meson.current_source_dir () + '/gst/', language: 'c')
add_project_arguments('-I' + meson.current_source_dir () + '/utils/', language: 'c')

# The pinyin helper is C only: linking ICU through a static library keeps the
# optional pkg-config dependency away from valac, which would look for a .vapi.
pinyin_deps = [dependency('glib-2.0')]
if icu_dep.found() and icu_uc_dep.found()
  pinyin_deps += [icu_dep, icu_uc_dep]
endif
pinyin_lib = static_library('pinyin', 'utils/pinyin.c', dependencies: pinyin_deps)

executable(c_name, sources,
  vala_args: [
    # meson.current_source_dir () + '/config.vapi',
    meson.current_source_dir () + '/gst/gst-ext.vapi',
  ],
  link_with: pinyin_lib,
  dependencies: dependencies,
  install: true,
)
