# NoMoreWorlds

## About

NoMoreWorlds is a headless, authoritative game server for persistent
multiplayer worlds, written in Free Pascal with
[mORMot2](https://github.com/synopse/mORMot2). Its first game is
NoMoreZombies, a world of humans and zombies.

It draws inspiration from MUDs (Multi-User Dungeons) and from real-time
multiplayer strategy games: a world that keeps living on the server, while
clients - of any kind, graphical or not - connect to watch it or to take
control of its creatures.

## Status

**This is an experimental project.** Both the game itself and the server are
work in progress: the game design is still being explored, and the server
code, protocol and file formats may change without notice between versions.

Current release is 0.1.0: authentication, database persistence and other key
features are still missing (planned). PostgreSQL support exists in the code
but is frozen and not built by default.

Only Linux x86_64 has been tested so far.

## Quick start

This describes the portable package: everything stays in the extracted
folder and no root is needed. There is also a system package, described in
[Packages](#packages).

Requirements: Linux x86_64 with glibc 2.34 or later (check with
`ldd --version`) and zlib. Download the portable package from the
[Releases](https://github.com/nomorelogic/NoMoreWorlds/releases) page, then

```bash
tar xzf NoMoreWorlds-0.1.0-x86_64-linux-portable.tar.gz -C ~
~/NoMoreWorlds-0.1.0-x86_64-linux-portable/bin/nomoreworlds-server
```

The server creates `data/` (game snapshots, id_game counter) and `log/` in
the extracted folder. Type `help` in its console for the commands, `quit`
to stop.

To try it, type `list` in the server console to see the id_game of the
running games, then open `www/index.html` of the extracted folder in a
browser, set id_game and press "Connect / Join".

> **Warning:** this is an experimental test version with no
> authentication: anyone who knows the address can connect. Shut the
> server down when the test is over.

The configuration file and the setup behind Apache with https are described
in [server/deploy/README.txt](server/deploy/README.txt)
([Italian](server/deploy/LEGGIMI.txt)).

## Getting the sources

```bash
git clone --recurse-submodules https://github.com/nomorelogic/NoMoreWorlds.git nomoreworlds
cd nomoreworlds
```

mORMot2 needs its precompiled static libraries: download
https://synopse.info/files/mormot2static.tgz and extract it into
`mormot2/vendor/mORMot2/static/`:

```bash
mkdir -p mormot2/vendor/mORMot2/static
tar xzf mormot2static.tgz -C mormot2/vendor/mORMot2/static
```

## Building the server

### Requirements

- FPC 3.2.2 or later
- zlib development files (`zlib1g-dev` on Debian/Ubuntu)
- Lazarus (optional): `server/src/main/pascal/ServerMain.lpi`

`build.sh` uses the `fpc` found in PATH; to use another compiler, edit the
`FPC=` lines at the top of `server/build.sh` and `server/package.sh`.

### Build

```bash
./server/build.sh debug      # or: release
```

The executable is `server/target/nomoreworlds-server`.

## Running

```bash
./server/target/nomoreworlds-server --new all
```

The source tree is a portable install (`server/etc/portable`): the server
uses `server/share/NoMoreWorlds` (resources), `server/languages`,
`server/data` and `server/log`, and reads only `server/etc/NoMoreWorlds.cfg`
(optional, not in git; copy `server/NoMoreWorlds.cfg.example`). The first
lines printed at startup show the mode and the folders in use. Type `help`
in the console for the commands, `quit` to stop.

## Packages

`./server/package.sh` builds two archives in `server/target/`, the same ones
published on the Releases page:

- `NoMoreWorlds-<version>-x86_64-linux-portable.tar.gz`: the portable
  package, see [Quick start](#quick-start).
- `NoMoreWorlds-<version>-x86_64-linux.tar.gz`: the system package, for
  `/opt`, `/usr/local` or `~/.local`, with the configuration in `/etc` or
  `~/.config` and data and logs in the standard locations.

System install in `/opt` (replace `VERSION` with the name of the package
folder, e.g. `NoMoreWorlds-0.1.0-x86_64-linux`):

```bash
sudo tar xzf VERSION.tar.gz -C /opt
sudo ln -sfn /opt/VERSION /opt/NoMoreWorlds

sudo mkdir -p /etc/NoMoreWorlds /var/lib/NoMoreWorlds /var/log/NoMoreWorlds
sudo cp /opt/NoMoreWorlds/etc/NoMoreWorlds.cfg.system \
        /etc/NoMoreWorlds/NoMoreWorlds.cfg
sudo chown "$USER" /var/lib/NoMoreWorlds /var/log/NoMoreWorlds

/opt/NoMoreWorlds/bin/nomoreworlds-server
```

The server runs as the user who starts it (root is not needed): it must be
able to write to `/var/lib/NoMoreWorlds` (snapshots and id_game counter) and
to `/var/log/NoMoreWorlds` (logs). The server stops when its console input
closes, so on a remote machine run it inside `screen`.

The install under `/usr/local` or `~/.local`, the Apache setup and the
removal are described in [server/deploy/README.txt](server/deploy/README.txt)
([Italian](server/deploy/LEGGIMI.txt)).

## Development client (viewer)

A browser viewer is in `devtool/src/devclient_pas2js/`, already compiled
(`Viewer.js`): open `index.html`, it connects to `ws://localhost:9001/`;
then press "Connect / Join" to join world 8.

To rebuild it you need pas2js 3.x with its RTL (tested with 3.0.1): set the
`pas2js=` line at the top of `compile.sh`, then run it. Note: the
`pas2js-3.2.2` binary shipped with Debian's fp-utils is pas2js 1.5.1 without
RTL and does not work.

## License

[MPL 2.0](LICENSE). If you use NoMoreWorlds in your project, a mention with
a link to this repository is appreciated.
