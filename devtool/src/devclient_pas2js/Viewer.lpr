{ This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

  Copyright (c) 2026 Basso Marcello (aka nomorelogic)
  https://github.com/nomorelogic/NoMoreWorlds }

program Viewer;

{$mode objfpc}

uses
  JS, Web, WebOrWorker, SysUtils,
  NmWorlds.FrameHeader,
  NoMoreZombies.Protocol;

const
  // default server port (Server.Port in the .cfg); another port can be chosen
  // in the page's "server" field or with ?port=N in the URL
  DEFAULT_PORT = '9001';
  WS_SUBPROTOCOL = 'nomoreworlds';
  // high frequency frame data
  // 14 bytes: EntityId(2)+X(4)+Y(4)+Z(2)+Health(1)+Heading(1).
  // Not derived from SizeOf(TEntityUpdate): pas2js does not guarantee the
  // same "physical bytes" meaning of SizeOf on a packed record as native
  // FPC does, so it is kept explicit here.
  RECORD_SIZE = 14;
  // the only NoMoreZombies payload_version this viewer understands
  PAYLOAD_VERSION = 1;
  PIXELS_PER_UNIT = 15;  // default scale until join to server
  VIEW_MARGIN = 0.95;    // the world fills 95% of the canvas, leaving a free border
  // id_infectstatus (resources/infection_status.json): 0 healthy,
  // 1 incubation, 2 transition, 3 infected
  INFECT_STATUS_INCUBATION = 1;
  INFECT_STATUS_TRANSITION = 2;
  INFECT_STATUS_INFECTED = 3;

var
  WS: TJSWebSocket;
  ServerUrlInput: TJSHTMLInputElement;
  Canvas: TJSHTMLCanvasElement;
  Ctx: TJSCanvasRenderingContext2D;
  StatusEl: TJSHTMLElement;
  GameIdInput: TJSHTMLInputElement;
  JoinBtn: TJSHTMLElement;
  DisconnectBtn: TJSHTMLElement;
  ManualDisconnect: Boolean;         // True = closed by the user, no reconnect
  RetryTimer: NativeInt;             // setTimeout id for reconnect, 0 = none
  CreatureIdInput: TJSHTMLInputElement;
  ControlBtn: TJSHTMLElement;
  ControlledId: NativeInt;           // creature driven by this client, 0 = none
  // drive commands: turning lasts while the key/button is held, the gait
  // stays until the next command; only changes are sent to the server
  TurnLeft, TurnRight: Boolean;
  Gait: NativeInt;                   // 0 stop, 1 walk, 2 run
  SentTurn, SentGait: NativeInt;     // last input sent to the server
  DriveBtns: array of TJSHTMLButtonElement;
  EventMsg: string;                  // result of the last command; stays visible
                                     // at the end of the status line, which is
                                     // refreshed every frame
  HotData: array of TEntityUpdate;   // last hot snapshot (binary)
  JoinedGame: NativeInt;             // id_game of the last successful join, 0 = none
  ColdData: TJSObject;               // id (as string) -> {name,species,...}
  FrameCount: NativeInt;
  PixelsPerUnit: Double;             // set at join from the world bounds

// --- parsing binary frame ("hot" data) ---
// engine header (NmWorlds.FrameHeader), then the NoMoreZombies payload:
// TEntityUpdate records (NoMoreZombies.Protocol), no record count:
// records = (frame size - header_size) / record size.
// False if the frame is dropped: unknown header, not a tick, or a frame
// of another game (still in flight after a new join).
function ParseSnapshot(aBuffer: TJSArrayBuffer): Boolean;
var
  dv: TJSDataView;
  header: TFrameHeader;
  count, i, off: NativeInt;
begin
  Result := False;
  if not ReadFrameHeader(aBuffer, header) or
     (header.FrameType <> FRAME_TYPE_TICK) or
     (header.IdGame <> JoinedGame) then
    Exit;
  dv := TJSDataView.new(aBuffer);
  count := (aBuffer.byteLength - header.HeaderSize) div RECORD_SIZE;
  SetLength(HotData, count);
  for i := 0 to count - 1 do
  begin
    off := header.HeaderSize + i * RECORD_SIZE;
    HotData[i].EntityId := dv.getUint16(off, True);   // True = little-endian
    HotData[i].X := dv.getFloat32(off + 2, True);
    HotData[i].Y := dv.getFloat32(off + 6, True);
    HotData[i].Z := dv.getInt16(off + 10, True);
    HotData[i].Health := dv.getUint8(off + 12);
    HotData[i].Heading := dv.getUint8(off + 13);
  end;
  Result := True;
end;

// updates the local control state and the button label
procedure SetControlled(aId: NativeInt);
var
  i: NativeInt;
begin
  ControlledId := aId;
  if aId = 0 then
    ControlBtn.innerHTML := 'Take control'
  else
    ControlBtn.innerHTML := 'Release #' + IntToStr(aId);
  // on take and release the server resets the input: the local state follows
  TurnLeft := False;
  TurnRight := False;
  Gait := 0;
  SentTurn := 0;
  SentGait := 0;
  for i := 0 to High(DriveBtns) do
    DriveBtns[i].disabled := aId = 0;
end;

// sends {"cmd":"input",...} only if turning or gait have changed
procedure SendInputIfChanged;
var
  cmd: TJSObject;
  turn: NativeInt;
begin
  if (ControlledId = 0) or (WS = nil) or (WS.readyState <> TJSWebSocket.OPEN) then
    Exit;
  turn := 0;
  if TurnLeft then Dec(turn);
  if TurnRight then Inc(turn);   // both pressed: they cancel out
  if (turn = SentTurn) and (Gait = SentGait) then
    Exit;
  cmd := TJSObject.new;
  cmd['cmd'] := 'input';
  cmd['turn'] := turn;
  cmd['gait'] := Gait;
  WS.send(TJSJSON.stringify(cmd));
  SentTurn := turn;
  SentGait := Gait;
end;

// --- parsing the reply to a successful join ---
// Format: {"event":"join","ok":true,"game":N,"world":N,"kind":"..",
// "payload_version":N,"game_start_at":"hh:mm","state":{"sizeX":..,
// "sizeY":..,"creatures":[{id,name,species,infectStatus,controlState,
// x,y,z,health},...]}} - see TGame.BuildJoinJson and
// TGameOf_NoMoreZombies.DoAddJoinState on the server. Only the "cold"
// part is kept here (name, species, infection status, control state): the
// hot part also arrives in the binary frame at every tick, no need to
// duplicate it.
procedure HandleJoin(doc: TJSObject);
var
  state, item: TJSObject;
  creatures: TJSArray;
  i: NativeInt;
  idKey: string;
  sizeX, sizeY: Double;
begin
  if (String(doc['kind']) <> 'NoMoreZombies') or
     (NativeInt(doc['payload_version']) <> PAYLOAD_VERSION) then
  begin
    JoinedGame := 0;  // its frames would be misread: drop them
    EventMsg := 'game ' + String(doc['game']) + ' is ' + String(doc['kind']) +
      ' payload_version ' + String(doc['payload_version']) +
      ': not supported by this viewer';
    StatusEl.innerHTML := EventMsg;
    Exit;
  end;
  JoinedGame := NativeInt(doc['game']);
  state := TJSObject(doc['state']);
  creatures := TJSArray(state['creatures']);

  // scale computed once per world: the whole bounds rectangle
  // (+-sizeX/2, +-sizeY/2) fits in the canvas, so every creature is visible
  sizeX := Double(state['sizeX']);
  sizeY := Double(state['sizeY']);
  if (sizeX > 0) and (sizeY > 0) then
  begin
    PixelsPerUnit := Canvas.width / sizeX;
    if Canvas.height / sizeY < PixelsPerUnit then
      PixelsPerUnit := Canvas.height / sizeY;
    PixelsPerUnit := PixelsPerUnit * VIEW_MARGIN;
  end;

  ColdData := TJSObject.new;
  for i := 0 to creatures.Length - 1 do
  begin
    item := TJSObject(creatures[i]);
    idKey := IntToStr(NativeInt(item['id']));
    ColdData[idKey] := item;
  end;

  StatusEl.innerHTML := 'join ok - game ' + String(doc['game']) +
    ' (world ' + String(doc['world']) + ') - ' +
    IntToStr(creatures.Length) + ' creatures (cold data received)';
  SetControlled(0);  // a new join makes the server release the driven creature
  EventMsg := '';    // the result of a previous command (e.g. failed join) no longer applies
end;

// every text message from the server is an event:
// {"event":"join","ok":true,...} (see HandleJoin)
// or {"event":"join","ok":false,"game":..,"reason":..} (failed join)
// or {"event":"control","ok":..,"id":..,"reason":..}
// or {"event":"release","id":..}
// or {"event":"error","cmd":..,"reason":..} (command refused by the engine)
procedure HandleEvent(doc: TJSObject);
var
  ev: string;
begin
  ev := String(doc['event']);
  if ev = 'control' then
  begin
    if Boolean(doc['ok']) then
    begin
      SetControlled(NativeInt(doc['id']));
      EventMsg := 'you control creature #' + IntToStr(ControlledId);
    end
    else
      EventMsg := 'control refused for creature #' +
        String(doc['id']) + ': ' + String(doc['reason']);
  end
  else if ev = 'release' then
  begin
    SetControlled(0);
    EventMsg := 'control released';
  end
  else if ev = 'join' then
  begin
    if Boolean(doc['ok']) then
    begin
      HandleJoin(doc);
      Exit;  // HandleJoin writes the status line
    end;
    EventMsg := 'join failed for game ' + String(doc['game']) + ': ' +
      String(doc['reason']);
  end
  else if ev = 'error' then
    EventMsg := 'error on "' + String(doc['cmd']) + '": ' + String(doc['reason']);
  StatusEl.innerHTML := EventMsg;
end;

// --- rendering ---
// aTime (the timestamp passed by requestAnimationFrame) is not needed by
// the drawing logic - the signature requires it anyway, the browser engine
// always calls the callback with that parameter
procedure Draw(aTime: Double);
var
  originX, originY, px, py: Double;
  i, health: NativeInt;
  id: Word;
  name: string;
  info: TJSObject;
  r, g: NativeInt;
  heading: Double;
  infectStatus: NativeInt;
begin
  Ctx.clearRect(0, 0, Canvas.width, Canvas.height);

  // camera fixed on the world center (0,0): the bounds are symmetric
  originX := Canvas.width / 2;
  originY := Canvas.height / 2;

  for i := 0 to High(HotData) do
  begin
    id := HotData[i].EntityId;
    health := HotData[i].Health;
    px := originX + HotData[i].X * PixelsPerUnit;
    py := originY - HotData[i].Y * PixelsPerUnit;

    // name from the "cold" data received on join, if known
    name := '#' + IntToStr(id);
    infectStatus := 0;
    if (ColdData <> nil) then
    begin
      // isObject and not "<> nil": pas2js translates "<> nil" into "!== null",
      // which lets undefined through (id not present in the join data)
      if isObject(ColdData[IntToStr(id)]) then
        info := TJSObject(ColdData[IntToStr(id)])
      else
        info := nil;
      if (info <> nil) and isString(info['name']) then
        name := String(info['name']);
      // cold join data: the server does not change it during the game yet
      if (info <> nil) and isNumber(info['infectStatus']) then
        infectStatus := NativeInt(info['infectStatus']);
    end;

    r := Round(255 * (1 - health / 100));
    g := Round(180 * (health / 100) + 40);
    // color: underground beats everything, then the infection status;
    // only healthy creatures get the health color
    if HotData[i].Z < 0 then
      Ctx.fillStyle := '#c4a484'  // underground: light brown
    else if infectStatus = INFECT_STATUS_INFECTED then
      Ctx.fillStyle := '#e00000'  // red
    else if infectStatus = INFECT_STATUS_TRANSITION then
      Ctx.fillStyle := '#ff8c00'  // orange
    else if infectStatus = INFECT_STATUS_INCUBATION then
      Ctx.fillStyle := '#ffd400'  // yellow
    else
      Ctx.fillStyle := 'rgb(' + IntToStr(r) + ',' + IntToStr(g) + ',60)';

    Ctx.beginPath;
    Ctx.arc(px, py, 8, 0, 2 * Pi);
    Ctx.fill;

    // yellow ring around the creature driven by this client
    if id = ControlledId then
    begin
      Ctx.strokeStyle := '#ffd700';
      Ctx.lineWidth := 2;
      Ctx.beginPath;
      Ctx.arc(px, py, 12, 0, 2 * Pi);
      Ctx.stroke;
    end;

    // heading indicator: a line from the circle edge outwards, in the
    // Heading direction - a minimal "where the eyes are" marker, to be
    // refined visually when needed
    heading := HeadingFromFixed(HotData[i].Heading);
    Ctx.strokeStyle := '#fff';
    Ctx.lineWidth := 2;
    Ctx.beginPath;
    Ctx.moveTo(px + 8 * Cos(heading), py - 8 * Sin(heading));
    Ctx.lineTo(px + 16 * Cos(heading), py - 16 * Sin(heading));
    Ctx.stroke;

    Ctx.fillStyle := '#ccc';
    Ctx.font := '11px monospace';
    Ctx.fillText(name + '  z=' + FloatToStr(ZFromFixed(HotData[i].Z)) +
      '  hp=' + IntToStr(health), px + 10, py - 10);
  end;

  window.requestAnimationFrame(@Draw);
end;

// --- join command ---
procedure SendJoin;
var
  cmd: TJSObject;
begin
  if (WS = nil) or (WS.readyState <> TJSWebSocket.OPEN) then
    Exit;
  cmd := TJSObject.new;
  cmd['cmd'] := 'join';
  cmd['game'] := StrToIntDef(GameIdInput.value, 0);
  WS.send(TJSJSON.stringify(cmd));
  StatusEl.innerHTML := 'join sent for game ' + GameIdInput.value +
    ' - waiting for reply...';
end;

// --- taking/releasing control of a creature ---
// one button for both, like Connect/Disconnect: the result comes from the
// server as an "event" and only then ControlledId changes
procedure ToggleControl;
var
  cmd: TJSObject;
begin
  if (WS = nil) or (WS.readyState <> TJSWebSocket.OPEN) then
    Exit;
  cmd := TJSObject.new;
  if ControlledId <> 0 then
    cmd['cmd'] := 'release'
  else
  begin
    cmd['cmd'] := 'control';
    cmd['id'] := StrToIntDef(CreatureIdInput.value, 0);
  end;
  WS.send(TJSJSON.stringify(cmd));
end;

// --- keyboard ---
// e.code (physical key position), not e.key: WASD keeps working with
// other keyboard layouts and with Shift pressed
procedure HandleKey(aEvent: TJSEvent; aDown: Boolean);
var
  ev: TJSKeyboardEvent;
  handled: Boolean;
begin
  ev := TJSKeyboardEvent(aEvent);
  // while typing in the fields (server, id_game, creature id) keys do not drive
  if (document.activeElement <> nil) and
     (document.activeElement.tagName = 'INPUT') then
    Exit;
  handled := True;
  case ev.code of
    'ArrowLeft', 'KeyA': TurnLeft := aDown;
    'ArrowRight', 'KeyD': TurnRight := aDown;
    'ArrowUp', 'KeyW':
      if aDown then
        if ev.shiftKey then Gait := 2 else Gait := 1;
    'KeyS', 'Space':
      if aDown then Gait := 0;
  else
    handled := False;
  end;
  if handled then
  begin
    ev.preventDefault;  // arrows and space must not scroll the page
    SendInputIfChanged;
  end;
end;

procedure OnKeyDown(Event: TJSEvent);
begin
  HandleKey(Event, True);
end;

procedure OnKeyUp(Event: TJSEvent);
begin
  HandleKey(Event, False);
end;

// window losing focus: the keyup would never arrive and the turn would
// stay "pressed" - better to stop turning
procedure OnWindowBlur(Event: TJSEvent);
begin
  TurnLeft := False;
  TurnRight := False;
  SendInputIfChanged;
end;

// turn button: active while held down with the mouse
procedure SetupTurnButton(aBtn: TJSHTMLElement; aLeft: Boolean);
begin
  aBtn.onmousedown :=
    function(aEvent: TJSMouseEvent): boolean
    begin
      if aLeft then TurnLeft := True else TurnRight := True;
      SendInputIfChanged;
      Result := True;
    end;
  aBtn.onmouseup :=
    function(aEvent: TJSMouseEvent): boolean
    begin
      if aLeft then TurnLeft := False else TurnRight := False;
      SendInputIfChanged;
      Result := True;
    end;
  aBtn.onmouseleave := aBtn.onmouseup;  // dragged out while pressed: release
end;

// gait button: sets the gait, which stays in effect
procedure SetupGaitButton(aBtn: TJSHTMLElement; aGait: NativeInt);
begin
  aBtn.onclick :=
    function(aEvent: TJSMouseEvent): boolean
    begin
      Gait := aGait;
      SendInputIfChanged;
      Result := True;
    end;
end;

// --- connection, with retry if the server is not up yet ---
procedure Connect; forward;

function OnWsOpen(Event: TJSEvent): boolean;
begin
  StatusEl.innerHTML := 'connected (' + WS_SUBPROTOCOL +
    ') - press "Connect / Join" to choose the game';
  TJSHTMLButtonElement(JoinBtn).disabled := False;
  Result := True;
end;

function OnWsMessage(Event: TJSEvent): boolean;
var
  msg: TJSMessageEvent;
  doc: TJSObject;
begin
  Result := True;
  msg := TJSMessageEvent(Event);
  if isString(msg.Data) then
  begin
    // text: always an event (join reply, reply to a command, error)
    doc := TJSObject(TJSJSON.parse(String(msg.Data)));
    if isString(doc['event']) then
      HandleEvent(doc);
  end
  else
  begin
    if not ParseSnapshot(TJSArrayBuffer(msg.Data)) then
      Exit;  // dropped frame (see ParseSnapshot)
    Inc(FrameCount);
    StatusEl.innerHTML := 'connected - frames received: ' + IntToStr(FrameCount) +
      ' - entities tracked: ' + IntToStr(Length(HotData));
    if EventMsg <> '' then
      StatusEl.innerHTML := StatusEl.innerHTML + ' - ' + EventMsg;
  end;
  Result := True;
end;

function OnWsClose(Event: TJSEvent): boolean;
begin
  TJSHTMLButtonElement(JoinBtn).disabled := True;
  SetControlled(0);  // on disconnect the server releases the creature
  EventMsg := '';
  if ManualDisconnect then
    StatusEl.innerHTML := 'disconnected - press "Connect" to reconnect'
  else
  begin
    StatusEl.innerHTML := 'disconnected - retrying in 2s...';
    RetryTimer := window.setTimeout(@Connect, 2000);
  end;
  Result := True;
end;

// Disconnect: closes and suspends automatic retries (e.g. to restart the
// server). Connect: resumes. The same button does both.
procedure ToggleConnection;
begin
  if ManualDisconnect then
  begin
    ManualDisconnect := False;
    DisconnectBtn.innerHTML := 'Disconnect';
    Connect;
  end
  else
  begin
    ManualDisconnect := True;
    DisconnectBtn.innerHTML := 'Connect';
    if RetryTimer <> 0 then
    begin
      window.clearTimeout(RetryTimer);  // a retry was pending: cancelled
      RetryTimer := 0;
    end;
    if (WS <> nil) and (WS.readyState <> TJSWebSocket.CLOSED) then
      WS.close
    else
      StatusEl.innerHTML := 'disconnected - press "Connect" to reconnect';
  end;
end;

// Initial address of the "server" field, port from ?port=N otherwise
// DEFAULT_PORT:
// - https page: wss://<page host>/s/<port>/, the reverse proxy path; from
//   an https page the browser does not allow ws://
// - otherwise: ws://<page host>:<port>/ (localhost if the page is opened
//   from a file), direct connection to the server as in development
function DefaultServerUrl: string;
var
  host, port: string;
  params: TJSURLSearchParams;
begin
  params := TJSURLSearchParams.new(window.location.search);
  port := '';
  if params.has('port') then
    port := Trim(params.getString('port'));
  if port = '' then
    port := DEFAULT_PORT;
  if window.location.protocol = 'https:' then
    Result := 'wss://' + window.location.host + '/s/' + port + '/'
  else
  begin
    host := window.location.hostname;
    if host = '' then
      host := 'localhost';
    Result := 'ws://' + host + ':' + port + '/';
  end;
end;

procedure Connect;
var
  url: string;
begin
  RetryTimer := 0;
  // read at every attempt: to change server, edit the field and press
  // Disconnect / Connect
  url := Trim(ServerUrlInput.value);
  if url = '' then
  begin
    url := DefaultServerUrl;
    ServerUrlInput.value := url;
  end;
  StatusEl.innerHTML := 'connecting to ' + url + ' ...';
  // the browser rejects an invalid or forbidden address (e.g. ws:// from
  // an https page) right away with an exception: no automatic retries,
  // wait for the user to fix the field and press Connect
  try
    WS := TJSWebSocket.new(url, WS_SUBPROTOCOL);
  except
    WS := nil;
    ManualDisconnect := True;
    DisconnectBtn.innerHTML := 'Connect';
    StatusEl.innerHTML := 'connection to ' + url + ' failed: ' +
      String(JSExceptValue) + ' - fix the server field and press "Connect"';
    Exit;
  end;
  WS.binaryType := 'arraybuffer';
  WS.onopen := @OnWsOpen;
  WS.onmessage := @OnWsMessage;
  WS.onclose := @OnWsClose;
end;

begin
  Canvas := TJSHTMLCanvasElement(document.getElementById('view'));
  Ctx := Canvas.getContextAs2DContext('2d');
  StatusEl := TJSHTMLElement(document.getElementById('status'));
  ServerUrlInput := TJSHTMLInputElement(document.getElementById('serverUrl'));
  ServerUrlInput.value := DefaultServerUrl;
  GameIdInput := TJSHTMLInputElement(document.getElementById('gameId'));
  JoinBtn := TJSHTMLElement(document.getElementById('joinBtn'));
  TJSHTMLButtonElement(JoinBtn).disabled := True;  // re-enabled only by OnWsOpen
  JoinBtn.onclick :=
    function(Event: TJSMouseEvent): boolean
    begin
      SendJoin;
      Result := True;
    end;
  DisconnectBtn := TJSHTMLElement(document.getElementById('disconnectBtn'));
  DisconnectBtn.onclick :=
    function(Event: TJSMouseEvent): boolean
    begin
      ToggleConnection;
      Result := True;
    end;
  ManualDisconnect := False;
  RetryTimer := 0;
  CreatureIdInput := TJSHTMLInputElement(document.getElementById('creatureId'));
  ControlBtn := TJSHTMLElement(document.getElementById('controlBtn'));
  ControlBtn.onclick :=
    function(Event: TJSMouseEvent): boolean
    begin
      ToggleControl;
      Result := True;
    end;
  SetupTurnButton(TJSHTMLElement(document.getElementById('leftBtn')), True);
  SetupTurnButton(TJSHTMLElement(document.getElementById('rightBtn')), False);
  SetupGaitButton(TJSHTMLElement(document.getElementById('walkBtn')), 1);
  SetupGaitButton(TJSHTMLElement(document.getElementById('runBtn')), 2);
  SetupGaitButton(TJSHTMLElement(document.getElementById('stopBtn')), 0);
  DriveBtns := [
    TJSHTMLButtonElement(document.getElementById('leftBtn')),
    TJSHTMLButtonElement(document.getElementById('rightBtn')),
    TJSHTMLButtonElement(document.getElementById('walkBtn')),
    TJSHTMLButtonElement(document.getElementById('runBtn')),
    TJSHTMLButtonElement(document.getElementById('stopBtn'))];
  window.addEventListener('keydown', @OnKeyDown);
  window.addEventListener('keyup', @OnKeyUp);
  window.addEventListener('blur', @OnWindowBlur);
  SetControlled(0);  // resets the drive state and disables the buttons
  EventMsg := '';

  FrameCount := 0;
  ColdData := nil;
  PixelsPerUnit := PIXELS_PER_UNIT;
  // drawing first, then the connection: a connection error must not
  // prevent the drawing loop from starting
  window.requestAnimationFrame(@Draw);
  Connect;
end.
