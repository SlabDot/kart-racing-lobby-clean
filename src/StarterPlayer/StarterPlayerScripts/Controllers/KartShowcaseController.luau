--@title: KartShowcaseController
--[[@description:
	Code-built Kart showcase panel: the selected kart rotates on a podium in a ViewportFrame,
	left/right arrows cycle the roster, and a kart is locked (Buy) or owned (Equip / Equipped).
	A Skins strip shows the shared colour skins — clicking one previews it live on the podium and
	equips it (if owned / free) or buys it (KartShopConfig). Reads the replicated profile via
	DataController; talks to KartShopService (KartBuyRequest / KartSkin*Request) and KartService
	(KartEquipRequest). Opened/closed by LobbyUIController's Karts hotbar button.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local KartConfigs = require(Shared.Kart.Config.KartConfigs)
local KartShopConfig = require(Config.KartShopConfig)
local DataController = require(script.Parent.DataController)

local KartShowcaseController = {}

local player = Players.LocalPlayer

local RARITY_COLOR = {
	Common = Color3.fromRGB(150, 160, 175),
	Rare = Color3.fromRGB(80, 150, 240),
	Epic = Color3.fromRGB(170, 90, 240),
	Legendary = Color3.fromRGB(240, 180, 60),
}
local GOLD = Color3.fromRGB(240, 200, 80)
local GREEN = Color3.fromRGB(95, 205, 130)
local BLUE = Color3.fromRGB(80, 150, 240)
local RED = Color3.fromRGB(210, 90, 90)
local PANEL = Color3.fromRGB(22, 26, 38)
local PANEL2 = Color3.fromRGB(30, 35, 50)

local roster: { any } = {}
local statMax = { Speed = 1, Accel = 1, Brake = 1 }
local templatesFolder: Folder? = nil

local index = 1
local selectedSkin = "Default"
local previewModel: Model? = nil
local previewAngle = 0
local open = false

-- UI refs (built in Init)
local screen: ScreenGui
local viewport: ViewportFrame
local nameLabel: TextLabel
local rarityLabel: TextLabel
local statBars: { [string]: Frame } = {}
local actionBtn: TextButton
local coinsLabel: TextLabel
local skinStrip: ScrollingFrame
local skinsToggle: TextButton

-- DATA HELPERS --------------------------------------------------------------

local function coins(): number
	return tonumber(DataController:Get("Coins")) or 0
end

local function ownedKartSet(): { [string]: boolean }
	local set = {}
	local owned = DataController:Get("OwnedKarts")
	if type(owned) == "table" then
		for _, id in owned do
			set[id] = true
		end
	end
	return set
end

local function ownsSkin(kartId: string, skinId: string): boolean
	local key = kartId .. ":" .. skinId
	local owned = DataController:Get("OwnedKartSkins")
	if type(owned) == "table" then
		for _, k in owned do
			if k == key then
				return true
			end
		end
	end
	return false
end

local function equippedSkinOf(kartId: string): string
	local map = DataController:Get("EquippedKartSkins")
	if type(map) == "table" and type(map[kartId]) == "string" then
		return map[kartId]
	end
	return "Default"
end

local function currentKart()
	return roster[index]
end

-- UI BUILD HELPERS ----------------------------------------------------------

local function corner(parent: Instance, r: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, r)
	c.Parent = parent
end

local function label(parent: Instance, text: string, size: UDim2, pos: UDim2, font: Enum.Font, color: Color3): TextLabel
	local l = Instance.new("TextLabel")
	l.Size = size
	l.Position = pos
	l.BackgroundTransparency = 1
	l.Text = text
	l.TextColor3 = color
	l.TextScaled = true
	l.Font = font
	l.Parent = parent
	return l
end

-- PREVIEW -------------------------------------------------------------------

local function buildPreview(kartId: string, skinId: string)
	for _, c in viewport:GetChildren() do
		if not c:IsA("Camera") then
			c:Destroy()
		end
	end
	previewModel = nil
	local tmpl = templatesFolder and templatesFolder:FindFirstChild(kartId)
	if not (tmpl and tmpl:IsA("Model")) then
		return
	end
	local model = tmpl:Clone()
	for _, d in model:GetDescendants() do
		if d:IsA("Script") or d:IsA("LocalScript") or d:IsA("Humanoid") then
			d:Destroy()
		end
	end
	model.PrimaryPart = nil
	KartShopConfig.applySkin(model, skinId)
	-- Pivot the model around its VISUAL centre so it spins in place (not around an
	-- off-centre Body pivot, which would make it wobble).
	local cf, size = model:GetBoundingBox()
	model.WorldPivot = cf
	model:PivotTo(CFrame.new(0, 0, 0))
	model.Parent = viewport
	previewModel = model

	local podium = Instance.new("Part")
	podium.Shape = Enum.PartType.Cylinder
	local dia = math.max(size.X, size.Z) * 1.7
	podium.Size = Vector3.new(1.4, dia, dia)
	podium.CFrame = CFrame.new(0, -size.Y / 2 - 0.7, 0) * CFrame.Angles(0, 0, math.rad(90))
	podium.Anchored = true
	podium.Color = PANEL2
	podium.Material = Enum.Material.SmoothPlastic
	podium.Parent = viewport

	local cam = Instance.new("Camera")
	local reach = math.max(size.X, size.Y, size.Z)
	local camPos = Vector3.new(reach * 1.7, reach * 1.0, reach * 1.9)
	cam.CFrame = CFrame.lookAt(camPos, Vector3.new(0, size.Y * 0.05, 0))
	cam.Parent = viewport
	viewport.CurrentCamera = cam
	previewAngle = 0
end

-- REFRESH (text / buttons / skin strip; no preview rebuild) ------------------

local function setStat(name: string, value: number, max: number)
	local bar = statBars[name]
	if not bar then
		return
	end
	local fill = bar:FindFirstChild("Fill")
	local val = bar:FindFirstChild("Val")
	if fill and fill:IsA("Frame") then
		fill.Size = UDim2.fromScale(math.clamp(value / math.max(max, 1), 0.04, 1), 1)
	end
	if val and val:IsA("TextLabel") then
		val.Text = tostring(math.floor(value))
	end
end

local function clearStrip()
	for _, c in skinStrip:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
end

local function makeSwatch(kartId: string, skinId: string, skinName: string, color: Color3, ownedKart: boolean)
	local isDefault = skinId == "Default"
	local owned = isDefault or ownsSkin(kartId, skinId)
	local equipped = equippedSkinOf(kartId) == skinId
	local price = if isDefault then 0 else (KartShopConfig.skinById(skinId) :: any).Price

	local cell = Instance.new("Frame")
	cell.Size = UDim2.fromOffset(76, 92)
	cell.BackgroundColor3 = if skinId == selectedSkin then Color3.fromRGB(48, 56, 78) else PANEL2
	corner(cell, 8)
	cell.Parent = skinStrip

	local sw = Instance.new("Frame")
	sw.Size = UDim2.new(1, -12, 0, 48)
	sw.Position = UDim2.fromOffset(6, 6)
	sw.BackgroundColor3 = color
	corner(sw, 6)
	sw.Parent = cell
	local stroke = Instance.new("UIStroke")
	stroke.Thickness = if equipped then 3 else 1
	stroke.Color = if equipped then GREEN else Color3.fromRGB(60, 66, 88)
	stroke.Parent = sw

	local tag: string, tagColor: Color3
	if equipped then
		tag, tagColor = "EQUIPPED", GREEN
	elseif owned then
		tag, tagColor = "Owned", Color3.fromRGB(200, 205, 220)
	else
		tag, tagColor = `{price} ⚡`, if coins() >= price then GOLD else RED
	end
	label(cell, skinName, UDim2.new(1, -8, 0, 16), UDim2.fromOffset(4, 56), Enum.Font.GothamMedium, Color3.fromRGB(225, 228, 240))
	label(cell, tag, UDim2.new(1, -8, 0, 14), UDim2.fromOffset(4, 74), Enum.Font.GothamBold, tagColor)

	local hit = Instance.new("TextButton")
	hit.Size = UDim2.fromScale(1, 1)
	hit.BackgroundTransparency = 1
	hit.Text = ""
	hit.Parent = cell
	hit.Activated:Connect(function()
		selectedSkin = skinId
		buildPreview(kartId, skinId) -- live preview regardless of ownership
		if ownedKart then
			if owned then
				Network:FireServer("KartSkinEquipRequest", kartId, skinId)
			elseif coins() >= price then
				Network:FireServer("KartSkinBuyRequest", kartId, skinId)
			end
		end
		KartShowcaseController._refresh()
	end)
end

local function refresh()
	local desc = currentKart()
	if not desc then
		return
	end
	local kartId = desc.Id
	local owned = ownedKartSet()[kartId] == true
	local equipped = DataController:Get("EquippedKart") == kartId

	nameLabel.Text = desc.Name
	rarityLabel.Text = if owned then string.upper(desc.Rarity) else "🔒 LOCKED"
	rarityLabel.TextColor3 = if owned then (RARITY_COLOR[desc.Rarity] or RARITY_COLOR.Common) else Color3.fromRGB(200, 150, 150)
	coinsLabel.Text = tostring(coins())

	setStat("Speed", desc.BaseTopSpeed, statMax.Speed)
	setStat("Accel", desc.BaseAccel, statMax.Accel)
	setStat("Brake", desc.BrakeAccel, statMax.Brake)

	if not owned then
		local price = KartShopConfig.priceOf(kartId) or 0
		local can = coins() >= price
		actionBtn.Text = `🔒 BUY   {price} ⚡`
		actionBtn.BackgroundColor3 = if can then GOLD else Color3.fromRGB(70, 62, 40)
		actionBtn.AutoButtonColor = can
	elseif equipped then
		actionBtn.Text = "EQUIPPED ✓"
		actionBtn.BackgroundColor3 = GREEN
		actionBtn.AutoButtonColor = false
	else
		actionBtn.Text = "EQUIP"
		actionBtn.BackgroundColor3 = BLUE
		actionBtn.AutoButtonColor = true
	end

	clearStrip()
	makeSwatch(kartId, "Default", "Default", Color3.fromRGB(150, 152, 160), owned)
	for _, skin in KartShopConfig.Skins do
		makeSwatch(kartId, skin.Id, skin.Name, skin.Color, owned)
	end
	skinStrip.CanvasSize = UDim2.fromOffset((#KartShopConfig.Skins + 1) * 84, 0)
end
KartShowcaseController._refresh = refresh

-- NAVIGATION ----------------------------------------------------------------

local function show(i: number)
	if #roster == 0 then
		return
	end
	index = ((i - 1) % #roster) + 1
	local kartId = currentKart().Id
	selectedSkin = equippedSkinOf(kartId)
	buildPreview(kartId, selectedSkin)
	refresh()
end

local function onAction()
	local desc = currentKart()
	if not desc then
		return
	end
	local kartId = desc.Id
	local owned = ownedKartSet()[kartId] == true
	if not owned then
		if coins() >= (KartShopConfig.priceOf(kartId) or math.huge) then
			Network:FireServer("KartBuyRequest", kartId)
		end
	elseif DataController:Get("EquippedKart") ~= kartId then
		Network:FireServer("KartEquipRequest", kartId)
	end
end

-- BUILD UI ------------------------------------------------------------------

local function buildUI()
	screen = Instance.new("ScreenGui")
	screen.Name = "KartShowcase"
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = true
	screen.DisplayOrder = 8
	screen.Enabled = false
	screen.Parent = player:WaitForChild("PlayerGui")

	local root = Instance.new("Frame")
	root.AnchorPoint = Vector2.new(0.5, 0.5)
	root.Position = UDim2.fromScale(0.5, 0.5)
	root.Size = UDim2.fromScale(0.72, 0.78)
	root.BackgroundColor3 = PANEL
	corner(root, 18)
	root.Parent = screen
	local rootStroke = Instance.new("UIStroke")
	rootStroke.Thickness = 2
	rootStroke.Color = Color3.fromRGB(60, 68, 92)
	rootStroke.Parent = root

	-- header
	label(root, "KARTS", UDim2.fromScale(0.4, 0.09), UDim2.fromScale(0.04, 0.03), Enum.Font.GothamBlack, Color3.fromRGB(235, 238, 248))
	local coinPill = Instance.new("Frame")
	coinPill.Size = UDim2.fromScale(0.2, 0.08)
	coinPill.Position = UDim2.fromScale(0.62, 0.035)
	coinPill.BackgroundColor3 = PANEL2
	corner(coinPill, 10)
	coinPill.Parent = root
	coinsLabel = label(coinPill, "0", UDim2.fromScale(0.72, 0.8), UDim2.fromScale(0.04, 0.1), Enum.Font.GothamBold, GOLD)
	coinsLabel.TextXAlignment = Enum.TextXAlignment.Right
	label(coinPill, "⚡", UDim2.fromScale(0.2, 0.8), UDim2.fromScale(0.78, 0.1), Enum.Font.GothamBold, GOLD)

	local close = Instance.new("TextButton")
	close.Size = UDim2.fromScale(0.07, 0.08)
	close.Position = UDim2.fromScale(0.9, 0.035)
	close.BackgroundColor3 = Color3.fromRGB(58, 48, 60)
	close.Text = "✕"
	close.TextScaled = true
	close.Font = Enum.Font.GothamBold
	close.TextColor3 = Color3.fromRGB(235, 220, 225)
	corner(close, 10)
	close.Parent = root
	close.Activated:Connect(function()
		KartShowcaseController.Close()
	end)

	-- viewport (podium)
	viewport = Instance.new("ViewportFrame")
	viewport.Size = UDim2.fromScale(0.62, 0.6)
	viewport.Position = UDim2.fromScale(0.19, 0.15)
	viewport.BackgroundColor3 = Color3.fromRGB(16, 19, 28)
	viewport.Ambient = Color3.fromRGB(170, 175, 190)
	viewport.LightColor = Color3.fromRGB(255, 255, 255)
	viewport.LightDirection = Vector3.new(-0.6, -1, -0.4)
	corner(viewport, 14)
	viewport.Parent = root

	-- left / right arrows
	local function arrow(text: string, x: number, dir: number): TextButton
		local b = Instance.new("TextButton")
		b.Size = UDim2.fromScale(0.08, 0.3)
		b.Position = UDim2.fromScale(x, 0.3)
		b.BackgroundColor3 = PANEL2
		b.Text = text
		b.TextScaled = true
		b.Font = Enum.Font.GothamBlack
		b.TextColor3 = Color3.fromRGB(225, 230, 245)
		corner(b, 12)
		b.Parent = root
		b.Activated:Connect(function()
			show(index + dir)
		end)
		return b
	end
	arrow("‹", 0.085, -1)
	arrow("›", 0.835, 1)

	-- name + rarity
	nameLabel = label(root, "", UDim2.fromScale(0.6, 0.07), UDim2.fromScale(0.2, 0.76), Enum.Font.GothamBlack, Color3.fromRGB(235, 238, 248))
	nameLabel.TextXAlignment = Enum.TextXAlignment.Left
	rarityLabel = label(root, "", UDim2.fromScale(0.4, 0.04), UDim2.fromScale(0.2, 0.83), Enum.Font.GothamBold, RARITY_COLOR.Common)
	rarityLabel.TextXAlignment = Enum.TextXAlignment.Left

	-- stat bars (right of name)
	local statNames = { "Speed", "Accel", "Brake" }
	for i, sname in statNames do
		local row = Instance.new("Frame")
		row.Size = UDim2.fromScale(0.26, 0.035)
		row.Position = UDim2.fromScale(0.52, 0.76 + (i - 1) * 0.045)
		row.BackgroundTransparency = 1
		row.Parent = root
		label(row, sname, UDim2.fromScale(0.3, 1), UDim2.fromScale(0, 0), Enum.Font.GothamMedium, Color3.fromRGB(170, 176, 195)).TextXAlignment = Enum.TextXAlignment.Left
		local track = Instance.new("Frame")
		track.Size = UDim2.fromScale(0.55, 0.6)
		track.Position = UDim2.fromScale(0.32, 0.2)
		track.BackgroundColor3 = PANEL2
		corner(track, 6)
		track.Parent = row
		local fill = Instance.new("Frame")
		fill.Name = "Fill"
		fill.Size = UDim2.fromScale(0.1, 1)
		fill.BackgroundColor3 = BLUE
		corner(fill, 6)
		fill.Parent = track
		local val = label(row, "0", UDim2.fromScale(0.12, 1), UDim2.fromScale(0.88, 0), Enum.Font.GothamBold, Color3.fromRGB(210, 215, 230))
		val.Name = "Val"
		statBars[sname] = row
	end

	-- action button
	actionBtn = Instance.new("TextButton")
	actionBtn.Size = UDim2.fromScale(0.34, 0.09)
	actionBtn.Position = UDim2.fromScale(0.2, 0.88)
	actionBtn.BackgroundColor3 = BLUE
	actionBtn.Text = "EQUIP"
	actionBtn.TextScaled = true
	actionBtn.Font = Enum.Font.GothamBlack
	actionBtn.TextColor3 = Color3.fromRGB(20, 24, 30)
	corner(actionBtn, 12)
	actionBtn.Parent = root
	actionBtn.Activated:Connect(onAction)

	-- skins toggle + strip
	skinsToggle = Instance.new("TextButton")
	skinsToggle.Size = UDim2.fromScale(0.2, 0.09)
	skinsToggle.Position = UDim2.fromScale(0.6, 0.88)
	skinsToggle.BackgroundColor3 = PANEL2
	skinsToggle.Text = "🎨 SKINS"
	skinsToggle.TextScaled = true
	skinsToggle.Font = Enum.Font.GothamBold
	skinsToggle.TextColor3 = Color3.fromRGB(230, 234, 246)
	corner(skinsToggle, 12)
	skinsToggle.Parent = root

	local stripPanel = Instance.new("Frame")
	stripPanel.Name = "StripPanel"
	stripPanel.AnchorPoint = Vector2.new(0.5, 1)
	stripPanel.Position = UDim2.fromScale(0.5, 0.86)
	stripPanel.Size = UDim2.fromScale(0.84, 0.2)
	stripPanel.BackgroundColor3 = Color3.fromRGB(16, 19, 28)
	stripPanel.Visible = false
	corner(stripPanel, 12)
	stripPanel.Parent = root

	skinStrip = Instance.new("ScrollingFrame")
	skinStrip.Size = UDim2.fromScale(1, 1)
	skinStrip.BackgroundTransparency = 1
	skinStrip.BorderSizePixel = 0
	skinStrip.ScrollBarThickness = 6
	skinStrip.ScrollingDirection = Enum.ScrollingDirection.X
	skinStrip.CanvasSize = UDim2.new()
	skinStrip.Parent = stripPanel
	local listLayout = Instance.new("UIListLayout")
	listLayout.FillDirection = Enum.FillDirection.Horizontal
	listLayout.Padding = UDim.new(0, 8)
	listLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	listLayout.Parent = skinStrip
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 8)
	pad.PaddingTop = UDim.new(0, 8)
	pad.Parent = skinStrip

	skinsToggle.Activated:Connect(function()
		stripPanel.Visible = not stripPanel.Visible
	end)
end

-- LIFECYCLE -----------------------------------------------------------------

function KartShowcaseController.Open()
	if not screen or open then
		return
	end
	open = true
	screen.Enabled = true
	show(index)
end

function KartShowcaseController.Close()
	if not screen then
		return
	end
	open = false
	screen.Enabled = false
end

function KartShowcaseController.IsOpen(): boolean
	return open
end

function KartShowcaseController:Init()
	for _, desc in KartConfigs.allDescriptors() do
		if desc.Id:match("^Kart%d+$") then
			table.insert(roster, desc)
			statMax.Speed = math.max(statMax.Speed, desc.BaseTopSpeed)
			statMax.Accel = math.max(statMax.Accel, desc.BaseAccel)
			statMax.Brake = math.max(statMax.Brake, desc.BrakeAccel)
		end
	end
	templatesFolder = ReplicatedStorage:WaitForChild("KartTemplates", 10) :: Folder?
	buildUI()
end

function KartShowcaseController:Start()
	RunService.RenderStepped:Connect(function(dt)
		if open and previewModel then
			previewAngle += dt * 0.6
			previewModel:PivotTo(CFrame.new(0, 0, 0) * CFrame.Angles(0, previewAngle, 0))
		end
	end)

	local function refreshIfOpen()
		if open then
			refresh()
		end
	end
	DataController:OnReady(function()
		DataController:OnChange("Coins", refreshIfOpen)
		DataController:OnChange("OwnedKarts", refreshIfOpen)
		DataController:OnChange("EquippedKart", refreshIfOpen)
		DataController:OnChange("OwnedKartSkins", refreshIfOpen)
		DataController:OnChange("EquippedKartSkins", function()
			if open and currentKart() then
				-- re-preview with the (possibly new) equipped skin too
				selectedSkin = equippedSkinOf(currentKart().Id)
				buildPreview(currentKart().Id, selectedSkin)
				refresh()
			end
		end)
	end)
end

return KartShowcaseController
