--!native
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")

local Root = script.Parent
local Config = require(Root.Config)
local Protocol = require(Root.Protocol)
local Pool = require(Root.Pool)
local Clock = require(Root.Clock)
local Lock = require(Root.Lock)
local Interpolation = require(Root.Interpolation)
local Types = require(Root.Types)

local Topics = Protocol.Topics
local Attributes = Protocol.Attributes

local Server = {}

local Settings: Types.Config
local Workers: Pool.Pool
local Remotes: Folder
local Started = false
local Handles: { [number]: Types.Handle } = {}
local ByInstance: { [BasePart]: Types.Handle } = {}
local Histories: { [number]: any } = {}
local NextId = 0
local Released: { { Id: number, At: number } } = {}
local ReleasedHead = 1
local ReleasedTail = 0
local ResyncStamps: { [Player]: number } = {}

local MaxId = 65535
local IdCooldown = 5

local HandleClass = {}
HandleClass.__index = HandleClass

local function AllocateId(): number
	if ReleasedHead <= ReleasedTail then
		local Entry = Released[ReleasedHead]
		if os.clock() - Entry.At >= IdCooldown then
			Released[ReleasedHead] = nil :: any
			ReleasedHead += 1
			return Entry.Id
		end
	end
	if NextId >= MaxId then
		error("Tempo: entity id space exhausted")
	end
	NextId += 1
	return NextId
end

local function ReleaseId(Id: number)
	ReleasedTail += 1
	Released[ReleasedTail] = { Id = Id, At = os.clock() }
end

local function CreateHistory(): any
	local History = SharedTable.new()
	History.T = SharedTable.new()
	History.P = SharedTable.new()
	History.R = SharedTable.new()
	History.Head = 0
	History.Count = 0
	History.Capacity = Settings.HistoryCapacity
	return History
end

local function ResolvePart(Target: Instance): BasePart
	if Target:IsA("BasePart") then
		return Target
	end
	if Target:IsA("Model") then
		local Primary = Target.PrimaryPart
		if Primary then
			return Primary
		end
		error("Tempo: model has no PrimaryPart", 3)
	end
	error("Tempo: target must be a BasePart or a Model with a PrimaryPart", 3)
end

local function ResolveHandle(Target: Types.Target): Types.Handle?
	if type(Target) == "number" then
		return Handles[Target]
	end
	if typeof(Target) == "Instance" then
		return ByInstance[Target :: BasePart]
	end
	return Target :: Types.Handle
end

function HandleClass.Destroy(Self: Types.Handle)
	if Self.Destroyed then
		return
	end
	Self.Destroyed = true
	Handles[Self.Id] = nil
	ByInstance[Self.Instance] = nil
	Histories[Self.Id] = nil
	Workers:Send(Self.Shard, Topics.Remove, Self.Id)
	if Self.Connection then
		Self.Connection:Disconnect()
		Self.Connection = nil
	end
	local Part = Self.Instance
	CollectionService:RemoveTag(Part, Protocol.Tag)
	Part:SetAttribute(Attributes.Id, nil)
	Part:SetAttribute(Attributes.Owner, nil)
	Part:SetAttribute(Attributes.Full, nil)
	Part:SetAttribute(Attributes.Direct, nil)
	Part:SetAttribute(Attributes.Locked, nil)
	if Self.Locked and Part.Parent then
		Lock.Remove(Part)
	end
	ReleaseId(Self.Id)
end

function HandleClass.SetOwner(Self: Types.Handle, Owner: Player?)
	if Self.Destroyed then
		return
	end
	Self.Owner = Owner
	local UserId = if Owner then Owner.UserId else 0
	Self.Instance:SetAttribute(Attributes.Owner, UserId)
	Workers:Send(Self.Shard, Topics.Owner, Self.Id, UserId)
end

function HandleClass.Teleport(Self: Types.Handle, Target: CFrame)
	if Self.Destroyed then
		return
	end
	Self.Instance.CFrame = Target
	Workers:Send(Self.Shard, Topics.Teleport, Self.Id)
end

function HandleClass.Pause(Self: Types.Handle)
	if not Self.Destroyed then
		Workers:Send(Self.Shard, Topics.Pause, Self.Id, true)
	end
end

function HandleClass.Resume(Self: Types.Handle)
	if not Self.Destroyed then
		Workers:Send(Self.Shard, Topics.Pause, Self.Id, false)
	end
end

function HandleClass.GetCFrame(Self: Types.Handle): CFrame
	return Self.Instance.CFrame
end

function HandleClass.GetCFrameAt(Self: Types.Handle, Time: number): CFrame?
	return Server.QueryHistory(Self.Id, Time)
end

