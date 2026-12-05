--!native
local Types = require(script.Parent.Types)

local Config = {}

Config.Defaults = {
	WorkerCount = 3,
	TickRate = 1 / 20,
	NearDistance = 250,
	FarDistance = 600,
	LeaveMargin = 25,
	FarStride = 2,
	PositionEpsilon = 0.01,
	RotationEpsilon = 0.0002,
	MinBuffer = 0.05,
	MaxBuffer = 0.4,
	SnapshotCapacity = 16,
	HistorySeconds = 1.5,
	HistoryCapacity = 30,
	ReportTolerance = 10,
	ReportSpeedFactor = 0.4,
	ReportTimeout = 0.3,
	ClockInterval = 1,
	TrackCharacters = true,
	Broadcast = false,
	WorldOriginX = 0,
	WorldOriginY = 0,
	WorldOriginZ = 0,
	WorldRadius = 0,
	MaxExtrapolation = 0.1,
	MaxExtrapolationDistance = 4,
	MaxRewind = 0.5,
	RelayBacklog = 4,
	Debug = false,
}

local Limits: { [string]: { number } } = {
	WorkerCount = { 1, 16 },
	TickRate = { 1 / 60, 1 / 5 },
	NearDistance = { 1, 1e6 },
	FarDistance = { 1, 1e6 },
	LeaveMargin = { 0, 1e4 },
	FarStride = { 1, 16 },
	PositionEpsilon = { 0, 10 },
	RotationEpsilon = { 0, 1 },
	MinBuffer = { 0.01, 1 },
	MaxBuffer = { 0.05, 2 },
	SnapshotCapacity = { 4, 64 },
	HistorySeconds = { 0.1, 10 },
	ReportTolerance = { 0, 1e4 },
	ReportSpeedFactor = { 0, 5 },
	ReportTimeout = { 0.05, 5 },
	ClockInterval = { 0.25, 30 },
	WorldRadius = { 0, 1e6 },
	MaxExtrapolation = { 0, 0.5 },
	MaxExtrapolationDistance = { 0, 100 },
	MaxRewind = { 0.05, 5 },
	RelayBacklog = { 1, 16 },
}

function Config.Merge(Overrides: { [string]: any }?): Types.Config
	local Result: { [string]: any } = table.clone(Config.Defaults)
	if Overrides then
		for Key, Value in Overrides do
			local Default = Config.Defaults[Key :: any]
			if Default == nil then
				error(`Tempo: unknown config key '{Key}'`, 3)
			end
			if typeof(Value) ~= typeof(Default) then
				error(`Tempo: config key '{Key}' expects {typeof(Default)}`, 3)
			end
			local Limit = Limits[Key]
			if Limit and (Value < Limit[1] or Value > Limit[2]) then
				error(`Tempo: config key '{Key}' must be between {Limit[1]} and {Limit[2]}`, 3)
			end
			Result[Key] = Value
		end
	end
	if Result.MaxBuffer < Result.MinBuffer then
		Result.MaxBuffer = Result.MinBuffer
	end
	Result.WorkerCount = math.floor(Result.WorkerCount)
	Result.FarStride = math.floor(Result.FarStride)
	Result.SnapshotCapacity = math.floor(Result.SnapshotCapacity)
	Result.HistoryCapacity = math.max(8, math.ceil(Result.HistorySeconds / Result.TickRate))
	return Result :: any
end

return Config
