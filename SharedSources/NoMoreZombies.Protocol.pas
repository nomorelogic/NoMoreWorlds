{ This Source Code Form is subject to the terms of the Mozilla Public
  License, v. 2.0. If a copy of the MPL was not distributed with this
  file, You can obtain one at https://mozilla.org/MPL/2.0/.

  Copyright (c) 2026 Basso Marcello (aka nomorelogic)
  https://github.com/nomorelogic/NoMoreWorlds }

unit NoMoreZombies.Protocol;

{$mode objfpc}{$H+}

interface

const
  // Z scale factor: decimeter precision, usable range +-3276.7 m
  Z_SCALE = 0.1;

  // Heading is an angle (0..2*Pi) quantized to one byte: 128 steps,
  // ~2.8 degrees resolution. 128, not 127: these are equal steps on a
  // circle (like a clock: 12 positions, not 11), not a linear range
  // 0..127 - dividing by 127 would waste the last value by mapping it
  // back to 0 degrees.
  HEADING_STEPS = 128;

type
  // *control* state of the entity (who drives it), not the infection
  // state: that one lives in TCreature.IdInfectStatus (cold data, not in
  // the binary stream).
  TControlState = (csActive, csDormant, csAI);

  // Binary layout of the high frequency entity state stream.
  // 14 bytes: EntityId(2) + X(4) + Y(4) + Z(2, fixed point) + Health(1)
  // + Heading(1, fixed point). ControlState, like species and infection
  // state, is NOT here: it changes rarely (connection/disconnection/
  // AI takeover), not at every tick - it travels as JSON (join snapshot,
  // events) instead of bloating the high frequency packet. Heading instead
  // changes as often as the position, so it stays here.
  // See TCreature in NoMoreZombies.Game.pas for the actual "hot" data and
  // TControlState above for the possible values.
  TEntityUpdate = packed record
    EntityId: Word;
    {$IFDEF PAS2JS}
    X:        Double;  // pas2js does not implement Single (JS has only one
    Y:        Double;  // number type) - fixed byte packing is not needed
                        // here anyway: the viewer reads field by field via
                        // TJSDataView, it does not cast memory
    {$ELSE}
    X:        Single;
    Y:        Single;
    {$ENDIF}
    Z:        SmallInt;
    Health:   Byte;
    Heading:  Byte;   // fixed point, unit 2*Pi/HEADING_STEPS radians
  end;
  PEntityUpdate = ^TEntityUpdate;

  TEntityUpdateArray = array of TEntityUpdate;

{$IFNDEF PAS2JS}
// clamps Value to the SmallInt range, instead of letting Round(...)
// overflow silently if an entity goes beyond the expected limits
// (physics bug, failed teleport, etc.)
// Server side only: the viewer never encodes Z, it only reads it.
function ClampToSmallInt(const Value: Integer): SmallInt;

// Single -> SmallInt fixed point: server side only (outgoing encoding)
function ZToFixed(const Value: Single): SmallInt; inline;
{$ENDIF}

// SmallInt fixed point -> floating point: used on both sides (the
// viewer uses it to show the received Z)
{$IFDEF PAS2JS}
function ZFromFixed(const Value: SmallInt): Double; inline;
{$ELSE}
function ZFromFixed(const Value: SmallInt): Single; inline;
{$ENDIF}

{$IFNDEF PAS2JS}
// radians -> Byte fixed point: server side only (outgoing encoding).
// Unlike Z, Heading is circular: a negative angle or one above 2*Pi is
// still valid (Cos/Sin are periodic), so it is wrapped into [0, 2*Pi)
// before quantizing, otherwise the same visual angle would be encoded
// differently depending on how many reflections it has accumulated.
function HeadingToFixed(const aRadians: Single): Byte;
{$ENDIF}

// Byte fixed point -> radians: used on both sides (the viewer uses it
// to draw the direction, e.g. the "eyes" on the circle)
{$IFDEF PAS2JS}
function HeadingFromFixed(const aValue: Byte): Double; inline;
{$ELSE}
function HeadingFromFixed(const aValue: Byte): Single; inline;
{$ENDIF}

{$IFNDEF PAS2JS}
// Builds the binary payload of an entity snapshot (payload_version 1).
// No counter: just the sequence of fixed-length records. On the wire it
// follows the engine frame header (NmWorlds.FrameHeader): the client skips
// header_size bytes and gets the entity count from
// (frame length - header_size) div SizeOf(TEntityUpdate).
// It lives here, next to the TEntityUpdate layout it serializes (used by
// TGameManager.TickAll).
// Server side only: it casts a pointer over memory, meaningless in the
// pas2js JavaScript object model - and the viewer never builds packets,
// it only receives them.
function BuildSnapshotPayload(const Entities: TEntityUpdateArray): RawByteString;
{$ENDIF}

implementation

{$IFNDEF PAS2JS}
function ClampToSmallInt(const Value: Integer): SmallInt;
begin
  if Value > 32767 then
    Result := 32767
  else if Value < -32768 then
    Result := -32768
  else
    Result := Value;
end;

function ZToFixed(const Value: Single): SmallInt;
begin
  Result := ClampToSmallInt(Round(Value / Z_SCALE));
end;
{$ENDIF}

{$IFDEF PAS2JS}
function ZFromFixed(const Value: SmallInt): Double;
{$ELSE}
function ZFromFixed(const Value: SmallInt): Single;
{$ENDIF}
begin
  Result := Value * Z_SCALE;
end;

{$IFNDEF PAS2JS}
function HeadingToFixed(const aRadians: Single): Byte;
var
  normalized: Single;
  steps: Integer;
begin
  normalized := aRadians;
  while normalized < 0 do
    normalized := normalized + 2 * Pi;
  while normalized >= 2 * Pi do
    normalized := normalized - 2 * Pi;

  steps := Round(normalized / (2 * Pi) * HEADING_STEPS);
  if steps >= HEADING_STEPS then
    steps := 0;  // a full turn goes back to 0, not to an out-of-range step
  Result := Byte(steps);
end;
{$ENDIF}

{$IFDEF PAS2JS}
function HeadingFromFixed(const aValue: Byte): Double;
{$ELSE}
function HeadingFromFixed(const aValue: Byte): Single;
{$ENDIF}
begin
  Result := aValue * (2 * Pi / HEADING_STEPS);
end;

{$IFNDEF PAS2JS}
function BuildSnapshotPayload(const Entities: TEntityUpdateArray): RawByteString;
begin
  if Length(Entities) = 0 then
    Result := ''
  else
    SetString(Result, PAnsiChar(pointer(Entities)),
      Length(Entities) * SizeOf(TEntityUpdate));
end;
{$ENDIF}

end.
