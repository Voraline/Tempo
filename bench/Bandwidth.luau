local Codec = require("./build/Codec")

local FrameRate = 60
local TickRate = 1 / 20
local PlayerCount = 20
local Huge = math.huge

local function NewRandom(Seed: number)
	local State = Seed
	return function(): number
		State = (State * 1103515245 + 12345) % 2147483648
		return State / 2147483648
	end
end

type Mover = {
	Id: number,
	Owner: number,
	X: number,
	Z: number,
	Yaw: number,
	Moving: boolean,
	PhaseLeft: number,
	HeadingLeft: number,
	Dx: number,
	Dz: number,
	Speed: number,
}

type Setup = {
	Size: number,
	Duty: number,
	MonsterFull: boolean,
	Seed: number,
}

type Counters = {
	DownBytes: number,
	DownPackets: number,
	ReliableBytes: number,
	UpBytes: number,
	UpPackets: number,
	ExtraBytes: number,
	ExtraPackets: number,
	Entries: number,
}

local function NewCounters(): Counters
	return {
		DownBytes = 0,
		DownPackets = 0,
		ReliableBytes = 0,
		UpBytes = 0,
		UpPackets = 0,
		ExtraBytes = 0,
		ExtraPackets = 0,
		Entries = 0,
	}
end

local function NewWorld(Config: Setup)
	local Random = NewRandom(Config.Seed)
	local Movers: { Mover } = {}
	for Index = 1, PlayerCount + 1 do
		local Moving = Random() < Config.Duty
		table.insert(Movers, {
			Id = Index,
			Owner = if Index <= PlayerCount then Index else 0,
			X = Random() * Config.Size,
			Z = Random() * Config.Size,
			Yaw = Random() * math.pi * 2,
			Moving = Moving,
			PhaseLeft = 1 + Random() * 6,
			HeadingLeft = 1 + Random() * 2,
			Dx = 0,
			Dz = 1,
			Speed = if Index <= PlayerCount then 16 else 22,
		})
	end
	return Movers, Random
end

local function Step(Movers: { Mover }, Config: Setup, Random: () -> number, Dt: number)
	for _, Mover in Movers do
		Mover.PhaseLeft -= Dt
		if Mover.PhaseLeft <= 0 then
			if Config.Duty >= 1 then
				Mover.Moving = true
				Mover.PhaseLeft = 5
			elseif Mover.Moving then
				Mover.Moving = false
				Mover.PhaseLeft = 5 * (1 - Config.Duty) / Config.Duty * (0.5 + Random())
			else
				Mover.Moving = true
				Mover.PhaseLeft = 5 * (0.5 + Random())
			end
		end
		Mover.HeadingLeft -= Dt
		if Mover.HeadingLeft <= 0 then
			Mover.HeadingLeft = 1 + Random() * 2
			Mover.Yaw = Random() * math.pi * 2
			Mover.Dx = math.sin(Mover.Yaw)
			Mover.Dz = math.cos(Mover.Yaw)
		end
		if Mover.Moving then
			Mover.X += Mover.Dx * Mover.Speed * Dt
			Mover.Z += Mover.Dz * Mover.Speed * Dt
			if Mover.X < 0 or Mover.X > Config.Size then
				Mover.Dx = -Mover.Dx
				Mover.X = math.clamp(Mover.X, 0, Config.Size)
			end
			if Mover.Z < 0 or Mover.Z > Config.Size then
				Mover.Dz = -Mover.Dz
				Mover.Z = math.clamp(Mover.Z, 0, Config.Size)
			end
		end
	end
end

local function Distance(A: Mover, B: Mover): number
	local DX = A.X - B.X
	local DZ = A.Z - B.Z
	return math.sqrt(DX * DX + DZ * DZ)
end

