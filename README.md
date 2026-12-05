# Tempo

Entity replication for Roblox built around Parallel Luau. Server entities and player characters are sampled, filtered, encoded, decoded and interpolated inside Actor workers, so the main thread only touches the engine in a few batched calls.

## How it works

**Server.** Entities are sharded across `WorkerCount` Actors by id. Each worker, in parallel, reads its parts, detects change against two reference states (near and far), filters per player by distance, encodes each changed entity once, and assembles per-player packets by memory copy. Only the final `FireClient` calls run serially, in one batch per worker per tick.

**Client.** Each worker receives its own shard's `UnreliableRemoteEvent` directly with `ConnectParallel`, so decoding never touches the main thread. Every frame the workers interpolate in parallel and apply the results in one serial section with `BulkMoveTo`. Idle entities cost nothing: only entities with unsettled snapshots are stepped, and a frame with no movement never synchronizes.

**Player characters.** Each client reports its own root part at `TickRate`. The server validates the report against the part's real position and velocity, then relays it to nearby players. If reports stop, the server falls back to sampling the part itself.

**Interpolation.** Hermite position interpolation with tangents taken from both neighboring snapshots (about 3.5 times less curve error than backward-only tangents in the test), clamped per segment at push time, shortest-path yaw or normalized quaternion lerp, per-entity adaptive delay (smoothed latency plus send interval plus twice the jitter), slew-limited so playback speed never changes by more than 10 percent, and a synthetic rest snapshot so entities that start moving after being idle do not glide.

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
| `SyncHumanoid` | false | Replicate the Humanoid state and disabled-state mask, see below |
| `ShardWith` | none | Handle whose worker shard this entity must share, required for mounting |

### Config

Pass overrides to `Tempo.Start`: `WorkerCount`, `TickRate`, `NearDistance`, `FarDistance`, `LeaveMargin`, `FarStride`, `PositionEpsilon`, `RotationEpsilon`, `MinBuffer`, `MaxBuffer`, `SnapshotCapacity`, `HistorySeconds`, `ReportTolerance`, `ReportSpeedFactor`, `ReportTimeout`, `ClockInterval`, `TrackCharacters`, `Broadcast`, `WorldOriginX`, `WorldOriginY`, `WorldOriginZ`, `WorldRadius`, `MaxExtrapolation`, `MaxExtrapolationDistance`, `MaxRewind`, `RelayBacklog`, `Debug`. The client takes `WorkerCount` and `TickRate` from the server.

Characters are registered automatically unless `TrackCharacters = false`.

### Compact world

Set a center and a radius and every entity inside it uses 2 bytes per axis instead of 3, about a quarter fewer bytes per update. Anything outside the radius falls back to the full encoding automatically, per entity, so nothing breaks if something leaves the area.

```lua
Tempo.Start({ WorldOriginX = 0, WorldOriginY = 0, WorldOriginZ = 0, WorldRadius = 512 })
```

The radius applies per axis. At 512 the precision is the same 1/64 stud as the full encoding. Larger radii are coarser: the step is the radius divided by 32767, so 2048 gives 1/16 stud. The client reads the same values from the server automatically.

### Broadcast mode

`Tempo.Start({ Broadcast = true })` is meant for small games where everyone can see everything. The worker skips distance tiers and per-player filtering, encodes each changed entity once, and sends one packet to every client with `FireAllClients`. Clients already ignore updates for their own entity. Players who join late, or who have not yet seen an entity, get a one-time full-state packet so idle entities are not missed. The cost is that each client also receives its own entity's updates, about 5 percent more download in the benchmark. The distance options are ignored while it is on.

### Late packets and stops

When a packet is late, entities keep moving along their last velocity for up to `MaxExtrapolation` seconds (default 0.1) and at most `MaxExtrapolationDistance` studs (default 4), then hold. When an entity stops, the server sends one extra rest sample with the same position, so the newest velocity is zero and an entity that has stopped never drifts. Player characters send the same rest sample from their client. Every report that arrives between two ticks is relayed, up to `RelayBacklog` per entity per tick, so no player sample is dropped.

