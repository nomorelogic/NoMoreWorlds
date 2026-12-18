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

    REQ -->|yes| CONN["TWorldManager.HandleClientConnect<br/>(OnWebSocketConnect): log only"]
    CONN --> FRAME

    FRAME["mORMot: TWebSocketProtocolChat.ProcessIncomingFrame<br/>(exceptions in the callback are swallowed)"] --> ONFRAME

    ONFRAME{"TWorldsWsProtocol.OnFrame<br/>Frame.opcode"}
    ONFRAME -->|focBinary| BIN["log warning: not handled<br/>(reserved for future use)"]
    ONFRAME -->|focText| HC

    HC{"TWorldsWsProtocol.HandleCommand<br/>JSON field cmd"}
    HC -->|join| HJ["HandleJoinCommand"]
    HC -->|control| HCC["HandleControlCommand"]
    HC -->|release| HR["HandleReleaseCommand"]
    HC -->|input| HI["HandleInputCommand"]
    HC -->|other| UNK["log warning: unrecognized command<br/>(no reply)"]

    HJ --> HJ1["RemoveClientFromAllWorlds<br/>(also releases a controlled creature)"]
    HJ1 --> HJ2{"FindGame(game)"}
    HJ2 -->|found| HJ3["TWorld.AddClient<br/>reply: join snapshot (full JSON)"]
    HJ2 -->|not found| HJ4["reply: event join, ok false"]

    HCC --> HCC1{"FindClientWorld<br/>+ TWorld.TakeControl"}
    HCC1 -->|ok| HCC2["reply: event control, ok true"]
    HCC1 -->|refused| HCC3["reply: event control, ok false, reason"]

    HR --> HR1["TWorld.ReleaseControl<br/>reply: event release (always)"]

    HI --> HI1{"turn/gait valid<br/>+ TWorld.SetInput"}
    HI1 -->|ok| HI2["no reply<br/>(effect visible in binary frames)"]
    HI1 -->|refused| HI3["reply: event input, ok false, reason"]

    C -.->|connection closed| DISC["TWorldManager.HandleClientDisconnect<br/>(OnWebSocketDisconnect)<br/>RemoveClientFromAllWorlds"]

    classDef planned stroke-dasharray: 5 5
    class API planned
```

## Server to client

Replies above go through `TWorldManager.SendToClient` (one text frame to one
connection). The server also sends without a request:

| Sender | Frame | When | Content |
|---|---|---|---|
| `TTickThread` -> `TWorldManager.TickAll` | binary | every tick (~20 per second), only to the observers of each game | entity stream (`TEntityUpdate`, 14 bytes per creature, see `NoMoreZombies.Protocol`) |
| `TWorldManager.NotifyGameClients` | text | game paused or dropped from the console | `{"event":"paused","game":N}` / `{"event":"dropped","game":N}` |

## Commands (client to server, text frames)

| `cmd` | Fields | Reply |
|---|---|---|
| `join` | `game` | full snapshot (`game`, `world`, `sizeX`, `sizeY`, `creatures`) or `{"event":"join","ok":false,...}` |
| `control` | `id` (creature) | `{"event":"control","ok":true\|false,"id":N[,"reason":...]}` |
| `release` | - | `{"event":"release","id":N}` (0 if nothing was controlled) |
| `input` | `turn` (-1, 0, 1), `gait` (0, 1, 2) | none if accepted, `{"event":"input","ok":false,"reason":...}` if refused |
