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
  NmWorlds.Game;

const
  NMZ_DATASTORETYPE_FS = 'fs';
  NMZ_DATASTORETYPE_PG = 'db';

type

  // -----------------------------------------------------------------
  // INFO SECTION
  // -----------------------------------------------------------------
  // in this unit you can find 2 sections:
  // - RAM runtime section (the manager of the games)
  // - persistence section (both Fs and Db)
  // The stored data (TWorldData) and the game (TGame) are in NmWorlds.Game.


  // -----------------------------------------------------------------
  // RAM runtime section
  // -----------------------------------------------------------------

  TWorldPersistence_Abstract = class;  // forward: declared in the persistence section

  { TWorldManager
    manager of all the games hosted by this server (registry of TGame).
    Uses its own lock.
    Holds the WebSocket server reference.
  }
  TWorldManager = class
  private
    fWsServer: TWebSocketServer;
    fWorlds: TObjectList;  // list of all TGame instances (OwnsObjects=True)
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

    // CreateGame: new game from the initial world AIdWorld (--new <id_world>):
    //   new id_game from data storage, then registered into RAM.
    //   Returns the TGame instance, nil if the world is not found or failed.
    function CreateGame(AIdWorld: Cardinal): TGame;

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

    function FindWorld(AIdWorld: Cardinal): TGame;

    // the game AIdGame in RAM, nil if not found (used by the join)
    function FindGame(AIdGame: Cardinal): TGame;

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
    // The game is told through TGame.ClientLeft (e.g. NoMoreZombies releases
    // the creature controlled by the client: disconnection or new join, in
    // both cases control must not survive).
    function RemoveClientFromAllWorlds(aConnectionID: THttpServerConnectionID): boolean;

    // the world the connection is observing, nil if none
    function FindClientWorld(aConnectionID: THttpServerConnectionID): TGame;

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
    // returns  : the loaded data; the caller builds the TGame instances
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

{ JSON file reading }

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

// generic header, shared by initial worlds and snapshots (same structure).
// The game keys (State) are read by the game, not here.
procedure ParseWorldHeader(const W: TDocVariantData; const AWhere: string;
  var AData: TWorldData);
begin
  AData.IdWorld := ReqInt(W, 'id_world', 1, High(Cardinal), AWhere);
  AData.Status := ReqInt(W, 'status', Low(Integer), High(Integer), AWhere);
  AData.Description := OptStr(W, 'description', '');
  AData.Day := OptInt(W, 'day', 1);
  AData.StartedAt := OptStr(W, 'started_at', '08:00');
  AData.TimeScale := OptFloat(W, 'time_scale', 1);
  AData.ElapsedTime := OptFloat(W, 'elapsed_time', 0);
end;

// reads a world file, initial world or snapshot (same structure): generic
// header, id_game if present (0 otherwise) and the game state. Raises
// ENmzData if the header is invalid (the state is validated by the game).
// TRANSITIONAL: the game keys are still at the root of the file, so State
// is the whole document; WorldKind and HasTick are left empty and resolved
// by the manager.
procedure ReadWorldFile(const AFileName: string; out AData: TWorldData);
var
  doc: TDocVariantData;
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
  AData.State := variant(doc);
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

// snapshot in a single file: the header with the same keys as the initial
// world, plus id_game and the game state.
// TRANSITIONAL: the game keys are written at the root of the file, after
// the header (as the initial worlds still have them).
function BuildGameJson(const AData: TWorldData): RawUtf8;
var
  doc: TDocVariantData;
  state: PDocVariantData;
  i: integer;
begin
  doc.InitFast(dvObject);
  doc.AddValue('id_game', AData.IdGame);
  doc.AddValue('id_world', AData.IdWorld);
  doc.AddValue('description', AData.Description);
  doc.AddValue('status', AData.Status);
  doc.AddValue('day', AData.Day);
  doc.AddValue('started_at', AData.StartedAt);
  doc.AddValue('time_scale', AData.TimeScale);
  doc.AddValue('elapsed_time', AData.ElapsedTime);
  state := _Safe(AData.State);
  for i := 0 to state^.Count - 1 do
    doc.AddValue(state^.Names[i], state^.Values[i]);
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

function TWorldManager.BuildGame(const AData: TWorldData; const AWhat: RawUtf8): TGame;
var
  data: TWorldData;
  kind, registered: RawUtf8;
  gameClass: TGameClass;
