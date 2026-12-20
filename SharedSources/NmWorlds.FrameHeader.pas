{ This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

  Copyright (c) 2026 Basso Marcello (aka nomorelogic)
  https://github.com/nomorelogic/NoMoreWorlds }

unit NmWorlds.FrameHeader;

{$mode objfpc}{$H+}

{ Header that the engine puts in front of every binary WebSocket frame,
  for any world kind. Shared by the server (FPC) and the clients (FPC and
  pas2js). 16 bytes, little-endian:

    offset size type     field
         0    1 UInt8    header_version  FRAME_HEADER_VERSION
         1    1 UInt8    frame_type      FRAME_TYPE_TICK, others reserved
         2    2 UInt16   header_size     FRAME_HEADER_SIZE today
         4    4 UInt32   id_game         game the frame belongs to
         8    8 Float64  game_time       game seconds since the start
                                         (elapsed_time * time_scale)
        16    -          payload         built by the game (TGame)

  Rules:
  - new fields can only be appended: header_size grows, header_version
    does not change, and a client skips header_size bytes to reach the
    payload (it reads the fields it knows, ignores the rest)
  - header_version changes only for an incompatible layout: a client
    drops the frames of a version it does not know
  - a client drops the frames whose id_game is not the game it joined
    (frames of the previous game still in flight after a new join)
  - the world kind and the payload version are not here: they travel
    once, in the join reply ("kind", "payload_version") }

interface

{$IFDEF PAS2JS}
uses
  JS;
{$ENDIF}

const
  FRAME_HEADER_VERSION = 1;
  FRAME_HEADER_SIZE = 16;     // header_size written by this version

  FRAME_TYPE_TICK = 1;        // periodic state of the game (TGame tick)

  // field offsets, for the readers that use a DataView
  FH_OFS_HEADER_VERSION = 0;
  FH_OFS_FRAME_TYPE = 1;
  FH_OFS_HEADER_SIZE = 2;
  FH_OFS_ID_GAME = 4;
  FH_OFS_GAME_TIME = 8;

type
  // decoded header (not a memory layout: see BuildFrameHeader)
  TFrameHeader = record
    HeaderVersion: Byte;
    FrameType: Byte;
    HeaderSize: Word;     // the payload starts at this offset
    IdGame: Cardinal;
    GameTime: Double;
  end;

{$IFNDEF PAS2JS}
// the 16 header bytes, to be followed by the game payload.
// Server side only (the clients never build frames).
function BuildFrameHeader(aFrameType: Byte; aIdGame: Cardinal;
  aGameTime: Double): RawByteString;

// decodes the header of a received frame; False if the frame is shorter
// than the header, header_size is not valid or header_version is unknown
function ReadFrameHeader(const aFrame: RawByteString;
  out aHeader: TFrameHeader): boolean;
{$ELSE}
// same as above, from the ArrayBuffer of a received frame
function ReadFrameHeader(aBuffer: TJSArrayBuffer;
  out aHeader: TFrameHeader): boolean;
{$ENDIF}

implementation

{$IFNDEF PAS2JS}

{$IFDEF ENDIAN_BIG}
  {$ERROR the frame header is little-endian: big-endian targets need conversions}
{$ENDIF}

type
  // memory layout of the 16 bytes (little-endian targets only)
  TFrameHeaderPacked = packed record
    HeaderVersion: Byte;
    FrameType: Byte;
    HeaderSize: Word;
    IdGame: Cardinal;
    GameTime: Double;
  end;
  PFrameHeaderPacked = ^TFrameHeaderPacked;

function BuildFrameHeader(aFrameType: Byte; aIdGame: Cardinal;
  aGameTime: Double): RawByteString;
var
  h: TFrameHeaderPacked;
begin
  h.HeaderVersion := FRAME_HEADER_VERSION;
  h.FrameType := aFrameType;
  h.HeaderSize := FRAME_HEADER_SIZE;
  h.IdGame := aIdGame;
  h.GameTime := aGameTime;
  SetLength(Result, SizeOf(h));
  Move(h, PAnsiChar(Result)^, SizeOf(h));
end;

function ReadFrameHeader(const aFrame: RawByteString;
  out aHeader: TFrameHeader): boolean;
var
  p: PFrameHeaderPacked;
begin
  aHeader := Default(TFrameHeader);
  Result := False;
  if Length(aFrame) < FRAME_HEADER_SIZE then
    Exit;
  p := PFrameHeaderPacked(PAnsiChar(aFrame));
  if p^.HeaderVersion <> FRAME_HEADER_VERSION then
    Exit;
  if (p^.HeaderSize < FRAME_HEADER_SIZE) or (p^.HeaderSize > Length(aFrame)) then
    Exit;
  aHeader.HeaderVersion := p^.HeaderVersion;
  aHeader.FrameType := p^.FrameType;
  aHeader.HeaderSize := p^.HeaderSize;
  aHeader.IdGame := p^.IdGame;
  aHeader.GameTime := p^.GameTime;
  Result := True;
end;

{$ELSE}

function ReadFrameHeader(aBuffer: TJSArrayBuffer;
  out aHeader: TFrameHeader): boolean;
var
  dv: TJSDataView;
begin
  Result := False;
  aHeader.HeaderVersion := 0;
  aHeader.FrameType := 0;
  aHeader.HeaderSize := 0;
  aHeader.IdGame := 0;
  aHeader.GameTime := 0;
  if aBuffer.byteLength < FRAME_HEADER_SIZE then
    Exit;
  dv := TJSDataView.new(aBuffer);
  if dv.getUint8(FH_OFS_HEADER_VERSION) <> FRAME_HEADER_VERSION then
    Exit;
  aHeader.HeaderSize := dv.getUint16(FH_OFS_HEADER_SIZE, True);  // True = little-endian
  if (aHeader.HeaderSize < FRAME_HEADER_SIZE) or
     (aHeader.HeaderSize > aBuffer.byteLength) then
    Exit;
  aHeader.HeaderVersion := FRAME_HEADER_VERSION;
  aHeader.FrameType := dv.getUint8(FH_OFS_FRAME_TYPE);
  aHeader.IdGame := dv.getUint32(FH_OFS_ID_GAME, True);
  aHeader.GameTime := dv.getFloat64(FH_OFS_GAME_TIME, True);
  Result := True;
end;

{$ENDIF}

end.
