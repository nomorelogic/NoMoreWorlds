{ This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

  Copyright (c) 2026 Basso Marcello (aka nomorelogic)
  https://github.com/nomorelogic/NoMoreWorlds }

unit NmWorlds.GameManager;

{$mode objfpc}{$H+}
{$I NmWorlds.inc}

interface

uses
  SysUtils,
  Contnrs,
  mormot.core.base,
  mormot.core.text,
  mormot.core.os,
  mormot.core.unicode,
  mormot.core.log,
  mormot.core.variants,
  mormot.net.http,
  mormot.net.ws.core,
  mormot.net.ws.server,
  NmWorlds.ServerUtils,
  NmWorlds.Log,
  NmWorlds.Game,
  NmWorlds.Persistence,
  NmWorlds.FrameHeader;

type

  { TGameManager
    manager of all the games hosted by this server (registry of TGame).
    Uses its own lock.
    Holds the WebSocket server reference.
  }
  TGameManager = class
  private
    fWsServer: TWebSocketServer;
    fGames: TObjectList;  // list of all TGame instances (OwnsObjects=True)
    fLock: TOSLock;
    fLastTickTicks: QWord;  // time of the last tick (GetTickCount64)
    fPersist: TWorldPersistence_Abstract;

    // builds a TGame instance from persistence data (Fs/Db): finds the
    // class of the world kind, creates it and loads its state.
    // nil if the kind is unknown or the state is invalid (with a message).
    // The game is NOT registered in RAM.
    function BuildGame(const AData: TWorldData; const AWhat: RawUtf8): TGame;

    // adds a game to the RAM registry, with a log line
    procedure AddGame(AGame: TGame);

    // resumes a game from its snapshot: builds it and registers it in RAM;
    // nil if failed or already running
    function RegisterWorld(const AData: TWorldData): TGame;

    // new game from initial world data:
    // -- builds the game (state validated before using up an id_game)
    // -- gets a new id_game
    // -- registers the game in RAM
    // -- nil if failed
    function StartGame(var AData: TWorldData): TGame;

    // returns the index of game AIdGame (-1 if not found).
    // To be called with fLock held
    function IndexOfGameLocked(AIdGame: Cardinal): integer;
    // the registered name of AKind (case-insensitive); logs and returns
    // False if the kind is not registered
    function ResolveKind(const AKind, AWhat: RawUtf8; out AName: RawUtf8): boolean;

    // notifies the game's clients: {"event":AEvent,"game":N}
    procedure NotifyGameClients(AGame: TGame; const AEvent: RawUtf8);
  public
    // constructor Create(aDb: TNmDatabase; aWsServer: TWebSocketServer);
    constructor Create(AWsServer: TWebSocketServer);
    destructor Destroy; override;

    // CreateWorld: creates a new initial world in data storage (not in RAM:
    //   in RAM there are only games). Returns the new id_world, 0 if not
    //   supported (file system: resources are read-only) or failed.
    function CreateWorld(const ADescription: RawUtf8): Cardinal;

    // CreateGame: new game from the initial world (AKind, AIdWorld)
    //   (--new <kind>/<id_world>): new id_game from data storage, then
    //   registered into RAM. AKind is matched case-insensitively.
    //   Returns the TGame instance, nil if the world is not found or failed.
    function CreateGame(const AKind: RawUtf8; AIdWorld: Cardinal): TGame;

    // DropWorld: not supported on file system (resources are read-only)
    function DropWorld(const AKind: RawUtf8; AIdWorld: Cardinal): boolean;

    // DropGame: removes the game from RAM (if there) and deletes its
    //   snapshot (if any); works on a paused game too. Clients are notified
    //   with {"event":"dropped","game":N}. Cannot be undone.
    //   True if the game existed, in RAM or on disk.
    function DropGame(AIdGame: Cardinal): boolean;

    // SaveSnapshot: saves the snapshot of game AIdGame, which keeps
    //   running. One snapshot per game, overwritten.
    //   False if the game is not in RAM or saving fails.
    function SaveSnapshot(AIdGame: Cardinal): boolean;

    // PauseGame: snapshot, then removal from RAM. Clients are notified
    //   with {"event":"paused","game":N}. If saving fails the game keeps
    //   running (no state lost). Resume it with LoadGame (--resume).
    function PauseGame(AIdGame: Cardinal): boolean;

    // the first game in RAM started from the initial world (AKind, AIdWorld)
    function FindWorld(const AKind: RawUtf8; AIdWorld: Cardinal): TGame;

    // the game AIdGame in RAM, nil if not found (used by the join)
    function FindGame(AIdGame: Cardinal): TGame;

    function GameCount: integer;

    // id_game of the games in RAM (a copy, thread-safe)
    function GameIds: TCardinalDynArray;

    // readable list of the games in RAM, one line per game
    // (for the debug console)
    function GamesReport: RawUtf8;

    // LoadWorld: RAM holds only games, so "loading a world" means
    //   starting a new game from it: same as CreateGame.
    //   (may be removed)
    // LoadGame: resumes game AValue (--resume <id_game>)
    procedure LoadWorld(const AKind: RawUtf8; const AValue: Cardinal);
    procedure LoadGame(const AValue: Cardinal);

    // to be called once at server startup:
    // LoadActiveWorlds: a new game for each enabled initial world
    //   (status = 1) of every registered kind - parameter --new all,
    //   or no parameter
    // LoadActiveGames: resumes all saved games - --resume all
    procedure LoadActiveWorlds;
    procedure LoadActiveGames;

    // removes a client from whatever world contains it (a client is in one
    // world at a time, but from outside - e.g. on disconnection - it is not
    // known which, so the registry is scanned until it is found).
    // True if it was in a world and has been removed.
    // The game is told through TGame.ClientLeft (e.g. NoMoreZombies releases
    // the creature controlled by the client: disconnection or new join, in
    // both cases control must not survive).
    function RemoveClientFromAllGames(aConnectionID: THttpServerConnectionID): boolean;

    // the world the connection is observing, nil if none
    function FindClientGame(aConnectionID: THttpServerConnectionID): TGame;

    // hooked to TWebSocketServer.OnWebSocketConnect/OnWebSocketDisconnect
    // in ServerMain (instead of AfterUpgrade/focConnectionClose)
    procedure HandleClientConnect(Sender: TWebSocketServerSocket);
    procedure HandleClientDisconnect(Sender: TWebSocketServerSocket);

    // sends a text frame (JSON) to a single client, by connection.
    // Same mechanism as TickAll/WebSocketBroadcast, just with a one-item
    // list instead of all the observers of a world.
    procedure SendToClient(aConnectionID: THttpServerConnectionID; const aJson: RawUtf8);

    // advances ALL the games hosted by this process by one tick, and for
    // each one broadcasts the snapshot to its own observers only.
    // Holds the registry lock for the whole sweep: a concurrent
    // CreateWorld/DropWorld simply waits for the current tick to finish,
    // instead of risking working on a TGame freed in mid-iteration.
    procedure TickAll;
  end;


// parses an initial world reference "<kind>/<id_world>" (command line,
// console); the kind is not checked here (see TGameManager.CreateGame)
function ParseWorldRef(const AText: string; out AKind: RawUtf8;
  out AIdWorld: Cardinal): boolean;

implementation

function ParseWorldRef(const AText: string; out AKind: RawUtf8;
  out AIdWorld: Cardinal): boolean;
var
  p: integer;
  n: Int64;
begin
  Result := False;
  AKind := '';
  AIdWorld := 0;
  p := Pos('/', AText);
  if p <= 1 then
    Exit;
  if not TryStrToInt64(Copy(AText, p + 1, MaxInt), n) or
     (n < 1) or (n > High(Cardinal)) then
    Exit;
  AKind := StringToUtf8(Copy(AText, 1, p - 1));
  AIdWorld := n;
  Result := True;
end;

{ TGameManager }

constructor TGameManager.Create(AWsServer: TWebSocketServer);
begin
  inherited Create;

  // persistence chosen by Server.Data in the cfg (Fs or Db)
  case LowerCase(NmzConfig.DataStoreType) of
    NMZ_DATASTORETYPE_FS: fPersist := TWorldPersistenceOnFs.Create;
    NMZ_DATASTORETYPE_PG: fPersist := TWorldPersistenceOnPg.Create;
  else
    raise exception.CreateFmt('Value "%s" not valid for NmzConfig.DataStoreType. Valid values are: Fs, Db.', [NmzConfig.DataStoreType]);
  end;

  fWsServer := aWsServer;
  fGames := TObjectList.Create(True);
  fLock.Init;
end;

destructor TGameManager.Destroy;
begin
  fLock.Done;
  fGames.Free;
  fPersist.Free;
  inherited Destroy;
end;

function TGameManager.BuildGame(const AData: TWorldData; const AWhat: RawUtf8): TGame;
var
  data: TWorldData;
  kind, registered: RawUtf8;
  gameClass: TGameClass;
begin
  Result := nil;
  data := AData;
  kind := data.WorldKind;   // template: from its folder; snapshot: "world"."kind"
  gameClass := FindWorldKind(kind, registered);
  if gameClass = nil then
  begin
    TNmzLog.Add.Log(sllWarning, 'World: % discarded - unknown world kind "%"', [AWhat, kind]);
    Exit;
  end;
  data.WorldKind := registered;
  // has_tick missing in the template: the kind's default
  if not data.HasTickGiven then
    data.HasTick := gameClass.DefaultHasTick;

  Result := gameClass.Create(data, @SendToClient);
  try
    Result.LoadState(data.State);
  except
    on E: Exception do
    begin
      FreeAndNil(Result);
      TNmzLog.Add.Log(sllWarning, 'World: % discarded - %', [AWhat, E.Message]);
    end;
  end;
end;

procedure TGameManager.AddGame(AGame: TGame);
begin
  fLock.Lock;
  try
    fGames.Add(AGame);
  finally
    fLock.UnLock;
  end;
  TNmzLog.Add.Log(sllInfo, 'World: game id_game=% (world % "%", %) in RAM: %',
    [AGame.IdGame, AGame.IdWorld, AGame.Description, AGame.WorldKind, AGame.ReportInfo]);
end;

function TGameManager.RegisterWorld(const AData: TWorldData): TGame;
var
  i: integer;
begin
  Result := nil;
  fLock.Lock;
  try
    i := IndexOfGameLocked(AData.IdGame);
  finally
    fLock.UnLock;
  end;
  if i >= 0 then
  begin
    TNmzLog.Add.Log(sllWarning, 'World: game id_game=% already running', [AData.IdGame]);
    Exit;
  end;

  Result := BuildGame(AData, FormatUtf8('game %', [AData.IdGame]));
  if Result <> nil then
    AddGame(Result);
end;

function TGameManager.StartGame(var AData: TWorldData): TGame;
var
  newIdGame: Cardinal;
begin
  AData.IdGame := 0;
  AData.ElapsedTime := 0;   // a new game starts from time zero
  // the game's own description: games from the same template must be
  // distinguishable (id_game is the unique key, this is for people)
  AData.CreatedAt := NowUtc;
  if AData.Description <> '' then
    AData.Description := AData.Description + ', ';
  AData.Description := AData.Description + 'created at ' +
    FormatDateTime('yyyy"/"mm"/"dd", "hh":"nn":"ss', AData.CreatedAt) + ' (UTC)';
  // state validated before using up an id_game
  Result := BuildGame(AData, FormatUtf8('initial world %/%', [AData.WorldKind, AData.IdWorld]));
  if Result = nil then
    Exit;
  newIdGame := fPersist.DoCreateWorld(wtGame, AData.Description);
  if newIdGame = 0 then
  begin
    TNmzLog.Add.Log(sllError, 'World: cannot get a new id_game for world %', [AData.IdWorld]);
    FreeAndNil(Result);
    Exit;
  end;
  AData.IdGame := newIdGame;
  Result.IdGame := newIdGame;
  AddGame(Result);
end;

function TGameManager.CreateWorld(const ADescription: RawUtf8): Cardinal;
begin
  Result := fPersist.DoCreateWorld(wtWorld, ADescription);
end;

function TGameManager.ResolveKind(const AKind, AWhat: RawUtf8;
  out AName: RawUtf8): boolean;
begin
  Result := FindWorldKind(AKind, AName) <> nil;
  if not Result then
    TNmzLog.Add.Log(sllWarning, 'World: % - unknown world kind "%"', [AWhat, AKind]);
end;

function TGameManager.CreateGame(const AKind: RawUtf8; AIdWorld: Cardinal): TGame;
var
  data: TWorldData;
  kind: RawUtf8;
begin
  Result := nil;
  if not ResolveKind(AKind, FormatUtf8('initial world %/%', [AKind, AIdWorld]), kind) then
    Exit;
  if not fPersist.DoLoadWorldById(wtWorld, kind, AIdWorld, data) then
  begin
    TNmzLog.Add.Log(sllWarning, 'World: initial world %/% not found', [kind, AIdWorld]);
    Exit;
  end;
  Result := StartGame(data);
end;

procedure TGameManager.LoadActiveWorlds;
var
  datas: TWorldDataDynArray;
  k, i, started, enabled: integer;
begin
  started := 0;
  enabled := 0;
  for k := 0 to WorldKindCount - 1 do
  begin
    // [] = all enabled worlds of this kind
    datas := fPersist.DoLoadWorlds(wtWorld, WorldKindName(k), []);
    Inc(enabled, Length(datas));
    for i := 0 to High(datas) do
      if StartGame(datas[i]) <> nil then
        Inc(started);
  end;
  TNmzLog.Add.Log(sllInfo, 'World: new games started: % of % enabled worlds', [started, enabled]);
end;

procedure TGameManager.LoadActiveGames;
var
  datas: TWorldDataDynArray;
  i, resumed: integer;
begin
  datas := fPersist.DoLoadWorlds(wtGame, '', []);    // [] = all game snapshots
  resumed := 0;
  for i := 0 to High(datas) do
    if RegisterWorld(datas[i]) <> nil then
      Inc(resumed);
  TNmzLog.Add.Log(sllInfo, 'World: games resumed: % of % snapshots', [resumed, Length(datas)]);
end;

function TGameManager.DropWorld(const AKind: RawUtf8; AIdWorld: Cardinal): boolean;
var
  kind: RawUtf8;
begin
  Result := ResolveKind(AKind, FormatUtf8('drop of initial world %/%', [AKind, AIdWorld]), kind) and
    fPersist.DoDropWorldById(wtWorld, kind, AIdWorld);
end;

function TGameManager.IndexOfGameLocked(AIdGame: Cardinal): integer;
begin
  for Result := 0 to fGames.Count - 1 do
    if TGame(fGames[Result]).IdGame = AIdGame then
      Exit;
  Result := -1;
end;

procedure TGameManager.NotifyGameClients(AGame: TGame; const AEvent: RawUtf8);
var
  clientIDs: THttpServerConnectionIDDynArray;
  i: integer;
  json: RawUtf8;
begin
  clientIDs := AGame.ClientsSnapshot;
  if Length(clientIDs) = 0 then
    Exit;
  json := FormatUtf8('{"event":"%","game":%}', [AEvent, AGame.IdGame]);
  for i := 0 to High(clientIDs) do
    SendToClient(clientIDs[i], json);
end;

function TGameManager.SaveSnapshot(AIdGame: Cardinal): boolean;
var
  i: integer;
begin
  Result := False;
  // registry lock for the whole operation (disk write included): the game
  // cannot disappear halfway. The tick waits for one write - to be measured
  // if it ever becomes a problem.
  fLock.Lock;
  try
    i := IndexOfGameLocked(AIdGame);
    if i < 0 then
    begin
      TNmzLog.Add.Log(sllWarning, 'World: snapshot: game % is not running', [AIdGame]);
      Exit;
    end;
    Result := fPersist.DoSaveWorld(wtGame, TGame(fGames[i]).SaveData);
  finally
    fLock.UnLock;
  end;
  if Result then
    TNmzLog.Add.Log(sllInfo, 'World: snapshot saved: game %', [AIdGame]);
end;

function TGameManager.PauseGame(AIdGame: Cardinal): boolean;
var
  i: integer;
begin
  Result := False;
  fLock.Lock;
  try
    i := IndexOfGameLocked(AIdGame);
    if i < 0 then
    begin
      TNmzLog.Add.Log(sllWarning, 'World: pause: game % is not running', [AIdGame]);
      Exit;
    end;
    if not fPersist.DoSaveWorld(wtGame, TGame(fGames[i]).SaveData) then
    begin
      TNmzLog.Add.Log(sllError, 'World: pause cancelled: snapshot of game % not saved, it keeps running', [AIdGame]);
      Exit;
    end;
    NotifyGameClients(TGame(fGames[i]), 'paused');
    fGames.Delete(i);   // OwnsObjects: frees the TGame
    Result := True;
  finally
    fLock.UnLock;
  end;
  TNmzLog.Add.Log(sllInfo, 'World: game % paused (snapshot saved, removed from RAM)', [AIdGame]);
end;

function TGameManager.DropGame(AIdGame: Cardinal): boolean;
var
  i: integer;
begin
  Result := False;
  fLock.Lock;
  try
    i := IndexOfGameLocked(AIdGame);
    if i >= 0 then
    begin
      NotifyGameClients(TGame(fGames[i]), 'dropped');
      fGames.Delete(i);
      Result := True;
      TNmzLog.Add.Log(sllInfo, 'World: game % removed from RAM', [AIdGame]);
    end;
  finally
    fLock.UnLock;
  end;
  if fPersist.DoDropWorldById(wtGame, '', AIdGame) then
    Result := True;
  if not Result then
    TNmzLog.Add.Log(sllWarning, 'World: game % found neither in RAM nor on disk', [AIdGame]);
end;

function TGameManager.FindWorld(const AKind: RawUtf8; AIdWorld: Cardinal): TGame;
var
  i: integer;
begin
  fLock.Lock;
  try
    Result := nil;
    for i := 0 to fGames.Count - 1 do
      if (TGame(fGames[i]).IdWorld = aIdWorld) and
         IdemPropNameU(TGame(fGames[i]).WorldKind, AKind) then
      begin
        Result := TGame(fGames[i]);
        Break;
      end;
  finally
    fLock.UnLock;
  end;
end;

function TGameManager.FindGame(AIdGame: Cardinal): TGame;
var
  i: integer;
begin
  fLock.Lock;
  try
    i := IndexOfGameLocked(AIdGame);
    if i >= 0 then
      Result := TGame(fGames[i])
    else
      Result := nil;
  finally
    fLock.UnLock;
  end;
end;

function TGameManager.GameIds: TCardinalDynArray;
var
  i: integer;
begin
  Result := nil;
  fLock.Lock;
  try
    SetLength(Result, fGames.Count);
    for i := 0 to fGames.Count - 1 do
      Result[i] := TGame(fGames[i]).IdGame;
  finally
    fLock.UnLock;
  end;
end;

function TGameManager.GamesReport: RawUtf8;
var
  i: integer;
  w: TGame;
begin
  Result := '';
  fLock.Lock;
  try
    for i := 0 to fGames.Count - 1 do
    begin
      w := TGame(fGames[i]);
      Result := Result + FormatUtf8('  id_game=% world=% "%" % clients=% time=%s'#10,
        [w.IdGame, w.IdWorld, w.Description, w.ReportInfo,
         Length(w.ClientsSnapshot), Round(w.ElapsedTime)]);
    end;
  finally
    fLock.UnLock;
  end;
end;

function TGameManager.GameCount: integer;
begin
  fLock.Lock;
  try
    Result := fGames.Count;
  finally
    fLock.UnLock;
  end;
end;

procedure TGameManager.LoadWorld(const AKind: RawUtf8; const AValue: Cardinal);
begin
  CreateGame(AKind, AValue);
end;

procedure TGameManager.LoadGame(const AValue: Cardinal);
var
  data: TWorldData;
begin
  if fPersist.DoLoadWorldById(wtGame, '', AValue, data) then
    RegisterWorld(data)
  else
    TNmzLog.Add.Log(sllWarning, 'World: game % not found', [AValue]);
end;

function TGameManager.RemoveClientFromAllGames(aConnectionID: THttpServerConnectionID): boolean;
var
  i: integer;
begin
  fLock.Lock;
  try
    Result := False;
    for i := 0 to fGames.Count - 1 do
      if TGame(fGames[i]).ClientLeft(aConnectionID) then
      begin
        Result := True;
        Break;  // a client is in one world at a time
      end;
  finally
    fLock.UnLock;
  end;
end;

function TGameManager.FindClientGame(
  aConnectionID: THttpServerConnectionID): TGame;
var
  i: integer;
begin
  fLock.Lock;
  try
    Result := nil;
    for i := 0 to fGames.Count - 1 do
      if TGame(fGames[i]).HasClient(aConnectionID) then
      begin
        Result := TGame(fGames[i]);
        Break;
      end;
  finally
    fLock.UnLock;
  end;
end;

procedure TGameManager.HandleClientConnect(Sender: TWebSocketServerSocket);
begin
  if (Sender = nil) or (Sender.WebSocketProcess = nil) then
    Exit;
  TNmzLog.Add.Log(sllInfo, 'WS: new connection: id=%', [Sender.WebSocketProcess.Protocol.ConnectionID]);
end;

procedure TGameManager.HandleClientDisconnect(Sender: TWebSocketServerSocket);
var
  connID: THttpServerConnectionID;
begin
  if (Sender = nil) or (Sender.WebSocketProcess = nil) then
    Exit;
  connID := Sender.WebSocketProcess.Protocol.ConnectionID;
  if RemoveClientFromAllGames(connID) then
    TNmzLog.Add.Log(sllInfo, 'WS: disconnected, removed from its world: id=%', [connID])
  else
    TNmzLog.Add.Log(sllInfo, 'WS: disconnected (had not joined any game yet): id=%', [connID]);
end;

procedure TGameManager.SendToClient(aConnectionID: THttpServerConnectionID;
  const aJson: RawUtf8);
var
  frame: TWebSocketFrame;
begin
  {$IFDEF NMZ_LOG_WS_CONTENT}
  if NmzLogWsText then
    TNmzLog.Add.Log(sllDebug, 'WS out: conn % %', [aConnectionID, aJson]);
  {$ENDIF}
  frame.opcode := focText;
  frame.content := [];
  frame.payload := aJson;
  fWsServer.WebSocketBroadcast(frame, [aConnectionID]);
end;

procedure TGameManager.TickAll;
var
  i: integer;
  w: TGame;
  clientIDs: THttpServerConnectionIDDynArray;
  payload: RawByteString;
  frame: TWebSocketFrame;
  nowTicks: QWord;
  deltaSeconds: Single;
begin
  nowTicks := GetTickCount64();
  if fLastTickTicks = 0 then
    deltaSeconds := 0  // first round: no movement, avoids a jump due to
                        // the server startup time before the first tick
  else
    deltaSeconds := (nowTicks - fLastTickTicks) / 1000.0;
  fLastTickTicks := nowTicks;

  fLock.Lock;
  try
    for i := 0 to fGames.Count - 1 do
    begin
      w := TGame(fGames[i]);
      w.Tick(deltaSeconds);

      clientIDs := w.ClientsSnapshot;
      if Length(clientIDs) = 0 then
        Continue;  // no observers: nothing to send for this world

      payload := w.BuildTickPayload;
      if payload = '' then
        Continue;  // the game has nothing to send
      // engine header (16 bytes, see NmWorlds.FrameHeader) + game payload
      payload := BuildFrameHeader(FRAME_TYPE_TICK, w.IdGame, w.GameTime) + payload;
      FrameInit(focBinary, payload, '', frame);
      frame.payload := payload;  // FrameInit does NOT do it (checked in
                                  // the source: it sets only the opcode and
                                  // the compression flags, not the payload)
      fWsServer.WebSocketBroadcast(frame, clientIDs);
    end;
  finally
    fLock.UnLock;
  end;
end;

end.
