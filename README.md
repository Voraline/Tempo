# Tempo

Entity replication for Roblox built around Parallel Luau. Server entities and player characters are sampled, filtered, encoded, decoded and interpolated inside Actor workers, so the main thread only touches the engine in a few batched calls.

## How it works

**Server.** Entities are sharded across `WorkerCount` Actors by id. Each worker, in parallel, reads its parts, detects change against two reference states (near and far), filters per player by distance, encodes each changed entity once, and assembles per-player packets by memory copy. Only the final `FireClient` calls run serially, in one batch per worker per tick.

**Client.** Each worker receives its own shard's `UnreliableRemoteEvent` directly with `ConnectParallel`, so decoding never touches the main thread. Every frame the workers interpolate in parallel and apply the results in one serial section with `BulkMoveTo`. Idle entities cost nothing: only entities with unsettled snapshots are stepped, and a frame with no movement never synchronizes.

**Player characters.** Each client reports its own root part at `TickRate`. The server validates the report against the part's real position and velocity, then relays it to nearby players. If reports stop, the server falls back to sampling the part itself.

**Interpolation.** Hermite position interpolation with clamped tangents, shortest-path yaw or normalized quaternion lerp, per-entity adaptive delay (smoothed latency plus send interval plus twice the jitter), slew-limited so playback speed never changes by more than 10 percent, and a synthetic rest snapshot so entities that start moving after being idle do not glide.

**Interest management.** Two tiers. Entities inside `NearDistance` update every tick, entities out to `FarDistance` update every `FarStride` ticks. Newly visible entities are sent once with a teleport flag so they snap into place.

**Lag compensation.** Every changed sample is written to a `SharedTable` ring, so `GetCFrameAt` works synchronously from the main thread.

**Wire format.** Every encoding is stateless, so a lost or reordered packet never corrupts later ones. Entries are grouped under a 4 byte header (16-bit millisecond timestamp, flags, count) and chunked to stay under 900 bytes. Ids up to 255 use 1 byte, otherwise 2. Positions use 3 bytes per axis at 1/64 stud, or 2 bytes per axis when a world is configured and the entity is inside it. Rotation is 2 bytes for yaw or 4 bytes for a smallest-three quaternion. Relayed player entries add 1 byte of age. A typical player update is 10 to 14 bytes.

## Install

Rojo: sync `src` as a ModuleScript named `Tempo` into `ReplicatedStorage`. Wally: `tempo = "yourname/tempo@0.1.0"` after publishing.

## Use

```lua
local Tempo = require(game.ReplicatedStorage.Tempo)

Tempo.Start()
```

Call `Start` on both server and client. Server first is not required, the client waits for the remotes.

```lua
local Handle = Tempo.Register(NpcRootPart, { Lock = true })

Handle:Teleport(CFrame.new(0, 10, 0))
Handle:Pause()
Handle:Resume()
Handle:SetOwner(Player)
Handle:Destroy()

local Rewound = Handle:GetCFrameAt(Tempo.Now() - 0.15)
```

Client:

```lua
local RenderTime = Tempo.GetRenderTime(NpcRootPart)
```

Send `RenderTime` to the server with a hit request and pass it to `GetCFrameAt` to rewind to what the shooter saw.

### Options

| Option | Default | Meaning |
| --- | --- | --- |
| `Owner` | none | Player who simulates the part and reports it |
| `Full` | false | Full 3D rotation instead of yaw only |
| `Lock` | false | Weld to a hidden locker so Roblox stops replicating the part natively |
| `Direct` | auto | Set `CFrame` per part instead of `BulkMoveTo`. Auto is on when the part has joints |
| `Paused` | false | Register without sampling |

### Config

Pass overrides to `Tempo.Start`: `WorkerCount`, `TickRate`, `NearDistance`, `FarDistance`, `LeaveMargin`, `FarStride`, `PositionEpsilon`, `RotationEpsilon`, `MinBuffer`, `MaxBuffer`, `SnapshotCapacity`, `HistorySeconds`, `ReportTolerance`, `ReportSpeedFactor`, `ReportTimeout`, `ClockInterval`, `TrackCharacters`, `Broadcast`, `WorldOriginX`, `WorldOriginY`, `WorldOriginZ`, `WorldRadius`. The client takes `WorkerCount` and `TickRate` from the server.

Characters are registered automatically unless `TrackCharacters = false`.

### Compact world

Set a center and a radius and every entity inside it uses 2 bytes per axis instead of 3, about a quarter fewer bytes per update. Anything outside the radius falls back to the full encoding automatically, per entity, so nothing breaks if something leaves the area.

```lua
Tempo.Start({ WorldOriginX = 0, WorldOriginY = 0, WorldOriginZ = 0, WorldRadius = 512 })
```

The radius applies per axis. At 512 the precision is the same 1/64 stud as the full encoding. Larger radii are coarser: the step is the radius divided by 32767, so 2048 gives 1/16 stud. The client reads the same values from the server automatically.

### Broadcast mode

`Tempo.Start({ Broadcast = true })` is meant for small games where everyone can see everything. The worker skips distance tiers and per-player filtering, encodes each changed entity once, and sends one packet to every client with `FireAllClients`. Clients already ignore updates for their own entity. Players who join late, or who have not yet seen an entity, get a one-time full-state packet so idle entities are not missed. The cost is that each client also receives its own entity's updates, about 5 percent more download in the benchmark. The distance options are ignored while it is on.

## Notes

- Register the root part of a model. Yaw-only entities lose pitch and roll, use `Full` for those.
- `Lock` expects unanchored physics parts. Anchored parts moved by script still replicate natively.
- Character parts keep Roblox's native replication in the background and Tempo overrides the CFrame each frame on other clients.

## Tests

`LUAU=/path/to/luau ./tests/Run.sh` runs the codec, snapshot, interpolation and estimator tests under the Luau CLI, in both interpreter and native codegen modes.

## Bandwidth benchmark

`LUAU=/path/to/luau ./bench/Run.sh` simulates 20 players and 1 monster for 120 seconds and counts bytes on the wire for Tempo and for a port of Chrono's byte-writing and routing logic. Tempo's side uses the real Codec and the same bin and packet logic as the server worker. Chrono's side uses real `buffer` writes with the layouts from Chrono's `Sender.luau`, `Client/Sender.luau` and Replicate files. It models payload bytes and packet counts only. It does not model Roblox's per-packet transport overhead, one-time join messages, or the native replication that keeps running underneath characters in both libraries.
