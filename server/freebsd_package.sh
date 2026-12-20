#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Copyright (c) 2026 Basso Marcello (aka nomorelogic)
# https://github.com/nomorelogic/NoMoreWorlds
#
# freebsd_package.sh - builds the FreeBSD portable package
#
# Usage:
#   ./freebsd_package.sh
#
# Compiles the server (release), then prepares in target/package/ and
# compresses into target/:
#   NoMoreWorlds-<version>-<cpu>-freebsd-portable.tar.gz   portable mode
# Differences from linux_package.sh:
# - portable package only: the installed mode follows Linux conventions
#   (/etc, XDG folders), not the FreeBSD ones (/usr/local/etc)
# - the viewer is not compiled: index.html and Viewer.js are taken as they
#   are in the repository
# - the archive is made with the bsdtar of FreeBSD (/usr/bin/tar), which has
#   no option to set the permissions: they are set with chmod on the
#   prepared folder, so target/ must be on a file system that supports chmod
#   (a local disk, not a VirtualBox shared folder)
# Installing: see deploy/README.txt or deploy/LEGGIMI.txt (both included in
# the package).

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
# bsdtar of the base system, not a GNU tar installed from ports
TAR=/usr/bin/tar

if [ "$(uname -s)" != "FreeBSD" ]; then
  echo "ERROR: this script runs on FreeBSD only (on Linux: linux_package.sh)" >&2
  exit 1
fi

# version from the source (NmzConfig.Release), platform from the compiler
VERSION="$(sed -n "s/.*NmzConfig\.Release := '\([^']*\)'.*/\1/p" \
  "$SCRIPT_DIR/src/main/pascal/NmWorlds.ServerUtils.pas")"
if [ -z "$VERSION" ]; then
  echo "ERROR: version not found in NmWorlds.ServerUtils.pas" >&2
  exit 1
fi
PLATFORM="$("$FPC" -iTP)-$("$FPC" -iTO)"
PORTABLE_NAME="NoMoreWorlds-$VERSION-$PLATFORM-portable"
PORTABLE_DIR="$OUT_DIR/package/$PORTABLE_NAME"
TAR_FILE="$OUT_DIR/$PORTABLE_NAME.tar.gz"

# --- Compilation ---
"$SCRIPT_DIR/unix_build.sh" release

# --- Portable package: everything in one folder, no root needed ---
# etc/portable enables portable mode; the .mo files go in languages/
rm -rf "$OUT_DIR/package"
mkdir -p "$PORTABLE_DIR/bin" "$PORTABLE_DIR/share/NoMoreWorlds" \
  "$PORTABLE_DIR/etc" "$PORTABLE_DIR/www" "$PORTABLE_DIR/languages"
cp "$OUT_DIR/nomoreworlds-server" "$PORTABLE_DIR/bin/"
# resources: one folder per world kind (the folder decides the kind),
# only its .json files; trash/ is never packaged
for kind_dir in "$RES_DIR"/*/; do
  kind="$(basename "$kind_dir")"
  [ "$kind" = "trash" ] && continue
  compgen -G "$kind_dir*.json" > /dev/null || continue
  mkdir -p "$PORTABLE_DIR/share/NoMoreWorlds/$kind"
  cp "$kind_dir"*.json "$PORTABLE_DIR/share/NoMoreWorlds/$kind/"
done
cp "$SCRIPT_DIR/NoMoreWorlds.cfg.example" "$SCRIPT_DIR/etc/portable" "$PORTABLE_DIR/etc/"
cp "$LANG_DIR"/*.mo "$PORTABLE_DIR/languages/"
cp "$VIEWER_DIR/index.html" "$VIEWER_DIR/Viewer.js" "$PORTABLE_DIR/www/"
cp "$DEPLOY_DIR/README.txt" "$DEPLOY_DIR/LEGGIMI.txt" "$PROJECT_ROOT/LICENSE" "$PORTABLE_DIR/"

# --- Archive ---
# standard permissions: 755 for folders and the executable, 644 for every
# other file; owner root:wheel
find "$PORTABLE_DIR" -type d -exec chmod 755 {} +
find "$PORTABLE_DIR" -type f -exec chmod 644 {} +
chmod 755 "$PORTABLE_DIR/bin/nomoreworlds-server"
rm -f "$TAR_FILE"
"$TAR" -czf "$TAR_FILE" -C "$OUT_DIR/package" \
  --uid 0 --gid 0 --uname root --gname wheel "$PORTABLE_NAME"

echo "==> Contents of $PORTABLE_NAME.tar.gz:"
"$TAR" -tvzf "$TAR_FILE" | sed 's/^/      /'
echo "==> OK: $TAR_FILE"
