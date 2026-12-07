#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Copyright (c) 2026 Basso Marcello (aka nomorelogic)
# https://github.com/nomorelogic/NoMoreWorlds
#
# compile.sh - compiles the development client (Viewer.lpr -> Viewer.js)
# Works from any folder: it moves to its own folder first.

cd "$(dirname "${BASH_SOURCE[0]}")"

# pas2js compiler to use: comment/uncomment one of the next 2 lines
# pas2js="$(which pas2js)"
pas2js="$HOME/devtools/pas2js/pas2js_301/bin/pas2js"

$pas2js -Jc -Jirtl.js -Fu../../../SharedSources Viewer.lpr
