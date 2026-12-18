{ This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

  Copyright (c) 2026 Basso Marcello (aka nomorelogic)
  https://github.com/nomorelogic/NoMoreWorlds }

unit NmWorlds.WsProtocol;

{$mode objfpc}{$H+}
{$I NmWorlds.inc}

interface

uses
  SysUtils,
  mormot.core.base,
  mormot.core.log,
  mormot.core.variants,
  mormot.core.json,
  mormot.net.http,
  mormot.net.ws.core,
  mormot.net.ws.server,
  NmWorlds.World,
  NmWorlds.Game,
  NmWorlds.Log,
  // TRANSITIONAL: control/release/input still handled here, they move
  // into the game with TGame.HandleCommand
  NoMoreZombies.Game;

type
  { TWorldsWsProtocol
    The same WebSocket connection carries both text frames (JSON commands
    and events) and binary frames (high frequency entity stream, sent by
    TWorldManager.TickAll, not from here). Frame.opcode tells how to
    interpret each frame.
    The HTTP API (planned, same port) does not go through this class.

    Connection and disconnection are NOT handled in this unit: they are
    server-level events (TWebSocketServer.OnWebSocketConnect/
    OnWebSocketDisconnect), not per-frame ones - see TWorldManager. }
  TWorldsWsProtocol = class(TWebSocketProtocolChat)
  private
    fWorldMgr: TWorldManager;
  protected
    procedure OnFrame(Sender: TWebSocketProcess; const Frame: TWebSocketFrame);
    procedure HandleJoinCommand(Sender: TWebSocketProcess; const aJson: RawUtf8);
    // dispatches the JSON commands by "cmd": join, control, release, input
    procedure HandleCommand(Sender: TWebSocketProcess; const aJson: RawUtf8);
    procedure HandleControlCommand(Sender: TWebSocketProcess; aIdCreature: integer);
    procedure HandleReleaseCommand(Sender: TWebSocketProcess);
    procedure HandleInputCommand(Sender: TWebSocketProcess; const aDoc: variant);
  public
    constructor Create(const aUri: RawUtf8; aWorldMgr: TWorldManager);

    // override required: the Clone inherited from TWebSocketProtocolChat
    // would build a plain TWebSocketProtocolChat for each new connection,
    // losing fWorldMgr - checked in the mORMot2 source.
    function Clone(const aClientUri: RawUtf8): TWebSocketProtocol; override;
  end;

implementation

// TRANSITIONAL: the client's game as a NoMoreZombies game, nil if the
// client has not joined a game or the game is of another kind
function ZombiesGameOf(aGame: TGame): TGameOf_NoMoreZombies;
begin
  if aGame is TGameOf_NoMoreZombies then
    Result := TGameOf_NoMoreZombies(aGame)
  else
    Result := nil;
end;

constructor TWorldsWsProtocol.Create(const aUri: RawUtf8; aWorldMgr: TWorldManager);
begin
  // 'nomoreworlds' = value of the Sec-WebSocket-Protocol header
  inherited Create('nomoreworlds', aUri);
  fWorldMgr := aWorldMgr;
  OnIncomingFrame := @OnFrame;
end;

function TWorldsWsProtocol.Clone(const aClientUri: RawUtf8): TWebSocketProtocol;
begin
  Result := TWorldsWsProtocol.Create(aClientUri, fWorldMgr);
end;

procedure TWorldsWsProtocol.HandleJoinCommand(Sender: TWebSocketProcess;
  const aJson: RawUtf8);
var
  doc: variant;
  idGame: integer;
  game: TGame;
  connID: THttpServerConnectionID;
begin
  doc := _JsonFast(aJson);
  if DocVariantData(doc)^.GetValueOrDefault('cmd', '') <> 'join' then
  begin
    // content is not logged: it may contain private data (see Log.WsText)
    TNmzLog.Add.Log(sllWarning, 'WS: unrecognized JSON command (% bytes) from connection %',
      [Length(aJson), Sender.Protocol.ConnectionID]);
    Exit;  // defensive: HandleCommand calls this only for "join"
  end;

  // client data: if "game" is missing or not an integer it becomes 0
  // (not found) instead of raising a conversion error
  if not VariantToInteger(DocVariantData(doc)^.GetValueOrDefault('game', 0), idGame) then
    idGame := 0;
  connID := Sender.Protocol.ConnectionID;

  // a client is in one game at a time: first remove it from wherever it
  // was (if it was already watching another game or joins again), then
  // add it to the new one
  fWorldMgr.RemoveClientFromAllWorlds(connID);

  // id_game 0 = initial world, never a game
  if idGame > 0 then
    game := fWorldMgr.FindGame(idGame)
  else
    game := nil;
  if game = nil then
  begin
    // a successful join replies with the snapshot, a failed one with an
    // event, so the client is not left waiting without knowing
    fWorldMgr.SendToClient(connID, JsonEncode(['event', 'join', 'ok', false,
      'game', idGame, 'reason', 'game ' + IntToStr(idGame) + ' not found']));
    TNmzLog.Add.Log(sllWarning, 'WS: join failed: game % not found (connID=%)', [idGame, connID]);
    Exit;
  end;

  game.ClientJoined(connID);
  fWorldMgr.SendToClient(connID, game.BuildJoinJson);
  TNmzLog.Add.Log(sllInfo, 'WS: connection % joined game % (world %)',
    [connID, idGame, game.IdWorld]);
end;

procedure TWorldsWsProtocol.HandleCommand(Sender: TWebSocketProcess;
  const aJson: RawUtf8);
var
  doc: variant;
  cmd: RawUtf8;
  id: integer;
begin
  {$IFDEF NMZ_LOG_WS_CONTENT}
  if NmzLogWsText then
    TNmzLog.Add.Log(sllDebug, 'WS in: conn % %', [Sender.Protocol.ConnectionID, aJson]);
  {$ENDIF}
  doc := _JsonFast(aJson);
  cmd := DocVariantData(doc)^.GetValueOrDefault('cmd', '');
  if cmd = 'join' then
    HandleJoinCommand(Sender, aJson)
  else if cmd = 'control' then
  begin
    // client data: if "id" is missing or not an integer it becomes 0
    // (refused by HandleControlCommand) instead of raising a conversion error
    if not VariantToInteger(DocVariantData(doc)^.GetValueOrDefault('id', 0), id) then
      id := 0;
    HandleControlCommand(Sender, id);
  end
  else if cmd = 'release' then
    HandleReleaseCommand(Sender)
  else if cmd = 'input' then
    HandleInputCommand(Sender, doc)
  else
    TNmzLog.Add.Log(sllWarning, 'WS: unrecognized JSON command (% bytes) from connection %',
      [Length(aJson), Sender.Protocol.ConnectionID]);
end;

procedure TWorldsWsProtocol.HandleControlCommand(Sender: TWebSocketProcess;
  aIdCreature: integer);
var
  connID: THttpServerConnectionID;
  world: TGameOf_NoMoreZombies;
  reason: RawUtf8;
begin
  connID := Sender.Protocol.ConnectionID;
  world := ZombiesGameOf(fWorldMgr.FindClientWorld(connID));
  if world = nil then
    reason := 'join a game first'
  else if (aIdCreature <= 0) or (aIdCreature > High(Word)) then
    reason := 'invalid creature id'
  else if world.TakeControl(aIdCreature, connID, reason) then
  begin
    fWorldMgr.SendToClient(connID,
      JsonEncode(['event', 'control', 'ok', true, 'id', aIdCreature]));
    TNmzLog.Add.Log(sllInfo, 'WS: connection % controls creature % in game %',
      [connID, aIdCreature, world.IdGame]);
    Exit;
  end;

  fWorldMgr.SendToClient(connID,
    JsonEncode(['event', 'control', 'ok', false, 'id', aIdCreature, 'reason', reason]));
  TNmzLog.Add.Log(sllInfo, 'WS: control refused (connID=%, creature %): %',
    [connID, aIdCreature, reason]);
end;

procedure TWorldsWsProtocol.HandleReleaseCommand(Sender: TWebSocketProcess);
var
  connID: THttpServerConnectionID;
  world: TGameOf_NoMoreZombies;
  released: Word;
begin
  connID := Sender.Protocol.ConnectionID;
  world := ZombiesGameOf(fWorldMgr.FindClientWorld(connID));
  released := 0;
  if world <> nil then
    released := world.ReleaseControl(connID);
  // reply even if nothing was controlled: the client goes back to "free" anyway
  fWorldMgr.SendToClient(connID, JsonEncode(['event', 'release', 'id', released]));
  if released <> 0 then
    TNmzLog.Add.Log(sllInfo, 'WS: connection % released creature %', [connID, released]);
end;

// {"cmd":"input","turn":-1|0|1,"gait":0|1|2} - held state of the controls,
// sent by the client only when it changes. No reply if accepted (the effect
// shows in the binary frames); a reply only when refused.
procedure TWorldsWsProtocol.HandleInputCommand(Sender: TWebSocketProcess;
  const aDoc: variant);
var
  connID: THttpServerConnectionID;
  world: TGameOf_NoMoreZombies;
  turn, gait: integer;
  reason: RawUtf8;
begin
  connID := Sender.Protocol.ConnectionID;
  reason := '';
  // client data: integers within the allowed ranges, otherwise refused
  if not VariantToInteger(DocVariantData(aDoc)^.GetValueOrDefault('turn', 0), turn) or
     (turn < -1) or (turn > 1) then
    reason := 'turn must be -1, 0 or 1'
  else if not VariantToInteger(DocVariantData(aDoc)^.GetValueOrDefault('gait', 0), gait) or
     (gait < 0) or (gait > 2) then
    reason := 'gait must be 0, 1 or 2'
  else
  begin
    world := ZombiesGameOf(fWorldMgr.FindClientWorld(connID));
    if (world = nil) or (world.SetInput(connID, turn, gait) = 0) then
      reason := 'no creature under your control';
  end;

  if reason <> '' then
    fWorldMgr.SendToClient(connID,
      JsonEncode(['event', 'input', 'ok', false, 'reason', reason]));
end;

procedure TWorldsWsProtocol.OnFrame(Sender: TWebSocketProcess;
  const Frame: TWebSocketFrame);
begin
  case Frame.opcode of
    focText:
      HandleCommand(Sender, Frame.payload);
    focBinary:
      // clients send no binary for now; reserved for future use
      TNmzLog.Add.Log(sllWarning, 'WS: binary frame received, % bytes (not handled)',
        [Length(Frame.payload)]);
  end;
end;

end.
