--@title: BootFailure
--@description: Self-contained "couldn't finish loading — Rejoin" overlay. Deliberately depends on
-- NOTHING that the module loader provides (raw Instance.new, no UI registry), because it must render
-- even when boot hung before a single controller loaded. Wired to BootState.onFail in ClientInit.

local Players = game:GetService("Players")
local TeleportService = game:GetService("TeleportService")

local BootFailure = {}

local shown = false

function BootFailure.show(phase: string?, detail: string?)
	if shown then
		return
	end
	shown = true

	local player = Players.LocalPlayer
	local gui = Instance.new("ScreenGui")
	gui.Name = "BootFailure"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 1000000
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	local bg = Instance.new("Frame")
	bg.Size = UDim2.fromScale(1, 1)
	bg.BackgroundColor3 = Color3.fromRGB(12, 12, 16)
	bg.BorderSizePixel = 0
	bg.Parent = gui

	local title = Instance.new("TextLabel")
	title.AnchorPoint = Vector2.new(0.5, 0.5)
	title.Position = UDim2.new(0.5, 0, 0.42, 0)
	title.Size = UDim2.new(1, -80, 0, 48)
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.GothamBold
	title.TextSize = 28
	title.TextColor3 = Color3.fromRGB(240, 240, 245)
	title.Text = "Couldn't finish loading"
	title.Parent = bg

	local sub = Instance.new("TextLabel")
	sub.AnchorPoint = Vector2.new(0.5, 0.5)
	sub.Position = UDim2.new(0.5, 0, 0.42, 40)
	sub.Size = UDim2.new(1, -80, 0, 24)
	sub.BackgroundTransparency = 1
	sub.Font = Enum.Font.Gotham
	sub.TextSize = 15
	sub.TextColor3 = Color3.fromRGB(150, 150, 160)
	sub.Text = if phase then string.format("(stalled at: %s%s)", phase, if detail and detail ~= "" then " — " .. detail else "") else ""
	sub.Parent = bg

	local button = Instance.new("TextButton")
	button.AnchorPoint = Vector2.new(0.5, 0.5)
	button.Position = UDim2.new(0.5, 0, 0.56, 0)
	button.Size = UDim2.fromOffset(220, 52)
	button.BackgroundColor3 = Color3.fromRGB(70, 130, 255)
	button.AutoButtonColor = true
	button.Font = Enum.Font.GothamBold
	button.TextSize = 20
	button.TextColor3 = Color3.fromRGB(255, 255, 255)
	button.Text = "Rejoin"
	button.Parent = bg
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = button

	button.Activated:Connect(function()
		button.Text = "Rejoining…"
		local ok = pcall(function()
			TeleportService:Teleport(game.PlaceId, player)
		end)
		if not ok then
			button.Text = "Rejoin"
		end
	end)

	gui.Parent = player:WaitForChild("PlayerGui", 10) or player:FindFirstChildOfClass("PlayerGui")
end

return BootFailure