### Limits

Report packets are capped at 900 bytes and rate limited per player with a token bucket of four times the tick rate. A client can only report entities it owns, within `ReportTolerance` of the real part, and only in the rotation mode the entity was registered with. `GetCFrameAt` clamps the requested time to the last `MaxRewind` seconds (default 0.5).

### Mounting

Attach one entity to another so clients place it at the parent's interpolated CFrame times an offset. A mounted entity costs no bandwidth.

```lua
local Parent = Tempo.GetHandle(PlayerRoot)
local Weapon = Tempo.Register(WeaponPart, { ShardWith = Parent, Lock = true })

Weapon:SetMount(Parent, CFrame.new(1, 0, -2))
Weapon:ClearMount()
```

A mounted entity must be on the same worker shard as its parent so both are interpolated in the same frame, which is what `ShardWith` does. Chains up to eight deep work and cycles are rejected. Tempo does not move the mounted part on the server. Keep it welded there, and clients will use the parent's smoothed position instead of the native one. Omitting the offset keeps the current relative position. `GetCFrameAt` on a mounted entity returns the parent's rewound CFrame times the offset.

### Humanoid state

`Tempo.Register(NpcRoot, { SyncHumanoid = true })` publishes the NPC's Humanoid state and disabled-state mask as attributes. Clients call `ChangeState` and `SetStateEnabled` to match, mapping Ragdoll to Physics. It is meant for NPCs that clients do not simulate, so that client-side animation scripts see the right state. Entities owned by a player are skipped on their own client.

### Animations

```lua
local Token = Npc:PlayAnimation("rbxassetid://507766666", { Speed = 1, Weight = 1, Duration = 3 })
Npc:StopAnimation(Token)
Npc:StopAllAnimations()
```

The play list is replicated as an attribute, so players who join late see looping animations start at the right point in time. Clients load and play the tracks on the model's Animator. Pass `Duration` for animations that should end by themselves. At most 16 can be active per entity.

### Debugger

```lua
Tempo.Debugger.Enable()
```

Call this on the server to collect and replicate server stats. On a client, `Tempo.Debugger.Show()` starts client collection and shows an overlay with entities, packets, bytes, entries, step time, interpolation delay, underruns and the replicated server numbers. `Hide()` removes it and `Tempo.Debugger.GetStats()` returns the numbers as a table. Collection is off unless enabled, so there is no cost otherwise.

## Notes

- Register the root part of a model. Yaw-only entities lose pitch and roll, use `Full` for those.
- `Lock` expects unanchored physics parts. Anchored parts moved by script still replicate natively.
- Character parts keep Roblox's native replication in the background and Tempo overrides the CFrame each frame on other clients.

## Tests

`LUAU=/path/to/luau ./tests/Run.sh` runs the codec, snapshot, interpolation and estimator tests under the Luau CLI, in both interpreter and native codegen modes.

## Bandwidth benchmark

`LUAU=/path/to/luau ./bench/Run.sh` simulates 20 players and 1 monster for 120 seconds and counts bytes on the wire for Tempo and for a port of Chrono's byte-writing and routing logic. Tempo's side uses the real Codec and the same bin and packet logic as the server worker. Chrono's side uses real `buffer` writes with the layouts from Chrono's `Sender.luau`, `Client/Sender.luau` and Replicate files. It models payload bytes and packet counts only. It does not model Roblox's per-packet transport overhead, one-time join messages, or the native replication that keeps running underneath characters in both libraries.

## Clock simulation

`LUAU=/path/to/luau ./bench/RunClock.sh` simulates the client clock and interpolation delay with the real estimator under network jitter, loss, latency spikes, a noisy or stepping `GetServerTimeNow` reading, drift and a bad initial offset. It reports display lag, underruns, backward steps and render speed. It models the offset and the estimator only, not the engine.
