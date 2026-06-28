--@title: KartSwitchPanel
--[[@description: Training-area kart switcher. Registered with InteractionController under
	the "kart-switch" action (opened by the Q prompt while in training). Shows a grid of
	the player's owned karts; picking one fires TrainingSwitchKart and the server respawns
	that kart at the training spawn. Code-built UI (no authored ScreenGui). ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local KartConfigs = require(Shared.Kart.Config.KartConfigs)

local DataController = require(script.Parent.Parent.DataController)
local InteractionController = require(script.Parent.Parent.InteractionController)

local KartSwitchPanel = {}

local player = Players.LocalPlayer
local gui: ScreenGui
local grid: Frame

local RARITY_COLOR = {
	Common = Color3.fromRGB(150, 160, 175),
	Rare = Color3.fromRGB(80, 150, 240),
	Epic = Color3.fromRGB(170, 90, 240),
	Legendary = Color3.fromRGB(240, 180, 60),
}

local function close()
	gui.Enabled = false
	InteractionController.notifyClosed()
end

local function makeTile(desc, owned: boolean, equipped: boolean): TextButton
	local tile = Instance.new("TextButton")
	tile.Size = UDim2.fromOffset(120, 130)
	tile.BackgroundColor3 = if equipped then Color3.fromRGB(40, 48, 74) else Color3.fromRGB(24, 28, 42)
	tile.AutoButtonColor = owned
	tile.Text = ""
	tile.Active = owned
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = tile
	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 2
	stroke.Color = RARITY_COLOR[desc.Rarity] or RARITY_COLOR.Common
	stroke.Parent = tile

	local icon = Instance.new("TextLabel")
	icon.Size = UDim2.new(1, 0, 0.5, 0)
	icon.Position = UDim2.fromScale(0, 0.06)
	icon.BackgroundTransparency = 1
	icon.Text = desc.Icon or "🏎️"
	icon.TextScaled = true
	icon.Font = Enum.Font.GothamBold
	icon.Parent = tile

	local name = Instance.new("TextLabel")
	name.Size = UDim2.new(1, -10, 0.2, 0)
	name.Position = UDim2.fromScale(0, 0.6)
	name.BackgroundTransparency = 1
	name.Text = desc.Name
	name.TextColor3 = Color3.fromRGB(235, 235, 245)
	name.TextScaled = true
	name.Font = Enum.Font.GothamMedium
	name.Parent = tile

	local tag = Instance.new("TextLabel")
	tag.Size = UDim2.new(1, -10, 0.16, 0)
	tag.Position = UDim2.fromScale(0, 0.8)
	tag.BackgroundTransparency = 1
	tag.Text = if equipped then "EQUIPPED" else (if owned then desc.Rarity or "Common" else "🔒 Locked")
	tag.TextColor3 = if equipped then Color3.fromRGB(120, 220, 140) else (RARITY_COLOR[desc.Rarity] or RARITY_COLOR.Common)
	tag.TextScaled = true
	tag.Font = Enum.Font.Gotham
	tag.Parent = tile

	if owned and not equipped then
		tile.Activated:Connect(function()
			Network:FireServer("TrainingSwitchKart", desc.Id)
			close()
		end)
	end
	return tile
end

local function populate()
	for _, c in grid:GetChildren() do
		if c:IsA("TextButton") then
			c:Destroy()
		end
	end
	local owned = DataController:Get("OwnedKarts")
	local equipped = DataController:Get("EquippedKart")
	local ownedSet: { [string]: boolean } = {}
	if type(owned) == "table" then
		for _, id in owned do
			ownedSet[id] = true
		end
	end
	for _, desc in KartConfigs.allDescriptors() do
		-- Hide the internal Default/Heavy backups from the picker.
		if desc.Id ~= "Default" and desc.Id ~= "Heavy" then
			makeTile(desc, ownedSet[desc.Id] == true, desc.Id == equipped).Parent = grid
		end
	end
end

local function buildGui()
	gui = Instance.new("ScreenGui")
	gui.Name = "KartSwitchPanel"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.Enabled = false
	gui.Parent = player:WaitForChild("PlayerGui")

	local panel = Instance.new("Frame")
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.fromScale(0.5, 0.5)
	panel.Size = UDim2.fromOffset(560, 420)
	panel.BackgroundColor3 = Color3.fromRGB(14, 16, 24)
	panel.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 16)
	corner.Parent = panel

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, 0, 0, 48)
	title.BackgroundTransparency = 1
	title.Text = "Switch Kart"
	title.TextColor3 = Color3.fromRGB(255, 255, 255)
	title.TextScaled = true
	title.Font = Enum.Font.GothamBold
	title.Parent = panel
	local tpad = Instance.new("UIPadding")
	tpad.PaddingTop = UDim.new(0, 10)
	tpad.PaddingLeft = UDim.new(0, 20)
	tpad.PaddingRight = UDim.new(0, 20)
	tpad.Parent = title
	title.TextXAlignment = Enum.TextXAlignment.Left

	local closeBtn = Instance.new("TextButton")
	closeBtn.AnchorPoint = Vector2.new(1, 0)
	closeBtn.Position = UDim2.new(1, -14, 0, 12)
	closeBtn.Size = UDim2.fromOffset(34, 34)
	closeBtn.BackgroundColor3 = Color3.fromRGB(225, 64, 64)
	closeBtn.Text = "✕"
	closeBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	closeBtn.TextScaled = true
	closeBtn.Font = Enum.Font.GothamBold
	closeBtn.Parent = panel
	local cc = Instance.new("UICorner")
	cc.CornerRadius = UDim.new(0, 8)
	cc.Parent = closeBtn
	closeBtn.Activated:Connect(close)

	local scroller = Instance.new("ScrollingFrame")
	scroller.Position = UDim2.fromOffset(0, 58)
	scroller.Size = UDim2.new(1, 0, 1, -58)
	scroller.BackgroundTransparency = 1
	scroller.BorderSizePixel = 0
	scroller.ScrollBarThickness = 6
	scroller.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroller.CanvasSize = UDim2.new()
	scroller.Parent = panel

	grid = scroller :: any
	local layout = Instance.new("UIGridLayout")
	layout.CellSize = UDim2.fromOffset(120, 130)
	layout.CellPadding = UDim2.fromOffset(14, 14)
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.Parent = scroller
	local gpad = Instance.new("UIPadding")
	gpad.PaddingTop = UDim.new(0, 12)
	gpad.PaddingBottom = UDim.new(0, 12)
	gpad.Parent = scroller
end

function KartSwitchPanel:Init()
	buildGui()
	InteractionController.registerPanel("kart-switch", function()
		populate()
		gui.Enabled = true
	end)
end

function KartSwitchPanel:Start() end

return KartSwitchPanel
