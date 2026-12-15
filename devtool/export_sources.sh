#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Copyright (c) 2026 Basso Marcello (aka nomorelogic)
# https://github.com/nomorelogic/NoMoreWorlds
#
# export_sources.sh - DEVELOPMENT TOOL: exports the source files of the
# working tree into an archive, to build and test on another machine
# (FreeBSD, Windows, ...)
#
# Usage:
#   ./export_sources.sh <destination folder>
#
# Creates <destination folder>/nmworlds-src-YYYYMMDD_HHMM.tgz with the files
# tracked by git plus the new ones not yet added (so uncommitted work can be
# tested too), as they are now in the working tree; the files ignored by git
# (target/, data/, log/, bak/, ...) are left out. The destination folder
# must exist.

set -euo pipefail

if [ $# -ne 1 ]; then
  echo "Usage: $0 <destination folder>" >&2
  exit 1
fi
DEST="$1"
if [ ! -d "$DEST" ]; then
  echo "ERROR: destination folder not found: $DEST" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
ARCHIVE="$(cd "$DEST" && pwd)/nmworlds-src-$(date +%Y%m%d_%H%M).tgz"

cd "$PROJECT_ROOT"
if [ -n "$(git status --porcelain)" ]; then
  echo "==> note: the working tree has uncommitted changes, they are exported too"
fi

# tracked files deleted (or renamed) in the working tree are still listed by
# git ls-files: they are skipped, tar would stop on them
git ls-files -co --exclude-standard -z |
  while IFS= read -r -d '' f; do
    [ -e "$f" ] && printf '%s\0' "$f"
  done |
  tar --null -T - -czf "$ARCHIVE"

echo "==> OK: $ARCHIVE ($(du -h "$ARCHIVE" | cut -f1), $(tar tzf "$ARCHIVE" | wc -l) files)"
