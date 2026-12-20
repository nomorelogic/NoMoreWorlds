NoMoreWorlds rel. 0.2.0 - test deploy
======================================

These instructions are for GNU/Linux and FreeBSD (x86_64).


Warning
-------
This is an experimental test version: the procedures described should work,
but it is not suitable for production and may contain bugs.

This version has no authentication: anyone who knows the URL can connect
and drive a creature.
Do not share the address, and shut the server down when the test is over.


Packages
--------
Each release has two packages with the same server:

  NoMoreWorlds-VER-x86_64-linux-portable.tar.gz
      portable: everything stays in the extracted folder (resources,
      configuration, data, logs). No root needed. The simplest way to try it.

  NoMoreWorlds-VER-x86_64-linux.tar.gz
      system: installed in /opt, /usr/local or ~/.local, with the
      configuration in /etc or ~/.config and data and logs in the standard
      locations.

On FreeBSD there is only the portable package:

  NoMoreWorlds-VER-x86_64-freebsd-portable.tar.gz
      same contents and use as the Linux portable package: in the commands
      below write freebsd instead of linux.

(VER is the version, e.g. 0.2.0.)


Package contents
----------------
Common to both packages:
  bin/nomoreworlds-server        the server
  share/NoMoreWorlds/            read-only resources: one folder per world
                                 kind (NoMoreZombies/) with its initial
                                 worlds and definitions
  etc/NoMoreWorlds.cfg.example   configuration file with all the options
  www/                           development tool: viewer (index.html,
                                 Viewer.js)
  README.txt                     these instructions
  LEGGIMI.txt                    these instructions in Italian
  LICENSE                        license (MPL 2.0)

Portable package only:
  etc/portable                   enables portable mode (see "How the server
                                 finds its files")
  languages/                     translations (*.mo)

System package only:
  etc/NoMoreWorlds.cfg.system    configuration for /etc/NoMoreWorlds/
  share/NoMoreWorlds/languages/  translations (*.mo)


Requirements for a local test (single host or LAN)
--------------------------------------------------
  - Linux x86_64 with glibc 2.34 or later
    To check: ldd --version
  - zlib (libz.so.1), present in almost every installation.
  - or: FreeBSD 14 x86_64 (tested with 14.5); zlib is part of the base
    system.


Requirements for a test on an https:// server
---------------------------------------------
  - Apache with https already configured, proxy and proxy_wstunnel modules.
  - screen, to keep the server running after you log out.


Portable install (no root)
--------------------------
Extract the package wherever you like, e.g. in your home:

  tar xzf NoMoreWorlds-VER-x86_64-linux-portable.tar.gz -C ~
  ~/NoMoreWorlds-VER-x86_64-linux-portable/bin/nomoreworlds-server

When the server runs, it creates the data/ and log/ folders in the
extracted folder. The game snapshots and the id_game counter are written to
data/. The log/ folder is actually the root of the server logs: each server
writes its log to a subfolder named after the port it uses.

If the default behaviour is fine, no configuration file is needed. To
customize any of the server's startup parameters instead (for example the
port, the log level, etc.), just copy etc/NoMoreWorlds.cfg.example to
etc/NoMoreWorlds.cfg in the same folder and edit it. Keep in mind that, in a
portable install, relative paths in it are relative to the extracted folder
(e.g. Fs.Data=mydata).
A folder set in the .cfg must already exist: the server creates only the
[default] ones.

A new version of the server must be extracted into a new folder: to keep
the saved games, copy data/ from the old folder into the new one.


System install in /opt
----------------------
In the commands, replace VERSION with the name of the package folder
(e.g. NoMoreWorlds-0.2.0-x86_64-linux).

  sudo tar xzf VERSION.tar.gz -C /opt
  sudo ln -sfn /opt/VERSION /opt/NoMoreWorlds

  sudo mkdir -p /etc/NoMoreWorlds /var/lib/NoMoreWorlds /var/log/NoMoreWorlds
  sudo cp /opt/NoMoreWorlds/etc/NoMoreWorlds.cfg.system \
          /etc/NoMoreWorlds/NoMoreWorlds.cfg
  sudo chown "$USER" /var/lib/NoMoreWorlds /var/log/NoMoreWorlds

The server runs as the user who starts it (root is not needed): it must be
able to write to /var/lib/NoMoreWorlds (snapshots and id_game counter) and
to /var/log/NoMoreWorlds (logs, in 9001/).
In this mode the folders in the .cfg must be absolute paths (or [default]).

