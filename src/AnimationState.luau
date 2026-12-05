--!native
local AnimationState = {}

local MaxEntries = 16
local MaxIdLength = 200

export type Entry = {
	Token: number,
	Id: string,
	Speed: number,
	Weight: number,
	Start: number,
}

function AnimationState.Valid(Id: string): boolean
	return #Id > 0 and #Id <= MaxIdLength and not string.find(Id, "[,;%c]")
end

function AnimationState.Encode(Entries: { Entry }): string
	local Parts = {}
	for Index = 1, math.min(#Entries, MaxEntries) do
		local Entry = Entries[Index]
		Parts[Index] = string.format("%d,%s,%.6g,%.6g,%.3f", Entry.Token, Entry.Id, Entry.Speed, Entry.Weight, Entry.Start)
	end
	return table.concat(Parts, ";")
end

function AnimationState.Decode(Text: string): { Entry }
	local Entries: { Entry } = {}
	if #Text == 0 or #Text > MaxEntries * (MaxIdLength + 64) then
		return Entries
	end
	for Chunk in string.gmatch(Text, "[^;]+") do
		if #Entries >= MaxEntries then
			break
		end
		local Token, Id, Speed, Weight, Start = string.match(Chunk, "^(%d+),([^,]+),([^,]+),([^,]+),([^,]+)$")
		local TokenNumber = tonumber(Token)
		local SpeedNumber = tonumber(Speed)
		local WeightNumber = tonumber(Weight)
		local StartNumber = tonumber(Start)
		if
			TokenNumber
			and Id
			and AnimationState.Valid(Id)
			and SpeedNumber
			and WeightNumber
			and StartNumber
			and SpeedNumber == SpeedNumber
			and WeightNumber == WeightNumber
			and StartNumber == StartNumber
			and math.abs(SpeedNumber) < 1e6
			and math.abs(WeightNumber) < 1e6
		then
			table.insert(Entries, {
				Token = TokenNumber,
				Id = Id,
				Speed = SpeedNumber,
				Weight = WeightNumber,
				Start = StartNumber,
			})
		end
	end
	return Entries
end

return AnimationState
