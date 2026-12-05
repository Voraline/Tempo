--!native
local Actor = script:GetActor()
if not Actor then
	return
end

local RunService = game:GetService("RunService")

local Root = script.Parent.Parent.Parent
local Codec = require(Root.Codec)
local Snapshots = require(Root.Snapshots)
local Estimator = require(Root.Estimator)
local Mounts = require(Root.Mounts)
local Protocol = require(Root.Protocol)
local Transform = require(Root.Transform)
local Types = require(Root.Types)

local Topics = Protocol.Topics
local Shard = Actor:GetAttribute(Protocol.ShardAttribute) :: number

type Entity = {
	Id: number,
	Part: BasePart?,
	Owned: boolean,
	Full: boolean,
	Direct: boolean,
	Snapshots: Snapshots.Snapshots,
	Estimator: Estimator.Estimator,
	ActiveIndex: number?,
	OwnedIndex: number?,
	LastSeen: number,
	Published: number,
	LastSent: CFrame?,
	Moving: boolean,
	Frame: CFrame?,
	Applied: CFrame?,
	Parent: Entity?,
	Offset: CFrame?,
	Resolved: any,
	Stamp: number,
	Visiting: boolean,
	MountedIndex: number?,
	MountRefs: number,
}

local Settings: Types.Config
local StateRemote: UnreliableRemoteEvent
local ReportRemote: UnreliableRemoteEvent
local Delays: any
local StatsTable: any
local Debug = false
local EntityCount = 0
local FrameCounter = 0
local NextStatsFlush = 0
local Counters = { Frames = 0, StepTime = 0, Packets = 0, Bytes = 0, Entries = 0, Underruns = 0, Extrapolated = 0, DelaySum = 0, DelayCount = 0 }
local Offset = 0
local OffsetTarget = 0
local OffsetSlew = 0.05
local OffsetSnap = 0.25
local PositionEpsilonSquared = 0

local Entities: { [number]: Entity } = {}
local Active: { Entity } = {}
local OwnedList: { Entity } = {}
local MountedList: { Entity } = {}
local BulkParts: { BasePart } = {}
local BulkFrames: { CFrame } = {}
local DirectParts: { BasePart } = {}
local DirectFrames: { CFrame } = {}
local NextReport = 0
local NextSweep = 0
local ReportBuffer = buffer.create(1024)
local ReportLists: { { Entity } } = {}
for Flags = 0, Codec.FlagCombinations - 1 do
	ReportLists[Flags] = {}
end

local function Create(Id: number): Entity
	local Entity: Entity = {
		Id = Id,
		Part = nil,
		Owned = false,
		Full = false,
		Direct = false,
		Snapshots = Snapshots.New(Settings.SnapshotCapacity, Settings.MaxExtrapolation, Settings.MaxExtrapolationDistance),
		Estimator = Estimator.New(Settings.TickRate),
		ActiveIndex = nil,
		OwnedIndex = nil,
		LastSeen = os.clock(),
		Published = -1,
		LastSent = nil,
		Moving = false,
		Frame = nil,
		Applied = nil,
		Parent = nil,
		Offset = nil,
		Resolved = nil,
		Stamp = -1,
		Visiting = false,
		MountedIndex = nil,
		MountRefs = 0,
	}
	Entities[Id] = Entity
	EntityCount += 1
	return Entity
end

local function Activate(Entity: Entity)
	if not Entity.ActiveIndex and not Entity.Parent then
		local Index = #Active + 1
		Active[Index] = Entity
		Entity.ActiveIndex = Index
	end
end

local function Deactivate(Index: number)
	local Entity = Active[Index]
	local Last = #Active
	local Moved = Active[Last]
	Active[Index] = Moved
	Moved.ActiveIndex = Index
	Active[Last] = nil :: any
	Entity.ActiveIndex = nil
end

local function SetOwned(Entity: Entity, Owned: boolean)
	Entity.Owned = Owned
	local Index = Entity.OwnedIndex
	if Owned and not Index then
		table.insert(OwnedList, Entity)
		Entity.OwnedIndex = #OwnedList
		Entity.LastSent = nil
		if Entity.ActiveIndex then
			Deactivate(Entity.ActiveIndex)
		end
	elseif not Owned and Index then
		local Last = #OwnedList
		local Moved = OwnedList[Last]
		OwnedList[Index] = Moved
		Moved.OwnedIndex = Index
		OwnedList[Last] = nil :: any
		Entity.OwnedIndex = nil
	end
end

