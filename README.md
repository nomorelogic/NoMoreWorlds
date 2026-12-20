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

## Why This Project

One day a few years ago, A.B. and I got into a brainstorming discussion
about building a server of this kind. The project analysis (where the
ultimate goal changed many times) and the development (with various
snippets of code scattered here and there across different computers) have
progressed very slowly over the years—the reason for this slowness, needless
to say, is the limited time available. I won’t deny that the sheer amount of
work scared me more than once.
Thanks to AI, I was able to speed up development significantly and managed
to create a bare-bones but functional version of what I had in mind.

There’s one thing, however, that I’m proud of: the server that’s taking shape
is exactly the vision I had in mind, and I’m actually enjoying building it.

Without AI, NoMoreWorlds probably would never have gotten this far, and as
far as I’m concerned, the fact that it exists today (even if it’s far from
being a complete and final version) is a personal satisfaction that I hope
will be appreciated by those who were looking for a server like this.

## Status

**This is an experimental project.** Both the game itself and the server are work in progress: the game design is still being
explored, and the server code, protocol and file formats may
change without notice between versions.

The project is developed and debugged on GNU/Linux; FreeBSD and Windows are also supported target platforms.

Current release is 0.2.0.

**Glossary**

| Term     | Meaning |
|----------|-----------------------------------------------|
| world    | Worlds are defined in JSON files, stored in the read-only resources folder. They are the models used to create games. |
| game     | A game is an instance of a world: from one world you can run multiple independent games. |
| snapshot | You can save a game in a snapshot, so you can stop the server and resume the game once it is started again. |


**NoMoreWorlds features**

| Feature  | Description                                   |
|----------|-----------------------------------------------|
| Server   | Headless, authoritative game server to handle multiple creatures in multiple worlds |
| Read-only resources | The `share/NoMoreWorlds/` folder contains one folder per world kind (e.g. `NoMoreZombies/`) with its definitions and world templates |
| Game snapshots      | Saved in the dedicated `data/` folder |
| Interactive console | Once the server is running, an interactive console gives control over worlds and games |
| Communication protocol| Using a single port, the NoMoreWorlds server handles three kinds of communication: 1) text, to send commands to games and creatures; 2) binary, used by the server to send high-frequency frame data to all clients; 3) (planned) a REST API to manage the server. |
| Deployment packages | GNU/Linux: portable and system packages; FreeBSD and Windows: portable package |
| Configuration | Optional configuration file `NoMoreWorlds.cfg` |
| Log           | Thread-safe rotating log system              |
| Localization  | Translation system using gettext             |
| Viewer        | An HTML/JS viewer for development is provided |
| Scripts       | Build, CI and packaging scripts              |


**Missing but planned features**

| Description |
|-------------|
| Authentication               |
| Database persistence         |
| REST API management layer    |
| Creature conflict resolution |


## Quick start

[Installing the portable version on x86_64 GNU/Linux](Docs/HowTo/how-to_inst_001.md)

Guides for installing the portable version on FreeBSD and Windows are coming soon.

## Getting the sources

```bash
git clone https://github.com/nomorelogic/NoMoreWorlds.git nomoreworlds
cd nomoreworlds
```

or download the source archive from GitHub: it is complete as well.

mORMot2 is included in the repository, in `mormot2/vendor/mORMot2`: its
sources and the static libraries for x86_64 Linux, FreeBSD and Windows, at
the commit written in `mormot2/version.txt`. Nothing else has to be
downloaded.

## Building the server (GNU/Linux)

Build instructions for FreeBSD and Windows are coming soon.

### Requirements

- FPC 3.2.2 or later
- zlib development files (`zlib1g-dev` on Debian/Ubuntu)
- Lazarus (optional): `server/src/main/pascal/ServerMain.lpi`

`unix_build.sh` uses the `fpc` found in PATH; to use another compiler,
edit the `FPC=` lines at the top of `server/unix_build.sh` and
`server/linux_package.sh`.

### Build

```bash
./server/unix_build.sh debug       # or: release
```

The executable is `server/target/nomoreworlds-server`.

All the build and package scripts, the build profiles and the folders
involved are described in [server/README.md](server/README.md).

## Running

```bash
./server/target/nomoreworlds-server --new all
```

The source tree is a portable install (`server/etc/portable`): the server
uses `server/share/NoMoreWorlds` (resources, one folder per world kind),
`server/languages`,
`server/data` and `server/log`, and reads only `server/etc/NoMoreWorlds.cfg`
(optional, not in git; copy `server/NoMoreWorlds.cfg.example`). The first
lines printed at startup show the mode and the folders in use. Type `help`
in the console for the commands, `quit` to stop.

## Packages

`./server/linux_package.sh` builds two archives in `server/target/`, the
same ones published on the Releases page:

- `NoMoreWorlds-<version>-x86_64-linux-portable.tar.gz`: the portable
  package, see [Quick start](#quick-start).
- `NoMoreWorlds-<version>-x86_64-linux.tar.gz`: the system package, for
  `/opt`, `/usr/local` or `~/.local`, with the configuration in `/etc` or
  `~/.config` and data and logs in the standard locations.

System install in `/opt` (replace `VERSION` with the name of the package
folder, e.g. `NoMoreWorlds-0.2.0-x86_64-linux`):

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
then press "Connect / Join" to join a game using id (see command `list` in server console).

To rebuild it you need pas2js 3.x with its RTL (tested with 3.0.1): set the
`pas2js=` line at the top of `compile.sh`, then run it. Note: the
`pas2js-3.2.2` binary shipped with Debian's fp-utils is pas2js 1.5.1 without
RTL and does not work.

## License

[MPL 2.0](LICENSE). If you use NoMoreWorlds in your project, a mention with
a link to this repository is appreciated.
