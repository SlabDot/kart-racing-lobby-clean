--@title: AbilityLoadoutPanel
--[[@description:
	The ABILITIES half of the Garage (toggled by KartShowcaseController's KARTS/ABILITIES tabs). A
	bottom codex card: a Q/E/R slot bar, a detail panel describing the selected ability (icon, name,
	full description, cooldown, shape), an ability grid, and PREVIEW / EQUIP-BUY buttons. Selecting
	an ability previews its REAL effect on whichever kart is currently on the stand (scale/fade/
	tint/bubble that survive the turntable spin, plus staged VFX + sound + a shape-tinted highlight)
	— so you see what it does on any kart before you commit. Reads the profile via DataController;
	equips/buys over AbilityEquipRequest / AbilityBuyRequest.

	Driven by KartShowcaseController: show(getKart) / hide() / setMode(abilities) / onKartChanged().
	getKart returns the live center kart (dependency-injected — no circular require).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local AbilityConfigs = require(Shared.Abilities)
local AbilityShopConfig = require(Config.AbilityShopConfig)
local DataController = require(script.Parent.DataController)
local UIAnim = require(script.Parent:WaitForChild("Scripts"):WaitForChild("UIAnim"))
local AbilityPreviews = require(script.Parent:WaitForChild("Scripts"):WaitForChild("AbilityPreviews"))

local AbilityLoadoutPanel = {}

local player = Players.LocalPlayer

local INK = Color3.fromRGB(14, 16, 24)
local INK2 = Color3.fromRGB(26, 30, 44)
local SEL = Color3.fromRGB(46, 58, 84)
local LINE = Color3.fromRGB(70, 80, 112)
local TEXT = Color3.fromRGB(236, 240, 250)
local SUBTLE = Color3.fromRGB(150, 158, 180)
local GOLD = Color3.fromRGB(245, 205, 90)
local GREEN = Color3.fromRGB(100, 215, 140)
local BLUE = Color3.fromRGB(90, 150, 250)
local RED = Color3.fromRGB(225, 95, 95)
local SHAPE_COLOR = {
	self = Color3.fromRGB(100, 200, 130),
	trap = Color3.fromRGB(230, 170, 70),
	aoe = Color3.fromRGB(220, 110, 110),
	nearest = Color3.fromRGB(150, 130, 240),
}
local SHAPE_LABEL = { self = "SELF", trap = "TRAP", aoe = "AREA", nearest = "TARGET" }

local SLOT_KEYS = { "Q", "E", "R" }
local UI_TWEEN = TweenInfo.new(0.22, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

local roster: { string } = {}
local getKart: (() -> Model?)? = nil
local setOffset: ((CFrame) -> ())? = nil -- garage applies this to the spinning kart (lets a preview hop)
local holdFacing: ((number, number?) -> ())? = nil -- garage freezes the spin + faces the camera for a preview
local setCam: ((CFrame?, number?) -> ())? = nil -- garage applies a camera dolly/shake/lens for a preview
local shown = false
local activeSlot = 1
local selectedId: string? = nil

local screen: ScreenGui
local card: Frame
local slotChips: { TextButton } = {}
local cards: { [string]: TextButton } = {}
local grid: ScrollingFrame
local dIcon: TextLabel
local dName: TextLabel
local dDesc: TextLabel
local dCooldown: TextLabel
local dShape: TextLabel
local previewBtn: TextButton
local actionBtn: TextButton

-- DATA ----------------------------------------------------------------------

local function coins(): number
	return tonumber(DataController:Get("Coins")) or 0
end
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
local function equipped(): { string }
	local e = DataController:Get("EquippedAbilities")
	return if type(e) == "table" then e else {}
end
local function priceOf(id: string): number
	return (AbilityShopConfig.Prices :: any)[id] or AbilityShopConfig.DefaultPrice
end
local function slotOf(id: string): number?
	for i, e in equipped() do
		if e == id then
			return i
		end
	end
	return nil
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

local function previewAbility(id: string)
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
end

-- CARDS ---------------------------------------------------------------------

local function styleCard(cell: TextButton, id: string)
	local owned = ownedSet()[id] == true
	local inSlot = slotOf(id)
	local isSel = id == selectedId
	cell.BackgroundColor3 = if isSel then SEL elseif inSlot then Color3.fromRGB(38, 50, 70) else INK2
	local s = cell:FindFirstChildOfClass("UIStroke")
	if s then
		s.Color = if isSel then BLUE elseif inSlot then GREEN else Color3.fromRGB(54, 60, 84)
		s.Thickness = if isSel then 3 elseif inSlot then 2.5 else 1
	end
	local tag = cell:FindFirstChild("Tag") :: TextLabel?
	if tag then
		if inSlot then
			tag.Text = SLOT_KEYS[inSlot] or "ON"
			tag.TextColor3 = GREEN
		elseif owned then
			tag.Text = "OWNED"
			tag.TextColor3 = SUBTLE
		else
			local p = priceOf(id)
			tag.Text = `{p}⚡`
			tag.TextColor3 = if coins() >= p then GOLD else RED
		end
	end
end

-- ACTIONS -------------------------------------------------------------------

local function updateAction()
	if not actionBtn then
		return
	end
	local id = selectedId
	actionBtn.Visible = id ~= nil
	previewBtn.Visible = id ~= nil
	if not id then
		return
	end
	local owned = ownedSet()[id] == true
	if not owned then
		local p = priceOf(id)
		actionBtn.Text = `BUY · {p} ⚡`
		actionBtn.BackgroundColor3 = if coins() >= p then GOLD else Color3.fromRGB(70, 64, 46)
	elseif equipped()[activeSlot] == id then
		actionBtn.Text = `EQUIPPED · {SLOT_KEYS[activeSlot] or activeSlot}`
		actionBtn.BackgroundColor3 = GREEN
	else
		actionBtn.Text = `EQUIP → {SLOT_KEYS[activeSlot] or activeSlot}`
		actionBtn.BackgroundColor3 = BLUE
	end
end

local function fillDetail(id: string)
	local desc = AbilityConfigs.get(id)
	if not desc then
		return
	end
	dIcon.Text = desc.Icon or "❓"
	dName.Text = desc.Name or id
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
	if not skipPreview then
		previewAbility(id)
	end
end

local function onAction()
	local id = selectedId
	if not id then
		return
	end
	if ownedSet()[id] ~= true then
		if coins() >= priceOf(id) then
			Network:FireServer("AbilityBuyRequest", id)
		end
	elseif equipped()[activeSlot] ~= id then
		Network:FireServer("AbilityEquipRequest", id, activeSlot)
	end
end

-- GRID / CHIPS --------------------------------------------------------------

-- One square icon tab in the bottom rail (the name/desc show in the right detail panel).
local function makeCard(order: number, id: string)
	local desc = AbilityConfigs.get(id)
	if not desc then
		return
	end
	local cell = Instance.new("TextButton")
	cell.AutoButtonColor = false
	cell.Text = ""
	cell.LayoutOrder = order
	cell.Size = UDim2.fromOffset(70, 70)
	corner(cell, 14)
	stroke(cell, LINE, 1)
	cell.Parent = grid
	UIAnim.bindButton(cell)
	label(cell, desc.Icon or "❓", UDim2.fromScale(1, 0.62), UDim2.fromScale(0, 0.04), Enum.Font.GothamBlack, TEXT)
	local tag = label(cell, "", UDim2.new(1, -6, 0, 13), UDim2.fromScale(0, 0.72), Enum.Font.GothamBold, SUBTLE)
	tag.Name = "Tag"
	cards[id] = cell
	styleCard(cell, id)
	cell.Activated:Connect(function()
		select(id)
	end)
end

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

local function refreshChips()
	local eq = equipped()
	for i, chip in slotChips do
		local id = eq[i]
		local desc = id and AbilityConfigs.get(id)
		local icon = chip:FindFirstChild("Icon") :: TextLabel?
		if icon then
			icon.Text = desc and desc.Icon or "—"
		end
		local s = chip:FindFirstChildOfClass("UIStroke")
		if s then
			s.Color = if i == activeSlot then BLUE else LINE
			s.Thickness = if i == activeSlot then 2.5 else 1
		end
	end
end

local function refresh()
	if not shown or not card.Visible then
		return
	end
	refreshChips()
	renderGrid()
	updateAction()
end
AbilityLoadoutPanel._refresh = refresh

-- BUILD ---------------------------------------------------------------------

local function buildChip(slot: number): TextButton
	local chip = Instance.new("TextButton")
	chip.Size = UDim2.fromOffset(64, 46)
	chip.BackgroundColor3 = INK2
	chip.AutoButtonColor = false
	chip.Text = ""
	chip.LayoutOrder = slot
	corner(chip, 10)
	stroke(chip, LINE, 1)
	UIAnim.bindButton(chip)
	local key = label(chip, SLOT_KEYS[slot] or tostring(slot), UDim2.fromOffset(16, 16), UDim2.fromOffset(7, 6), Enum.Font.GothamBlack, SUBTLE)
	key.TextXAlignment = Enum.TextXAlignment.Left
	local icon = label(chip, "—", UDim2.fromOffset(40, 26), UDim2.fromOffset(20, 16), Enum.Font.GothamBlack, TEXT)
	icon.Name = "Icon"
	chip.Activated:Connect(function()
		activeSlot = slot
		refreshChips()
		updateAction()
	end)
	return chip
end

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
	dDesc = label(descCard, "Browse the rail below — tap any ability to see it fire on the kart on the stand.", UDim2.fromScale(1, 1), UDim2.fromScale(0, 0), Enum.Font.GothamMedium, Color3.fromRGB(212, 218, 234))
	dDesc.TextXAlignment = Enum.TextXAlignment.Left
	dDesc.TextYAlignment = Enum.TextYAlignment.Top
	dDesc.TextWrapped = true
	dDesc.TextScaled = false
	dDesc.TextSize = 15

	-- slots
	local slotLbl = label(detail, "EQUIP TO", UDim2.fromScale(0.5, 0.04), UDim2.fromScale(0, 0.72), Enum.Font.GothamBold, SUBTLE)
	slotLbl.TextXAlignment = Enum.TextXAlignment.Left
	local slotRow = Instance.new("Frame")
	slotRow.Size = UDim2.fromScale(1, 0.1)
	slotRow.Position = UDim2.fromScale(0, 0.765)
	slotRow.BackgroundTransparency = 1
	slotRow.Parent = detail
	local srl = Instance.new("UIListLayout")
	srl.FillDirection = Enum.FillDirection.Horizontal
	srl.HorizontalAlignment = Enum.HorizontalAlignment.Left
	srl.VerticalAlignment = Enum.VerticalAlignment.Center
	srl.Padding = UDim.new(0, 8)
	srl.Parent = slotRow
	for i = 1, #SLOT_KEYS do
		local chip = buildChip(i)
		chip.Parent = slotRow
		slotChips[i] = chip
	end

	previewBtn = button(detail, "▶ PREVIEW", UDim2.fromScale(0.46, 0.12), UDim2.fromScale(0, 0.88), INK2, function()
		if selectedId then
			previewAbility(selectedId)
		end
	end)
	previewBtn.TextColor3 = TEXT
	previewBtn.Visible = false
	actionBtn = button(detail, "EQUIP", UDim2.fromScale(0.46, 0.12), UDim2.fromScale(0.54, 0.88), BLUE, onAction)
	actionBtn.Visible = false

	-- ── BOTTOM: selector rail  [ ‹  icon icon …  › ] ─────────────────────
	local railBar = Instance.new("Frame")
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

	local function scrollRail(dir: number)
		local window = grid.AbsoluteWindowSize.X
		local maxX = math.max(0, grid.AbsoluteCanvasSize.X - window)
		local target = math.clamp(grid.CanvasPosition.X + dir * window * 0.7, 0, maxX)
		TweenService:Create(grid, UI_TWEEN, { CanvasPosition = Vector2.new(target, 0) }):Play()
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
end

-- LIFECYCLE -----------------------------------------------------------------

function AbilityLoadoutPanel.show(kartGetter: () -> Model?, offsetSetter: ((CFrame) -> ())?, holdFn: ((number, number?) -> ())?, camFn: ((CFrame?, number?) -> ())?)
	getKart = kartGetter
	setOffset = offsetSetter
	holdFacing = holdFn
	setCam = camFn
	shown = true
	screen.Enabled = true
	card.Visible = false
	selectedId = nil
end

function AbilityLoadoutPanel.hide()
	shown = false
	card.Visible = false
	screen.Enabled = false
	getKart = nil
	setOffset = nil
	holdFacing = nil
	setCam = nil
end

-- Toggled by the garage's KARTS/ABILITIES tabs.
function AbilityLoadoutPanel.setMode(abilities: boolean)
	if not shown then
		return
	end
	card.Visible = abilities
	if abilities then
		refresh()
		local cur = equipped()[activeSlot]
		if cur then
			select(cur, true)
		end
	end
end

-- Re-fire the current preview when the garage cycles to a different kart.
function AbilityLoadoutPanel.onKartChanged()
	if shown and card.Visible and selectedId then
		previewAbility(selectedId)
	end
end

function AbilityLoadoutPanel:Init()
	for _, id in AbilityConfigs.playerIds() do
		table.insert(roster, id)
	end
	build()
end

function AbilityLoadoutPanel:Start()
	local function sync()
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
		DataController:OnChange("Coins", sync)
	end)
end

return AbilityLoadoutPanel
