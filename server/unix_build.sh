#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Copyright (c) 2026 Basso Marcello (aka nomorelogic)
# https://github.com/nomorelogic/NoMoreWorlds
#
# unix_build.sh - compiles the game server (Free Pascal + mORMot2)
#
# Usage:
#   ./unix_build.sh           # asks "Build in debug mode (Y/n)?": Y (or Enter) = debug,
#                             # n = default build (same as "pasbuild compile");
#                             # without a terminal (e.g. pipeline) it does not ask and builds the default
#   ./unix_build.sh debug     # build with debug symbols/checks and -dNMZ_DEBUG
#   ./unix_build.sh release   # optimized build for release
#
# The folder layout and names deliberately follow the PasBuild
# conventions (Maven style), so if the project moves to PasBuild later,
# this script translates almost line by line into project.xml.
# Exception: resources (share/NoMoreWorlds/) and translations (languages/)
# follow the install layout, so that the development tree is also a
# portable install.

set -euo pipefail

# --- Path resolution, independent of where the script is run from ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

MORMOT_SRC="$PROJECT_ROOT/mormot2/vendor/mORMot2/src"
SHARED_SRC="$PROJECT_ROOT/SharedSources"
MAIN_SRC_DIR="$SCRIPT_DIR/src/main/pascal"
GAMES_SRC_DIR="$MAIN_SRC_DIR/games"   # world kinds (NoMoreZombies.*, ...)
MAIN_SOURCE="$MAIN_SRC_DIR/ServerMain.pas"

OUT_DIR="$SCRIPT_DIR/target"
UNITS_DIR="$OUT_DIR/units"
EXE_NAME="nomoreworlds-server"

PROFILE="${1:-}"

# Without an explicit profile it asks, but only if there is a terminal: a
# pipeline (non-interactive stdin) must not hang, and with no answer the
# default build is made, never the debug one (debug also compiles the
# logging of WebSocket frame contents, see NmWorlds.inc).
if [ -z "$PROFILE" ] && [ -t 0 ]; then
  read -r -p "Build in debug mode (Y/n)? " answer
  case "$answer" in
    ""|[Yy]*) PROFILE="debug" ;;
    *)        PROFILE="" ;;
  esac
fi

# fpc compiler to use: comment/uncomment one of the next 2 lines
FPC="$(which fpc)"
# FPC="/path/to/alternative/fpc/compiler/fpc"

# --- mORMot2 subfolders actually used by the server ---
# (they would be the <path> entries in <unitPaths> of a future mormot2/project.xml)
MORMOT_PATHS=(
  "$MORMOT_SRC/core"
  "$MORMOT_SRC/net"
  "$MORMOT_SRC/db"
  "$MORMOT_SRC/rest"
  "$MORMOT_SRC/orm"
  "$MORMOT_SRC/lib"
  "$MORMOT_SRC/crypt"
  # add other mORMot2 subfolders here if/when needed
)

for p in "${MORMOT_PATHS[@]}"; do
  if [ ! -d "$p" ]; then
    echo "ERROR: mORMot2 folder not found: $p" >&2
    echo "       mORMot2 is part of the repository: restore mormot2/vendor/mORMot2" >&2
    exit 1
  fi
done

if [ ! -f "$MAIN_SOURCE" ]; then
  echo "ERROR: main source not found: $MAIN_SOURCE" >&2
  exit 1
fi

mkdir -p "$UNITS_DIR"