function Server.QueryHistory(Id: number, Time: number): CFrame?
	local History = Histories[Id]
	if not History then
		return nil
	end
	local Count: number = History.Count
	if Count == 0 then
		return nil
	end
	local Capacity: number = History.Capacity
	local Head: number = History.Head
	local Times, Positions, Rotations = History.T, History.P, History.R
	local function SlotOf(Logical: number): number
		return (Head - Count + Logical - 1) % Capacity + 1
	end
	local function Build(Slot: number): CFrame
		local Position: Vector3 = Positions[Slot]
		local Rotation: Vector3 = Rotations[Slot]
		local W = math.sqrt(math.max(0, 1 - Rotation.X * Rotation.X - Rotation.Y * Rotation.Y - Rotation.Z * Rotation.Z))
		return CFrame.new(Position.X, Position.Y, Position.Z, Rotation.X, Rotation.Y, Rotation.Z, W)
	end
	local NewestSlot = SlotOf(Count)
	if Time >= Times[NewestSlot] then
		return Build(NewestSlot)
	end
	local OldestSlot = SlotOf(1)
	if Time <= Times[OldestSlot] then
		return Build(OldestSlot)
	end
	local Low, High = 1, Count
	while High - Low > 1 do
		local Middle = (Low + High) // 2
		if Times[SlotOf(Middle)] <= Time then
			Low = Middle
		else
			High = Middle
		end
	end
	local FromSlot, ToSlot = SlotOf(Low), SlotOf(High)
	local FromTime: number, ToTime: number = Times[FromSlot], Times[ToSlot]
	local Span = ToTime - FromTime
	local Start = FromTime
	if Span > Settings.TickRate * 2.5 then
		Start = math.max(FromTime, ToTime - Settings.TickRate)
		if Time <= Start then
			return Build(FromSlot)
		end
		Span = ToTime - Start
	end
	local Alpha = math.clamp((Time - Start) / Span, 0, 1)
	local FromPosition: Vector3, ToPosition: Vector3 = Positions[FromSlot], Positions[ToSlot]
	local FromRotation: Vector3, ToRotation: Vector3 = Rotations[FromSlot], Rotations[ToSlot]
	local FromW = math.sqrt(
		math.max(0, 1 - FromRotation.X * FromRotation.X - FromRotation.Y * FromRotation.Y - FromRotation.Z * FromRotation.Z)
	)
	local ToW = math.sqrt(
		math.max(0, 1 - ToRotation.X * ToRotation.X - ToRotation.Y * ToRotation.Y - ToRotation.Z * ToRotation.Z)
	)
	local Position = FromPosition:Lerp(ToPosition, Alpha)
	local A, B, C, D = Interpolation.Nlerp(
		FromRotation.X,
		FromRotation.Y,
		FromRotation.Z,
		FromW,
		ToRotation.X,
		ToRotation.Y,
		ToRotation.Z,
		ToW,
		Alpha
	)
	return CFrame.new(Position.X, Position.Y, Position.Z, A, B, C, D)
end

function Server.Register(Target: Instance, Options: Types.Options?): Types.Handle
	assert(Started, "Tempo.Start must be called before Register")
	local Part = ResolvePart(Target)
	assert(not ByInstance[Part], "Tempo: instance is already registered")
	local Id = AllocateId()
	local Shard = Id % Settings.WorkerCount + 1
	local Owner = if Options then Options.Owner else nil
	local Full = if Options and Options.Full then true else false
	local Locked = if Options and Options.Lock then true else false
	local Direct = if Options and Options.Direct ~= nil then Options.Direct else #Part:GetJoints() > 0
	local Paused = if Options and Options.Paused then true else false
	local OwnerId = if Owner then Owner.UserId else 0
	local History = CreateHistory()
	local Handle = setmetatable({
		Id = Id,
		Shard = Shard,
		Instance = Part,
		Owner = Owner,
		Full = Full,
		Locked = Locked,
		Destroyed = false,
		Connection = nil,
	}, HandleClass) :: any
	Handles[Id] = Handle
	ByInstance[Part] = Handle
	Histories[Id] = History
	if Locked then
		Lock.Apply(Part)
	end
	Part:SetAttribute(Attributes.Id, Id)
	Part:SetAttribute(Attributes.Owner, OwnerId)
	Part:SetAttribute(Attributes.Full, Full)
	Part:SetAttribute(Attributes.Direct, Direct)
	Part:SetAttribute(Attributes.Locked, Locked)
	Workers:Send(Shard, Topics.Add, Id, Part, Full, OwnerId, History, Paused)
	CollectionService:AddTag(Part, Protocol.Tag)
	Handle.Connection = Part.Destroying:Once(function()
		Handle.Connection = nil
		Handle:Destroy()
	end)
	return Handle
end

function Server.GetHandle(Target: Types.Target): Types.Handle?
	return ResolveHandle(Target)
end

