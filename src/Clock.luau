--!native
local Clock = {}

Clock.Offset = 0

local function Measure(): number
	return workspace:GetServerTimeNow() - os.clock()
end

function Clock.Init()
	Clock.Offset = Measure()
end

function Clock.Now(): number
	return os.clock() + Clock.Offset
end

function Clock.Update(): number
	local Sample = Measure()
	local Difference = Sample - Clock.Offset
	if math.abs(Difference) > 0.5 then
		Clock.Offset = Sample
	else
		Clock.Offset += Difference * 0.2
	end
	return Clock.Offset
end

return Clock
