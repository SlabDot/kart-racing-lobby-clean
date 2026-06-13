--!nonstrict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
-- nonstrict: dynamic GUI navigation (deep FindFirstChild chains over an authored tree).
--@title: CarSelectorController
--[[@description:
	Drives the AUTHORED StarterGui.CarSelector card — the polished kart selector that
	replaces the minimal procedural KartSwitchController. Toggled on Tab via MenuManager
	(group "panel", so it shares the one-panel-open rule with the other menus).

	A scrolling CarTemplate tile per OWNED kart (KartConfigs ∩ DataController.OwnedKarts);
	clicking a tile (or the "Next" button) selects + equips it via Events.KartEquipRequest
	(the server gates ownership and respawns in place). The InfoFrame shows the selected
	kart's name, rarity, four headline stats, and a live rotating 3D ViewportFrame preview
	of its KartTemplates model. The currency display mirrors DataController.Coins.

	There is no Buy button in the authored design, so this is equip-only — purchasing is a
	future extension (needs a price config + buy remote + an added button). The "Skins"
	button is a no-op stub until a kart-skins data model exists.

	Every element is looked up defensively: a missing node disables that bit, never crashes.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local DataController = require(script.Parent:WaitForChild("DataController"))
local MenuManager = require(script.Parent:WaitForChild("MenuManager"))
local Shared = ReplicatedStorage:WaitForChild("Shared")
local KartConfigs = require(Shared:WaitForChild("Kart"):WaitForChild("KartConfigs"))
local Format = require(Shared:WaitForChild("Utilities"):WaitForChild("FunctionUtils"):WaitForChild("_format"))

local MENU_ID = "CarSelector"
local TOGGLE_KEY = Enum.KeyCode.Tab
local HILITE_COLOR = Color3.fromRGB(255, 210, 80) -- equipped-tile stroke
local PREVIEW_FOV = 40

-- The four headline stat rows (Info1..Info4), pulled from the kart Descriptor.
local STAT_ROWS = {
	{ label = "Speed", key = "BaseTopSpeed", fmt = function(v) return tostring(math.floor((v or 0) + 0.5)) end },
	{ label = "Accel", key = "BaseAccel", fmt = function(v) return tostring(math.floor((v or 0) + 0.5)) end },
	{ label = "Brake", key = "BrakeAccel", fmt = function(v) return tostring(math.floor((v or 0) + 0.5)) end },
	{ label = "Weight", key = "Mass", fmt = function(v) return string.format("%.1fx", v or 1) end },
}

local CarSelectorController = {}

-- ── element refs (resolved once in build) ────────────────────────────────────
local gui: ScreenGui? = nil
local carFrame: Frame? = nil
local scrollFrame: ScrollingFrame? = nil
local tileTemplate: Instance? = nil
local tiles: { [string]: ImageButton } = {}
local tileStrokeDefault: { [string]: any } = {} -- per-tile original stroke {Color, Thickness}

-- preview (ViewportFrame) state
local viewport: ViewportFrame? = nil
local worldModel: WorldModel? = nil
local previewCamera: Camera? = nil
local previewCenter = Vector3.zero
local previewDist = 10
local previewAngle = 0
local previewLoaded = false

local selected: string? = nil
local isOpen = false

-- ── helpers ──────────────────────────────────────────────────────────────────
local function descend(root: Instance?, ...: string): Instance?
	local node = root
	for _, name in { ... } do
		if not node then
			return nil
		end
		node = node:FindFirstChild(name)
	end
	return node
end

local function setText(label: Instance?, text: string)
	if label and label:IsA("TextLabel") then
		label.Text = text
	end
end

-- Set a label + its shadow twin (shadow name varies: "Shadow", "<base>Shadow").
local function setLabelPair(container: Instance?, base: string, shadow: string, text: string)
	setText(container and container:FindFirstChild(base), text)
	setText(container and container:FindFirstChild(shadow), text)
end

local function equipRemote(): RemoteEvent?
	local events = ReplicatedStorage:FindFirstChild("Events")
	local remote = events and events:FindFirstChild("KartEquipRequest")
	if remote and remote:IsA("RemoteEvent") then
		return remote
	end
	return nil
end

local function fireEquip(kartId: string)
	local remote = equipRemote()
	if remote then
		remote:FireServer(kartId)
	else
		warn("[CarSelector] KartEquipRequest not replicated yet; ignoring equip")
	end
end

-- ── currency ─────────────────────────────────────────────────────────────────
local function refreshCurrency()
	local coins = DataController:Get("Coins")
	coins = if type(coins) == "number" then coins else 0
	local text = Format.formatWithCommas(coins)
	local cd = descend(carFrame, "CurrencyDisplay")
	setLabelPair(cd, "Money", "Shadow", text)
end

-- ── 3D preview ────────────────────────────────────────────────────────────────
local function ensureViewport()
	if viewport then
		return
	end
	local holder = descend(carFrame, "InfoFrame", "ModelHolder")
	if not holder or not holder:IsA("GuiObject") then
		return
	end
	local modelImage = holder:FindFirstChild("ModelImage")
	local vf = Instance.new("ViewportFrame")
	vf.Name = "ModelPreview"
	vf.AnchorPoint = Vector2.new(0.5, 0.5)
	vf.Position = UDim2.fromScale(0.5, 0.5)
	vf.Size = UDim2.fromScale(1, 1)
	vf.BackgroundTransparency = 1
	vf.ZIndex = (modelImage and modelImage:IsA("GuiObject") and modelImage.ZIndex) or holder.ZIndex
	vf.Parent = holder
	local cam = Instance.new("Camera")
	cam.FieldOfView = PREVIEW_FOV
	cam.Parent = vf
	vf.CurrentCamera = cam
	local wm = Instance.new("WorldModel")
	wm.Parent = vf
	viewport, previewCamera, worldModel = vf, cam, wm
end

local function renderPreview(kartId: string)
	ensureViewport()
	if not (worldModel and previewCamera) then
		return
	end
	worldModel:ClearAllChildren()
	previewLoaded = false
	local template = ReplicatedStorage:FindFirstChild("KartTemplates")
	template = template and template:FindFirstChild(kartId)
	if not (template and template:IsA("Model")) then
		return -- no model for this kart (preview just stays empty)
	end
	local clone = template:Clone()
	for _, d in ipairs(clone:GetDescendants()) do
		if d:IsA("BasePart") then
			d.Anchored = true
		end
	end
	clone.Parent = worldModel
	local cf, size = clone:GetBoundingBox()
	previewCenter = cf.Position
	local radius = size.Magnitude * 0.5
	previewDist = radius / math.tan(math.rad(PREVIEW_FOV * 0.5)) + radius * 0.6
	previewAngle = 0
	previewLoaded = true
end

-- ── stat / info card ──────────────────────────────────────────────────────────
local function refreshInfo(desc)
	local info = descend(carFrame, "InfoFrame")
	local header = info and info:FindFirstChild("Header")
	setLabelPair(header, "Title", "TitleShadow", desc.Name)
	setLabelPair(header, "Rarity", "RarityShadow", desc.Rarity or "Common")

	local holder = info and info:FindFirstChild("InfoHolder")
	for i, row in ipairs(STAT_ROWS) do
		local inner = descend(holder, "Info" .. i, "InnerFrame")
		if inner then
			setLabelPair(inner, "Rarity", "RarityShadow", row.label) -- the "Rarity" label slot is the stat NAME
			setLabelPair(inner, "Info", "InfoShadow", row.fmt(desc[row.key]))
		end
	end
end

-- ── tile highlight ──────────────────────────────────────────────────────────
local function updateHighlight()
	local equipped = DataController:Get("EquippedKart")
	for id, tile in tiles do
		local stroke = tile:FindFirstChildOfClass("UIStroke")
		if stroke then
			local def = tileStrokeDefault[id]
			if id == equipped then
				stroke.Color = HILITE_COLOR
				stroke.Thickness = math.max((def and def.Thickness or 1) + 1, 2)
			elseif def then
				stroke.Color = def.Color
				stroke.Thickness = def.Thickness
			end
		end
	end
end

-- ── selection ────────────────────────────────────────────────────────────────
local function selectKart(kartId: string, doEquip: boolean)
	local desc = KartConfigs.descriptorOf(kartId)
	if not desc then
		return
	end
	selected = kartId
	refreshInfo(desc)
	if isOpen then
		renderPreview(kartId)
	end
	if doEquip then
		fireEquip(kartId)
	end
	updateHighlight()
end

-- ── tile list ────────────────────────────────────────────────────────────────
local function clearTiles()
	for _, tile in tiles do
		tile:Destroy()
	end
	tiles = {}
	tileStrokeDefault = {}
end

local function ownedKartIds(): { string }
	local owned = DataController:Get("OwnedKarts")
	local out: { string } = {}
	if type(owned) == "table" then
		for _, id in owned do
			if type(id) == "string" and KartConfigs.exists(id) then
				table.insert(out, id)
			end
		end
	end
	if #out == 0 then
		-- Always at least the equipped/default kart so the card isn't blank.
		local eq = DataController:Get("EquippedKart")
		table.insert(out, if type(eq) == "string" and KartConfigs.exists(eq) then eq else "Default")
	end
	return out
end

local function rebuildTiles()
	if not (scrollFrame and tileTemplate) then
		return
	end
	clearTiles()
	local order = 0
	for _, kartId in ownedKartIds() do
		local desc = KartConfigs.descriptorOf(kartId)
		if not desc then
			continue
		end
		order += 1
		local tile = tileTemplate:Clone() :: ImageButton
		tile.Name = "Tile_" .. kartId
		tile.Visible = true
		tile.LayoutOrder = order
		setLabelPair(tile, "Name", "NameShadow", desc.Name)
		setLabelPair(tile, "Rarity", "RarityShadow", desc.Rarity or "Common")
		local stroke = tile:FindFirstChildOfClass("UIStroke")
		if stroke then
			tileStrokeDefault[kartId] = { Color = stroke.Color, Thickness = stroke.Thickness }
		end
		tile.Activated:Connect(function()
			selectKart(kartId, true)
		end)
		tile.Parent = scrollFrame
		tiles[kartId] = tile
	end

	-- Keep the selection valid; fall back to equipped/first owned.
	local equipped = DataController:Get("EquippedKart")
	local keep = if selected and tiles[selected] then selected
		elseif type(equipped) == "string" and tiles[equipped] then equipped
		else next(tiles)
	if keep then
		selectKart(keep, false)
	end
end

-- ── "Next" cycles through owned karts (and equips, same as a tile click) ──────
local function cycleNext()
	local ids = {}
	for id in tiles do
		table.insert(ids, id)
	end
	table.sort(ids)
	if #ids == 0 then
		return
	end
	local idx = 1
	for i, id in ipairs(ids) do
		if id == selected then
			idx = i
			break
		end
	end
	local nextId = ids[(idx % #ids) + 1]
	selectKart(nextId, true)
end

-- ── build (once, after data is ready) ────────────────────────────────────────
local function build()
	local player = Players.LocalPlayer
	local pg = player:WaitForChild("PlayerGui")
	gui = pg:WaitForChild("CarSelector", 10) :: ScreenGui?
	if not gui then
		warn("[CarSelector] StarterGui.CarSelector not found; controller idle")
		return
	end
	gui.Enabled = false
	carFrame = gui:FindFirstChild("CarFrame") :: Frame?
	if not carFrame then
		warn("[CarSelector] CarFrame missing; controller idle")
		return
	end

	scrollFrame = descend(carFrame, "BottomFrame", "CarSelect", "InnerFrame", "ScrollHolder", "ScrollingFrame") :: ScrollingFrame?
	if scrollFrame then
		-- Adopt the first authored CarTemplate as the tile template, then clear the
		-- placeholder tiles the artist left in.
		local proto = scrollFrame:FindFirstChild("CarTemplate")
		if proto then
			tileTemplate = proto:Clone()
			tileTemplate.Visible = true
		end
		for _, ch in ipairs(scrollFrame:GetChildren()) do
			if ch.Name == "CarTemplate" then
				ch:Destroy()
			end
		end
		-- Auto-size the canvas to the (authored) list layout if it isn't already.
		local layout = scrollFrame:FindFirstChildOfClass("UIListLayout")
		if layout and scrollFrame.AutomaticCanvasSize == Enum.AutomaticSize.None then
			scrollFrame.AutomaticCanvasSize = if layout.FillDirection == Enum.FillDirection.Horizontal
				then Enum.AutomaticSize.X
				else Enum.AutomaticSize.Y
		end
	end

	-- Buttons.
	local closeBtn = carFrame:FindFirstChild("CloseButton")
	if closeBtn and closeBtn:IsA("GuiButton") then
		closeBtn.Activated:Connect(function()
			MenuManager.close(MENU_ID)
		end)
	end
	local nextBtn = descend(carFrame, "LeftButtons", "IdkButton", "Button")
	if nextBtn and nextBtn:IsA("GuiButton") then
		nextBtn.Activated:Connect(cycleNext)
	end
	-- "Skins" is a no-op stub until a kart-skins data model exists.

	refreshCurrency()
	rebuildTiles()

	-- Live data subscriptions.
	local okCoins = pcall(function()
		DataController:OnChange("Coins", refreshCurrency)
	end)
	local okEquip = pcall(function()
		DataController:OnChange("EquippedKart", function(newId)
			updateHighlight()
			if type(newId) == "string" and KartConfigs.exists(newId) then
				selectKart(newId, false) -- refresh card to the (server-confirmed) equipped kart
			end
		end)
	end)
	local okOwned = pcall(function()
		DataController:OnChange("OwnedKarts", rebuildTiles)
	end)
	if not (okCoins and okEquip and okOwned) then
		warn("[CarSelector] one or more OnChange subscriptions failed; UI may not auto-refresh")
	end
end

-- ── module entry points (ModuleLoader Init/Start) ────────────────────────────
function CarSelectorController:Init() end

function CarSelectorController:Start()
	-- Slow auto-rotate of the preview while the menu is open.
	RunService.RenderStepped:Connect(function(dt)
		if not (isOpen and previewLoaded and previewCamera) then
			return
		end
		previewAngle += dt * 0.6
		local eye = previewCenter
			+ Vector3.new(math.sin(previewAngle), 0.35, math.cos(previewAngle)) * previewDist
		previewCamera.CFrame = CFrame.lookAt(eye, previewCenter)
	end)

	DataController:OnReady(function()
		build()
		MenuManager.register(MENU_ID, {
			key = TOGGLE_KEY,
			group = "panel",
			label = "Karts",
			setOpen = function(open)
				isOpen = open
				if gui then
					gui.Enabled = open
				end
				if open then
					refreshCurrency()
					-- (re)load the preview for the current selection on open
					if selected then
						renderPreview(selected)
					end
				end
			end,
		})
	end)
end

return CarSelectorController
