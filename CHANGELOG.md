# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Until 1.0.0, any version may break the protocol, the file formats or the
configuration.

## [0.1.0] - 2026-12-08

First public source release. Experimental: see "Status" in README.md.

### Added

- Headless, authoritative game server in Free Pascal with mORMot2: a
  simulation tick advances every hosted game, creatures have position,
  height (underground included), health, heading and infection status.
- Games created from initial worlds (`world_*.json`) or resumed from saved
  snapshots; startup options `--new <id_world>|all` and
  `--resume <id_game>|all`.
- File-system persistence: game snapshots and a per-host `id_game` counter.
- Interactive console: `list`, `new`, `resume`, `save`, `pause`, `drop`,
  `help`, `quit`.
- WebSocket protocol (subprotocol `nomoreworlds`): JSON text commands `join`
  (by `id_game`), `control`, `release`, `input`, server events, and a
  fixed-size binary frame with the "hot" creature data at every tick.
  Documented in `Docs/nmzombies_protocol_flow.md`.
- Portable and installed mode: with `etc/portable` next to `bin/` everything
  (resources, configuration, data, logs, translations) stays in one folder,
  with no root needed; otherwise the configuration is looked up in
  `~/.config/NoMoreWorlds/` and then `/etc/NoMoreWorlds/`, and data and
  logs go to the XDG locations by default. The source tree is portable.
- Configuration file `NoMoreWorlds.cfg` (optional; sample in
  `server/NoMoreWorlds.cfg.example`); at startup the server prints its mode
  and folders, and stops with a clear message if the data or log folder is
  not writable.
- Rotating log files (level, file count and size from the .cfg); logging of
  WebSocket frame contents only in debug builds.
- Server messages translatable with gettext; Italian translation included.
- Browser development viewer (pas2js): shows a world, takes control of a
  creature and drives it with keyboard or buttons.
- Build scripts (`build.sh`, `clean.sh`, `ci-build.sh`) with default, debug
  and release profiles, and `package.sh`, which builds two Linux tar.gz
  packages (portable and system) with deploy instructions in English and
  Italian.

[0.1.0]: https://github.com/nomorelogic/NoMoreWorlds/releases/tag/v0.1.0
