{ This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

  Copyright (c) 2026 Basso Marcello (aka nomorelogic)
  https://github.com/nomorelogic/NoMoreWorlds }

unit NmWorlds.World;

{$mode objfpc}{$H+}
{$I NmWorlds.inc}

interface

uses
  SysUtils,
  Contnrs,
  mormot.core.base,
  mormot.core.text,
  mormot.core.os,
  mormot.core.log,
  mormot.core.variants,
  mormot.db.sql,
  mormot.net.http,
  mormot.net.ws.core,
  mormot.net.ws.server,
  NmWorlds.Db,
  NmWorlds.ServerUtils,
  NmWorlds.Log,
  NoMoreZombies.Protocol;

const
  NMZ_DATASTORETYPE_FS = 'fs';
  NMZ_DATASTORETYPE_PG = 'db';

type

  // -----------------------------------------------------------------
  // INFO SECTION
  // -----------------------------------------------------------------
  // in this unit you can find 3 sections:
  // - stored data section (initial worlds and game snapshots)
  // - RAM runtime section
  // - persistence section (both Fs and Db)


  // -----------------------------------------------------------------
  // stored data section (initial worlds and game snapshots)
  // -----------------------------------------------------------------


  { TCreatureData / TWorldData
    Custom types used to represent creatures and world as stored in files.
    Initial worlds (immutable "resources" folder) and snapshots ("data"
    folder) share same record structures.
    Diff:
    - initial world has: elapsed time = 0, IdGame = 0

    TWorldManager.RegisterWorld uses these custom types to build games in RAM.
    }
  TCreatureData = record
    IdCreature: Word;
    IdSpecies: Byte;
    IdInfectStatus: Byte;
    ControlState: TControlState;
    X, Y: Single;
    Z: SmallInt;            // fixed point, as in files (see ZFromFixed)
    Health: Byte;
    Name: RawUtf8;
  end;
  TCreatureDataDynArray = array of TCreatureData;

  TWorldData = record
    IdWorld: Cardinal;      // source initial world
    IdGame: Cardinal;       // 0 = initial world, not a game yet
    Description: RawUtf8;
    Status: Integer;        // 1 = enabled (used by --new all)
    SizeX, SizeY: Single;
    Day: Integer;
    StartedAt: RawUtf8;     // 'hh:mm'
    TimeScale: Double;      // game seconds per real second
    ElapsedTime: Double;    // real seconds elapsed in the game
    Creatures: TCreatureDataDynArray;
  end;
  TWorldDataDynArray = array of TWorldData;

  // -----------------------------------------------------------------
  // RAM runtime section
  // -----------------------------------------------------------------

  TWorldPersistence_Abstract = class;  // forward: declared in the persistence section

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

  { TWorld
    a world in RAM.
    Two separate locks:
    - fLock protects the creatures (used by simulation ticks: frequent and
      possibly long)
    - fClientsLock protects the observers (used by connect/disconnect/join:
      less frequent)
    so a client never waits for the end of a simulation tick.
  }
  TWorld = class
  private
    fIdWorld: Cardinal;
    fIdGame: Cardinal;        // 0 = initial world, not a game
    fDescription: RawUtf8;
    fStatus: Integer;         // read from initial world, saved in snapshot

    // game time = day/started_at + elapsed * time_scale
    fDay: Integer;
    fStartedAt: RawUtf8;
    fTimeScale: Double;
    fElapsedTime: Double;     // real seconds elapsed in the game (incremented by Tick)
    fSizeX, fSizeY: Single;   // world size: bounds are symmetric, +-size/2
    fCreatures: TObjectList;  // TCreature list (OwnsObjects=True)
    fNextCreatureId: Word;
    fLock: TOSLock;
    fClients: THttpServerConnectionIDDynArray;
    fClientsLock: TOSLock;
  public
    constructor Create(AIdWorld: Cardinal; const ADescription: RawUtf8;
      ASizeX, ASizeY: Single; AIdGame: Cardinal = 0);
    destructor Destroy; override;

    // creates a new creature with the next free id (in the world),
    // adds it to the list and returns it (thread-safe)
    function SpawnCreature(aIdSpecies: Byte; const aName: RawUtf8 = ''): TCreature;

    // deletes a creature by id (thread-safe); True if found and removed
    function RemoveCreature(aIdCreature: Word): boolean;

    // finds a creature by id (thread-safe)
    function FindCreature(aIdCreature: Word): TCreature;

    // thread-safe copy for the high frequency client update,
    // ready to serialize and broadcast
    // rename?: maybe the "Snapshot" name for clients update conflicts with Snapshot on Fs/Db?
    function Snapshot: TEntityUpdateArray;

    // one simulation step for all creatures
    // aDeltaSeconds: real time elapsed since the last tick
    // (Sleep(50) cannot guarantee 50ms exactly)
    procedure Tick(aDeltaSeconds: Single);

    function CreatureCount: integer;

    // removes all creatures from the world
    procedure ClearCreatures;

    // inserts a fully formed creature (as read from storage: initial
    // world, snapshot or DB), bypassing SpawnCreature's id assignment.
    // Updates fNextCreatureId if needed, so a later SpawnCreature does
    // not collide with a loaded id.
    procedure LoadCreature(aIdCreature: Word; aIdSpecies, aIdInfectStatus: Byte;
      aControlState: TControlState; aX, aY: Single; aZ: SmallInt; aHealth: Byte;
      const aName: RawUtf8);

    // adds an observer client (no duplicates)
    // Uses fClientsLock.
    procedure AddClient(aConnectionID: THttpServerConnectionID);

    // removes an observer client by ConnectionID; True if it was there
    function RemoveClient(aConnectionID: THttpServerConnectionID): boolean;

    // thread-safe copy of the current clients (ready for WebSocketBroadcast)
    function ClientsSnapshot: THttpServerConnectionIDDynArray;

    // True if the connection is an observer of this world
    function HasClient(aConnectionID: THttpServerConnectionID): boolean;

    // joins a connection to a creature (only if csAI or csDormant and doesn't have controllers)
    // 1 creature controlled per client
    function TakeControl(aIdCreature: Word; aConnectionID: THttpServerConnectionID;
      out aReason: RawUtf8): boolean;

    // releases the creature controlled by a connection
    // and restores its previous control state
    function ReleaseControl(aConnectionID: THttpServerConnectionID): Word;

    // sets turn and gait of the creature controlled by a connection
    function SetInput(aConnectionID: THttpServerConnectionID;
      aTurn: ShortInt; aGait: Byte): Word;

    // full JSON image of the creatures,
    // sent on join with the whole creature data
    function BuildJoinSnapshotJson: RawUtf8;

    // sets the game data not related to creatures
    procedure SetGameInfo(AStatus, ADay: Integer; const AStartedAt: RawUtf8;
      ATimeScale, AElapsedTime: Double);

    // thread-safe copy of the game, ready to be saved as a snapshot.
    // Controlled creatures are saved with their previous control state:
    // when the game is resumed, nobody controls them
    function ExtractData: TWorldData;

    property IdWorld: Cardinal read fIdWorld;
    property IdGame: Cardinal read fIdGame;
    // real seconds elapsed in the game
    property ElapsedTime: Double read fElapsedTime;
    property Description: RawUtf8 read fDescription;
  end;


  { TWorldManager
    manager of all the games hosted by this server (registry of TWorld).
    Uses its own lock.
    Holds the WebSocket server reference.
  }
  TWorldManager = class
  private
    fWsServer: TWebSocketServer;
    fWorlds: TObjectList;  // list of all TWorld instances (OwnsObjects=True)
    fLock: TOSLock;
    fLastTickTicks: QWord;  // time of the last tick (GetTickCount64)
    fPersist: TWorldPersistence_Abstract;

    // builds a TWorld instance from persistence data (Fs/Db) and
    // registers it in RAM (AttachWorld + LoadCreature for all creatures)
    function RegisterWorld(const AData: TWorldData): TWorld;

    // new game from initial world data:
    // -- gets a new id_game
    // -- registers the game in RAM
    // -- nil if failed
    function StartGame(var AData: TWorldData): TWorld;

    // returns the index of game AIdGame (-1 if not found).
    // To be called with fLock held
    function IndexOfGameLocked(AIdGame: Cardinal): integer;

    // notifies the game's clients: {"event":AEvent,"game":N}
    procedure NotifyGameClients(AWorld: TWorld; const AEvent: RawUtf8);
  public
    // constructor Create(aDb: TNmDatabase; aWsServer: TWebSocketServer);
    constructor Create(AWsServer: TWebSocketServer);
    destructor Destroy; override;

    // CreateWorld: creates a new initial world in data storage (not in RAM:
    //   in RAM there are only games). Returns the new id_world, 0 if not
    //   supported (file system: resources are read-only) or failed.
    function CreateWorld(const ADescription: RawUtf8): Cardinal;

    // CreateGame: new game from the initial world AIdWorld (--new <id_world>):
    //   new id_game from data storage, then registered into RAM.
    //   Returns the TWorld instance, nil if the world is not found or failed.
    function CreateGame(AIdWorld: Cardinal): TWorld;

    // adds to the RAM registry a new, empty TWorld for a game whose data
    // already exist in storage. Unlike CreateWorld it creates nothing in
    // storage. Used by RegisterWorld, which then fills in the creatures.
    function AttachWorld(AIdWorld: Cardinal; const ADescription: RawUtf8; ASizeX, ASizeY: Single;
      AIdGame: Cardinal = 0): TWorld;

    // DropWorld: not supported on file system (resources are read-only)
    function DropWorld(AIdWorld: Cardinal): boolean;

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

    function FindWorld(AIdWorld: Cardinal): TWorld;

    // the game AIdGame in RAM, nil if not found (used by the join)
    function FindGame(AIdGame: Cardinal): TWorld;

    function WorldCount: integer;

    // id_game of the games in RAM (a copy, thread-safe)
    function GameIds: TCardinalDynArray;

    // readable list of the games in RAM, one line per game
    // (for the debug console)
    function GamesReport: RawUtf8;

    // LoadWorld: RAM holds only games, so "loading a world" means
    //   starting a new game from it: same as CreateGame.
    //   (may be removed)
    // LoadGame: resumes game AValue (--resume <id_game>)
    procedure LoadWorld(const AValue: Cardinal);
    procedure LoadGame(const AValue: Cardinal);

    // to be called once at server startup:
    // LoadActiveWorlds: a new game for each enabled initial world
    //   (status = 1) - parameter --new all, or no parameter
    // LoadActiveGames: resumes all saved games - --resume all
    procedure LoadActiveWorlds;
    procedure LoadActiveGames;

    // removes a client from whatever world contains it (a client is in one
    // world at a time, but from outside - e.g. on disconnection - it is not
    // known which, so the registry is scanned until it is found).
    // True if it was in a world and has been removed.
    // Also releases the creature controlled by the client, if any
    // (disconnection or new join: in both cases control must not survive).
    function RemoveClientFromAllWorlds(aConnectionID: THttpServerConnectionID): boolean;

    // the world the connection is observing, nil if none
    function FindClientWorld(aConnectionID: THttpServerConnectionID): TWorld;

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
    // instead of risking working on a TWorld freed in mid-iteration.
    procedure TickAll;
  end;


  // -----------------------------------------------------------------
  // persistence section (both Fs and Db)
  // -----------------------------------------------------------------


  { TWorldPersistence_Abstract
    abstract class for world and game persistence
  }
  TWorldPersistence_Abstract = class
    type
       TWorldType = (wtWorld, wtGame);
  public
    // DoLoadWorlds: loads initial worlds or game snapshots
    // callers  : TWorldManager.LoadActiveWorlds / LoadActiveGames
    //            (at server startup); (future) on demand by client
    // note     : if AIds = [], loads all initial worlds (only the enabled
    //            ones, status = 1) or all game snapshots
    // returns  : the loaded data; the caller builds the TWorld instances
    function DoLoadWorlds(const AWorldType: TWorldType; const AIds: TCardinalDynArray): TWorldDataDynArray; virtual; abstract;

    // DoLoadWorldById: loads a single initial world or game snapshot
    //   wtWorld: called by TWorldManager.CreateGame
    //   wtGame : called by TWorldManager.LoadGame
    // returns  : False if not found (AData is then empty)
    function DoLoadWorldById(const AWorldType: TWorldType; AId: Cardinal; out AData: TWorldData): boolean; virtual; abstract;

    // DoCreateWorld: reserves a new id in data storage
    //   wtWorld: new initial world (not supported on file system:
    //            resources are read-only)
    //   wtGame : next id_game from the perpetual counter
    // returns  : the new id, 0 if not supported or failed
    function DoCreateWorld(const AWorldType: TWorldType; const ADescription: RawUtf8): Cardinal; virtual; abstract;

    // DoDropWorldById: removes a world/game from data storage
    // returns  : True if it existed and has been removed
    function DoDropWorldById(const AWorldType: TWorldType; AId: Cardinal): boolean; virtual; abstract;

    // DoSaveWorld: writes a world/game to data storage
    //   wtGame : the game snapshot (one per game, overwritten)
    //   wtWorld: initial world (not supported on file system)
    // returns  : True if saved
    function DoSaveWorld(const AWorldType: TWorldType; const AData: TWorldData): boolean; virtual; abstract;

  end;

   { TWorldPersistenceOnFs
     world persistence on file system
   }
   TWorldPersistenceOnFs = class(TWorldPersistence_Abstract)
   private
      // resources/world_NNNN.json (4-digit id_world): one file per initial
      // world, with its creatures under the "creatures" key
      function TemplateFileName(AIdWorld: Cardinal): string;
      // reads an initial world; False if missing or invalid (with a message)
      function LoadTemplate(AIdWorld: Cardinal; out AData: TWorldData): boolean;
      // AIds = []: all world_*.json files in resources. AOnlyEnabled: only
      // those with status = 1. An invalid world is skipped with a message,
      // the others are loaded anyway.
      function LoadTemplates(const AIds: TCardinalDynArray; AOnlyEnabled: boolean): TWorldDataDynArray;
      // data/game_NNNNNN.json (6-digit id_game)
      function GameFileName(AIdGame: Cardinal): string;
      // reads a game snapshot; False if missing or invalid (with a message
      // if the file is invalid)
      function LoadSnapshot(AIdGame: Cardinal; out AData: TWorldData): boolean;
      // AIds = []: all game snapshots in data
      function LoadSnapshots(const AIds: TCardinalDynArray): TWorldDataDynArray;
      // next id_game from the perpetual counter NmzDataDir/next_game_id;
      // 0 if the counter cannot be read or written
      function NextGameId: Cardinal;
   public
      function DoLoadWorlds(const AWorldType: TWorldType; const AIds: TCardinalDynArray): TWorldDataDynArray; override;

      function DoLoadWorldById(const AWorldType: TWorldType; AId: Cardinal; out AData: TWorldData): boolean; override;

      function DoCreateWorld(const AWorldType: TWorldType; const ADescription: RawUtf8): Cardinal; override;

      function DoDropWorldById(const AWorldType: TWorldType; AId: Cardinal): boolean; override;

      function DoSaveWorld(const AWorldType: TWorldType; const AData: TWorldData): boolean; override;
   end;

   { TWorldPersistenceOnPg
     world persistence on a PostgreSQL database
   }
   TWorldPersistenceOnPg = class(TWorldPersistence_Abstract)
   private
      fDb: TNmDatabase;
   public
      constructor Create;
   public
      function DoLoadWorlds(const AWorldType: TWorldType; const AIds: TCardinalDynArray): TWorldDataDynArray; override;

      function DoLoadWorldById(const AWorldType: TWorldType; AId: Cardinal; out AData: TWorldData): boolean; override;

      function DoCreateWorld(const AWorldType: TWorldType; const ADescription: RawUtf8): Cardinal; override;

      function DoDropWorldById(const AWorldType: TWorldType; AId: Cardinal): boolean; override;

      function DoSaveWorld(const AWorldType: TWorldType; const AData: TWorldData): boolean; override;
   public
      property Database: TNmDatabase read fDb write fDb;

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

{ TWorld }

constructor TWorld.Create(AIdWorld: Cardinal; const ADescription: RawUtf8;
  ASizeX, ASizeY: Single; AIdGame: Cardinal);
begin
  inherited Create;
  fIdWorld := aIdWorld;
  fIdGame := AIdGame;
  fDescription := aDescription;
  fSizeX := aSizeX;
  fSizeY := aSizeY;
  fCreatures := TObjectList.Create(True);  // owns the objects
  fNextCreatureId := 1;
  fLock.Init;
  fClientsLock.Init;
end;

destructor TWorld.Destroy;
begin
  fClientsLock.Done;
  fLock.Done;
  fCreatures.Free;
  inherited Destroy;
end;

function TWorld.SpawnCreature(aIdSpecies: Byte; const aName: RawUtf8): TCreature;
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

function TWorld.RemoveCreature(aIdCreature: Word): boolean;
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

function TWorld.FindCreature(aIdCreature: Word): TCreature;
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

function TWorld.Snapshot: TEntityUpdateArray;
var
  i: integer;
begin
  fLock.Lock;
  try
    SetLength(Result, fCreatures.Count);
    for i := 0 to fCreatures.Count - 1 do
      TCreature(fCreatures[i]).ToEntityUpdate(Result[i]);
  finally
    fLock.UnLock;
  end;
end;

function TWorld.CreatureCount: integer;
begin
  fLock.Lock;
  try
    Result := fCreatures.Count;
  finally
    fLock.UnLock;
  end;
end;

procedure TWorld.ClearCreatures;
begin
  fLock.Lock;
  try
    fCreatures.Clear;
    fNextCreatureId := 1;
  finally
    fLock.UnLock;
  end;
end;

procedure TWorld.LoadCreature(aIdCreature: Word; aIdSpecies, aIdInfectStatus: Byte;
  aControlState: TControlState; aX, aY: Single; aZ: SmallInt; aHealth: Byte;
  const aName: RawUtf8);
var
  c: TCreature;
begin
  fLock.Lock;
  try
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

procedure TWorld.Tick(aDeltaSeconds: Single);
var
  i: integer;
  c: TCreature;
  speed, dist: Single;
  halfX, halfY: Single;
begin
  halfX := fSizeX / 2;
  halfY := fSizeY / 2;

  fLock.Lock;
  try
    fElapsedTime := fElapsedTime + aDeltaSeconds;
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
  finally
    fLock.UnLock;
  end;
end;

procedure TWorld.AddClient(aConnectionID: THttpServerConnectionID);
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
end;

function TWorld.RemoveClient(aConnectionID: THttpServerConnectionID): boolean;
var
  i, last: integer;
begin
  fClientsLock.Lock;
  try
    Result := False;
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
end;

function TWorld.ClientsSnapshot: THttpServerConnectionIDDynArray;
begin
  fClientsLock.Lock;
  try
    Result := Copy(fClients);  // a copy, not the same array
  finally
    fClientsLock.UnLock;
  end;
end;

function TWorld.HasClient(aConnectionID: THttpServerConnectionID): boolean;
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

// called with fLock already held: releases the connection's creature
function ReleaseControlLocked(aCreatures: TObjectList;
  aConnectionID: THttpServerConnectionID): Word;
var
  i: integer;
  c: TCreature;
begin
  Result := 0;
  for i := 0 to aCreatures.Count - 1 do
  begin
    c := TCreature(aCreatures[i]);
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

function TWorld.TakeControl(aIdCreature: Word;
  aConnectionID: THttpServerConnectionID; out aReason: RawUtf8): boolean;
var
  i: integer;
  c, target: TCreature;
begin
  Result := False;
  aReason := '';
  fLock.Lock;
  try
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
      ReleaseControlLocked(fCreatures, aConnectionID);
      target.fPrevControlState := target.fControlState;
      target.fControlState := csActive;
      target.fControlledBy := aConnectionID;
      target.fTurn := 0;   // stands still after being taken until an input arrives
      target.fGait := 0;
      Result := True;
    end;
  finally
    fLock.UnLock;
  end;
end;

function TWorld.ReleaseControl(aConnectionID: THttpServerConnectionID): Word;
begin
  fLock.Lock;
  try
    Result := ReleaseControlLocked(fCreatures, aConnectionID);
  finally
    fLock.UnLock;
  end;
end;

function TWorld.SetInput(aConnectionID: THttpServerConnectionID;
  aTurn: ShortInt; aGait: Byte): Word;
var
  i: integer;
  c: TCreature;
begin
  Result := 0;
  fLock.Lock;
  try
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
  finally
    fLock.UnLock;
  end;
end;

function TWorld.BuildJoinSnapshotJson: RawUtf8;
var
  doc, arr: TDocVariantData;
  i: integer;
  c: TCreature;
begin
  arr.InitFast(dvArray);
  fLock.Lock;
  try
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
  finally
    fLock.UnLock;
  end;

  doc.InitFast(dvObject);
  doc.AddValue('game', fIdGame);
  doc.AddValue('world', fIdWorld);  // the initial world the game comes from
  // world bounds (range +-size/2): the viewer uses them to set the scale
  doc.AddValue('sizeX', fSizeX);
  doc.AddValue('sizeY', fSizeY);
  doc.AddValue('creatures', variant(arr));
  Result := doc.ToJson;
end;

procedure TWorld.SetGameInfo(AStatus, ADay: Integer; const AStartedAt: RawUtf8;
  ATimeScale, AElapsedTime: Double);
begin
  fLock.Lock;
  try
    fStatus := AStatus;
    fDay := ADay;
    fStartedAt := AStartedAt;
    fTimeScale := ATimeScale;
    fElapsedTime := AElapsedTime;
  finally
    fLock.UnLock;
  end;
end;

function TWorld.ExtractData: TWorldData;
var
  i: integer;
  c: TCreature;
  pc: ^TCreatureData;
begin
  Result := Default(TWorldData);
  fLock.Lock;
  try
    Result.IdWorld := fIdWorld;
    Result.IdGame := fIdGame;
    Result.Description := fDescription;
    Result.Status := fStatus;
    Result.SizeX := fSizeX;
    Result.SizeY := fSizeY;
    Result.Day := fDay;
    Result.StartedAt := fStartedAt;
    Result.TimeScale := fTimeScale;
    Result.ElapsedTime := fElapsedTime;
    SetLength(Result.Creatures, fCreatures.Count);
    for i := 0 to fCreatures.Count - 1 do
    begin
      c := TCreature(fCreatures[i]);
      pc := @Result.Creatures[i];
      pc^.IdCreature := c.IdCreature;
      pc^.IdSpecies := c.IdSpecies;
      pc^.IdInfectStatus := c.IdInfectStatus;
      if c.fControlledBy <> 0 then
        pc^.ControlState := c.fPrevControlState
      else
        pc^.ControlState := c.ControlState;
      pc^.X := c.X;
      pc^.Y := c.Y;
      pc^.Z := ZToFixed(c.Z);
      pc^.Health := c.Health;
      pc^.Name := c.Name;
    end;
  finally
    fLock.UnLock;
  end;
end;

{ JSON file reading }

type
  ENmzData = class(Exception);

// required integer key, in the range ALo..AHi
function ReqInt(const ADoc: TDocVariantData; const AName: RawUtf8;
  ALo, AHi: Int64; const AWhere: string): Int64;
begin
  if not ADoc.GetAsInt64(AName, Result) then
    raise ENmzData.CreateFmt('%s: key "%s" missing or not an integer', [AWhere, AName]);
  if (Result < ALo) or (Result > AHi) then
    raise ENmzData.CreateFmt('%s: "%s" = %d out of range %d..%d',
      [AWhere, AName, Result, ALo, AHi]);
end;

// required numeric key (integers allowed)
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

function IdInList(AId: Cardinal; const AIds: TCardinalDynArray): boolean;
var
  i: integer;
begin
  Result := False;
  for i := 0 to High(AIds) do
    if AIds[i] = AId then
      Exit(True);
end;

// safe write: first to .tmp, then rename (atomic on Linux), so the file
// is never left half written
function SaveFileAtomic(const AFileName: string; const AContent: RawByteString): boolean;
var
  tmp: string;
begin
  tmp := AFileName + '.tmp';
  Result := FileFromString(AContent, tmp, True);
  if not Result then
  begin
    TNmzLog.Add.Log(sllError, 'Fs: cannot write %', [tmp]);
    Exit;
  end;
  {$ifdef MSWINDOWS}
  DeleteFile(AFileName);   // on Windows rename does not overwrite (not atomic)
  {$endif}
  Result := RenameFile(tmp, AFileName);
  if not Result then
    TNmzLog.Add.Log(sllError, 'Fs: cannot rename % to %', [tmp, AFileName]);
end;

// world fields, shared by initial worlds and snapshots (same structure)
procedure ParseWorldHeader(const W: TDocVariantData; const AWhere: string;
  var AData: TWorldData);
begin
  AData.IdWorld := ReqInt(W, 'id_world', 1, High(Cardinal), AWhere);
  AData.Status := ReqInt(W, 'status', Low(Integer), High(Integer), AWhere);
  AData.Description := OptStr(W, 'description', '');
  AData.SizeX := ReqFloat(W, 'world_size_x', AWhere);
  AData.SizeY := ReqFloat(W, 'world_size_y', AWhere);
  if (AData.SizeX <= 0) or (AData.SizeY <= 0) then
    raise ENmzData.CreateFmt('%s: world_size_x and world_size_y must be > 0', [AWhere]);
  AData.Day := OptInt(W, 'day', 1);
  AData.StartedAt := OptStr(W, 'started_at', '08:00');
  AData.TimeScale := OptFloat(W, 'time_scale', 1);
  AData.ElapsedTime := OptFloat(W, 'elapsed_time', 0);
end;

// creatures: the "creatures" key of initial worlds and snapshots
procedure ParseCreatures(const Arr: TDocVariantData; const AWhere: string;
  var AData: TWorldData);
var
  where: string;
  c: PDocVariantData;
  pc: ^TCreatureData;
  i: integer;
begin
  if not Arr.IsArray then
    raise ENmzData.CreateFmt('%s: creatures must be a JSON array', [AWhere]);
  SetLength(AData.Creatures, Arr.Count);
  for i := 0 to Arr.Count - 1 do
  begin
    where := Format('%s[%d]', [AWhere, i]);
    c := Arr._[i];
    if (c = nil) or not c^.IsObject then
      raise ENmzData.CreateFmt('%s: not a JSON object', [where]);
    pc := @AData.Creatures[i];
    pc^.IdCreature := ReqInt(c^, 'id_creature', 1, High(Word), where);
    pc^.IdSpecies := ReqInt(c^, 'id_species', 0, High(Byte), where);
    pc^.IdInfectStatus := ReqInt(c^, 'id_infectstatus', 0, High(Byte), where);
    pc^.ControlState := TControlState(ReqInt(c^, 'control_state',
      Ord(Low(TControlState)), Ord(High(TControlState)), where));
    pc^.X := ReqFloat(c^, 'x', where);
    pc^.Y := ReqFloat(c^, 'y', where);
    pc^.Z := ReqInt(c^, 'z', Low(SmallInt), High(SmallInt), where);
    pc^.Health := ReqInt(c^, 'health', 0, 100, where);
    pc^.Name := OptStr(c^, 'name', '');
  end;
end;

// reads a world file, initial world or snapshot (same structure): world
// fields, id_game if present (0 otherwise) and creatures. Raises ENmzData if
// the file is invalid.
procedure ReadWorldFile(const AFileName: string; out AData: TWorldData);
var
  doc: TDocVariantData;
  arr: PDocVariantData;
  idGame: Int64;
begin
  AData := Default(TWorldData);
  if not doc.InitJsonFromFile(AFileName, JSON_FAST) or not doc.IsObject then
    raise ENmzData.CreateFmt('invalid file (must be a JSON object): %s', [AFileName]);
  // optional id_game (missing in initial worlds): range check on the
  // Int64 value, before storing it in the Cardinal
  idGame := OptInt(doc, 'id_game', 0);
  if (idGame < 0) or (idGame > High(Cardinal)) then
    raise ENmzData.CreateFmt('%s: id_game out of range', [AFileName]);
  AData.IdGame := idGame;
  ParseWorldHeader(doc, AFileName, AData);
  if not doc.GetAsDocVariant('creatures', arr) then
    raise ENmzData.CreateFmt('%s: key "creatures" missing', [AFileName]);
  ParseCreatures(arr^, AFileName + ':creatures', AData);
end;

// ids taken from the <APrefix>NNNN.json file names in ADir; files with an
// invalid name are reported and ignored
function FileIds(const ADir, APrefix: string): TCardinalDynArray;
var
  sr: TSearchRec;
  name, s: string;
  id: Int64;
  n: integer;
begin
  Result := nil;
  n := 0;

  // this is ok on posix os but fails on windows (concatenation with different codepages)
  // if FindFirst(ADir + APrefix + '*.json', faAnyFile and not faDirectory, sr) = 0 then
  s:=ADir + APrefix + '*.json';
  if FindFirst(s, faAnyFile and not faDirectory, sr) = 0 then
  try
    repeat
      name := sr.Name;
      if TryStrToInt64(Copy(name, Length(APrefix) + 1,
           Length(name) - Length(APrefix) - Length('.json')), id) and
         (id >= 1) and (id <= High(Cardinal)) then
      begin
        SetLength(Result, n + 1);
        Result[n] := id;
        Inc(n);
      end
      else
        TNmzLog.Add.Log(sllWarning, 'Fs: file ignored, invalid name: %%', [ADir, name]);
    until FindNext(sr) <> 0;
  finally
    FindClose(sr);
  end;
end;

// snapshot in a single file: the world fields with the same keys as the
// initial world, plus id_game and the creatures under the "creatures" key
function BuildGameJson(const AData: TWorldData): RawUtf8;
var
  doc, arr: TDocVariantData;
  i: integer;
begin
  arr.InitFast(dvArray);
  for i := 0 to High(AData.Creatures) do
    with AData.Creatures[i] do
      arr.AddItem(_ObjFast([
        'id_creature', IdCreature,
        'x', X,
        'y', Y,
        'health', Health,
        'id_species', IdSpecies,
        'id_infectstatus', IdInfectStatus,
        'control_state', Ord(ControlState),
        'z', Z,
        'name', Name]));

  doc.InitFast(dvObject);
  doc.AddValue('id_game', AData.IdGame);
  doc.AddValue('id_world', AData.IdWorld);
  doc.AddValue('description', AData.Description);
  doc.AddValue('status', AData.Status);
  doc.AddValue('world_size_x', AData.SizeX);
  doc.AddValue('world_size_y', AData.SizeY);
  doc.AddValue('day', AData.Day);
  doc.AddValue('started_at', AData.StartedAt);
  doc.AddValue('time_scale', AData.TimeScale);
  doc.AddValue('elapsed_time', AData.ElapsedTime);
  doc.AddValue('creatures', variant(arr));
  Result := doc.ToJson('', '', jsonHumanReadable);
end;

{ TWorldPersistenceOnFs }

function TWorldPersistenceOnFs.TemplateFileName(AIdWorld: Cardinal): string;
begin
  Result := NmzConfig.ResDir + Format('world_%.4d.json', [AIdWorld]);
end;

function TWorldPersistenceOnFs.LoadTemplate(AIdWorld: Cardinal;
  out AData: TWorldData): boolean;
var
  fn: string;
begin
  AData := Default(TWorldData);
  Result := False;
  fn := TemplateFileName(AIdWorld);
  if not FileExists(fn) then
    Exit;
  try
    ReadWorldFile(fn, AData);
    if AData.IdWorld <> AIdWorld then
      raise ENmzData.CreateFmt('%s: id_world = %d does not match the file name',
        [fn, AData.IdWorld]);
    AData.IdGame := 0;  // initial world: not a game yet
    Result := True;
  except
    on E: Exception do
    begin
      AData := Default(TWorldData);
      TNmzLog.Add.Log(sllWarning, 'Fs: world discarded - %', [E.Message]);
    end;
  end;
end;

function TWorldPersistenceOnFs.LoadTemplates(const AIds: TCardinalDynArray;
  AOnlyEnabled: boolean): TWorldDataDynArray;
var
  ids: TCardinalDynArray;
  data: TWorldData;
  i, n: integer;
begin
  Result := nil;
  ids := AIds;
  if Length(ids) = 0 then
    ids := FileIds(NmzConfig.ResDir, 'world_');
  n := 0;
  for i := 0 to High(ids) do
    if LoadTemplate(ids[i], data) and (not AOnlyEnabled or (data.Status = 1)) then
    begin
      SetLength(Result, n + 1);
      Result[n] := data;
      Inc(n);
    end;
end;

function TWorldPersistenceOnFs.GameFileName(AIdGame: Cardinal): string;
begin
  Result := NmzConfig.DataDir + Format('game_%.6d.json', [AIdGame]);
end;

function TWorldPersistenceOnFs.LoadSnapshot(AIdGame: Cardinal;
  out AData: TWorldData): boolean;
var
  fn: string;
begin
  AData := Default(TWorldData);
  Result := False;
  fn := GameFileName(AIdGame);
  if not FileExists(fn) then
    Exit;
  try
    ReadWorldFile(fn, AData);
    if AData.IdGame <> AIdGame then
      raise ENmzData.CreateFmt('%s: id_game = %d missing or not matching the file name',
        [fn, AData.IdGame]);
    Result := True;
  except
    on E: Exception do
    begin
      AData := Default(TWorldData);
      TNmzLog.Add.Log(sllWarning, 'Fs: game discarded - %', [E.Message]);
    end;
  end;
end;

function TWorldPersistenceOnFs.LoadSnapshots(const AIds: TCardinalDynArray): TWorldDataDynArray;
var
  ids: TCardinalDynArray;
  data: TWorldData;
  i, n: integer;
begin
  Result := nil;
  ids := AIds;
  if Length(ids) = 0 then
    ids := FileIds(NmzConfig.DataDir, 'game_');   // all game snapshots
  n := 0;
  for i := 0 to High(ids) do
    if LoadSnapshot(ids[i], data) then
    begin
      SetLength(Result, n + 1);
      Result[n] := data;
      Inc(n);
    end;
end;

function TWorldPersistenceOnFs.NextGameId: Cardinal;
var
  fn, txt: string;
  n: Int64;
begin
  Result := 0;
  fn := NmzConfig.DataDir + 'next_game_id';
  if FileExists(fn) then
  begin
    txt := Trim(string(StringFromFile(fn)));
    // unreadable counter: better no game than restarting from 1 and
    // reassigning ids already used
    if not TryStrToInt64(txt, n) or (n < 1) or (n >= High(Cardinal)) then
    begin
      TNmzLog.Add.Log(sllError, 'Fs: invalid counter in %: "%" - no id_game assigned', [fn, txt]);
      Exit;
    end;
  end
  else
    n := 1;   // first run: no game created so far

  // save the next id BEFORE using this one: if the server crashes right
  // after, the id is never reassigned
  if not SaveFileAtomic(fn, RawByteString(IntToStr(n + 1) + LineEnding)) then
  begin
    TNmzLog.Add.Log(sllError, 'Fs: counter not updated - no id_game assigned');
    Exit;
  end;
  Result := n;
end;

function TWorldPersistenceOnFs.DoLoadWorlds(const AWorldType: TWorldType; const AIds: TCardinalDynArray): TWorldDataDynArray;
begin
  Result := nil;
  case AWorldType of
    wtWorld:
      // AIds = []: all enabled worlds; otherwise the requested ones,
      // even if not enabled (explicit request)
      Result := LoadTemplates(AIds, Length(AIds) = 0);
    wtGame:
      Result := LoadSnapshots(AIds);
  end;
end;

function TWorldPersistenceOnFs.DoLoadWorldById(const AWorldType: TWorldType; AId: Cardinal; out AData: TWorldData): boolean;
begin
  AData := Default(TWorldData);
  Result := False;
  case AWorldType of
    wtWorld:
      // explicit id: loaded even if not enabled
      Result := LoadTemplate(AId, AData);
    wtGame:
      Result := LoadSnapshot(AId, AData);
  end;
end;

function TWorldPersistenceOnFs.DoCreateWorld(const AWorldType: TWorldType; const ADescription: RawUtf8): Cardinal;
begin
  Result := 0;
  case AWorldType of
    wtWorld:
      TNmzLog.Add.Log(sllWarning, 'Fs: creating an initial world is not supported: resources is read-only');
    wtGame:
      Result := NextGameId;
  end;
end;

function TWorldPersistenceOnFs.DoDropWorldById(const AWorldType: TWorldType; AId: Cardinal): boolean;
var
  fn: string;
begin
  Result := False;
  case AWorldType of
    wtWorld:
      TNmzLog.Add.Log(sllWarning, 'Fs: deleting an initial world is not supported: resources is read-only');
    wtGame:
      begin
        fn := GameFileName(AId);
        if FileExists(fn) then
        begin
          Result := DeleteFile(fn);
          if Result then
            TNmzLog.Add.Log(sllInfo, 'Fs: snapshot deleted: %', [fn])
          else
            TNmzLog.Add.Log(sllError, 'Fs: cannot delete %', [fn]);
        end;
      end;
  end;
end;

function TWorldPersistenceOnFs.DoSaveWorld(const AWorldType: TWorldType; const AData: TWorldData): boolean;
begin
  Result := False;
  case AWorldType of
    wtWorld:
      TNmzLog.Add.Log(sllWarning, 'Fs: saving an initial world is not supported: resources is read-only');
    wtGame:
      if AData.IdGame = 0 then
        TNmzLog.Add.Log(sllError, 'Fs: snapshot not saved: id_game = 0')
      else
        Result := SaveFileAtomic(GameFileName(AData.IdGame), BuildGameJson(AData));
  end;
end;

{ TWorldPersistenceOnPg }

constructor TWorldPersistenceOnPg.Create;
begin
  fDb := nil;
end;

function TWorldPersistenceOnPg.DoLoadWorlds(const AWorldType: TWorldType; const AIds: TCardinalDynArray): TWorldDataDynArray;
begin
  Result := nil;
  // NOTE for unfreezing: the code below must be rewritten to fill
  // TWorldDataDynArray instead of calling AttachWorld/LoadWorld
  // (members of TWorldManager, unknown to the persistence layer).
  Writeln('Not Yet Implemented: TWorldPersistenceOnPg.DoLoadWorlds(', AWorldType, ', [', length(AIds), ' elements] );');

  {$IFNDEF NMZ_DBPG_FREEZED}

  { PostgreSQL support is frozen.
    Below is the last version of the code.

  var
    rows: ISqlDBRows;
    idWorld: integer;
    description: RawUtf8;
    sizeX, sizeY: Single;
    world: TWorld;
    count: integer;
    locDb: TNmDatabase;
  begin
    locDb:= TWorldPersistenceOnPg(fPersist).Database;

    rows := locDb.Props.Execute(
      'select id_world, description, world_size_x, world_size_y ' +
      'from worlds where status = ?', [1]);
    count := 0;
    while rows.Step do
    begin
      idWorld := rows.ColumnInt(0);
      description := rows.ColumnUtf8(1);
      sizeX := rows.ColumnDouble(2);
      sizeY := rows.ColumnDouble(3);

      world := AttachWorld(idWorld, description, sizeX, sizeY);
      LoadWorld(idWorld);

      WriteLn('[World] active world attached: id_world=', idWorld,
        ' ("', description, '"), ', world.CreatureCount,
        ' creatures, bounds +-', sizeX / 2:0:0, 'x+-', sizeY / 2:0:0);
      Inc(count);
    end;
    WriteLn('[World] active worlds loaded at startup: ', count);
  }
  {$ENDIF}

end;

function TWorldPersistenceOnPg.DoLoadWorldById(const AWorldType: TWorldType; AId: Cardinal; out AData: TWorldData): boolean;
begin
  AData := Default(TWorldData);
  Result := False;
  // NOTE for unfreezing: must be rewritten to fill AData (see
  // DoLoadWorlds); FindWorld and world.LoadCreature belong to the manager.
  Writeln('Not Yet Implemented: TWorldPersistenceOnPg.DoLoadWorldById(', AWorldType, ',', AId, ');');


  {$IFNDEF NMZ_DBPG_FREEZED}
  var
    world: TWorld;
    rows: ISqlDBRows;
    loaded: integer;
    locDb: TNmDatabase;
  begin
    locDb:= TWorldPersistenceOnPg(fPersist).Database;

    world := FindWorld(AValue);
    if world = nil then
    begin
      WriteLn('[World] LoadWorld: world ', AValue, ' not found in RAM');
      Exit;
    end;

    world.ClearCreatures;

    rows := locDb.Props.Execute(
      'select id_creature, id_species, id_infectstatus, state, x, y, z, health, name ' +
      'from world_creatures where id_world = ?', [AValue]);

    loaded := 0;
    while rows.Step do
    begin
      world.LoadCreature(
        rows.ColumnInt(0),                        // id_creature
        rows.ColumnInt(1),                         // id_species
        rows.ColumnInt(2),                         // id_infectstatus
        TControlState(Byte(rows.ColumnInt(3))),    // state -> ControlState
        rows.ColumnDouble(4),                      // x
        rows.ColumnDouble(5),                      // y
        rows.ColumnInt(6),                         // z (fixed-point)
        rows.ColumnInt(7),                         // health
        rows.ColumnUtf8(8));                       // name
      Inc(loaded);
    end;

    WriteLn('[World] world ', AValue, ' loaded from DB: ', loaded, ' creatures');
  {$ENDIF}

end;

function TWorldPersistenceOnPg.DoCreateWorld(const AWorldType: TWorldType;
  const ADescription: RawUtf8): Cardinal;
begin
  Result := 0;
  Writeln('Not Yet Implemented: TWorldPersistenceOnPg.DoCreateWorld(', AWorldType, ', ', ADescription, ');');
  // NOTE for unfreezing: must return only the new id
  // (fn_create_world); AttachWorld belongs to the manager.

  {$IFNDEF NMZ_DBPG_FREEZED}
  var
    rows: ISqlDBRows;
    newIdWorld: integer;
    sizeX, sizeY: Single;
    locDb: TNmDatabase;
  begin
    locDb:= TWorldPersistenceOnPg(fPersist).Database;

    rows := locDb.Props.Execute('select fn_create_world(?)', [aDescription]);
    if not rows.Step then
      raise Exception.Create('fn_create_world returned no rows');
    newIdWorld := rows.ColumnInt(0);

    // fn_create_world does not accept the bounds as parameters yet (for
    // now the DB is edited by hand): read them back right after, so we get
    // the column's actual DEFAULT/value instead of assuming one in Pascal.
    rows := locDb.Props.Execute(
      'select world_size_x, world_size_y from worlds where id_world = ?', [newIdWorld]);
    if not rows.Step then
      raise Exception.Create('newly created world not found in worlds');
    sizeX := rows.ColumnDouble(0);
    sizeY := rows.ColumnDouble(1);

    Result := AttachWorld(newIdWorld, aDescription, sizeX, sizeY);
  {$ENDIF}

end;

function TWorldPersistenceOnPg.DoDropWorldById(const AWorldType: TWorldType; AId: Cardinal): boolean;
begin
  result := False;
  Writeln('Not Yet Implemented: TWorldPersistenceOnPg.DoDropWorldById(', AWorldType, ',', AId, ');');

  {$IFNDEF NMZ_DBPG_FREEZED}
  var
    i: integer;
    locDb: TNmDatabase;
  begin
    locDb:= TWorldPersistenceOnPg(fPersist).Database;

    locDb.Props.ExecuteNoResult('select fn_drop_world(?)', [aIdWorld]);
    fLock.Lock;
    try
      Result := False;
      for i := 0 to fWorlds.Count - 1 do
        if TWorld(fWorlds[i]).IdWorld = aIdWorld then
        begin
          fWorlds.Delete(i);
          Result := True;
          Break;
        end;
    finally
      fLock.UnLock;
    end;
  {$ENDIF}

end;

function TWorldPersistenceOnPg.DoSaveWorld(const AWorldType: TWorldType; const AData: TWorldData): boolean;
begin
  Result := False;
  Writeln('Not Yet Implemented: TWorldPersistenceOnPg.DoSaveWorld(', AWorldType, ',', AData.IdGame, ');');
end;

{ TWorldManager }

constructor TWorldManager.Create(AWsServer: TWebSocketServer);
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
  fWorlds := TObjectList.Create(True);
  fLock.Init;
end;

destructor TWorldManager.Destroy;
begin
  fLock.Done;
  fWorlds.Free;
  fPersist.Free;
  inherited Destroy;
end;

function TWorldManager.RegisterWorld(const AData: TWorldData): TWorld;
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

  Result := AttachWorld(AData.IdWorld, AData.Description, AData.SizeX, AData.SizeY, AData.IdGame);
  Result.SetGameInfo(AData.Status, AData.Day, AData.StartedAt, AData.TimeScale, AData.ElapsedTime);
  for i := 0 to High(AData.Creatures) do
    with AData.Creatures[i] do
      Result.LoadCreature(IdCreature, IdSpecies, IdInfectStatus, ControlState,
        X, Y, Z, Health, Name);
  TNmzLog.Add.Log(sllInfo, 'World: game id_game=% (world % "%") in RAM: % creatures, bounds +-%x+-%',
    [AData.IdGame, AData.IdWorld, AData.Description, Result.CreatureCount,
     Round(AData.SizeX / 2), Round(AData.SizeY / 2)]);
end;

function TWorldManager.StartGame(var AData: TWorldData): TWorld;
var
  newIdGame: Cardinal;
begin
  Result := nil;
  newIdGame := fPersist.DoCreateWorld(wtGame, AData.Description);
  if newIdGame = 0 then
  begin
    TNmzLog.Add.Log(sllError, 'World: cannot get a new id_game for world %', [AData.IdWorld]);
    Exit;
  end;
  AData.IdGame := newIdGame;
  AData.ElapsedTime := 0;   // a new game starts from time zero
  Result := RegisterWorld(AData);
end;

function TWorldManager.CreateWorld(const ADescription: RawUtf8): Cardinal;
begin
  Result := fPersist.DoCreateWorld(wtWorld, ADescription);
end;

function TWorldManager.CreateGame(AIdWorld: Cardinal): TWorld;
var
  data: TWorldData;
begin
  Result := nil;
  if not fPersist.DoLoadWorldById(wtWorld, AIdWorld, data) then
  begin
    TNmzLog.Add.Log(sllWarning, 'World: initial world % not found', [AIdWorld]);
    Exit;
  end;
  Result := StartGame(data);
end;

function TWorldManager.AttachWorld(AIdWorld: Cardinal;
  const ADescription: RawUtf8; ASizeX, ASizeY: Single; AIdGame: Cardinal): TWorld;
begin
  Result := TWorld.Create(aIdWorld, aDescription, aSizeX, aSizeY, AIdGame);
  fLock.Lock;
  try
    fWorlds.Add(Result);
  finally
    fLock.UnLock;
  end;
end;

procedure TWorldManager.LoadActiveWorlds;
var
  datas: TWorldDataDynArray;
  i, started: integer;
begin
  datas := fPersist.DoLoadWorlds(wtWorld, []);   // [] = all enabled worlds
  started := 0;
  for i := 0 to High(datas) do
    if StartGame(datas[i]) <> nil then
      Inc(started);
  TNmzLog.Add.Log(sllInfo, 'World: new games started: % of % enabled worlds', [started, Length(datas)]);
end;

procedure TWorldManager.LoadActiveGames;
var
  datas: TWorldDataDynArray;
  i, resumed: integer;
begin
  datas := fPersist.DoLoadWorlds(wtGame, []);    // [] = all game snapshots
  resumed := 0;
  for i := 0 to High(datas) do
    if RegisterWorld(datas[i]) <> nil then
      Inc(resumed);
  TNmzLog.Add.Log(sllInfo, 'World: games resumed: % of % snapshots', [resumed, Length(datas)]);
end;

function TWorldManager.DropWorld(AIdWorld: Cardinal): boolean;
begin
  result := fPersist.DoDropWorldById(wtWorld, AIdWorld);
end;

function TWorldManager.IndexOfGameLocked(AIdGame: Cardinal): integer;
begin
  for Result := 0 to fWorlds.Count - 1 do
    if TWorld(fWorlds[Result]).IdGame = AIdGame then
      Exit;
  Result := -1;
end;

procedure TWorldManager.NotifyGameClients(AWorld: TWorld; const AEvent: RawUtf8);
var
  clientIDs: THttpServerConnectionIDDynArray;
  i: integer;
  json: RawUtf8;
begin
  clientIDs := AWorld.ClientsSnapshot;
  if Length(clientIDs) = 0 then
    Exit;
  json := FormatUtf8('{"event":"%","game":%}', [AEvent, AWorld.IdGame]);
  for i := 0 to High(clientIDs) do
    SendToClient(clientIDs[i], json);
end;

function TWorldManager.SaveSnapshot(AIdGame: Cardinal): boolean;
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
    Result := fPersist.DoSaveWorld(wtGame, TWorld(fWorlds[i]).ExtractData);
  finally
    fLock.UnLock;
  end;
  if Result then
    TNmzLog.Add.Log(sllInfo, 'World: snapshot saved: game %', [AIdGame]);
end;

function TWorldManager.PauseGame(AIdGame: Cardinal): boolean;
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
    if not fPersist.DoSaveWorld(wtGame, TWorld(fWorlds[i]).ExtractData) then
    begin
      TNmzLog.Add.Log(sllError, 'World: pause cancelled: snapshot of game % not saved, it keeps running', [AIdGame]);
      Exit;
    end;
    NotifyGameClients(TWorld(fWorlds[i]), 'paused');
    fWorlds.Delete(i);   // OwnsObjects: frees the TWorld
    Result := True;
  finally
    fLock.UnLock;
  end;
  TNmzLog.Add.Log(sllInfo, 'World: game % paused (snapshot saved, removed from RAM)', [AIdGame]);
end;

function TWorldManager.DropGame(AIdGame: Cardinal): boolean;
var
  i: integer;
begin
  Result := False;
  fLock.Lock;
  try
    i := IndexOfGameLocked(AIdGame);
    if i >= 0 then
    begin
      NotifyGameClients(TWorld(fWorlds[i]), 'dropped');
      fWorlds.Delete(i);
      Result := True;
      TNmzLog.Add.Log(sllInfo, 'World: game % removed from RAM', [AIdGame]);
    end;
  finally
    fLock.UnLock;
  end;
  if fPersist.DoDropWorldById(wtGame, AIdGame) then
    Result := True;
  if not Result then
    TNmzLog.Add.Log(sllWarning, 'World: game % found neither in RAM nor on disk', [AIdGame]);
end;

function TWorldManager.FindWorld(AIdWorld: Cardinal): TWorld;
var
  i: integer;
begin
  fLock.Lock;
  try
    Result := nil;
    for i := 0 to fWorlds.Count - 1 do
      if TWorld(fWorlds[i]).IdWorld = aIdWorld then
      begin
        Result := TWorld(fWorlds[i]);
        Break;
      end;
  finally
    fLock.UnLock;
  end;
end;

function TWorldManager.FindGame(AIdGame: Cardinal): TWorld;
var
  i: integer;
begin
  fLock.Lock;
  try
    i := IndexOfGameLocked(AIdGame);
    if i >= 0 then
      Result := TWorld(fWorlds[i])
    else
      Result := nil;
  finally
    fLock.UnLock;
  end;
end;

function TWorldManager.GameIds: TCardinalDynArray;
var
  i: integer;
begin
  Result := nil;
  fLock.Lock;
  try
    SetLength(Result, fWorlds.Count);
    for i := 0 to fWorlds.Count - 1 do
      Result[i] := TWorld(fWorlds[i]).IdGame;
  finally
    fLock.UnLock;
  end;
end;

function TWorldManager.GamesReport: RawUtf8;
var
  i: integer;
  w: TWorld;
begin
  Result := '';
  fLock.Lock;
  try
    for i := 0 to fWorlds.Count - 1 do
    begin
      w := TWorld(fWorlds[i]);
      Result := Result + FormatUtf8('  id_game=% world=% "%" creatures=% clients=% time=%s'#10,
        [w.IdGame, w.IdWorld, w.Description, w.CreatureCount,
         Length(w.ClientsSnapshot), Round(w.ElapsedTime)]);
    end;
  finally
    fLock.UnLock;
  end;
end;

function TWorldManager.WorldCount: integer;
begin
  fLock.Lock;
  try
    Result := fWorlds.Count;
  finally
    fLock.UnLock;
  end;
end;

procedure TWorldManager.LoadWorld(const AValue: Cardinal);
begin
  CreateGame(AValue);
end;

procedure TWorldManager.LoadGame(const AValue: Cardinal);
var
  data: TWorldData;
begin
  if fPersist.DoLoadWorldById(wtGame, AValue, data) then
    RegisterWorld(data)
  else
    TNmzLog.Add.Log(sllWarning, 'World: game % not found', [AValue]);
end;

function TWorldManager.RemoveClientFromAllWorlds(aConnectionID: THttpServerConnectionID): boolean;
var
  i: integer;
  released: Word;
begin
  fLock.Lock;
  try
    Result := False;
    for i := 0 to fWorlds.Count - 1 do
      if TWorld(fWorlds[i]).RemoveClient(aConnectionID) then
      begin
        released := TWorld(fWorlds[i]).ReleaseControl(aConnectionID);
        if released <> 0 then
          TNmzLog.Add.Log(sllInfo, 'WS: connection % released creature %', [aConnectionID, released]);
        Result := True;
        Break;  // a client is in one world at a time
      end;
  finally
    fLock.UnLock;
  end;
end;

function TWorldManager.FindClientWorld(
  aConnectionID: THttpServerConnectionID): TWorld;
var
  i: integer;
begin
  fLock.Lock;
  try
    Result := nil;
    for i := 0 to fWorlds.Count - 1 do
      if TWorld(fWorlds[i]).HasClient(aConnectionID) then
      begin
        Result := TWorld(fWorlds[i]);
        Break;
      end;
  finally
    fLock.UnLock;
  end;
end;

procedure TWorldManager.HandleClientConnect(Sender: TWebSocketServerSocket);
begin
  if (Sender = nil) or (Sender.WebSocketProcess = nil) then
    Exit;
  TNmzLog.Add.Log(sllInfo, 'WS: new connection: id=%', [Sender.WebSocketProcess.Protocol.ConnectionID]);
end;

procedure TWorldManager.HandleClientDisconnect(Sender: TWebSocketServerSocket);
var
  connID: THttpServerConnectionID;
begin
  if (Sender = nil) or (Sender.WebSocketProcess = nil) then
    Exit;
  connID := Sender.WebSocketProcess.Protocol.ConnectionID;
  if RemoveClientFromAllWorlds(connID) then
    TNmzLog.Add.Log(sllInfo, 'WS: disconnected, removed from its world: id=%', [connID])
  else
    TNmzLog.Add.Log(sllInfo, 'WS: disconnected (had not joined any game yet): id=%', [connID]);
end;

procedure TWorldManager.SendToClient(aConnectionID: THttpServerConnectionID;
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

procedure TWorldManager.TickAll;
var
  i: integer;
  w: TWorld;
  entities: TEntityUpdateArray;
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
    for i := 0 to fWorlds.Count - 1 do
    begin
      w := TWorld(fWorlds[i]);
      w.Tick(deltaSeconds);

      clientIDs := w.ClientsSnapshot;
      if Length(clientIDs) = 0 then
        Continue;  // no observers: nothing to send for this world

      entities := w.Snapshot;
      payload := BuildSnapshotPayload(entities);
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
