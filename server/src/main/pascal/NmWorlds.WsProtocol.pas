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
  NmWorlds.Log;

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
    // dispatches the JSON commands by "cmd": the engine handles join
    // (and reserves leave), every other command goes to the client's game
    procedure HandleCommand(Sender: TWebSocketProcess; const aJson: RawUtf8);
  public
    constructor Create(const aUri: RawUtf8; aWorldMgr: TWorldManager);

    // override required: the Clone inherited from TWebSocketProtocolChat
    // would build a plain TWebSocketProtocolChat for each new connection,
    // losing fWorldMgr - checked in the mORMot2 source.
    function Clone(const aClientUri: RawUtf8): TWebSocketProtocol; override;
  end;

implementation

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
  connID: THttpServerConnectionID;
  game: TGame;
  handled: boolean;
begin
  {$IFDEF NMZ_LOG_WS_CONTENT}
  if NmzLogWsText then
    TNmzLog.Add.Log(sllDebug, 'WS in: conn % %', [Sender.Protocol.ConnectionID, aJson]);
  {$ENDIF}
  connID := Sender.Protocol.ConnectionID;
  doc := _JsonFast(aJson);
  cmd := DocVariantData(doc)^.GetValueOrDefault('cmd', '');
  if cmd = 'join' then
  begin
    HandleJoinCommand(Sender, aJson);
    Exit;
  end;

  // engine commands: 'leave' is reserved (not implemented yet), a game
  // never receives it; '' = no "cmd" at all
  handled := False;
  if (cmd <> '') and (cmd <> 'leave') then
  begin
    game := fWorldMgr.FindClientWorld(connID);
    if game = nil then
    begin
      fWorldMgr.SendToClient(connID,
        JsonEncode(['event', cmd, 'ok', false, 'reason', 'join a game first']));
      Exit;
    end;
    handled := game.HandleCommand(connID, cmd, DocVariantData(doc)^);
  end;
  if not handled then
    // content is not logged: it may contain private data (see Log.WsText)
    TNmzLog.Add.Log(sllWarning, 'WS: unrecognized JSON command (% bytes) from connection %',
      [Length(aJson), connID]);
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
