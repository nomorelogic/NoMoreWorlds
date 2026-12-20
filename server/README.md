# NoMoreWorlds - server build scripts

This folder (`server/`) contains the scripts that compile the game server
(Free Pascal + mORMot2) and build the packages.

Layout and names follow the Maven style. Exception: resources
(`share/NoMoreWorlds/`) and translations (`languages/`) follow the install
layout, so that the development tree is also a portable install.

## Folders involved

```
.
├── server                    server root folder
│   ├── data                  created by the server at runtime (not in git)
│   ├── deploy                hand-written files included in the packages
│   ├── etc                   configuration; the portable marker makes the
│   │                         development tree a portable install
│   ├── languages             translations (.pot, .po, .mo)
│   ├── log                   created by the server at runtime (not in git)
│   │   └── 9001              - logs of the server listening on port 9001
│   ├── share                 read-only resources
│   │   └── NoMoreWorlds
│   │       └── NoMoreZombies - initial worlds, definitions of this world kind
│   ├── src                   server sources
│   │   ├── main              - the server
│   │   │   └── pascal        - pascal sources (engine)
│   │   │       └── games     - one unit per world kind
│   │   └── test              - test applications
│   │       └── pascal        - pascal sources
│   └── target                build output (created by the scripts)
│       ├── package           - output packages folder
│       └── units             - compiled units (.ppu, .o, .rsj)
├── devtool                   development tools root folder
│   └── src                   development tools sources
│       └── devclient_pas2js  viewer (HTML/JS)
├── Docs                      project documentation root
│   └── HowTo                 - how-to guides
├── mormot2                   mORMot2, included in the repository
│   ├── patches               - local NoMoreWorlds patches to mORMot2
│   └── vendor                - mORMot2 sources and static libraries
└── SharedSources             units shared with the pas2js viewer
```

### server/

Scripts:

