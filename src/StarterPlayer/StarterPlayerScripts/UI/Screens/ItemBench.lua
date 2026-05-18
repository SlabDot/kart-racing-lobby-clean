--[[
	ItemBench — left-edge inventory panel.

	2 columns × 5 rows = 10 slots. Anchored to the left edge of the screen
	vertically centered, with an "INVENTORY" header. Tooltips pop out to the
	right of each slot.

	State contract:
	  :Update({ itemBench = state.itemBench, phase = state.phase })

	Interaction:
	  Press / tap a filled slot → ItemDragController.BeginItemDrag(i, id) takes
	  over (world raycast, hover highlight, release commits via EquipItem).

	Phase gating: faded + non-interactive during non-planning phases.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))
local Layout     = require(Framework:WaitForChild("Layout"))
local Tokens     = require(Framework:WaitForChild("Tokens"))
local Platform   = require(Framework:WaitForChild("Platform"))

local Items = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Items"))
local ItemDragController = require(script.Parent.Parent.Parent:WaitForChild("Input"):WaitForChild("ItemDragController"))

local ItemBench = Component.extend("ItemBench")
Component.bindNew(ItemBench)

ItemBench.Transitions = { enter = "FadeScale", exit = "Fade" }

local SLOTS    = 10
local COLS     = 1                -- vertical strip on the left edge
local ROWS     = SLOTS / COLS

-- Tooltip rows: format any stat present on the def. Unknown fields are skipped.
local STAT_FORMAT = {
	{ key = "hp",            fmt = "+%d HP" },
	{ key = "ad",            fmt = "+%d AD" },
	{ key = "asMult",        fmt = "+%d%% AS",         pct = true },
	{ key = "armor",         fmt = "+%d%% Armor",      pct = true },
	{ key = "ward",          fmt = "+%d%% Ward",       pct = true },
	{ key = "critChance",    fmt = "+%d%% Crit",       pct = true },
	{ key = "critDmg",       fmt = "+%d%% Crit Dmg",   pct = true },
	{ key = "lifesteal",     fmt = "+%d%% Lifesteal",  pct = true },
	{ key = "thorns",        fmt = "Reflect %d%%",     pct = true },
	{ key = "regen",         fmt = "+%d%% HP/s",       pct = true },
	{ key = "magicAmp",      fmt = "+%d%% Spell Dmg",  pct = true },
	{ key = "startMana",     fmt = "+%d Start Mana" },
	{ key = "manaPerHit",    fmt = "+%d Mana/hit" },
	{ key = "shieldOnStart", fmt = "+%d Shield" },
	{ key = "rampPerHit",    fmt = "+%d AD/hit" },
	{ key = "armorPen",      fmt = "%d%% Armor Pen",   pct = true },
	{ key = "shred",         fmt = "Shred %d%%/hit",   pct = true },
	{ key = "dodgeChance",   fmt = "%d%% Dodge",       pct = true },
	{ key = "maxHpDmg",      fmt = "+%d%% Max-HP True",pct = true },
	{ key = "trueDmgPct",    fmt = "+%d%% True Dmg",   pct = true },
}

-- For a component id, return up to 4 names of completed items that use it.
-- Cached on first call so the tooltip doesn't repeat a full Items.Defs walk
-- every time the player hovers a slot.
local _combinesCache = nil
local function combinesFor(componentId)
	if not _combinesCache then
		_combinesCache = {}
		for id, def in pairs(Items.Defs) do
			if def.kind == "completed" and def.recipe then
				local a, b = def.recipe[1], def.recipe[2]
				if a then
					_combinesCache[a] = _combinesCache[a] or {}
					table.insert(_combinesCache[a], def.name)
				end
				-- Avoid double-listing self-combines (BF+BF → Deathblade).
				if b and b ~= a then
					_combinesCache[b] = _combinesCache[b] or {}
					table.insert(_combinesCache[b], def.name)
				end
			end
		end
		for _, list in pairs(_combinesCache) do table.sort(list) end
	end
	return _combinesCache[componentId]
end

