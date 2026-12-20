# NoMoreWorlds - message flow

How the server handles what arrives on its port (one port per server,
default 9001). Dashed boxes are planned, not implemented yet.

```mermaid
flowchart TD
    C([Client]) -->|TCP connection| SRV

    subgraph SRV["TWebSocketServer (mORMot2) - ServerMain"]
        REQ{"WebSocket upgrade?<br/>(Sec-WebSocket-Protocol: nomoreworlds)"}
    end

    REQ -->|no: plain HTTP| ONREQ["OnRequest<br/>(not assigned: mORMot replies 404)"]
    ONREQ -.->|planned| API["HTTP API, same port<br/>auth, game list, join check, admin"]

    REQ -->|yes| CONN["TGameManager.HandleClientConnect<br/>(OnWebSocketConnect): log only"]
    CONN --> FRAME

    FRAME["mORMot: TWebSocketProtocolChat.ProcessIncomingFrame<br/>(exceptions in the callback are swallowed)"] --> ONFRAME

    ONFRAME{"TWorldsWsProtocol.OnFrame<br/>Frame.opcode"}
    ONFRAME -->|focBinary| BIN["log warning: not handled<br/>(reserved for future use)"]
    ONFRAME -->|focText| HC

    HC{"TWorldsWsProtocol.HandleCommand<br/>JSON field cmd (engine)"}
    HC -->|missing / not JSON| ERRI["reply: event error<br/>invalid message"]
    HC -->|join| HJ["HandleJoinCommand"]
    HC -->|leave| ERRL["reply: event error<br/>not implemented (reserved)"]
    HC -->|any other| HG{"FindClientGame"}

    HJ --> HJ1["RemoveClientFromAllGames<br/>(TGame.ClientLeft: the game releases what the client held)"]
    HJ1 --> HJ2{"FindGame(game)"}
    HJ2 -->|found| HJ3["TGame.ClientJoined<br/>reply: TGame.BuildJoinJson<br/>event join, ok true, state"]
    HJ2 -->|not found| HJ4["reply: event join, ok false"]

    HG -->|no game joined| ERRG["reply: event error<br/>join a game first"]
    HG -->|found| GHC{"TGame.HandleCommand<br/>(game lock) -> DoHandleCommand"}
    GHC -->|False| ERRU["reply: event error<br/>unknown command"]
    GHC -->|True| GR["reply built by the game<br/>(sent after the lock is released)"]

    subgraph NMZ["NoMoreZombies: TGameOf_NoMoreZombies.DoHandleCommand"]
        ZC["control: TakeControl<br/>event control, ok true / false + reason"]
        ZR["release: event release (always)"]
        ZI["input: turn/gait + SetInput<br/>no reply if accepted, event input ok false if refused"]
    end
    GR --> ZC
    GR --> ZR
    GR --> ZI

    C -.->|connection closed| DISC["TGameManager.HandleClientDisconnect<br/>(OnWebSocketDisconnect)<br/>RemoveClientFromAllGames -> TGame.ClientLeft"]

    classDef planned stroke-dasharray: 5 5
    class API planned
```

## Server to client

Replies above go through `TGameManager.SendToClient` (one text frame to one
connection). Every text frame sent by the server has an `"event"` key. The
server also sends without a request:

| Sender | Frame | When | Content |
|---|---|---|---|
| `TTickThread` -> `TGameManager.TickAll` | binary | every tick (~20 per second), only to the observers of each game, only for games with `has_tick` | 16-byte header (below), then the game payload (`TGame.BuildTickPayload`; NoMoreZombies: `TEntityUpdate`, 14 bytes per creature, see `NoMoreZombies.Protocol`) |
| `TGameManager.NotifyGameClients` | text | game paused or dropped from the console | `{"event":"paused","game":N}` / `{"event":"dropped","game":N}` |

### Binary frame header

Written by the engine for every world kind (`SharedSources/NmWorlds.FrameHeader.pas`),
16 bytes, little-endian:

| Offset | Type | Field | Meaning |
|---|---|---|---|
| 0 | UInt8 | `header_version` | 1; changes only for an incompatible layout |
| 1 | UInt8 | `frame_type` | 1 = tick; other values reserved |
| 2 | UInt16 | `header_size` | 16; the payload starts here (fields may be appended) |
| 4 | UInt32 | `id_game` | the game of the frame: clients drop frames of another game |
| 8 | Float64 | `game_time` | game seconds since the start (`elapsed_time * time_scale`) |

The world kind and the payload version are not in the frame: they arrive
once, in the join reply.

## Commands (client to server, text frames)

Handled by the engine, for every world kind:

| `cmd` | Fields | Reply |
|---|---|---|
| `join` | `game` | `{"event":"join","ok":true,"game":N,"world":N,"kind":"..","payload_version":N,"game_start_at":"hh:mm","state":{...}}` or `{"event":"join","ok":false,"game":N,"reason":..}` |
| `leave` | - | reserved, not implemented yet: `{"event":"error",...}` |

Any other command goes to the game the client joined (`TGame.HandleCommand`).
Refusals by the engine: `{"event":"error","cmd":..,"reason":..}` with reason
`invalid message` (not a JSON object or no `cmd`), `join a game first`,
`unknown command` (the game does not know it), `not implemented` (`leave`).

NoMoreZombies (`TGameOf_NoMoreZombies`, payload_version 1). Join `state`:
`sizeX`, `sizeY`, `creatures` (`id`, `name`, `species`, `infectStatus`,
`controlState`, `x`, `y`, `z`, `health`).

| `cmd` | Fields | Reply |
|---|---|---|
| `control` | `id` (creature) | `{"event":"control","ok":true\|false,"id":N[,"reason":...]}` |
| `release` | - | `{"event":"release","id":N}` (0 if nothing was controlled) |
| `input` | `turn` (-1, 0, 1), `gait` (0, 1, 2) | none if accepted, `{"event":"input","ok":false,"reason":...}` if refused |
