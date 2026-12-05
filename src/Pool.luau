--!native
local Protocol = require(script.Parent.Protocol)

local Pool = {}
Pool.__index = Pool

export type Pool = typeof(setmetatable(
	{} :: {
		Actors: { Actor },
		Count: number,
	},
	Pool
))

function Pool.new(Template: Actor, Count: number): Pool
	local Parent = Template.Parent
	local Actors: { Actor } = table.create(Count)
	for Shard = 1, Count do
		local Worker = Template:Clone()
		Worker.Name = `{Template.Name}{Shard}`
		Worker:SetAttribute(Protocol.ShardAttribute, Shard)
		Worker.Parent = Parent
		local Main = Worker:FindFirstChildWhichIsA("Script")
		if not Main then
			error("Tempo: worker template has no script")
		end
		Main.Disabled = false
		Actors[Shard] = Worker
	end
	local Deadline = os.clock() + 15
	for _, Worker in Actors do
		while not Worker:GetAttribute(Protocol.ReadyAttribute) do
			if os.clock() > Deadline then
				error("Tempo: worker failed to start")
			end
			task.wait()
		end
	end
	Template:Destroy()
	return setmetatable({ Actors = Actors, Count = Count }, Pool)
end

function Pool.Send(Self: Pool, Shard: number, Topic: string, ...: any)
	Self.Actors[Shard]:SendMessage(Topic, ...)
end

function Pool.Broadcast(Self: Pool, Topic: string, ...: any)
	for _, Worker in Self.Actors do
		Worker:SendMessage(Topic, ...)
	end
end

function Pool.Destroy(Self: Pool)
	for _, Worker in Self.Actors do
		Worker:Destroy()
	end
	table.clear(Self.Actors)
end

return Pool
