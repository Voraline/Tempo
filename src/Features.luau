--!native
local Root = script.Parent
local Protocol = require(Root.Protocol)
local AnimationState = require(Root.AnimationState)
local HumanoidState = require(Root.HumanoidState)
local Clock = require(Root.Clock)

local Attributes = Protocol.Attributes

local Features = {}

local StateValues: { number } = {}
for _, Item in Enum.HumanoidStateType:GetEnumItems() do
	table.insert(StateValues, Item.Value)
end

local function FindHumanoid(Part: BasePart): Humanoid?
	local Model = Part:FindFirstAncestorOfClass("Model")
	if not Model then
		return nil
	end
	return Model:FindFirstChildWhichIsA("Humanoid", true)
end

local function FindAnimator(Part: BasePart): Animator?
	local Model = Part:FindFirstAncestorOfClass("Model")
	if not Model then
		return nil
	end
	local Existing = Model:FindFirstChildWhichIsA("Animator", true)
	if Existing then
		return Existing
	end
	local Owner = Model:FindFirstChildWhichIsA("Humanoid", true) or Model:FindFirstChildWhichIsA("AnimationController", true)
	if Owner then
		local Created = Instance.new("Animator")
		Created.Parent = Owner
		return Created
	end
	return nil
end

local function WithHumanoid(Part: BasePart, Callback: (Humanoid) -> ())
	local Humanoid = FindHumanoid(Part)
	if Humanoid then
		Callback(Humanoid)
		return
	end
	task.spawn(function()
		for _ = 1, 12 do
			task.wait(0.25)
			if not Part:IsDescendantOf(game) then
				return
			end
			local Found = FindHumanoid(Part)
			if Found then
				Callback(Found)
				return
			end
		end
	end)
end

function Features.Attach(Part: BasePart, Id: number, Owned: boolean, SendMount: (number, number, CFrame?) -> ()): () -> ()
	local Connections: { RBXScriptConnection } = {}
	local Tracks: { [number]: { Track: AnimationTrack, Animation: Animation } } = {}
	local Mounted = false
	local Alive = true

	local function Watch(Name: string, Callback: () -> ())
		table.insert(Connections, Part:GetAttributeChangedSignal(Name):Connect(Callback))
	end

	local function SyncMount()
		local ParentId = Part:GetAttribute(Attributes.MountParent)
		local Offset = Part:GetAttribute(Attributes.MountOffset)
		if type(ParentId) == "number" and typeof(Offset) == "CFrame" then
			Mounted = true
			SendMount(Id, ParentId, Offset)
		elseif Mounted then
			Mounted = false
			SendMount(Id, 0, nil)
		end
	end
	SyncMount()
	Watch(Attributes.MountParent, SyncMount)
	Watch(Attributes.MountOffset, SyncMount)

	if not Owned then
		local function ApplyMask()
			local Mask = Part:GetAttribute(Attributes.Disabled)
			if type(Mask) ~= "number" then
				return
			end
			WithHumanoid(Part, function(Humanoid)
				HumanoidState.Apply(Mask, StateValues, function(Value: number, Enabled: boolean)
					local Item = Enum.HumanoidStateType:FromValue(Value)
					if Item and Humanoid:GetStateEnabled(Item) ~= Enabled then
						Humanoid:SetStateEnabled(Item, Enabled)
					end
				end)
			end)
		end
		local function ApplyState()
			local Value = Part:GetAttribute(Attributes.State)
			if type(Value) ~= "number" then
				return
			end
			WithHumanoid(Part, function(Humanoid)
				local Item = Enum.HumanoidStateType:FromValue(HumanoidState.ClientState(Value))
				if Item and Humanoid:GetState() ~= Item then
					Humanoid:ChangeState(Item)
				end
			end)
		end
		ApplyMask()
		ApplyState()
		Watch(Attributes.Disabled, ApplyMask)
		Watch(Attributes.State, ApplyState)
	end

	local function StopTrack(Token: number)
		local Entry = Tracks[Token]
		if Entry then
			Tracks[Token] = nil
			Entry.Track:Stop(0.1)
			Entry.Track:Destroy()
			Entry.Animation:Destroy()
		end
	end

	local function StartTrack(Animator: Animator, Entry: AnimationState.Entry)
		local Animation = Instance.new("Animation")
		Animation.AnimationId = Entry.Id
		local Track = Animator:LoadAnimation(Animation)
		Tracks[Entry.Token] = { Track = Track, Animation = Animation }
		Track:Play(0.1, Entry.Weight, Entry.Speed)
		local Elapsed = (Clock.Now() - Entry.Start) * Entry.Speed
		if Elapsed > 0.05 then
			task.spawn(function()
				local Deadline = os.clock() + 3
				while Alive and Track.Length <= 0 and os.clock() < Deadline do
					task.wait(0.1)
				end
				if not Alive or Tracks[Entry.Token] == nil or Track.Length <= 0 then
					return
				end
				if Track.Looped then
					Track.TimePosition = Elapsed % Track.Length
				elseif Elapsed >= Track.Length then
					StopTrack(Entry.Token)
				else
					Track.TimePosition = Elapsed
				end
			end)
		end
	end

	local function SyncAnimations()
		local Text = Part:GetAttribute(Attributes.Animations)
		local Entries = AnimationState.Decode(if type(Text) == "string" then Text else "")
		local Wanted: { [number]: boolean } = {}
		for _, Entry in Entries do
			Wanted[Entry.Token] = true
		end
		for Token in Tracks do
			if not Wanted[Token] then
				StopTrack(Token)
			end
		end
		if #Entries == 0 then
			return
		end
		local Animator = FindAnimator(Part)
		if not Animator then
			return
		end
		for _, Entry in Entries do
			if not Tracks[Entry.Token] then
				StartTrack(Animator, Entry)
			end
		end
	end
	SyncAnimations()
	Watch(Attributes.Animations, SyncAnimations)

	return function()
		Alive = false
		for _, Connection in Connections do
			Connection:Disconnect()
		end
		table.clear(Connections)
		for Token in Tracks do
			StopTrack(Token)
		end
	end
end

return Features