local function Ingest(
	Id: number,
	X: number,
	Y: number,
	Z: number,
	A: number,
	B: number,
	C: number,
	D: number,
	Time: number,
	Now: number,
	Full: boolean,
	Teleport: boolean
)
	local Entity = Entities[Id] or Create(Id)
	if Entity.Owned or Entity.Parent then
		return
	end
	local Tracker = Entity.Estimator
	if Teleport then
		Snapshots.Reset(Entity.Snapshots)
		Estimator.Reset(Tracker)
	end
	Entity.Full = Full
	Entity.LastSeen = os.clock()
	if Snapshots.Push(Entity.Snapshots, Time, X, Y, Z, A, B, C, D, Tracker.Interval) then
		Estimator.Observe(Tracker, Now - Time, Time, Settings.MinBuffer, Settings.MaxBuffer)
		if math.abs(Tracker.Delay - Entity.Published) > 0.004 then
			Entity.Published = Tracker.Delay
			Delays[Id] = Tracker.Delay
		end
		Activate(Entity)
	end
end

local function Decode(Packet: buffer)
	local Length = buffer.len(Packet)
	local Now = os.clock() + Offset
	local Cursor = 0
	if Debug then
		Counters.Packets += 1
		Counters.Bytes += Length
	end
	while Cursor + Codec.HeaderSize <= Length do
		local GroupTime = Codec.UnpackTime(buffer.readu16(Packet, Cursor), Now)
		local Flags = buffer.readu8(Packet, Cursor + 2)
		local Count = buffer.readu8(Packet, Cursor + 3)
		Cursor += Codec.HeaderSize
		local Size = Codec.EntrySize(Flags)
		if Cursor + Size * Count > Length then
			return
		end
		local Full = bit32.band(Flags, Codec.FlagFull) ~= 0
		local Teleport = bit32.band(Flags, Codec.FlagTeleport) ~= 0
		local Aged = bit32.band(Flags, Codec.FlagAged) ~= 0
		local BodySize = Codec.BodySize(Flags)
		if Debug then
			Counters.Entries += Count
		end
		for _ = 1, Count do
			local Id, X, Y, Z, A, B, C, D = Codec.ReadBody(Packet, Cursor, Flags)
			local Time = GroupTime
			if Aged then
				Time -= buffer.readu8(Packet, Cursor + BodySize) * 0.001
			end
			Ingest(Id, X, Y, Z, A, B, C, D, Time, Now, Full, Teleport)
			Cursor += Size
		end
	end
end

local function RootFrame(Node: any): CFrame?
	local Entity = Node :: Entity
	local Part = Entity.Part
	if Entity.Owned and Part then
		return Part.CFrame
	end
	return Entity.Frame or (if Part then Part.CFrame else nil)
end

local function Compose(ParentFrame: CFrame, Offset: CFrame): CFrame
	return ParentFrame * Offset
end

local function FlushStats(Clock: number)
	if Clock < NextStatsFlush then
		return
	end
	local Window = 1 + (Clock - NextStatsFlush)
	NextStatsFlush = Clock + 1
	if StatsTable then
		StatsTable[Shard] = SharedTable.new({
			Entities = EntityCount,
			Active = #Active,
			Owned = #OwnedList,
			Frames = Counters.Frames,
			StepTime = Counters.StepTime,
			Packets = Counters.Packets,
			Bytes = Counters.Bytes,
			Entries = Counters.Entries,
			Underruns = Counters.Underruns,
			Extrapolated = Counters.Extrapolated,
			DelaySum = Counters.DelaySum,
			DelayCount = Counters.DelayCount,
			Window = Window,
			Stamp = Clock,
		})
	end
	Counters.Frames = 0
	Counters.StepTime = 0
	Counters.Packets = 0
	Counters.Bytes = 0
	Counters.Entries = 0
	Counters.Underruns = 0
	Counters.Extrapolated = 0
	Counters.DelaySum = 0
	Counters.DelayCount = 0
end

