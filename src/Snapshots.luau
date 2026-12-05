--!native
local Interpolation = require(script.Parent.Interpolation)

local Snapshots = {}

local RestFactor = 3

export type Snapshots = {
	Capacity: number,
	Physical: number,
	First: number,
	Last: number,
	Cursor: number,
	Version: number,
	ExtrapolationTime: number,
	ExtrapolationDistanceSquared: number,
	ExtrapolationDistance: number,
	Times: { number },
	X: { number },
	Y: { number },
	Z: { number },
	VX: { number },
	VY: { number },
	VZ: { number },
	A: { number },
	B: { number },
	C: { number },
	D: { number },
	Span: { number },
	InverseSpan: { number },
	ScaleStart: { number },
	ScaleEnd: { number },
	Pin: { number },
	Reach: { number },
	Arrays: { { number } },
}

function Snapshots.New(Capacity: number, ExtrapolationTime: number?, ExtrapolationDistance: number?): Snapshots
	local Physical = Capacity * 2
	local Times = table.create(Physical, 0)
	local X = table.create(Physical, 0)
	local Y = table.create(Physical, 0)
	local Z = table.create(Physical, 0)
	local VX = table.create(Physical, 0)
	local VY = table.create(Physical, 0)
	local VZ = table.create(Physical, 0)
	local A = table.create(Physical, 0)
	local B = table.create(Physical, 0)
	local C = table.create(Physical, 0)
	local D = table.create(Physical, 0)
	local Span = table.create(Physical, 1)
	local InverseSpan = table.create(Physical, 1)
	local ScaleStart = table.create(Physical, 1)
	local ScaleEnd = table.create(Physical, 1)
	local Pin = table.create(Physical, 0)
	local Reach = table.create(Physical, 0)
	local Distance = ExtrapolationDistance or 0
	return {
		Capacity = Capacity,
		Physical = Physical,
		First = 1,
		Last = 0,
		Cursor = 1,
		Version = 0,
		ExtrapolationTime = ExtrapolationTime or 0,
		ExtrapolationDistanceSquared = Distance * Distance,
		ExtrapolationDistance = Distance,
		Times = Times,
		X = X,
		Y = Y,
		Z = Z,
		VX = VX,
		VY = VY,
		VZ = VZ,
		A = A,
		B = B,
		C = C,
		D = D,
		Span = Span,
		InverseSpan = InverseSpan,
		ScaleStart = ScaleStart,
		ScaleEnd = ScaleEnd,
		Pin = Pin,
		Reach = Reach,
		Arrays = { Times, X, Y, Z, VX, VY, VZ, A, B, C, D, Span, InverseSpan, ScaleStart, ScaleEnd, Pin, Reach },
	}
end

function Snapshots.Count(Self: Snapshots): number
	return Self.Last - Self.First + 1
end

function Snapshots.Reset(Self: Snapshots)
	Self.First = 1
	Self.Last = 0
	Self.Cursor = 1
	Self.Version += 1
end

local function Compact(Self: Snapshots)
	local First = Self.First
	if First == 1 then
		return
	end
	local Last = Self.Last
	for _, Array in Self.Arrays do
		table.move(Array, First, Last, 1)
	end
	Self.Cursor = math.max(1, Self.Cursor - (First - 1))
	Self.Last = Last - First + 1
	Self.First = 1
end

local function Write(
	Self: Snapshots,
	Index: number,
	Time: number,
	X: number,
	Y: number,
	Z: number,
	VX: number,
	VY: number,
	VZ: number,
	A: number,
	B: number,
	C: number,
	D: number,
	Pin: number
)
	Self.Times[Index] = Time
	Self.X[Index] = X
	Self.Y[Index] = Y
	Self.Z[Index] = Z
	Self.VX[Index] = VX
	Self.VY[Index] = VY
	Self.VZ[Index] = VZ
	Self.A[Index] = A
	Self.B[Index] = B
	Self.C[Index] = C
	Self.D[Index] = D
	Self.Pin[Index] = Pin
	local Reach = 0
	local Speed = VX * VX + VY * VY + VZ * VZ
	if Self.ExtrapolationTime > 0 and Speed > 1e-8 then
		Reach = Self.ExtrapolationTime
		if Speed * Reach * Reach > Self.ExtrapolationDistanceSquared then
			Reach = Self.ExtrapolationDistance / math.sqrt(Speed)
		end
	end
	Self.Reach[Index] = Reach
