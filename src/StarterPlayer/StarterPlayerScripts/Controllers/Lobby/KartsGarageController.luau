--@title: KartsGarageController
--[[@description:
	Grid kart picker on the authored StarterGui.KartsGarage: one tile per roster kart, cloned from the
	authored Kart1 frame, showing the kart name + a lock badge for karts the player doesn't own and a
	ring on the equipped one. Tapping an owned kart equips it (KartEquipRequest); a locked kart opens
	the 3D showcase focused on that kart so the player can buy it there (KartShowcaseController.OpenTo),
	reusing that flow. Opened by the lobby hotbar's Karts button — LobbyUIController now routes that
	button here instead of straight into the 3D showcase. Reads ownership/equip via GarageData.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local KartConfigs = require(Shared.Kart.Config.KartConfigs)
local RarityConfig = require(Config.RarityConfig)
local KartSkinConfig = require(Config.KartSkinConfig)

local SharedUI = script.Parent.Parent:WaitForChild("Scripts")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local HudScale = require(SharedUI:WaitForChild("HudScale"))
local Network = require(game:GetService("ReplicatedStorage").Scripts.Network)
local DataController = require(script.Parent.Parent:WaitForChild("DataController"))
local InteractionController = require(script.Parent.Parent.InteractionController)
local GarageData = require(script.Parent:WaitForChild("GarageData"))
local KartShowcaseController = require(script.Parent:WaitForChild("KartShowcaseController"))

local KartsGarageController = {}

local player = Players.LocalPlayer

local EQUIP_RING = Color3.fromRGB(100, 215, 140)

local screen: ScreenGui?
local holder: GuiObject?
local content: ScrollingFrame?
local roster: { any } = {}
local tiles: { { id: string, frame: Frame, lock: GuiObject?, ring: UIStroke } } = {}

local function pathTo(root: Instance?, ...): any
	local node: any = root
	for _, name in { ... } do
		if not node then
			return nil
		end
		node = node:FindFirstChild(name)
	end
	return node
end

local function onTile(id: string)
	if GarageData.ownedKartSet()[id] then
		if DataController:Get("EquippedKart") ~= id then
			Network:FireServer("KartEquipRequest", id)
		end
	else
		-- Locked: hand off to the 3D showcase focused on this kart, which owns the buy flow.
		KartsGarageController.Close()
		KartShowcaseController.OpenTo("karts", id)
	end
end

local function buildTiles(template: Frame)
	for i, desc in roster do
		local tile = template:Clone()
		tile.Name = "Kart" .. i
		tile.Visible = true
		tile.LayoutOrder = i

		local nameLabel = pathTo(tile, "NameTag", "Title", "Title") :: TextLabel?
		if nameLabel then
			nameLabel.Text = desc.Name
		end

		local lock = tile:FindFirstChild("LockedIcon") :: GuiObject?

		local ring = Instance.new("UIStroke")
		ring.Name = "EquipRing"
		ring.Color = EQUIP_RING
		ring.Thickness = 3
		ring.Enabled = false
		ring.Parent = tile

		local hit = Instance.new("TextButton")
		hit.Name = "Hit"
		hit.Size = UDim2.fromScale(1, 1)
		hit.BackgroundTransparency = 1
		hit.Text = ""
		hit.ZIndex = 20
		hit.Parent = tile
		UIAnim.bindButton(hit)
		local kartId = desc.Id
		hit.Activated:Connect(function()
			onTile(kartId)
		end)

		tile.Parent = content
		table.insert(tiles, { id = desc.Id, frame = tile, lock = lock, ring = ring })
	end
end

local function refresh()
	local owned = GarageData.ownedKartSet()
	local equipped = DataController:Get("EquippedKart")
	for _, t in tiles do
		if t.lock then
			t.lock.Visible = owned[t.id] ~= true
		end
		t.ring.Enabled = equipped == t.id
	end
end

local function makeCloseButton(parent: Instance)
	local close = Instance.new("TextButton")
	close.Name = "CloseButton"
	close.AnchorPoint = Vector2.new(1, 0)
	close.Position = UDim2.new(1, -18, 0, 18)
	close.Size = UDim2.fromOffset(64, 64)
	close.BackgroundColor3 = Color3.fromRGB(225, 64, 64)
	close.Text = "✕"
	close.TextColor3 = Color3.fromRGB(255, 255, 255)
	close.TextScaled = true
	close.Font = Enum.Font.GothamBold
	close.ZIndex = 50
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, 14)
	c.Parent = close
	local p = Instance.new("UIPadding")
	p.PaddingTop = UDim.new(0, 14)
	p.PaddingBottom = UDim.new(0, 14)
	p.Parent = close
	close.Parent = parent
	UIAnim.bindButton(close)
	close.Activated:Connect(function()
		KartsGarageController.Close()
	end)
end

function KartsGarageController.IsOpen(): boolean
	return screen ~= nil and screen.Enabled
end

function KartsGarageController.Open()
	if not (screen and holder) then
		return
	end
	refresh()
	screen.Enabled = true
	UIAnim.riseIn(holder)
	InteractionController.suppress()
end

function KartsGarageController.Close()
	if not (screen and holder) or not screen.Enabled then
		return
	end
	InteractionController.notifyClosed()
	UIAnim.sinkOut(holder, nil, function()
		if screen then
			screen.Enabled = false
		end
	end)
end

function KartsGarageController:Init()
	for _, desc in KartConfigs.allDescriptors() do
		-- Skip skin-only models (e.g. Kart8 = Kart5's Titan skin), mirroring KartShowcaseController.
		if desc.Id:match("^Kart%d+$") and not KartSkinConfig.isSkinModel(desc.Id) then
			table.insert(roster, desc)
		end
	end
	table.sort(roster, function(a, b)
		local ra, rb = RarityConfig.rank(a.Rarity), RarityConfig.rank(b.Rarity)
		if ra ~= rb then
			return ra < rb
		end
		return a.Id < b.Id
	end)

	local found = UI.wait("KartsGarage", 10) :: ScreenGui?
	if not found then
		warn("[KartsGarage] StarterGui.KartsGarage missing; grid disabled")
		return
	end
	screen = found
	found.ResetOnSpawn = false
	found.Enabled = false

	holder = found:FindFirstChild("Holder") :: GuiObject?
	content = pathTo(found, "Holder", "Content") :: ScrollingFrame?
	local template = content and content:FindFirstChild("Kart1")
	if not (holder and content and template and template:IsA("Frame")) then
		warn("[KartsGarage] KartsGarage.Holder.Content.Kart1 not found; grid disabled")
		screen = nil
		return
	end
	HudScale.attach(holder)

	-- Kart1 is the tile template; capture it, clear the authored placeholder tiles, rebuild from roster.
	local tmpl = template:Clone()
	for _, c in content:GetChildren() do
		if c:IsA("Frame") and c.Name:match("^Kart%d+$") then
			c:Destroy()
		end
	end
	buildTiles(tmpl)
	makeCloseButton(holder)

	UI.register("KartsGarage", "manual") -- force-hidden when a karting context (match/training) starts
end

function KartsGarageController:Start()
	if not screen then
		return
	end
	local function refreshIfOpen()
		if KartsGarageController.IsOpen() then
			refresh()
		end
	end
	DataController:OnReady(function()
		DataController:OnChange("OwnedKarts", refreshIfOpen)
		DataController:OnChange("EquippedKart", refreshIfOpen)
	end)
end

return KartsGarageController
