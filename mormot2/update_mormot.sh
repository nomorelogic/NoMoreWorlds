#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Copyright (c) 2026 Basso Marcello (aka nomorelogic)
# https://github.com/nomorelogic/NoMoreWorlds
#
# update_mormot.sh - MAINTAINER TOOL: replaces the copy of mORMot2 included
# in the repository (mormot2/vendor/mORMot2) with the commit written in
# mormot2/version.txt
#
# Usage:
#   ./update_mormot.sh
#
# Who builds NoMoreWorlds never needs this script: mORMot2 is part of the
# repository. It is run only to move to another mORMot2 version:
#   1. write the new commit in mormot2/version.txt
#   2. run this script (Linux or FreeBSD; needs git, tar and curl, wget or fetch)
#   3. build and test on every platform
#   4. commit mormot2/version.txt, mormot2/vendor/ (and mormot2/patches/ if
#      changed) in a commit of their own, that contains nothing else (the
#      diff is very large)
#
# What is copied into mormot2/vendor/mORMot2:
#   - src/, LICENCE.md, README.md of the commit (no examples, tests, docs)
#   - static/<cpu>-<os>/ for the platforms in STATIC_PLATFORMS only (and
#     static/delphi/, also needed by FPC on Win64), plus static/README.md
#     and static/dev.sha256. The static libraries are not in
#     the mORMot2 git repository: mORMot2 publishes only the latest package,
#     and each commit lists in static/dev.sha256 the SHA-256 of the package
#     it expects. The package is downloaded only if the expected checksum
#     changed, and used only if it matches.
#   - then the local patches in mormot2/patches/*.patch are applied, in name
#     order (each one explains why it exists and when it can be deleted);
#     if one does not apply, the script stops and changes nothing
# The previous content of mormot2/vendor/mORMot2 is deleted: never edit the
# files there by hand, add a patch to mormot2/patches/ instead (and list it
# in version.txt).
#
# mORMot2 git data is kept in mormot2/upstream.git (bare clone, ignored by
# git), created on the first run and reused afterwards.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSION_FILE="$SCRIPT_DIR/version.txt"
VENDOR_DIR="$SCRIPT_DIR/vendor/mORMot2"
CACHE_DIR="$SCRIPT_DIR/upstream.git"
PATCHES_DIR="$SCRIPT_DIR/patches"
MORMOT_URL="https://github.com/synopse/mORMot2.git"
STATIC_URL="https://synopse.info/files/mormot2static.tgz"
# delphi: despite the name, FPC on Win64 links some objects from there too
# (e.g. sha512-x64sse4.obj and crc32c64.obj in mormot.crypt.core.asmx64.inc)
STATIC_PLATFORMS=(x86_64-linux x86_64-freebsd x86_64-win64 delphi)

die() {
  echo "ERROR: $*" >&2
  exit 1
}

for tool in git tar; do
  command -v "$tool" >/dev/null || die "$tool not found"
done

# --- Commit from version.txt ---
[ -f "$VERSION_FILE" ] || die "$VERSION_FILE not found"
COMMIT="$(grep -v '^[[:space:]]*#' "$VERSION_FILE" | tr -d '[:space:]' | head -c 40)"
case "$COMMIT" in
  *[!0-9a-f]*|"") die "no valid commit hash in $VERSION_FILE" ;;
