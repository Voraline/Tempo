--!native
local Actor = script:GetActor()
if not Actor then
	return
end

local RunService = game:GetService("RunService")

local Root = script.Parent.Parent.Parent
local Codec = require(Root.Codec)
local Protocol = require(Root.Protocol)
local Transform = require(Root.Transform)
local Types = require(Root.Types)

local Topics = Protocol.Topics
local Shard = Actor:GetAttribute(Protocol.ShardAttribute) :: number

type Entity = {
	Id: number,
	Index: number,
	Part: BasePart,
	Full: boolean,
	Owner: number,
	Paused: boolean,
	Mounted: number,
	Current: CFrame,
	NearRef: CFrame,
	FarRef: CFrame,
	X: number,
	Y: number,
	Z: number,
	NearChanged: boolean,
	FarChanged: boolean,
	NearMoving: boolean,
	FarMoving: boolean,
	TeleportNear: boolean,
	TeleportFar: boolean,
	QueueFrames: { CFrame },
	QueueTimes: { number },
	QueueCount: number,
	LastReport: number,
	LastReportTime: number,
	FirstEntry: number,
	LastEntry: number,
	CurrentEntry: number,
	HistoryTimes: any,
	HistoryPositions: any,
	HistoryRotations: any,
	History: any,
	HistoryHead: number,
	HistoryCount: number,
}

type Viewer = {
	UserId: number,
	Player: Player,
	X: number,
	Y: number,
	Z: number,
	Seen: { [number]: boolean },
	Dirty: boolean,
}

local Settings: Types.Config
local StateRemote: UnreliableRemoteEvent
local ReportRemote: UnreliableRemoteEvent
local StatsTable: any
local Offset = 0
local Debug = false

local Entities: { [number]: Entity } = {}
local Order: { Entity } = {}
local Viewers: { [number]: Viewer } = {}
local ViewerList: { Viewer } = {}

local TickIndex = 0
local NextTick = 0
local NextStats = 0
local EntryBuffer = buffer.create(Codec.SlotSize * 256)
local EntryCount = 0
local EntryEntity: { Entity } = {}
local EntrySlot: { number } = {}
local EntryAge: { number } = {}
local EntryBody: { number } = {}
local Out = buffer.create(1024)
local OutCursor = 0
local Outbox: { { Player: Player?, Packet: buffer } } = {}
local OutboxCount = 0
local Bins: { { number } } = {}
local BinCounts: { number } = {}
for Flags = 0, Codec.FlagCombinations - 1 do
	Bins[Flags] = {}
	BinCounts[Flags] = 0
end
local Budgets: { [Player]: { Tokens: number, Stamp: number } } = setmetatable({}, { __mode = "k" }) :: any

local Counters = { Ticks = 0, TickTime = 0, Packets = 0, Bytes = 0, Entries = 0, Accepted = 0, Rejected = 0, Limited = 0 }

local PositionEpsilonSquared = 0
local NearSquared = 0
local FarSquared = 0
local LeaveSquared = 0
local ReportRate = 0
local ReportBurst = 0

local function Configure(Value: Types.Config)
	Settings = Value
	PositionEpsilonSquared = Value.PositionEpsilon * Value.PositionEpsilon
	NearSquared = Value.NearDistance * Value.NearDistance
	FarSquared = Value.FarDistance * Value.FarDistance
	local Leave = Value.FarDistance + Value.LeaveMargin
	LeaveSquared = Leave * Leave
	ReportRate = 4 / Value.TickRate
	ReportBurst = ReportRate * 0.5
	Debug = Value.Debug
end

local function PushHistory(Entity: Entity, Time: number, Source: CFrame)
	local Capacity: number = Entity.History.Capacity
	local Head = Entity.HistoryHead % Capacity + 1
	local X, Y, Z, W = Transform.GetQuaternion(Source)
	if W < 0 then
		X, Y, Z = -X, -Y, -Z
	end
	Entity.HistoryTimes[Head] = Time
	Entity.HistoryPositions[Head] = Source.Position
	Entity.HistoryRotations[Head] = Vector3.new(X, Y, Z)
	Entity.HistoryHead = Head
	Entity.HistoryCount = math.min(Entity.HistoryCount + 1, Capacity)
	Entity.History.Head = Head
	Entity.History.Count = Entity.HistoryCount