local function Differs(X: number, Z: number, Yaw: number, ReferenceX: number, ReferenceZ: number, ReferenceYaw: number, PositionEpsilon: number): boolean
	local DX = X - ReferenceX
	local DZ = Z - ReferenceZ
	if DX * DX + DZ * DZ > PositionEpsilon * PositionEpsilon then
		return true
	end
	return math.abs(Yaw - ReferenceYaw) > 0.02
end

local ChronoClockScale = 10000
local ChronoMaxBuffer = 900

local function ChronoQuantize(Seconds: number): number
	return math.floor(Seconds * ChronoClockScale) % 4294967296
end

local function ChronoMapRotation(Radians: number): number
	return math.round((Radians + math.pi) / ((math.pi * 2) / 65535))
end

local function ChronoClientEntry(Id: number, X: number, Z: number, Yaw: number, Full: boolean, Flags: number): buffer
	local Length = if Full then 21 else 17
	local Entry = buffer.create(Length)
	buffer.writeu16(Entry, 0, Id)
	buffer.writeu8(Entry, 2, Flags + (if Full then 1 else 0))
	buffer.writef32(Entry, 3, X)
	buffer.writef32(Entry, 7, 0)
	buffer.writef32(Entry, 11, Z)
	if Full then
		buffer.writeu16(Entry, 15, ChronoMapRotation(0))
		buffer.writeu16(Entry, 17, ChronoMapRotation(Yaw))
		buffer.writeu16(Entry, 19, ChronoMapRotation(0))
	else
		buffer.writeu16(Entry, 15, ChronoMapRotation(Yaw))
	end
	return Entry
end

local function ChronoServerEntry(Id: number, X: number, Z: number, Yaw: number, Full: boolean): buffer
	local Length = if Full then 20 else 16
	local Entry = buffer.create(Length)
	buffer.writeu16(Entry, 0, Id)
	buffer.writef32(Entry, 2, X)
	buffer.writef32(Entry, 6, 0)
	buffer.writef32(Entry, 10, Z)
	if Full then
		buffer.writeu16(Entry, 14, ChronoMapRotation(0))
		buffer.writeu16(Entry, 16, ChronoMapRotation(Yaw))
		buffer.writeu16(Entry, 18, ChronoMapRotation(0))
	else
		buffer.writeu16(Entry, 14, ChronoMapRotation(Yaw))
	end
	return Entry
end

local function ChronoFlush(Counts: Counters, Out: buffer, Index: number, Reliable: boolean)
	local Copy = buffer.create(Index)
	buffer.copy(Copy, 0, Out, 0, Index)
	Counts.DownBytes += buffer.len(Copy) + 3
	Counts.DownPackets += 1
	if Reliable then
		Counts.ReliableBytes += buffer.len(Copy) + 3
	end
end

local function ChronoFlushOwned(Counts: Counters, Out: buffer, ByTime: { [number]: { buffer } }, Reliable: boolean)
	local Index = 0
	for Time, Entries in ByTime do
		buffer.writeu32(Out, Index, ChronoQuantize(Time))
		Index += 4
		local LengthIndex = Index
		Index += 1
		local Length = 0
		for _, Entry in Entries do
			local Size = buffer.len(Entry)
			if Index + Size > ChronoMaxBuffer then
				buffer.writeu8(Out, LengthIndex, Length)
				ChronoFlush(Counts, Out, Index, Reliable)
				Index = 0
				buffer.writeu32(Out, Index, ChronoQuantize(Time))
				Index += 4
				LengthIndex = Index
				Index += 1
				Length = 0
			end
			buffer.copy(Out, Index, Entry, 0, Size)
			Length += 1
			Counts.Entries += 1
			Index += Size
		end
		buffer.writeu8(Out, LengthIndex, Length)
	end
	if Index > 0 then
		ChronoFlush(Counts, Out, Index, Reliable)
	end
end

