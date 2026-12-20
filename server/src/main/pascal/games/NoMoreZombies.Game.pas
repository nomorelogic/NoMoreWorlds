{ This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

  Copyright (c) 2026 Basso Marcello (aka nomorelogic)
  https://github.com/nomorelogic/NoMoreWorlds }

unit NoMoreZombies.Game;

{$mode objfpc}{$H+}
{$I NmWorlds.inc}

{ World kind NoMoreZombies: creatures wandering in a rectangular world,
  which a player can take control of.
  Registers itself as 'NoMoreZombies' in the initialization section. }

interface

uses
  SysUtils,
  Contnrs,
  mormot.core.base,
  mormot.core.text,
  mormot.core.log,
  mormot.core.variants,
  mormot.core.json,
  mormot.net.http,
  NmWorlds.Game,
  NmWorlds.Log,
  NoMoreZombies.Protocol;

type
  { TCreature
    whole single creature mapped in RAM.
    Not all fields are binary packaged to update remote clients.
    High frequency fields are handled by TEntityUpdate in NoMoreZombies.Protocol.
  }
  TCreature = class
  private
    fIdCreature: Word;
    fName: RawUtf8;
    fIdSpecies: Byte;
    fIdInfectStatus: Byte;
    fControlState: TControlState;
    fX, fY, fZ: Single;
    fHealth: Byte;
    fHeading: Single;  // radians, 0..2*Pi - quantized to 1 byte only
                       // on the wire (see HeadingToFixed in NoMoreZombies.Protocol)
    fControlledBy: THttpServerConnectionID;  // 0 = no control from a remote player
    fPrevControlState: TControlState;        // state to set when remote player releases control

    // remote player controls:
    // - last player command is persistent until another command is sent by the player
    // - the last command is reset when the player takes or releases control
    fTurn: ShortInt;  // -1 turn left, 0 front, +1 turn right
    fGait: Byte;      // 0 stop, 1 walk, 2 run
  public
    // empty aName -> fallback 'Creature <id>'
    // Heading is randomly assigned: this to avoid same direction for all creatures
    constructor Create(aIdCreature: Word; aIdSpecies: Byte; const aName: RawUtf8 = '');

    property IdCreature: Word read fIdCreature;
    property Name: RawUtf8 read fName;
    property IdSpecies: Byte read fIdSpecies write fIdSpecies;
    property IdInfectStatus: Byte read fIdInfectStatus write fIdInfectStatus;
    property ControlState: TControlState read fControlState write fControlState;
    property X: Single read fX write fX;
    property Y: Single read fY write fY;
    property Z: Single read fZ write fZ;
    property Health: Byte read fHealth write fHealth;
    property Heading: Single read fHeading write fHeading;
    property ControlledBy: THttpServerConnectionID read fControlledBy;

    // fill a TEntityUpdate (high frequency update)
    procedure ToEntityUpdate(out aUpdate: TEntityUpdate);
  end;

  { TGameOf_NoMoreZombies
    a NoMoreZombies game in RAM. The creatures are protected by fLock
    (inherited from TGame). }
  TGameOf_NoMoreZombies = class(TGame)
  private
    fSizeX, fSizeY: Single;   // world size: bounds are symmetric, +-size/2
    fCreatures: TObjectList;  // TCreature list (OwnsObjects=True)
    fNextCreatureId: Word;

    // the private methods below are called with fLock held

    // inserts a fully formed creature (as read from storage), bypassing
    // SpawnCreature's id assignment. Updates fNextCreatureId if needed, so
    // a later SpawnCreature does not collide with a loaded id.
    procedure LoadCreature(aIdCreature: Word; aIdSpecies, aIdInfectStatus: Byte;
      aControlState: TControlState; aX, aY: Single; aZ: SmallInt; aHealth: Byte;
      const aName: RawUtf8);
    // creatures: the "creatures" key of templates and snapshots
    procedure ParseCreatures(const Arr: TDocVariantData; const AWhere: string);
    // copy for the high frequency client update, ready to serialize
    function Snapshot: TEntityUpdateArray;
    // releases the connection's creature and restores its previous
    // control state; returns its id, 0 if it controlled none
    function ReleaseControlLocked(aConnectionID: THttpServerConnectionID): Word;
    // joins a connection to a creature (only if csAI or csDormant and
    // doesn't have controllers); 1 creature controlled per client
    function TakeControl(aIdCreature: Word; aConnectionID: THttpServerConnectionID;
      out aReason: RawUtf8): boolean;
    // sets turn and gait of the creature controlled by a connection;
    // returns its id, 0 if it controls none
    function SetInput(aConnectionID: THttpServerConnectionID;
      aTurn: ShortInt; aGait: Byte): Word;
    // client commands (see DoHandleCommand): aReply = JSON to send back
    procedure CmdControl(aConnectionID: THttpServerConnectionID;
      const aDoc: TDocVariantData; out aReply: RawUtf8);
    procedure CmdRelease(aConnectionID: THttpServerConnectionID; out aReply: RawUtf8);
    procedure CmdInput(aConnectionID: THttpServerConnectionID;
      const aDoc: TDocVariantData; out aReply: RawUtf8);
  protected
    procedure DoLoadState(const aState: TDocVariantData); override;
    procedure DoSaveState(var aState: TDocVariantData); override;
    procedure DoTick(aDeltaSeconds: Single); override;
    function DoBuildTickPayload: RawByteString; override;
    procedure DoAddJoinState(var aState: TDocVariantData); override;
    procedure DoClientLeft(aConnectionID: THttpServerConnectionID); override;
    function DoReportInfo: RawUtf8; override;
    // commands: control, release, input
    function DoHandleCommand(aConnectionID: THttpServerConnectionID;
      const aCmd: RawUtf8; const aDoc: TDocVariantData;
      out aReply: RawUtf8): boolean; override;
  public
    class function DefaultHasTick: boolean; override;
    // 1 = TEntityUpdate records (NoMoreZombies.Protocol) + join state
    // with sizeX, sizeY, creatures
    class function PayloadVersion: integer; override;
    constructor Create(const aData: TWorldData; aSendText: TGameSendText); override;
    destructor Destroy; override;

    // creates a new creature with the next free id (in the game),
    // adds it to the list and returns it (thread-safe)
    function SpawnCreature(aIdSpecies: Byte; const aName: RawUtf8 = ''): TCreature;

    // deletes a creature by id (thread-safe); True if found and removed
    function RemoveCreature(aIdCreature: Word): boolean;

    // finds a creature by id (thread-safe)
    function FindCreature(aIdCreature: Word): TCreature;

    function CreatureCount: integer;

    // removes all creatures from the game
    procedure ClearCreatures;
  end;

implementation

{ TCreature }

constructor TCreature.Create(aIdCreature: Word; aIdSpecies: Byte; const aName: RawUtf8);
begin
  inherited Create;
  fIdCreature := aIdCreature;
  fIdSpecies := aIdSpecies;
  if aName = '' then
    fName := 'Creature ' + UInt32ToUtf8(aIdCreature)
  else
    fName := aName;
  fIdInfectStatus := 0;  // healthy by default (see infection_status)
  fControlState := csActive;
  fX := 0;
  fY := 0;
  fZ := 0;
  fHealth := 100;
  fHeading := Random * 2 * Pi;  // independent direction for each creature
  fControlledBy := 0;
  fPrevControlState := csAI;
  fTurn := 0;
  fGait := 0;
end;

procedure TCreature.ToEntityUpdate(out aUpdate: TEntityUpdate);
begin
  // ControlState is not included: it is cold data, sent as a separate
  // JSON event when it actually changes (see note in NoMoreZombies.Protocol.pas)
  aUpdate.EntityId := fIdCreature;
  aUpdate.X := fX;
  aUpdate.Y := fY;
  aUpdate.Z := ZToFixed(fZ);
  aUpdate.Health := fHealth;
  aUpdate.Heading := HeadingToFixed(fHeading);
end;

{ TGameOf_NoMoreZombies }

constructor TGameOf_NoMoreZombies.Create(const aData: TWorldData;
  aSendText: TGameSendText);
begin
  inherited Create(aData, aSendText);
  fCreatures := TObjectList.Create(True);  // owns the objects
  fNextCreatureId := 1;
end;

destructor TGameOf_NoMoreZombies.Destroy;
begin
  fCreatures.Free;
  inherited Destroy;
end;

class function TGameOf_NoMoreZombies.PayloadVersion: integer;
begin
  Result := 1;
end;

class function TGameOf_NoMoreZombies.DefaultHasTick: boolean;
begin
  Result := True;  // real-time simulation
end;

procedure TGameOf_NoMoreZombies.LoadCreature(aIdCreature: Word; aIdSpecies,
  aIdInfectStatus: Byte; aControlState: TControlState; aX, aY: Single;
  aZ: SmallInt; aHealth: Byte; const aName: RawUtf8);
var
  c: TCreature;
begin
  c := TCreature.Create(aIdCreature, aIdSpecies, aName);
  c.IdInfectStatus := aIdInfectStatus;
  c.ControlState := aControlState;
  c.X := aX;
  c.Y := aY;
  c.Z := ZFromFixed(aZ);
  c.Health := aHealth;
  fCreatures.Add(c);

  if aIdCreature >= fNextCreatureId then
    fNextCreatureId := aIdCreature + 1;
end;

procedure TGameOf_NoMoreZombies.ParseCreatures(const Arr: TDocVariantData;
  const AWhere: string);
var
  where: string;
  c: PDocVariantData;
  i: integer;
  idCreature: Word;
  idSpecies, idInfectStatus, health: Byte;
  controlState: TControlState;
  x, y: Single;
  z: SmallInt;
begin
  if not Arr.IsArray then
    raise ENmzData.CreateFmt('%s: creatures must be a JSON array', [AWhere]);
  for i := 0 to Arr.Count - 1 do
  begin
    where := Format('%s[%d]', [AWhere, i]);
    c := Arr._[i];
    if (c = nil) or not c^.IsObject then
      raise ENmzData.CreateFmt('%s: not a JSON object', [where]);
    // one key at a time, in this order: the first invalid one is reported
    idCreature := ReqInt(c^, 'id_creature', 1, High(Word), where);
    idSpecies := ReqInt(c^, 'id_species', 0, High(Byte), where);
    idInfectStatus := ReqInt(c^, 'id_infectstatus', 0, High(Byte), where);
    controlState := TControlState(ReqInt(c^, 'control_state',
      Ord(Low(TControlState)), Ord(High(TControlState)), where));
    x := ReqFloat(c^, 'x', where);
    y := ReqFloat(c^, 'y', where);
    z := ReqInt(c^, 'z', Low(SmallInt), High(SmallInt), where);
    health := ReqInt(c^, 'health', 0, 100, where);
    LoadCreature(idCreature, idSpecies, idInfectStatus, controlState,
      x, y, z, health, OptStr(c^, 'name', ''));
  end;
end;

procedure TGameOf_NoMoreZombies.DoLoadState(const aState: TDocVariantData);
var
  arr: PDocVariantData;
begin
  // without ticks the creatures would never move
  if not HasTick then
    raise ENmzData.Create('has_tick: false is not supported by NoMoreZombies');
  fSizeX := ReqFloat(aState, 'world_size_x', 'state');
  fSizeY := ReqFloat(aState, 'world_size_y', 'state');
  if (fSizeX <= 0) or (fSizeY <= 0) then
    raise ENmzData.Create('state: world_size_x and world_size_y must be > 0');
  if not aState.GetAsDocVariant('creatures', arr) then
    raise ENmzData.Create('state: key "creatures" missing');
  ParseCreatures(arr^, 'creatures');
end;

procedure TGameOf_NoMoreZombies.DoSaveState(var aState: TDocVariantData);
var
  arr: TDocVariantData;
  i: integer;
  c: TCreature;
  state: TControlState;
begin
  arr.InitFast(dvArray);
  for i := 0 to fCreatures.Count - 1 do
  begin
    c := TCreature(fCreatures[i]);
    // a controlled creature is saved with its previous control state:
    // when the game is resumed, nobody controls it
    if c.fControlledBy <> 0 then
      state := c.fPrevControlState
    else
      state := c.ControlState;
    arr.AddItem(_ObjFast([
      'id_creature', c.IdCreature,
      'x', c.X,
      'y', c.Y,
      'health', c.Health,
      'id_species', c.IdSpecies,
      'id_infectstatus', c.IdInfectStatus,
      'control_state', Ord(state),
      'z', ZToFixed(c.Z),
      'name', c.Name]));
  end;
  aState.AddValue('world_size_x', fSizeX);
  aState.AddValue('world_size_y', fSizeY);
  aState.AddValue('creatures', variant(arr));
end;

function TGameOf_NoMoreZombies.Snapshot: TEntityUpdateArray;
var
  i: integer;
begin
  SetLength(Result, fCreatures.Count);
  for i := 0 to fCreatures.Count - 1 do
    TCreature(fCreatures[i]).ToEntityUpdate(Result[i]);
end;

function TGameOf_NoMoreZombies.DoBuildTickPayload: RawByteString;
begin
  Result := BuildSnapshotPayload(Snapshot);
end;

procedure TGameOf_NoMoreZombies.DoAddJoinState(var aState: TDocVariantData);
var
  arr: TDocVariantData;
  i: integer;
  c: TCreature;
begin
  arr.InitFast(dvArray);
  for i := 0 to fCreatures.Count - 1 do
  begin
    c := TCreature(fCreatures[i]);
    arr.AddItem(_ObjFast([
      'id', c.IdCreature,
      'name', c.Name,
      'species', c.IdSpecies,
      'infectStatus', c.IdInfectStatus,
      'controlState', Ord(c.ControlState),
      'x', c.X,
      'y', c.Y,
      'z', c.Z,
      'health', c.Health]));
  end;
  // world bounds (range +-size/2): the viewer uses them to set the scale
  aState.AddValue('sizeX', fSizeX);
  aState.AddValue('sizeY', fSizeY);
  aState.AddValue('creatures', variant(arr));
end;

procedure TGameOf_NoMoreZombies.DoClientLeft(aConnectionID: THttpServerConnectionID);
var
  released: Word;
begin
  // disconnection, join to another game: control must not survive
  released := ReleaseControlLocked(aConnectionID);
  if released <> 0 then
    TNmzLog.Add.Log(sllInfo, 'WS: connection % released creature %', [aConnectionID, released]);
end;

function TGameOf_NoMoreZombies.DoReportInfo: RawUtf8;
begin
  Result := FormatUtf8('creatures=% bounds=+-%x+-%',
    [fCreatures.Count, Round(fSizeX / 2), Round(fSizeY / 2)]);
end;

function TGameOf_NoMoreZombies.SpawnCreature(aIdSpecies: Byte; const aName: RawUtf8): TCreature;
begin
  fLock.Lock;
  try
    Result := TCreature.Create(fNextCreatureId, aIdSpecies, aName);
    Inc(fNextCreatureId);
    fCreatures.Add(Result);
  finally
    fLock.UnLock;
  end;
end;

function TGameOf_NoMoreZombies.RemoveCreature(aIdCreature: Word): boolean;
var
  i: integer;
begin
  fLock.Lock;
  try
    Result := False;
    for i := 0 to fCreatures.Count - 1 do
      if TCreature(fCreatures[i]).IdCreature = aIdCreature then
      begin
        fCreatures.Delete(i);  // frees the object (OwnsObjects=True)
        Result := True;
        Break;
      end;
  finally
    fLock.UnLock;
  end;
end;

function TGameOf_NoMoreZombies.FindCreature(aIdCreature: Word): TCreature;
var
  i: integer;
begin
  fLock.Lock;
  try
    Result := nil;
    for i := 0 to fCreatures.Count - 1 do
      if TCreature(fCreatures[i]).IdCreature = aIdCreature then
      begin
        Result := TCreature(fCreatures[i]);
        Break;
      end;
  finally
    fLock.UnLock;
  end;
end;

function TGameOf_NoMoreZombies.CreatureCount: integer;
begin
  fLock.Lock;
  try
    Result := fCreatures.Count;
  finally
    fLock.UnLock;
  end;
end;

procedure TGameOf_NoMoreZombies.ClearCreatures;
begin
  fLock.Lock;
  try
    fCreatures.Clear;
    fNextCreatureId := 1;
  finally
    fLock.UnLock;
  end;
end;

const
  // meters per second. Human species only, healthy/infected only - not a
  // general matrix for future species (none exist yet). "Run": used today
  // only by the player (gait = 2); the AI always walks.
  SPEED_HUMAN_HEALTHY       = 1.2;
  SPEED_HUMAN_INFECTED      = 0.5;
  SPEED_HUMAN_HEALTHY_RUN   = 3.0;
  SPEED_HUMAN_INFECTED_RUN  = 1.0;
  SPEED_EMERGE_Z            = 0.2;  // rising from underground (Z<0 -> Z=0)
  PLAYER_TURN_SPEED         = Pi;   // rad/s: half a turn per second while turning

procedure TGameOf_NoMoreZombies.DoTick(aDeltaSeconds: Single);
var
  i: integer;
  c: TCreature;
  speed, dist: Single;
  halfX, halfY: Single;
begin
  halfX := fSizeX / 2;
  halfY := fSizeY / 2;

  for i := 0 to fCreatures.Count - 1 do
  begin
    c := TCreature(fCreatures[i]);

    // dormant: completely still, does not even rise
    if c.ControlState = csDormant then
      Continue;

    // underground, both AI and player-controlled creatures rise:
    // movement commands apply only on the surface
    if c.Z < 0 then
    begin
      // underground: rises, X/Y stay still until it emerges
      c.Z := c.Z + SPEED_EMERGE_Z * aDeltaSeconds;
      if c.Z >= 0 then
      begin
        c.Z := 0;
        c.Heading := Random * 2 * Pi;  // new direction when emerging
      end;
      Continue;
    end;

    // csActive (controlled by a player): applies the last input received.
    // A csActive creature without a player (e.g. state=0 in the DB) has
    // input 0/0: it stands still.
    if c.ControlState = csActive then
    begin
      // turn -1 = left = counterclockwise = increasing Heading
      // (same math convention as the viewer, Y pointing up)
      c.Heading := c.Heading - c.fTurn * PLAYER_TURN_SPEED * aDeltaSeconds;
      if c.Heading < 0 then
        c.Heading := c.Heading + 2 * Pi
      else if c.Heading >= 2 * Pi then
        c.Heading := c.Heading - 2 * Pi;

      case c.fGait of
        1: if c.IdInfectStatus <= 1 then
             speed := SPEED_HUMAN_HEALTHY
           else
             speed := SPEED_HUMAN_INFECTED;
        2: if c.IdInfectStatus <= 1 then
             speed := SPEED_HUMAN_HEALTHY_RUN
           else
             speed := SPEED_HUMAN_INFECTED_RUN;
      else
        speed := 0;
      end;

      dist := speed * aDeltaSeconds;
      c.X := c.X + dist * Cos(c.Heading);
      c.Y := c.Y + dist * Sin(c.Heading);

      // at the boundary the player stops against the edge, no reflection:
      // only the player decides the direction
      if c.X > halfX then c.X := halfX
      else if c.X < -halfX then c.X := -halfX;
      if c.Y > halfY then c.Y := halfY
      else if c.Y < -halfY then c.Y := -halfY;
      Continue;
    end;

    // on the surface: wanders. Only Human exists today: id_infectstatus
    // 0 or 1 (healthy/incubation) uses the normal speed, 2 or 3
    // (transition/infected) the zombie one.
    if c.IdInfectStatus <= 1 then
      speed := SPEED_HUMAN_HEALTHY
    else
      speed := SPEED_HUMAN_INFECTED;

    dist := speed * aDeltaSeconds;
    c.X := c.X + dist * Cos(c.Heading);
    c.Y := c.Y + dist * Sin(c.Heading);

    // containment: the position must NEVER exceed the boundary
    // (not an elastic bounce - a limit). The heading changes only on the
    // axis that actually overflowed, reflected as against a wall:
    // dx inverted -> Heading := Pi - Heading; dy inverted ->
    // Heading := -Heading. No new random heading here: that is reserved
    // for emerging from underground.
    if c.X > halfX then
    begin
      c.X := halfX;
      c.Heading := Pi - c.Heading;
    end
    else if c.X < -halfX then
    begin
      c.X := -halfX;
      c.Heading := Pi - c.Heading;
    end;

    if c.Y > halfY then
    begin
      c.Y := halfY;
      c.Heading := -c.Heading;
    end
    else if c.Y < -halfY then
    begin
      c.Y := -halfY;
      c.Heading := -c.Heading;
    end;
  end;
end;

function TGameOf_NoMoreZombies.ReleaseControlLocked(
  aConnectionID: THttpServerConnectionID): Word;
var
  i: integer;
  c: TCreature;
begin
  Result := 0;
  for i := 0 to fCreatures.Count - 1 do
  begin
    c := TCreature(fCreatures[i]);
    if c.fControlledBy = aConnectionID then
    begin
      c.fControlState := c.fPrevControlState;
      c.fControlledBy := 0;
      c.fTurn := 0;
      c.fGait := 0;
      Result := c.IdCreature;
      Exit;  // a client controls at most one creature
    end;
  end;
end;

function TGameOf_NoMoreZombies.TakeControl(aIdCreature: Word;
  aConnectionID: THttpServerConnectionID; out aReason: RawUtf8): boolean;
var
  i: integer;
  c, target: TCreature;
begin
  Result := False;
  aReason := '';
  target := nil;
  for i := 0 to fCreatures.Count - 1 do
  begin
    c := TCreature(fCreatures[i]);
    if c.IdCreature = aIdCreature then
    begin
      target := c;
      Break;
    end;
  end;

  if target = nil then
    aReason := 'creature not found'
  else if target.fControlledBy = aConnectionID then
    Result := True  // already its own: nothing to change
  else if target.fControlledBy <> 0 then
    aReason := 'creature already controlled by another player'
  else if not (target.fControlState in [csAI, csDormant]) then
    aReason := 'creature not controllable (neither AI nor dormant)'
  else
  begin
    ReleaseControlLocked(aConnectionID);
    target.fPrevControlState := target.fControlState;
    target.fControlState := csActive;
    target.fControlledBy := aConnectionID;
    target.fTurn := 0;   // stands still after being taken until an input arrives
    target.fGait := 0;
    Result := True;
  end;
end;

function TGameOf_NoMoreZombies.SetInput(aConnectionID: THttpServerConnectionID;
  aTurn: ShortInt; aGait: Byte): Word;
var
  i: integer;
  c: TCreature;
begin
  Result := 0;
  for i := 0 to fCreatures.Count - 1 do
  begin
    c := TCreature(fCreatures[i]);
    if c.fControlledBy = aConnectionID then
    begin
      c.fTurn := aTurn;
      c.fGait := aGait;
      Result := c.IdCreature;
      Exit;
    end;
  end;
end;

function TGameOf_NoMoreZombies.DoHandleCommand(aConnectionID: THttpServerConnectionID;
  const aCmd: RawUtf8; const aDoc: TDocVariantData; out aReply: RawUtf8): boolean;
begin
  aReply := '';
  Result := True;
  if aCmd = 'control' then
    CmdControl(aConnectionID, aDoc, aReply)
  else if aCmd = 'release' then
    CmdRelease(aConnectionID, aReply)
  else if aCmd = 'input' then
    CmdInput(aConnectionID, aDoc, aReply)
  else
    Result := False;
end;

// {"cmd":"control","id":N} - takes control of creature N
procedure TGameOf_NoMoreZombies.CmdControl(aConnectionID: THttpServerConnectionID;
  const aDoc: TDocVariantData; out aReply: RawUtf8);
var
  id: integer;
  reason: RawUtf8;
begin
  // client data: if "id" is missing or not an integer it becomes 0
  // (refused below) instead of raising a conversion error
  if not VariantToInteger(aDoc.GetValueOrDefault('id', 0), id) then
    id := 0;
  if (id <= 0) or (id > High(Word)) then
    reason := 'invalid creature id'
  else if TakeControl(id, aConnectionID, reason) then
  begin
    aReply := JsonEncode(['event', 'control', 'ok', true, 'id', id]);
    TNmzLog.Add.Log(sllInfo, 'WS: connection % controls creature % in game %',
      [aConnectionID, id, IdGame]);
    Exit;
  end;

  aReply := JsonEncode(['event', 'control', 'ok', false, 'id', id, 'reason', reason]);
  TNmzLog.Add.Log(sllInfo, 'WS: control refused (connID=%, creature %): %',
    [aConnectionID, id, reason]);
end;

// {"cmd":"release"} - releases the controlled creature
procedure TGameOf_NoMoreZombies.CmdRelease(aConnectionID: THttpServerConnectionID;
  out aReply: RawUtf8);
var
  released: Word;
begin
  released := ReleaseControlLocked(aConnectionID);
  // reply even if nothing was controlled: the client goes back to "free" anyway
  aReply := JsonEncode(['event', 'release', 'id', released]);
  if released <> 0 then
    TNmzLog.Add.Log(sllInfo, 'WS: connection % released creature %', [aConnectionID, released]);
end;

// {"cmd":"input","turn":-1|0|1,"gait":0|1|2} - held state of the controls,
// sent by the client only when it changes. No reply if accepted (the effect
// shows in the binary frames); a reply only when refused.
procedure TGameOf_NoMoreZombies.CmdInput(aConnectionID: THttpServerConnectionID;
  const aDoc: TDocVariantData; out aReply: RawUtf8);
var
  turn, gait: integer;
  reason: RawUtf8;
begin
  aReply := '';
  reason := '';
  // client data: integers within the allowed ranges, otherwise refused
  if not VariantToInteger(aDoc.GetValueOrDefault('turn', 0), turn) or
     (turn < -1) or (turn > 1) then
    reason := 'turn must be -1, 0 or 1'
  else if not VariantToInteger(aDoc.GetValueOrDefault('gait', 0), gait) or
     (gait < 0) or (gait > 2) then
    reason := 'gait must be 0, 1 or 2'
  else if SetInput(aConnectionID, turn, gait) = 0 then
    reason := 'no creature under your control';

  if reason <> '' then
    aReply := JsonEncode(['event', 'input', 'ok', false, 'reason', reason]);
end;

initialization
  RegisterWorldKind('NoMoreZombies', TGameOf_NoMoreZombies);

end.