end

local function NewEntry(Entity: Entity, X: number, Y: number, Z: number, Frame: CFrame, Age: number): number
	EntryCount += 1
	local Index = EntryCount
	local Slot = (Index - 1) * Codec.SlotSize
	if Slot + Codec.SlotSize > buffer.len(EntryBuffer) then
		local Bigger = buffer.create(buffer.len(EntryBuffer) * 2)
		buffer.copy(Bigger, 0, EntryBuffer)
		EntryBuffer = Bigger
	end
	local Body = Codec.BodyFlags(Entity.Id, X, Y, Z, Entity.Full)
	if Entity.Full then
		local A, B, C, D = Transform.GetQuaternion(Frame)
		Codec.WriteBody(EntryBuffer, Slot, Entity.Id, X, Y, Z, Body, A, B, C, D)
	else
		Codec.WriteBody(EntryBuffer, Slot, Entity.Id, X, Y, Z, Body, Transform.GetYaw(Frame), 0, 0, 0)
	end
	EntryEntity[Index] = Entity
	EntrySlot[Index] = Slot
	EntryAge[Index] = Age
	EntryBody[Index] = Body
	return Index
end

local function LatestEntry(Entity: Entity): number
	if Entity.LastEntry ~= 0 then
		return Entity.LastEntry
	end
	if Entity.CurrentEntry == 0 then
		Entity.CurrentEntry = NewEntry(Entity, Entity.X, Entity.Y, Entity.Z, Entity.Current, 0)
	end
	return Entity.CurrentEntry
end

local function MarkViewersDirty()
	for _, Viewer in ViewerList do
		Viewer.Dirty = true
	end
end

local function RemoveEntity(Id: number)
	local Entity = Entities[Id]
	if not Entity then
		return
	end
	Entities[Id] = nil
	local Last = #Order
	local Moved = Order[Last]
	Order[Entity.Index] = Moved
	Moved.Index = Entity.Index
	Order[Last] = nil :: any
	for _, Viewer in ViewerList do
		Viewer.Seen[Id] = nil
	end
end

local function AddEntity(Id: number, Part: BasePart, Full: boolean, Owner: number, History: any, Paused: boolean)
	if Entities[Id] then
		RemoveEntity(Id)
	end
	local Current = Part.CFrame
	local Position = Current.Position
	local Entity: Entity = {
		Id = Id,
		Index = #Order + 1,
		Part = Part,
		Full = Full,
		Owner = Owner,
		Paused = Paused,
		Mounted = 0,
		Current = Current,
		NearRef = Current,
		FarRef = Current,
		X = Position.X,
		Y = Position.Y,
		Z = Position.Z,
		NearChanged = false,
		FarChanged = false,
		NearMoving = false,
		FarMoving = false,
		TeleportNear = false,
		TeleportFar = false,
		QueueFrames = {},
		QueueTimes = {},
		QueueCount = 0,
		LastReport = os.clock(),
		LastReportTime = 0,
		FirstEntry = 0,
		LastEntry = 0,
		CurrentEntry = 0,
		HistoryTimes = History.T,
		HistoryPositions = History.P,
		HistoryRotations = History.R,
		History = History,
		HistoryHead = 0,
		HistoryCount = 0,
	}
	Entities[Id] = Entity
	Order[Entity.Index] = Entity
	MarkViewersDirty()
	PushHistory(Entity, os.clock() + Offset, Current)
end

