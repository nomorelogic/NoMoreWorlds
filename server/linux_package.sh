#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Copyright (c) 2026 Basso Marcello (aka nomorelogic)
# https://github.com/nomorelogic/NoMoreWorlds
#
# linux_package.sh - builds the two release packages
#
# Usage:
#   ./linux_package.sh
#
# Compiles the server (release) and the viewer once, then prepares in
# target/package/ and compresses into target/:
#   NoMoreWorlds-<version>-<cpu>-<os>-portable.tar.gz   portable mode
#   NoMoreWorlds-<version>-<cpu>-<os>.tar.gz            system (installed) mode
# Installing on the server: see deploy/README.txt or deploy/LEGGIMI.txt
# (both included in the package).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# fpc compiler to use: comment/uncomment one of the next 2 lines
FPC="$(which fpc)"
# FPC="/path/to/alternative/fpc/compiler/fpc"
RES_DIR="$SCRIPT_DIR/share/NoMoreWorlds"
LANG_DIR="$SCRIPT_DIR/languages"
DEPLOY_DIR="$SCRIPT_DIR/deploy"
VIEWER_DIR="$PROJECT_ROOT/devtool/src/devclient_pas2js"
OUT_DIR="$SCRIPT_DIR/target"

# version from the source (NmzConfig.Release), platform from the compiler
VERSION="$(sed -n "s/.*NmzConfig\.Release := '\([^']*\)'.*/\1/p" \
  "$SCRIPT_DIR/src/main/pascal/NmWorlds.ServerUtils.pas")"
if [ -z "$VERSION" ]; then
  echo "ERROR: version not found in NmWorlds.ServerUtils.pas" >&2
  exit 1
fi
PLATFORM="$("$FPC" -iTP)-$("$FPC" -iTO)"
BASE_NAME="NoMoreWorlds-$VERSION-$PLATFORM"

# --- Compilation (once, for both packages) ---
"$SCRIPT_DIR/unix_build.sh" release
echo "==> Compiling the viewer"
(cd "$VIEWER_DIR" && bash compile.sh > /dev/null)

# files common to both packages; $1 = package folder
copy_common() {
  mkdir -p "$1/bin" "$1/share/NoMoreWorlds" "$1/etc" "$1/www"
  cp "$OUT_DIR/nomoreworlds-server" "$1/bin/"
  # resources: one folder per world kind (the folder decides the kind),
  # only its .json files; trash/ is never packaged
  for kind_dir in "$RES_DIR"/*/; do
    kind="$(basename "$kind_dir")"
    [ "$kind" = "trash" ] && continue
    compgen -G "$kind_dir*.json" > /dev/null || continue
    mkdir -p "$1/share/NoMoreWorlds/$kind"
    cp "$kind_dir"*.json "$1/share/NoMoreWorlds/$kind/"
  done
  cp "$SCRIPT_DIR/NoMoreWorlds.cfg.example" "$1/etc/"
  cp "$VIEWER_DIR/index.html" "$VIEWER_DIR/Viewer.js" "$1/www/"
  cp "$DEPLOY_DIR/README.txt" "$DEPLOY_DIR/LEGGIMI.txt" "$1/"
  cp "$PROJECT_ROOT/LICENSE" "$1/"
}

# --- Archive ---
# $1 = package name (folder in target/package/), creates target/$1.tar.gz
# standard owner and permissions: 755 for folders and the executable, 644
# for every other file. They are set by tar, not by chmod: here the files
# may have unusual permissions that chmod cannot change (e.g. 770 and the
# x bit on everything on a VirtualBox shared folder), while on the server
# Apache must be able to read www/ and the server user the configuration
make_tar() {
  local name="$1"
  local tar_file="$OUT_DIR/$name.tar.gz"
  local tar_plain="${tar_file%.gz}"
  rm -f "$tar_plain" "$tar_file"
  (
    cd "$OUT_DIR/package"
    { find "$name" -type d; echo "$name/bin/nomoreworlds-server"; } | sort |
      tar cf "$tar_plain" --owner=0 --group=0 --mode='u=rwx,go=rx' --no-recursion -T -
    find "$name" -type f ! -path "$name/bin/nomoreworlds-server" | sort |
      tar rf "$tar_plain" --owner=0 --group=0 --mode='u=rw,go=r' --no-recursion -T -
  )
  gzip -f "$tar_plain"
  echo "==> Contents of $name.tar.gz:"
  tar tzf "$tar_file" | sed 's/^/      /'
  echo "==> OK: $tar_file"
}

rm -rf "$OUT_DIR/package"

# --- Portable package: everything in one folder, no root needed ---
# etc/portable enables portable mode; the .mo files go in languages/
PORTABLE_NAME="$BASE_NAME-portable"
PORTABLE_DIR="$OUT_DIR/package/$PORTABLE_NAME"
copy_common "$PORTABLE_DIR"
mkdir -p "$PORTABLE_DIR/languages"
cp "$LANG_DIR"/*.mo "$PORTABLE_DIR/languages/"
cp "$SCRIPT_DIR/etc/portable" "$PORTABLE_DIR/etc/"
make_tar "$PORTABLE_NAME"

# --- System package: installed mode (/opt, /usr/local, ~/.local) ---
# no etc/portable; the .mo files go in share/NoMoreWorlds/languages/;
# NoMoreWorlds.cfg.system is copied by hand to /etc/NoMoreWorlds/
SYSTEM_NAME="$BASE_NAME"
SYSTEM_DIR="$OUT_DIR/package/$SYSTEM_NAME"
copy_common "$SYSTEM_DIR"
mkdir -p "$SYSTEM_DIR/share/NoMoreWorlds/languages"
cp "$LANG_DIR"/*.mo "$SYSTEM_DIR/share/NoMoreWorlds/languages/"
cp "$DEPLOY_DIR/NoMoreWorlds.cfg.system" "$SYSTEM_DIR/etc/"
make_tar "$SYSTEM_NAME"