local function ChronoFlushEntities(Counts: Counters, Out: buffer, Time: number, Entries: { buffer }, Full: boolean, Half: boolean, Reliable: boolean)
	if #Entries == 0 then
		return
	end
	local Size = if Full then 20 else 16
	local function Header(Index: number): number
		buffer.writeu32(Out, Index, ChronoQuantize(Time))
		buffer.writeu8(Out, Index + 4, (if Half then 1 else 0) + (if Full then 2 else 0))
		return Index + 5
	end
	local Index = Header(0)
	local LengthIndex = Index
	Index += 1
	local Length = 0
	for _, Entry in Entries do
		if Index + Size > ChronoMaxBuffer then
			buffer.writeu8(Out, LengthIndex, Length)
			ChronoFlush(Counts, Out, Index, Reliable)
			Index = Header(0)
			LengthIndex = Index
			Index += 1
			Length = 0
		end
		Length += 1
		Counts.Entries += 1
		buffer.copy(Out, Index, Entry, 0, Size)
		Index += Size
	end
	buffer.writeu8(Out, LengthIndex, Length)
	ChronoFlush(Counts, Out, Index, Reliable)
end

type ChronoConfig = {
	PlayerNormal: number,
	PlayerHalf: number,
	MonsterNormal: number,
	MonsterHalf: number,
}