local function ProcessSample(Entity: Entity, Frame: CFrame, Stamp: number, Time: number): boolean
	local Previous = Entity.Current
	Entity.Current = Frame
	local Position = Frame.Position
	local X, Y, Z = Position.X, Position.Y, Position.Z
	Entity.X, Entity.Y, Entity.Z = X, Y, Z
	local Teleport = Entity.TeleportNear
	local Changed = Teleport or Transform.HasChanged(Frame, Entity.NearRef, PositionEpsilonSquared, Settings.RotationEpsilon)
	if Changed then
		Entity.NearRef = Frame
		Entity.NearMoving = not Teleport
		if Teleport then
			PushHistory(Entity, Stamp - 0.001, Previous)
		end
		PushHistory(Entity, Stamp, Frame)
	elseif Entity.NearMoving then
		Entity.NearMoving = false
	else
		return false
	end
	local Age = math.clamp(math.floor((Time - Stamp) * 1000 + 0.5), 0, 255)
	local Index = NewEntry(Entity, X, Y, Z, Frame, Age)
	if Entity.FirstEntry == 0 then
		Entity.FirstEntry = Index
	end
	Entity.LastEntry = Index
	return true
end

local function Sample(Entity: Entity, Time: number, Clock: number, FarTick: boolean)
	Entity.FirstEntry = 0
	Entity.LastEntry = 0
	Entity.CurrentEntry = 0
	if Entity.Mounted ~= 0 then
		Entity.NearChanged = false
		Entity.FarChanged = false
		return
	end
	if Entity.Owner ~= 0 then
		local Count = Entity.QueueCount
		if Count > 0 then
			for Index = 1, Count do
				ProcessSample(Entity, Entity.QueueFrames[Index], Entity.QueueTimes[Index], Time)
			end
			Entity.QueueCount = 0
		elseif Clock - Entity.LastReport > Settings.ReportTimeout and Entity.Part.Parent then
			ProcessSample(Entity, Entity.Part.CFrame, Time, Time)
		end
	elseif not Entity.Paused and Entity.Part.Parent then
		ProcessSample(Entity, Entity.Part.CFrame, Time, Time)
	end
	Entity.NearChanged = Entity.LastEntry ~= 0 or Entity.TeleportNear
	local FarChanged = false
	if FarTick then
		FarChanged = Entity.TeleportFar
		if Transform.HasChanged(Entity.Current, Entity.FarRef, PositionEpsilonSquared, Settings.RotationEpsilon) then
			FarChanged = true
			Entity.FarRef = Entity.Current
			Entity.FarMoving = true
		elseif Entity.FarMoving then
			FarChanged = true
			Entity.FarMoving = false
		elseif FarChanged then
			Entity.FarRef = Entity.Current
		end
	end
	Entity.FarChanged = FarChanged
end

local function Emit(Player: Player?)
	if OutCursor == 0 then
		return
	end
	local Packet = buffer.create(OutCursor)
	buffer.copy(Packet, 0, Out, 0, OutCursor)
	OutboxCount += 1
	local Item = Outbox[OutboxCount]
	if Item then
		Item.Player = Player
		Item.Packet = Packet
	else
		Outbox[OutboxCount] = { Player = Player, Packet = Packet }
	end
	if Debug then
		Counters.Packets += 1
		Counters.Bytes += OutCursor
	end
	OutCursor = 0
end

local function WriteGroups(Player: Player?, TickTime: number)
	for Flags = 0, Codec.FlagCombinations - 1 do
		local Total = BinCounts[Flags]
		if Total > 0 then
			local Bin = Bins[Flags]
			local Size = Codec.EntrySize(Flags)
			local Aged = bit32.band(Flags, Codec.FlagAged) ~= 0
			local BodySize = Codec.BodySize(Flags)
			local Index = 1
			while Index <= Total do
				local Fit = (Codec.MaxPacketSize - OutCursor - Codec.HeaderSize) // Size
				if Fit < 1 then
					Emit(Player)
					Fit = (Codec.MaxPacketSize - Codec.HeaderSize) // Size
				end
				local Count = math.min(Fit, Total - Index + 1, 255)
				Codec.WriteHeader(Out, OutCursor, TickTime, Flags, Count)
				OutCursor += Codec.HeaderSize
				for Step = 0, Count - 1 do
					local Entry = Bin[Index + Step]
					buffer.copy(Out, OutCursor, EntryBuffer, EntrySlot[Entry], BodySize)
					if Aged then
						buffer.writeu8(Out, OutCursor + BodySize, EntryAge[Entry])
					end
					OutCursor += Size
				end
				if Debug then
					Counters.Entries += Count
				end
				Index += Count
			end
		end
	end
	Emit(Player)