| Script | Platform | What it does |
|---|---|---|
| [unix_build.sh](#unix_buildsh) | Linux, FreeBSD | compiles the server |
| [clean.sh](#cleansh) | Linux, FreeBSD | deletes `target/` |
| [ci-build.sh](#ci-buildsh) | Linux, FreeBSD | entry point for CI/CD: `unix_build.sh` plus a check that the executable was produced |
| [linux_package.sh](#linux_packagesh) | Linux | packages: portable and system (installed) |
| [freebsd_package.sh](#freebsd_packagesh) | FreeBSD | package: portable only |
| [win_build.bat](#win_buildbat) | Windows | compiles the server, same profiles and options as `unix_build.sh` |
| [win_package.bat](#win_packagebat) | Windows | package: portable only (`.zip`) |

Other files:

| File | Role |
|---|---|
| `NoMoreWorlds.cfg.example` | sample configuration, see [Related files](#related-files) |
| `README.md` | this file |

### server/etc/

| File | Role |
|---|---|
| `portable` | marker (in git; only its presence counts, not its content): it makes the folder above (`server/`) a portable install, so the server run from `target/` reads and writes only inside `server/` |
| `NoMoreWorlds.cfg` | optional development configuration, not in git (it may hold passwords): copy it from `server/NoMoreWorlds.cfg.example` and uncomment the keys to change |

### server/data/

Created by the server at runtime, not in git (the folder can be changed with
the `Fs.Data` key of the .cfg).

| File | Role |
|---|---|
| `next_game_id` | perpetual counter of the id_game values: each new game takes the next one. Do not reset it: ids already used would be assigned again |
| `game_NNNNNN.json` | snapshot of a game (`save`, `pause`): one per game, overwritten; `resume` reloads it |

### server/languages/

| File | Role |
|---|---|
| `ServerMain.pot` | template with all the server messages |
| `ServerMain.<lang>.po` | translation of one language (written by hand) |
| `ServerMain.<lang>.mo` | compiled translation, read by the server |

All three are produced or updated by the build: see step 4 of
[unix_build.sh](#unix_buildsh).

### server/target/

Build output, not in git, deleted by `clean.sh`.

| Path | Role |
|---|---|
| `nomoreworlds-server` | the executable (`nomoreworlds-server.exe` on Windows) |
| `units/` | compiled units of `unix_build.sh` / `win_build.bat` |
| `lazarus/<cpu>-<os>/` | compiled units of the Lazarus project (`ServerMain.lpi`), kept apart on purpose: see [Related files](#related-files) |
| `package/` | package folders prepared by the package scripts; the archives (`.tar.gz`, `.zip`) go directly in `target/` |

### server/deploy/

Hand-written files copied into the packages.

| File | Role |
|---|---|
| `README.txt` | installation, Apache, startup (English) |
| `LEGGIMI.txt` | same, in Italian |
| `NoMoreWorlds.cfg.system` | configuration for the system (installed) package, to be copied to `/etc/NoMoreWorlds/NoMoreWorlds.cfg` |

### mormot2/

mORMot2 is part of the repository: who builds NoMoreWorlds needs nothing
else.

| Path | Role |
|---|---|
| `version.txt` | the mORMot2 commit in use, and the list of the local patches |
| `vendor/mORMot2/` | the copy of mORMot2 at that commit: sources (`src/`) and static libraries for x86_64 Linux, FreeBSD and Windows (`static/`). Never edit it by hand: it is replaced by `update_mormot.sh` |
| `patches/*.patch` | local patches to mORMot2, applied by `update_mormot.sh`; each one explains why it exists and when it can be deleted |
| `update_mormot.sh` | maintainer tool: replaces `vendor/mORMot2` with the commit in `version.txt`, then applies the patches |
| `upstream.git/` | git data of mORMot2, cache of `update_mormot.sh` (not in git) |

## World kinds

The engine (`NmWorlds.*` units) knows nothing about the rules of a game:
each game is a *world kind*, a descendant of `TGame` (`NmWorlds.Game`).
NoMoreZombies is the first one. To add a kind, e.g. `Chess`:

1. Write `src/main/pascal/games/Chess.Game.pas` with the class
   `TGameOf_Chess(TGame)`. It uses `NmWorlds.Game` only, never the
   manager, and overrides the protected `Do*` methods (`DoLoadState`,
   `DoSaveState`, `DoAddJoinState`, and as needed `DoTick`,
   `DoBuildTickPayload`, `DoHandleCommand`, `DoClientJoined`,
   `DoClientLeft`, `DoReportInfo`) and the class functions
   `DefaultHasTick` and `PayloadVersion`. The `Do*` methods are called
   with the game lock held: the derived class never takes it.
2. Register it in the `initialization` section of the unit:
   `RegisterWorldKind('Chess', TGameOf_Chess);`
3. Add the unit to the `uses` clause of `ServerMain.pas`: only the units
   listed there are linked (no path to add: `games/` is already in the
   build scripts and in `ServerMain.lpi`).
4. Put its templates in `share/NoMoreWorlds/Chess/world_NNNN.json` (the
   folder name is the registered name, exact case): the package scripts
   copy every folder of `share/NoMoreWorlds/`.

The file formats (template, snapshot) and the messages (join reply, error
event, binary frame header) are described in `NmWorlds.Persistence.pas`,
`NmWorlds.Game.pas` and [Docs/nmzombies_protocol_flow.md](../Docs/nmzombies_protocol_flow.md).

## Requirements

- FPC 3.2.2 or later (developed with 3.2.5 from the fixes_3_2 branch, e.g.
  installed with fpcupdeluxe).
  - Linux and FreeBSD: by default the fpc found in PATH is used
    (`which fpc`). To use another one, in `unix_build.sh`,
    `linux_package.sh` and `freebsd_package.sh` comment out the line
    `FPC="$(which fpc)"` and enable the one below it, with the path of the
    compiler.
  - Windows: see [win_build.bat](#win_buildbat).
- `compile.sh` (Linux only, used by `linux_package.sh`) points to a local
  pas2js 3.x (tested with 3.0.1): set the `pas2js=` line at the top of
  `devtool/src/devclient_pas2js/compile.sh`; the commented line uses the one
  in PATH. The other package scripts take the viewer already compiled.
- mORMot2 in `../mormot2/vendor/mORMot2`, included in the repository (the
  build scripts stop with an error if one of the subfolders they use is
  missing). To move to another mORMot2 version see
  `../mormot2/update_mormot.sh` (maintainers only).
- Optional, for translations: rstconv (from the same FPC, otherwise the one
  in PATH) and msgmerge/msgfmt (gettext package). If they are missing the
  build does not fail: it warns and leaves the translations as they are.

## unix_build.sh

Compiles the server on Linux and FreeBSD.

Usage:

| Command | Profile |
|---|---|
| `./unix_build.sh` | asks "Build in debug mode (Y/n)?": Y or Enter = debug, n = default. Without a terminal (e.g. `./unix_build.sh < /dev/null`, pipeline) it does not ask and builds the default profile, never debug |
| `./unix_build.sh debug` | debug, no question |
| `./unix_build.sh release` | release, no question |

Profiles (the same options as the build modes of the same name in
`ServerMain.lpi`, see [Related files](#related-files), and in
`win_build.bat`; if one changes, the others must change too):

| Profile | Options |
|---|---|
| always | `-Mobjfpc -Scghi -Cg -O1` (`-Scghi` and `-Cg` are the Lazarus defaults) |
| default | + `-g -gl`: debug info and line numbers in stack traces |
| debug | + `-Sa -CirotR -gw3 -gl -gh -gt -dNMZ_DEBUG` |
| release | + `-O3 -CX -XX -Xs -B` |

| Option | Meaning |
|---|---|
| `-Sa` | compiles the Asserts |
| `-CirotR` | I/O, range, overflow, stack and object checks |
| `-gw3 -gl` | debug info (DWARF 3) and line numbers |
| `-gh` | heaptrc: reports unfreed memory on exit |
| `-gt` | fills local variables with random values (brings out uninitialized ones) |
| `-dNMZ_DEBUG` | enables the debug-only features (see below) |
| `-O3` | optimization |
| `-CX -XX` | smartlinking: smaller executable |
| `-Xs` | strips symbols from the executable |
| `-B` | recompiles everything, mORMot included (see below); in Lazarus this is Run > Build |

Steps performed:

1. Checks that the mORMot2 folders and the main source exist.
2. Deletes from `target/units` the compiled files of the project's own units
   only (`src/main/pascal` and `SharedSources`). FPC recompiles a unit only
   when its source changes, not when the options change: without this
   cleanup, switching profile would reuse units compiled with different
   options (e.g. without `-dNMZ_DEBUG`). The mORMot units are not deleted, so
   the default/debug build takes about 1-2 seconds instead of about 10.
   Consequence: in default and debug the mORMot units keep the options of the
   last time they were compiled. This is why the release profile uses `-B`
   and recompiles everything (about 10 seconds).
3. Compiles `ServerMain.pas` -> `target/nomoreworlds-server`.
4. Translations (i18n): all the server resourcestrings live in the
   `NmWorlds.I18n` unit; the compiler writes their .rsj file in
   `target/units`. From there:
   ```
   .rsj --rstconv-->  languages/ServerMain.pot
   .pot --msgmerge--> ServerMain.<lang>.po (updated, not rewritten)
   .po  --msgfmt-->   ServerMain.<lang>.mo (read by the server at startup)
   ```
   The .po files are translated by hand (or with Poedit). New strings show
   up untranslated, changed ones as "fuzzy": they stay out of the .mo until
   they are reviewed. At the end it prints the statistics for each language.

Compiler directives (`src/main/pascal/NmWorlds.inc`, included by every
server unit):

| Directive | Meaning |
|---|---|
| `NMZ_DBPG_FREEZED` | always defined: the Postgres code is frozen |
| `NMZ_DEBUG` | passed by the debug profile (or by the Lazarus Debug build mode with `-dNMZ_DEBUG` in the custom options) |
| `NMZ_LOG_WS_CONTENT` | defined only with `NMZ_DEBUG`: compiles the logging of WebSocket frame contents (`Log.WsText` and `Log.WsBinary` keys in the .cfg). Left out of release builds for security: frames may contain tokens, credentials and chat |

## clean.sh

Deletes the whole `target/` folder (executable and compiled units, mORMot
included).

```bash
./clean.sh
```

After `clean.sh` the next build recompiles everything, so it takes as long
as a release build (about 10 seconds). On Windows there is no equivalent:
delete `target\` by hand.

## ci-build.sh

Single entry point for CI/CD: calls `unix_build.sh` and then checks that the
executable was produced. Keeping it separate from `unix_build.sh` means the
pipeline does not have to change if the project grows later (more modules,
more scripts).

| Command | Profile |
|---|---|
| `./ci-build.sh` | release (the CI default) |
| `./ci-build.sh debug` | another profile |

It always passes an explicit profile to `unix_build.sh`, so it never asks
the debug question. It looks for `unix_build.sh` and the executable in its
own folder (`server/`).

## linux_package.sh

Builds the Linux packages: compiles the server (release) and the viewer
once, then creates two packages, each as a folder in `target/package/` and
an archive in `target/`:

| Archive | Mode |
|---|---|
| `NoMoreWorlds-<version>-<cpu>-<os>-portable.tar.gz` | portable |
| `NoMoreWorlds-<version>-<cpu>-<os>.tar.gz` | system (installed) |

The version comes from `NmzConfig.Release` (`NmWorlds.ServerUtils.pas`), the
same for every package script.

```bash
./linux_package.sh
```

Contents common to both packages:

| Path | Content |
|---|---|
| `bin/nomoreworlds-server` | the server |
| `share/NoMoreWorlds/<kind>/` | the resource .json files, one folder per world kind (e.g. `NoMoreZombies/`) |
| `etc/NoMoreWorlds.cfg.example` | sample configuration |
| `www/` | viewer: `index.html` and `Viewer.js` |
| `README.txt` | `deploy/README.txt`: installation, Apache, startup |
| `LEGGIMI.txt` | `deploy/LEGGIMI.txt`: same, in Italian |
| `LICENSE` | MPL 2.0 |

Portable package only:

| Path | Content |
|---|---|
| `etc/portable` | the marker that enables portable mode |
| `languages/*.mo` | translations (not .po, .pot) |

System package only:

| Path | Content |
|---|---|
| `etc/NoMoreWorlds.cfg.system` | `deploy/NoMoreWorlds.cfg.system`, to be copied to `/etc/NoMoreWorlds/NoMoreWorlds.cfg` |
| `share/NoMoreWorlds/languages/*.mo` | translations (not .po, .pot) |

In the archives the files are owned by root and have standard permissions,
whatever those of the development folder are.

## freebsd_package.sh

Builds the FreeBSD package; it runs on FreeBSD only. Compiles the server
(release, with `unix_build.sh`), then prepares the folder in
`target/package/` and the archive in `target/`:

| Archive | Mode |
|---|---|
| `NoMoreWorlds-<version>-<cpu>-freebsd-portable.tar.gz` | portable |

```bash
./freebsd_package.sh
```

The contents are the same as the Linux portable package. Differences from
`linux_package.sh`:

- portable package only: the installed mode follows Linux conventions
  (`/etc`, XDG folders), not the FreeBSD ones (`/usr/local/etc`);
- the viewer is not compiled: `index.html` and `Viewer.js` are taken as they
  are in the repository;
- the archive is made with the bsdtar of the base system (`/usr/bin/tar`),
  which has no option to set the permissions: they are set with chmod on the
  prepared folder (755 for folders and the executable, 644 for the other
  files; owner root:wheel), so `target/` must be on a file system that
  supports chmod (a local disk, not a VirtualBox shared folder).

## win_build.bat

Compiles the server on Windows: the equivalent of `unix_build.sh`, with the
same profiles, the same compiler options, the same folders and the same
translation steps. If one changes, the other must change too.

| Command | Profile |
|---|---|
| `win_build.bat` | asks "Build in debug mode (Y/n)?": Y or Enter = debug, n = default |
| `win_build.bat debug` | debug, no question |
| `win_build.bat release` | release, no question |

Unlike `unix_build.sh`, without an argument it always asks (cmd cannot tell
whether there is a terminal): in a pipeline pass the profile.

The compiler is set at the top of the script (section "Settings: edit
here"), in one of two ways; if `FPC` is set, `LAZARUS_DIR` is ignored:

| Setting | Meaning |
|---|---|
| `FPC` | path of `fpc.exe` |
| `LAZARUS_DIR` | Lazarus installation folder: the fpc set in the Lazarus options (Tools > Options > Environment > Compiler path) is used, read from `environmentoptions.xml` in the Lazarus configuration folder (the `--pcp` of `lazarus.cfg` if present, e.g. fpcupdeluxe, otherwise `%LOCALAPPDATA%\lazarus`) |

Output: `target\nomoreworlds-server.exe`. Tested with Lazarus 4.8 and FPC
3.2.2.

## win_package.bat

Builds the Windows package. Compiles the server (release, with
`win_build.bat`: the compiler is the one set at the top of `win_build.bat`),
then prepares the folder in `target\package\` and the archive in `target\`:

| Archive | Mode |
|---|---|
| `NoMoreWorlds-<version>-x86_64-win64-portable.zip` | portable |

```
win_package.bat
```

The contents are the same as the Linux portable package (with
`bin\nomoreworlds-server.exe`). Differences from `linux_package.sh`:

- portable package only;
- the viewer is not compiled: `index.html` and `Viewer.js` are copied as
  they are in the repository;
- the zip is made with the tar.exe of Windows (`%SystemRoot%\System32\tar.exe`,
  Windows 10 1803 or later), not another tar found in PATH;
- `README.txt` and `LEGGIMI.txt` describe the install on GNU/Linux and
  FreeBSD, not on Windows.

## Related files

| File | Role |
|---|---|
| `NoMoreWorlds.cfg.example` | sample configuration file with every key commented; its header lists where the server looks for the .cfg in portable and installed mode. The development tree is portable, so it reads only `server/etc/NoMoreWorlds.cfg` |
| `src/main/pascal/ServerMain.lpi` | Lazarus project, an alternative to `unix_build.sh` for compiling from the IDE (build modes Default, Debug, Release). It produces the same executable `target/nomoreworlds-server`, with the same options, and so the same log file. The compiled units go to `target/lazarus/<cpu>-<os>` instead, separate from those of `unix_build.sh`: Lazarus does not know the options `unix_build.sh` compiled them with and would reuse them. Translations: Lazarus updates .pot and .po, but only the build scripts produce the .mo files |
