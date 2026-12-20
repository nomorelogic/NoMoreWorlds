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
  NmWorlds.GameManager,
  NmWorlds.Game,
  NmWorlds.Log;

type
  { TWorldsWsProtocol
    The same WebSocket connection carries both text frames (JSON commands
    and events) and binary frames (high frequency entity stream, sent by
    TGameManager.TickAll, not from here). Frame.opcode tells how to
    interpret each frame.
    The HTTP API (planned, same port) does not go through this class.

    Connection and disconnection are NOT handled in this unit: they are
    server-level events (TWebSocketServer.OnWebSocketConnect/
    OnWebSocketDisconnect), not per-frame ones - see TGameManager. }
  TWorldsWsProtocol = class(TWebSocketProtocolChat)
  private
    fGameMgr: TGameManager;
  protected
    procedure OnFrame(Sender: TWebSocketProcess; const Frame: TWebSocketFrame);
    procedure HandleJoinCommand(Sender: TWebSocketProcess; const aJson: RawUtf8);
    // dispatches the JSON commands by "cmd": the engine handles join
    // (and reserves leave), every other command goes to the client's game
    procedure HandleCommand(Sender: TWebSocketProcess; const aJson: RawUtf8);
  public
    constructor Create(const aUri: RawUtf8; aGameMgr: TGameManager);

    // override required: the Clone inherited from TWebSocketProtocolChat
    // would build a plain TWebSocketProtocolChat for each new connection,
    // losing fGameMgr - checked in the mORMot2 source.
    function Clone(const aClientUri: RawUtf8): TWebSocketProtocol; override;
  end;

implementation

constructor TWorldsWsProtocol.Create(const aUri: RawUtf8; aGameMgr: TGameManager);
begin
  // 'nomoreworlds' = value of the Sec-WebSocket-Protocol header
  inherited Create('nomoreworlds', aUri);
  fGameMgr := aGameMgr;
  OnIncomingFrame := @OnFrame;
end;

function TWorldsWsProtocol.Clone(const aClientUri: RawUtf8): TWebSocketProtocol;
begin
  Result := TWorldsWsProtocol.Create(aClientUri, fGameMgr);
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
  fGameMgr.RemoveClientFromAllGames(connID);

  // id_game 0 = initial world, never a game
  if idGame > 0 then
    game := fGameMgr.FindGame(idGame)
  else
    game := nil;
  if game = nil then
  begin
    // a successful join replies with the snapshot, a failed one with an
    // event, so the client is not left waiting without knowing
    fGameMgr.SendToClient(connID, JsonEncode(['event', 'join', 'ok', false,
      'game', idGame, 'reason', 'game ' + IntToStr(idGame) + ' not found']));
    TNmzLog.Add.Log(sllWarning, 'WS: join failed: game % not found (connID=%)', [idGame, connID]);
    Exit;
  end;

  game.ClientJoined(connID);
  fGameMgr.SendToClient(connID, game.BuildJoinJson);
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

  // engine refusal: {"event":"error","cmd":..,"reason":..}; the content
  // is not logged, it may contain private data (see Log.WsText)
  procedure _ReplyError(const aReason: RawUtf8);
  begin
    fGameMgr.SendToClient(connID,
      JsonEncode(['event', 'error', 'cmd', cmd, 'reason', aReason]));
    TNmzLog.Add.Log(sllWarning, 'WS: % (cmd "%", % bytes) from connection %',
      [aReason, cmd, Length(aJson), connID]);
  end;

begin
  {$IFDEF NMZ_LOG_WS_CONTENT}
  if NmzLogWsText then
    TNmzLog.Add.Log(sllDebug, 'WS in: conn % %', [Sender.Protocol.ConnectionID, aJson]);
  {$ENDIF}
  connID := Sender.Protocol.ConnectionID;
  cmd := '';
  doc := _JsonFast(aJson);
  if DocVariantData(doc)^.IsObject then
    cmd := DocVariantData(doc)^.GetValueOrDefault('cmd', '');
  if cmd = '' then
    _ReplyError('invalid message')   // not a JSON object, or no "cmd"
  else if cmd = 'join' then
    HandleJoinCommand(Sender, aJson)
  else if cmd = 'leave' then
    _ReplyError('not implemented')   // reserved by the engine
  else
  begin
    game := fGameMgr.FindClientGame(connID);
    if game = nil then
      _ReplyError('join a game first')
    else if not game.HandleCommand(connID, cmd, DocVariantData(doc)^) then
      _ReplyError('unknown command');
  end;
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
