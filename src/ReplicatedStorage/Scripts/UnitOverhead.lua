--[[
	UnitOverhead — modular overhead UI for unit models.

	One BillboardGui per unit, holding a vertical stack of rows (top → bottom):
	  • NameLabel
	  • HP bar
	  • Mana bar
	  • Items row (3 slots)

	The whole stack is built once via UnitOverhead.Attach(body, opts), then
	mutated through the small setter API. Adding a new row is a localized
	edit to THIS file — no caller has to change:
	  1. Build the new row inside Attach().
	  2. Expose a setter (UnitOverhead.SetXxx).

	All API functions accept either a Model (auto-resolves PrimaryPart) or a
	BasePart directly. Setters no-op when the overhead doesn't exist yet —
	safe to call before/after Attach.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Items = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Items"))

local UnitOverhead = {}

local BILLBOARD_NAME = "UnitOverhead"
local CONTAINER_NAME = "Container"

local Colors = {
	PlayerHp    = Color3.fromRGB( 90, 220, 110),
	EnemyHp     = Color3.fromRGB(220,  80,  80),
	Mana        = Color3.fromRGB(100, 170, 255),
	BarBg       = Color3.fromRGB( 18,  18,  22),
	HpGhost     = Color3.fromRGB(250, 250, 250),  -- TFT-style trailing white slice
	Name        = Color3.fromRGB(255, 255, 255),
	NameEnemy   = Color3.fromRGB(255, 210, 210),
	SlotEmpty   = Color3.fromRGB( 30,  32,  40),
	SlotStroke  = Color3.fromRGB( 20,  22,  28),
	StrokeStar  = Color3.fromRGB(255, 230, 120),
}

-- ─── Internal helpers ──────────────────────────────────────────────────────

local function resolveBody(modelOrBody)
	if not modelOrBody then return nil end
	if typeof(modelOrBody) ~= "Instance" then return nil end
	if modelOrBody:IsA("BasePart") then return modelOrBody end
	if modelOrBody:IsA("Model") then return modelOrBody.PrimaryPart end
	return nil
end

local function getBillboard(modelOrBody)
	local body = resolveBody(modelOrBody)
	return body and body:FindFirstChild(BILLBOARD_NAME)
end

local function getContainer(modelOrBody)
	local bb = getBillboard(modelOrBody)
	return bb and bb:FindFirstChild(CONTAINER_NAME), bb
end

local function getRefs(modelOrBody)
	local container, billboard = getContainer(modelOrBody)
	if not container then return nil end
	local hpBg     = container:FindFirstChild("HpBg")
	local manaBg   = container:FindFirstChild("ManaBg")
	local itemsRow = container:FindFirstChild("ItemsRow")
	return {
		billboard = billboard,
		container = container,
		name      = container:FindFirstChild("NameLabel"),
		hpBg      = hpBg,
		hpFill    = hpBg and hpBg:FindFirstChild("HpFill"),
		hpGhost   = hpBg and hpBg:FindFirstChild("HpGhost"),
		manaBg    = manaBg,
		manaFill  = manaBg and manaBg:FindFirstChild("ManaFill"),
		itemsRow  = itemsRow,
		itemSlots = {
			itemsRow and itemsRow:FindFirstChild("Slot1"),
			itemsRow and itemsRow:FindFirstChild("Slot2"),
			itemsRow and itemsRow:FindFirstChild("Slot3"),
		},
	}
end

function UnitOverhead.GetRefs(modelOrBody)
	return getRefs(modelOrBody)
end

-- ─── Row builders ──────────────────────────────────────────────────────────

local function buildNameRow(parent, text, color)
	local label = Instance.new("TextLabel")
	label.Name = "NameLabel"
	label.BackgroundTransparency = 1
	label.Size = UDim2.new(1, 0, 0, 15)
	label.Font = Enum.Font.GothamBold
	label.TextSize = 13
	label.TextColor3 = color or Colors.Name
	label.TextStrokeTransparency = 0.2
	label.Text = text or ""
	label.LayoutOrder = 1
	label.Parent = parent
	return label
end

local function buildBar(parent, name, height, layoutOrder, fillColor)
	local bg = Instance.new("Frame")
	bg.Name = name .. "Bg"
	bg.Size = UDim2.new(0.85, 0, 0, height)
	bg.BackgroundColor3 = Colors.BarBg
	bg.BorderSizePixel = 0
	bg.LayoutOrder = layoutOrder
	bg.Parent = parent

	-- HP bar gets a "ghost" slice underneath the live fill — sized to the
	-- pre-damage HP and tweened down to the new value so the lost chunk
	-- flashes white for a beat (TFT/SMITE style). Parent it FIRST so the
	-- live fill paints on top.
	if name == "Hp" then
		local ghost = Instance.new("Frame")
		ghost.Name = "HpGhost"
		ghost.Size = UDim2.fromScale(1, 1)
		ghost.BackgroundColor3 = Colors.HpGhost
		ghost.BackgroundTransparency = 0.05
		ghost.BorderSizePixel = 0
		ghost.ZIndex = 0
		ghost.Parent = bg
	end

	local fill = Instance.new("Frame")
	fill.Name = name .. "Fill"
	fill.Size = (name == "Hp") and UDim2.fromScale(1, 1) or UDim2.fromScale(0, 1)
	fill.BackgroundColor3 = fillColor
	fill.BorderSizePixel = 0
	fill.ZIndex = 1
	fill.Parent = bg

	return bg, fill
end

local function buildItemsRow(parent, layoutOrder)
	local row = Instance.new("Frame")
	row.Name = "ItemsRow"
	row.Size = UDim2.fromOffset(48, 14)
	row.BackgroundTransparency = 1
	row.LayoutOrder = layoutOrder
	row.Parent = parent

	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.Padding = UDim.new(0, 2)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	layout.Parent = row

	for i = 1, 3 do
		local sq = Instance.new("Frame")
		sq.Name = "Slot" .. i
		sq.Size = UDim2.fromOffset(12, 12)
		sq.BackgroundColor3 = Colors.SlotEmpty
		sq.BackgroundTransparency = 0.55
		sq.BorderSizePixel = 0
		sq.LayoutOrder = i
		sq.Parent = row
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0, 2)
		corner.Parent = sq
		local stroke = Instance.new("UIStroke")
		stroke.Color = Colors.SlotStroke
		stroke.Thickness = 1
		stroke.Transparency = 0.3
		stroke.Parent = sq
	end
	return row
end

-- ─── Attach ────────────────────────────────────────────────────────────────

-- opts:
--   displayName  string
--   side         "player" | "enemy"  (drives hp color + name color defaults)
--   nameColor    Color3              (overrides side-derived default)
--   hpColor      Color3              (overrides side-derived default)
function UnitOverhead.Attach(modelOrBody, opts)
	opts = opts or {}
	local body = resolveBody(modelOrBody)
	if not body then return nil end

	-- Idempotent: replace any existing overhead.
	local existing = body:FindFirstChild(BILLBOARD_NAME)
	if existing then existing:Destroy() end

	local side = opts.side or "player"
	local hpColor = opts.hpColor or (side == "enemy" and Colors.EnemyHp or Colors.PlayerHp)
	local nameColor = opts.nameColor or (side == "enemy" and Colors.NameEnemy or Colors.Name)

	local bb = Instance.new("BillboardGui")
	bb.Name = BILLBOARD_NAME
	bb.Size = UDim2.fromOffset(120, 64)
	bb.StudsOffset = Vector3.new(0, body.Size.Y / 2 + 3.0, 0)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Parent = body

	local container = Instance.new("Frame")
	container.Name = CONTAINER_NAME
	container.Size = UDim2.fromScale(1, 1)
	container.BackgroundTransparency = 1
	container.Parent = bb

	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Vertical
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 2)
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Bottom
	layout.Parent = container

	buildNameRow(container, opts.displayName, nameColor)
	buildBar(container, "Hp",   7, 2, hpColor)
	buildBar(container, "Mana", 4, 3, Colors.Mana)
	buildItemsRow(container, 4)

	return bb
