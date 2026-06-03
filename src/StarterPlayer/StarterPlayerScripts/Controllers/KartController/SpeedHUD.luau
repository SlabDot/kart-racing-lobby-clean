--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: SpeedHUD
--[[@description:
	Small bottom-center speedometer: a live speed readout plus a thin fill bar
	showing speed as a fraction of top speed. Reads state.velocity (abs, so reverse
	still reads a magnitude) and stats.BaseTopSpeed. Own-kart, cosmetic, no replication.

	attach(state, stats) -> Handle{ detach }.
]]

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
	root.AnchorPoint = Vector2.new(0.5, 1)
	root.Position = UDim2.new(0.5, 0, 1, -18)
	root.Size = UDim2.fromOffset(150, 56)
	root.BackgroundColor3 = Color3.fromRGB(18, 20, 26)
	root.BackgroundTransparency = 0.25
	root.BorderSizePixel = 0
	root.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = root

	-- Big speed number.
	local value = Instance.new("TextLabel")
	value.AnchorPoint = Vector2.new(0.5, 0)
	value.Position = UDim2.new(0.5, 0, 0, 4)
	value.Size = UDim2.new(1, 0, 0, 30)
	value.BackgroundTransparency = 1
	value.Font = Enum.Font.GothamBold
	value.TextScaled = true
	value.TextColor3 = Color3.fromRGB(240, 245, 255)
	value.Text = "0"
	value.Parent = root
	-- keep the scaled text from getting huge
	local valConstraint = Instance.new("UITextSizeConstraint")
	valConstraint.MaxTextSize = 26
	valConstraint.Parent = value

	local unit = Instance.new("TextLabel")
	unit.AnchorPoint = Vector2.new(0.5, 0)
	unit.Position = UDim2.new(0.5, 0, 0, 30)
	unit.Size = UDim2.new(1, 0, 0, 12)
	unit.BackgroundTransparency = 1
	unit.Font = Enum.Font.GothamMedium
	unit.TextSize = 10
	unit.TextColor3 = Color3.fromRGB(150, 160, 175)
	unit.Text = "SPD"
	unit.Parent = root

	-- Fill bar at the bottom.
	local barBg = Instance.new("Frame")
	barBg.AnchorPoint = Vector2.new(0.5, 1)
	barBg.Position = UDim2.new(0.5, 0, 1, -6)
	barBg.Size = UDim2.new(1, -16, 0, 5)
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
		-- Turn the bar hot as you reach / exceed the base top speed (boost/sustain).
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