local function Step(Dt: number)
	local Started = if Debug then os.clock() else 0
	local Difference = OffsetTarget - Offset
	if Difference > OffsetSnap or Difference < -OffsetSnap then
		Offset = OffsetTarget
	else
		local Limit = Dt * OffsetSlew
		Offset += math.clamp(Difference, -Limit, Limit)
	end
	local Now = os.clock() + Offset
	FrameCounter += 1
	local BulkCount = 0
	local DirectCount = 0
	table.clear(BulkParts)
	table.clear(BulkFrames)
	table.clear(DirectParts)
	table.clear(DirectFrames)
	local Index = 1
	while Index <= #Active do
		local Entity = Active[Index]
		local Tracker = Entity.Estimator
		Estimator.Advance(Tracker, Dt)
		local Store = Entity.Snapshots
		if Store.Last < Store.First then
			Deactivate(Index)
			continue
		end
		local RenderTime = Now - Tracker.Delay
		local X, Y, Z, A, B, C, D, Settled = Snapshots.Sample(Store, RenderTime, Entity.Full)
		if Debug then
			Counters.DelaySum += Tracker.Delay
			Counters.DelayCount += 1
			if RenderTime > Store.Times[Store.Last] then
				Counters.Underruns += 1
				if Store.Reach[Store.Last] > 0 then
					Counters.Extrapolated += 1
				end
			end
		end
		local Frame = Transform.Build(X, Y, Z, Entity.Full, A, B, C, D)
		Entity.Frame = Frame
		local Part = Entity.Part
		if Part then
			if Entity.Direct then
				DirectCount += 1
				DirectParts[DirectCount] = Part
				DirectFrames[DirectCount] = Frame
			else
				BulkCount += 1
				BulkParts[BulkCount] = Part
				BulkFrames[BulkCount] = Frame
			end
		end
		if Settled then
			Deactivate(Index)
		else
			Index += 1
		end
	end
	for _, Child in MountedList do
		local Part = Child.Part
		if Part then
			local Resolved = Mounts.Resolve(Child :: any, FrameCounter, RootFrame, Compose)
			if Resolved and Resolved ~= Child.Applied then
				Child.Applied = Resolved
				if Child.Direct then
					DirectCount += 1
					DirectParts[DirectCount] = Part
					DirectFrames[DirectCount] = Resolved
				else
					BulkCount += 1
					BulkParts[BulkCount] = Part
					BulkFrames[BulkCount] = Resolved
				end
			end
		end
	end
	if BulkCount + DirectCount > 0 then
		task.synchronize()
		if BulkCount > 0 then
			local Success = pcall(workspace.BulkMoveTo, workspace, BulkParts, BulkFrames, Enum.BulkMoveMode.FireCFrameChanged)
			if not Success then
				for Position = 1, BulkCount do
					pcall(function()
						BulkParts[Position].CFrame = BulkFrames[Position]
					end)
				end
			end
		end
		for Position = 1, DirectCount do
			DirectParts[Position].CFrame = DirectFrames[Position]
		end
	end
	if Debug then
		Counters.Frames += 1
		Counters.StepTime += os.clock() - Started
	end
end