local function RunChrono(Config: Setup, Tiers: ChronoConfig, Seconds: number): Counters
	local Movers, Random = NewWorld(Config)
	local JitterRandom = NewRandom(Config.Seed + 99)
	local Counts = NewCounters()
	local Out = buffer.create(ChronoMaxBuffer + 51)
	local Frames = Seconds * FrameRate
	local ClientState: { [number]: any } = {}
	for Index = 1, PlayerCount do
		ClientState[Index] = {
			NextReport = JitterRandom() * TickRate,
			LastX = -1e9,
			LastZ = -1e9,
			LastYaw = 0,
			IdleTicks = 0,
			Sent = false,
			HalfTime = nil,
		}
	end
	local Arrivals: { [number]: { any } } = {}
	local MonsterNext = 0
	local MonsterState = { LastX = -1e9, LastZ = -1e9, LastYaw = 0, IdleTicks = 0, TickIndex = 0 }
	local HeartbeatNext = 0
	local Monster = Movers[PlayerCount + 1]
	for Frame = 1, Frames do
		local Time = Frame / FrameRate
		Step(Movers, Config, Random, 1 / FrameRate)

		for Index = 1, PlayerCount do
			local State = ClientState[Index]
			local Mover = Movers[Index]
			if Time >= State.NextReport then
				State.NextReport += TickRate
				if State.NextReport < Time then
					State.NextReport = Time + TickRate
				end
				local Changed = Differs(Mover.X, Mover.Z, Mover.Yaw, State.LastX, State.LastZ, State.LastYaw, 0.001)
				local Stop = false
				if Changed then
					State.LastX, State.LastZ, State.LastYaw = Mover.X, Mover.Z, Mover.Yaw
					State.IdleTicks = 0
				else
					State.IdleTicks += 1
					Stop = State.IdleTicks == 1 and State.Sent
				end
				if Changed or Stop then
					State.Sent = true
					local Entry = ChronoClientEntry(Mover.Id, Mover.X, Mover.Z, Mover.Yaw, false, if Stop then 8 else 0)
					Counts.UpBytes += buffer.len(Entry) + 4
					Counts.UpPackets += 1
					local Latency = math.floor((0.04 + JitterRandom() * 0.04) * FrameRate + 0.5)
					local Slot = Arrivals[Frame + Latency]
					if not Slot then
						Slot = {}
						Arrivals[Frame + Latency] = Slot
					end
					table.insert(Slot, { Index = Index, Time = Time + Index * 0.00013 + JitterRandom() * 0.00004, Entry = Entry, Stop = Stop, X = Mover.X, Z = Mover.Z })
				end
			end
		end

		local Arrived = Arrivals[Frame]
		if Arrived then
			Arrivals[Frame] = nil
			local HalfDecision: { [any]: boolean } = {}
			for _, Item in Arrived do
				local State = ClientState[Item.Index]
				local Skip = false
				if not Item.Stop and State.HalfTime and Item.Time >= State.HalfTime and Item.Time - State.HalfTime < TickRate * 1.5 then
					Skip = true
				end
				if not Skip then
					State.HalfTime = Item.Time
				end
				HalfDecision[Item] = not Skip
			end
			for Viewer = 1, PlayerCount do
				local Unreliable: { [number]: { buffer } } = {}
				local Reliable: { [number]: { buffer } } = {}
				local ViewerMover = Movers[Viewer]
				for _, Item in Arrived do
					if Item.Index ~= Viewer then
						local Gap = Distance(ViewerMover, Movers[Item.Index])
						local Send = false
						if Gap <= Tiers.PlayerNormal then
							Send = true
						elseif Gap <= Tiers.PlayerHalf then
							Send = HalfDecision[Item]
						end
						if Send then
							local Target = if Item.Stop then Reliable else Unreliable
							if not Target[Item.Time] then
								Target[Item.Time] = {}
							end
							table.insert(Target[Item.Time], Item.Entry)
						end
					end
				end
				ChronoFlushOwned(Counts, Out, Unreliable, false)
				ChronoFlushOwned(Counts, Out, Reliable, true)
			end
		end

		if Time >= MonsterNext then
			MonsterNext += TickRate
			if MonsterNext < Time then
				MonsterNext = Time + TickRate
			end
			MonsterState.TickIndex += 1
			local IsHalfTick = MonsterState.TickIndex % 2 == 0
			local Changed = Differs(Monster.X, Monster.Z, Monster.Yaw, MonsterState.LastX, MonsterState.LastZ, MonsterState.LastYaw, 0.001)
			local Stop = false
			if Changed then
				MonsterState.LastX, MonsterState.LastZ, MonsterState.LastYaw = Monster.X, Monster.Z, Monster.Yaw
				MonsterState.IdleTicks = 0
			else
				MonsterState.IdleTicks += 1
				Stop = MonsterState.IdleTicks == 1
			end
			if Changed or Stop then
				local Entry = ChronoServerEntry(Monster.Id, Monster.X, Monster.Z, Monster.Yaw, Config.MonsterFull)
				for Viewer = 1, PlayerCount do
					local Gap = Distance(Movers[Viewer], Monster)
					local Half = false
					local Send = false
					if Gap <= Tiers.MonsterNormal then
						Send = true
					elseif Gap <= Tiers.MonsterHalf then
						Half = true
						Send = IsHalfTick
					end
					if Send or (Stop and Gap <= Tiers.MonsterHalf) then
						ChronoFlushEntities(Counts, Out, Time, { Entry }, Config.MonsterFull, Half, Stop)
					end
				end
			end
		end

		if Time >= HeartbeatNext then
			HeartbeatNext += 0.1
			for _ = 1, PlayerCount do
				Counts.ExtraBytes += 9
				Counts.ExtraPackets += 1
			end
		end
	end
	return Counts
end

