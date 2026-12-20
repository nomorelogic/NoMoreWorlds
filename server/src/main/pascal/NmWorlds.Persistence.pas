{ This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

  Copyright (c) 2026 Basso Marcello (aka nomorelogic)
  https://github.com/nomorelogic/NoMoreWorlds }

unit NmWorlds.Persistence;

{$mode objfpc}{$H+}
{$I NmWorlds.inc}

{ Storage of worlds (templates) and games (snapshots): file system (Fs)
  or PostgreSQL (Db, frozen). The stored data (TWorldData) is declared in
  NmWorlds.Game; the manager that uses this unit is in NmWorlds.GameManager. }

interface

uses
  SysUtils,
  mormot.core.base,
  mormot.core.text,
  mormot.core.os,
  mormot.core.log,
  mormot.core.variants,
  mormot.db.sql,
  NmWorlds.Db,
  NmWorlds.ServerUtils,
  NmWorlds.Log,
  NmWorlds.Game;

const
  NMZ_DATASTORETYPE_FS = 'fs';
  NMZ_DATASTORETYPE_PG = 'db';

type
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
    // callers  : TGameManager.LoadActiveWorlds / LoadActiveGames
    //            (at server startup); (future) on demand by client
    // note     : if AIds = [], loads all initial worlds (only the enabled
    //            ones, status = 1) or all game snapshots
    // returns  : the loaded data; the caller builds the TGame instances
    function DoLoadWorlds(const AWorldType: TWorldType; const AIds: TCardinalDynArray): TWorldDataDynArray; virtual; abstract;

    // DoLoadWorldById: loads a single initial world or game snapshot
    //   wtWorld: called by TGameManager.CreateGame
    //   wtGame : called by TGameManager.LoadGame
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
  // (members of TGameManager, unknown to the persistence layer).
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
      for i := 0 to fGames.Count - 1 do
        if TWorld(fGames[i]).IdWorld = aIdWorld then
        begin
          fGames.Delete(i);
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

end.
