--!native
local Estimator = {}

local IntervalAlpha = 0.2
local JitterAlpha = 0.1
local SmoothAlpha = 0.1
local ResetThreshold = 0.25
local SnapThreshold = 0.2
local SlewRate = 0.1

export type Estimator = {
	Ready: boolean,
	Smoothed: number,
	Jitter: number,
	LastMeasured: number,
	LastTime: number,
	Interval: number,
	BaseInterval: number,
	Target: number,
	Delay: number,
}

function Estimator.New(Interval: number): Estimator
	return {
		Ready = false,
		Smoothed = 0,
		Jitter = 0,
		LastMeasured = 0,
		LastTime = 0,
		Interval = Interval,
		BaseInterval = Interval,
		Target = 0,
		Delay = 0,
	}
end

function Estimator.Reset(Self: Estimator)
	Self.Ready = false
	Self.Jitter = 0
	Self.Interval = Self.BaseInterval
end

local function Buffer(Self: Estimator, MinBuffer: number, MaxBuffer: number): number
	return math.clamp(Self.Interval + 2 * Self.Jitter, MinBuffer, MaxBuffer)
end

function Estimator.Observe(Self: Estimator, Measured: number, Time: number, MinBuffer: number, MaxBuffer: number)
	if not Self.Ready then
		Self.Ready = true
		Self.Smoothed = Measured
		Self.LastMeasured = Measured
		Self.LastTime = Time
		Self.Target = Measured + Buffer(Self, MinBuffer, MaxBuffer)
		Self.Delay = Self.Target
		return
	end
	local Gap = Time - Self.LastTime
	if Gap > 0 then
		if Gap <= Self.Interval * 3 then
			Self.Interval += (Gap - Self.Interval) * IntervalAlpha
		end
		Self.LastTime = Time
		Self.Jitter += (math.abs(Measured - Self.LastMeasured) - Self.Jitter) * JitterAlpha
		if math.abs(Measured - Self.Smoothed) > ResetThreshold then
			Self.Smoothed = Measured
		else
			Self.Smoothed += (Measured - Self.Smoothed) * SmoothAlpha
		end
		Self.LastMeasured = Measured
	end
	Self.Target = Self.Smoothed + Buffer(Self, MinBuffer, MaxBuffer)
end

function Estimator.Advance(Self: Estimator, Dt: number)
	local Difference = Self.Target - Self.Delay
	if Difference > SnapThreshold or Difference < -SnapThreshold then
		Self.Delay = Self.Target
		return
	end
	local Step = Dt * SlewRate
	if Difference > Step then
		Self.Delay += Step
	elseif Difference < -Step then
		Self.Delay -= Step
	else
		Self.Delay = Self.Target
	end
end

return Estimator