end

local function ClearBins()
	for Flags = 0, Codec.FlagCombinations - 1 do
		BinCounts[Flags] = 0
	end
end

local function AddToBin(Entry: number, Teleport: boolean)
	local Flags = EntryBody[Entry]
	if Teleport then
		Flags += Codec.FlagTeleport
	elseif EntryEntity[Entry].Owner ~= 0 then
		Flags += Codec.FlagAged
	end
	local Total = BinCounts[Flags] + 1
	BinCounts[Flags] = Total
	Bins[Flags][Total] = Entry
end

local function AddNear(Entity: Entity)
	if Entity.TeleportNear then
		AddToBin(LatestEntry(Entity), true)
		return
	end
	for Entry = Entity.FirstEntry, Entity.LastEntry do
		AddToBin(Entry, false)
	end
end

local function Tick()
	local Started = if Debug then os.clock() else 0
	local Clock = os.clock()
	local TickTime = Clock + Offset
	TickIndex += 1
	EntryCount = 0
	OutboxCount = 0
	local FarTick = TickIndex % Settings.FarStride == 0
	local Count = #Order
	for Index = 1, Count do
		Sample(Order[Index], TickTime, Clock, FarTick)
	end
	if Settings.Broadcast then
		ClearBins()
		for Index = 1, Count do
			local Entity = Order[Index]
			if Entity.NearChanged then
				AddNear(Entity)
			end
		end
		WriteGroups(nil, TickTime)
		for ViewerIndex = 1, #ViewerList do
			local Viewer = ViewerList[ViewerIndex]
			if Viewer.Dirty then
				Viewer.Dirty = false
				local Seen = Viewer.Seen
				local UserId = Viewer.UserId
				ClearBins()
				for Index = 1, Count do
					local Entity = Order[Index]
					if Entity.Owner ~= UserId and Entity.Mounted == 0 and not Seen[Entity.Id] then
						Seen[Entity.Id] = true
						AddToBin(LatestEntry(Entity), true)
					end
				end
				WriteGroups(Viewer.Player, TickTime)
			end
		end
	else
		for ViewerIndex = 1, #ViewerList do
			local Viewer = ViewerList[ViewerIndex]
			local Seen = Viewer.Seen
			local UserId = Viewer.UserId
			ClearBins()
			for Index = 1, Count do
				local Entity = Order[Index]
				if Entity.Owner ~= UserId and Entity.Mounted == 0 then
					local DX = Entity.X - Viewer.X
					local DY = Entity.Y - Viewer.Y
					local DZ = Entity.Z - Viewer.Z
					local Distance = DX * DX + DY * DY + DZ * DZ
					local Id = Entity.Id
					local Known = Seen[Id]
					if Distance <= FarSquared or (Known and Distance <= LeaveSquared) then
						if not Known then
							Seen[Id] = true
							AddToBin(LatestEntry(Entity), true)
						elseif Distance <= NearSquared then
							if Entity.NearChanged then
								AddNear(Entity)
							end
						elseif Entity.FarChanged then
							AddToBin(LatestEntry(Entity), Entity.TeleportFar)
						end
					elseif Known then
						Seen[Id] = nil
					end
				end
			end
			WriteGroups(Viewer.Player, TickTime)
		end
	end
	for Index = 1, Count do
		local Entity = Order[Index]
		Entity.TeleportNear = false
		if FarTick then
			Entity.TeleportFar = false
		end
	end
	if OutboxCount > 0 then
		task.synchronize()
		for Index = 1, OutboxCount do
			local Item = Outbox[Index]
			local Target = Item.Player
			if Target then
				StateRemote:FireClient(Target, Item.Packet)
			else
				StateRemote:FireAllClients(Item.Packet)
			end
		end
	end
	if Debug then
		Counters.Ticks += 1
		Counters.TickTime += os.clock() - Started
	end
end

