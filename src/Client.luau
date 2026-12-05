--!native
local Players = game:GetService("Players")
local CollectionService = game:GetService("CollectionService")
local HttpService = game:GetService("HttpService")

local Root = script.Parent
local Config = require(Root.Config)
local Protocol = require(Root.Protocol)
local Pool = require(Root.Pool)
local Clock = require(Root.Clock)
local Lock = require(Root.Lock)
local Features = require(Root.Features)
local Stats = require(Root.Stats)
local Types = require(Root.Types)

local Topics = Protocol.Topics
local Attributes = Protocol.Attributes

local Client = {}

local Settings: Types.Config
local Workers: Pool.Pool
local Delays: any
local StatsTable: any
local Remotes: Folder
local Detach: { [BasePart]: () -> () } = {}
local Started = false
local Bound: { [BasePart]: number } = {}
local Connections: { [BasePart]: RBXScriptConnection } = {}
local ResyncQueue: { number } = {}
local ResyncScheduled = false
local ResyncRemote: RemoteEvent
local LocalPlayer = Players.LocalPlayer

local function ShardOf(Id: number): number
	return Id % Settings.WorkerCount + 1
end

local function FlushResync()
	ResyncScheduled = false
	if #ResyncQueue == 0 then
		return
	end
	local Batch = ResyncQueue
	ResyncQueue = {}
	for Start = 1, #Batch, 200 do
		ResyncRemote:FireServer(table.move(Batch, Start, math.min(Start + 199, #Batch), 1, {}))
	end
end

local function QueueResync(Id: number)
	table.insert(ResyncQueue, Id)
	if not ResyncScheduled then
		ResyncScheduled = true
		task.delay(0.1, FlushResync)
	end
end

local function Send(Part: BasePart, Id: number)
	local OwnerId = Part:GetAttribute(Attributes.Owner)
	local Owned = OwnerId == LocalPlayer.UserId
	local Full = Part:GetAttribute(Attributes.Full) == true
	local Direct = Part:GetAttribute(Attributes.Direct) == true
	Workers:Send(ShardOf(Id), Topics.Bind, Id, Part, Owned, Full, Direct)
	return Owned
end

local function Bind(Part: BasePart)
	if Bound[Part] then
		return
	end
	local Value: any = Part:GetAttribute(Attributes.Id)
	local Deadline = os.clock() + 3
	while type(Value) ~= "number" and os.clock() < Deadline and Part:IsDescendantOf(game) do
		Part:GetAttributeChangedSignal(Attributes.Id):Wait()
		Value = Part:GetAttribute(Attributes.Id)
	end
	if type(Value) ~= "number" or Bound[Part] then
		return
	end
	local Id: number = Value
	if Part:GetAttribute(Attributes.Locked) == true then
		Lock.Apply(Part)
	end
	Bound[Part] = Id
	local Owned = Send(Part, Id)
	if not Owned then
		QueueResync(Id)
	end
	Detach[Part] = Features.Attach(Part, Id, Owned, function(ChildId: number, ParentId: number, Offset: CFrame?)
		Workers:Send(ShardOf(ChildId), Topics.Mount, ChildId, ParentId, Offset)
	end)
	Connections[Part] = Part:GetAttributeChangedSignal(Attributes.Owner):Connect(function()
		local Current = Bound[Part]
		if Current then
			local NowOwned = Send(Part, Current)
			if not NowOwned then
				QueueResync(Current)
			end
		end
	end)
end

local function Unbind(Part: BasePart)
	local Id = Bound[Part]
	if not Id then
		return
	end
	Bound[Part] = nil
	local Cleanup = Detach[Part]
	if Cleanup then
		Detach[Part] = nil
		Cleanup()
	end
	local Connection = Connections[Part]
	if Connection then
		Connection:Disconnect()
		Connections[Part] = nil
	end
	Workers:Send(ShardOf(Id), Topics.Unbind, Id)
end

function Client.GetRenderTime(Target: Types.Target): number?
	local Id: number? = nil
	if type(Target) == "number" then
		Id = Target
	elseif typeof(Target) == "Instance" then
		Id = Bound[Target :: BasePart]
	elseif type(Target) == "table" then
		Id = (Target :: Types.Handle).Id
	end
	if not Id then
		return nil
	end
	local Delay = Delays[Id]
	if not Delay then
		return nil
	end
	return Clock.Now() - Delay
end

function Client.GetStats(): { [string]: number }
	return Stats.Aggregate(StatsTable, Settings.WorkerCount)
end

function Client.GetServerStats(): { [string]: number }?
	local Text = Remotes:GetAttribute("TempoStats")
	if type(Text) ~= "string" then
		return nil
	end
	local Success, Decoded = pcall(HttpService.JSONDecode, HttpService, Text)
	if Success and type(Decoded) == "table" then
		return Decoded
	end
	return nil
end

function Client.SetDebug(Enabled: boolean)
	assert(Started, "Tempo.Start must be called before the debugger is used")
	Settings.Debug = Enabled
	Workers:Broadcast(Topics.Debug, Enabled)
end

function Client.Start(Overrides: { [string]: any }?)
	assert(not Started, "Tempo: already started")
	Started = true
	Remotes = Root:WaitForChild(Protocol.RemotesName) :: Folder
	Settings = Config.Merge(Overrides)
	Settings.WorkerCount = Remotes:GetAttribute("Shards") :: number
	Settings.TickRate = Remotes:GetAttribute("TickRate") :: number
	Settings.WorldOriginX = Remotes:GetAttribute("WorldOriginX") :: number
	Settings.WorldOriginY = Remotes:GetAttribute("WorldOriginY") :: number
	Settings.WorldOriginZ = Remotes:GetAttribute("WorldOriginZ") :: number
	Settings.WorldRadius = Remotes:GetAttribute("WorldRadius") :: number
	ResyncRemote = Remotes:WaitForChild("Resync") :: RemoteEvent
	Clock.Init()
	Delays = SharedTable.new()
	StatsTable = SharedTable.new()
	Workers = Pool.new(Root.Workers.ClientWorker :: Actor, Settings.WorkerCount)
	for Shard = 1, Settings.WorkerCount do
		Workers:Send(
			Shard,
			Topics.Init,
			Settings,
			Remotes:WaitForChild(`State{Shard}`),
			Remotes:WaitForChild(`Report{Shard}`),
			Delays,
			Clock.Offset,
			StatsTable
		)
	end

	CollectionService:GetInstanceAddedSignal(Protocol.Tag):Connect(function(Instance)
		if Instance:IsA("BasePart") then
			task.spawn(Bind, Instance)
		end
	end)
	CollectionService:GetInstanceRemovedSignal(Protocol.Tag):Connect(function(Instance)
		if Instance:IsA("BasePart") then
			Unbind(Instance)
		end
	end)
	for _, Instance in CollectionService:GetTagged(Protocol.Tag) do
		if Instance:IsA("BasePart") then
			task.spawn(Bind, Instance)
		end
	end

	task.spawn(function()
		while true do
			task.wait(Settings.ClockInterval)
			Workers:Broadcast(Topics.Offset, Clock.Update())
		end
	end)

	if Settings.Debug then
		Workers:Broadcast(Topics.Debug, true)
	end
end

return Client
