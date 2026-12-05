local Passed = 0
local Failed = 0

local function Check(Name: string, Condition: boolean, Detail: any?)
	if Condition then
		Passed += 1
	else
		Failed += 1
		print("FAIL", Name, Detail)
	end
end

local function Near(A: number, B: number, Tolerance: number): boolean
	return math.abs(A - B) <= Tolerance
end

local function NewRandom(Seed: number)
	local State = Seed
	local Generator = {}
	function Generator:NextNumber(Minimum: number, Maximum: number): number
		State = (State * 1103515245 + 12345) % 2147483648
		return Minimum + (Maximum - Minimum) * (State / 2147483648)
	end
	return Generator
end

local Codec = require("./build/Codec")
local Interpolation = require("./build/Interpolation")
local Snapshots = require("./build/Snapshots")
local Estimator = require("./build/Estimator")
local Mounts = require("./build/Mounts")
local AnimationState = require("./build/AnimationState")
local HumanoidState = require("./build/HumanoidState")
local Stats = require("./build/Stats")

local BodyCombinations = { 0, 1, 8, 9, 16, 17, 24, 25 }

do
	for Flags = 0, 31 do
		local Size = (if bit32.band(Flags, 16) ~= 0 then 1 else 2) + (if bit32.band(Flags, 8) ~= 0 then 6 else 9) + (if bit32.band(Flags, 1) ~= 0 then 4 else 2)
		Check("BodySize" .. Flags, Codec.BodySize(Flags) == Size, Codec.BodySize(Flags))
		Check("EntrySize" .. Flags, Codec.EntrySize(Flags) == Size + (if bit32.band(Flags, 4) ~= 0 then 1 else 0), Codec.EntrySize(Flags))
	end
	Check("HeaderSize", Codec.HeaderSize == 4)
	Check("SmallestEntry", Codec.EntrySize(8 + 16) == 9 and Codec.EntrySize(8 + 16 + 4) == 10)
end

do
	local OriginX, OriginY, OriginZ, Radius = 100, 5, -50, 512
	Codec.SetWorld(OriginX, OriginY, OriginZ, Radius)
	Check("HasWorld", Codec.HasWorld())
	local Generator = NewRandom(31)
	local Out = buffer.create(64)
	local CompactStep = Radius / 32767
	for _, Flags in BodyCombinations do
		local Compact = bit32.band(Flags, 8) ~= 0
		local Narrow = bit32.band(Flags, 16) ~= 0
		local Full = bit32.band(Flags, 1) ~= 0
		for Trial = 1, 300 do
			local Id = if Narrow then math.floor(Generator:NextNumber(0, 255.99)) else math.floor(Generator:NextNumber(256, 65535.99))
			local Reach = if Compact then Radius else 120000
			local X = if Compact then OriginX + Generator:NextNumber(-Reach, Reach) else Generator:NextNumber(-Reach, Reach)
			local Y = if Compact then OriginY + Generator:NextNumber(-Reach, Reach) else Generator:NextNumber(-Reach, Reach)
			local Z = if Compact then OriginZ + Generator:NextNumber(-Reach, Reach) else Generator:NextNumber(-Reach, Reach)
			local Yaw = Generator:NextNumber(0, 2 * math.pi - 0.001)
			local QX, QY, QZ, QW = Generator:NextNumber(-1, 1), Generator:NextNumber(-1, 1), Generator:NextNumber(-1, 1), Generator:NextNumber(-1, 1)
			local Length = math.sqrt(QX * QX + QY * QY + QZ * QZ + QW * QW)
			QX, QY, QZ, QW = QX / Length, QY / Length, QZ / Length, QW / Length
			local Written = if Full then Codec.WriteBody(Out, 3, Id, X, Y, Z, Flags, QX, QY, QZ, QW) else Codec.WriteBody(Out, 3, Id, X, Y, Z, Flags, Yaw, 0, 0, 0)
			if Written ~= Codec.BodySize(Flags) then
				Check("WrittenSize" .. Flags, false, Written)
			end
			local ReadId, ReadX, ReadY, ReadZ, A, B, C, D = Codec.ReadBody(Out, 3, Flags)
			local Tolerance = if Compact then CompactStep / 2 + 1e-9 else 1 / 128 + 1e-9
			local Good = ReadId == Id and Near(ReadX, X, Tolerance) and Near(ReadY, Y, Tolerance) and Near(ReadZ, Z, Tolerance)
			if Full then
				Good = Good and math.abs(A * QX + B * QY + C * QZ + D * QW) > 0.99999
			else
				Good = Good and Near(A, Yaw, 2 * math.pi / 65536)
			end
			if not Good then
				Check("Roundtrip" .. Flags, false, { Id, ReadId, X, ReadX, Y, ReadY, Z, ReadZ })
			else
				Passed += 1
			end
		end
	end
	Check("CompactIsFinerThanGrid", CompactStep < 1 / 63)
end

