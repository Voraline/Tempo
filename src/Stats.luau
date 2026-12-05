--!native
local Stats = {}

local Gauges = { "Entities", "Viewers", "Active", "Owned" }
local Rates = { "Packets", "Bytes", "Entries", "Accepted", "Rejected", "Limited", "Underruns", "Extrapolated" }

local function Number(Value: any): number
	if type(Value) == "number" and Value == Value then
		return Value
	end
	return 0
end

function Stats.Aggregate(Source: any, Count: number): { [string]: number }
	local Total: { [string]: number } = {}
	for _, Key in Gauges do
		Total[Key] = 0
	end
	for _, Key in Rates do
		Total[Key] = 0
	end
	local TickTime = 0
	local Ticks = 0
	local StepTime = 0
	local Frames = 0
	local DelaySum = 0
	local DelayCount = 0
	for Shard = 1, Count do
		local Record = Source[Shard]
		if Record then
			local Window = Number(Record.Window)
			if Window < 0.001 then
				Window = 1
			end
			for _, Key in Gauges do
				Total[Key] = (Total[Key] or 0) + Number(Record[Key])
			end
			for _, Key in Rates do
				Total[Key] = (Total[Key] or 0) + Number(Record[Key]) / Window
			end
			TickTime += Number(Record.TickTime)
			Ticks += Number(Record.Ticks)
			StepTime += Number(Record.StepTime)
			Frames += Number(Record.Frames)
			DelaySum += Number(Record.DelaySum)
			DelayCount += Number(Record.DelayCount)
		end
	end
	Total.TickMs = if Ticks > 0 then TickTime / Ticks * 1000 else 0
	Total.StepMs = if Frames > 0 then StepTime / Frames * 1000 else 0
	Total.DelayMs = if DelayCount > 0 then DelaySum / DelayCount * 1000 else 0
	return Total
end

function Stats.Format(Title: string, Kind: string, Values: { [string]: number }): string
	local Lines = { Title }
	local function Add(Label: string, Value: string)
		table.insert(Lines, string.format("  %-12s %s", Label, Value))
	end
	Add("entities", string.format("%d", Values.Entities or 0))
	if Kind == "Server" then
		Add("viewers", string.format("%d", Values.Viewers or 0))
		Add("tick", string.format("%.3f ms", Values.TickMs or 0))
		Add("sent", string.format("%.1f packets/s, %.0f bytes/s, %.0f entries/s", Values.Packets or 0, Values.Bytes or 0, Values.Entries or 0))
		Add("reports/s", string.format("%.0f ok, %.0f rejected, %.0f limited", Values.Accepted or 0, Values.Rejected or 0, Values.Limited or 0))
	else
		Add("active", string.format("%d  (owned %d)", Values.Active or 0, Values.Owned or 0))
		Add("step", string.format("%.3f ms", Values.StepMs or 0))
		Add("delay", string.format("%.0f ms", Values.DelayMs or 0))
		Add("received", string.format("%.1f packets/s, %.0f bytes/s, %.0f entries/s", Values.Packets or 0, Values.Bytes or 0, Values.Entries or 0))
		Add("underruns/s", string.format("%.1f  (extrapolated %.1f)", Values.Underruns or 0, Values.Extrapolated or 0))
	end
	return table.concat(Lines, "\n")
end

return Stats
