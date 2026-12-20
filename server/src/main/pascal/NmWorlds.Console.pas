{ This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

  Copyright (c) 2026 Basso Marcello (aka nomorelogic)
  https://github.com/nomorelogic/NoMoreWorlds }

unit NmWorlds.Console;

{$mode objfpc}{$H+}
{$I NmWorlds.inc}

{ Command console used to develop and debug the server.
  Runs on the main thread, after server startup: reads a line from stdin
  and executes the command.
  To stop the server, use the "quit" command (empty lines are ignored).
  When stdin is closed, the console and the server stop too
  (e.g. when started with < /dev/null).
}

interface

uses
  SysUtils,
  mormot.core.base,
  mormot.core.unicode,
  NmWorlds.GameManager,
  NmWorlds.Game,
  NmWorlds.I18n;

// reads lines and executes commands until "quit" or until stdin is closed
procedure RunConsole(AMgr: TGameManager);

implementation

procedure WriteHelp;

  // the command is a fixed string, the description is translated
  procedure Line(const ASyntax, ADescription: string);
  begin
    WriteLn(Format('  %-26s %s', [ASyntax, ADescription]));
  end;

begin
  WriteLn(rsConCommands);
  Line('list', rsConHelpList);
  Line('new <kind>/<id_world>', rsConHelpNew);
  Line('resume <id_game>|all', rsConHelpResume);
  Line('save <id_game>|all', rsConHelpSave);
  Line('pause <id_game>|all', rsConHelpPause);
  Line('drop <id_game>', rsConHelpDrop);
  Line('help', rsConHelpHelp);
  Line('quit', rsConHelpQuit);
end;

// "all" -> AAll = True; otherwise an integer id in the Cardinal range (> 0)
function ParseIdOrAll(const AText: string; out AId: Cardinal; out AAll: boolean): boolean;
var
  n: Int64;
begin
  AId := 0;
  AAll := SameText(AText, 'all');
  if AAll then
    Exit(True);
  Result := TryStrToInt64(AText, n) and (n >= 1) and (n <= High(Cardinal));
  if Result then
    AId := n;
end;

// asks for explicit confirmation (anything but the yes key means no)
function Confirm(const AQuestion: string): boolean;
var
  answer: string;
begin
  Write(AQuestion, ' ', rsConYesNoHint, ' ');
  if Eof(Input) then
    Exit(False);
  ReadLn(answer);
  Result := SameText(Trim(answer), rsConYesKey);
end;

// immediate reply to a command about a game (details in the log)
procedure ReplyResult(AIdGame: Cardinal; AOk: boolean);
begin
  if AOk then
    WriteLn(Format(rsConGameDone, [AIdGame]))
  else
    WriteLn(Format(rsConGameFailed, [AIdGame]));
end;

// True if the game is running (in RAM)
function IsRunning(AMgr: TGameManager; AIdGame: Cardinal): boolean;
var
  ids: TCardinalDynArray;
  i: integer;
begin
  Result := False;
  ids := AMgr.GameIds;
  for i := 0 to High(ids) do
    if ids[i] = AIdGame then
      Exit(True);
end;

// runs save or pause on every running game
procedure ForEachGame(AMgr: TGameManager; const ACmd: string);
var
  ids: TCardinalDynArray;
  i: integer;
begin
  ids := AMgr.GameIds;
  if Length(ids) = 0 then
    WriteLn(rsConNoGames);
  for i := 0 to High(ids) do
    if ACmd = 'save' then
      ReplyResult(ids[i], AMgr.SaveSnapshot(ids[i]))
    else
      ReplyResult(ids[i], AMgr.PauseGame(ids[i]));
end;

// parses and executes one command line
procedure ExecuteCommand(AMgr: TGameManager; const ALine: string);
var
  parts: TStringArray;
  cmd, arg: string;
  id: Cardinal;
  all: boolean;
  world: TGame;
  kind: RawUtf8;
begin
  parts := ALine.Split([' ', #9], TStringSplitOptions.ExcludeEmpty);
  cmd := LowerCase(parts[0]);
  arg := '';
  if Length(parts) > 1 then
    arg := parts[1];

  if (cmd = 'help') or (cmd = '?') then
    WriteHelp
  else if cmd = 'list' then
  begin
    if AMgr.GameCount = 0 then
      WriteLn(rsConNoGames)
    else
      Write(AMgr.GamesReport);
  end
  else if cmd = 'new' then
  begin
    // a template is identified by kind and id_world, e.g. NoMoreZombies/8
    if (Length(parts) <> 2) or not ParseWorldRef(arg, kind, id) then
    begin
      WriteLn(Format(rsConBadParam, [cmd]));
      Exit;
    end;
    world := AMgr.CreateGame(kind, id);
    if world <> nil then
      // the registered name, not the one typed (case-insensitive)
      WriteLn(Format(rsConGameStarted, [world.IdGame,
        Utf8ToString(world.WorldKind) + '/' + IntToStr(world.IdWorld)]))
    else
      WriteLn(Format(rsConWorldFailed, [arg]));
  end
  else if (cmd = 'resume') or (cmd = 'save') or
          (cmd = 'pause') or (cmd = 'drop') then
  begin
    if (Length(parts) <> 2) or not ParseIdOrAll(arg, id, all) or
       (all and (cmd = 'drop')) then
    begin
      WriteLn(Format(rsConBadParam, [cmd]));
      Exit;
    end;
    if cmd = 'resume' then
    begin
      if all then
      begin
        AMgr.LoadActiveGames;
        WriteLn(Format(rsConGamesRunning, [AMgr.GameCount]));
      end
      else
      begin
        AMgr.LoadGame(id);
        ReplyResult(id, IsRunning(AMgr, id));
      end;
    end
    else if cmd = 'save' then
    begin
      if all then
        ForEachGame(AMgr, cmd)
      else
        ReplyResult(id, AMgr.SaveSnapshot(id));
    end
    else if cmd = 'pause' then
    begin
      if all then
        ForEachGame(AMgr, cmd)
      else
        ReplyResult(id, AMgr.PauseGame(id));
    end
    else if cmd = 'drop' then
    begin
      if Confirm(Format(rsConDropConfirm, [id])) then
        ReplyResult(id, AMgr.DropGame(id))
      else
        WriteLn(rsConCancelled);
    end;
  end
  else
    WriteLn(Format(rsConUnknownCmd, [cmd]));
end;

procedure RunConsole(AMgr: TGameManager);
var
  line: string;
begin
  WriteLn(rsConReady);
  while True do
  begin
    if Eof(Input) then
    begin
      WriteLn(rsConStdinClosed);
      Exit;
    end;
    ReadLn(line);
    line := Trim(line);
    if line = '' then
      Continue;
    if SameText(line, 'quit') then
      Exit;
    try
      ExecuteCommand(AMgr, line);
    except
      // errors don't stop the server
      on E: Exception do
        WriteLn(Format(rsConCmdError, [E.ClassName, E.Message]));
    end;
  end;
end;

end.
