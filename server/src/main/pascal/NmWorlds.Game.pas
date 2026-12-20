{ This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

  Copyright (c) 2026 Basso Marcello (aka nomorelogic)
  https://github.com/nomorelogic/NoMoreWorlds }

unit NmWorlds.Game;

{$mode objfpc}{$H+}
{$I NmWorlds.inc}

{ Engine side of a game: the abstract TGame and the registry of world kinds.

  Vocabulary:
  - world      = template (world_NNNN.json, id_world), read-only
  - game       = running instance of a world (TGame, id_game)
  - world kind = the game's rules (e.g. NoMoreZombies): a TGame descendant,
                 named TGameOf_<Kind>, that registers itself with
                 RegisterWorldKind in the initialization section of its unit

  A game unit uses this unit only, never the manager. }

interface

uses
  SysUtils,
  mormot.core.base,
  mormot.core.os,
  mormot.core.unicode,
  mormot.core.variants,
  mormot.net.http;

type
  // invalid data in a world or game: raised while reading, the world or
  // game is discarded with a log message
  ENmzData = class(Exception);

  // engine -> game service: sends a text frame (JSON) to one connection.
  // TGame does not know the WebSocket server: the manager passes this.
  TGameSendText = procedure(aConnectionID: THttpServerConnectionID;
    const aJson: RawUtf8) of object;

  { TWorldData
    A world or a game as stored (template or snapshot): generic header,
    read by the engine, plus State, read only by the game.
    Template and snapshot have different file formats (see
    NmWorlds.Persistence): a template has IdGame = 0, ElapsedTime = 0 and
    no dates; Status is read from templates only. }
  TWorldData = record
    WorldKind: RawUtf8;     // registered name of the kind
    IdWorld: Cardinal;      // source template
    IdGame: Cardinal;       // 0 = template, not a game yet
    Description: RawUtf8;   // template: its own; game: set at creation
    Status: Integer;        // template only: 1 = enabled (used by --new all)
    GameStartAt: RawUtf8;   // game clock at the start, 'hh:mm'
    TimeScale: Double;      // game seconds per real second
    ElapsedTime: Double;    // real seconds elapsed in the game
    HasTick: boolean;       // False: DoTick/DoBuildTickPayload never called
    HasTickGiven: boolean;  // False: has_tick missing, the kind's default applies
    CreatedAt: TDateTime;   // UTC, game creation (0 in templates)
    SavedAt: TDateTime;     // UTC, last save (0 in templates)
    State: variant;         // TDocVariant object, interpreted by the game only
  end;
  TWorldDataDynArray = array of TWorldData;

  { TGame
    A running game. Abstract: each world kind derives its own class.
    Public methods are not virtual: they take the lock and call the
    protected virtual Do* methods, so a derived class never has to care
    about locking.
    Two separate locks:
    - fLock protects the game state (tick, commands: frequent and possibly
      long), held by the public methods while they call Do*
    - fClientsLock protects the observers (connect/disconnect/join: less
      frequent)
    so a client never waits for the end of a simulation tick. }
  TGame = class
  private
    fWorldKind: RawUtf8;
    fIdWorld: Cardinal;
    fIdGame: Cardinal;
    fDescription: RawUtf8;
    // game time = game_start_at + elapsed * time_scale
    fGameStartAt: RawUtf8;
    fTimeScale: Double;
    fElapsedTime: Double;   // real seconds elapsed in the game (advanced by Tick)
    fHasTick: boolean;
    fCreatedAt: TDateTime;
    fClients: THttpServerConnectionIDDynArray;
    fClientsLock: TOSLock;
    fSendText: TGameSendText;
    procedure SetIdGame(aValue: Cardinal);
  protected
    fLock: TOSLock;

    // all the Do* below are called with fLock held

    // reads the game state; raises ENmzData if invalid (the game is discarded)
    procedure DoLoadState(const aState: TDocVariantData); virtual; abstract;
    // writes the game state into aState (an empty object)
    procedure DoSaveState(var aState: TDocVariantData); virtual; abstract;
    // one simulation step (only if HasTick); the clock is already advanced
    procedure DoTick(aDeltaSeconds: Single); virtual;
    // binary frame for the observers, '' = no frame (only if HasTick)
    function DoBuildTickPayload: RawByteString; virtual;
    // fills the "state" object of the join reply (an empty object)
    procedure DoAddJoinState(var aState: TDocVariantData); virtual; abstract;
    // a client joined / left the game (already added / removed)
    procedure DoClientJoined(aConnectionID: THttpServerConnectionID); virtual;
    procedure DoClientLeft(aConnectionID: THttpServerConnectionID); virtual;
    // short readable summary for logs and console, e.g. 'creatures=10'
    function DoReportInfo: RawUtf8; virtual;
    // a JSON command from a client of this game; aDoc = the whole message,
    // aCmd = its "cmd". Returns False if the command is not known.
    // aReply, if not empty, is sent to aConnectionID after the lock is
    // released (a slow client does not hold up the tick).
    // Default: False (no commands)
    function DoHandleCommand(aConnectionID: THttpServerConnectionID;
      const aCmd: RawUtf8; const aDoc: TDocVariantData;
      out aReply: RawUtf8): boolean; virtual;

    // services for the derived classes: text frames to this game's clients
    procedure SendTo(aConnectionID: THttpServerConnectionID; const aJson: RawUtf8);
    procedure Broadcast(const aJson: RawUtf8);
  public
    // has_tick value when the template does not specify it (public: the
    // manager reads it before creating the game)
    class function DefaultHasTick: boolean; virtual;

    // version of the game's own data sent to the clients (binary payload
    // and join "state"), sent once in the join reply as "payload_version".
    // Default 1: a game increments it when it changes that format.
    class function PayloadVersion: integer; virtual;

    constructor Create(const aData: TWorldData; aSendText: TGameSendText); virtual;
    destructor Destroy; override;

    // reads the game state (State of TWorldData); raises ENmzData if invalid
    procedure LoadState(const aState: variant);

    // thread-safe copy of the game, ready to be saved as a snapshot
    function SaveData: TWorldData;

    // advances the clock, then DoTick if HasTick
    // aDeltaSeconds: real time elapsed since the last tick
    // (Sleep(50) cannot guarantee 50ms exactly)
    procedure Tick(aDeltaSeconds: Single);

    // binary frame for the observers, '' = nothing to send
    function BuildTickPayload: RawByteString;

    // JSON reply to a successful join:
    // {"event":"join","ok":true,"game","world","kind","payload_version",
    //  "game_start_at","state":{...}} - "state" filled by DoAddJoinState
    function BuildJoinJson: RawUtf8;

    // game seconds since the start (elapsed_time * time_scale; time_scale
    // is fixed for the life of a game). Read by the tick thread, the same
    // one that advances the clock.
    function GameTime: Double;

    // adds an observer client (no duplicates), then DoClientJoined
    procedure ClientJoined(aConnectionID: THttpServerConnectionID);

    // removes an observer client, then DoClientLeft; True if it was there
    function ClientLeft(aConnectionID: THttpServerConnectionID): boolean;

    // True if the connection is an observer of this game
    function HasClient(aConnectionID: THttpServerConnectionID): boolean;

    // thread-safe copy of the current clients (ready for WebSocketBroadcast)
    function ClientsSnapshot: THttpServerConnectionIDDynArray;

    // see DoReportInfo
    function ReportInfo: RawUtf8;

    // a JSON command from a client of this game (see DoHandleCommand);
    // True if the game handled it
    function HandleCommand(aConnectionID: THttpServerConnectionID;
      const aCmd: RawUtf8; const aDoc: TDocVariantData): boolean;

    property WorldKind: RawUtf8 read fWorldKind;
    property IdWorld: Cardinal read fIdWorld;
    // assigned once by the manager, after LoadState succeeded: an invalid
    // template does not use up an id_game
    property IdGame: Cardinal read fIdGame write SetIdGame;
    property Description: RawUtf8 read fDescription;
    // UTC, game creation
    property CreatedAt: TDateTime read fCreatedAt;
    // real seconds elapsed in the game
    property ElapsedTime: Double read fElapsedTime;
    property HasTick: boolean read fHasTick;
  end;
  TGameClass = class of TGame;


// registry of world kinds, filled in the initialization sections of the
// game units (single thread: no lock). Raises if aKind is already there.
procedure RegisterWorldKind(const aKind: RawUtf8; aClass: TGameClass);

// the class registered for aKind (case-insensitive), nil if not found;
// aName = the registered name (the one to use for paths)
function FindWorldKind(const aKind: RawUtf8; out aName: RawUtf8): TGameClass;

function WorldKindCount: integer;

// registered name of kind number aIndex (0..WorldKindCount-1), in
// registration order
function WorldKindName(aIndex: integer): RawUtf8;


// JSON reading helpers, for the engine and the games. AWhere: where the
// value comes from, used in the ENmzData message.

// required integer key, in the range ALo..AHi
function ReqInt(const ADoc: TDocVariantData; const AName: RawUtf8;
  ALo, AHi: Int64; const AWhere: string): Int64;
// required numeric key (integers allowed)
function ReqFloat(const ADoc: TDocVariantData; const AName: RawUtf8;
  const AWhere: string): Double;
function OptInt(const ADoc: TDocVariantData; const AName: RawUtf8; ADefault: Int64): Int64;
function OptFloat(const ADoc: TDocVariantData; const AName: RawUtf8; ADefault: Double): Double;
function OptStr(const ADoc: TDocVariantData; const AName: RawUtf8; const ADefault: RawUtf8): RawUtf8;

implementation

{ registry }

type
  TWorldKindEntry = record
    Name: RawUtf8;
    GameClass: TGameClass;
  end;

var
  WorldKinds: array of TWorldKindEntry;

function IndexOfWorldKind(const aKind: RawUtf8): integer;
begin
  for Result := 0 to High(WorldKinds) do
    if IdemPropNameU(WorldKinds[Result].Name, aKind) then
      Exit;
  Result := -1;
end;

procedure RegisterWorldKind(const aKind: RawUtf8; aClass: TGameClass);
var
  n: integer;
begin
  if (aKind = '') or (aClass = nil) then
    raise Exception.Create('RegisterWorldKind: empty kind or class');
  if IndexOfWorldKind(aKind) >= 0 then
    raise Exception.CreateFmt('RegisterWorldKind: kind "%s" already registered', [aKind]);
  n := Length(WorldKinds);
  SetLength(WorldKinds, n + 1);
  WorldKinds[n].Name := aKind;
  WorldKinds[n].GameClass := aClass;
end;

function FindWorldKind(const aKind: RawUtf8; out aName: RawUtf8): TGameClass;
var
  i: integer;
begin
  i := IndexOfWorldKind(aKind);
  if i < 0 then
  begin
    aName := '';
    Exit(nil);
  end;
  aName := WorldKinds[i].Name;
  Result := WorldKinds[i].GameClass;
end;

function WorldKindCount: integer;
begin
  Result := Length(WorldKinds);
end;

function WorldKindName(aIndex: integer): RawUtf8;
begin
  Result := WorldKinds[aIndex].Name;
end;

{ JSON reading helpers }

function ReqInt(const ADoc: TDocVariantData; const AName: RawUtf8;
  ALo, AHi: Int64; const AWhere: string): Int64;
begin
  if not ADoc.GetAsInt64(AName, Result) then
    raise ENmzData.CreateFmt('%s: key "%s" missing or not an integer', [AWhere, AName]);
  if (Result < ALo) or (Result > AHi) then
    raise ENmzData.CreateFmt('%s: "%s" = %d out of range %d..%d',
      [AWhere, AName, Result, ALo, AHi]);
end;

function ReqFloat(const ADoc: TDocVariantData; const AName: RawUtf8;
  const AWhere: string): Double;
begin
  if not ADoc.GetAsDouble(AName, Result) then
    raise ENmzData.CreateFmt('%s: key "%s" missing or not a number', [AWhere, AName]);
end;

function OptInt(const ADoc: TDocVariantData; const AName: RawUtf8; ADefault: Int64): Int64;
begin
  if not ADoc.GetAsInt64(AName, Result) then
    Result := ADefault;
end;

function OptFloat(const ADoc: TDocVariantData; const AName: RawUtf8; ADefault: Double): Double;
begin
  if not ADoc.GetAsDouble(AName, Result) then
    Result := ADefault;
end;

function OptStr(const ADoc: TDocVariantData; const AName: RawUtf8; const ADefault: RawUtf8): RawUtf8;
begin
  if not ADoc.GetAsRawUtf8(AName, Result) then
    Result := ADefault;
end;

{ TGame }

constructor TGame.Create(const aData: TWorldData; aSendText: TGameSendText);
begin
  inherited Create;
  fWorldKind := aData.WorldKind;
  fIdWorld := aData.IdWorld;
  fIdGame := aData.IdGame;
  fDescription := aData.Description;
  fGameStartAt := aData.GameStartAt;
  fTimeScale := aData.TimeScale;
  fElapsedTime := aData.ElapsedTime;
  fHasTick := aData.HasTick;
  fCreatedAt := aData.CreatedAt;
  fSendText := aSendText;
  fLock.Init;
  fClientsLock.Init;
end;

destructor TGame.Destroy;
begin
  fClientsLock.Done;
  fLock.Done;
  inherited Destroy;
end;

procedure TGame.SetIdGame(aValue: Cardinal);
begin
  if (fIdGame <> 0) and (aValue <> fIdGame) then
    raise Exception.CreateFmt('TGame: id_game already assigned (%d)', [fIdGame]);
  fIdGame := aValue;
end;

class function TGame.PayloadVersion: integer;
begin
  Result := 1;
end;

class function TGame.DefaultHasTick: boolean;
begin
  Result := False;
end;

procedure TGame.DoTick(aDeltaSeconds: Single);
begin
  // nothing: a game without simulation
end;

function TGame.DoBuildTickPayload: RawByteString;
begin
  Result := '';
end;

procedure TGame.DoClientJoined(aConnectionID: THttpServerConnectionID);
begin
end;

procedure TGame.DoClientLeft(aConnectionID: THttpServerConnectionID);
begin
end;

function TGame.DoReportInfo: RawUtf8;
begin
  Result := '';
end;

function TGame.DoHandleCommand(aConnectionID: THttpServerConnectionID;
  const aCmd: RawUtf8; const aDoc: TDocVariantData; out aReply: RawUtf8): boolean;
begin
  aReply := '';
  Result := False;
end;

procedure TGame.SendTo(aConnectionID: THttpServerConnectionID; const aJson: RawUtf8);
begin
  if Assigned(fSendText) then
    fSendText(aConnectionID, aJson);
end;

procedure TGame.Broadcast(const aJson: RawUtf8);
var
  clientIDs: THttpServerConnectionIDDynArray;
  i: integer;
begin
  clientIDs := ClientsSnapshot;
  for i := 0 to High(clientIDs) do
    SendTo(clientIDs[i], aJson);
end;

procedure TGame.LoadState(const aState: variant);
var
  state: PDocVariantData;
begin
  state := _Safe(aState);
  if not state^.IsObject then
    raise ENmzData.Create('game state must be a JSON object');
  fLock.Lock;
  try
    DoLoadState(state^);
  finally
    fLock.UnLock;
  end;
end;

function TGame.SaveData: TWorldData;
var
  state: TDocVariantData;
begin
  Result := Default(TWorldData);
  state.InitFast(dvObject);
  fLock.Lock;
  try
    Result.WorldKind := fWorldKind;
    Result.IdWorld := fIdWorld;
    Result.IdGame := fIdGame;
    Result.Description := fDescription;
    Result.GameStartAt := fGameStartAt;
    Result.TimeScale := fTimeScale;
    Result.ElapsedTime := fElapsedTime;
    Result.HasTick := fHasTick;
    Result.HasTickGiven := True;
    Result.CreatedAt := fCreatedAt;
    Result.SavedAt := NowUtc;   // time of this copy = time of the save
    DoSaveState(state);
  finally
    fLock.UnLock;
  end;
  Result.State := variant(state);
end;

procedure TGame.Tick(aDeltaSeconds: Single);
begin
  fLock.Lock;
  try
    fElapsedTime := fElapsedTime + aDeltaSeconds;
    if fHasTick then
      DoTick(aDeltaSeconds);
  finally
    fLock.UnLock;
  end;
end;

function TGame.BuildTickPayload: RawByteString;
begin
  Result := '';
  if not fHasTick then
    Exit;
  fLock.Lock;
  try
    Result := DoBuildTickPayload;
  finally
    fLock.UnLock;
  end;
end;

function TGame.BuildJoinJson: RawUtf8;
var
  doc, state: TDocVariantData;
begin
  state.InitFast(dvObject);
  fLock.Lock;
  try
    DoAddJoinState(state);
  finally
    fLock.UnLock;
  end;
  doc.InitFast(dvObject);
  doc.AddValue('event', 'join');
  doc.AddValue('ok', true);
  doc.AddValue('game', fIdGame);
  doc.AddValue('world', fIdWorld);  // the template the game comes from
  doc.AddValue('kind', fWorldKind);
  doc.AddValue('payload_version', PayloadVersion);
  doc.AddValue('game_start_at', fGameStartAt);
  doc.AddValue('state', variant(state));
  Result := doc.ToJson;
end;

function TGame.GameTime: Double;
begin
  Result := fElapsedTime * fTimeScale;
end;

procedure TGame.ClientJoined(aConnectionID: THttpServerConnectionID);
var
  i: integer;
begin
  fClientsLock.Lock;
  try
    for i := 0 to High(fClients) do
      if fClients[i] = aConnectionID then
        Exit;  // already there, nothing to do
    SetLength(fClients, Length(fClients) + 1);
    fClients[High(fClients)] := aConnectionID;
  finally
    fClientsLock.UnLock;
  end;
  fLock.Lock;
  try
    DoClientJoined(aConnectionID);
  finally
    fLock.UnLock;
  end;
end;

function TGame.ClientLeft(aConnectionID: THttpServerConnectionID): boolean;
var
  i, last: integer;
begin
  Result := False;
  fClientsLock.Lock;
  try
    for i := 0 to High(fClients) do
      if fClients[i] = aConnectionID then
      begin
        last := High(fClients);
        fClients[i] := fClients[last];  // swap-remove, order does not matter
        SetLength(fClients, last);
        Result := True;
        Break;
      end;
  finally
    fClientsLock.UnLock;
  end;
  if not Result then
    Exit;
  fLock.Lock;
  try
    DoClientLeft(aConnectionID);
  finally
    fLock.UnLock;
  end;
end;

function TGame.HasClient(aConnectionID: THttpServerConnectionID): boolean;
var
  i: integer;
begin
  fClientsLock.Lock;
  try
    Result := False;
    for i := 0 to High(fClients) do
      if fClients[i] = aConnectionID then
      begin
        Result := True;
        Break;
      end;
  finally
    fClientsLock.UnLock;
  end;
end;

function TGame.ClientsSnapshot: THttpServerConnectionIDDynArray;
begin
  fClientsLock.Lock;
  try
    Result := Copy(fClients);  // a copy, not the same array
  finally
    fClientsLock.UnLock;
  end;
end;

function TGame.ReportInfo: RawUtf8;
begin
  fLock.Lock;
  try
    Result := DoReportInfo;
  finally
    fLock.UnLock;
  end;
end;

function TGame.HandleCommand(aConnectionID: THttpServerConnectionID;
  const aCmd: RawUtf8; const aDoc: TDocVariantData): boolean;
var
  reply: RawUtf8;
begin
  fLock.Lock;
  try
    Result := DoHandleCommand(aConnectionID, aCmd, aDoc, reply);
  finally
    fLock.UnLock;
  end;
  if reply <> '' then
    SendTo(aConnectionID, reply);
end;

end.
