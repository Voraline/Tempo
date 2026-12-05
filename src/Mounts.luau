--!native
local Mounts = {}

local MaxDepth = 8

export type Node = {
	Parent: Node?,
	Offset: any,
	Resolved: any,
	Stamp: number,
	Visiting: boolean,
}

function Mounts.Resolve(Node: Node, Stamp: number, Root: (Node) -> any, Compose: (any, any) -> any, Depth: number?): any
	if Node.Stamp == Stamp then
		return Node.Resolved
	end
	local Level = Depth or 0
	local Parent = Node.Parent
	local Result
	if not Parent or Level >= MaxDepth or Node.Visiting then
		Result = Root(Node)
	else
		Node.Visiting = true
		local ParentFrame = Mounts.Resolve(Parent, Stamp, Root, Compose, Level + 1)
		Node.Visiting = false
		if ParentFrame ~= nil then
			Result = Compose(ParentFrame, Node.Offset)
		end
	end
	Node.Resolved = Result
	Node.Stamp = Stamp
	return Result
end

function Mounts.CreatesCycle(Child: any, Parent: any, ParentOf: (any) -> any?): boolean
	local Current = Parent
	for _ = 1, MaxDepth * 2 do
		if Current == nil then
			return false
		end
		if Current == Child then
			return true
		end
		Current = ParentOf(Current)
	end
	return true
end

return Mounts
