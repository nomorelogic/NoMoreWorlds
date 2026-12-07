{ This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

  Copyright (c) 2026 Basso Marcello (aka nomorelogic)
  https://github.com/nomorelogic/NoMoreWorlds }

unit NmWorlds.Log;

{$mode objfpc}{$H+}
{$I NmWorlds.inc}

{ Server log, based on mORMot's TSynLog.

  - TNmzLog is our own log family: its settings (folder, level, rotation)
    do not affect any other TSynLog log.
  - Code writes to it directly, mORMot style:
      TNmzLog.Add.Log(sllInfo, 'game % saved', [id]);
    Levels used: sllError, sllWarning, sllInfo, sllDebug.
  - Messages are always in English, not translated.
  - The console shows only the answers to commands: no EchoToConsole.
  - With Log.Level = debug, mORMot's WebSocket server (WebSocketLog) writes
    to the same file too: connections, disconnections, handshakes, errors.
    The per-frame lines mORMot writes at sllTrace level are left out,
    unless Log.WsBinary is set.
  - Frame content logging (Log.WsText, Log.WsBinary): only with
    Log.Level = debug and only in builds with NMZ_LOG_WS_CONTENT (see
    NmWorlds.inc). Otherwise the keys are ignored with a warning. }

interface

uses
  SysUtils,
  mormot.core.base,
  mormot.core.log;

type
  TNmzLog = class(TSynLog);

var
  // in effect after SetupLog: True only if requested in the .cfg, with
  // level debug and in a build with NMZ_LOG_WS_CONTENT
  NmzLogWsText: boolean = False;
  NmzLogWsBinary: boolean = False;

// Converts the Log.Level value (critical|error|warning|info|debug,
// case-insensitive) to TSynLog levels. False if not valid.
function LogLevelFromText(const AText: string; out ALevels: TSynLogLevels;
  out ADebug: boolean): boolean;

// Configures the TNmzLog family. ADir is the full folder (port subfolder
// included), AFileName the file name without extension.
// ARotateFileCount = 0: no rotation.
procedure SetupLog(const ADir, AFileName: string; ALevels: TSynLogLevels;
  ADebug: boolean; ARotateFileCount, ARotateFileSizeKB: integer;
  AWsText, AWsBinary: boolean);

implementation

uses
  mormot.net.ws.core;

function LogLevelFromText(const AText: string; out ALevels: TSynLogLevels;
  out ADebug: boolean): boolean;
var
  s: string;
begin
  s := LowerCase(Trim(AText));
  ADebug := s = 'debug';
  Result := True;
  if s = 'critical' then
    ALevels := LOG_CRI
  else if s = 'error' then
    ALevels := LOG_ERR
  else if s = 'warning' then
    ALevels := LOG_WNG
  else if s = 'info' then
    ALevels := LOG_NFO
  else if ADebug then
    // everything but sllTrace: at that level mORMot writes one line for every
    // WebSocket frame sent or received (20 per second per client)
    ALevels := LOG_ALL - [sllTrace]
  else
  begin
    ALevels := LOG_NFO;
    Result := False;
  end;
end;

procedure SetupLog(const ADir, AFileName: string; ALevels: TSynLogLevels;
  ADebug: boolean; ARotateFileCount, ARotateFileSizeKB: integer;
  AWsText, AWsBinary: boolean);
var
  ignored: string;
begin
  NmzLogWsText := False;
  NmzLogWsBinary := False;
  ignored := '';
  if AWsText or AWsBinary then
  begin
    if not ADebug then
      ignored := 'Log.Level is not debug'
    else
    begin
      {$IFDEF NMZ_LOG_WS_CONTENT}
      NmzLogWsText := AWsText;
      NmzLogWsBinary := AWsBinary;
      {$ELSE}
      ignored := 'frame content logging is not compiled in this build (NMZ_LOG_WS_CONTENT)';
      {$ENDIF}
    end;
  end;

  // mORMot writes the binary frame content at sllTrace level
  if NmzLogWsBinary then
    Include(ALevels, sllTrace);

  with TNmzLog.Family do
  begin
    Level := ALevels;
    DestinationPath := ADir;
    CustomFileName := AFileName;
    FileExistsAction := acAppend;  // fixed name: a restart does not delete the log
    LocalTimestamp := True;
    AutoFlushTimeOut := 2;         // written to disk in the background, every 2 s
    RotateFileCount := ARotateFileCount;
    if ARotateFileCount > 0 then
      RotateFileSizeKB := ARotateFileSizeKB;
  end;

  if ADebug then
    WebSocketLog := TNmzLog;

  if ignored <> '' then
    TNmzLog.Add.Log(sllWarning, 'Log.WsText/Log.WsBinary ignored: %', [ignored]);
end;

end.
