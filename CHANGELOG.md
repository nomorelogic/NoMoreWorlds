# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Until 1.0.0, any version may break the protocol, the file formats or the
configuration.

## [0.2.0] - 2026-12-20

The engine is separated from the game: NoMoreZombies is now a *world kind*,
the first one, and others can be added without changing the engine. No new
gameplay. This release breaks the file formats, the command line and the
WebSocket protocol: see "Migration from 0.1.x" below.

### Changed

- Templates live in a folder per world kind:
  `share/NoMoreWorlds/NoMoreZombies/world_NNNN.json`. The folder decides
  the kind; `species.json` and `infection_status.json` moved there too.
  `world_*.json` files left in `share/NoMoreWorlds/` are not loaded (the
  server logs a warning).
- A template is identified by world kind and id_world: command line
  `--new <kind>/<id_world>` (e.g. `--new NoMoreZombies/8`) and console
  command `new <kind>/<id_world>`. The kind is matched case-insensitively;
  `--new 8` is refused. `--new all` starts the enabled worlds of every
  compiled kind.
- Template format: the game's own keys (`world_size_x`, `world_size_y`,
  `creatures`) are nested under `"state"`; `started_at` renamed
  `game_start_at`; new optional `has_tick` (default: the kind's default;
  NoMoreZombies refuses `false`).
- Snapshot format (`data/game_NNNNNN.json`): the values copied from the
  template are grouped in a `"world"` object (`kind`, `id`, `game_start_at`,
  `time_scale`, `has_tick`), followed by `id_game`, `description`,
  `elapsed_time`, the new `created_at` and `saved_at` (UTC, ISO 8601) and
  `"state"`. The template `status` is no longer saved.
- A new game gets its own description: the template description followed
  by `, created at YYYY/MM/DD, HH:NN:SS (UTC)`, so that games started from
  the same template can be told apart.
- Join reply: `{"event":"join","ok":true,"game","world","kind",
  "payload_version","game_start_at","state":{...}}`, the game's data
  (`sizeX`, `sizeY`, `creatures`) under `"state"`. Every text message sent
  by the server now has an `"event"` key.
- Every binary frame starts with a 16-byte little-endian header
  (`SharedSources/NmWorlds.FrameHeader.pas`): `header_version`,
  `frame_type` (1 = tick), `header_size`, `id_game` and `game_time` (game
  seconds since the start), followed by the game payload (unchanged for
  NoMoreZombies). Clients skip `header_size` bytes and drop the frames of
  another game.
- Commands refused by the engine are answered with
  `{"event":"error","cmd":..,"reason":..}`: no game joined, unknown
  command, `leave` (reserved, not implemented yet), invalid message.
  Before, a command without a game got `{"event":<cmd>,"ok":false,...}` and
  an unknown command got no reply.
- The package scripts copy one resource folder per world kind (except
  `trash/`).
- Source structure: the engine and the game are in separate units.
  `NmWorlds.Game` (abstract `TGame`, registry of world kinds),
  `NmWorlds.GameManager` (`TGameManager`, was `TWorldManager`),
  `NmWorlds.Persistence`; NoMoreZombies is `TGameOf_NoMoreZombies` in
  `server/src/main/pascal/games/NoMoreZombies.Game.pas`, registered in its
  `initialization` section. `GameProtocol.pas` renamed
  `NoMoreZombies.Protocol.pas`.
- Viewer updated for the new join reply, the frame header and the error
  event.

### Removed

- The `day` key of templates and snapshots (never used: the current game
  day can be derived from the game time).
- `NmWorlds.World.pas` (split into the units above).

### Migration from 0.1.x

- Templates: move each `world_NNNN.json` into
  `share/NoMoreWorlds/NoMoreZombies/`; move `world_size_x`, `world_size_y`
  and `creatures` into a `"state"` object; rename `started_at` to
  `game_start_at`; delete `day` and `elapsed_time`.
- Snapshots of 0.1.x are discarded at load time (with a warning): finish
  or drop the running games before upgrading, then start new ones.
- Scripts and services: replace `--new <id_world>` with
  `--new NoMoreZombies/<id_world>`.
- Clients: read the join data under `"state"`, handle the `"error"` event
  and skip the 16-byte header of the binary frames.

## [0.1.1] - 2026-12-15

### Added

- Windows build (tested with Lazarus 4.8 and FPC 3.2.2): `win_build.bat`.
- FreeBSD build (tested with FreeBSD 14.5 and FPC 3.2.3): `unix_build.sh`,
  the same script used on Linux.
- Script for generating a portable Windows package `win_package.bat`.
- `freebsd_package.sh`: builds the portable FreeBSD package (made with
  bsdtar; the viewer is included as already compiled).
