# Installing the portable version on x86_64 GNU/Linux

This guide describes how to install the portable version in a GNU/Linux environment.

Installing the portable package is definitely the fastest and most convenient way to test the server: you don’t need root privileges, and you won’t need to use the `sudo` command.

Everything is contained in a single folder, and you can perform the installation using the regular user account you use to log in to Linux.

### Requirements
- Linux x86_64 with glibc 2.34 or later (check with `ldd --version`)
- zlib

### Download the Package
You can download any release you like; check the changelog for the features of each release to test the version that best suits your needs.
We obviously recommend installing the latest available version.

To obtain the package, you can download it directly from your browser at https://github.com/nomorelogic/NoMoreWorlds/releases

Alternatively, you can use the following `wget` command, remembering to replace “VER” with the desired version (for example, “0.1.1”):

```bash
wget https://github.com/nomorelogic/NoMoreWorlds/releases/download/vVER/NoMoreWorlds-VER-x86_64-linux-portable.tar.gz
```


### Extract the archive

For example, the following command extracts the portable package to the user’s home directory:

```bash
tar xzf NoMoreWorlds-0.1.1-x86_64-linux-portable.tar.gz -C ~
```

At this point, we can already start the server:

```bash
~/NoMoreWorlds-0.1.1-x86_64-linux-portable/bin/nomoreworlds-server
```


The server creates the `data/` (game snapshots, id_game counter) and `log/`
folders in the extracted folder. Type `help` in the console to see the
commands, `quit` to exit.

To try it, type `list` in the server console to see the id_game of the
running games, then open `www/index.html` of the extracted folder in a
browser, set id_game and press “Connect / Join”.

> **Warning:** this is an experimental test version with no
> authentication: anyone who knows the address can connect. Shut the
> server down when the test is over.