local function buildTooltipText(def)
	if not def then return "" end
	local lines = { def.name }
	table.insert(lines, def.kind == "completed" and "— Completed —" or "— Component —")
	for _, entry in ipairs(STAT_FORMAT) do
		local v = def[entry.key]
		if v and v ~= 0 then
			local n = entry.pct and math.floor(v * 100 + 0.5) or v
			table.insert(lines, entry.fmt:format(n))
		end
	end
	if def.abilityCanCrit then table.insert(lines, "Abilities can crit") end
	if def.doubleCast      then table.insert(lines, "Ability fires twice") end
	if def.ccImmune        then table.insert(lines, "CC Immune") end
	if def.executionerThreshold then
		table.insert(lines, ("Executes <%d%% HP"):format(math.floor(def.executionerThreshold * 100 + 0.5)))
	end

	-- Recipe line — different shape for completed vs component.
	if def.kind == "completed" and def.recipe then
		local a = Items.Defs[def.recipe[1]]
		local b = Items.Defs[def.recipe[2]]
		if a and b then
			table.insert(lines, "")
			table.insert(lines, ("Recipe: %s + %s"):format(a.name, b.name))
		end
	elseif def.kind == "component" then
		local combines = combinesFor(def.id)
		if combines and #combines > 0 then
			table.insert(lines, "")
			-- TFT has 9 completed items per component; 4 names fit in a
			-- legible tooltip, the rest count as "+N more".
			local shown = {}
			for i = 1, math.min(4, #combines) do shown[i] = combines[i] end
			local suffix = (#combines > 4) and (", +%d more"):format(#combines - 4) or ""
			table.insert(lines, "Combines into: " .. table.concat(shown, ", ") .. suffix)
		end
	end
	return table.concat(lines, "\n")
end

local function buildSlot(self, index, slotSize)
	local refs = self.refs.slots[index]

	local fill = e("Frame", {
		Name = "Fill",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.new(1, -8, 1, -8),
		BackgroundColor3 = Color3.fromRGB(60, 64, 78),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Corner = UDim.new(0, 4),
		Ref = function(inst) refs.fill = inst end,
	})

	local badge = e("TextLabel", {
		Name = "Badge",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -3, 0, 2),
		Size = UDim2.fromOffset(12, 12),
		BackgroundTransparency = 1,
		Font = Theme.Font,
		Text = "",
		TextSize = 13,
		TextColor3 = Color3.fromRGB(255, 230, 120),
		TextStrokeTransparency = 0.3,
		Ref = function(inst) refs.badge = inst end,
	})

	-- Tooltip lives outside the slot frame so it can extend past the panel.
	-- Positioned to the right of the slot (anchor at left edge, +X from slot).
	local tooltip = e("TextLabel", {
		Name = "Tooltip",
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(1, 8, 0.5, 0),
		Size = UDim2.fromOffset(190, 150),
		BackgroundColor3 = Color3.fromRGB(18, 22, 30),
		BackgroundTransparency = 0.05,
		BorderSizePixel = 0,
		Text = "",
		Font = Theme.FontRegular,
		TextSize = 13,
		TextColor3 = Theme.Colors.Text,
		TextWrapped = true,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		Visible = false,
		ZIndex = 100,
		Padding = {
			PaddingLeft = UDim.new(0, 8),
			PaddingRight = UDim.new(0, 8),
			PaddingTop = UDim.new(0, 6),
			PaddingBottom = UDim.new(0, 6),
		},
		Corner = UDim.new(0, 5),
		Stroke = {
			Color = Theme.Colors.PanelStroke,
			Thickness = 1,
			Transparency = 0.2,
		},
		Ref = function(inst) refs.tooltip = inst end,
	})

	return e("TextButton", {
		BackgroundColor3 = Color3.fromRGB(36, 40, 52),
		BackgroundTransparency = 0,
		BorderSizePixel = 0,
		Text = "",
		AutoButtonColor = false,
		Size = UDim2.fromOffset(slotSize, slotSize),
		LayoutOrder = index,
		Corner = UDim.new(0, 6),
		Stroke = {
			Color = Theme.Colors.PanelStroke,
			Thickness = 1,
			Transparency = 0.5,
		},
		Ref = function(inst) refs.button = inst end,
		Children = { fill, badge, tooltip },
		Events = {
			-- GuiObject.InputBegan fires with a single (input) argument —
			-- NOT (self, input). Getting this wrong breaks drag silently.
			InputBegan = function(input)
				if refs.disabled then return end
				if not refs.itemId then return end
				if input.UserInputType == Enum.UserInputType.MouseButton1
					or input.UserInputType == Enum.UserInputType.Touch then
					ItemDragController.BeginItemDrag(index, refs.itemId)
				end
			end,
			-- Hover and InputBegan-drag share the slot. On touch the drag
			-- handler fires immediately; the tooltip toggle below also
			-- responds to taps so players can inspect items without picking
			-- them up. Two-finger usability: tap holds the tooltip until
			-- another tap (drag will dismiss it via InputBegan path).
			MouseEnter = function()
				if refs.itemId and refs.tooltip then refs.tooltip.Visible = true end
			end,
			MouseLeave = function()
				if refs.tooltip then refs.tooltip.Visible = false end
			end,
		},
	})
end

-- Always-present "Remover" utility slot. Lives above the regular inventory
-- grid (slot index 0). Drag onto a unit to return all of its items.
local function buildRemoverSlot(self, slotSize)
	local refs = {}
	self.refs.remover = refs

	local removerDef = Items.Get("remover")
	local color = (removerDef and removerDef.color) or Color3.fromRGB(200, 100, 200)

	local fill = e("Frame", {
		Name = "Fill",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.new(1, -8, 1, -8),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
		Corner = UDim.new(0, 4),
	})

	local icon = e("TextLabel", {
		Name = "Icon",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Text = "✕",
		Font = Theme.Font,
		TextSize = math.floor(slotSize * 0.55),
		TextColor3 = Color3.fromRGB(255, 255, 255),
		TextStrokeTransparency = 0.2,
	})

	local tooltip = e("TextLabel", {
		Name = "Tooltip",
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(1, 8, 0.5, 0),
		Size = UDim2.fromOffset(190, 90),
		BackgroundColor3 = Color3.fromRGB(18, 22, 30),
		BackgroundTransparency = 0.05,
		BorderSizePixel = 0,
		Text = Items.FormatStats(removerDef),
		Font = Theme.FontRegular,
		TextSize = 12,
		TextColor3 = Theme.Colors.Text,
		TextWrapped = true,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		Visible = false,
		ZIndex = 100,
		Padding = {
			PaddingLeft = UDim.new(0, 8),
			PaddingRight = UDim.new(0, 8),
			PaddingTop = UDim.new(0, 6),
			PaddingBottom = UDim.new(0, 6),
		},
		Corner = UDim.new(0, 4),
		Stroke = { Color = color, Thickness = 1, Transparency = 0.2 },
		Ref = function(inst) refs.tooltip = inst end,
	})

	return e("TextButton", {
		Name = "RemoverSlot",
		Size = UDim2.fromOffset(slotSize, slotSize),
		BackgroundColor3 = Color3.fromRGB(40, 28, 50),
		BorderSizePixel = 0,
		Text = "",
		AutoButtonColor = false,
		LayoutOrder = 2,
		Corner = UDim.new(0, 6),
		Stroke = { Color = color, Thickness = 1, Transparency = 0.2 },
		Ref = function(inst) refs.button = inst end,
		Children = { fill, icon, tooltip },
		Events = {
			InputBegan = function(input)
				if refs.disabled then return end
				if input.UserInputType == Enum.UserInputType.MouseButton1
					or input.UserInputType == Enum.UserInputType.Touch then
					-- Index 0 is the reserved remover slot. Server special-cases it.
					ItemDragController.BeginItemDrag(0, "remover")
				end
			end,
			MouseEnter = function()
				if refs.tooltip then refs.tooltip.Visible = true end
			end,
			MouseLeave = function()
				if refs.tooltip then refs.tooltip.Visible = false end
			end,
		},
	})
end

function ItemBench:Render()
	self.refs.slots = {}
	for i = 1, SLOTS do self.refs.slots[i] = {} end

	-- On phones use a larger slot for tap targets; on tablet/desktop a
	-- compact 40px slot. Driven by Tokens.ItemBench so it can be tuned
	-- in one place.
	local slotSize = Tokens.Pick(Tokens.ItemBench.SlotSize)
	local gap = 4
	local headerH = 18
	local pad = 8
	local removerExtra = slotSize + gap + 6   -- remover row + a thin divider
	local gridW = slotSize
	local gridH = ROWS * slotSize + (ROWS - 1) * gap
	local panelW = gridW + pad * 2
	local panelH = headerH + removerExtra + gridH + pad * 2 + 4

	local slotChildren = {}
	for i = 1, SLOTS do
		table.insert(slotChildren, buildSlot(self, i, slotSize))
	end

	local header = e("Frame", {
		Name = "Header",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, headerH),
		LayoutOrder = 1,
		Children = {
			e("TextLabel", {
				Name = "Count",
				Size = UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				Text = "0/10",
				Font = Theme.Font,
				TextSize = 12,
				TextColor3 = Theme.Colors.TextMuted,
				TextXAlignment = Enum.TextXAlignment.Center,
				Ref = function(inst) self.refs.count = inst end,
			}),
		},
	})

	local remover = buildRemoverSlot(self, slotSize)

	local divider = e("Frame", {
		Name = "Divider",
		BackgroundColor3 = Theme.Colors.PanelStroke,
		BackgroundTransparency = 0.5,
		BorderSizePixel = 0,
		Size = UDim2.new(0.8, 0, 0, 1),
		LayoutOrder = 3,
	})

	local grid = e("Frame", {
		Name = "Grid",
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(gridW, gridH),
		LayoutOrder = 4,
		Layout = {
			Type = "UIListLayout",
			FillDirection = Enum.FillDirection.Vertical,
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, gap),
			HorizontalAlignment = Enum.HorizontalAlignment.Center,
		},
		Children = slotChildren,
	})

	return e("ScreenGui", {
		Name = "ItemBench",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		-- Sit on the Tooltip layer so the per-slot hover panels float above
		-- the Traits rail (PermanentHUD = 15) instead of being clipped by
		-- it. The bench itself lives in the bottom-left corner so the
		-- higher DisplayOrder doesn't actually visually overlap anything
		-- else in resting state.
		DisplayOrder = Layout.Z.Tooltip,
		Children = {
			Primitives.Panel({
				Name = "InventoryPanel",
				-- Desktop: bottom-left, growing upward. Mobile: centered
				-- drawer panel (shell-managed visibility) so it doesn't
				-- fight AugmentDisplay or the shop dock for screen space.
				AnchorPoint = Platform.IsMobile()
					and Layout.MobileRegions.Drawer.AnchorPoint
					or Vector2.new(0, 1),
				Position = Platform.IsMobile()
					and Layout.MobileRegions.Drawer.Position
					or UDim2.new(0, 12, 1, -16),
				Size = UDim2.fromOffset(panelW, panelH),
				Padding = {
					PaddingLeft = UDim.new(0, pad),
					PaddingRight = UDim.new(0, pad),
					PaddingTop = UDim.new(0, pad),
					PaddingBottom = UDim.new(0, pad),
				},
				Layout = {
					Type = "UIListLayout",
					FillDirection = Enum.FillDirection.Vertical,
					SortOrder = Enum.SortOrder.LayoutOrder,
					Padding = UDim.new(0, 4),
					HorizontalAlignment = Enum.HorizontalAlignment.Center,
				},
				Children = { header, remover, divider, grid },
				Ref = function(inst) self.refs.panel = inst end,
			}),
		},
	})
end

function ItemBench:OnUpdate(state)
	local bench = state.itemBench or {}
	-- Item equipping works in all phases now (planning + combat), so the
	-- bench is always interactive — no phase-based fading.
	local disabled = false

	local filled = 0
	for i = 1, SLOTS do
		local slot = self.refs.slots[i]
		if not slot then continue end
		slot.disabled = disabled
		local id = bench[i]
		slot.itemId = id

		if id then
			filled = filled + 1
			local def = Items.Get(id)
			if def then
				slot.fill.BackgroundTransparency = disabled and 0.5 or 0
				slot.fill.BackgroundColor3 = def.color
				slot.badge.Text = (def.kind == "completed") and "★" or ""
				slot.tooltip.Text = buildTooltipText(def)
				slot.button.AutoButtonColor = not disabled
			end
		else
			slot.fill.BackgroundTransparency = 1
			slot.badge.Text = ""
			slot.tooltip.Text = ""
			slot.tooltip.Visible = false
			slot.button.AutoButtonColor = false
		end

		if slot.button then
			slot.button.BackgroundTransparency = disabled and 0.35 or 0
		end
	end

	if self.refs.count then
		self.refs.count.Text = string.format("%d/%d", filled, SLOTS)
	end
end

return ItemBench
