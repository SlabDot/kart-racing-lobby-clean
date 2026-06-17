--!nonstrict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
-- nonstrict: dynamic GUI navigation + procedural fallback construction.
--@title: SelectionController
--@author: Catalinz9
--[[@description:
	Post-vote loadout picker. Driven by the RoundPhase remote: opens when the server
	enters Enums.Phase.Selection (between Voting and Loading), closes on any other phase.

	UI: a RIGHT-anchored panel (authored as StarterGui.SelectionUI). Contract:
		Panel > Header(Title, Timer)
		      > KartHeader, KartGrid            (ScrollingFrame + UIGridLayout)
		      > LoadoutHeader, SlotRow          (3 cloned SlotTemplate buttons)
		      > AbilityHeader, AbilityGrid      (cloned AbilityTemplate per active ability)
		      > Templates(TileTemplate, SlotTemplate, AbilityTemplate)
	If the authored GUI is missing it builds an identical tree in code (buildProceduralUI),
	so it never hard-depends on authoring.

	Kart tiles come from OwnedKarts (KartConfigs descriptors). The ability grid lists the
	FULL active roster (AbilityConfigs.playerIds() — every non-disabled, non-admin ability;
	the server grants them all on load). Tap a loadout slot to focus it, then tap an ability
	to assign it to that slot. Equips persist through the existing server-gated remotes:
		ReplicatedStorage.Events.KartEquipRequest(kartId)
		ReplicatedStorage.Events.AbilityEquipRequest(abilityId, slotIndex)
	spawnKartsAtMap then reads EquippedKart / EquippedAbilities at Loading. Not picking
	anything keeps the player's current loadout (or the Default backup).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Network = require(Shared:WaitForChild("Network"))
local Enums = require(Shared:WaitForChild("Enums"))
local KartConfigs = require(Shared:WaitForChild("Kart"):WaitForChild("Config"):WaitForChild("KartConfigs"))
local AbilityConfigs = require(Shared:WaitForChild("Abilities"))
local AbilitySlotConfig = require(Shared:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("AbilitySlotConfig"))

local DataController = require(script.Parent.Parent:WaitForChild("DataController"))

local SelectionController = {}

local SLOT_COUNT = AbilitySlotConfig.DEFAULT_SLOTS -- 3 (Q/E/R)

-- palette (mirrors the authored StarterGui build)
local CARD_BG = Color3.fromRGB(26, 30, 40)
local CARD_BG2 = Color3.fromRGB(33, 38, 50)
local STROKE = Color3.fromRGB(48, 54, 68)
local TEXT = Color3.fromRGB(236, 239, 248)
local SUBTEXT = Color3.fromRGB(155, 162, 182)
local GOLD = Color3.fromRGB(255, 205, 70)
local EQUIPPED = Color3.fromRGB(120, 200, 120)
local RARITY_COLOR = {
	Common = Color3.fromRGB(150, 158, 175),
	Rare = Color3.fromRGB(90, 160, 255),
	Epic = Color3.fromRGB(190, 110, 255),
	Legendary = Color3.fromRGB(255, 180, 60),
}

local player = Players.LocalPlayer

-- resolved in Init
local screenGui: ScreenGui? = nil
local timerLabel: TextLabel? = nil
local kartGrid: ScrollingFrame? = nil
local slotRow: Frame? = nil
local abilGrid: ScrollingFrame? = nil
local tileTemplate: GuiButton? = nil
local slotTemplate: GuiButton? = nil
local abilityTemplate: GuiButton? = nil

local kartTiles: { [string]: { button: GuiButton, stroke: UIStroke? } } = {}
local slotButtons: { GuiButton } = {}
local abilityChips: { [string]: { button: GuiButton, stroke: UIStroke? } } = {}

local focusedSlot = 1
local isOpen = false
local endsAt: number? = nil

-- ── equip remotes (Events folder, server-gated) ──────────────────────────────
local function fireEquip(remoteName: string, ...)
	local f = ReplicatedStorage:FindFirstChild("Events")
	local remote = f and f:FindFirstChild(remoteName)
	if remote and remote:IsA("RemoteEvent") then
		remote:FireServer(...)
	else
		warn("[SelectionController] " .. remoteName .. " not replicated yet; ignoring")
	end
end

-- ── data reads ────────────────────────────────────────────────────────────────
local function ownedKarts(): { string }
	local owned = DataController:Get("OwnedKarts")
	local out: { string } = {}
	if type(owned) == "table" then
		for _, id in owned do
			if type(id) == "string" and KartConfigs.exists(id) then
				table.insert(out, id)
			end
		end
	end
	return out
end

local function equippedAbilities(): { string }
	local eq = DataController:Get("EquippedAbilities")
	local out: { string } = {}
	for i = 1, SLOT_COUNT do
		out[i] = if type(eq) == "table" and type(eq[i]) == "string" then eq[i] else ""
	end
	return out
end

-- ── kart tiles ────────────────────────────────────────────────────────────────
local function highlightKart(equippedId: string?)
	for id, entry in kartTiles do
		if entry.stroke then
			entry.stroke.Color = if id == equippedId then GOLD else STROKE
			entry.stroke.Thickness = if id == equippedId then 3 else 1
		end
	end
end

local function buildKartTiles()
	local grid, tmpl = kartGrid, tileTemplate
	if not (grid and tmpl) then return end
	for _, c in grid:GetChildren() do
		if c:IsA("GuiObject") then c:Destroy() end
	end
	kartTiles = {}

	for i, kartId in ownedKarts() do
		local desc = KartConfigs.descriptorOf(kartId)
		if not desc then continue end
		local tile = tmpl:Clone()
		tile.Name = "Tile_" .. kartId
		tile.LayoutOrder = i
		tile.Visible = true
		local icon, name, rarity = tile:FindFirstChild("Icon"), tile:FindFirstChild("Name"), tile:FindFirstChild("Rarity")
		if icon and icon:IsA("TextLabel") then icon.Text = desc.Icon or "🏎️" end
		if name and name:IsA("TextLabel") then name.Text = desc.Name or kartId end
		if rarity and rarity:IsA("TextLabel") then
			rarity.Text = desc.Rarity or "Common"
			rarity.TextColor3 = RARITY_COLOR[desc.Rarity] or RARITY_COLOR.Common
		end
		tile.Activated:Connect(function()
			fireEquip("KartEquipRequest", kartId)
			highlightKart(kartId) -- optimistic; OnChange re-asserts on confirm
		end)
		tile.Parent = grid
		kartTiles[kartId] = { button = tile, stroke = tile:FindFirstChildOfClass("UIStroke") }
	end
	highlightKart(DataController:Get("EquippedKart"))
end

-- ── loadout slots ─────────────────────────────────────────────────────────────
local function paintSlot(i: number, abilityId: string?)
	local btn = slotButtons[i]
	if not btn then return end
	btn:SetAttribute("AbilityId", (abilityId and abilityId ~= "") and abilityId or nil)
	local key = btn:FindFirstChild("Key")
	local icon = btn:FindFirstChild("Icon")
	local name = btn:FindFirstChild("Name")
	if key and key:IsA("TextLabel") then key.Text = AbilitySlotConfig.LABELS[i] or tostring(i) end
	local cfg = abilityId and abilityId ~= "" and AbilityConfigs.get(abilityId) or nil
	if icon and icon:IsA("TextLabel") then icon.Text = cfg and (cfg.Icon or "✦") or "—" end
	if name and name:IsA("TextLabel") then
		name.Text = cfg and (cfg.Name or abilityId) or "Empty"
		name.TextColor3 = cfg and TEXT or SUBTEXT
	end
end

local function updateFocusRing()
	for i, btn in slotButtons do
		local s = btn:FindFirstChildOfClass("UIStroke")
		if s then
			s.Color = if i == focusedSlot then GOLD else STROKE
			s.Thickness = if i == focusedSlot then 3 else 1
		end
	end
end

local function refreshAbilityHighlights()
	local eq = equippedAbilities()
	local inLoadout: { [string]: boolean } = {}
	for _, id in eq do if id ~= "" then inLoadout[id] = true end end
	for id, entry in abilityChips do
		if entry.stroke then
			entry.stroke.Color = if inLoadout[id] then EQUIPPED else STROKE
			entry.stroke.Thickness = if inLoadout[id] then 2 else 1
		end
	end
end

local function refreshSlots()
	local eq = equippedAbilities()
	for i = 1, #slotButtons do
		paintSlot(i, eq[i])
	end
	refreshAbilityHighlights()
end

local function focusSlot(i: number)
	focusedSlot = math.clamp(i, 1, SLOT_COUNT)
	updateFocusRing()
end

local function buildSlots()
	local row, tmpl = slotRow, slotTemplate
	if not (row and tmpl) then return end
	for _, c in row:GetChildren() do
		if c:IsA("GuiObject") then c:Destroy() end
	end
	slotButtons = {}
	for i = 1, SLOT_COUNT do
		local btn = tmpl:Clone()
		btn.Name = "Slot" .. i
		btn.LayoutOrder = i
		btn.Visible = true
		btn.Activated:Connect(function()
			focusSlot(i)
		end)
		btn.Parent = row
		slotButtons[i] = btn
	end
	refreshSlots()
	updateFocusRing()
end

-- ── ability grid (full active roster) ───────────────────────────────────────
local function assignAbility(abilityId: string)
	fireEquip("AbilityEquipRequest", abilityId, focusedSlot)
	-- Optimistic; the EquippedAbilities OnChange re-asserts on confirm.
	paintSlot(focusedSlot, abilityId)
	refreshAbilityHighlights()
end

local function buildAbilityGrid()
	local grid, tmpl = abilGrid, abilityTemplate
	if not (grid and tmpl) then return end
	for _, c in grid:GetChildren() do
		if c:IsA("GuiObject") then c:Destroy() end
	end
	abilityChips = {}
	for i, id in AbilityConfigs.playerIds() do
		local cfg = AbilityConfigs.get(id)
		if not cfg then continue end
		local chip = tmpl:Clone()
		chip.Name = "Chip_" .. id
		chip.LayoutOrder = i
		chip.Visible = true
		local icon, name = chip:FindFirstChild("Icon"), chip:FindFirstChild("Name")
		if icon and icon:IsA("TextLabel") then icon.Text = cfg.Icon or "✦" end
		if name and name:IsA("TextLabel") then name.Text = cfg.Name or id end
		chip.Activated:Connect(function()
			assignAbility(id)
		end)
		chip.Parent = grid
		abilityChips[id] = { button = chip, stroke = chip:FindFirstChildOfClass("UIStroke") }
	end
	refreshAbilityHighlights()
end

-- ── authored-GUI resolution ─────────────────────────────────────────────────
local function resolveAuthoredUI(): boolean
	local pg = player:WaitForChild("PlayerGui")
	local gui = pg:WaitForChild("SelectionUI", 10)
	if not (gui and gui:IsA("ScreenGui")) then return false end
	local panel = gui:FindFirstChild("Panel")
	local header = panel and panel:FindFirstChild("Header")
	local templates = panel and panel:FindFirstChild("Templates")
	if not (panel and header and templates) then return false end
	local timer = header:FindFirstChild("Timer")
	local kg = panel:FindFirstChild("KartGrid")
	local sr = panel:FindFirstChild("SlotRow")
	local ag = panel:FindFirstChild("AbilityGrid")
	local tt = templates:FindFirstChild("TileTemplate")
	local st = templates:FindFirstChild("SlotTemplate")
	local at = templates:FindFirstChild("AbilityTemplate")
	if not (timer and kg and sr and ag and tt and st and at) then return false end
	gui.Enabled = false
	screenGui, timerLabel, kartGrid, slotRow, abilGrid = gui, timer, kg, sr, ag
	tileTemplate, slotTemplate, abilityTemplate = tt, st, at
	return true
end

-- ── procedural fallback (mirrors the authored contract) ──────────────────────
local function corner(p, r) local c = Instance.new("UICorner"); c.CornerRadius = UDim.new(0, r); c.Parent = p end
local function uiStroke(p) local s = Instance.new("UIStroke"); s.Color = STROKE; s.Thickness = 1; s.Parent = p end
local function lbl(name, text, size, color, font)
	local l = Instance.new("TextLabel")
	l.Name = name; l.BackgroundTransparency = 1; l.Text = text; l.TextSize = size
	l.TextColor3 = color; l.Font = font or Enum.Font.GothamBold; return l
end

local function buildProceduralUI()
	local pg = player:WaitForChild("PlayerGui")
	local gui = Instance.new("ScreenGui")
	gui.Name = "SelectionUI"; gui.ResetOnSpawn = false; gui.IgnoreGuiInset = true
	gui.DisplayOrder = 40; gui.Enabled = false; gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	local panel = Instance.new("Frame")
	panel.Name = "Panel"; panel.AnchorPoint = Vector2.new(1, 0.5)
	panel.Position = UDim2.new(1, -24, 0.5, 0); panel.Size = UDim2.fromOffset(400, 632)
	panel.BackgroundColor3 = Color3.fromRGB(15, 17, 23); panel.BorderSizePixel = 0; panel.Parent = gui
	corner(panel, 18); uiStroke(panel)
	local p = Instance.new("UIPadding")
	p.PaddingTop = UDim.new(0,16); p.PaddingBottom = UDim.new(0,16)
	p.PaddingLeft = UDim.new(0,16); p.PaddingRight = UDim.new(0,16); p.Parent = panel
	local list = Instance.new("UIListLayout")
	list.FillDirection = Enum.FillDirection.Vertical; list.Padding = UDim.new(0,10)
	list.SortOrder = Enum.SortOrder.LayoutOrder; list.Parent = panel

	local header = Instance.new("Frame")
	header.Name = "Header"; header.BackgroundTransparency = 1
	header.Size = UDim2.new(1,0,0,30); header.LayoutOrder = 1; header.Parent = panel
	local title = lbl("Title", "PICK YOUR RIDE", 21, TEXT, Enum.Font.GothamBlack)
	title.Size = UDim2.new(1,-70,1,0); title.TextXAlignment = Enum.TextXAlignment.Left; title.Parent = header
	local timer = lbl("Timer", "", 22, GOLD, Enum.Font.GothamBlack)
	timer.AnchorPoint = Vector2.new(1,0); timer.Position = UDim2.new(1,0,0,0)
	timer.Size = UDim2.fromOffset(64,30); timer.TextXAlignment = Enum.TextXAlignment.Right; timer.Parent = header

	local function sh(name, text, order)
		local h = lbl(name, text, 13, SUBTEXT, Enum.Font.GothamBold)
		h.Size = UDim2.new(1,0,0,16); h.TextXAlignment = Enum.TextXAlignment.Left; h.LayoutOrder = order; h.Parent = panel
	end
	local function grid(name, h, cell, order)
		local sf = Instance.new("ScrollingFrame")
		sf.Name = name; sf.BackgroundTransparency = 1; sf.BorderSizePixel = 0
		sf.Size = UDim2.new(1,0,0,h); sf.LayoutOrder = order
		sf.ScrollingDirection = Enum.ScrollingDirection.Y; sf.AutomaticCanvasSize = Enum.AutomaticSize.Y
		sf.CanvasSize = UDim2.new(); sf.ScrollBarThickness = 5; sf.Parent = panel
		local g = Instance.new("UIGridLayout")
		g.CellSize = cell; g.CellPadding = UDim2.fromOffset(8,8); g.SortOrder = Enum.SortOrder.LayoutOrder; g.Parent = sf
		return sf
	end

	sh("KartHeader", "KART", 2)
	local kg = grid("KartGrid", 196, UDim2.fromOffset(84,92), 3)
	sh("LoadoutHeader", "LOADOUT  ·  tap a slot, then an ability", 4)
	local sr = Instance.new("Frame")
	sr.Name = "SlotRow"; sr.BackgroundTransparency = 1; sr.Size = UDim2.new(1,0,0,84); sr.LayoutOrder = 5; sr.Parent = panel
	local srl = Instance.new("UIListLayout")
	srl.FillDirection = Enum.FillDirection.Horizontal; srl.Padding = UDim.new(0,10); srl.SortOrder = Enum.SortOrder.LayoutOrder
	srl.HorizontalAlignment = Enum.HorizontalAlignment.Center; srl.VerticalAlignment = Enum.VerticalAlignment.Center; srl.Parent = sr
	sh("AbilityHeader", "ABILITIES", 6)
	local ag = grid("AbilityGrid", 180, UDim2.fromOffset(84,72), 7)

	local templates = Instance.new("Folder"); templates.Name = "Templates"; templates.Parent = panel

	local tile = Instance.new("ImageButton")
	tile.Name = "TileTemplate"; tile.Visible = false; tile.BackgroundColor3 = CARD_BG
	tile.AutoButtonColor = true; tile.BorderSizePixel = 0; tile.Parent = templates
	corner(tile, 10); uiStroke(tile)
	local ti = lbl("Icon","🏎️",34,TEXT); ti.Position=UDim2.new(0,0,0,8); ti.Size=UDim2.new(1,0,0,42); ti.TextXAlignment=Enum.TextXAlignment.Center; ti.Parent=tile
	local tn = lbl("Name","Name",13,TEXT); tn.Position=UDim2.new(0,4,0,50); tn.Size=UDim2.new(1,-8,0,18); tn.TextXAlignment=Enum.TextXAlignment.Center; tn.TextTruncate=Enum.TextTruncate.AtEnd; tn.Parent=tile
	local tr = lbl("Rarity","Common",11,SUBTEXT,Enum.Font.GothamMedium); tr.Position=UDim2.new(0,4,0,70); tr.Size=UDim2.new(1,-8,0,16); tr.TextXAlignment=Enum.TextXAlignment.Center; tr.Parent=tile

	local slot = Instance.new("TextButton")
	slot.Name = "SlotTemplate"; slot.Visible = false; slot.Text = ""; slot.BackgroundColor3 = CARD_BG2
	slot.AutoButtonColor = true; slot.BorderSizePixel = 0; slot.Size = UDim2.fromOffset(116,80); slot.Parent = templates
	corner(slot, 10); uiStroke(slot)
	local sk = lbl("Key","Q",12,GOLD,Enum.Font.GothamBlack); sk.Position=UDim2.new(0,8,0,4); sk.Size=UDim2.fromOffset(24,16); sk.TextXAlignment=Enum.TextXAlignment.Left; sk.Parent=slot
	local si = lbl("Icon","—",26,TEXT); si.Position=UDim2.new(0,0,0,18); si.Size=UDim2.new(1,0,0,32); si.TextXAlignment=Enum.TextXAlignment.Center; si.Parent=slot
	local sn = lbl("Name","Empty",12,SUBTEXT,Enum.Font.GothamMedium); sn.Position=UDim2.new(0,4,0,52); sn.Size=UDim2.new(1,-8,0,18); sn.TextXAlignment=Enum.TextXAlignment.Center; sn.TextTruncate=Enum.TextTruncate.AtEnd; sn.Parent=slot

	local chip = Instance.new("TextButton")
	chip.Name = "AbilityTemplate"; chip.Visible = false; chip.Text = ""; chip.BackgroundColor3 = CARD_BG
	chip.AutoButtonColor = true; chip.BorderSizePixel = 0; chip.Parent = templates
	corner(chip, 10); uiStroke(chip)
	local ci = lbl("Icon","✦",26,TEXT); ci.Position=UDim2.new(0,0,0,8); ci.Size=UDim2.new(1,0,0,32); ci.TextXAlignment=Enum.TextXAlignment.Center; ci.Parent=chip
	local cn = lbl("Name","Name",11,SUBTEXT,Enum.Font.GothamMedium); cn.Position=UDim2.new(0,2,0,42); cn.Size=UDim2.new(1,-4,0,24); cn.TextXAlignment=Enum.TextXAlignment.Center; cn.TextWrapped=true; cn.Parent=chip

	gui.Parent = pg
	screenGui, timerLabel, kartGrid, slotRow, abilGrid = gui, timer, kg, sr, ag
	tileTemplate, slotTemplate, abilityTemplate = tile, slot, chip
end

-- ── open / close ──────────────────────────────────────────────────────────────
local function open(duration: number?)
	if not screenGui then return end
	isOpen = true
	endsAt = if type(duration) == "number" then os.clock() + duration else nil
	focusedSlot = 1
	buildKartTiles()
	buildSlots()
	buildAbilityGrid()
	if timerLabel then
		timerLabel.Text = if endsAt then tostring(math.ceil(duration or 0)) .. "s" else ""
	end
	screenGui.Enabled = true
end

local function close()
	isOpen = false
	endsAt = nil
	if screenGui then screenGui.Enabled = false end
end

local function onRoundPhase(payload: any)
	if type(payload) ~= "table" then return end
	if payload.phase == Enums.Phase.Selection then
		open(payload.duration)
	elseif isOpen then
		close()
	end
end

function SelectionController:Init()
	if not resolveAuthoredUI() then
		warn("[SelectionController] StarterGui.SelectionUI missing/incomplete; using code-built fallback")
		buildProceduralUI()
	end
end

function SelectionController:Start()
	if not screenGui then
		warn("[SelectionController] UI failed to build; selection disabled")
		return
	end

	Network.OnClientEvent("RoundPhase"):Connect(onRoundPhase)
	-- Late-join catch-up: ask the server to replay the current phase (answered on
	-- RoundPhase), so a player who joins mid-Selection still gets the picker.
	pcall(function()
		Network:FireServer("RoundPhaseSyncRequest")
	end)

	-- Converge optimistic UI to the persisted truth when the server confirms an equip.
	-- OnChange requires the replica to exist, so defer the hookups until data is ready
	-- (DataController errors if OnChange is called before then).
	DataController:OnReady(function()
		DataController:OnChange("EquippedKart", function(newId)
			if isOpen then highlightKart(newId) end
		end)
		DataController:OnChange("EquippedAbilities", function()
			if isOpen then refreshSlots() end
		end)
	end)

	-- Countdown tick.
	task.spawn(function()
		while true do
			task.wait(0.25)
			if isOpen and endsAt and timerLabel then
				local remaining = math.max(0, math.floor(endsAt - os.clock() + 0.5))
				timerLabel.Text = remaining .. "s"
			end
		end
	end)
end

return SelectionController
