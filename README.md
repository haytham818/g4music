<img align="left" alt="Neiro logo" src="data/icons/hicolor/scalable/apps/app.svg" width="96" height="96" />

# Neiro
**每一曲，自有音色。** Sound in full colour.

Neiro is a personal fork of [Gapless](https://gitlab.gnome.org/neithern/g4music) (originally G4Music, by Nanling), a lightweight GTK4 music player for large collections. Neiro keeps the fast core and gapless playback, and adds personal listening memory, scrobbling, and better support for East Asian music libraries.

Licensed under **GPL-3.0-or-later**. Original code copyright © Nanling and contributors; Neiro modifications copyright © haytham818.

## What this fork adds
- **Listening statistics & history**: local SQLite listening history and a dedicated Stats page.
- **Last.fm & ListenBrainz scrobbling**: both services with independent offline queues, stored credentials in the desktop keyring.
- **CJK-friendly search**: full-text search that also matches pinyin, kana and romaji.
- **Online & bilingual lyrics**: lyrics from NetEase, QQ Music and Kugou, local sidecar priority, translation lines or translation-first mode, and a configurable lyrics bar.
- **Library & playback tweaks**: collaboration tracks grouped under each individual artist, artist page album/song switch, playlist tab next to library, play-order view matching play mode, library view decoupled from queue, shuffle improvements, KDE/desktop system tray, and lyrics source ordering.

## Inherited features
- Supports most music file types, Samba and any other remote protocols (depends on GIO and GStreamer).
- Fast loading and parsing thousands of music files in seconds, monitor local changes.
- Low memory usage for large music collections with album covers, no thumbnail cache needed.
- Adaptive GTK4/libadwaita interface for desktop, tablet and mobile; blurred cover background following light/dark mode.
- Playlists with drag-to-order, drag and drop, ReplayGain volume normalization, specified audio sink, and MPRIS control.

## Build & install (local user prefix)

Dependencies: `vala`, `meson`, `ninja`, `libadwaita`, `gtk4`, `gstreamer-1.0`, `gstreamer-tag-1.0`, `libsoup-3.0`, `json-glib-1.0`, `sqlite3`, `libsecret-1`, `gettext`, plus optional `icu-i18n` for better pinyin search.

```bash
meson setup build --prefix="$HOME/.local" --buildtype=release
meson compile -C build
meson install -C build
glib-compile-schemas "$HOME/.local/share/glib-2.0/schemas"
```

Launch `Neiro` from the application menu or run `~/.local/bin/neiro`.

### Upgrading from the old Gapless build
On first startup Neiro automatically migrates from `com.github.neithern.g4music` to `io.github.haytham818.neiro` without deleting the old files:
- GSettings preferences (when the legacy schema is still installed)
- `stats.db` (listening history and pending scrobble queue) and file-based credential fallback
- saved play queue (`playing.m3u`)

Keyring secrets (`Secret.Schema` name and attributes) intentionally keep their legacy identifiers so existing Last.fm / ListenBrainz authorizations in KWallet / GNOME Keyring keep working.

## Tests

```bash
meson test -C build --print-errorlogs
```

## Rebrand & packaging identifiers
- App ID: `io.github.haytham818.neiro`
- Binary / gettext domain: `neiro`
- Flatpak manifest: `pkgs/flatpak/io.github.haytham818.neiro.json` (local user installs do not require Flatpak)