end

local function ComputeSegment(Self: Snapshots, Index: number)
	local Previous = Index - 1
	local Dt = Self.Times[Index] - Self.Times[Previous]
	Self.Span[Index] = Dt
	Self.InverseSpan[Index] = 1 / Dt
	local DX = Self.X[Index] - Self.X[Previous]
	local DY = Self.Y[Index] - Self.Y[Previous]
	local DZ = Self.Z[Index] - Self.Z[Previous]
	local Limit = math.sqrt(DX * DX + DY * DY + DZ * DZ) * 3
	local Start = Dt
		* math.sqrt(
			Self.VX[Previous] * Self.VX[Previous]
				+ Self.VY[Previous] * Self.VY[Previous]
				+ Self.VZ[Previous] * Self.VZ[Previous]
		)
	local End = Dt
		* math.sqrt(
			Self.VX[Index] * Self.VX[Index] + Self.VY[Index] * Self.VY[Index] + Self.VZ[Index] * Self.VZ[Index]
		)
	Self.ScaleStart[Index] = if Start > Limit then Limit / Start else 1
	Self.ScaleEnd[Index] = if End > Limit then Limit / End else 1
end

local function Append(
	Self: Snapshots,
	Time: number,
	X: number,
	Y: number,
	Z: number,
	VX: number,
	VY: number,
	VZ: number,
	A: number,
	B: number,
	C: number,
	D: number,
	Pin: number
)
	if Self.Last >= Self.Physical then
		Compact(Self)
	end
	local Index = Self.Last + 1
	Write(Self, Index, Time, X, Y, Z, VX, VY, VZ, A, B, C, D, Pin)
	Self.Last = Index
	if Index > Self.First then
		ComputeSegment(Self, Index)
	end
	if Index - Self.First + 1 > Self.Capacity then
		Self.First += 1
		if Self.Cursor < Self.First then
			Self.Cursor = Self.First
		end
	end
	Self.Version += 1
end

local function Insert(
	Self: Snapshots,
	Time: number,
	X: number,
	Y: number,
	Z: number,
	A: number,
	B: number,
	C: number,
	D: number
): boolean
	if Self.Last >= Self.Physical then
		Compact(Self)
	end
	local First = Self.First
	local Last = Self.Last
	local Times = Self.Times
	if Last - First + 1 >= Self.Capacity and Time < Times[First] then
		return false
	end
	local Index = Last
	while Index >= First and Times[Index] > Time do
		Index -= 1
	end
	if Index >= First and Times[Index] == Time then
		return false
	end
	local Position = Index + 1
	for _, Array in Self.Arrays do
		table.move(Array, Position, Last, Position + 1)
	end
	local VX, VY, VZ = 0, 0, 0
	if Index >= First then
		local Span = Time - Times[Index]
		local Inverse = if Span >= 1e-3 then 1 / Span else 1000
		VX = (X - Self.X[Index]) * Inverse
		VY = (Y - Self.Y[Index]) * Inverse
		VZ = (Z - Self.Z[Index]) * Inverse
	end
	Write(Self, Position, Time, X, Y, Z, VX, VY, VZ, A, B, C, D, 0)
	Self.Reach[Position] = 0
	Self.Last = Last + 1
	if Position > First then
		ComputeSegment(Self, Position)
	end
	if Position < Self.Last then
		ComputeSegment(Self, Position + 1)
	end
	if Self.Last - First + 1 > Self.Capacity then
		Self.First += 1
	end
	Self.Cursor = Self.First
	Self.Version += 1
	return true
end