do
	Codec.SetWorld(10, 0, 20, 100)
	Check("FlagsNarrowLow", bit32.band(Codec.BodyFlags(255, 10, 0, 20, false), 16) ~= 0)
	Check("FlagsNarrowHigh", bit32.band(Codec.BodyFlags(256, 10, 0, 20, false), 16) == 0)
	Check("FlagsCompactInside", bit32.band(Codec.BodyFlags(1, 10, 0, 20, false), 8) ~= 0)
	Check("FlagsCompactEdge", bit32.band(Codec.BodyFlags(1, 110, 100, -80, false), 8) ~= 0)
	Check("FlagsCompactOutsideX", bit32.band(Codec.BodyFlags(1, 110.01, 0, 20, false), 8) == 0)
	Check("FlagsCompactOutsideY", bit32.band(Codec.BodyFlags(1, 10, -100.01, 20, false), 8) == 0)
	Check("FlagsCompactOutsideZ", bit32.band(Codec.BodyFlags(1, 10, 0, 120.5, false), 8) == 0)
	Check("FlagsFull", bit32.band(Codec.BodyFlags(1, 10, 0, 20, true), 1) ~= 0)
	local Out = buffer.create(32)
	Codec.WriteBody(Out, 0, 7, 110, 100, -80, Codec.BodyFlags(7, 110, 100, -80, false), 1, 0, 0, 0)
	local _, EdgeX, EdgeY, EdgeZ = Codec.ReadBody(Out, 0, Codec.BodyFlags(7, 110, 100, -80, false))
	Check("CompactEdgeRoundtrip", Near(EdgeX, 110, 0.01) and Near(EdgeY, 100, 0.01) and Near(EdgeZ, -80, 0.01), { EdgeX, EdgeY, EdgeZ })
	Codec.SetWorld(0, 0, 0, 0)
	Check("NoWorld", not Codec.HasWorld())
	Check("NoWorldNeverCompact", bit32.band(Codec.BodyFlags(1, 0, 0, 0, false), 8) == 0)
end

do
	local Generator = NewRandom(7)
	local Worst = 0
	for Index = 1, 5000 do
		local X, Y, Z, W = Generator:NextNumber(-1, 1), Generator:NextNumber(-1, 1), Generator:NextNumber(-1, 1), Generator:NextNumber(-1, 1)
		local Length = math.sqrt(X * X + Y * Y + Z * Z + W * W)
		X, Y, Z, W = X / Length, Y / Length, Z / Length, W / Length
		local A, B, C, D = Codec.UnpackQuaternion(Codec.PackQuaternion(X, Y, Z, W))
		Worst = math.max(Worst, 1 - math.abs(A * X + B * Y + C * Z + D * W))
		if not Near(math.sqrt(A * A + B * B + C * C + D * D), 1, 0.01) then
			Check("QuaternionLength", false)
		end
	end
	Check("QuaternionAccuracy", Worst < 1e-5, Worst)
end

do
	local Reference = 1767225600.1234
	for _, Offset in { 0, 0.25, -0.25, 3.5, -3.5, 12, -12, 30, -30 } do
		local Time = Reference + Offset
		local Back = Codec.UnpackTime(Codec.PackTime(Time), Reference)
		Check("Time" .. Offset, Near(Back, Time, 0.0006), Back - Time)
	end
	local Edge = 65.536 * 25000 - 0.2
	for _, Step in { 0.05, 0.19, 0.2, 0.21, 0.5, 2 } do
		local Back = Codec.UnpackTime(Codec.PackTime(Edge + Step), Edge)
		Check("TimeWrap" .. Step, Near(Back, Edge + Step, 0.0006), Back - (Edge + Step))
	end
	Check("PackTimeRange", Codec.PackTime(Reference) >= 0 and Codec.PackTime(Reference) < 65536)
	Check("PackTimeNegativeFraction", Codec.PackTime(Reference) == math.floor(Reference * 1000 + 0.5) % 65536)
	local Out = buffer.create(16)
	Codec.WriteHeader(Out, 2, 99.5, 5, 40)
	Check("Header", buffer.readu8(Out, 4) == 5 and buffer.readu8(Out, 5) == 40 and buffer.readu16(Out, 2) == 99500 % 65536)
end