local function WriteReportGroup(List: { Entity }, Flags: number, Cursor: number, Time: number): number
	local Size = Codec.BodySize(Flags)
	local Fit = (Codec.MaxPacketSize - Cursor - Codec.HeaderSize) // Size
	local Count = math.min(#List, Fit, 255)
	if Count <= 0 then
		return Cursor
	end
	Codec.WriteHeader(ReportBuffer, Cursor, Time, Flags, Count)
	Cursor += Codec.HeaderSize
	local Full = bit32.band(Flags, Codec.FlagFull) ~= 0
	for Index = 1, Count do
		local Entity = List[Index]
		local Frame = Entity.LastSent :: CFrame
		local Position = Frame.Position
		if Full then
			local A, B, C, D = Transform.GetQuaternion(Frame)
			Cursor += Codec.WriteBody(ReportBuffer, Cursor, Entity.Id, Position.X, Position.Y, Position.Z, Flags, A, B, C, D)
		else
			Cursor += Codec.WriteBody(
				ReportBuffer,
				Cursor,
				Entity.Id,
				Position.X,
				Position.Y,
				Position.Z,
				Flags,
				Transform.GetYaw(Frame),
				0,
				0,
				0
			)
		end
	end
	return Cursor
end

local function Report()
	local Clock = os.clock()
	if Clock < NextReport or #OwnedList == 0 then
		return
	end
	NextReport = if Clock - NextReport > Settings.TickRate then Clock + Settings.TickRate else NextReport + Settings.TickRate
	for Flags = 0, Codec.FlagCombinations - 1 do
		table.clear(ReportLists[Flags])
	end
	local Changed = 0
	for _, Entity in OwnedList do
		local Part = Entity.Part
		if Part then
			local Frame = Part.CFrame
			local Previous = Entity.LastSent
			local Moved = not Previous or Transform.HasChanged(Frame, Previous, PositionEpsilonSquared, Settings.RotationEpsilon)
			if Moved or Entity.Moving then
				Entity.Moving = Moved
				Entity.LastSent = Frame
				local Position = Frame.Position
				local Flags = Codec.BodyFlags(Entity.Id, Position.X, Position.Y, Position.Z, Entity.Full)
				table.insert(ReportLists[Flags], Entity)
				Changed += 1
			end
		end
	end
	if Changed == 0 then
		return
	end
	local Time = Clock + Offset
	local Cursor = 0
	for Flags = 0, Codec.FlagCombinations - 1 do
		local List = ReportLists[Flags]
		if #List > 0 then
			Cursor = WriteReportGroup(List, Flags, Cursor, Time)
		end
	end
	if Cursor == 0 then
		return
	end
	local Packet = buffer.create(Cursor)
	buffer.copy(Packet, 0, ReportBuffer, 0, Cursor)
	task.synchronize()
	ReportRemote:FireServer(Packet)
end

local function Sweep()
	local Clock = os.clock()
	if Clock < NextSweep then
		return
	end
	NextSweep = Clock + 10
	for Id, Entity in Entities do
		if not Entity.Part and not Entity.Owned and Entity.MountRefs == 0 and not Entity.MountedIndex and Clock - Entity.LastSeen > 60 then
			if Entity.ActiveIndex then
				Deactivate(Entity.ActiveIndex)
			end
			Entities[Id] = nil
			EntityCount -= 1
			Delays[Id] = nil
		end
	end
end

local function OnFrame(Dt: number)
	Step(Dt)
	Sweep()
	if Debug then
		FlushStats(os.clock())
	end
end

Actor:BindToMessage(
	Topics.Init,
	function(
		Value: Types.Config,
		State: UnreliableRemoteEvent,
		ReportEvent: UnreliableRemoteEvent,
		SharedDelays: any,
		OffsetValue: number,
		Stats: any
	)
		Settings = Value
		Codec.SetWorld(Value.WorldOriginX, Value.WorldOriginY, Value.WorldOriginZ, Value.WorldRadius)
		StateRemote = State
		ReportRemote = ReportEvent
		Delays = SharedDelays
		StatsTable = Stats
		Debug = Value.Debug
		NextStatsFlush = os.clock() + 1
		Offset = OffsetValue
		OffsetTarget = OffsetValue
		PositionEpsilonSquared = Value.PositionEpsilon * Value.PositionEpsilon
		NextReport = os.clock()
		NextSweep = os.clock() + 10
		StateRemote.OnClientEvent:ConnectParallel(Decode)
		RunService.PreRender:ConnectParallel(OnFrame)
		RunService.Heartbeat:ConnectParallel(Report)
	end
)

Actor:BindToMessageParallel(Topics.Bind, function(Id: number, Part: BasePart, Owned: boolean, Full: boolean, Direct: boolean)
	local Entity = Entities[Id] or Create(Id)
	Entity.Part = Part
	Entity.Applied = nil
	Entity.Direct = Direct
	if Snapshots.Count(Entity.Snapshots) == 0 then
		Entity.Full = Full
	end
	SetOwned(Entity, Owned)
	if not Owned and Snapshots.Count(Entity.Snapshots) > 0 then
		Activate(Entity)
	end
end)

Actor:BindToMessageParallel(Topics.Unbind, function(Id: number)
	local Entity = Entities[Id]
	if Entity then
		Entity.Part = nil
		SetOwned(Entity, false)
		Entity.LastSeen = os.clock()
	end
end)

Actor:BindToMessageParallel(Topics.Offset, function(Value: number)
	OffsetTarget = Value
end)

Actor:BindToMessageParallel(Topics.Debug, function(Enabled: boolean)
	Debug = Enabled
end)

Actor:BindToMessageParallel(Topics.Mount, function(Id: number, ParentId: number, Offset: CFrame?)
	local Entity = Entities[Id] or Create(Id)
	local PreviousParent = Entity.Parent
	if PreviousParent then
		PreviousParent.MountRefs -= 1
	end
	if ParentId == 0 or not Offset then
		Entity.Parent = nil
		Entity.Offset = nil
		Entity.Applied = nil
		local Index = Entity.MountedIndex
		if Index then
			local Last = #MountedList
			local Moved = MountedList[Last]
			MountedList[Index] = Moved
			Moved.MountedIndex = Index
			MountedList[Last] = nil :: any
			Entity.MountedIndex = nil
		end
		if not Entity.Owned and Snapshots.Count(Entity.Snapshots) > 0 then
			Activate(Entity)
		end
		return
	end
	local Parent = Entities[ParentId] or Create(ParentId)
	Parent.MountRefs += 1
	Entity.Parent = Parent
	Entity.Offset = Offset
	Entity.Applied = nil
	if not Entity.MountedIndex then
		table.insert(MountedList, Entity)
		Entity.MountedIndex = #MountedList
	end
	if Entity.ActiveIndex then
		Deactivate(Entity.ActiveIndex)
	end
end)

Actor:SetAttribute(Protocol.ReadyAttribute, true)
