--!native
local Actor = script:GetActor()
if not Actor or not Actor:GetAttribute("TempoShard") then
	return
end

local RunService = game:GetService("RunService")

local Root = script.Parent.Parent.Parent
local Codec = require(Root.Codec)
local Protocol = require(Root.Protocol)
local Transform = require(Root.Transform)
local Types = require(Root.Types)

local Topics = Protocol.Topics

type Entity = {
	Id: number,
	Index: number,
	Part: BasePart,
	Full: boolean,
	Owner: number,
	Paused: boolean,
	Locked: boolean,
	Current: CFrame,
	NearRef: CFrame,
	FarRef: CFrame,
	X: number,
	Y: number,
	Z: number,
	NearChanged: boolean,
	FarChanged: boolean,
	TeleportNear: boolean,
	TeleportFar: boolean,
	Pending: boolean,
	PendingCFrame: CFrame,
	PendingTime: number,
	LastReport: number,
	LastReportTime: number,
	Age: number,
	BodyFlags: number,
	Slot: number,
	EncodedTick: number,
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
local Offset = 0

local Entities: { [number]: Entity } = {}
local Order: { Entity } = {}
local ApplyList: { Entity } = {}
local ApplyCount = 0
local Viewers: { [number]: Viewer } = {}
local ViewerList: { Viewer } = {}

local TickIndex = 0
local NextTick = 0
local SlotCursor = 0
local EntryBuffer = buffer.create(Codec.SlotSize * 256)
local Out = buffer.create(1024)
local OutCursor = 0
local Outbox: { { Player: Player?, Packet: buffer } } = {}
local OutboxCount = 0
local Bins: { { Entity } } = {}
local BinCounts: { number } = {}
for Flags = 0, Codec.FlagCombinations - 1 do
	Bins[Flags] = {}
	BinCounts[Flags] = 0
end

local PositionEpsilonSquared = 0
local NearSquared = 0
local FarSquared = 0
local LeaveSquared = 0

local function Configure(Value: Types.Config)
	Settings = Value
	PositionEpsilonSquared = Value.PositionEpsilon * Value.PositionEpsilon
	NearSquared = Value.NearDistance * Value.NearDistance
	FarSquared = Value.FarDistance * Value.FarDistance
	local Leave = Value.FarDistance + Value.LeaveMargin
	LeaveSquared = Leave * Leave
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

local function EnsureEntryCapacity()
	local Needed = (#Order + 1) * Codec.SlotSize
	if buffer.len(EntryBuffer) < Needed then
		EntryBuffer = buffer.create(Needed * 2)
	end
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

local function AddEntity(Id: number, Part: BasePart, Full: boolean, Owner: number, History: any, Paused: boolean, Locked: boolean)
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
		Locked = Locked,
		Current = Current,
		NearRef = Current,
		FarRef = Current,
		X = Position.X,
		Y = Position.Y,
		Z = Position.Z,
		NearChanged = false,
		FarChanged = false,
		TeleportNear = false,
		TeleportFar = false,
		Pending = false,
		PendingCFrame = Current,
		PendingTime = 0,
		LastReport = os.clock(),
		LastReportTime = 0,
		Age = 0,
		BodyFlags = 0,
		Slot = 0,
		EncodedTick = -1,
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
	EnsureEntryCapacity()
	PushHistory(Entity, os.clock() + Offset, Current)
end

local function Sample(Entity: Entity, Time: number, Clock: number, FarTick: boolean)
	local Latest: CFrame? = nil
	local Stamp = Time
	if Entity.Owner ~= 0 then
		if Entity.Pending then
			Latest = Entity.PendingCFrame
			Stamp = Entity.PendingTime
			Entity.Pending = false
			if Entity.Locked then
				ApplyCount += 1
				ApplyList[ApplyCount] = Entity
			end
		elseif Clock - Entity.LastReport > Settings.ReportTimeout and Entity.Part.Parent then
			Latest = Entity.Part.CFrame
		end
	elseif not Entity.Paused and Entity.Part.Parent then
		Latest = Entity.Part.CFrame
	end
	local NearChanged = Entity.TeleportNear
	local FarChanged = FarTick and Entity.TeleportFar
	if Latest then
		local Previous = Entity.Current
		Entity.Current = Latest
		local Position = Latest.Position
		Entity.X, Entity.Y, Entity.Z = Position.X, Position.Y, Position.Z
		if not NearChanged then
			NearChanged = Transform.HasChanged(Latest, Entity.NearRef, PositionEpsilonSquared, Settings.RotationEpsilon)
		end
		if NearChanged then
			Entity.NearRef = Latest
			Entity.Age = math.clamp(math.floor((Time - Stamp) * 1000 + 0.5), 0, 255)
			if Entity.TeleportNear then
				PushHistory(Entity, Stamp - 0.001, Previous)
			end
			PushHistory(Entity, Stamp, Latest)
		end
	end
	if FarTick then
		if not FarChanged then
			FarChanged = Transform.HasChanged(Entity.Current, Entity.FarRef, PositionEpsilonSquared, Settings.RotationEpsilon)
		end
		if FarChanged then
			Entity.FarRef = Entity.Current
			if not NearChanged then
				Entity.Age = 0
			end
		end
	end
	Entity.NearChanged = NearChanged
	Entity.FarChanged = FarChanged
end

local function EnsureEncoded(Entity: Entity)
	if Entity.EncodedTick == TickIndex then
		return
	end
	Entity.EncodedTick = TickIndex
	Entity.Slot = SlotCursor
	SlotCursor += Codec.SlotSize
	local Flags = Codec.BodyFlags(Entity.Id, Entity.X, Entity.Y, Entity.Z, Entity.Full)
	Entity.BodyFlags = Flags
	if Entity.Full then
		local A, B, C, D = Transform.GetQuaternion(Entity.Current)
		Codec.WriteBody(EntryBuffer, Entity.Slot, Entity.Id, Entity.X, Entity.Y, Entity.Z, Flags, A, B, C, D)
	else
		Codec.WriteBody(
			EntryBuffer,
			Entity.Slot,
			Entity.Id,
			Entity.X,
			Entity.Y,
			Entity.Z,
			Flags,
			Transform.GetYaw(Entity.Current),
			0,
			0,
			0
		)
	end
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
					local Entity = Bin[Index + Step]
					buffer.copy(Out, OutCursor, EntryBuffer, Entity.Slot, BodySize)
					if Aged then
						buffer.writeu8(Out, OutCursor + BodySize, Entity.Age)
					end
					OutCursor += Size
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

local function AddToBin(Entity: Entity, Teleport: boolean)
	EnsureEncoded(Entity)
	local Flags = Entity.BodyFlags
	if Teleport then
		Flags += Codec.FlagTeleport
	elseif Entity.Owner ~= 0 then
		Flags += Codec.FlagAged
	end
	local Total = BinCounts[Flags] + 1
	BinCounts[Flags] = Total
	Bins[Flags][Total] = Entity
end

local function Tick()
	local Clock = os.clock()
	local TickTime = Clock + Offset
	TickIndex += 1
	SlotCursor = 0
	OutboxCount = 0
	ApplyCount = 0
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
				AddToBin(Entity, Entity.TeleportNear)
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
					if Entity.Owner ~= UserId and not Seen[Entity.Id] then
						Seen[Entity.Id] = true
						AddToBin(Entity, true)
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
				if Entity.Owner ~= UserId then
					local DX = Entity.X - Viewer.X
					local DY = Entity.Y - Viewer.Y
					local DZ = Entity.Z - Viewer.Z
					local Distance = DX * DX + DY * DY + DZ * DZ
					local Id = Entity.Id
					local Known = Seen[Id]
					if Distance <= FarSquared or (Known and Distance <= LeaveSquared) then
						local Send = false
						local Teleport = false
						if not Known then
							Send = true
							Teleport = true
							Seen[Id] = true
						elseif Distance <= NearSquared then
							if Entity.NearChanged then
								Send = true
								Teleport = Entity.TeleportNear
							end
						elseif Entity.FarChanged then
							Send = true
							Teleport = Entity.TeleportFar
						end
						if Send then
							AddToBin(Entity, Teleport)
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
	if OutboxCount > 0 or ApplyCount > 0 then
		task.synchronize()
		for Index = 1, ApplyCount do
			local Entity = ApplyList[Index]
			local Part = Entity.Part
			if Part.Parent and Entities[Entity.Id] == Entity then
				Part.CFrame = Entity.PendingCFrame
			end
		end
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
end

local function OnHeartbeat()
	local Clock = os.clock()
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
	local Clock = os.clock()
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
			if
				Entity
				and Entity.Owner == UserId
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
						Entity.PendingCFrame = Transform.Build(X, Y, Z, Full, A, B, C, D)
						Entity.PendingTime = Time
						Entity.LastReportTime = Time
						Entity.LastReport = Clock
						Entity.Pending = true
					end
				end
			end
		end
	end
end

Actor:BindToMessage(Topics.Init, function(Value: Types.Config, State: UnreliableRemoteEvent, Report: UnreliableRemoteEvent, OffsetValue: number)
	Configure(Value)
	Codec.SetWorld(Value.WorldOriginX, Value.WorldOriginY, Value.WorldOriginZ, Value.WorldRadius)
	StateRemote = State
	ReportRemote = Report
	Offset = OffsetValue
	NextTick = os.clock() + Value.TickRate
	ReportRemote.OnServerEvent:ConnectParallel(OnReport)
	RunService.Heartbeat:ConnectParallel(OnHeartbeat)
end)

Actor:BindToMessageParallel(Topics.Add, AddEntity)

Actor:BindToMessageParallel(Topics.Remove, RemoveEntity)

Actor:BindToMessageParallel(Topics.Owner, function(Id: number, Owner: number)
	local Entity = Entities[Id]
	if Entity then
		Entity.Owner = Owner
		Entity.Pending = false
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