local function FlushStats(Clock: number)
	if Clock < NextStats then
		return
	end
	local Window = 1 - math.min(0, NextStats - Clock)
	NextStats = Clock + 1
	if Debug and StatsTable then
		StatsTable[Shard] = SharedTable.new({
			Entities = #Order,
			Viewers = #ViewerList,
			Ticks = Counters.Ticks,
			TickTime = Counters.TickTime,
			Packets = Counters.Packets,
			Bytes = Counters.Bytes,
			Entries = Counters.Entries,
			Accepted = Counters.Accepted,
			Rejected = Counters.Rejected,
			Limited = Counters.Limited,
			Window = Window,
			Stamp = Clock,
		})
	end
	Counters.Ticks = 0
	Counters.TickTime = 0
	Counters.Packets = 0
	Counters.Bytes = 0
	Counters.Entries = 0
	Counters.Accepted = 0
	Counters.Rejected = 0
	Counters.Limited = 0
end

local function OnHeartbeat()
	local Clock = os.clock()
	if Debug then
		FlushStats(Clock)
	end
	if Clock < NextTick then
		return
	end
	NextTick = if Clock - NextTick > Settings.TickRate then Clock + Settings.TickRate else NextTick + Settings.TickRate
	Tick()
end

local function OnReport(Player: Player, Packet: any)
	if typeof(Packet) ~= "buffer" then
		return
	end
	local Length = buffer.len(Packet)
	if Length > Codec.MaxPacketSize or Length < Codec.HeaderSize then
		return
	end
	local Clock = os.clock()
	local Budget = Budgets[Player]
	if not Budget then
		Budget = { Tokens = ReportBurst, Stamp = Clock }
		Budgets[Player] = Budget
	end
	Budget.Tokens = math.min(ReportBurst, Budget.Tokens + (Clock - Budget.Stamp) * ReportRate)
	Budget.Stamp = Clock
	if Budget.Tokens < 1 then
		Counters.Limited += 1
		return
	end
	Budget.Tokens -= 1
	local Now = Clock + Offset
	local UserId = Player.UserId
	local Cursor = 0
	while Cursor + Codec.HeaderSize <= Length do
		local Packed = buffer.readu16(Packet, Cursor)
		local Flags = bit32.band(buffer.readu8(Packet, Cursor + 2), Codec.BodyMask)
		local Count = buffer.readu8(Packet, Cursor + 3)
		Cursor += Codec.HeaderSize
		if bit32.band(Flags, Codec.FlagCompact) ~= 0 and not Codec.HasWorld() then
			return
		end
		local Size = Codec.BodySize(Flags)
		if Cursor + Size * Count > Length then
			return
		end
		local Full = bit32.band(Flags, Codec.FlagFull) ~= 0
		local Time = math.clamp(Codec.UnpackTime(Packed, Now), Now - 1, Now)
		for _ = 1, Count do
			local Id, X, Y, Z, A, B, C, D = Codec.ReadBody(Packet, Cursor, Flags)
			Cursor += Size
			local Entity = Entities[Id]
			local Accepted = false
			if
				Entity
				and Entity.Owner == UserId
				and Entity.Mounted == 0
				and Entity.Full == Full
				and Time > Entity.LastReportTime + Settings.TickRate * 0.25
			then
				local Part = Entity.Part
				if Part.Parent then
					local Reference = Part.Position
					local Speed = Part.AssemblyLinearVelocity.Magnitude
					local Tolerance = Settings.ReportTolerance + Speed * Settings.ReportSpeedFactor
					local Delta = Vector3.new(X, Y, Z) - Reference
					if Delta.Magnitude <= Tolerance then
						local Queued = Entity.QueueCount
						if Queued >= Settings.RelayBacklog then
							table.remove(Entity.QueueFrames, 1)
							table.remove(Entity.QueueTimes, 1)
							Queued -= 1
						end
						Queued += 1
						Entity.QueueFrames[Queued] = Transform.Build(X, Y, Z, Full, A, B, C, D)
						Entity.QueueTimes[Queued] = Time
						Entity.QueueCount = Queued
						Entity.LastReportTime = Time
						Entity.LastReport = Clock
						Accepted = true
					end
				end
			end
			if Debug then
				if Accepted then
					Counters.Accepted += 1
				else
					Counters.Rejected += 1
				end
			end
		end
	end
