local Estimator = require("./build/Estimator")

local FrameRate = 60
local TickRate = 1 / 20
local MinBuffer = 0.05
local MaxBuffer = 0.4
local ClockInterval = 1
local Warmup = 6

local function NewRandom(Seed: number)
	local State = Seed
	return function(): number
		State = (State * 1103515245 + 12345) % 2147483648
		return State / 2147483648
	end
end

type Scenario = {
	Name: string,
	Seconds: number,
	ReadingError: (Time: number) -> number,
	ReadingNoise: number,
	ClockRate: number,
	Loss: number,
	Spike: boolean,
	InitialWrong: number,
}

local function Run(Config: Scenario, Slew: boolean)
	local Random = NewRandom(5)
	local Tracker = Estimator.New(TickRate)
	local Frames = Config.Seconds * FrameRate
	local function OsClock(Time: number): number
		return Time * Config.ClockRate
	end
	local function Reading(Time: number): number
		return Time + Config.ReadingError(Time) + (Random() - 0.5) * 2 * Config.ReadingNoise
	end
	local Offset = Reading(0) - OsClock(0) + Config.InitialWrong
	local Applied = Offset
	local NextSample = ClockInterval
	local Packets: { { Arrival: number, Stamp: number } } = {}
	local Stamp = 0
	while Stamp < Config.Seconds + 1 do
		Stamp += TickRate
		if Random() >= Config.Loss then
			local Latency = 0.06 + Random() * Random() * 0.04
			if Config.Spike and Random() < 0.01 then
				Latency += 0.12
			end
			table.insert(Packets, { Arrival = Stamp + Latency, Stamp = Stamp })
		end
	end
	table.sort(Packets, function(A, B)
		return A.Arrival < B.Arrival
	end)
	local Next = 1
	local Newest = -math.huge
	local Lags: { number } = {}
	local Underruns = 0
	local Counted = 0
	local Backward = 0
	local PreviousRender = nil
	local WorstRate = 1
	local BestRate = 1
	for Frame = 1, Frames do
		local Time = Frame / FrameRate
		if Time >= NextSample then
			NextSample += ClockInterval
			local Sample = Reading(Time) - OsClock(Time)
			local Difference = Sample - Offset
			if math.abs(Difference) > 0.5 then
				Offset = Sample
			else
				Offset += Difference * 0.2
			end
		end
		if Slew then
			local Difference = Offset - Applied
			if Difference > 0.25 or Difference < -0.25 then
				Applied = Offset
			else
				local Limit = 0.05 / FrameRate
				Applied += math.clamp(Difference, -Limit, Limit)
			end
		else
			Applied = Offset
		end
		local Now = OsClock(Time) + Applied
		while Next <= #Packets and Packets[Next].Arrival <= Time do
			local Packet = Packets[Next]
			Next += 1
			Newest = math.max(Newest, Packet.Stamp)
			Estimator.Observe(Tracker, Now - Packet.Stamp, Packet.Stamp, MinBuffer, MaxBuffer)
		end
		if Tracker.Ready then
			Estimator.Advance(Tracker, 1 / FrameRate)
			local Render = Now - Tracker.Delay
			if Time > Warmup then
				Counted += 1
				table.insert(Lags, Time - Render)
				if Render >= Newest then
					Underruns += 1
				end
				if PreviousRender then
					local Step = Render - PreviousRender
					if Step < 0 then
						Backward += 1
					end
					local Rate = Step * FrameRate
					WorstRate = math.min(WorstRate, Rate)
					BestRate = math.max(BestRate, Rate)
				end
			end
			PreviousRender = Render
		end
	end
	table.sort(Lags)
	local Sum = 0
	for _, Lag in Lags do
		Sum += Lag
	end
	local Mean = Sum / #Lags
	print(
		string.format(
			"%-52s %-6s lag mean %3.0f ms (p5 %3.0f, p95 %3.0f) | underrun %4.1f%% | backward %d | render speed %.2f..%.2f",
			Config.Name,
			if Slew then "slewed" else "stepped",
			Mean * 1000,
			Lags[math.floor(#Lags * 0.05)] * 1000,
			Lags[math.floor(#Lags * 0.95)] * 1000,
			Underruns / Counted * 100,
			Backward,
			WorstRate,
			BestRate
		)
	)
end

local function Constant(Value: number): (number) -> number
	return function()
		return Value
	end
end

local Scenarios: { Scenario } = {
	{ Name = "ideal clock, no loss", Seconds = 120, ReadingError = Constant(0), ReadingNoise = 0, ClockRate = 1, Loss = 0, Spike = false, InitialWrong = 0 },
	{ Name = "constant 250 ms reading error (must cancel out)", Seconds = 120, ReadingError = Constant(0.25), ReadingNoise = 0, ClockRate = 1, Loss = 0, Spike = false, InitialWrong = 0 },
	{ Name = "reading noise +-15 ms", Seconds = 120, ReadingError = Constant(0.03), ReadingNoise = 0.015, ClockRate = 1, Loss = 0, Spike = false, InitialWrong = 0 },
	{ Name = "reading noise +-15 ms, 2% loss, latency spikes", Seconds = 120, ReadingError = Constant(0.03), ReadingNoise = 0.015, ClockRate = 1, Loss = 0.02, Spike = true, InitialWrong = 0 },
	{ Name = "reading steps by 120 ms at t=60", Seconds = 120, ReadingError = function(Time: number) return if Time > 60 then 0.12 else 0 end, ReadingNoise = 0.005, ClockRate = 1, Loss = 0.01, Spike = false, InitialWrong = 0 },
	{ Name = "reading drifts 5 ms per second", Seconds = 120, ReadingError = function(Time: number) return Time * 0.005 end, ReadingNoise = 0.005, ClockRate = 1, Loss = 0.01, Spike = false, InitialWrong = 0 },
	{ Name = "local clock runs 0.05% fast", Seconds = 120, ReadingError = Constant(0), ReadingNoise = 0.005, ClockRate = 1.0005, Loss = 0.01, Spike = false, InitialWrong = 0 },
	{ Name = "bad initial offset (+0.6 s) corrected on first sync", Seconds = 120, ReadingError = Constant(0), ReadingNoise = 0.005, ClockRate = 1, Loss = 0.01, Spike = false, InitialWrong = 0.6 },
	{ Name = "bad initial offset (+0.3 s) slewed away", Seconds = 120, ReadingError = Constant(0), ReadingNoise = 0.005, ClockRate = 1, Loss = 0.01, Spike = false, InitialWrong = 0.3 },
}

for _, Scenario in Scenarios do
	Run(Scenario, false)
	Run(Scenario, true)
end
