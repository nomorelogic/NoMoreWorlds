#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Copyright (c) 2026 Basso Marcello (aka nomorelogic)
# https://github.com/nomorelogic/NoMoreWorlds
#
# ci-build.sh - single entry point for CI/CD.
#
# Today it just calls server/unix_build.sh, but keeping it separate means the
# CI pipeline never has to change, even if the project grows later (more
# modules, more scripts, or the move to "pasbuild compile").
#
# Usage:
#   ./ci-build.sh            # release build (the CI default)
#   ./ci-build.sh debug      # another profile

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROFILE="${1:-release}"

echo "=== CI build: server (profile: $PROFILE) ==="
"$SCRIPT_DIR/unix_build.sh" "$PROFILE"

# Minimal check that the executable was produced
if [ ! -x "$SCRIPT_DIR/target/nomoreworlds-server" ]; then
  echo "ERROR: executable not found after the build" >&2
  exit 1
fi

echo "=== CI build completed ==="