local function WriteBins(Bins: { [number]: { any } }, EntryBuffer: buffer, Out: buffer, Time: number, Counts: Counters, Multiplier: number)
	local OutCursor = 0
	local function Emit()
		if OutCursor > 0 then
			Counts.DownBytes += OutCursor * Multiplier
			Counts.DownPackets += Multiplier
			OutCursor = 0
		end
	end
	for Flags = 0, Codec.FlagCombinations - 1 do
		local Bin = Bins[Flags]
		local Total = #Bin
		if Total > 0 then
			local Size = Codec.EntrySize(Flags)
			local Aged = bit32.band(Flags, Codec.FlagAged) ~= 0
			local BodySize = Codec.BodySize(Flags)
			local Index = 1
			while Index <= Total do
				local Fit = (Codec.MaxPacketSize - OutCursor - Codec.HeaderSize) // Size
				if Fit < 1 then
					Emit()
					Fit = (Codec.MaxPacketSize - Codec.HeaderSize) // Size
				end
				local Count = math.min(Fit, Total - Index + 1, 255)
				Codec.WriteHeader(Out, OutCursor, Time, Flags, Count)
				OutCursor += Codec.HeaderSize
				for Step = 0, Count - 1 do
					local Entity = Bin[Index + Step]
					buffer.copy(Out, OutCursor, EntryBuffer, Entity.Slot, BodySize)
					if Aged then
						buffer.writeu8(Out, OutCursor + BodySize, Entity.Age)
					end
					OutCursor += Size
				end
				Counts.Entries += Count * Multiplier
				Index += Count
			end
		end
	end
	Emit()
end

local TempoNear = 0
local TempoFar = 0