end

Actor:BindToMessage(
	Topics.Init,
	function(Value: Types.Config, State: UnreliableRemoteEvent, Report: UnreliableRemoteEvent, OffsetValue: number, Stats: any)
		Configure(Value)
		Codec.SetWorld(Value.WorldOriginX, Value.WorldOriginY, Value.WorldOriginZ, Value.WorldRadius)
		StateRemote = State
		ReportRemote = Report
		StatsTable = Stats
		Offset = OffsetValue
		NextTick = os.clock() + Value.TickRate
		NextStats = os.clock() + 1
		ReportRemote.OnServerEvent:ConnectParallel(OnReport)
		RunService.Heartbeat:ConnectParallel(OnHeartbeat)
	end
)

Actor:BindToMessageParallel(Topics.Add, AddEntity)

Actor:BindToMessageParallel(Topics.Remove, RemoveEntity)

Actor:BindToMessageParallel(Topics.Owner, function(Id: number, Owner: number)
	local Entity = Entities[Id]
	if Entity then
		Entity.Owner = Owner
		Entity.QueueCount = 0
		for _, Viewer in ViewerList do
			Viewer.Seen[Id] = nil
		end
		MarkViewersDirty()
	end
end)

Actor:BindToMessageParallel(Topics.Teleport, function(Id: number)
	local Entity = Entities[Id]
	if Entity then
		Entity.TeleportNear = true
		Entity.TeleportFar = true
	end
end)

Actor:BindToMessageParallel(Topics.Pause, function(Id: number, Paused: boolean)
	local Entity = Entities[Id]
	if Entity then
		Entity.Paused = Paused
	end
end)

Actor:BindToMessageParallel(Topics.Mount, function(Id: number, ParentId: number)
	local Entity = Entities[Id]
	if not Entity then
		return
	end
	Entity.Mounted = ParentId
	Entity.QueueCount = 0
	Entity.NearMoving = false
	Entity.FarMoving = false
	if ParentId == 0 then
		local Frame = Entity.Part.CFrame
		Entity.Current = Frame
		Entity.NearRef = Frame
		Entity.FarRef = Frame
		Entity.TeleportNear = true
		Entity.TeleportFar = true
		for _, Viewer in ViewerList do
			Viewer.Seen[Id] = nil
		end
		MarkViewersDirty()
	end
end)

Actor:BindToMessageParallel(Topics.Resync, function(UserId: number, Id: number)
	local Viewer = Viewers[UserId]
	if Viewer then
		Viewer.Seen[Id] = nil
		Viewer.Dirty = true
	end
end)

Actor:BindToMessageParallel(Topics.Offset, function(Value: number)
	Offset = Value
end)

Actor:BindToMessageParallel(Topics.Debug, function(Enabled: boolean)
	Debug = Enabled
end)

Actor:BindToMessageParallel(Topics.Viewers, function(List: { { UserId: number, Player: Player, X: number, Y: number, Z: number } })
	local Present: { [number]: boolean } = {}
	for _, Info in List do
		Present[Info.UserId] = true
		local Existing: Viewer? = Viewers[Info.UserId]
		if not Existing then
			local Viewer: Viewer = {
				UserId = Info.UserId,
				Player = Info.Player,
				X = Info.X,
				Y = Info.Y,
				Z = Info.Z,
				Seen = {},
				Dirty = true,
			}
			Viewers[Info.UserId] = Viewer
			table.insert(ViewerList, Viewer)
		else
			Existing.Player = Info.Player
			Existing.X, Existing.Y, Existing.Z = Info.X, Info.Y, Info.Z
		end
	end
	for Index = #ViewerList, 1, -1 do
		local Viewer = ViewerList[Index]
		if not Present[Viewer.UserId] then
			Viewers[Viewer.UserId] = nil
			table.remove(ViewerList, Index)
		end
	end
end)

Actor:SetAttribute(Protocol.ReadyAttribute, true)
