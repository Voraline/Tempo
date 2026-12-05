--!native
local RunService = game:GetService("RunService")

local Clock = require(script.Clock)
local Types = require(script.Types)

export type Config = Types.Config
export type Options = Types.Options
export type Handle = Types.Handle
export type Target = Types.Target

local IsServer = RunService:IsServer()
local Implementation = if IsServer then require(script.Server) else require(script.Client)

local Tempo = {}

Tempo.Debugger = require(script.Debugger)

function Tempo.Start(Overrides: { [string]: any }?)
	(Implementation :: any).Start(Overrides)
end

function Tempo.Now(): number
	return Clock.Now()
end

function Tempo.Register(Target: Instance, Options: Types.Options?): Types.Handle
	if not IsServer then
		error("Tempo.Register can only be called on the server", 2)
	end
	return (Implementation :: any).Register(Target, Options)
end

function Tempo.GetHandle(Target: Types.Target): Types.Handle?
	if not IsServer then
		error("Tempo.GetHandle can only be called on the server", 2)
	end
	return (Implementation :: any).GetHandle(Target)
end

function Tempo.GetCFrameAt(Target: Types.Target, Time: number): CFrame?
	if not IsServer then
		error("Tempo.GetCFrameAt can only be called on the server", 2)
	end
	return (Implementation :: any).GetCFrameAt(Target, Time)
end

function Tempo.GetRenderTime(Target: Types.Target): number?
	if IsServer then
		error("Tempo.GetRenderTime can only be called on the client", 2)
	end
	return (Implementation :: any).GetRenderTime(Target)
end

return Tempo
