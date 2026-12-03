--!native
local Transform = {}

function Transform.GetYaw(Source: CFrame): number
	local Look = Source.LookVector
	return math.atan2(-Look.X, -Look.Z)
end

function Transform.GetQuaternion(Source: CFrame): (number, number, number, number)
	local _, _, _, R00, R01, R02, R10, R11, R12, R20, R21, R22 = Source:GetComponents()
	local Trace = R00 + R11 + R22
	if Trace > 0 then
		local Scale = math.sqrt(Trace + 1) * 2
		return (R21 - R12) / Scale, (R02 - R20) / Scale, (R10 - R01) / Scale, 0.25 * Scale
	elseif R00 > R11 and R00 > R22 then
		local Scale = math.sqrt(1 + R00 - R11 - R22) * 2
		return 0.25 * Scale, (R01 + R10) / Scale, (R02 + R20) / Scale, (R21 - R12) / Scale
	elseif R11 > R22 then
		local Scale = math.sqrt(1 + R11 - R00 - R22) * 2
		return (R01 + R10) / Scale, 0.25 * Scale, (R12 + R21) / Scale, (R02 - R20) / Scale
	end
	local Scale = math.sqrt(1 + R22 - R00 - R11) * 2
	return (R02 + R20) / Scale, (R12 + R21) / Scale, 0.25 * Scale, (R10 - R01) / Scale
end

function Transform.FromYaw(X: number, Y: number, Z: number, Yaw: number): CFrame
	local Cosine = math.cos(Yaw)
	local Sine = math.sin(Yaw)
	return CFrame.new(X, Y, Z, Cosine, 0, Sine, 0, 1, 0, -Sine, 0, Cosine)
end

function Transform.FromQuaternion(X: number, Y: number, Z: number, A: number, B: number, C: number, D: number): CFrame
	return CFrame.new(X, Y, Z, A, B, C, D)
end

function Transform.Build(X: number, Y: number, Z: number, Full: boolean, A: number, B: number, C: number, D: number): CFrame
	if Full then
		return CFrame.new(X, Y, Z, A, B, C, D)
	end
	local Cosine = math.cos(A)
	local Sine = math.sin(A)
	return CFrame.new(X, Y, Z, Cosine, 0, Sine, 0, 1, 0, -Sine, 0, Cosine)
end

function Transform.HasChanged(Current: CFrame, Reference: CFrame, PositionEpsilonSquared: number, RotationEpsilon: number): boolean
	local Delta = Current.Position - Reference.Position
	if Delta:Dot(Delta) > PositionEpsilonSquared then
		return true
	end
	if 1 - Current.XVector:Dot(Reference.XVector) > RotationEpsilon then
		return true
	end
	return 1 - Current.YVector:Dot(Reference.YVector) > RotationEpsilon
end

return Transform
