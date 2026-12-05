--!native
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Stats = require(script.Parent.Stats)

local IsServer = RunService:IsServer()
local Implementation: any = if IsServer then require(script.Parent.Server) else require(script.Parent.Client)

local Debugger = {}

local Screen: ScreenGui? = nil

function Debugger.Enable()
	Implementation.SetDebug(true)
end

function Debugger.Disable()
	Debugger.Hide()
	Implementation.SetDebug(false)
end

function Debugger.GetStats(): { [string]: number }
	return Implementation.GetStats()
end

function Debugger.GetServerStats(): { [string]: number }?
	if IsServer then
		return Implementation.GetStats()
	end
	return Implementation.GetServerStats()
end

function Debugger.Show()
	if IsServer then
		error("Tempo.Debugger.Show can only be called on the client", 2)
	end
	if Screen then
		return
	end
	Implementation.SetDebug(true)
	local Gui = Instance.new("ScreenGui")
	Gui.Name = "TempoDebugger"
	Gui.ResetOnSpawn = false
	Gui.DisplayOrder = 1000
	Gui.IgnoreGuiInset = true
	local Label = Instance.new("TextLabel")
	Label.BackgroundColor3 = Color3.new(0, 0, 0)
	Label.BackgroundTransparency = 0.35
	Label.TextColor3 = Color3.new(1, 1, 1)
	Label.Font = Enum.Font.Code
	Label.TextSize = 14
	Label.TextXAlignment = Enum.TextXAlignment.Left
	Label.TextYAlignment = Enum.TextYAlignment.Top
	Label.AutomaticSize = Enum.AutomaticSize.XY
	Label.Size = UDim2.fromOffset(0, 0)
	Label.Position = UDim2.fromOffset(8, 8)
	Label.Text = ""
	Label.Parent = Gui
	local Padding = Instance.new("UIPadding")
	Padding.PaddingLeft = UDim.new(0, 6)
	Padding.PaddingRight = UDim.new(0, 6)
	Padding.PaddingTop = UDim.new(0, 4)
	Padding.PaddingBottom = UDim.new(0, 4)
	Padding.Parent = Label
	Gui.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	Screen = Gui
	task.spawn(function()
		while Screen == Gui and Gui.Parent do
			local Text = Stats.Format("tempo client", "Client", Implementation.GetStats())
			local Server = Implementation.GetServerStats()
			if Server then
				Text ..= "\n" .. Stats.Format("tempo server", "Server", Server)
			else
				Text ..= "\ntempo server: off (call Tempo.Debugger.Enable() on the server)"
			end
			Label.Text = Text
			task.wait(0.25)
		end
	end)
end

function Debugger.Hide()
	local Gui = Screen
	Screen = nil
	if Gui then
		Gui:Destroy()
	end
end

return Debugger