function Snapshots.Push(
	Self: Snapshots,
	Time: number,
	X: number,
	Y: number,
	Z: number,
	A: number,
	B: number,
	C: number,
	D: number,
	Interval: number
): boolean
	local Last = Self.Last
	if Last < Self.First then
		Append(Self, Time, X, Y, Z, 0, 0, 0, A, B, C, D, 0)
		return true
	end
	local Times = Self.Times
	local LastTime = Times[Last]
	if Time <= LastTime then
		return Insert(Self, Time, X, Y, Z, A, B, C, D)
	end
	if Time - LastTime > Interval * RestFactor and Time - Interval > LastTime then
		Append(
			Self,
			Time - Interval,
			Self.X[Last],
			Self.Y[Last],
			Self.Z[Last],
			0,
			0,
			0,
			Self.A[Last],
			Self.B[Last],
			Self.C[Last],
			Self.D[Last],
			1
		)
		Last = Self.Last
		LastTime = Self.Times[Last]
	end
	local Span = Time - LastTime
	local Inverse = if Span >= 1e-3 then 1 / Span else 1000
	Append(
		Self,
		Time,
		X,
		Y,
		Z,
		(X - Self.X[Last]) * Inverse,
		(Y - Self.Y[Last]) * Inverse,
		(Z - Self.Z[Last]) * Inverse,
		A,
		B,
		C,
		D,
		0
	)
	local Index = Self.Last
	local Middle = Index - 1
	if Middle > Self.First and Self.Pin[Middle] == 0 then
		local Before = Middle - 1
		local Centered = 1 / (Self.Times[Index] - Self.Times[Before])
		Self.VX[Middle] = (Self.X[Index] - Self.X[Before]) * Centered
		Self.VY[Middle] = (Self.Y[Index] - Self.Y[Before]) * Centered
		Self.VZ[Middle] = (Self.Z[Index] - Self.Z[Before]) * Centered
		ComputeSegment(Self, Middle)
		ComputeSegment(Self, Index)
	end
	return true
end

function Snapshots.Sample(
	Self: Snapshots,
	RenderTime: number,
	Full: boolean
): (number, number, number, number, number, number, number, boolean)
	local First = Self.First
	local Last = Self.Last
	local Times = Self.Times
	local Newest = Times[Last]
	if RenderTime >= Newest then
		local Reach = Self.Reach[Last]
		local Ahead = RenderTime - Newest
		if Reach > 0 then
			local Dt = if Ahead < Reach then Ahead else Reach
			return Self.X[Last] + Self.VX[Last] * Dt,
				Self.Y[Last] + Self.VY[Last] * Dt,
				Self.Z[Last] + Self.VZ[Last] * Dt,
				Self.A[Last],
				Self.B[Last],
				Self.C[Last],
				Self.D[Last],
				Ahead >= Reach
		end
		return Self.X[Last], Self.Y[Last], Self.Z[Last], Self.A[Last], Self.B[Last], Self.C[Last], Self.D[Last], true
	end
	if RenderTime <= Times[First] then
		return Self.X[First],
			Self.Y[First],
			Self.Z[First],
			Self.A[First],
			Self.B[First],
			Self.C[First],
			Self.D[First],
			false
	end
	local Cursor = Self.Cursor
	if Cursor < First then
		Cursor = First
	elseif Cursor >= Last then
		Cursor = Last - 1
	end
	while Cursor < Last - 1 and Times[Cursor + 1] <= RenderTime do
		Cursor += 1
	end
	while Cursor > First and Times[Cursor] > RenderTime do
		Cursor -= 1
	end
	Self.Cursor = Cursor
	local Next = Cursor + 1
	local Alpha = (RenderTime - Times[Cursor]) * Self.InverseSpan[Next]
	local X, Y, Z = Interpolation.Hermite(
		Self.X[Cursor],
		Self.Y[Cursor],
		Self.Z[Cursor],
		Self.X[Next],
		Self.Y[Next],
		Self.Z[Next],
		Self.VX[Cursor],
		Self.VY[Cursor],
		Self.VZ[Cursor],
		Self.VX[Next],
		Self.VY[Next],
		Self.VZ[Next],
		Self.ScaleStart[Next],
		Self.ScaleEnd[Next],
		Alpha,
		Self.Span[Next]
	)
	if Full then
		local A, B, C, D = Interpolation.Nlerp(
			Self.A[Cursor],
			Self.B[Cursor],
			Self.C[Cursor],
			Self.D[Cursor],
			Self.A[Next],
			Self.B[Next],
			Self.C[Next],
			Self.D[Next],
			Alpha
		)
		return X, Y, Z, A, B, C, D, false
	end
	return X, Y, Z, Interpolation.LerpAngle(Self.A[Cursor], Self.A[Next], Alpha), 0, 0, 0, false
end

return Snapshots
