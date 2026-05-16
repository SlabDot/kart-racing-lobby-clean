--[[
	ArenaSign — floor sign behind each podium that displays "ROUND  X-Y".

	Build(parent, cf, bounds) returns the sign Part so the caller can stash
	it on the podium handle (`podium.roundSign`). SetLabel(podium, stage,
	round) updates the SurfaceGui text.

	Extracted from Arena. No state of its own.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))

local ArenaSign = {}

function ArenaSign.Build(parent, cf, bounds)
	local sign = Instance.new("Part")
	sign.Name = "RoundSign"
	sign.Anchored = true
	sign.CanCollide = false
	sign.Size = Vector3.new(16, 0.3, 6)
	sign.CFrame = cf * CFrame.new(0, Config.Board.SurfaceY + 0.05, bounds.minZ - 5)
	sign.Material = Enum.Material.SmoothPlastic
	sign.Color = Color3.fromRGB(28, 32, 46)
	sign.Parent = parent

	local surfGui = Instance.new("SurfaceGui")
	surfGui.Name = "Display"
	surfGui.Face = Enum.NormalId.Top
	surfGui.CanvasSize = Vector2.new(400, 150)
	surfGui.PixelsPerStud = 50
	surfGui.LightInfluence = 0
	surfGui.AlwaysOnTop = true
	surfGui.Parent = sign

	local title = Instance.new("TextLabel")
	title.Name = "Caption"
	title.Size = UDim2.new(1, 0, 0.3, 0)
	title.BackgroundTransparency = 1
	title.Text = "ROUND"
	title.Font = Enum.Font.GothamBold
	title.TextScaled = true
	title.TextColor3 = Color3.fromRGB(160, 175, 200)
	title.TextStrokeTransparency = 0.4
	title.Parent = surfGui

	local label = Instance.new("TextLabel")
	label.Name = "RoundLabel"
	label.Position = UDim2.new(0, 0, 0.28, 0)
	label.Size = UDim2.new(1, 0, 0.72, 0)
	label.BackgroundTransparency = 1
	label.Text = "1-1"
	label.Font = Enum.Font.GothamBold
	label.TextScaled = true
	label.TextColor3 = Color3.fromRGB(255, 220, 120)
	label.TextStrokeTransparency = 0.2
	label.Parent = surfGui

	return sign
end

function ArenaSign.SetLabel(podium, stage, round)
	if not podium or not podium.roundSign then return end
	local gui = podium.roundSign:FindFirstChildOfClass("SurfaceGui")
	local label = gui and gui:FindFirstChild("RoundLabel")
	if label then
		label.Text = string.format("%d-%d", stage or 1, round or 1)
	end
end

return ArenaSign
