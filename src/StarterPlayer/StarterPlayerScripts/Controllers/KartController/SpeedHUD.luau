--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: SpeedHUD
--[[@description: Top-right speed pill: live speed readout + a fill bar (speed as a fraction of top speed). Own-kart, cosmetic. ]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local SpeedHUD = {}

export type Handle = { detach: () -> () }

local BAR_BASE = Color3.fromRGB(70, 80, 95)
local BAR_FILL = Color3.fromRGB(120, 200, 255)
local BAR_FILL_HOT = Color3.fromRGB(255, 180, 60) -- near/over top speed

function SpeedHUD.attach(state: any, stats: any): Handle
	local lp = Players.LocalPlayer
	local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
	if not pg then
		return { detach = function() end }
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "SpeedHUD"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 20
	gui.Parent = pg

	local root = Instance.new("Frame")
	root.AnchorPoint = Vector2.new(1, 0)
	root.Position = UDim2.new(1, -14, 0, 14)
	root.Size = UDim2.fromOffset(152, 46)
	root.BackgroundColor3 = Color3.fromRGB(18, 20, 26)
	root.BackgroundTransparency = 0.25
	root.BorderSizePixel = 0
	root.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 12)
	corner.Parent = root
	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 1.5
	stroke.Color = Color3.fromRGB(120, 200, 255)
	stroke.Transparency = 0.45
	stroke.Parent = root

	local value = Instance.new("TextLabel")
	value.Name = "Value"
	value.AnchorPoint = Vector2.new(0, 0)
	value.Position = UDim2.new(0, 14, 0, 4)
	value.Size = UDim2.new(0, 82, 0, 28)
	value.BackgroundTransparency = 1
	value.Font = Enum.Font.GothamBold
	value.TextScaled = true
	value.TextXAlignment = Enum.TextXAlignment.Left
	value.TextColor3 = Color3.fromRGB(240, 245, 255)
	value.Text = "0"
	value.Parent = root
	local valConstraint = Instance.new("UITextSizeConstraint")
	valConstraint.MaxTextSize = 28
	valConstraint.Parent = value

	local unit = Instance.new("TextLabel")
	unit.Name = "Unit"
	unit.AnchorPoint = Vector2.new(1, 1)
	unit.Position = UDim2.new(1, -12, 0, 30)
	unit.Size = UDim2.new(0, 46, 0, 14)
	unit.BackgroundTransparency = 1
	unit.Font = Enum.Font.GothamMedium
	unit.TextSize = 11
	unit.TextXAlignment = Enum.TextXAlignment.Right
	unit.TextColor3 = Color3.fromRGB(150, 160, 175)
	unit.Text = "km/h"
	unit.Parent = root

	local barBg = Instance.new("Frame")
	barBg.AnchorPoint = Vector2.new(0.5, 1)
	barBg.Position = UDim2.new(0.5, 0, 1, -5)
	barBg.Size = UDim2.new(1, -18, 0, 4)
	barBg.BackgroundColor3 = BAR_BASE
	barBg.BackgroundTransparency = 0.3
	barBg.BorderSizePixel = 0
	barBg.Parent = root
	local barBgCorner = Instance.new("UICorner")
	barBgCorner.CornerRadius = UDim.new(1, 0)
	barBgCorner.Parent = barBg

	local barFill = Instance.new("Frame")
	barFill.AnchorPoint = Vector2.new(0, 0.5)
	barFill.Position = UDim2.new(0, 0, 0.5, 0)
	barFill.Size = UDim2.new(0, 0, 1, 0)
	barFill.BackgroundColor3 = BAR_FILL
	barFill.BorderSizePixel = 0
	barFill.Parent = barBg
	local barFillCorner = Instance.new("UICorner")
	barFillCorner.CornerRadius = UDim.new(1, 0)
	barFillCorner.Parent = barFill

	local topSpeed = if stats and stats.BaseTopSpeed and stats.BaseTopSpeed > 1e-3 then stats.BaseTopSpeed else 130
	local bound = true
	local conn = RunService.RenderStepped:Connect(function()
		if not bound then
			return
		end
		local speed = math.abs(state.velocity or 0)
		value.Text = tostring(math.floor(speed + 0.5))
		local frac = math.clamp(speed / topSpeed, 0, 1.2)
		barFill.Size = UDim2.new(math.min(frac, 1), 0, 1, 0)
		barFill.BackgroundColor3 = if frac >= 0.99 then BAR_FILL_HOT else BAR_FILL
	end)

	local function detach()
		if not bound then
			return
		end
		bound = false
		conn:Disconnect()
		gui:Destroy()
	end

	return { detach = detach }
end

return SpeedHUD
