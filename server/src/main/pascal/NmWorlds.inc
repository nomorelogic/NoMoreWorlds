{ This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

  Copyright (c) 2026 Basso Marcello (aka nomorelogic)
  https://github.com/nomorelogic/NoMoreWorlds }

{$DEFINE NMZ_DBPG_FREEZED}

// Debug build: NMZ_DEBUG is passed to the compiler by unix_build.sh
// (answer Y to the question, or the "debug" profile) or by the Lazarus
// Debug build mode (-dNMZ_DEBUG in the custom options).
{$IFDEF NMZ_DEBUG}
  // logging of WebSocket frame contents (Log.WsText and Log.WsBinary keys):
  // left out of release builds for security (tokens, credentials, chat)
  {$DEFINE NMZ_LOG_WS_CONTENT}
{$ENDIF}