function Server.GetCFrameAt(Target: Types.Target, Time: number): CFrame?
	local Handle = ResolveHandle(Target)
	if not Handle then
		return nil
	end
	return Server.QueryHistory(Handle.Id, Time)
end

local function SyncViewers()
	local Viewers = {}
	for _, Player in Players:GetPlayers() do
		local Character = Player.Character
		local Primary = if Character then Character.PrimaryPart else nil
		if Primary then
			local Position = Primary.Position
			table.insert(Viewers, {
				UserId = Player.UserId,
				Player = Player,
				X = Position.X,
				Y = Position.Y,
				Z = Position.Z,
			})
		end
	end
	Workers:Broadcast(Topics.Viewers, Viewers)
end

local function TrackCharacter(Player: Player)
	local Current: Types.Handle? = nil
	local function Clear()
		if Current then
			Current:Destroy()
			Current = nil
		end
	end
	local function OnCharacter(Character: Model)
		Clear()
		local Primary = Character:WaitForChild("HumanoidRootPart", 10)
		if not Primary or not Primary:IsA("BasePart") then
			return
		end
		if Player.Character ~= Character or not Character:IsDescendantOf(workspace) then
			return
		end
		if ByInstance[Primary] then
			return
		end
		Current = Server.Register(Primary, { Owner = Player, Direct = true })
	end
	Player.CharacterAdded:Connect(OnCharacter)
	Player.CharacterRemoving:Connect(Clear)
	Player.AncestryChanged:Connect(function()
		if not Player:IsDescendantOf(game) then
			Clear()
		end
	end)
	if Player.Character then
		task.spawn(OnCharacter, Player.Character)
	end
end

local function CreateRemotes(): Folder
	local Folder = Instance.new("Folder")
	Folder.Name = Protocol.RemotesName
	Folder:SetAttribute("Shards", Settings.WorkerCount)
	Folder:SetAttribute("TickRate", Settings.TickRate)
	Folder:SetAttribute("WorldOriginX", Settings.WorldOriginX)
	Folder:SetAttribute("WorldOriginY", Settings.WorldOriginY)
	Folder:SetAttribute("WorldOriginZ", Settings.WorldOriginZ)
	Folder:SetAttribute("WorldRadius", Settings.WorldRadius)
	for Shard = 1, Settings.WorkerCount do
		local State = Instance.new("UnreliableRemoteEvent")
		State.Name = `State{Shard}`
		State.Parent = Folder
		local Report = Instance.new("UnreliableRemoteEvent")
		Report.Name = `Report{Shard}`
		Report.Parent = Folder
	end
	local Resync = Instance.new("RemoteEvent")
	Resync.Name = "Resync"
	Resync.Parent = Folder
	Folder.Parent = Root
	return Folder
end

function Server.Start(Overrides: { [string]: any }?)
	assert(not Started, "Tempo: already started")
	Settings = Config.Merge(Overrides)
	Started = true
	Clock.Init()
	Remotes = CreateRemotes()
	local Template = Root.Workers.ServerWorker :: Actor
	Workers = Pool.new(Template, Settings.WorkerCount)
	for Shard = 1, Settings.WorkerCount do
		Workers:Send(
			Shard,
			Topics.Init,
			Settings,
			Remotes:FindFirstChild(`State{Shard}`),
			Remotes:FindFirstChild(`Report{Shard}`),
			Clock.Offset
		)
	end

	local Resync = Remotes:FindFirstChild("Resync") :: RemoteEvent
	Resync.OnServerEvent:Connect(function(Player: Player, Ids: any)
		if type(Ids) ~= "table" then
			return
		end
		local Now = os.clock()
		if Now - (ResyncStamps[Player] or 0) < 0.1 then
			return
		end
		ResyncStamps[Player] = Now
		local Count = 0
		for _, Id in Ids do
			Count += 1
			if Count > 256 then
				break
			end
			if type(Id) == "number" then
				local Handle = Handles[Id]
				if Handle then
					Workers:Send(Handle.Shard, Topics.Resync, Player.UserId, Id)
				end
			end
		end
	end)
	Players.PlayerRemoving:Connect(function(Player)
		ResyncStamps[Player] = nil
	end)

	local Accumulator = 0
	RunService.Heartbeat:Connect(function(Dt: number)
		Accumulator += Dt
		if Accumulator >= Settings.TickRate then
			Accumulator %= Settings.TickRate
			SyncViewers()
		end
	end)

	task.spawn(function()
		while true do
			task.wait(Settings.ClockInterval)
			Workers:Broadcast(Topics.Offset, Clock.Update())
		end
	end)

	if Settings.TrackCharacters then
		Players.PlayerAdded:Connect(TrackCharacter)
		for _, Player in Players:GetPlayers() do
			TrackCharacter(Player)
		end
	end
end

return Server
