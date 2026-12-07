#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Copyright (c) 2026 Basso Marcello (aka nomorelogic)
# https://github.com/nomorelogic/NoMoreWorlds
#
# clean.sh - removes the build artifacts (same as "pasbuild clean")

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

rm -rf "$SCRIPT_DIR/target"
echo "==> Removed: $SCRIPT_DIR/target"