do
	Codec.SetWorld(0, 0, 0, 512)
	local Generator = NewRandom(77)
	local TickTime = 1767225600.5
	local Entities = {}
	for Index = 1, 160 do
		local Wide = Index % 5 == 0
		local Reach = if Wide then 90000 else 400
		table.insert(Entities, {
			Id = if Index <= 120 then Index else 1000 + Index,
			X = Generator:NextNumber(-Reach, Reach),
			Y = Generator:NextNumber(-30, 30),
			Z = Generator:NextNumber(-Reach, Reach),
			Yaw = Generator:NextNumber(0, 6.2),
			Full = Index % 7 == 0,
			Teleport = Index % 11 == 0,
			Age = if Index % 3 == 0 then math.floor(Generator:NextNumber(0, 120)) else 0,
		})
	end
	local EntryBuffer = buffer.create(Codec.SlotSize * #Entities)
	local Bins = {}
	for Flags = 0, 31 do
		Bins[Flags] = {}
	end
	for Index, Entity in Entities do
		Entity.Slot = (Index - 1) * Codec.SlotSize
		Entity.Body = Codec.BodyFlags(Entity.Id, Entity.X, Entity.Y, Entity.Z, Entity.Full)
		Codec.WriteBody(EntryBuffer, Entity.Slot, Entity.Id, Entity.X, Entity.Y, Entity.Z, Entity.Body, if Entity.Full then 0 else Entity.Yaw, 0, 0, if Entity.Full then 1 else 0)
		local Flags = Entity.Body
		if Entity.Teleport then
			Flags += 2
		elseif Entity.Age > 0 then
			Flags += 4
		end
		Entity.Group = Flags
		table.insert(Bins[Flags], Entity)
	end
	local Packets = {}
	local Out = buffer.create(1024)
	local Cursor = 0
	local function Emit()
		if Cursor > 0 then
			local Packet = buffer.create(Cursor)
			buffer.copy(Packet, 0, Out, 0, Cursor)
			table.insert(Packets, Packet)
			Cursor = 0
		end
	end
	for Flags = 0, 31 do
		local Bin = Bins[Flags]
		local Size = Codec.EntrySize(Flags)
		local BodySize = Codec.BodySize(Flags)
		local Index = 1
		while Index <= #Bin do
			local Fit = (Codec.MaxPacketSize - Cursor - Codec.HeaderSize) // Size
			if Fit < 1 then
				Emit()
				Fit = (Codec.MaxPacketSize - Codec.HeaderSize) // Size
			end
			local Count = math.min(Fit, #Bin - Index + 1, 255)
			Codec.WriteHeader(Out, Cursor, TickTime, Flags, Count)
			Cursor += Codec.HeaderSize
			for Step = 0, Count - 1 do
				local Entity = Bin[Index + Step]
				buffer.copy(Out, Cursor, EntryBuffer, Entity.Slot, BodySize)
				if bit32.band(Flags, 4) ~= 0 then
					buffer.writeu8(Out, Cursor + BodySize, Entity.Age)
				end
				Cursor += Size
			end
			Index += Count
		end
	end
	Emit()
	Check("StreamPacketsBounded", #Packets >= 2)
	local Oversized = false
	for _, Packet in Packets do
		if buffer.len(Packet) > Codec.MaxPacketSize then
			Oversized = true
		end
	end
	Check("StreamNoOversizedPacket", not Oversized)
	local Seen = {}
	local Duplicate = false
	for _, Packet in Packets do
		local Length = buffer.len(Packet)
		local Position = 0
		while Position + Codec.HeaderSize <= Length do
			local GroupTime = Codec.UnpackTime(buffer.readu16(Packet, Position), TickTime + 0.01)
			local Flags = buffer.readu8(Packet, Position + 2)
			local Count = buffer.readu8(Packet, Position + 3)
			Position += Codec.HeaderSize
			local Size = Codec.EntrySize(Flags)
			local BodySize = Codec.BodySize(Flags)
			if Position + Size * Count > Length then
				Check("StreamTruncated", false)
				break
			end
			for _ = 1, Count do
				local Id, X, Y, Z, A, B, C, D = Codec.ReadBody(Packet, Position, Flags)
				local Time = GroupTime
				if bit32.band(Flags, 4) ~= 0 then
					Time -= buffer.readu8(Packet, Position + BodySize) * 0.001
				end
				if Seen[Id] then
					Duplicate = true
				end
				Seen[Id] = { X = X, Y = Y, Z = Z, A = A, B = B, C = C, D = D, Time = Time, Flags = Flags }
				Position += Size
			end
		end
	end
	Check("StreamNoDuplicates", not Duplicate)
	local AllGood = true
	local Count = 0
	for _, Entity in Entities do
		Count += 1
		local Got = Seen[Entity.Id]
		local Compact = bit32.band(Entity.Body, 8) ~= 0
		local Tolerance = if Compact then 512 / 32767 / 2 + 1e-9 else 1 / 128 + 1e-9
		local Good = Got ~= nil
			and Got.Flags == Entity.Group
			and Near(Got.X, Entity.X, Tolerance)
			and Near(Got.Y, Entity.Y, Tolerance)
			and Near(Got.Z, Entity.Z, Tolerance)
			and Near(Got.Time, TickTime - (if Entity.Teleport then 0 else Entity.Age) * 0.001, 0.0006)
		if Good and not Entity.Full then
			Good = Near(Got.A, Entity.Yaw, 2 * math.pi / 65536)
		end
		if not Good then
			AllGood = false
			print("stream mismatch", Entity.Id, Got and Got.Flags, Entity.Group)
		end
	end
	Check("StreamAllEntitiesRecovered", AllGood and Count == 160)
	local CompactCount = 0
	for _, Entity in Entities do
		if bit32.band(Entity.Body, 8) ~= 0 then
			CompactCount += 1
		end
	end
	Check("StreamMixesCompactAndWide", CompactCount > 100 and CompactCount < 160, CompactCount)
	Codec.SetWorld(0, 0, 0, 0)
end

do
	local X, Y, Z = Interpolation.Hermite(0, 0, 0, 10, 0, 0, 10, 0, 0, 10, 0, 0, 1, 1, 0.5, 1)
	Check("HermiteLinear", Near(X, 5, 1e-9) and Y == 0 and Z == 0, X)
	X = Interpolation.Hermite(0, 0, 0, 10, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 0, 1)
	Check("HermiteStart", X == 0)
	X = Interpolation.Hermite(0, 0, 0, 10, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1)
	Check("HermiteEnd", Near(X, 10, 1e-9), X)
	X = Interpolation.Hermite(5, 0, 0, 5, 0, 0, 100, 0, 0, 100, 0, 0, 0, 0, 0.5, 1)
	Check("HermiteScaleZero", Near(X, 5, 1e-9), X)
	Check("LerpAngleWrap", Near(Interpolation.LerpAngle(6.2, 0.1, 0.5), 6.2 + ((0.1 - 6.2 + math.pi) % (2 * math.pi) - math.pi) * 0.5, 1e-9))
	Check("LerpAngleWrapBack", Near(Interpolation.LerpAngle(0.1, 6.2, 0.5), 0.1 + ((6.2 - 0.1 + math.pi) % (2 * math.pi) - math.pi) * 0.5, 1e-9))
	Check("LerpAngleDirect", Near(Interpolation.LerpAngle(1, 2, 0.25), 1.25, 1e-9))
	local A, B, C, D = Interpolation.Nlerp(0, 0, 0, 1, 0, 0, 0, -1, 0.5)
	Check("NlerpSign", Near(D, 1, 1e-9) and Near(A, 0, 1e-9), D)
	local Generator = NewRandom(21)
	local Worst = 0
	for _ = 1, 4000 do
		local function Unit()
			local QX, QY, QZ, QW = Generator:NextNumber(-1, 1), Generator:NextNumber(-1, 1), Generator:NextNumber(-1, 1), Generator:NextNumber(-1, 1)
			local Length = math.sqrt(QX * QX + QY * QY + QZ * QZ + QW * QW)
			return QX / Length, QY / Length, QZ / Length, QW / Length
		end
		local AX, AY, AZ, AW = Unit()
		local BX, BY, BZ, BW = Unit()
		local RX, RY, RZ, RW = Interpolation.Nlerp(AX, AY, AZ, AW, BX, BY, BZ, BW, Generator:NextNumber(0, 1))
		Worst = math.max(Worst, math.abs(math.sqrt(RX * RX + RY * RY + RZ * RZ + RW * RW) - 1))
	end
	Check("NlerpNormalizedWithoutDivide", Worst < 1e-6, Worst)
end

do
	local Snap = Snapshots.New(8)
	for Index = 1, 5 do
		Snapshots.Push(Snap, Index * 0.05, Index * 1.0, 0, 0, 0, 0, 0, 0, 0.05)
	end
	Check("Count", Snapshots.Count(Snap) == 5)
	local X, Y, Z, A, B, C, D, Settled = Snapshots.Sample(Snap, 0.125, false)
	Check("SampleMid", Near(X, 2.5, 0.05) and not Settled, X)
	X, _, _, _, _, _, _, Settled = Snapshots.Sample(Snap, 10, false)
	Check("SampleSettled", X == 5 and Settled)
	X, _, _, _, _, _, _, Settled = Snapshots.Sample(Snap, -10, false)
	Check("SampleBefore", X == 1 and not Settled)
	Snapshots.Push(Snap, 0.175, 3.5, 0, 0, 0, 0, 0, 0, 0.05)
	Check("InsertOrder", Snap.Times[Snap.First + 2] == 0.15 or Snap.Times[Snap.First + 3] == 0.175, Snap.Times[Snap.First + 3])
	Check("InsertCount", Snapshots.Count(Snap) == 6)
	Check("Duplicate", Snapshots.Push(Snap, 0.175, 9, 0, 0, 0, 0, 0, 0, 0.05) == false)
	for Index = 1, 100 do
		Snapshots.Push(Snap, 1 + Index * 0.05, 100 + Index, 0, 0, 0, 0, 0, 0, 0.05)
	end
	Check("CapacityBound", Snapshots.Count(Snap) == 8, Snapshots.Count(Snap))
	local Previous = -math.huge
	local Sorted = true
	for Index = Snap.First, Snap.Last do
		if Snap.Times[Index] <= Previous then
			Sorted = false
		end
		Previous = Snap.Times[Index]
	end
	Check("SortedAfterCompaction", Sorted)
	X = Snapshots.Sample(Snap, 1 + 98.5 * 0.05, false)
	Check("SampleAfterCompaction", Near(X, 198.5, 0.05), X)
	Check("TooOldDropped", Snapshots.Push(Snap, 0.01, 0, 0, 0, 0, 0, 0, 0, 0.05) == false)
end

do
	local Snap = Snapshots.New(16)
	Snapshots.Push(Snap, 1.00, 0, 0, 0, 0, 0, 0, 0, 0.05)
	Snapshots.Push(Snap, 1.05, 10, 0, 0, 0, 0, 0, 0, 0.05)
	Snapshots.Push(Snap, 1.10, 10, 0, 0, 0, 0, 0, 0, 0.05)
	local Worst = 0
	for Step = 0, 20 do
		local X = Snapshots.Sample(Snap, 1.05 + Step * 0.0025, false)
		Worst = math.max(Worst, math.abs(X - 10))
	end
	Check("ClampPreventsOvershoot", Worst < 1e-9, Worst)
end

do
	local Snap = Snapshots.New(8)
	for Index = 1, 40 do
		Snapshots.Push(Snap, Index * 0.05 + (if Index % 7 == 0 then 0.013 else 0), Index, 0, 0, 0, 0, 0, 0, 0.05)
	end
	Snapshots.Push(Snap, 1.7 * 0.05 + 1.97, 77, 0, 0, 0, 0, 0, 0, 0.05)
	local Consistent = true
	for Index = Snap.First + 1, Snap.Last do
		local Span = Snap.Times[Index] - Snap.Times[Index - 1]
		if not Near(Snap.Span[Index], Span, 1e-9) or not Near(Snap.InverseSpan[Index] * Span, 1, 1e-9) then
			Consistent = false
		end
	end
	Check("SpansConsistentAfterCompaction", Consistent)
	local Late = Snapshots.New(8)
	for Index = 1, 6 do
		Snapshots.Push(Late, Index * 0.05, Index, 0, 0, 0, 0, 0, 0, 0.05)
	end
	Snapshots.Push(Late, 0.125, 99, 0, 0, 0, 0, 0, 0, 0.05)
	local LateConsistent = true
	for Index = Late.First + 1, Late.Last do
		local Span = Late.Times[Index] - Late.Times[Index - 1]
		if not Near(Late.Span[Index], Span, 1e-9) or not Near(Late.InverseSpan[Index] * Span, 1, 1e-9) then
			LateConsistent = false
		end
	end
	Check("SpansConsistentAfterInsert", LateConsistent)
	local X = Snapshots.Sample(Late, 0.125, false)
	Check("InsertedSampleHit", Near(X, 99, 1e-6), X)
end

do
	local Snap = Snapshots.New(16)
	Snapshots.Push(Snap, 1.00, 10, 0, 0, 0, 0, 0, 0, 0.05)
	Snapshots.Push(Snap, 1.05, 10, 0, 0, 0, 0, 0, 0, 0.05)
	Snapshots.Push(Snap, 5.00, 20, 0, 0, 0, 0, 0, 0, 0.05)
	local X = Snapshots.Sample(Snap, 4.0, false)
	Check("RestHold", Near(X, 10, 1e-9), X)
	X = Snapshots.Sample(Snap, 4.975, false)
	Check("RestStartsLate", X > 10 and X < 20, X)
	Check("RestInserted", Snapshots.Count(Snap) == 4, Snapshots.Count(Snap))
end

do
	local Snap = Snapshots.New(8)
	Snapshots.Push(Snap, 1, 0, 0, 0, 0, 0, 0, 0, 0.05)
	Snapshots.Push(Snap, 1.05, 1, 0, 0, 3.0, 0, 0, 0, 0.05)
	local _, _, _, A = Snapshots.Sample(Snap, 1.025, false)
	Check("YawInterpolates", Near(A, 1.5, 0.01), A)
	Snapshots.Reset(Snap)
	Check("Reset", Snapshots.Count(Snap) == 0)
end

do
	local Quats = Snapshots.New(8)
	Snapshots.Push(Quats, 1, 0, 0, 0, 0, 0, 0, 1, 0.05)
	Snapshots.Push(Quats, 1.05, 0, 0, 0, 0, 0, 0, -1, 0.05)
	local _, _, _, A, B, C, D = Snapshots.Sample(Quats, 1.025, true)
	Check("FullSampleNormalized", Near(A * A + B * B + C * C + D * D, 1, 1e-9))
end

do
	local State = Estimator.New(0.05)
	local Generator = NewRandom(3)
	for Index = 1, 200 do
		local Latency = 0.08 + Generator:NextNumber(-0.01, 0.01)
		Estimator.Observe(State, Latency, 100 + Index * 0.05, 0.05, 0.4)
	end
	Check("EstimatorSmoothed", Near(State.Smoothed, 0.08, 0.01), State.Smoothed)
	Check("EstimatorInterval", Near(State.Interval, 0.05, 0.001), State.Interval)
	Check("EstimatorTarget", State.Target > State.Smoothed + 0.05 - 1e-9 and State.Target < 0.4, State.Target)
	State.Delay = 0
	local Previous = 0
	for _ = 1, 10 do
		Estimator.Advance(State, 1 / 60)
		Check("AdvanceMonotone", State.Delay >= Previous)
		Previous = State.Delay
	end
	Check("AdvanceLimited", State.Delay > 0 and State.Delay < State.Target)
	State.Delay = 5
	Estimator.Advance(State, 1 / 60)
	Check("AdvanceSnap", State.Delay == State.Target)
	local Spiky = Estimator.New(0.05)
	for Index = 1, 100 do
		local Latency = 0.08 + (if Index % 3 == 0 then 0.06 else 0)
		Estimator.Observe(Spiky, Latency, 50 + Index * 0.05, 0.05, 0.4)
	end
	local Calm = State.Target - State.Smoothed
	local Rough = Spiky.Target - Spiky.Smoothed
	Check("JitterRaisesBuffer", Rough > Calm + 0.04, { Calm, Rough })
	local Sparse = Estimator.New(0.05)
	for Index = 1, 40 do
		Estimator.Observe(Sparse, 0.08, 10 + Index * 0.1, 0.05, 0.4)
	end
	Check("SparseInterval", Near(Sparse.Interval, 0.1, 0.01), Sparse.Interval)
	local Idle = Estimator.New(0.05)
	Estimator.Observe(Idle, 0.08, 10, 0.05, 0.4)
	Estimator.Observe(Idle, 0.08, 10.05, 0.05, 0.4)
	Estimator.Observe(Idle, 0.08, 99, 0.05, 0.4)
	Check("IdleGapIgnoredForInterval", Near(Idle.Interval, 0.05, 0.001), Idle.Interval)
end

do
	local Snap = Snapshots.New(16, 0.1, 4)
	Snapshots.Push(Snap, 1.00, 0, 0, 0, 0, 0, 0, 0, 0.05)
	Snapshots.Push(Snap, 1.05, 0.5, 0, 0, 0, 0, 0, 0, 0.05)
	Snapshots.Push(Snap, 1.10, 1.0, 0, 0, 0, 0, 0, 0, 0.05)
	local X, _, _, _, _, _, _, Settled = Snapshots.Sample(Snap, 1.13, false)
	Check("ExtrapolatesForward", Near(X, 1.0 + 10 * 0.03, 1e-6) and not Settled, X)
	X, _, _, _, _, _, _, Settled = Snapshots.Sample(Snap, 1.30, false)
	Check("ExtrapolationCapped", Near(X, 1.0 + 10 * 0.1, 1e-6) and Settled, X)
	local Plain = Snapshots.New(16)
	Snapshots.Push(Plain, 1.00, 0, 0, 0, 0, 0, 0, 0, 0.05)
	Snapshots.Push(Plain, 1.05, 0.5, 0, 0, 0, 0, 0, 0, 0.05)
	X, _, _, _, _, _, _, Settled = Snapshots.Sample(Plain, 1.13, false)
	Check("ExtrapolationOffByDefault", X == 0.5 and Settled, X)
	local Fast = Snapshots.New(16, 0.1, 1)
	Snapshots.Push(Fast, 1.00, 0, 0, 0, 0, 0, 0, 0, 0.05)
	Snapshots.Push(Fast, 1.05, 50, 0, 0, 0, 0, 0, 0, 0.05)
	X = Snapshots.Sample(Fast, 1.20, false)
	Check("ExtrapolationDistanceCapped", Near(X, 51, 1e-6), X)
	local Rest = Snapshots.New(16, 0.1, 4)
	Snapshots.Push(Rest, 1.00, 0, 0, 0, 0, 0, 0, 0, 0.05)
	Snapshots.Push(Rest, 1.05, 0.5, 0, 0, 0, 0, 0, 0, 0.05)
	Snapshots.Push(Rest, 1.10, 1.0, 0, 0, 0, 0, 0, 0, 0.05)
	Snapshots.Push(Rest, 1.15, 1.0, 0, 0, 0, 0, 0, 0, 0.05)
	X, _, _, _, _, _, _, Settled = Snapshots.Sample(Rest, 1.18, false)
	Check("RestSampleStopsExtrapolation", Near(X, 1.0, 1e-9) and Settled, X)
	local Worst = 0
	for Step = 0, 40 do
		Worst = math.max(Worst, math.abs(Snapshots.Sample(Rest, 1.10 + Step * 0.00125, false) - 1.0))
	end
	Check("RestSampleNoOvershoot", Worst < 0.0501, Worst)
end

do
	local Snap = Snapshots.New(8, 0.1, 4)
	Snapshots.Push(Snap, 1.00, 10, 0, 0, 0, 0, 0, 0, 0.05)
	Snapshots.Push(Snap, 1.05, 10, 0, 0, 0, 0, 0, 0, 0.05)
	Snapshots.Push(Snap, 5.00, 20, 0, 0, 0, 0, 0, 0, 0.05)
	Snapshots.Push(Snap, 5.05, 21, 0, 0, 0, 0, 0, 0, 0.05)
	Snapshots.Push(Snap, 5.10, 22, 0, 0, 0, 0, 0, 0, 0.05)
	local SynthIndex = Snap.First + 2
	Check("PinnedSnapshotKeepsZeroVelocity", Snap.Pin[SynthIndex] == 1 and Snap.VX[SynthIndex] == 0, Snap.VX[SynthIndex])
	local Worst = 0
	for Step = 0, 20 do
		local X = Snapshots.Sample(Snap, 4.95 + Step * 0.0025, false)
		Worst = math.max(Worst, 10 - X)
	end
	Check("RestStartDoesNotGoBackwards", Worst < 1e-9, Worst)
end

do
	local Radius = 10
	local Speed = 1.5
	local Generator = NewRandom(404)
	local Snap = Snapshots.New(64)
	local Stamps = {}
	for Index = 0, 40 do
		local Time = 100 + Index * 0.05 + Generator:NextNumber(-0.004, 0.004)
		table.insert(Stamps, Time)
		Snapshots.Push(Snap, Time, Radius * math.cos(Speed * Time), 0, Radius * math.sin(Speed * Time), 0, 0, 0, 0, 0.05)
	end
	local function Truth(Time: number): (number, number)
		return Radius * math.cos(Speed * Time), Radius * math.sin(Speed * Time)
	end
	local HermiteSquared, LinearSquared, BackwardSquared, Samples = 0, 0, 0, 0
	for Index = 8, 38 do
		local T0, T1 = Stamps[Index], Stamps[Index + 1]
		local PreviousTime = Stamps[Index - 1]
		local P0X, P0Z = Truth(T0)
		local P1X, P1Z = Truth(T1)
		local PrevX, PrevZ = Truth(PreviousTime)
		local V0X, V0Z = (P0X - PrevX) / (T0 - PreviousTime), (P0Z - PrevZ) / (T0 - PreviousTime)
		local V1X, V1Z = (P1X - P0X) / (T1 - T0), (P1Z - P0Z) / (T1 - T0)
		for Step = 1, 9 do
			local Time = T0 + (T1 - T0) * Step / 10
			local ExactX, ExactZ = Truth(Time)
			local X, _, Z = Snapshots.Sample(Snap, Time, false)
			HermiteSquared += (X - ExactX) ^ 2 + (Z - ExactZ) ^ 2
			local Alpha = Step / 10
			LinearSquared += (P0X + (P1X - P0X) * Alpha - ExactX) ^ 2 + (P0Z + (P1Z - P0Z) * Alpha - ExactZ) ^ 2
			local BX, _, BZ = Interpolation.Hermite(P0X, 0, P0Z, P1X, 0, P1Z, V0X, 0, V0Z, V1X, 0, V1Z, 1, 1, Alpha, T1 - T0)
			BackwardSquared += (BX - ExactX) ^ 2 + (BZ - ExactZ) ^ 2
			Samples += 1
		end
	end
	local HermiteError = math.sqrt(HermiteSquared / Samples)
	local LinearError = math.sqrt(LinearSquared / Samples)
	local BackwardError = math.sqrt(BackwardSquared / Samples)
	print(string.format("curve error (studs RMS) centered %.5f, backward %.5f, linear %.5f", HermiteError, BackwardError, LinearError))
	Check("CenteredBeatsLinear", HermiteError < LinearError * 0.5, { HermiteError, LinearError })
	Check("CenteredBeatsBackward", HermiteError < BackwardError * 0.5, { HermiteError, BackwardError })
end

do
	local function NewNode(Parent: any, Offset: number, Root: number)
		return { Parent = Parent, Offset = Offset, Root = Root, Stamp = -1, Visiting = false, Resolved = nil }
	end
	local Calls = 0
	local function Root(Node: any)
		Calls += 1
		return Node.Root
	end
	local function Compose(Parent: number, Offset: number)
		return Parent + Offset
	end
	local A = NewNode(nil, 0, 10)
	local B = NewNode(A, 2, 0)
	local C = NewNode(B, 3, 0)
	Check("MountChain", Mounts.Resolve(C, 1, Root, Compose) == 15)
	Check("MountChainParents", B.Resolved == 12 and A.Resolved == 10)
	local Before = Calls
	Check("MountCached", Mounts.Resolve(C, 1, Root, Compose) == 15 and Calls == Before)
	A.Root = 20
	Check("MountRecomputesOnNewStamp", Mounts.Resolve(C, 2, Root, Compose) == 25)
	local X = NewNode(nil, 0, 1)
	local Y = NewNode(X, 1, 0)
	X.Parent = Y
	X.Offset = 1
	local Result = Mounts.Resolve(Y, 3, Root, Compose)
	Check("MountCycleTerminates", type(Result) == "number", Result)
	Check("MountCycleLeavesNoVisiting", X.Visiting == false and Y.Visiting == false)
	local Chain = NewNode(nil, 0, 1)
	local Top = Chain
	for _ = 1, 14 do
		Top = NewNode(Top, 1, 0)
	end
	Check("MountDepthLimited", type(Mounts.Resolve(Top, 4, Root, Compose)) == "number")
	local Missing = NewNode(nil, 0, 0)
	Missing.Root = nil :: any
	local Child = NewNode(Missing, 5, 0)
	Check("MountMissingRoot", Mounts.Resolve(Child, 5, Root, Compose) == nil)
	local Parents = { [1] = false, [2] = 1, [3] = 2 }
	local function ParentOf(Id: number): number?
		local Value = Parents[Id]
		return if Value then Value else nil
	end
	Check("CycleDetectedDirect", Mounts.CreatesCycle(1, 3, ParentOf) == true)
	Check("CycleDetectedSelf", Mounts.CreatesCycle(2, 2, ParentOf) == true)
	Check("NoCycleForNewChild", Mounts.CreatesCycle(4, 3, ParentOf) == false)
	Check("NoCycleForRoot", Mounts.CreatesCycle(4, 1, ParentOf) == false)
end

do
	local Entries = {
		{ Token = 1, Id = "rbxassetid://507766666", Speed = 1, Weight = 1, Start = 1767225600.123 },
		{ Token = 22, Id = "rbxassetid://180435571", Speed = 0.5, Weight = 0.25, Start = 1767225611.5 },
		{ Token = 300, Id = "rbxassetid://1", Speed = 2.125, Weight = 0.999, Start = 1767225700.001 },
	}
	local Text = AnimationState.Encode(Entries)
	local Back = AnimationState.Decode(Text)
	Check("AnimationCount", #Back == 3, #Back)
	local Same = #Back == 3
	for Index, Entry in Entries do
		local Got = Back[Index]
		if not Got or Got.Token ~= Entry.Token or Got.Id ~= Entry.Id or not Near(Got.Speed, Entry.Speed, 1e-5) or not Near(Got.Weight, Entry.Weight, 1e-5) or not Near(Got.Start, Entry.Start, 0.0006) then
			Same = false
		end
	end
	Check("AnimationRoundtrip", Same, Text)
	Check("AnimationEmpty", #AnimationState.Decode("") == 0 and AnimationState.Encode({}) == "")
	Check("AnimationValidId", AnimationState.Valid("rbxassetid://5") and not AnimationState.Valid("") and not AnimationState.Valid("a,b") and not AnimationState.Valid("a;b") and not AnimationState.Valid("a\nb") and not AnimationState.Valid(string.rep("x", 201)))
	Check("AnimationRejectsGarbage", #AnimationState.Decode("hello;1,2,3;x,y,z,1,2") == 0)
	Check("AnimationRejectsNaN", #AnimationState.Decode("1,id,nan,1,1.0") == 0 and #AnimationState.Decode("1,id,1,1,nan") == 0)
	Check("AnimationRejectsHuge", #AnimationState.Decode("1,id,1e300,1,1.0") == 0)
	Check("AnimationSkipsBadKeepsGood", #AnimationState.Decode("bad;1,rbxassetid://5,1,1,10.000;also bad") == 1)
	local Many = {}
	for Index = 1, 40 do
		table.insert(Many, { Token = Index, Id = "rbxassetid://" .. Index, Speed = 1, Weight = 1, Start = 5 })
	end
	Check("AnimationLimitEncode", #AnimationState.Decode(AnimationState.Encode(Many)) == 16)
	Check("AnimationLimitDecode", #AnimationState.Decode(string.rep("1,id,1,1,1;", 100)) == 16)
end

do
	local Values = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 11, 12, 13, 14, 15, 16, 18 }
	local Disabled = { [3] = true, [12] = true, [18] = true }
	local Mask = HumanoidState.MaskFrom(Values, function(Value: number)
		return not Disabled[Value]
	end)
	Check("MaskValue", Mask == 2 ^ 3 + 2 ^ 12 + 2 ^ 18, Mask)
	local Applied = {}
	HumanoidState.Apply(Mask, Values, function(Value: number, Enabled: boolean)
		Applied[Value] = Enabled
	end)
	local Correct = true
	for _, Value in Values do
		if Applied[Value] ~= not Disabled[Value] then
			Correct = false
		end
	end
	Check("MaskRoundtrip", Correct)
	local None = HumanoidState.MaskFrom(Values, function()
		return true
	end)
	Check("MaskNoneDisabled", None == 0)
	Check("RagdollMapsToPhysics", HumanoidState.ClientState(1) == 16 and HumanoidState.ClientState(8) == 8)
end

do
	local Source = {
		[1] = { Entities = 10, Viewers = 4, Ticks = 20, TickTime = 0.04, Packets = 40, Bytes = 4000, Entries = 200, Accepted = 100, Rejected = 2, Limited = 0, Window = 2 },
		[2] = { Entities = 11, Viewers = 4, Ticks = 10, TickTime = 0.03, Packets = 10, Bytes = 1000, Entries = 100, Accepted = 50, Rejected = 0, Limited = 4, Window = 1 },
	}
	local Total = Stats.Aggregate(Source, 2)
	Check("StatsGauges", Total.Entities == 21 and Total.Viewers == 8)
	Check("StatsRates", Near(Total.Packets, 30, 1e-9) and Near(Total.Bytes, 3000, 1e-9) and Near(Total.Entries, 200, 1e-9), Total.Bytes)
	Check("StatsReports", Near(Total.Accepted, 100, 1e-9) and Near(Total.Rejected, 1, 1e-9) and Near(Total.Limited, 4, 1e-9))
	Check("StatsAverageTick", Near(Total.TickMs, 0.07 / 30 * 1000, 1e-9), Total.TickMs)
	Check("StatsMissingShard", Stats.Aggregate({ [1] = Source[1] }, 3).Entities == 10)
	Check("StatsEmpty", Stats.Aggregate({}, 2).Packets == 0 and Stats.Aggregate({}, 2).TickMs == 0)
	local Bad = Stats.Aggregate({ [1] = { Entities = 0 / 0, Packets = "x", Window = 0 } }, 1)
	Check("StatsGarbageSafe", Bad.Entities == 0 and Bad.Packets == 0)
	local Text = Stats.Format("server", "Server", Total)
	Check("StatsFormatServer", string.find(Text, "server") ~= nil and string.find(Text, "packets/s") ~= nil and string.find(Text, "tick") ~= nil and string.find(Text, "viewers") ~= nil)
	local ClientText = Stats.Format("client", "Client", { Entities = 5, Active = 2, Owned = 1 })
	Check("StatsFormatClient", string.find(ClientText, "active") ~= nil and string.find(ClientText, "underruns") ~= nil and string.find(ClientText, "viewers") == nil)
end

print(("Passed %d, Failed %d"):format(Passed, Failed))
if Failed > 0 then
	error("tests failed")
end
