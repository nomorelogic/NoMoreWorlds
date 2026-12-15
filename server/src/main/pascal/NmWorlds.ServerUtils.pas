{ This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

  Copyright (c) 2026 Basso Marcello (aka nomorelogic)
  https://github.com/nomorelogic/NoMoreWorlds }

unit NmWorlds.ServerUtils;

{$mode ObjFPC}{$H+}
{$I NmWorlds.inc}

interface

uses
  Classes, SysUtils
  ;


Type
  TNoMoreWorldsConfig = record
    Name: string;           // Application name
    Release: string;        // release
    Descr: string;          // description
    Port: string;           // e.g. 9001
    InstallRoot: string;    // parent of the executable folder (bin/ or target/)
    IsPortable: boolean;    // True = <install dir>/etc/portable exists
    DataStoreType: string;  // storage type: 'Fs' (file system) | 'Db' (database *FROZEN*)
    ResDir: string;         // resources folder: read only data
    DataDir: string;        // data folder: snapshots, id_game counter (server need write permission)
    Lang: string;           // server language (Server.Lang): '' or 'en' = English, 'it', ...
    PortFirst: integer;     // dedicated host port range: from port
    PortLast: integer;      // dedicated host port range: to port
    MaxGames: integer;      // max parallel games in server
    LogDir: string;         // log folder: <Log.Dir>/<port>/
  end;

  {$IFNDEF NMZ_DBPG_FREEZED}
  // database paramaters
  TDbConfParams = record
    DbHost: string;
    DbPort: string;
    DbName: string;
    DbUser: string;
    DbPass: string;
  end;
  {$ENDIF}

  // file system utils
  //

  { TNmzFileUtils }

  TNmzFileUtils = class
  private

  public
     class function GetSystemCfgName: string; // get system config file name
     class function GetUserCfgName: string;   // get user configfile name
  public
     class function GetConfigName(const ACfg: TNoMoreWorldsConfig; var SearchedCfg: string): string;
     class procedure ReadConfig(var ACfg: TNoMoreWorldsConfig);
  end;



var NmzConfig: TNoMoreWorldsConfig;
    {$IFNDEF NMZ_DBPG_FREEZED}
    NmzDbConf: TDbConfParams;
    {$ENDIF}

implementation

uses
  {$ifdef UNIX} BaseUnix, {$endif}
  {$ifdef MSWINDOWS} Windows, {$endif}
  mormot.core.base,
  mormot.core.log,
  NmWorlds.I18n,
  NmWorlds.Log;

const
  APP_NAME        = 'NoMoreWorlds';
  DEFAULT_MACRO   = '[default]';
  PORTABLE_MARKER = 'portable';  // <install dir>/etc/portable

var sCfgName, s: string;
    sCfgSearched: string;          // .cfg files looked for, for the startup line
    sl : TStringList;
    cfgFound: boolean;
    langDir: string;               // folder of the .mo translation files
    // cfgResDir, cfgDataDir: string; // cfg: Fs.Resources / Fs.Data
    createDataDir: boolean;        // create data folder only when is default
    // cfgLogDir: string;             // cfg: Log.Dir
    createLogDir: boolean;         // create data folder only when is default
    // logBaseDir: string;            // root log folder (without port subfolder)
    logLevels: TSynLogLevels;
    logDebug: boolean;
    logRotateCount, logRotateKB: integer;
    logWsText, logWsBinary: boolean;
    sLogLevelText: string;         // cfg: Log.Level
    dataDirCreated: boolean;
    port: integer;

// Application name is defined in APP_NAME
function NmzGetAppName: string;
begin
  Result := APP_NAME;
end;

// Configuration errors happen while this unit is still in its initialization:
// Halt from there runs the finalization of a half-initialized program, and
// in debug builds heaptrc then crashes (EAccessViolation after its report).
// So the process ends at once, without finalization: nothing is lost, the
// log is not active yet.
procedure FatalConfig(const aMsg: string);
begin
  WriteLn('CONFIGURATION ERROR: ', aMsg);
  Flush(Output);
{$ifdef MSWINDOWS}
  ExitProcess(1);
{$else}
  FpExit(1);
{$endif}
end;

// server folder, fullpath with trailing delimeter
// (on Linux ParamStr(0) is the real path, symlinks resolved)
function ExeDir: string;
begin
  Result := IncludeTrailingPathDelimiter(ExtractFilePath(ExpandFileName(ParamStr(0))));
end;

// fullpath with solved '..' and trailine delimiter
function NormDir(const aDir: string): string;
begin
  Result := IncludeTrailingPathDelimiter(ExpandFileName(aDir));
end;

// True if aPath is absolute: /... on Linux; X:\... or \\server\... on Windows
function IsAbsolutePath(const aPath: string): boolean;
begin
{$ifdef MSWINDOWS}
  Result := ((Length(aPath) >= 3) and (aPath[2] = ':') and (aPath[3] in ['\', '/']))
    or (Copy(aPath, 1, 2) = '\\');
{$else}
  Result := (aPath <> '') and (aPath[1] = '/');
{$endif}
end;

// folder from a .cfg key (value not empty and not [default]):
//   portable mode : absolute, or relative to the install dir
//   installed mode: absolute only
function CfgDir(const aKey, aValue: string): string;
begin
  if IsAbsolutePath(aValue) then
    Result := NormDir(aValue)
  else if NmzConfig.IsPortable then
    Result := NormDir(NmzConfig.InstallRoot + aValue)
  else
    FatalConfig(aKey + ' must be an absolute path or ' + DEFAULT_MACRO + ', found: ' + aValue);
end;

// name of the user running the server, for error messages
function UserName: string;
begin
{$ifdef MSWINDOWS}
  Result := SysUtils.GetEnvironmentVariable('USERNAME');
{$else}
  Result := GetEnvironmentVariable('USER');
{$endif}
  if Result = '' then
    Result := '?';
end;

// hint added to folder errors in portable mode
function PortableHint: string;
begin
  if NmzConfig.IsPortable then
    Result := ' - for a system install delete ' + NmzConfig.InstallRoot + 'etc' + PathDelim + PORTABLE_MARKER
  else
    Result := '';
end;

// stops the server if aDir is not writable (checked by creating and
// deleting a file: also covers read-only mounts and group permissions)
procedure CheckWritable(const aWhat, aDir: string);
var
  f: string;
  h: THandle;
begin
  f := aDir + '.nmz-write-test-' + IntToStr(GetProcessID);
  h := FileCreate(f);
  if h = THandle(-1) then
    FatalConfig(Format('%s folder not writable: %s (user %s)%s',
      [aWhat, aDir, UserName, PortableHint]));
  FileClose(h);
  SysUtils.DeleteFile(f);  // qualified: the Windows unit has its own DeleteFile
end;

// [default] data - folder  Windows: AppData\Local\NoMoreWorlds\data\
//                          Linux:   $XDG_DATA_HOME/NoMoreWorlds/data/ or ~/.local/share/NoMoreWorlds/data/
// (data/ subfolder: with an install in ~/.local the resources are in
//  ~/.local/share/NoMoreWorlds/ too)
function DefaultDataDir: string;
begin
{$ifdef MSWINDOWS}
  Result := NormDir(GetAppConfigDir(False) + 'data');
{$else}
  Result := GetEnvironmentVariable('XDG_DATA_HOME');
  if Result = '' then
    Result := GetUserDir + '.local' + PathDelim + 'share';
  Result := NormDir(IncludeTrailingPathDelimiter(Result) + APP_NAME + PathDelim + 'data');
{$endif}
end;

// [default] resources folder: first valid
//   [ExePath]/resources                 (all in one folder: Windows, /opt/NoMoreWorlds)
//   [ExePath]/../share/NoMoreWorlds    (Linux standard folders: /usr/bin -> /usr/share)
function DefaultResDir: string;
var
  c1, c2: string;
begin
  Result := '';
  c1 := NormDir(ExeDir + 'resources');
  c2 := NormDir(ExeDir + '..' + PathDelim + 'share' + PathDelim + APP_NAME);
  if DirectoryExists(c1) then
    Result := c1
  else if DirectoryExists(c2) then
    Result := c2
  else
    FatalConfig('resources folder not found: ' + c1 + ' and ' + c2);
end;

// [default] log folder - Windows: AppData\Local\NoMoreWorlds\log\
//                        Linux:   $XDG_STATE_HOME/NoMoreWorlds/log/ or ~/.local/state/NoMoreWorlds/log/
function DefaultLogDir: string;
begin
{$ifdef MSWINDOWS}
  Result := NormDir(GetAppConfigDir(False) + 'log');
{$else}
  Result := GetEnvironmentVariable('XDG_STATE_HOME');
  if Result = '' then
    Result := GetUserDir + '.local' + PathDelim + 'state';
  Result := NormDir(IncludeTrailingPathDelimiter(Result) + APP_NAME + PathDelim + 'log');
{$endif}
end;




// startup log line: in console and log
procedure StartupLine(const AText: string);
begin
  WriteLn(AText);
  TNmzLog.Add.Log(sllInfo, AText);
end;

// .cfg, integer key: missing | empty = ADefault;
//                    out of range | NaN = fatal error
function CfgInt(AList: TStringList; const AKey: string;
  ADefault, AMin, AMax: integer): integer;
var
  v: string;
begin
  v := Trim(AList.Values[AKey]);
  if v = '' then
    Exit(ADefault);
  if not TryStrToInt(v, Result) or (Result < AMin) or (Result > AMax) then
    FatalConfig(Format('%s must be an integer between %d and %d, found: %s',
      [AKey, AMin, AMax, v]));
end;

// .cfg, boolean key: 0|1, missing | empty = False
function CfgBool(AList: TStringList; const AKey: string): boolean;
var
  v: string;
begin
  v := Trim(AList.Values[AKey]);
  Result := v = '1';
  if (v <> '') and (v <> '0') and (v <> '1') then
    FatalConfig(AKey + ' must be 0 or 1, found: ' + v);
end;

{ TNmzFileUtils }

class function TNmzFileUtils.GetConfigName(const ACfg: TNoMoreWorldsConfig;
  var SearchedCfg: string): string;

  // adds aName to the searched list; True if the file exists
  function _AddSearched(const aName: string): boolean;
  begin
    if SearchedCfg <> '' then
      SearchedCfg += ', ';
    SearchedCfg += aName;
    Result := FileExists(aName);
  end;

var aName: string;
begin
  Result := '';

  // portable : <install dir>/etc/NoMoreWorlds.cfg only
  // installed: user configuration, then system configuration (first found)
  if ACfg.IsPortable then begin
    aName := ACfg.InstallRoot + 'etc' + PathDelim + APP_NAME + '.cfg';
    if _AddSearched(aName) then
      Result := aName;
  end
  else begin
    aName := GetUserCfgName;
    if _AddSearched(aName) then
      Result := aName
    else begin
      aName := GetSystemCfgName;
      if _AddSearched(aName) then
        Result := aName;
    end;
  end;
end;

class procedure TNmzFileUtils.ReadConfig(var ACfg: TNoMoreWorldsConfig);

   procedure _ReadFsConfig;
   begin
     // file system folders (when Server.Data=Fs)
     //   [default] portable : <install dir>/share/NoMoreWorlds, <install dir>/data
     //   [default] installed: DefaultResDir, DefaultDataDir

     // ---------------------------------------------------------
     // RESOURCES
     // ---------------------------------------------------------

       if (ACfg.ResDir = '') or SameText(ACfg.ResDir, DEFAULT_MACRO) then begin
         if ACfg.IsPortable then
           ACfg.ResDir := NormDir(ACfg.InstallRoot + 'share' + PathDelim + APP_NAME)
         else
           ACfg.ResDir := DefaultResDir;
       end
       else
         ACfg.ResDir := CfgDir('Fs.Resources', ACfg.ResDir);

       if (ACfg.DataDir = '') or SameText(ACfg.DataDir, DEFAULT_MACRO) then begin
         if ACfg.IsPortable then
           ACfg.DataDir := NormDir(ACfg.InstallRoot + 'data')
         else
           ACfg.DataDir := DefaultDataDir;
         createDataDir := True;
       end
       else begin
         ACfg.DataDir := CfgDir('Fs.Data', ACfg.DataDir);
         createDataDir := False;
       end;

       if not DirectoryExists(ACfg.ResDir) then
         FatalConfig('resources folder not found: ' + ACfg.ResDir);

       // ---------------------------------------------------------
       // DATA
       // ---------------------------------------------------------
       if not DirectoryExists(ACfg.DataDir) then begin
         if not createDataDir then
           FatalConfig('data folder not found: ' + ACfg.DataDir);
         if not ForceDirectories(ACfg.DataDir) then
           FatalConfig(Format('unable to create data folder: %s (user %s)%s',
             [ACfg.DataDir, UserName, PortableHint]));
         dataDirCreated := True;  // to log after SetupLog
       end;
       CheckWritable('data', ACfg.DataDir);

   end; // _ReadFsConfig

   procedure _ReadDbConfig;
   begin
       // Db config is not yet implemented
       ACfg.ResDir := '';
       ACfg.DataDir := '';
   end; // _ReadDbConfig

   procedure _ReadPort;
   begin
       // port: now from Server.Port (parameter --port will come)

       if not TryStrToInt(Trim(ACfg.Port), port) or (port < 1) or (port > 65535) then
         FatalConfig('Server.Port must be an integer between 1 and 65535, found: ' + ACfg.Port);
       ACfg.Port := IntToStr(port);
       if ACfg.PortFirst > ACfg.PortLast then
         FatalConfig(Format('Server.PortFirst (%d) must be <= Server.PortLast (%d)',
           [ACfg.PortFirst, ACfg.PortLast]));
   end; // _ReadPort

   procedure _ReadLog;
   begin
       // log folder: <base>/<port>/
       //   [default] portable : <install dir>/log
       //   [default] installed: DefaultLogDir
       if (ACfg.LogDir = '') or SameText(ACfg.LogDir, DEFAULT_MACRO) then begin
         if ACfg.IsPortable then
           ACfg.LogDir := NormDir(ACfg.InstallRoot + 'log')
         else
           ACfg.LogDir := DefaultLogDir;
         createLogDir := True;
       end
       else begin
         ACfg.LogDir := CfgDir('Log.Dir', ACfg.LogDir);
         createLogDir := False;
       end;
       if not DirectoryExists(ACfg.LogDir) and not createLogDir then
         FatalConfig('log folder not found: ' + ACfg.LogDir);
       ACfg.LogDir := NormDir(ACfg.LogDir + ACfg.Port);
       if not ForceDirectories(ACfg.LogDir) then
         FatalConfig(Format('unable to create log folder: %s (user %s)%s',
           [ACfg.LogDir, UserName, PortableHint]));
       CheckWritable('log', ACfg.LogDir);
   end; // _ReadLog


begin

  case lowercase(ACfg.DataStoreType) of
     'fs': begin
             _ReadFsConfig;
             ACfg.DataStoreType := 'Fs';
     end;
     'db': begin
             _ReadDbConfig;
             ACfg.DataStoreType := 'Db';
     end
  else
     FatalConfig('Server.Data must be Fs or Db, found: ' + ACfg.DataStoreType);
  end;

  _ReadPort;
  _ReadLog;


end;

class function TNmzFileUtils.GetSystemCfgName: string;
begin
  // system configuration file
  // - Windows: GetAppConfigDir(True) = C:\ProgramData\NoMoreWorlds\NoMoreWorlds.cfg
  // - Linux:   /etc/NoMoreWorlds/NoMoreWorlds.cfg
  {$ifdef MSWINDOWS}
    Result := GetAppConfigDir(True) + APP_NAME + '.cfg';
  {$else}
    Result := '/etc/' + APP_NAME + PathDelim + APP_NAME + '.cfg';
  {$endif}
end;

class function TNmzFileUtils.GetUserCfgName: string;
begin
  // user configuration file - Windows: AppData\Local\NoMoreWorlds\NoMoreWorlds.cfg
  //                           Linux:   $XDG_CONFIG_HOME/NoMoreWorlds/NoMoreWorlds.cfg
  //                                    or ~/.config/NoMoreWorlds/NoMoreWorlds.cfg
  {$ifdef MSWINDOWS}
    Result := GetAppConfigDir(False) + APP_NAME + '.cfg';
  {$else}
    Result := GetEnvironmentVariable('XDG_CONFIG_HOME');
    if Result = '' then
      Result := GetUserDir + '.config';
    Result := IncludeTrailingPathDelimiter(Result) + APP_NAME + PathDelim + APP_NAME + '.cfg';
  {$endif}
end;

initialization

  OnGetApplicationName := @NmzGetAppName;

  // Server configuration
  NmzConfig.InstallRoot := '';
  NmzConfig.Name := APP_NAME;
  NmzConfig.Release := '0.1.1';
  NmzConfig.Descr := 'unknown';
  NmzConfig.Port := '9001';
  NmzConfig.DataStoreType := 'Fs';
  cfgFound := False;
  // cfgResDir := '';
  // cfgDataDir := '';
  NmzConfig.PortFirst := 9001;
  NmzConfig.PortLast := 9100;
  NmzConfig.MaxGames := 3;
  // cfgLogDir := '';
  logLevels := LOG_NFO;
  logDebug := False;
  logRotateCount := 5;
  logRotateKB := 10240;
  logWsText := False;
  logWsBinary := False;
  sLogLevelText := 'info';
  dataDirCreated := False;


  // database configuration
  {$IFNDEF NMZ_DBPG_FREEZED}
  NmzDbConf.DbHost := '';
  NmzDbConf.DbPort := '';
  NmzDbConf.DbName := '';
  NmzDbConf.DbUser := '';
  NmzDbConf.DbPass := '';
  {$ENDIF}

  NmzConfig.InstallRoot := NormDir(ExeDir + '..');
  // mode: portable if <install dir>/etc/portable exists
  //                   (development tree and portable install)
  //       installed otherwise

  // this is ok on posix os but fails on windows (concatenation with different codepages)
  // NmzConfig.IsPortable := FileExists(NmzConfig.InstallRoot + 'etc' + PathDelim + PORTABLE_MARKER);
  s:=NmzConfig.InstallRoot + 'etc' + PathDelim + PORTABLE_MARKER;
  NmzConfig.IsPortable := FileExists( s );

  // configuration file, first found:
  //   portable : <install dir>/etc/NoMoreWorlds.cfg only
  //   installed: user configuration, then system configuration
  sCfgSearched := '';
  sCfgName := TNmzFileUtils.GetConfigName(NmzConfig, sCfgSearched);
  cfgFound := sCfgName<> '';

  if cfgFound then begin
    sl := TStringList.Create;
    try
      sl.LoadFromFile(sCfgName);

      s := sl.Values['Server.Port'];
      if s <> '' then
         NmzConfig.Port := s;

      s := sl.Values['Server.Desc'];
      if s <> '' then
         NmzConfig.Descr := s;

      s := Trim(sl.Values['Server.Data']);
      if s <> '' then
         NmzConfig.DataStoreType := s;

      NmzConfig.Lang := Trim(sl.Values['Server.Lang']);

      // missing key = [default]
      NmzConfig.ResDir := Trim(sl.Values['Fs.Resources']);
      NmzConfig.DataDir := Trim(sl.Values['Fs.Data']);

      NmzConfig.PortFirst := CfgInt(sl, 'Server.PortFirst', 9001, 1, 65535);
      NmzConfig.PortLast := CfgInt(sl, 'Server.PortLast', 9100, 1, 65535);
      NmzConfig.MaxGames := CfgInt(sl, 'Server.MaxGames', 3, 1, MaxInt);

      NmzConfig.LogDir := Trim(sl.Values['Log.Dir']);
      s := Trim(sl.Values['Log.Level']);
      if s <> '' then begin
        if not LogLevelFromText(s, logLevels, logDebug) then
          FatalConfig('Log.Level must be critical, error, warning, info or debug, found: ' + s);
        sLogLevelText := s;
      end;
      logRotateCount := CfgInt(sl, 'Log.RotateFileCount', 5, 0, 1000);
      logRotateKB := CfgInt(sl, 'Log.RotateFileSizeKB', 10240, 1, MaxInt);
      logWsText := CfgBool(sl, 'Log.WsText');
      logWsBinary := CfgBool(sl, 'Log.WsBinary');

      {$IFNDEF NMZ_DBPG_FREEZED}
      s := sl.Values['Db.Host'];
      if s <> '' then
         NmzDbConf.DbHost := s;

      s := sl.Values['Db.Port'];
      if s <> '' then
         NmzDbConf.DbPort := s;

      s := sl.Values['Db.Name'];
      if s <> '' then
         NmzDbConf.DbName := s;

      s := sl.Values['Db.User'];
      if s <> '' then
         NmzDbConf.DbUser := s;

      s := sl.Values['Db.Pass'];
      if s <> '' then
         NmzDbConf.DbPass := s;
      {$ENDIF}

    finally
      sl.Free;
    end;

  end;


  TNmzFileUtils.ReadConfig(NmzConfig);

  // activate log
  SetupLog(NmzConfig.LogDir,
    ChangeFileExt(ExtractFileName(ParamStr(0)), '') + '-' + NmzConfig.Port,
    logLevels, logDebug, logRotateCount, logRotateKB, logWsText, logWsBinary);

  // message translation: - after .cfg is loaded and all folders are detected
  //                      - before resourcestrings usage (see NmWorlds.I18n).
  // Translation files (.mo):
  //   portable : <install dir>/languages
  //   installed: <resources>/languages, thus only when Server.Data=Fs
  // fatal errors before here can't be translated
  if NmzConfig.IsPortable then
    langDir := NormDir(NmzConfig.InstallRoot + 'languages')
  else if NmzConfig.ResDir <> '' then
    langDir := NmzConfig.ResDir + 'languages' + PathDelim
  else
    langDir := '';
  if (NmzConfig.Lang <> '') and (langDir <> '') then
    if not LoadTranslation(langDir, NmzConfig.Lang) then
      TNmzLog.Add.Log(sllWarning, 'language "%": translation not found in % - messages in English',
        [NmzConfig.Lang, langDir]);

  // startup log: in console and log (required in console)
  StartupLine(NmzConfig.Name + ' server release ' + NmzConfig.Release + ' starting on port ' + NmzConfig.Port);
  StartupLine('Server name: ' + NmzConfig.Descr);
  if NmzConfig.IsPortable then
    StartupLine('Mode: portable (' + NmzConfig.InstallRoot + ')')
  else
    StartupLine('Mode: installed');
  if cfgFound then
    StartupLine('Config: ' + sCfgName)
  else
    StartupLine('Config: no .cfg (' + sCfgSearched + '), using defaults');
  StartupLine('Storage: ' + NmzConfig.DataStoreType);
  if NmzConfig.Lang <> '' then
    StartupLine('Language: ' + NmzConfig.Lang);
  if NmzConfig.DataStoreType = 'Fs' then begin
    StartupLine('Resources: ' + NmzConfig.ResDir);
    StartupLine('Data: ' + NmzConfig.DataDir);
  end;
  StartupLine('Log: ' + NmzConfig.LogDir + ' (level ' + LowerCase(Trim(sLogLevelText)) + ')');
  if dataDirCreated then
    TNmzLog.Add.Log(sllInfo, 'data folder created: %', [NmzConfig.DataDir]);
  if (port < NmzConfig.PortFirst) or (port > NmzConfig.PortLast) then
    TNmzLog.Add.Log(sllWarning, 'port % is outside the range Server.PortFirst..Server.PortLast (%..%)',
      [port, NmzConfig.PortFirst, NmzConfig.PortLast]);

  // WriteLn('1:', GetAppConfigDir(True));
  // WriteLn('1.1:', ApplicationName);
  // WriteLn('2:', GetAppConfigDir(False));
  // WriteLn('3:', GetAppConfigFile(True));
  // WriteLn('4:', GetAppConfigFile(False));

finalization

end.

