{ This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

  Copyright (c) 2026 Basso Marcello (aka nomorelogic)
  https://github.com/nomorelogic/NoMoreWorlds }

program ServerMain;

{$mode objfpc}{$H+}
{$I NmWorlds.inc}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Classes,
  SysUtils,
  mormot.core.base,
  mormot.core.os,
  mormot.core.log,
  mormot.net.server,
  mormot.net.ws.core,
  mormot.net.ws.server,
  NmWorlds.Db,
  NmWorlds.GameManager,
  NmWorlds.WsProtocol,
  NmWorlds.Console,
  NmWorlds.ServerUtils,
  NmWorlds.Log,
  // world kinds compiled in: each unit registers its kind in its
  // initialization section (only the units listed here are linked)
  NoMoreZombies.Game;

type
  { TTickThread
    Metronome that drives the server ticks (~20 per second). }
  TTickThread = class(TThread)
  private
    fGameMgr: TGameManager;
  protected
    procedure Execute; override;
  public
    constructor Create(aGameMgr: TGameManager);
  end;

constructor TTickThread.Create(aGameMgr: TGameManager);
begin
  inherited Create(False);
  fGameMgr := aGameMgr;
  FreeOnTerminate := False;
end;

procedure TTickThread.Execute;
begin
  SetCurrentThreadName('tick');  // thread name, used in log lines
  while not Terminated do
  begin
    fGameMgr.TickAll;
    Sleep(50);  // 20 Hz
  end;
end;

type
  TStartMode = (smNew, smResume);

{ Run parameters:
    --new <kind>/<id_world>  new game from world id_world of that kind
    --new all                new games for all enabled worlds (all kinds)
    --resume <id_game>       resume a game identified by id_game
    --resume all             resume all saved games
    [no parameter]           same as: --new all
    AId = 0 means "all". Returns False on invalid parameters. }
function ParseStartArgs(out AMode: TStartMode; out AKind: RawUtf8;
  out AId: Cardinal): boolean;
var
  opt, val: string;
  n: Int64;
begin
  Result := False;
  AMode := smNew;
  AKind := '';
  AId := 0;
  if ParamCount = 0 then
    Exit(True);
  if ParamCount <> 2 then
    Exit;

  opt := LowerCase(ParamStr(1));
  if opt = '--new' then
    AMode := smNew
  else if opt = '--resume' then
    AMode := smResume
  else
    Exit;

  val := ParamStr(2);
  if LowerCase(val) = 'all' then
    Exit(True);

  if AMode = smNew then
    // a template is identified by kind and id_world: "--new 8" is refused
    Exit(ParseWorldRef(val, AKind, AId));

  if not TryStrToInt64(val, n) or (n < 1) or (n > High(Cardinal)) then
    Exit;
  AId := n;
  Result := True;
end;

procedure WriteUsage;
begin
  WriteLn('Usage: ', ExtractFileName(ParamStr(0)), ' [--new <kind>/<id_world>|all | --resume <id_game>|all]');
  WriteLn('  --new <kind>/<id_world>  new game from world id_world of that kind');
  WriteLn('                           (e.g. --new NoMoreZombies/8)');
  WriteLn('  --new all                new games for all enabled worlds');
  WriteLn('  --resume <id_game>       resume a game identified by id_game');
  WriteLn('  --resume all             resume all saved games');
  WriteLn('  [no parameter]           same as: --new all');
end;

var
  startMode: TStartMode;
  startKind: RawUtf8;
  startId: Cardinal;
  {$IFNDEF NMZ_DBPG_FREEZED}
  db: TNmDatabase;
  {$ENDIF}
  wsServer: TWebSocketServer;
  gameMgr: TGameManager;
  protocol: TWorldsWsProtocol;
  ticker: TTickThread;
begin
  // parse start parameters
  if not ParseStartArgs(startMode, startKind, startId) then
  begin
    WriteLn('Invalid parameters.');
    WriteUsage;
    ExitCode := 1;
    Exit;
  end;

  try
    TNmzLog.Add.Log(sllInfo, 'server starting');
    Randomize;

    {$IFNDEF NMZ_DBPG_FREEZED}
    // db := TNmDatabase.Create(DB_HOST_PORT, DB_NAME, DB_USER, DB_PASSWORD);
    db := TNmDatabase.Create(NmzDbConf.DbHost + ':' + NmzDbConf.DbPort, NmzDbConf.DbName, NmzDbConf.DbUser, NmzDbConf.DbPass);
    {$ENDIF}
    try
      {$IFNDEF NMZ_DBPG_FREEZED}
      if db.CheckConnection then
        WriteLn('DB: Connected to ', NmzDbConf.DbHost + ':' + NmzDbConf.DbPort, '/', NmzDbConf.DbName)
      else
        WriteLn('DB: WARNING, connection failed!');
      {$ENDIF}

      wsServer := TWebSocketServer.Create(NmzConfig.Port, nil, nil, 'nomoreworlds');
      try
        // Log.WsBinary: binary frame content from mormot
        // (when NMZ_LOG_WS_CONTENT and level=debug)
        if NmzLogWsBinary then
          wsServer.Settings^.LogDetails := [logBinaryFrameContent];
        gameMgr := TGameManager.Create(wsServer);
        try
          wsServer.OnWebSocketConnect := @gameMgr.HandleClientConnect;
          wsServer.OnWebSocketDisconnect := @gameMgr.HandleClientDisconnect;

          protocol := TWorldsWsProtocol.Create('', gameMgr);
          wsServer.WebSocketProtocols.Add(protocol);

          // load games as specified in parameters
          case startMode of
            smNew:
              if startId = 0 then
                gameMgr.LoadActiveWorlds
              else
                gameMgr.CreateGame(startKind, startId);
            smResume:
              if startId = 0 then
                gameMgr.LoadActiveGames
              else
                gameMgr.LoadGame(startId);
          end;
          if gameMgr.GameCount = 0 then
            TNmzLog.Add.Log(sllWarning, 'no game running');

          TNmzLog.Add.Log(sllInfo, 'WebSocket listening on port %', [NmzConfig.Port]);

          ticker := TTickThread.Create(gameMgr);
          try
            // run NoMoreWorlds command console (development/debug): "quit" to exit
            RunConsole(gameMgr);
          finally
            ticker.Terminate;
            ticker.WaitFor;
            ticker.Free;
          end;
        finally
          // free the server first: closing the open connections calls
          // HandleClientDisconnect, which uses gameMgr. The outer
          // wsServer.Free then finds nil and does nothing.
          FreeAndNil(wsServer);
          gameMgr.Free;
        end;
      finally
        wsServer.Free;
      end;
    finally
      {$IFNDEF NMZ_DBPG_FREEZED}
      db.Free;
      {$ENDIF}
    end;
  except
    on E: Exception do
    begin
      // fatal error: report to console and log.
      WriteLn('FATAL ERROR: ', E.ClassName, ': ', E.Message);
      TNmzLog.Add.Log(sllError, 'fatal error: %: %', [E.ClassName, E.Message]);
    end;
  end;
end.