# --- Cleanup of the project's compiled units ---
# FPC recompiles a unit only when its source changes, not when the options
# change (-dNMZ_DEBUG, -g, ...): switching profile would reuse units
# compiled with the wrong options. So only the compiled files of the
# project's units (src/main/pascal, its games folder and SharedSources) are deleted, and they
# are always recompiled; the mORMot ones stay and are not recompiled
# (faster than -B, which recompiles everything).
shopt -s nullglob
for src in "$MAIN_SRC_DIR"/*.pas "$MAIN_SRC_DIR"/*.pp "$GAMES_SRC_DIR"/*.pas "$GAMES_SRC_DIR"/*.pp "$SHARED_SRC"/*.pas "$SHARED_SRC"/*.pp; do
  base="$(basename "${src%.*}")"
  find "$UNITS_DIR" -maxdepth 1 -type f -iname "$base.*" -delete
done
shopt -u nullglob

# --- Building the -Fu / -Fi flags ---
FU_FLAGS=()
FI_FLAGS=()
for p in "${MORMOT_PATHS[@]}"; do
  FU_FLAGS+=("-Fu$p")
  FI_FLAGS+=("-Fi$p")
done
FU_FLAGS+=("-Fu$SHARED_SRC" "-Fi$SHARED_SRC")
FU_FLAGS+=("-Fu$MAIN_SRC_DIR")
# games: NmWorlds.inc is in MAIN_SRC_DIR, hence the -Fi
FU_FLAGS+=("-Fu$GAMES_SRC_DIR" "-Fi$MAIN_SRC_DIR")
# mORMot2 static libraries (libdeflatepas.a, etc.) for the compiler's platform
FU_FLAGS+=("-Fl$MORMOT_SRC/../static/$("$FPC" -iTP)-$("$FPC" -iTO)")

# --- Compiler options: defaults always applied (as PasBuild would) ---
# Each profile passes the same options as the build mode of the same name in
# src/main/pascal/ServerMain.lpi (Default, Debug, Release), so unix_build.sh and
# Lazarus produce the same executable: if one changes, the other must
# change too. -Scghi and -Cg are the Lazarus defaults.
COMPILER_OPTS=(-Mobjfpc -Scghi -Cg -O1)

# --- Profiles (same as <profiles><profile> in project.xml) ---
case "$PROFILE" in
  debug)
    # NMZ_DEBUG: debug-only features, see NmWorlds.inc
    COMPILER_OPTS+=(-Sa -CirotR -gw3 -gl -gh -gt -dNMZ_DEBUG)
    ;;
  release)
    # -B: in release everything is recompiled, mORMot included, so that its
    # units are compiled with -O3 too (the cleanup above only touches the
    # project's units). -B is only here: in Lazarus it is Run > Build
    COMPILER_OPTS+=(-O3 -CX -XX -Xs -B)
    ;;
  "")
    COMPILER_OPTS+=(-g -gl)
    ;;
  *)
    echo "Unknown profile: '$PROFILE' (valid values: debug, release)" >&2
    exit 1
    ;;
esac

echo "==> Compiling $EXE_NAME (profile: ${PROFILE:-default})"
echo "==> mORMot2 from: $MORMOT_SRC"
echo "==> SharedSources from: $SHARED_SRC"

"$FPC" "${COMPILER_OPTS[@]}" \
  -FE"$OUT_DIR" \
  -FU"$UNITS_DIR" \
  "${FU_FLAGS[@]}" \
  "${FI_FLAGS[@]}" \
  -o"$EXE_NAME" \
  "$MAIN_SOURCE"

echo "==> OK: $OUT_DIR/$EXE_NAME"

# --- Translations (i18n) ---
# All the server resourcestrings live in NmWorlds.I18n: the compiler writes
# their .rsj in the units folder. From there:
#   .rsj --rstconv--> ServerMain.pot --msgmerge--> ServerMain.<lang>.po --msgfmt--> .mo
# The .po files are translated by hand (or with Poedit); new strings show up
# untranslated, changed ones as "fuzzy", and stay out of the .mo until they
# are reviewed. Without the gettext tools the build does not fail: it warns
# and leaves the .mo files as they are.
LANG_DIR="$SCRIPT_DIR/languages"   # .pot, .po and .mo (the server reads the .mo files from here in portable mode)
RSJ_FILE="$UNITS_DIR/NmWorlds.I18n.rsj"
POT_FILE="$LANG_DIR/ServerMain.pot"

# rstconv from the same FPC used to compile, otherwise the one in PATH
RSTCONV="$(dirname "$FPC")/rstconv"
[ -x "$RSTCONV" ] || RSTCONV="$(command -v rstconv || true)"

if [ ! -f "$RSJ_FILE" ]; then
  echo "==> i18n: $RSJ_FILE not found, translations not updated" >&2
elif [ -z "$RSTCONV" ]; then
  echo "==> i18n: rstconv not found, translations not updated" >&2
else
  mkdir -p "$LANG_DIR"
  "$RSTCONV" -c UTF-8 -i "$RSJ_FILE" -o "$POT_FILE"
  echo "==> i18n: updated $POT_FILE"

  if ! command -v msgmerge >/dev/null || ! command -v msgfmt >/dev/null; then
    echo "==> i18n: msgmerge/msgfmt not found (gettext package), .po and .mo not updated" >&2
  else
    shopt -s nullglob
    for po in "$LANG_DIR"/ServerMain.*.po; do
      msgmerge --quiet --update --backup=none "$po" "$POT_FILE"
      msgfmt --check -o "${po%.po}.mo" "$po"
      echo "==> i18n: $(basename "$po") -> $(basename "${po%.po}.mo"): $(msgfmt --statistics -o /dev/null "$po" 2>&1)"
    done
    shopt -u nullglob
  fi
fi
