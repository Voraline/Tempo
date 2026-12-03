--!native
local RunService = game:GetService("RunService")

local Lock = {}

local LockerName = "TempoLocker"

function Lock.Apply(Part: BasePart): BasePart
	local Existing = Part:FindFirstChild(LockerName)
	if Existing then
		local Weld = Existing:FindFirstChildOfClass("Weld")
		if Weld and Weld.Part0 then
			return Weld.Part0
		end
		Existing:Destroy()
	end
	local Origin = Part.CFrame
	local Container = Instance.new("Camera")
	Container.Name = LockerName
	Container.Archivable = false
	local Locker = Instance.new("Part")
	Locker.Name = "TempoLockerPart"
	Locker.CustomPhysicalProperties = PhysicalProperties.new(0.0001, 0, 0, 0, 0)
	Locker.CanCollide = false
	Locker.CanQuery = false
	Locker.CanTouch = false
	Locker.Transparency = 1
	Locker.Massless = false
	Locker.RootPriority = 126
	Locker.Size = Vector3.zero
	Locker.Parent = Container
	local Weld = Instance.new("Weld")
	Weld.Part0 = Locker
	Weld.Part1 = Part
	Weld.Parent = Container
	Container.Parent = Part
	Part.CFrame = Origin
	if RunService:IsServer() and Locker:CanSetNetworkOwnership() then
		Locker:SetNetworkOwner(nil)
	end
	return Locker
end

function Lock.Remove(Part: BasePart)
	local Existing = Part:FindFirstChild(LockerName)
	if Existing then
		local Origin = Part.CFrame
		Existing:Destroy()
		Part.CFrame = Origin
	end
end

return Lock