- `Docs/HowTo/`: guides with an index; the first one describes the install
  of the portable package on Linux. The Quick start section of `README.md`
  now links to it.
- `mormot2/version.txt`: the mORMot2 commit used on every platform, and
  `mormot2/update_mormot.sh`, maintainer tool that replaces the included
  copy of mORMot2 with that commit.
- `mormot2/patches/`: local patches to mORMot2, applied automatically by
  `update_mormot.sh` (which stops, changing nothing, if one no longer
  applies). Each patch explains why it exists and when it can be deleted.
- `devtool/export_sources.sh`: development tool that exports the source
  files of the working tree (uncommitted ones included) into a `.tgz`, to
  build and test on another machine.
- CHANGELOG (this file).

### Changed

- mORMot2 is included in the repository (`mormot2/vendor/mORMot2`: sources
  and static libraries for x86_64 Linux, FreeBSD and Windows) instead of
  being a git submodule: a plain clone or the GitHub source archive is
  enough to build, without downloading the static libraries separately.
- mORMot2 updated to 6db38bf90 (2026-12-11).
- `build.sh` renamed to `unix_build.sh` (it builds on Linux and FreeBSD),
  `package.sh` renamed to `linux_package.sh`.
- `README.txt` and `LEGGIMI.txt` in the packages now state that their
  instructions are for GNU/Linux and FreeBSD, and describe the FreeBSD
  portable package.
- `README.md`: new "Why This Project" section; the Status section now has a
  glossary, the list of features and the list of planned features.

### Fixed

- The source code has been adapted so that it can also be compiled for Windows.
- Windows: portable mode was not detected and no enabled world was started
  (`new <id>` worked). A file name built by concatenation directly in the
  call to `FileExists`/`FindFirst` was passed with an invalid code page
  (FPC 3.2.2); the name is now built in a variable first.
- FreeBSD: the server sent the frames in bursts (every ~5 s on the same
  machine, every ~0.5 s over the network) instead of every 50 ms. The cause
  was a mORMot2 bug, fixed upstream: wrong TCP keepalive option numbers on
  FreeBSD turned on `TCP_NOPUSH` on every socket. Fixed by the mORMot2
  update.
- FreeBSD: the server crashed with an access violation at startup (release
  build) or on quit (default and debug builds). The cause was a mORMot2
  bug, not yet fixed upstream: after changing a pointer in a class VMT it
  set the memory page back to read-only, and FPC keeps the VMTs in the same
  pages as global variables. Fixed by a local patch
  (`mormot2/patches/0001-freebsd-vmt-page-rw.patch`).

## [0.1.0] - 2026-12-08

First public source release. Experimental: see "Status" in README.md.

### Added

- Headless, authoritative game server to handle multiple creatures in multiple worlds; a
  simulation tick advances all creatures in all worlds.
- The `share/NoMoreWorlds/` folder is a read-only resource folder that contains both system files (e.g., `species.json` and `infection_status.json`) and world templates (`world_*.json`) ready to be instantiated as games.
You can take a snapshot of games, pause them, and resume them at a later time.
- File system persistence is limited to the `data/` folder, which must have write permissions; this folder contains game snapshots and an `id_game` counter for each host.
- Once the server is running, an interactive console becomes available; here, you can manage the server's functions using direct commands such as `list`, `new`, `resume`, `save`, `pause`, `drop`, and `help`.
`quit` is the command to stop the server.
- WebSocket Protocol (`nomoreworlds` subprotocol). The client can send JSON text commands to the server, referencing a specific `id_game`. Currently implemented commands: `join`, `control`, `release`, `input`.
Unidirectional transmission (server-to-client) of fixed-size binary frames containing creature data is available over the same socket. See `Docs/nmzombies_protocol_flow.md`.
- For Gnu/Linux, there are two package distribution modes: portable and installed. With the portable version, you do not need root permissions or sudo: the server runs from any folder in the system's user space. With the installed version, XDG paths are used. The source tree is configured as a portable installation.
- Optional configuration file `NoMoreWorlds.cfg`.
- Rotating log files (level, file count and size from the .cfg); logging of WebSocket frame contents only in debug builds.
- Server messages translatable with gettext; partial Italian translation included.
- A viewer for development is provided. The viewer is compiled with pas2js, and both the source code and the pre-compiled, ready-to-use version are distributed in devtool/src/devclient_pas2js/. The viewer can be opened in any web browser (index.html) and displays a world; it allows you to take control of a creature and guide it using the keyboard or buttons..
- Build scripts (`build.sh`, `clean.sh`, `ci-build.sh`) with default, debug and release profiles, and `package.sh`, which builds two Linux tar.gz packages (portable and system) with deploy instructions.

[0.1.1]: https://github.com/nomorelogic/NoMoreWorlds/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/nomorelogic/NoMoreWorlds/releases/tag/v0.1.0