esac
[ ${#COMMIT} -eq 40 ] || die "the commit in $VERSION_FILE must be the full 40 character hash"
echo "==> mORMot2 commit: $COMMIT"

ugit() {
  git --git-dir="$CACHE_DIR" "$@"
}

# --- mORMot2 git data (bare clone kept as a cache) ---
if [ ! -d "$CACHE_DIR" ]; then
  echo "==> cloning $MORMOT_URL into $CACHE_DIR (only the first time)"
  git clone --quiet --bare "$MORMOT_URL" "$CACHE_DIR"
fi
if ! ugit cat-file -e "$COMMIT^{commit}" 2>/dev/null; then
  echo "==> fetching from $MORMOT_URL"
  ugit fetch --quiet "$MORMOT_URL" '+refs/heads/*:refs/heads/*'
  ugit cat-file -e "$COMMIT^{commit}" 2>/dev/null ||
    die "commit $COMMIT not found in $MORMOT_URL"
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/static"

# --- Static libraries: reuse the installed ones or download them ---
ugit show "$COMMIT:static/dev.sha256" > "$tmp/dev.sha256"
EXPECTED="$(grep 'mormot2static\.tgz' "$tmp/dev.sha256" | awk '{print $1}')"
[ -n "$EXPECTED" ] || die "no checksum for mormot2static.tgz in static/dev.sha256 of $COMMIT"

reuse=true
if [ ! -f "$VENDOR_DIR/static/dev.sha256" ] ||
   [ "$(grep 'mormot2static\.tgz' "$VENDOR_DIR/static/dev.sha256" | awk '{print $1}')" != "$EXPECTED" ]; then
  reuse=false
fi
for p in "${STATIC_PLATFORMS[@]}"; do
  [ -d "$VENDOR_DIR/static/$p" ] || reuse=false
done

if $reuse; then
  echo "==> static libraries unchanged ($EXPECTED), reused"
  for p in "${STATIC_PLATFORMS[@]}"; do
    cp -R "$VENDOR_DIR/static/$p" "$tmp/static/"
  done
else
  # sha256 tool: sha256sum (Linux), sha256 (FreeBSD)
  if command -v sha256sum >/dev/null; then
    sha256_of() { sha256sum "$1" | awk '{print $1}'; }
  elif command -v sha256 >/dev/null; then
    sha256_of() { sha256 -q "$1"; }
  else
    die "sha256sum or sha256 not found"
  fi
  echo "==> downloading $STATIC_URL"
  if command -v curl >/dev/null; then
    curl -fsSL -o "$tmp/static.tgz" "$STATIC_URL"
  elif command -v wget >/dev/null; then
    wget -q -O "$tmp/static.tgz" "$STATIC_URL"
  elif command -v fetch >/dev/null; then
    fetch -q -o "$tmp/static.tgz" "$STATIC_URL"
  else
    die "curl, wget or fetch not found"
  fi
  actual="$(sha256_of "$tmp/static.tgz")"
  if [ "$actual" != "$EXPECTED" ]; then
    die "the package published now (SHA-256 $actual) is not the one expected by commit $COMMIT ($EXPECTED): nothing changed. Choose a commit whose static/dev.sha256 matches, or get the package from https://github.com/synopse/mORMot2/releases"
  fi
  mkdir -p "$tmp/unpacked"
  tar xzf "$tmp/static.tgz" -C "$tmp/unpacked"
  for p in "${STATIC_PLATFORMS[@]}"; do
    src="$(find "$tmp/unpacked" -type d -name "$p" | head -1)"
    [ -n "$src" ] || die "folder $p not found in the static package"
    cp -R "$src" "$tmp/static/"
  done
  echo "==> static libraries verified ($EXPECTED)"
fi

# --- New copy, prepared in the temporary folder ---
NEW_DIR="$tmp/mORMot2"
mkdir -p "$NEW_DIR/static"
# -m: files get the current time, so FPC recompiles the mORMot units
ugit archive "$COMMIT" src LICENCE.md README.md | tar xmf - -C "$NEW_DIR"
ugit show "$COMMIT:static/README.md" > "$NEW_DIR/static/README.md"
cp "$tmp/dev.sha256" "$NEW_DIR/static/dev.sha256"
for p in "${STATIC_PLATFORMS[@]}"; do
  cp -R "$tmp/static/$p" "$NEW_DIR/static/"
done

# --- Local patches: mormot2/patches/*.patch, in name order ---
# A patch that no longer applies (e.g. upstream changed or fixed that code)
# stops the script before the copy in the repository is touched.
shopt -s nullglob
PATCHES=("$PATCHES_DIR"/*.patch)
shopt -u nullglob
for p in "${PATCHES[@]}"; do
  echo "==> applying local patch $(basename "$p")"
  (cd "$NEW_DIR" && git apply "$p") ||
    die "local patch $p does not apply to $COMMIT: nothing changed. If upstream fixed the problem, delete the patch and its line in $VERSION_FILE"
done

# --- Replace the copy in the repository ---
rm -rf "$VENDOR_DIR"
mkdir -p "$(dirname "$VENDOR_DIR")"
cp -R "$NEW_DIR" "$VENDOR_DIR"

echo "==> OK: $VENDOR_DIR now holds mORMot2 $COMMIT"
echo "    static libraries: ${STATIC_PLATFORMS[*]}"
echo "    local patches: ${#PATCHES[@]}"
echo "    next: build and test, then commit mormot2/version.txt,"
echo "    mormot2/vendor/ and mormot2/patches/ in a commit of their own"