end

-- ─── Setters ───────────────────────────────────────────────────────────────

function UnitOverhead.SetName(modelOrBody, text, color)
	local refs = getRefs(modelOrBody)
	if not refs or not refs.name then return end
	refs.name.Text = text or ""
	if color then refs.name.TextColor3 = color end
end

function UnitOverhead.SetHP(modelOrBody, fraction, color)
	local refs = getRefs(modelOrBody)
	if not refs or not refs.hpFill then return end
	refs.hpFill.Size = UDim2.fromScale(math.clamp(fraction or 1, 0, 1), 1)
	if color then refs.hpFill.BackgroundColor3 = color end
end

function UnitOverhead.SetMana(modelOrBody, fraction)
	local refs = getRefs(modelOrBody)
	if not refs or not refs.manaFill then return end
	refs.manaFill.Size = UDim2.fromScale(math.clamp(fraction or 0, 0, 1), 1)
end

function UnitOverhead.SetSide(modelOrBody, side)
	local refs = getRefs(modelOrBody)
	if not refs then return end
	if refs.hpFill then
		refs.hpFill.BackgroundColor3 = (side == "enemy") and Colors.EnemyHp or Colors.PlayerHp
	end
	if refs.name then
		refs.name.TextColor3 = (side == "enemy") and Colors.NameEnemy or Colors.Name
	end
end

local function paintItemSlot(slot, def)
	if not slot then return end
	local stroke = slot:FindFirstChildOfClass("UIStroke")
	if def then
		slot.BackgroundColor3 = def.color
		slot.BackgroundTransparency = 0
		if stroke then
			stroke.Color = (def.kind == "completed") and Colors.StrokeStar or Colors.SlotStroke
			stroke.Transparency = (def.kind == "completed") and 0 or 0.3
		end
	else
		slot.BackgroundColor3 = Colors.SlotEmpty
		slot.BackgroundTransparency = 0.55
		if stroke then
			stroke.Color = Colors.SlotStroke
			stroke.Transparency = 0.3
		end
	end
end

function UnitOverhead.SetItems(modelOrBody, items)
	local refs = getRefs(modelOrBody)
	if not refs then return end
	for i = 1, 3 do
		local id = items and items[i]
		local def = id and Items.Get(id)
		paintItemSlot(refs.itemSlots[i], def)
	end
end

-- ─── Lifecycle ─────────────────────────────────────────────────────────────

-- Reset to a planning-phase look: full HP, empty mana, billboard re-enabled.
-- Items + name are intentionally untouched (those reflect persistent state).
function UnitOverhead.Reset(modelOrBody)
	local refs = getRefs(modelOrBody)
	if not refs then return end
	if refs.hpFill   then refs.hpFill.Size   = UDim2.fromScale(1, 1) end
	if refs.manaFill then refs.manaFill.Size = UDim2.fromScale(0, 1) end
	if refs.billboard then refs.billboard.Enabled = true end
end

-- Hide the entire overhead (used when a unit dies during combat).
function UnitOverhead.MarkDead(modelOrBody)
	local refs = getRefs(modelOrBody)
	if refs and refs.billboard then refs.billboard.Enabled = false end
end

function UnitOverhead.SetEnabled(modelOrBody, enabled)
	local refs = getRefs(modelOrBody)
	if refs and refs.billboard then refs.billboard.Enabled = enabled end
end

return UnitOverhead