On a LAN the viewer connects straight to the server (ws://<host>:9001/):
port 9001 must be reachable from the other machines (firewall).


Other locations for the system package
--------------------------------------
The server finds its resources in ../share/NoMoreWorlds next to its bin/
folder, so bin/ and share/ can also go under /usr/local (with sudo) or under
~/.local (no root):

  tar xzf NoMoreWorlds-VER-x86_64-linux.tar.gz -C /tmp
  install -D -m 755 \
      /tmp/NoMoreWorlds-VER-x86_64-linux/bin/nomoreworlds-server \
      ~/.local/bin/nomoreworlds-server
  mkdir -p ~/.local/share
  cp -r /tmp/NoMoreWorlds-VER-x86_64-linux/share/NoMoreWorlds ~/.local/share/

Without a .cfg, data go to ~/.local/share/NoMoreWorlds/data/ and logs to
~/.local/state/NoMoreWorlds/log/. A per-user configuration goes in
~/.config/NoMoreWorlds/NoMoreWorlds.cfg.


How the server finds its files
------------------------------
At startup the server prints its mode and the folders in use:

  Mode: portable (<folder>)    or    Mode: installed
  Config: ...  Resources: ...  Data: ...  Log: ...

  - Portable mode: the file etc/portable exists next to bin/. Everything is
    in that folder; the only configuration read is etc/NoMoreWorlds.cfg
    there (if present).
  - Installed mode (no etc/portable): the first configuration found among
      ~/.config/NoMoreWorlds/NoMoreWorlds.cfg   (per user)
      /etc/NoMoreWorlds/NoMoreWorlds.cfg        (system)
    otherwise the defaults.

If the data or log folder is not writable, the server stops with a message
naming the folder and the user. Deleting etc/portable turns a portable
folder into an installed one.


Apache
------
Enable the modules:

  sudo a2enmod proxy proxy_wstunnel

In the site's VirtualHost *:443, add:

  # viewer
  Alias /nomoreworlds/ /opt/NoMoreWorlds/www/
  <Directory /opt/NoMoreWorlds/www>
      Require all granted
  </Directory>

  # WebSocket of the server on port 9001
  ProxyPass /s/9001/ ws://127.0.0.1:9001/

(With the portable package, use the www/ folder of the extracted package
instead of /opt/NoMoreWorlds/www; Apache must be able to read it.)

Then check and reload:

  sudo apachectl configtest
  sudo systemctl reload apache2

The browser talks only to Apache over https (wss://); Apache forwards in
plain text to the server on the same machine. With Apache, port 9001 must
not be opened in the firewall.
Warning: the server listens on all interfaces, so if the firewall lets
port 9001 through, the server can also be reached directly, without https.


Start and stop
--------------
The server has a command console and stops when its stdin is closed:
this is why it must be started inside screen, not in the background.

  screen -S nmz
  /opt/NoMoreWorlds/bin/nomoreworlds-server

(portable: <folder>/bin/nomoreworlds-server)

  Ctrl-A then D     detaches the session: the server keeps running
  screen -r nmz     reattaches the session
  help              list of the console commands
  quit              stops the server (then "exit" closes screen)

Note: "quit" does not save the games. To resume them later, first run
"save all" (or "pause all"), then start with --resume all.


Trying the viewer
-----------------
  1. Open the viewer:
     - on localhost: open the file www/index.html of the package directly
       in the browser (e.g. file:///opt/NoMoreWorlds/www/index.html)
     - on a LAN: open index.html from a copy of the www/ folder on the
       browser's machine
     - with Apache over https: https://<host>/nomoreworlds/
  2. The "server" field is already filled in; change it only if the server
     is on another machine or port (on a LAN: ws://<host>:9001/).
  3. id_game: the game to join, then "Connect / Join". The "list" command
     in the server console shows the id_game of the running games.

If it does not connect: the server log, in the folder shown by the "Log:"
line at startup, and, with Apache, its error.log.


Removal
-------
Portable: delete the extracted folder.

System install in /opt:

  sudo rm -r /opt/VERSION /opt/NoMoreWorlds
  sudo rm -r /etc/NoMoreWorlds /var/lib/NoMoreWorlds /var/log/NoMoreWorlds

and remove the lines added in the Apache section.

~/.local: delete ~/.local/bin/nomoreworlds-server, ~/.local/share/NoMoreWorlds,
~/.local/state/NoMoreWorlds and ~/.config/NoMoreWorlds.
