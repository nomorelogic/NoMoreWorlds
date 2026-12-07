NoMoreWorlds - server build scripts
====================================

This folder (server/) contains the scripts that compile the game server
(Free Pascal + mORMot2). Layout and names follow the PasBuild conventions
(Maven style): if the project moves to PasBuild one day, the scripts
translate almost line by line into project.xml.
Exception: resources (share/NoMoreWorlds/) and translations (languages/)
follow the install layout, so that the development tree is also a portable
install.

Folders involved
----------------
  src/main/pascal/        server sources (ServerMain.pas and NmWorlds.* units)
  share/NoMoreWorlds/     read-only resources: initial worlds, definitions
  languages/              translations: ServerMain.pot, ServerMain.<lang>.po/.mo
  etc/portable            makes the development tree a portable install: the
                          server run from target/ uses this folder (server/)
  etc/NoMoreWorlds.cfg    optional development configuration (not in git:
                          it may hold passwords); copy NoMoreWorlds.cfg.example
  data/, log/             created by the server at runtime (not in git)
  ../SharedSources/       units shared with the pas2js viewer (GameProtocol.pas)
  ../mormot2/vendor/mORMot2/
                          mORMot2 sources (checkout/submodule)
  target/                 build output (created by the scripts)
  target/units/           compiled units (.ppu, .o, .rsj)
  target/nomoreworlds-server
                          the executable

Requirements
------------
  - FPC 3.2.2 or later (developed with 3.2.5 from the fixes_3_2 branch,
    e.g. installed with fpcupdeluxe). By default the fpc found in PATH is
    used (which fpc). To use another one, in build.sh and package.sh comment
    out the line
      FPC="$(which fpc)"
    and enable the one below it, with the path of the compiler.
  - compile.sh points to a local pas2js 3.x (tested with 3.0.1): set the
    pas2js= line at the top of devtool/src/devclient_pas2js/compile.sh; the
    commented line uses the one in PATH.
  - mORMot2 in ../mormot2/vendor/mORMot2 (the script stops with an error if
    one of the subfolders it uses is missing).
  - Optional, for translations: rstconv (from the same FPC, otherwise the
    one in PATH) and msgmerge/msgfmt (gettext package). If they are missing
    the build does not fail: it warns and leaves the translations as they are.


build.sh
--------
Compiles the server.

Usage:
  ./build.sh            asks "Build in debug mode (Y/n)?"
                          Y or Enter = debug profile
                          n          = default profile
                        Without a terminal (e.g. ./build.sh < /dev/null, pipeline)
                        it does not ask and builds the default profile, never debug.
  ./build.sh debug      debug profile, no question
  ./build.sh release    release profile, no question

Profiles (the same options as the build modes of the same name in
ServerMain.lpi, see "Related files"; if one changes, the other must change too):
  always    -Mobjfpc -Scghi -Cg -O1   (-Scghi and -Cg are the Lazarus defaults)
  default   + -g -gl   debug info and line numbers in stack traces
  debug     + -Sa -CirotR -gw3 -gl -gh -gt -dNMZ_DEBUG
              -Sa      compiles the Asserts
              -CirotR  I/O, range, overflow, stack and object checks
              -gw3 -gl debug info (DWARF 3) and line numbers
              -gh      heaptrc: reports unfreed memory on exit
              -gt      fills local variables with random values
                       (brings out uninitialized ones)
              -dNMZ_DEBUG  enables the debug-only features (see below)
  release   + -O3 -CX -XX -Xs -B
              -O3      optimization
              -CX -XX  smartlinking: smaller executable
              -Xs      strips symbols from the executable
              -B       recompiles everything, mORMot included (see below);
                       in Lazarus this is Run > Build

