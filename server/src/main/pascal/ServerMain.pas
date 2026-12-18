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
  NmWorlds.World,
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
    fWorldMgr: TWorldManager;
  protected
    procedure Execute; override;
  public
    constructor Create(aWorldMgr: TWorldManager);
  end;

constructor TTickThread.Create(aWorldMgr: TWorldManager);
begin
  inherited Create(False);
  fWorldMgr := aWorldMgr;
  FreeOnTerminate := False;
end;

procedure TTickThread.Execute;
begin
  SetCurrentThreadName('tick');  // thread name, used in log lines
  while not Terminated do
  begin
    fWorldMgr.TickAll;
    Sleep(50);  // 20 Hz
  end;
end;

type
  TStartMode = (smNew, smResume);

{ Run parameters:
    --new <id_world>    new game from world identified by id_world
    --new all           new games for all enabled worlds
    --resume <id_game>  resume a game identified by id_game
    --resume all        resume all saved games
    [no parameter]      same as: --new all
    AId = 0 means "all". Returns False on invalid parameters. }
function ParseStartArgs(out AMode: TStartMode; out AId: Cardinal): boolean;
var
  opt, val: string;
  n: Int64;
begin
  Result := False;
  AMode := smNew;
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

  val := LowerCase(ParamStr(2));
  if val = 'all' then
    Exit(True);

  if not TryStrToInt64(val, n) or (n < 1) or (n > High(Cardinal)) then
    Exit;
  AId := n;
  Result := True;
end;

procedure WriteUsage;
begin
  WriteLn('Usage: ', ExtractFileName(ParamStr(0)), ' [--new <id_world>|all | --resume <id_game>|all]');
  WriteLn('  --new <id_world>    new game from world identified by id_world');
  WriteLn('  --new all           new games for all enabled worlds');
  WriteLn('  --resume <id_game>  resume a game identified by id_game');
  WriteLn('  --resume all        resume all saved games');
  WriteLn('  [no parameter]      same as: --new all');
end;

var
  startMode: TStartMode;
  startId: Cardinal;
  {$IFNDEF NMZ_DBPG_FREEZED}
  db: TNmDatabase;
  {$ENDIF}
  wsServer: TWebSocketServer;
  worldMgr: TWorldManager;
  protocol: TWorldsWsProtocol;
  ticker: TTickThread;
begin
  // parse start parameters
  if not ParseStartArgs(startMode, startId) then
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
        worldMgr := TWorldManager.Create(wsServer);
        try
          wsServer.OnWebSocketConnect := @worldMgr.HandleClientConnect;
          wsServer.OnWebSocketDisconnect := @worldMgr.HandleClientDisconnect;

          protocol := TWorldsWsProtocol.Create('', worldMgr);
          wsServer.WebSocketProtocols.Add(protocol);

          // load games as specified in parameters
          case startMode of
            smNew:
              if startId = 0 then
                worldMgr.LoadActiveWorlds
              else
                worldMgr.CreateGame(startId);
            smResume:
              if startId = 0 then
                worldMgr.LoadActiveGames
              else
                worldMgr.LoadGame(startId);
          end;
          if worldMgr.WorldCount = 0 then
            TNmzLog.Add.Log(sllWarning, 'no game running');

          TNmzLog.Add.Log(sllInfo, 'WebSocket listening on port %', [NmzConfig.Port]);

          ticker := TTickThread.Create(worldMgr);
          try
            // run NoMoreWorlds command console (development/debug): "quit" to exit
            RunConsole(worldMgr);
          finally
            ticker.Terminate;
            ticker.WaitFor;
            ticker.Free;
          end;
        finally
          // free the server first: closing the open connections calls
          // HandleClientDisconnect, which uses worldMgr. The outer
          // wsServer.Free then finds nil and does nothing.
          FreeAndNil(wsServer);
          worldMgr.Free;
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
