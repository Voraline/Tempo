--!native
local Codec = {}

Codec.HeaderSize = 4
Codec.FlagFull = 1
Codec.FlagTeleport = 2
Codec.FlagAged = 4
Codec.FlagCompact = 8
Codec.FlagNarrow = 16
Codec.BodyMask = 25
Codec.FlagCombinations = 32
Codec.MaxPacketSize = 900
Codec.SlotSize = 16
Codec.NarrowLimit = 255

local PositionScale = 64
local PositionInverse = 1 / PositionScale
local PositionLimit = 8388607
local AxisModulus = 16777216
local AxisHalf = 8388608
local AxisMask = 16777215
local TimeMask = 65535
local TimeHalf = 32768
local MillisecondScale = 0.001
local TwoPi = math.pi * 2
local YawScale = 65536 / TwoPi
local YawInverse = TwoPi / 65536
local QuaternionRange = 0.7071067811865476
local QuaternionScale = 1023 / (2 * QuaternionRange)
local QuaternionInverse = 2 * QuaternionRange / 1023
local CompactLimit = 32767
local CompactCenter = 32768

local WorldX = 0
local WorldY = 0
local WorldZ = 0
local WorldRadius = 0
local CompactScale = 0
local CompactStep = 0

local BodySizes = table.create(Codec.FlagCombinations, 0)
local EntrySizes = table.create(Codec.FlagCombinations, 0)
for Flags = 0, Codec.FlagCombinations - 1 do
	local Size = if bit32.band(Flags, Codec.FlagNarrow) ~= 0 then 1 else 2
	Size += if bit32.band(Flags, Codec.FlagCompact) ~= 0 then 6 else 9
	Size += if bit32.band(Flags, Codec.FlagFull) ~= 0 then 4 else 2
	BodySizes[Flags + 1] = Size
	EntrySizes[Flags + 1] = Size + (if bit32.band(Flags, Codec.FlagAged) ~= 0 then 1 else 0)
end

function Codec.BodySize(Flags: number): number
	return BodySizes[Flags + 1]
end

function Codec.EntrySize(Flags: number): number
	return EntrySizes[Flags + 1]
end

function Codec.SetWorld(X: number, Y: number, Z: number, Radius: number)
	WorldX = X
	WorldY = Y
	WorldZ = Z
	WorldRadius = Radius
	if Radius > 0 then
		CompactScale = CompactLimit / Radius
		CompactStep = Radius / CompactLimit
	else
		CompactScale = 0
		CompactStep = 0
	end
end

function Codec.HasWorld(): boolean
	return WorldRadius > 0
end

function Codec.BodyFlags(Id: number, X: number, Y: number, Z: number, Full: boolean): number
	local Flags = if Full then Codec.FlagFull else 0
	if Id <= Codec.NarrowLimit then
		Flags += Codec.FlagNarrow
	end
	if
		WorldRadius > 0
		and math.abs(X - WorldX) <= WorldRadius
		and math.abs(Y - WorldY) <= WorldRadius
		and math.abs(Z - WorldZ) <= WorldRadius
	then
		Flags += Codec.FlagCompact
	end
	return Flags
end

function Codec.PackTime(Time: number): number
	return bit32.band(math.floor(Time * 1000 + 0.5), TimeMask)
end

function Codec.UnpackTime(Packed: number, Reference: number): number
	local ReferenceMilliseconds = math.floor(Reference * 1000)
	local Difference = bit32.band(Packed - bit32.band(ReferenceMilliseconds, TimeMask) + TimeHalf, TimeMask) - TimeHalf
	return (ReferenceMilliseconds + Difference) * MillisecondScale
end

function Codec.WriteHeader(Out: buffer, Offset: number, Time: number, Flags: number, Count: number)
	buffer.writeu16(Out, Offset, Codec.PackTime(Time))
	buffer.writeu8(Out, Offset + 2, Flags)
	buffer.writeu8(Out, Offset + 3, Count)
end

local function WriteAxis(Out: buffer, Offset: number, Value: number)
	local Scaled = bit32.band(math.clamp(math.floor(Value * PositionScale + 0.5), -PositionLimit, PositionLimit), AxisMask)
	buffer.writeu16(Out, Offset, bit32.band(Scaled, 65535))
	buffer.writeu8(Out, Offset + 2, bit32.rshift(Scaled, 16))
end

local function ReadAxis(In: buffer, Offset: number): number
	local Value = buffer.readu16(In, Offset) + buffer.readu8(In, Offset + 2) * 65536
	if Value >= AxisHalf then
		Value -= AxisModulus
	end
	return Value * PositionInverse
end

local function WriteCompact(Out: buffer, Offset: number, Value: number, Origin: number)
	buffer.writeu16(
		Out,
		Offset,
		math.clamp(math.floor((Value - Origin) * CompactScale + 0.5), -CompactLimit, CompactLimit) + CompactCenter
	)
end