Steps performed:
  1. Checks that the mORMot2 folders and the main source exist.
  2. Deletes from target/units the compiled files of the project's own units
     only (src/main/pascal and SharedSources). FPC recompiles a unit only when
     its source changes, not when the options change: without this cleanup,
     switching profile would reuse units compiled with different options
     (e.g. without -dNMZ_DEBUG). The mORMot units are not deleted, so the
     default/debug build takes about 1-2 seconds instead of about 10.
     Consequence: in default and debug the mORMot units keep the options of
     the last time they were compiled. This is why the release profile uses
     -B and recompiles everything (about 10 seconds).
  3. Compiles ServerMain.pas -> target/nomoreworlds-server.
  4. Translations (i18n): all the server resourcestrings live in the
     NmWorlds.I18n unit; the compiler writes their .rsj file in target/units.
     From there:
       .rsj --rstconv--> languages/ServerMain.pot
       .pot --msgmerge--> ServerMain.<lang>.po (updated, not rewritten)
       .po  --msgfmt-->  ServerMain.<lang>.mo (read by the server at startup)
     The .po files are translated by hand (or with Poedit). New strings show
     up untranslated, changed ones as "fuzzy": they stay out of the .mo until
     they are reviewed. At the end it prints the statistics for each language.

Compiler directives (src/main/pascal/NmWorlds.inc, included by every server
unit):
  NMZ_DBPG_FREEZED     always defined: the Postgres code is frozen
  NMZ_DEBUG            passed by the debug profile (or by the Lazarus Debug
                       build mode with -dNMZ_DEBUG in the custom options)
  NMZ_LOG_WS_CONTENT   defined only with NMZ_DEBUG: compiles the logging of
                       WebSocket frame contents (Log.WsText and Log.WsBinary
                       keys in the .cfg). Left out of release builds for
                       security: frames may contain tokens, credentials
                       and chat.


clean.sh
--------
Deletes the whole target/ folder (executable and compiled units, mORMot
included). Same as "pasbuild clean".

Usage:
  ./clean.sh

After clean.sh the next build recompiles everything, so it takes as long as
a release build (about 10 seconds).


ci-build.sh
-----------
Single entry point for CI/CD: calls build.sh and then checks that the
executable was produced. Keeping it separate from build.sh means the
pipeline does not have to change if the project grows later (more modules,
more scripts, move to "pasbuild compile").

Usage:
  ./ci-build.sh            release profile (the CI default)
  ./ci-build.sh debug      another profile

It always passes an explicit profile to build.sh, so it never asks the
debug question.

It looks for build.sh and the executable in its own folder (server/).


package.sh
----------
Builds the packages for a test deployment: compiles the server (release) and
the viewer once, then creates two packages, each as a folder in
target/package/ and an archive in target/:
  NoMoreWorlds-<version>-<cpu>-<os>-portable.tar.gz   portable mode
  NoMoreWorlds-<version>-<cpu>-<os>.tar.gz            system (installed) mode
The version comes from NmzConfig.Release (NmWorlds.ServerUtils.pas).

Usage:
  ./package.sh

Contents common to both packages:
  bin/nomoreworlds-server the server
  share/NoMoreWorlds/     the resource .json files (top level only)
  etc/NoMoreWorlds.cfg.example
  www/                    viewer: index.html and Viewer.js
  README.txt              deploy/README.txt: installation, Apache, startup
  LEGGIMI.txt             deploy/LEGGIMI.txt: same, in Italian
  LICENSE                 MPL 2.0

Portable package only:
  etc/portable            the marker that enables portable mode
  languages/*.mo          translations (not .po, .pot)

System package only:
  etc/NoMoreWorlds.cfg.system     deploy/NoMoreWorlds.cfg.system, to be
                                  copied to /etc/NoMoreWorlds/NoMoreWorlds.cfg
  share/NoMoreWorlds/languages/*.mo
                                  translations (not .po, .pot)

In the archives the files are owned by root and have standard permissions,
whatever those of the development folder are.

The deploy/ folder holds the hand-written files that go into the packages:
NoMoreWorlds.cfg.system and the installation instructions (README.txt,
LEGGIMI.txt).


Related files
-------------
  NoMoreWorlds.cfg.example    sample configuration file with every key
                              commented; its header lists where the server
                              looks for the .cfg in portable and installed
                              mode. The development tree is portable, so it
                              reads only server/etc/NoMoreWorlds.cfg.
  src/main/pascal/ServerMain.lpi
                              Lazarus project, an alternative to build.sh for
                              compiling from the IDE (build modes Default,
                              Debug, Release). It produces the same executable
                              target/nomoreworlds-server, with the same
                              options, and so the same log file. The compiled units go to
                              target/lazarus/<cpu>-<os> instead, separate from
                              those of build.sh: Lazarus does not know the
                              options build.sh compiled them with and would
                              reuse them.
                              Translations: Lazarus updates .pot and .po, but
                              only build.sh produces the .mo files.
