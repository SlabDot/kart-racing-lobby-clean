--@title: AbilityLoadoutPanel
--[[@description:
	The ABILITIES half of the Garage (toggled by KartShowcaseController's KARTS/ABILITIES tabs). A
	preview-only codex: a detail panel describing the selected ability (icon, name, full
	description, cooldown, shape) and a rail of the WHOLE roster — owned abilities preview their REAL
	effect on the kart on the focused stand; locked ones show greyed with a 🔒 and a BUY button, and
	never reveal their effect until bought. Abilities are NOT equipped here — that happens in-match
	(the Selection phase); the lobby only lets you browse/preview/buy.

	Driven by KartShowcaseController: show(getKart) / hide() / setMode(abilities) / onKartChanged().
	getKart returns the focused kart (dependency-injected — no circular require).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local AbilityConfigs = require(Shared.Abilities)
local Network = require(Shared.Network)
local Format = require(Shared.Format)
local RarityConfig = require(Config.RarityConfig)
local AbilitySkinConfig = require(Config.AbilitySkinConfig)
local AbilityShopConfig = require(Config.AbilityShopConfig)
local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local AbilityPreviews = require(Controllers:WaitForChild("Shared"):WaitForChild("AbilityPreviews"))
local IconBadge = require(Controllers:WaitForChild("Shared"):WaitForChild("IconBadge"))
local AbilityIcon = require(Controllers:WaitForChild("Shared"):WaitForChild("AbilityIcon"))

local AbilityLoadoutPanel = {}

local player = Players.LocalPlayer

local INK = Color3.fromRGB(14, 16, 24)
local INK2 = Color3.fromRGB(26, 30, 44)
local SEL = Color3.fromRGB(46, 58, 84)
local LINE = Color3.fromRGB(70, 80, 112)
local TEXT = Color3.fromRGB(236, 240, 250)
local SUBTLE = Color3.fromRGB(150, 158, 180)
local BLUE = Color3.fromRGB(90, 150, 250)
local GREEN = Color3.fromRGB(95, 210, 120)
local GOLD = Color3.fromRGB(245, 205, 90)
local SHAPE_COLOR = {
	self = Color3.fromRGB(100, 200, 130),
	trap = Color3.fromRGB(230, 170, 70),
	aoe = Color3.fromRGB(220, 110, 110),
	nearest = Color3.fromRGB(150, 130, 240),
}
local SHAPE_LABEL = { self = "SELF", trap = "TRAP", aoe = "AREA", nearest = "TARGET" }

local UI_TWEEN = TweenInfo.new(0.22, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

local roster: { string } = {}
local getKart: (() -> Model?)? = nil
local setOffset: ((CFrame) -> ())? = nil -- garage applies this to the spinning kart (lets a preview hop)
local holdFacing: ((number, number?) -> ())? = nil -- garage freezes the spin + faces the camera for a preview
local setCam: ((CFrame?, number?) -> ())? = nil -- garage applies a camera dolly/shake/lens for a preview
local shown = false
local selectedId: string? = nil
local subMode: "detail" | "skins" = "detail"

local screen: ScreenGui
local card: Frame
local cards: { [string]: TextButton } = {}
local grid: ScrollingFrame
local dIcon: TextLabel
local dName: TextLabel
local dDesc: TextLabel
local dCooldown: TextLabel
local dShape: TextLabel
local previewBtn: TextButton
local buyBtn: TextButton
local note: TextLabel
local skinsStrip: ScrollingFrame -- bottom bar: ability skin picker (shown in SKINS mode, vs the grid)
local modeAbility: TextButton -- left-edge ABILITY / SKINS rail
local modeSkins: TextButton
local railFrame: Frame -- the left rail itself (hidden on the KARTS tab)
local detailPanel: Frame -- right info panel; slides off-screen during a cinematic preview
local railBar: Frame -- bottom ability rail; slides off during a cinematic preview
local cineFn: ((boolean) -> ())? = nil -- garage hides its own chrome (top bar / arrows) during a preview
local cineToken = 0 -- cancels a pending "restore chrome" when a newer preview supersedes it

-- DATA ----------------------------------------------------------------------

local function ownedSet(): { [string]: boolean }
	local set = {}
	local owned = DataController:Get("OwnedAbilities")
	if type(owned) == "table" then
		for _, id in owned do
			set[id] = true
		end
	end
	return set
end
-- Rebuilt off ownership rather than fixed at Init: an admin-gifted ability belongs to no catalogue, so
-- the rail only learns about it when the profile says it is owned.
local function rebuildRoster()
	local ids = AbilityConfigs.visibleIds(DataController:Get("OwnedAbilities"))
	table.clear(roster)
	table.move(ids, 1, #ids, 1, roster)
end

-- The unlocked abilities, in the master roster order. The lobby codex only ever shows these —
-- equipping happens in-match (the Selection phase), not here.
local function ownedRoster(): { string }
	local set = ownedSet()
	local out = {}
	for _, id in roster do
		if set[id] then
			table.insert(out, id)
		end
	end
	return out
end

-- Ability SKINS (cosmetic) — owned globally, equipped per ability. Mirrors the kart-skin helpers.
-- Owned entries are the bare skin id or the legacy "<AbilityId>:<SkinId>" format; both count.
local function ownsAbilitySkin(skinId: string): boolean
	local owned = DataController:Get("OwnedAbilitySkins")
	if type(owned) == "table" then
		for _, k in owned do
			if k == skinId or (type(k) == "string" and k:match(":" .. skinId .. "$")) then
				return true
			end
		end
	end
	return false
end
local function equippedAbilitySkinOf(abilityId: string): string
	local map = DataController:Get("EquippedAbilitySkins")
	if type(map) == "table" and type(map[abilityId]) == "string" then
		return map[abilityId]
	end
	return "Default"
end

-- UI HELPERS ----------------------------------------------------------------

local function corner(inst: Instance, r: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, r)
	c.Parent = inst
end
local function stroke(inst: Instance, color: Color3, thickness: number, transparency: number?)
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness
	s.Transparency = transparency or 0
	s.Parent = inst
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
local function button(parent: Instance, text: string, size: UDim2, pos: UDim2, bg: Color3, onClick: () -> ()): TextButton
	local b = Instance.new("TextButton")
	b.Size = size
	b.Position = pos
	b.BackgroundColor3 = bg
	b.Text = text
	b.TextScaled = true
	b.Font = Enum.Font.GothamBlack
	b.TextColor3 = INK
	b.AutoButtonColor = false
	corner(b, 10)
	local p = Instance.new("UIPadding")
	p.PaddingTop = UDim.new(0, 6)
	p.PaddingBottom = UDim.new(0, 6)
	p.Parent = b
	b.Parent = parent
	UIAnim.bindButton(b)
	b.Activated:Connect(onClick)
	return b
end

-- PREVIEW -------------------------------------------------------------------
-- Delegated to the AbilityPreviews framework (per-ability registry + PreviewKit primitives).

local CINE_TWEEN = TweenInfo.new(0.35, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
-- Home + off-screen poses for the three panel pieces cleared during a cinematic preview.
local DETAIL_HOME, DETAIL_AWAY = UDim2.fromScale(0.985, 0.44), UDim2.fromScale(1.55, 0.44)
local RAILBAR_HOME, RAILBAR_AWAY = UDim2.fromScale(0.39, 0.985), UDim2.fromScale(0.39, 1.35)
local RAILFRAME_HOME, RAILFRAME_AWAY = UDim2.fromScale(0.03, 0.5), UDim2.fromScale(-0.35, 0.5)

local function slideChrome(hidden: boolean)
	if detailPanel then
		UIAnim.tween(detailPanel, CINE_TWEEN, { Position = if hidden then DETAIL_AWAY else DETAIL_HOME })
	end
	if railBar then
		UIAnim.tween(railBar, CINE_TWEEN, { Position = if hidden then RAILBAR_AWAY else RAILBAR_HOME })
	end
	if railFrame then
		UIAnim.tween(railFrame, CINE_TWEEN, { Position = if hidden then RAILFRAME_AWAY else RAILFRAME_HOME })
	end
	if cineFn then
		cineFn(hidden) -- the garage fades its top bar / ‹ › arrows / dots
	end
end

-- Snap the panel pieces + garage chrome back to rest immediately (on hide/close, or before a rebuild)
-- and cancel any pending restore so a reopen never starts with a panel stuck off-screen.
local function resetChrome()
	cineToken += 1
	if detailPanel then detailPanel.Position = DETAIL_HOME end
	if railBar then railBar.Position = RAILBAR_HOME end
	if railFrame then railFrame.Position = RAILFRAME_HOME end
	if cineFn then cineFn(false) end
end

local function previewAbility(id: string, cinematic: boolean?)
	local kart = getKart and getKart()
	if not kart then
		return
	end
	local desc = AbilityConfigs.get(id)
	AbilityPreviews.play(id, kart, {
		color = (desc and SHAPE_COLOR[desc.Shape or "self"]) or BLUE,
		shape = desc and desc.Shape,
		setOffset = setOffset,
		hold = holdFacing, -- a preview can freeze the turntable + face the camera
		cam = setCam, -- a preview can dolly/shake the camera + flex the lens
		preview = desc and (desc :: any).Preview, -- co-located per-ability preview, if defined
	})
	-- Only the explicit PREVIEW button goes cinematic; card-tap auto-previews stay put so browsing
	-- doesn't fling the panel around on every tap.
	if cinematic then
		cineToken += 1
		local token = cineToken
		slideChrome(true)
		-- With the skin: a skin can change the clip length, and holding the BASE length slides the
		-- chrome back mid-flight (the showcase already resolves it this way).
		task.delay(AbilityPreviews.duration(id, AbilityPreviews.skinOf(kart, id)), function()
			if token == cineToken then
				slideChrome(false)
			end
		end)
	end
end

-- CARDS ---------------------------------------------------------------------

local function styleCard(cell: TextButton, id: string)
	local isSel = id == selectedId
	cell.BackgroundColor3 = if isSel then SEL else INK2
	local s = cell:FindFirstChildOfClass("UIStroke")
	if s then
		s.Color = if isSel then BLUE else Color3.fromRGB(54, 60, 84)
		s.Thickness = if isSel then 3 else 1
	end
end

-- ACTIONS -------------------------------------------------------------------

local function updateAction()
	local id = selectedId
	local owned = id ~= nil and ownedSet()[id] == true
	local infoMode = subMode ~= "skins"
	if previewBtn then
		previewBtn.Visible = infoMode and id ~= nil and owned
	end
	if buyBtn then
		buyBtn.Visible = infoMode and id ~= nil and not owned
		if id and not owned then
			local price = AbilityShopConfig.Prices[id] or AbilityShopConfig.DefaultPrice
			buyBtn.Text = `🔒 BUY · {Format.comma(price)} ⚡`
		end
	end
	if note then
		note.Text = if owned then "Equip abilities in the match" else "Locked. Buy to preview & equip"
	end
end

-- SKINS SUB-TAB -------------------------------------------------------------
-- A cosmetic skin cell for the selected ability. Owned → tap to equip (fires AbilitySkinEquipRequest
-- + replays the preview); locked → padlock (granted via crate/premium, not bought here). "Default" =
-- the ability's own VFX.
local function makeSkinCell(order: number, abilityId: string, skinId: string, skinName: string, rarity: string)
	local isDefault = skinId == "Default"
	local owned = isDefault or ownsAbilitySkin(skinId)
	local equipped = equippedAbilitySkinOf(abilityId) == skinId
	local accent = if isDefault then Color3.fromRGB(150, 152, 162) else RarityConfig.color(rarity)

	local cell = Instance.new("Frame")
	cell.Size = UDim2.fromOffset(112, 56)
	cell.BackgroundColor3 = INK2
	cell.LayoutOrder = order
	corner(cell, 12)
	stroke(cell, if equipped then GREEN else accent, if equipped then 3 else 1.5, 0)
	cell.Parent = skinsStrip

	local nameL = label(cell, skinName, UDim2.fromScale(0.9, 0.4), UDim2.fromScale(0.5, 0.42), Enum.Font.GothamBold, if owned then TEXT else SUBTLE)
	nameL.AnchorPoint = Vector2.new(0.5, 0.5)
	nameL.TextXAlignment = Enum.TextXAlignment.Center

	if not owned then
		local tag = label(cell, "🔒", UDim2.fromScale(0.3, 0.32), UDim2.fromScale(0.5, 0.76), Enum.Font.GothamBold, Color3.fromRGB(210, 214, 230))
		tag.AnchorPoint = Vector2.new(0.5, 0.5)
		tag.ZIndex = 2
	elseif equipped then
		local check = label(cell, "✓", UDim2.fromScale(0.22, 0.32), UDim2.fromScale(0.5, 0.76), Enum.Font.GothamBlack, GREEN)
		check.AnchorPoint = Vector2.new(0.5, 0.5)
		check.ZIndex = 2
	end

	local hit = Instance.new("TextButton")
	hit.Size = UDim2.fromScale(1, 1)
	hit.BackgroundTransparency = 1
	hit.Text = ""
	hit.ZIndex = 3
	hit.Parent = cell
	UIAnim.bindButton(hit)
	hit.Activated:Connect(function()
		if not owned then
			return -- locked skins are granted (crate/premium), not equipped from here
		end
		Network:FireServer("AbilitySkinEquipRequest", abilityId, skinId)
		previewAbility(abilityId) -- replay the effect so the swapped VFX shows on the stand
	end)
end

local function renderSkins()
	if not skinsStrip then
		return
	end
	for _, c in skinsStrip:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
	if not selectedId then
		return
	end
	local skins = AbilitySkinConfig.skinsFor(selectedId)
	makeSkinCell(0, selectedId, "Default", "Default", "Common")
	for i, s in skins do
		makeSkinCell(i, selectedId, s.Id, s.Name, s.Rarity)
	end
end

local function styleMode(b: TextButton?, active: boolean)
	if not b then
		return
	end
	b.BackgroundColor3 = if active then BLUE else INK2
	b.BackgroundTransparency = if active then 0.1 else 1
	b.TextColor3 = if active then INK else SUBTLE
end

local function applySubMode()
	local skins = subMode == "skins"
	-- panel stays info-only; the bottom bar swaps between the ability grid and the skins picker
	if grid then
		grid.Visible = not skins
	end
	if skinsStrip then
		skinsStrip.Visible = skins
	end
	styleMode(modeAbility, not skins)
	styleMode(modeSkins, skins)
	updateAction()
	if skins then
		renderSkins()
	end
end

local function fillDetail(id: string)
	local desc = AbilityConfigs.get(id)
	if not desc then
		return
	end
	local glyph, glyphColor = AbilityIcon.glyph(id)
	IconBadge.apply(dIcon, AbilityIcon.image(id), glyph)
	dIcon.TextColor3 = glyphColor or TEXT
	dName.Text = AbilityIcon.name(id) or desc.Name or id
	dDesc.Text = desc.Description or "No description."
	dCooldown.Text = `⏱ {math.floor(desc.Cooldown or 0)}s`
	local shape = desc.Shape or "self"
	dShape.Text = SHAPE_LABEL[shape] or string.upper(shape)
	dShape.BackgroundColor3 = SHAPE_COLOR[shape] or SUBTLE
end

local function select(id: string, skipPreview: boolean?)
	local old = selectedId
	selectedId = id
	if old and old ~= id and cards[old] then
		styleCard(cards[old], old)
	end
	if cards[id] then
		styleCard(cards[id], id)
	end
	fillDetail(id)
	updateAction()
	if subMode == "skins" then
		renderSkins()
	end
	-- No auto-play: selecting a card only shows its info. Previewing is an explicit PREVIEW-button
	-- action (which also goes cinematic + clears the HUD). `skipPreview` is now always effectively true.
end

-- GRID ----------------------------------------------------------------------

-- One square icon tab in the bottom rail (the name/desc show in the right detail panel).
local function makeCard(order: number, id: string)
	local desc = AbilityConfigs.get(id)
	if not desc then
		return
	end
	local owned = ownedSet()[id] == true
	local cell = Instance.new("TextButton")
	cell.AutoButtonColor = false
	cell.Text = ""
	cell.LayoutOrder = order
	cell.Size = UDim2.fromOffset(70, 70)
	corner(cell, 14)
	stroke(cell, LINE, 1)
	cell.Parent = grid
	UIAnim.bindButton(cell)
	local glyph, glyphColor = AbilityIcon.glyph(id)
	local icon = label(cell, glyph, UDim2.fromScale(1, 0.78), UDim2.fromScale(0, 0.11), Enum.Font.GothamBlack, glyphColor or TEXT)
	IconBadge.apply(icon, AbilityIcon.image(id), glyph)
	if not owned then
		icon.TextTransparency = 0.55 -- greyed so locked abilities read as unavailable
		local iconImg = icon:FindFirstChild("IconImage") :: ImageLabel?
		if iconImg then iconImg.ImageTransparency = 0.55 end
		local lock = label(cell, "🔒", UDim2.fromScale(0.44, 0.44), UDim2.fromScale(0.52, 0.5), Enum.Font.GothamBold, Color3.fromRGB(222, 226, 240))
		lock.ZIndex = 3
	end
	cards[id] = cell
	styleCard(cell, id)
	cell.Activated:Connect(function()
		select(id)
	end)
end

-- The whole roster appears (locked ones greyed + 🔒 via makeCard); equipping is done in-match, not here.
local function renderGrid()
	local pos = grid.CanvasPosition
	for _, c in grid:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
	table.clear(cards)
	for i, id in roster do
		makeCard(i, id)
	end
	grid.CanvasPosition = pos
end

local function refresh()
	if not shown or not card.Visible then
		return
	end
	renderGrid()
	updateAction()
	applySubMode()
end
AbilityLoadoutPanel._refresh = refresh

-- BUILD ---------------------------------------------------------------------

local function build()
	screen = Instance.new("ScreenGui")
	screen.Name = "AbilityLoadout"
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = true
	screen.DisplayOrder = 9
	screen.Enabled = false
	screen.Parent = player:WaitForChild("PlayerGui")

	-- Transparent root (toggled by setMode). Plain Frames don't sink input, so the kart-cycle
	-- arrows / tabs on the KartShowcase HUD behind stay clickable through the empty areas.
	card = Instance.new("Frame")
	card.Size = UDim2.fromScale(1, 1)
	card.BackgroundTransparency = 1
	card.Visible = false
	card.Parent = screen

	-- ── RIGHT: detail panel ──────────────────────────────────────────────
	local detail = Instance.new("Frame")
	detailPanel = detail
	detail.AnchorPoint = Vector2.new(1, 0.5)
	detail.Size = UDim2.fromScale(0.27, 0.66)
	detail.Position = UDim2.fromScale(0.985, 0.44)
	detail.BackgroundColor3 = INK
	detail.BackgroundTransparency = 0.06
	corner(detail, 18)
	stroke(detail, LINE, 1.5, 0.12)
	detail.Parent = card
	local dpad = Instance.new("UIPadding")
	dpad.PaddingLeft = UDim.new(0, 20)
	dpad.PaddingRight = UDim.new(0, 20)
	dpad.PaddingTop = UDim.new(0, 18)
	dpad.PaddingBottom = UDim.new(0, 18)
	dpad.Parent = detail

	-- header: icon chip + name
	local iconChip = Instance.new("Frame")
	iconChip.AnchorPoint = Vector2.new(0.5, 0)
	iconChip.Position = UDim2.fromScale(0.5, 0)
	iconChip.Size = UDim2.fromOffset(78, 78)
	iconChip.BackgroundColor3 = INK2
	corner(iconChip, 16)
	stroke(iconChip, LINE, 1)
	iconChip.Parent = detail
	dIcon = label(iconChip, "❓", UDim2.fromScale(0.78, 0.78), UDim2.fromScale(0.11, 0.11), Enum.Font.GothamBlack, TEXT)

	dName = label(detail, "Select an ability", UDim2.fromScale(1, 0.1), UDim2.fromScale(0, 0.2), Enum.Font.GothamBlack, TEXT)
	dName.TextScaled = false
	dName.TextSize = 24
	dName.TextWrapped = true

	-- badge pills (shape + cooldown), centered
	local badges = Instance.new("Frame")
	badges.Size = UDim2.fromScale(1, 0.07)
	badges.Position = UDim2.fromScale(0, 0.31)
	badges.BackgroundTransparency = 1
	badges.Parent = detail
	local bl = Instance.new("UIListLayout")
	bl.FillDirection = Enum.FillDirection.Horizontal
	bl.HorizontalAlignment = Enum.HorizontalAlignment.Center
	bl.VerticalAlignment = Enum.VerticalAlignment.Center
	bl.Padding = UDim.new(0, 8)
	bl.Parent = badges
	local function pill(bg: Color3, fg: Color3): TextLabel
		local l = Instance.new("TextLabel")
		l.AutomaticSize = Enum.AutomaticSize.X
		l.Size = UDim2.fromScale(0, 1)
		l.BackgroundColor3 = bg
		l.BackgroundTransparency = 0.1
		l.TextColor3 = fg
		l.TextScaled = false
		l.TextSize = 13
		l.Font = Enum.Font.GothamBold
		l.Text = ""
		corner(l, 9)
		local p = Instance.new("UIPadding")
		p.PaddingLeft = UDim.new(0, 11)
		p.PaddingRight = UDim.new(0, 11)
		p.Parent = l
		l.Parent = badges
		return l
	end
	dShape = pill(SUBTLE, INK)
	dCooldown = pill(INK2, SUBTLE)

	local div = Instance.new("Frame")
	div.Size = UDim2.new(1, 0, 0, 1)
	div.Position = UDim2.fromScale(0, 0.41)
	div.BackgroundColor3 = LINE
	div.BackgroundTransparency = 0.4
	div.BorderSizePixel = 0
	div.Parent = detail

	-- description card
	local descCard = Instance.new("Frame")
	descCard.Size = UDim2.fromScale(1, 0.25)
	descCard.Position = UDim2.fromScale(0, 0.44)
	descCard.BackgroundColor3 = INK2
	descCard.BackgroundTransparency = 0.4
	corner(descCard, 12)
	descCard.Parent = detail
	local dcpad = Instance.new("UIPadding")
	dcpad.PaddingLeft = UDim.new(0, 13)
	dcpad.PaddingRight = UDim.new(0, 13)
	dcpad.PaddingTop = UDim.new(0, 11)
	dcpad.PaddingBottom = UDim.new(0, 11)
	dcpad.Parent = descCard
	dDesc = label(descCard, "Browse the rail below. Tap any ability to see it fire on the kart on the stand.", UDim2.fromScale(1, 1), UDim2.fromScale(0, 0), Enum.Font.GothamMedium, Color3.fromRGB(212, 218, 234))
	dDesc.TextXAlignment = Enum.TextXAlignment.Left
	dDesc.TextYAlignment = Enum.TextYAlignment.Top
	dDesc.TextWrapped = true
	dDesc.TextScaled = false
	dDesc.TextSize = 15

	-- Lobby is preview-only: a note that equipping happens in the match, then a full-width PREVIEW.
	-- A LOCKED ability swaps the note + shows BUY instead (updateAction toggles by ownership).
	note = label(detail, "Equip abilities in the match", UDim2.fromScale(1, 0.05), UDim2.fromScale(0, 0.74), Enum.Font.GothamMedium, SUBTLE)
	note.TextXAlignment = Enum.TextXAlignment.Center

	previewBtn = button(detail, "▶ PREVIEW", UDim2.fromScale(1, 0.12), UDim2.fromScale(0, 0.88), BLUE, function()
		if selectedId then
			previewAbility(selectedId, true) -- explicit press → clear the HUD for a clean view
		end
	end)
	previewBtn.TextColor3 = INK
	previewBtn.Visible = false

	buyBtn = button(detail, "🔒 BUY", UDim2.fromScale(1, 0.12), UDim2.fromScale(0, 0.88), GOLD, function()
		if selectedId and ownedSet()[selectedId] ~= true then
			Network:FireServer("AbilityBuyRequest", selectedId)
		end
	end)
	buyBtn.Visible = false

	-- (the ability SKINS picker + the ABILITY/SKINS mode rail are built after the bottom bar, below)

	-- ── BOTTOM: selector rail  [ ‹  icon icon …  › ] ─────────────────────
	railBar = Instance.new("Frame")
	railBar.AnchorPoint = Vector2.new(0.5, 1)
	railBar.Size = UDim2.fromScale(0.6, 0.14)
	railBar.Position = UDim2.fromScale(0.39, 0.985)
	railBar.BackgroundColor3 = INK
	railBar.BackgroundTransparency = 0.1
	corner(railBar, 16)
	stroke(railBar, LINE, 1.5, 0.15)
	railBar.Parent = card
	local rpad = Instance.new("UIPadding")
	rpad.PaddingTop = UDim.new(0, 10)
	rpad.PaddingBottom = UDim.new(0, 10)
	rpad.Parent = railBar

	grid = Instance.new("ScrollingFrame")
	grid.AnchorPoint = Vector2.new(0.5, 0.5)
	grid.Size = UDim2.new(1, -104, 1, 0)
	grid.Position = UDim2.fromScale(0.5, 0.5)
	grid.BackgroundTransparency = 1
	grid.BorderSizePixel = 0
	grid.ScrollBarThickness = 0
	grid.ScrollingDirection = Enum.ScrollingDirection.X
	grid.CanvasSize = UDim2.new()
	grid.AutomaticCanvasSize = Enum.AutomaticSize.X
	grid.Parent = railBar
	local rl = Instance.new("UIListLayout")
	rl.FillDirection = Enum.FillDirection.Horizontal
	rl.HorizontalAlignment = Enum.HorizontalAlignment.Center
	rl.VerticalAlignment = Enum.VerticalAlignment.Center
	rl.Padding = UDim.new(0, 8)
	rl.SortOrder = Enum.SortOrder.LayoutOrder
	rl.Parent = grid

	-- same bar, SKINS mode: the ability skin picker (renderSkins fills it; applySubMode toggles it vs grid)
	skinsStrip = Instance.new("ScrollingFrame")
	skinsStrip.AnchorPoint = Vector2.new(0.5, 0.5)
	skinsStrip.Size = UDim2.new(1, -104, 1, 0)
	skinsStrip.Position = UDim2.fromScale(0.5, 0.5)
	skinsStrip.BackgroundTransparency = 1
	skinsStrip.BorderSizePixel = 0
	skinsStrip.ScrollBarThickness = 0
	skinsStrip.ScrollingDirection = Enum.ScrollingDirection.X
	skinsStrip.CanvasSize = UDim2.new()
	skinsStrip.AutomaticCanvasSize = Enum.AutomaticSize.X
	skinsStrip.Visible = false
	skinsStrip.Parent = railBar
	local ssl = Instance.new("UIListLayout")
	ssl.FillDirection = Enum.FillDirection.Horizontal
	ssl.HorizontalAlignment = Enum.HorizontalAlignment.Center
	ssl.VerticalAlignment = Enum.VerticalAlignment.Center
	ssl.Padding = UDim.new(0, 10)
	ssl.SortOrder = Enum.SortOrder.LayoutOrder
	ssl.Parent = skinsStrip

	local function scrollRail(dir: number)
		local sf = if subMode == "skins" then skinsStrip else grid
		local window = sf.AbsoluteWindowSize.X
		local maxX = math.max(0, sf.AbsoluteCanvasSize.X - window)
		local target = math.clamp(sf.CanvasPosition.X + dir * window * 0.7, 0, maxX)
		UIAnim.tween(sf, UI_TWEEN, { CanvasPosition = Vector2.new(target, 0) })
	end
	local function arrow(symbol: string, ax: number, px: number, dir: number)
		local a = Instance.new("TextButton")
		a.AnchorPoint = Vector2.new(ax, 0.5)
		a.Position = UDim2.fromScale(px, 0.5)
		a.Size = UDim2.fromOffset(46, 46)
		a.BackgroundColor3 = INK2
		a.Text = symbol
		a.TextScaled = true
		a.Font = Enum.Font.GothamBlack
		a.TextColor3 = TEXT
		a.AutoButtonColor = false
		corner(a, 23)
		stroke(a, LINE, 1)
		UIAnim.bindButton(a)
		a.Activated:Connect(function()
			scrollRail(dir)
		end)
		a.Parent = railBar
		local p = Instance.new("UIPadding")
		p.PaddingBottom = UDim.new(0, 8)
		p.Parent = a
	end
	arrow("‹", 0, 0.012, -1)
	arrow("›", 1, 0.988, 1)

	-- LEFT EDGE: ABILITY / SKINS mode rail (matches the KARTS tab); switches the bottom bar
	railFrame = Instance.new("Frame")
	railFrame.AnchorPoint = Vector2.new(0, 0.5)
	railFrame.Size = UDim2.fromOffset(140, 138)
	railFrame.Position = UDim2.fromScale(0.03, 0.5)
	railFrame.BackgroundColor3 = INK
	railFrame.BackgroundTransparency = 0.15
	corner(railFrame, 16)
	stroke(railFrame, LINE, 1.5, 0.3)
	railFrame.Parent = card
	local mrpad = Instance.new("UIPadding")
	mrpad.PaddingTop = UDim.new(0, 11)
	mrpad.PaddingBottom = UDim.new(0, 11)
	mrpad.PaddingLeft = UDim.new(0, 11)
	mrpad.PaddingRight = UDim.new(0, 11)
	mrpad.Parent = railFrame
	local mrLayout = Instance.new("UIListLayout")
	mrLayout.FillDirection = Enum.FillDirection.Vertical
	mrLayout.Padding = UDim.new(0, 8)
	mrLayout.SortOrder = Enum.SortOrder.LayoutOrder
	mrLayout.Parent = railFrame
	local function modeBtn(text: string, order: number, m: "detail" | "skins"): TextButton
		local b = Instance.new("TextButton")
		b.Size = UDim2.new(1, 0, 0, 52)
		b.LayoutOrder = order
		b.BackgroundColor3 = INK2
		b.BackgroundTransparency = 1
		b.Text = text
		b.TextScaled = true
		b.Font = Enum.Font.GothamBold
		b.TextColor3 = SUBTLE
		b.AutoButtonColor = false
		corner(b, 12)
		local bp = Instance.new("UIPadding")
		bp.PaddingTop = UDim.new(0, 12)
		bp.PaddingBottom = UDim.new(0, 12)
		bp.Parent = b
		b.Parent = railFrame
		UIAnim.bindButton(b)
		b.Activated:Connect(function()
			if subMode ~= m then
				subMode = m
				applySubMode()
			end
		end)
		return b
	end
	modeAbility = modeBtn("⚡  ABILITY", 1, "detail")
	modeSkins = modeBtn("✨  SKINS", 2, "skins")
	applySubMode()
end

-- LIFECYCLE -----------------------------------------------------------------

function AbilityLoadoutPanel.show(kartGetter: () -> Model?, offsetSetter: ((CFrame) -> ())?, holdFn: ((number, number?) -> ())?, camFn: ((CFrame?, number?) -> ())?, cinematicFn: ((boolean) -> ())?)
	getKart = kartGetter
	setOffset = offsetSetter
	holdFacing = holdFn
	setCam = camFn
	cineFn = cinematicFn
	shown = true
	screen.Enabled = true
	card.Visible = false
	selectedId = nil
	resetChrome()
end

function AbilityLoadoutPanel.hide()
	shown = false
	resetChrome() -- snap panels home so a reopen never starts mid-slide
	card.Visible = false
	screen.Enabled = false
	getKart = nil
	setOffset = nil
	holdFacing = nil
	setCam = nil
	cineFn = nil
end

-- Toggled by the garage's KARTS/ABILITIES tabs.
function AbilityLoadoutPanel.setMode(abilities: boolean)
	if not shown then
		return
	end
	card.Visible = abilities -- the left rail is a child of card, so it hides on the KARTS tab too
	if abilities then
		subMode = "detail" -- always open on the ability info, not the skins picker
		refresh()
		if selectedId and not table.find(roster, selectedId) then
			selectedId = nil
		end
		local pick = selectedId or ownedRoster()[1] or roster[1]
		if pick then
			select(pick, true)
		end
		applySubMode()
	end
end

-- The garage cycled to a different kart. No auto-play — the user re-hits PREVIEW to see the ability
-- on the new kart. (Kept as a hook in case the garage wants to react to a kart change later.)
function AbilityLoadoutPanel.onKartChanged()
end

function AbilityLoadoutPanel:Init()
	rebuildRoster()
	build()
end

function AbilityLoadoutPanel:Start()
	local function sync()
		rebuildRoster()
		if shown and card.Visible then
			refresh()
			if selectedId then
				select(selectedId, true)
			end
		end
	end
	DataController:OnReady(function()
		DataController:OnChange("OwnedAbilities", sync)
		DataController:OnChange("EquippedAbilities", sync)
		DataController:OnChange("OwnedAbilitySkins", sync)
		DataController:OnChange("EquippedAbilitySkins", sync)
		DataController:OnChange("Coins", sync)
	end)
end

return AbilityLoadoutPanel