begin
  Result := nil;
  data := AData;
  // TRANSITIONAL: files do not carry the kind yet: the only registered one
  kind := data.WorldKind;
  if kind = '' then
    kind := DefaultWorldKind;
  gameClass := FindWorldKind(kind, registered);
  if gameClass = nil then
  begin
    TNmzLog.Add.Log(sllWarning, 'World: % discarded - unknown world kind "%"', [AWhat, kind]);
    Exit;
  end;
  data.WorldKind := registered;
  // TRANSITIONAL: files do not carry has_tick yet: the kind's default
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

procedure TWorldManager.AddGame(AGame: TGame);
begin
  fLock.Lock;
  try
    fWorlds.Add(AGame);
  finally
    fLock.UnLock;
  end;
  TNmzLog.Add.Log(sllInfo, 'World: game id_game=% (world % "%", %) in RAM: %',
    [AGame.IdGame, AGame.IdWorld, AGame.Description, AGame.WorldKind, AGame.ReportInfo]);
end;

function TWorldManager.RegisterWorld(const AData: TWorldData): TGame;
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

function TWorldManager.StartGame(var AData: TWorldData): TGame;
var
  newIdGame: Cardinal;
begin
  AData.IdGame := 0;
  AData.ElapsedTime := 0;   // a new game starts from time zero
  // state validated before using up an id_game
  Result := BuildGame(AData, FormatUtf8('initial world %', [AData.IdWorld]));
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

function TWorldManager.CreateWorld(const ADescription: RawUtf8): Cardinal;
begin
  Result := fPersist.DoCreateWorld(wtWorld, ADescription);
end;

function TWorldManager.CreateGame(AIdWorld: Cardinal): TGame;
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
    if TGame(fWorlds[Result]).IdGame = AIdGame then
      Exit;
  Result := -1;
end;

procedure TWorldManager.NotifyGameClients(AGame: TGame; const AEvent: RawUtf8);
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
    Result := fPersist.DoSaveWorld(wtGame, TGame(fWorlds[i]).SaveData);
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
    if not fPersist.DoSaveWorld(wtGame, TGame(fWorlds[i]).SaveData) then
    begin
      TNmzLog.Add.Log(sllError, 'World: pause cancelled: snapshot of game % not saved, it keeps running', [AIdGame]);
      Exit;
    end;
    NotifyGameClients(TGame(fWorlds[i]), 'paused');
    fWorlds.Delete(i);   // OwnsObjects: frees the TGame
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
      NotifyGameClients(TGame(fWorlds[i]), 'dropped');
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

function TWorldManager.FindWorld(AIdWorld: Cardinal): TGame;
var
  i: integer;
begin
  fLock.Lock;
  try
    Result := nil;
    for i := 0 to fWorlds.Count - 1 do
      if TGame(fWorlds[i]).IdWorld = aIdWorld then
      begin
        Result := TGame(fWorlds[i]);
        Break;
      end;
  finally
    fLock.UnLock;
  end;
end;

function TWorldManager.FindGame(AIdGame: Cardinal): TGame;
var
  i: integer;
begin
  fLock.Lock;
  try
    i := IndexOfGameLocked(AIdGame);
    if i >= 0 then
      Result := TGame(fWorlds[i])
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
      Result[i] := TGame(fWorlds[i]).IdGame;
  finally
    fLock.UnLock;
  end;
end;

function TWorldManager.GamesReport: RawUtf8;
var
  i: integer;
  w: TGame;
begin
  Result := '';
  fLock.Lock;
  try
    for i := 0 to fWorlds.Count - 1 do
    begin
      w := TGame(fWorlds[i]);
      Result := Result + FormatUtf8('  id_game=% world=% "%" % clients=% time=%s'#10,
        [w.IdGame, w.IdWorld, w.Description, w.ReportInfo,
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
begin
  fLock.Lock;
  try
    Result := False;
    for i := 0 to fWorlds.Count - 1 do
      if TGame(fWorlds[i]).ClientLeft(aConnectionID) then
      begin
        Result := True;
        Break;  // a client is in one world at a time
      end;
  finally
    fLock.UnLock;
  end;
end;

function TWorldManager.FindClientWorld(
  aConnectionID: THttpServerConnectionID): TGame;
var
  i: integer;
begin
  fLock.Lock;
  try
    Result := nil;
    for i := 0 to fWorlds.Count - 1 do
      if TGame(fWorlds[i]).HasClient(aConnectionID) then
      begin
        Result := TGame(fWorlds[i]);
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
    for i := 0 to fWorlds.Count - 1 do
    begin
      w := TGame(fWorlds[i]);
      w.Tick(deltaSeconds);

      clientIDs := w.ClientsSnapshot;
      if Length(clientIDs) = 0 then
        Continue;  // no observers: nothing to send for this world

      payload := w.BuildTickPayload;
      if payload = '' then
        Continue;  // the game has nothing to send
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
