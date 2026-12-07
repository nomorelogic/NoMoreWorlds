{ This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

  Copyright (c) 2026 Basso Marcello (aka nomorelogic)
  https://github.com/nomorelogic/NoMoreWorlds }

unit NmWorlds.Db;

{$mode objfpc}{$H+}
{$I NmWorlds.inc}

interface

uses
  SysUtils,
  mormot.core.base,
  mormot.db.core,
  mormot.db.sql,
  mormot.db.sql.postgres;

type
  { TNmDatabase
    Wraps the PostgreSQL connection properties.
    mORMot2 already manages a thread-safe connection pool internally
    (one connection per thread, see TSqlDBConnectionPropertiesThreadSafe
    and the ThreadSafeConnection method): there is NO need for a manual
    pool here, a single TSqlDBPostgresConnectionProperties instance shared
    by all the server threads is enough: fProps.Execute/ExecuteNoResult use
    it automatically. }
  TNmDatabase = class
  private
    fProps: TSqlDBPostgresConnectionProperties;
  public
    // aHostPort as 'host:port', e.g. 'localhost:5432'
    constructor Create(const aHostPort, aDatabase, aUser, aPassword: RawUtf8);
    destructor Destroy; override;

    // test query to check that the connection works
    function CheckConnection: boolean;

    property Props: TSqlDBPostgresConnectionProperties read fProps;
  end;

implementation

constructor TNmDatabase.Create(const aHostPort, aDatabase, aUser, aPassword: RawUtf8);
begin
  inherited Create;
  fProps := TSqlDBPostgresConnectionProperties.Create(
    aHostPort, aDatabase, aUser, aPassword);
end;

destructor TNmDatabase.Destroy;
begin
  fProps.Free;
  inherited Destroy;
end;

function TNmDatabase.CheckConnection: boolean;
var
  rows: ISqlDBRows;
begin
  Result := False;
  try
    rows := fProps.Execute('select now()', []);
    Result := rows.Step;
  except
    Result := False;
  end;
end;

end.