local function ReadCompact(In: buffer, Offset: number, Origin: number): number
	return (buffer.readu16(In, Offset) - CompactCenter) * CompactStep + Origin
end

local function QuantizeComponent(Value: number): number
	return math.clamp(math.floor((Value + QuaternionRange) * QuaternionScale + 0.5), 0, 1023)
end

function Codec.PackQuaternion(X: number, Y: number, Z: number, W: number): number
	local Largest = 0
	local Peak = math.abs(X)
	local AbsoluteY = math.abs(Y)
	local AbsoluteZ = math.abs(Z)
	local AbsoluteW = math.abs(W)
	if AbsoluteY > Peak then
		Largest = 1
		Peak = AbsoluteY
	end
	if AbsoluteZ > Peak then
		Largest = 2
		Peak = AbsoluteZ
	end
	if AbsoluteW > Peak then
		Largest = 3
	end
	local Dominant = if Largest == 0 then X elseif Largest == 1 then Y elseif Largest == 2 then Z else W
	if Dominant < 0 then
		X, Y, Z, W = -X, -Y, -Z, -W
	end
	local First, Second, Third
	if Largest == 0 then
		First, Second, Third = Y, Z, W
	elseif Largest == 1 then
		First, Second, Third = X, Z, W
	elseif Largest == 2 then
		First, Second, Third = X, Y, W
	else
		First, Second, Third = X, Y, Z
	end
	return Largest * 1073741824 + QuantizeComponent(First) * 1048576 + QuantizeComponent(Second) * 1024 + QuantizeComponent(Third)
end

function Codec.UnpackQuaternion(Packed: number): (number, number, number, number)
	local Largest = bit32.rshift(Packed, 30)
	local First = bit32.band(bit32.rshift(Packed, 20), 1023) * QuaternionInverse - QuaternionRange
	local Second = bit32.band(bit32.rshift(Packed, 10), 1023) * QuaternionInverse - QuaternionRange
	local Third = bit32.band(Packed, 1023) * QuaternionInverse - QuaternionRange
	local Rest = math.sqrt(math.max(0, 1 - First * First - Second * Second - Third * Third))
	if Largest == 0 then
		return Rest, First, Second, Third
	elseif Largest == 1 then
		return First, Rest, Second, Third
	elseif Largest == 2 then
		return First, Second, Rest, Third
	end
	return First, Second, Third, Rest
end

function Codec.WriteBody(
	Out: buffer,
	Offset: number,
	Id: number,
	X: number,
	Y: number,
	Z: number,
	Flags: number,
	A: number,
	B: number,
	C: number,
	D: number
): number
	local Cursor = Offset
	if bit32.band(Flags, Codec.FlagNarrow) ~= 0 then
		buffer.writeu8(Out, Cursor, Id)
		Cursor += 1
	else
		buffer.writeu16(Out, Cursor, Id)
		Cursor += 2
	end
	if bit32.band(Flags, Codec.FlagCompact) ~= 0 then
		WriteCompact(Out, Cursor, X, WorldX)
		WriteCompact(Out, Cursor + 2, Y, WorldY)
		WriteCompact(Out, Cursor + 4, Z, WorldZ)
		Cursor += 6
	else
		WriteAxis(Out, Cursor, X)
		WriteAxis(Out, Cursor + 3, Y)
		WriteAxis(Out, Cursor + 6, Z)
		Cursor += 9
	end
	if bit32.band(Flags, Codec.FlagFull) ~= 0 then
		buffer.writeu32(Out, Cursor, Codec.PackQuaternion(A, B, C, D))
		Cursor += 4
	else
		buffer.writeu16(Out, Cursor, bit32.band(math.floor(A * YawScale + 0.5), 65535))
		Cursor += 2
	end
	return Cursor - Offset
end

function Codec.ReadBody(
	In: buffer,
	Offset: number,
	Flags: number
): (number, number, number, number, number, number, number, number)
	local Cursor = Offset
	local Id
	if bit32.band(Flags, Codec.FlagNarrow) ~= 0 then
		Id = buffer.readu8(In, Cursor)
		Cursor += 1
	else
		Id = buffer.readu16(In, Cursor)
		Cursor += 2
	end
	local X, Y, Z
	if bit32.band(Flags, Codec.FlagCompact) ~= 0 then
		X = ReadCompact(In, Cursor, WorldX)
		Y = ReadCompact(In, Cursor + 2, WorldY)
		Z = ReadCompact(In, Cursor + 4, WorldZ)
		Cursor += 6
	else
		X = ReadAxis(In, Cursor)
		Y = ReadAxis(In, Cursor + 3)
		Z = ReadAxis(In, Cursor + 6)
		Cursor += 9
	end
	if bit32.band(Flags, Codec.FlagFull) ~= 0 then
		local A, B, C, D = Codec.UnpackQuaternion(buffer.readu32(In, Cursor))
		return Id, X, Y, Z, A, B, C, D
	end
	return Id, X, Y, Z, buffer.readu16(In, Cursor) * YawInverse, 0, 0, 0
end

return Codec