local function RunTempo(Config: Setup, Near: number, Far: number, Stride: number, Workers: number, Seconds: number, Broadcast: boolean?, Compact: boolean?): Counters
	if Compact then
		Codec.SetWorld(Config.Size * 0.5, 0, Config.Size * 0.5, math.max(512, Config.Size))
	else
		Codec.SetWorld(0, 0, 0, 0)
	end
	local Movers, Random = NewWorld(Config)
	local JitterRandom = NewRandom(Config.Seed + 99)
	local Counts = NewCounters()
	local Frames = Seconds * FrameRate
	local ClientState: { [number]: any } = {}
	for Index = 1, PlayerCount do
		ClientState[Index] = {
			NextReport = JitterRandom() * TickRate,
			LastX = -1e9,
			LastZ = -1e9,
			LastYaw = 0,
			Moving = false,
		}
	end
	local Arrivals: { [number]: { any } } = {}
	local Entities: { any } = {}
	for _, Mover in Movers do
		table.insert(Entities, {
			Mover = Mover,
			Shard = Mover.Id % Workers + 1,
			X = Mover.X,
			Z = Mover.Z,
			Yaw = Mover.Yaw,
			NearX = -1e9,
			NearZ = -1e9,
			NearYaw = 0,
			FarX = -1e9,
			FarZ = -1e9,
			FarYaw = 0,
			NearMoving = false,
			FarMoving = false,
			Queue = {},
			TickEntries = {},
			Full = if Mover.Owner == 0 then Config.MonsterFull else false,
			NearChanged = false,
			FarChanged = false,
			CurrentEntry = nil,
		})
	end
	local Seen: { [number]: { [number]: boolean } } = {}
	for Viewer = 1, PlayerCount do
		Seen[Viewer] = {}
	end
	local EntryBuffers: { buffer } = {}
	local Outs: { buffer } = {}
	local SlotCursors: { number } = {}
	for Shard = 1, Workers do
		EntryBuffers[Shard] = buffer.create(Codec.SlotSize * 4096)
		Outs[Shard] = buffer.create(1024)
		SlotCursors[Shard] = 0
	end
	local function NewEntry(Entity: any, X: number, Z: number, Yaw: number, Age: number): any
		local Shard = Entity.Shard
		local Slot = SlotCursors[Shard]
		SlotCursors[Shard] += Codec.SlotSize
		local Body = Codec.BodyFlags(Entity.Mover.Id, X, 0, Z, Entity.Full)
		if Entity.Full then
			Codec.WriteBody(EntryBuffers[Shard], Slot, Entity.Mover.Id, X, 0, Z, Body, 0, 0, 0, 1)
		else
			Codec.WriteBody(EntryBuffers[Shard], Slot, Entity.Mover.Id, X, 0, Z, Body, Yaw, 0, 0, 0)
		end
		return { Entity = Entity, Slot = Slot, Age = Age, Body = Body }
	end
	local function Latest(Entity: any): any
		local List = Entity.TickEntries
		if #List > 0 then
			return List[#List]
		end
		if not Entity.CurrentEntry then
			Entity.CurrentEntry = NewEntry(Entity, Entity.X, Entity.Z, Entity.Yaw, 0)
		end
		return Entity.CurrentEntry
	end
	local function Place(Bins: { [number]: { any } }, Entry: any, Teleport: boolean)
		local Flags = Entry.Body
		if Teleport then
			Flags += Codec.FlagTeleport
		elseif Entry.Entity.Mover.Owner ~= 0 then
			Flags += Codec.FlagAged
		end
		table.insert(Bins[Flags], Entry)
	end
	local function NewBins(): { [number]: { any } }
		local Bins: { [number]: { any } } = {}
		for Flags = 0, Codec.FlagCombinations - 1 do
			Bins[Flags] = {}
		end
		return Bins
	end
	local TickIndex = 0
	local NextTick = 0
	for Frame = 1, Frames do
		local Time = Frame / FrameRate
		Step(Movers, Config, Random, 1 / FrameRate)

		for Index = 1, PlayerCount do
			local State = ClientState[Index]
			local Mover = Movers[Index]
			if Time >= State.NextReport then
				State.NextReport += TickRate
				if State.NextReport < Time then
					State.NextReport = Time + TickRate
				end
				local Moved = Differs(Mover.X, Mover.Z, Mover.Yaw, State.LastX, State.LastZ, State.LastYaw, 0.01)
				if Moved or State.Moving then
					State.Moving = Moved
					State.LastX, State.LastZ, State.LastYaw = Mover.X, Mover.Z, Mover.Yaw
					local Body = Codec.BodyFlags(Mover.Id, Mover.X, 0, Mover.Z, false)
					local Packet = buffer.create(Codec.HeaderSize + Codec.BodySize(Body) + 3)
					Codec.WriteHeader(Packet, 0, Time, Body, 1)
					Codec.WriteBody(Packet, Codec.HeaderSize, Mover.Id, Mover.X, 0, Mover.Z, Body, Mover.Yaw, 0, 0, 0)
					Counts.UpBytes += Codec.HeaderSize + Codec.BodySize(Body)
					Counts.UpPackets += 1
					local Latency = math.floor((0.04 + JitterRandom() * 0.04) * FrameRate + 0.5)
					local Slot = Arrivals[Frame + Latency]
					if not Slot then
						Slot = {}
						Arrivals[Frame + Latency] = Slot
					end
					table.insert(Slot, { Index = Index, Time = Time + Index * 0.00013 + JitterRandom() * 0.00004, X = Mover.X, Z = Mover.Z, Yaw = Mover.Yaw })
				end
			end
		end

		local Arrived = Arrivals[Frame]
		if Arrived then
			Arrivals[Frame] = nil
			for _, Item in Arrived do
				local Queue = Entities[Item.Index].Queue
				if #Queue >= 4 then
					table.remove(Queue, 1)
				end
				table.insert(Queue, Item)
			end
		end

		if Time >= NextTick then
			NextTick += TickRate
			if NextTick < Time then
				NextTick = Time + TickRate
			end
			TickIndex += 1
			local FarTick = TickIndex % Stride == 0
			for Shard = 1, Workers do
				SlotCursors[Shard] = 0
			end
			for _, Entity in Entities do
				local Mover = Entity.Mover
				table.clear(Entity.TickEntries)
				Entity.CurrentEntry = nil
				local function Process(X: number, Z: number, Yaw: number, Stamp: number)
					local Changed = Differs(X, Z, Yaw, Entity.NearX, Entity.NearZ, Entity.NearYaw, 0.01)
					if Changed then
						Entity.NearX, Entity.NearZ, Entity.NearYaw = X, Z, Yaw
						Entity.NearMoving = true
					elseif Entity.NearMoving then
						Entity.NearMoving = false
					else
						return
					end
					Entity.X, Entity.Z, Entity.Yaw = X, Z, Yaw
					local Age = math.clamp(math.floor((Time - Stamp) * 1000 + 0.5), 0, 255)
					table.insert(Entity.TickEntries, NewEntry(Entity, X, Z, Yaw, Age))
				end
				if Mover.Owner ~= 0 then
					for _, Item in Entity.Queue do
						Process(Item.X, Item.Z, Item.Yaw, Item.Time)
					end
					table.clear(Entity.Queue)
				else
					Process(Mover.X, Mover.Z, Mover.Yaw, Time)
				end
				Entity.NearChanged = #Entity.TickEntries > 0
				local FarChanged = false
				if FarTick then
					if Differs(Entity.X, Entity.Z, Entity.Yaw, Entity.FarX, Entity.FarZ, Entity.FarYaw, 0.01) then
						FarChanged = true
						Entity.FarX, Entity.FarZ, Entity.FarYaw = Entity.X, Entity.Z, Entity.Yaw
						Entity.FarMoving = true
					elseif Entity.FarMoving then
						FarChanged = true
						Entity.FarMoving = false
					end
				end
				Entity.FarChanged = FarChanged
			end
			for Shard = 1, Workers do
				local EntryBuffer = EntryBuffers[Shard]
				local Out = Outs[Shard]
				if Broadcast then
					local Shared = NewBins()
					for _, Entity in Entities do
						if Entity.Shard == Shard and Entity.NearChanged then
							for _, Entry in Entity.TickEntries do
								Place(Shared, Entry, false)
							end
						end
					end
					WriteBins(Shared, EntryBuffer, Out, Time, Counts, PlayerCount)
					for Viewer = 1, PlayerCount do
						local Catchup = NewBins()
						local Any = false
						for _, Entity in Entities do
							local Id = Entity.Mover.Id
							if Entity.Shard == Shard and Entity.Mover.Owner ~= Viewer and not Seen[Viewer][Id] then
								Seen[Viewer][Id] = true
								Place(Catchup, Latest(Entity), true)
								Any = true
							end
						end
						if Any then
							WriteBins(Catchup, EntryBuffer, Out, Time, Counts, 1)
						end
					end
				else
					for Viewer = 1, PlayerCount do
						local ViewerMover = Movers[Viewer]
						local Bins = NewBins()
						for _, Entity in Entities do
							local Mover = Entity.Mover
							if Entity.Shard == Shard and Mover.Owner ~= Viewer then
								local DX = Entity.X - ViewerMover.X
								local DZ = Entity.Z - ViewerMover.Z
								local Gap = math.sqrt(DX * DX + DZ * DZ)
								local Known = Seen[Viewer][Mover.Id]
								if Gap <= Far or (Known and Gap <= Far + 25) then
									if not Known then
										Seen[Viewer][Mover.Id] = true
										Place(Bins, Latest(Entity), true)
									elseif Gap <= Near then
										if Entity.NearChanged then
											for _, Entry in Entity.TickEntries do
												Place(Bins, Entry, false)
											end
										end
									elseif Entity.FarChanged then
										Place(Bins, Latest(Entity), false)
									end
								elseif Known then
									Seen[Viewer][Mover.Id] = nil
								end
							end
						end
						WriteBins(Bins, EntryBuffer, Out, Time, Counts, 1)
					end
				end
			end
		end
	end
	return Counts
end

local Seconds = 120
local PacketOverhead = 30

local function Report(Name: string, Chrono: Counters, Tempo: Counters)
	local function PerClient(Value: number): number
		return Value / Seconds / PlayerCount
	end
	local function Row(Label: string, Counts: Counters)
		local Down = PerClient(Counts.DownBytes + Counts.ExtraBytes)
		local Packets = PerClient(Counts.DownPackets + Counts.ExtraPackets)
		local Up = PerClient(Counts.UpBytes)
		local UpPackets = PerClient(Counts.UpPackets)
		local Total = Down + Up + (Packets + UpPackets) * PacketOverhead
		print(
			string.format(
				"  %-9s down %7.0f B/s %5.1f pkt/s %5.1f upd/s | up %6.0f B/s %5.1f pkt/s | reliable down %5.0f B/s | total+overhead %7.0f B/s",
				Label,
				Down,
				Packets,
				PerClient(Counts.Entries),
				Up,
				UpPackets,
				PerClient(Counts.ReliableBytes),
				Total
			)
		)
		return Down, Up, Total, PerClient(Counts.Entries)
	end
	print(Name)
	local ChronoDown, ChronoUp, ChronoTotal, ChronoEntries = Row("Chrono", Chrono)
	local TempoDown, TempoUp, TempoTotal, TempoEntries = Row("Tempo", Tempo)
	local ChronoPerUpdate = Chrono.DownBytes / math.max(Chrono.Entries, 1)
	local TempoPerUpdate = Tempo.DownBytes / math.max(Tempo.Entries, 1)
	print(string.format("  bytes per delivered update: Chrono %.1f, Tempo %.1f (%+.0f%%)", ChronoPerUpdate, TempoPerUpdate, (TempoPerUpdate / ChronoPerUpdate - 1) * 100))
	print(string.format("  updates delivered vs Chrono: %+.0f%%", (TempoEntries / ChronoEntries - 1) * 100))
	print(
		string.format(
			"  Tempo vs Chrono: down %+.0f%%, up %+.0f%%, total+overhead %+.0f%%",
			(TempoDown / ChronoDown - 1) * 100,
			(TempoUp / ChronoUp - 1) * 100,
			(TempoTotal / ChronoTotal - 1) * 100
		)
	)
	print("")
end

local Scenarios = {
	{ Name = "Arena 100x100, everything full rate, always moving", Size = 100, Duty = 1.0, Mode = "Full" },
	{ Name = "Arena 100x100, everything full rate, 60% moving", Size = 100, Duty = 0.6, Mode = "Full" },
	{ Name = "Map 600x600, everything full rate, 60% moving", Size = 600, Duty = 0.6, Mode = "Full" },
	{ Name = "Map 600x600, library defaults, 60% moving", Size = 600, Duty = 0.6, Mode = "Default" },
}

for _, Scenario in Scenarios do
	local Config: Setup = { Size = Scenario.Size, Duty = Scenario.Duty, MonsterFull = false, Seed = 11 }
	local Tiers: ChronoConfig
	local Near, Far
	if Scenario.Mode == "Full" then
		Tiers = { PlayerNormal = Huge, PlayerHalf = Huge, MonsterNormal = Huge, MonsterHalf = Huge }
		Near, Far = 1e9, 1e9
	else
		Tiers = { PlayerNormal = 50, PlayerHalf = Huge, MonsterNormal = 50, MonsterHalf = 100 }
		Near, Far = 250, 600
	end
	local Chrono = RunChrono(Config, Tiers, Seconds)
	for _, Workers in { 1, 2 } do
		local Tempo = RunTempo(Config, Near, Far, 2, Workers, Seconds)
		Report(Scenario.Name .. "  [Tempo workers = " .. Workers .. "]", Chrono, Tempo)
	end
	for _, Workers in { 1, 2 } do
		local Tempo = RunTempo(Config, Near, Far, 2, Workers, Seconds, false, true)
		Report(Scenario.Name .. "  [Tempo COMPACT WORLD, workers = " .. Workers .. "]", Chrono, Tempo)
	end
	if Scenario.Mode == "Full" then
		local Tempo = RunTempo(Config, Near, Far, 2, 1, Seconds, true, true)
		Report(Scenario.Name .. "  [Tempo BROADCAST + COMPACT WORLD, workers = 1]", Chrono, Tempo)
	end
end
