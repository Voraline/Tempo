--!native
local Interpolation = {}

local TwoPi = math.pi * 2

function Interpolation.Hermite(
	X0: number,
	Y0: number,
	Z0: number,
	X1: number,
	Y1: number,
	Z1: number,
	VX0: number,
	VY0: number,
	VZ0: number,
	VX1: number,
	VY1: number,
	VZ1: number,
	Scale0: number,
	Scale1: number,
	Alpha: number,
	Dt: number
): (number, number, number)
	local Square = Alpha * Alpha
	local Cube = Square * Alpha
	local H00 = 2 * Cube - 3 * Square + 1
	local H10 = (Cube - 2 * Square + Alpha) * Dt * Scale0
	local H01 = 3 * Square - 2 * Cube
	local H11 = (Cube - Square) * Dt * Scale1
	return X0 * H00 + VX0 * H10 + X1 * H01 + VX1 * H11,
		Y0 * H00 + VY0 * H10 + Y1 * H01 + VY1 * H11,
		Z0 * H00 + VZ0 * H10 + Z1 * H01 + VZ1 * H11
end

function Interpolation.LerpAngle(From: number, To: number, Alpha: number): number
	local Difference = To - From
	if Difference > math.pi then
		Difference -= TwoPi
	elseif Difference < -math.pi then
		Difference += TwoPi
	end
	return From + Difference * Alpha
end

function Interpolation.Nlerp(
	X0: number,
	Y0: number,
	Z0: number,
	W0: number,
	X1: number,
	Y1: number,
	Z1: number,
	W1: number,
	Alpha: number
): (number, number, number, number)
	if X0 * X1 + Y0 * Y1 + Z0 * Z1 + W0 * W1 < 0 then
		X1, Y1, Z1, W1 = -X1, -Y1, -Z1, -W1
	end
	local X = X0 + (X1 - X0) * Alpha
	local Y = Y0 + (Y1 - Y0) * Alpha
	local Z = Z0 + (Z1 - Z0) * Alpha
	local W = W0 + (W1 - W0) * Alpha
	local Squared = X * X + Y * Y + Z * Z + W * W
	if Squared < 1e-12 then
		return X0, Y0, Z0, W0
	end
	local Inverse = 1.5 - 0.5 * Squared
	local Half = 0.5 * Squared
	Inverse *= 1.5 - Half * Inverse * Inverse
	Inverse *= 1.5 - Half * Inverse * Inverse
	Inverse *= 1.5 - Half * Inverse * Inverse
	return X * Inverse, Y * Inverse, Z * Inverse, W * Inverse
end

return Interpolation
