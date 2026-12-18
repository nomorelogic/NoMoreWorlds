{ This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

  Copyright (c) 2026 Basso Marcello (aka nomorelogic)
  https://github.com/nomorelogic/NoMoreWorlds }

unit NmWorlds.I18n;

{$mode objfpc}{$H+}
{$I NmWorlds.inc}

{ Server texts and translation loading.

  - All the server resourcestrings live in this unit, in English:
    one .rsj -> one .pot. NoMoreZombies.Protocol stays English only, without
    translations (development tool, shared with the pas2js viewer).
  - Translations: <resources>/languages/ServerMain.<language>.mo, compiled
    with msgfmt from the matching .po. The name follows the Lazarus project
    (ServerMain.lpi): with i18n enabled, the IDE generates ServerMain.pot in
    that folder and updates the ServerMain.*.po files by itself (unix_build.sh
    does the same with rstconv/msgmerge/msgfmt).
  - The translation must be loaded before the strings are first used:
    NmWorlds.ServerUtils calls it right after reading the .cfg.

  Names: rs prefix + area (Con = console). Commands (list, quit, ...) are
  keywords and are not translated: only their descriptions are here. }

interface

resourcestring
  // NmWorlds.Console
  rsConReady        = 'Console ready: "help" for the commands, "quit" to stop the server';
  rsConCommands     = 'Commands:';
  rsConHelpList     = 'running games';
  rsConHelpNew      = 'new game from an initial world';
  rsConHelpResume   = 'resume a saved game (or all of them)';
  rsConHelpSave     = 'save the snapshot (the game keeps running)';
  rsConHelpPause    = 'save the snapshot and remove the game from RAM';
  rsConHelpDrop     = 'delete the game from RAM and disk (asks for confirmation)';
  rsConHelpHelp     = 'this list';
  rsConHelpQuit     = 'stop the server';
  rsConNoGames      = 'no games running';
  rsConBadParam     = 'invalid parameter for "%s" - see help';
  rsConUnknownCmd   = 'unknown command: "%s" - see help';
  rsConDropConfirm  = 'Delete game %d from RAM and disk? It cannot be undone.';
  // affirmative answer to the confirmation and its hint: translate them
  // together (e.g. Italian: 's' and '(s/N)')
  rsConYesKey       = 'y';
  rsConYesNoHint    = '(y/N)';
  rsConCancelled    = 'cancelled';
  rsConStdinClosed  = 'stdin closed: stopping the server';
  rsConCmdError     = 'ERROR in command: %s: %s';
  // immediate replies to the game commands (details go to the log)
  rsConGameStarted  = 'game %d started from world %d';
  rsConWorldFailed  = 'world %d: no game started - see the log';
  rsConGamesRunning = 'games running: %d';
  rsConGameDone     = 'game %d: done';
  rsConGameFailed   = 'game %d: failed - see the log';

// Loads the translation for ALang from ALangDir (with trailing delimiter).
// ALang as in the .cfg: 'it', 'it_IT', ... The file with the full language
// is tried first (ServerMain.it_IT.mo), then the two-letter one
// (ServerMain.it.mo). '' or 'en': no translation, the texts are already in
// English. Returns True if a file was loaded.
function LoadTranslation(const ALangDir, ALang: string): boolean;

implementation

uses
  SysUtils,
  gettext;

const
  PO_BASENAME = 'ServerMain';

function TryLoadMo(const AFileName: string): boolean;
var
  mo: TMOFile;
begin
  Result := FileExists(AFileName);
  if not Result then
    Exit;
  mo := TMOFile.Create(AFileName);
  try
    TranslateResourceStrings(mo);
  finally
    mo.Free;
  end;
end;

function LoadTranslation(const ALangDir, ALang: string): boolean;
var
  lang: string;
begin
  Result := False;
  lang := Trim(ALang);
  if (lang = '') or SameText(Copy(lang, 1, 2), 'en') then
    Exit;
  Result := TryLoadMo(ALangDir + PO_BASENAME + '.' + lang + '.mo');
  if not Result and (Length(lang) > 2) then
    Result := TryLoadMo(ALangDir + PO_BASENAME + '.' + Copy(lang, 1, 2) + '.mo');
end;

end.
