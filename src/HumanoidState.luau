--!native
local HumanoidState = {}

local Ragdoll = 1
local Physics = 16

function HumanoidState.MaskFrom(Values: { number }, IsEnabled: (number) -> boolean): number
	local Mask = 0
	for _, Value in Values do
		if not IsEnabled(Value) then
			Mask += 2 ^ Value
		end
	end
	return Mask
end

function HumanoidState.Apply(Mask: number, Values: { number }, SetEnabled: (number, boolean) -> ())
	for _, Value in Values do
		SetEnabled(Value, bit32.band(Mask, bit32.lshift(1, Value)) == 0)
	end
end

function HumanoidState.ClientState(Value: number): number
	if Value == Ragdoll then
		return Physics
	end
	return Value
end

return HumanoidState
