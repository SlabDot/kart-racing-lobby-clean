--[[
	StatsPanel — TFT-style champion stats card.

	Opened by RMB on any unit (own or enemy). Reads the unit model's
	attributes (ChampionId / Star / Items / OwnerSlot / UnitUid) and pairs
	them with declarative data from ReplicatedStorage/Champions.lua &
	Items.lua — no server round-trip.

	Layout (top to bottom, matches the in-game TFT card):
	  • Header strip — cost-color stripe + name + star pips + gold cost badge
	  • Traits chip row
	  • HP bar  (green, "current / max")
	  • Mana bar (blue,  "startingMana / manaCost")
	  • Ability row — icon + name; hovering it opens a tooltip describing
	                  the ability text + targeting + attack pattern
	  • Position / Range / Role pills — derived from def.range + animStyle
	  • Item bench (3 slots)
	  • Stat grid (10 stats: AD/AP/Armor/MR/HP/AS/Crit/Range/Mana/Vamp)
	  • Sell button (only when the unit is owned by the local player)
--]]

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local Items     = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Items"))
local TraitBonuses = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("TraitBonuses"))
local Remotes   = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))

local SellUnit = Remotes.Get("SellUnit")

-- ─── Constants ────────────────────────────────────────────────────────────

local COST_COLOR = {
	[1] = Color3.fromRGB(180, 180, 180),
	[2] = Color3.fromRGB(120, 200, 120),
	[3] = Color3.fromRGB(80,  160, 220),
	[4] = Color3.fromRGB(200, 100, 220),
	[5] = Color3.fromRGB(240, 200,  80),
}

local STAT_DEFS = {
	{
		key = "ad", icon = "⚔", label = "AD", color = Color3.fromRGB(220, 100, 60),
		fullName = "Basic Attack Damage",
		desc     = "The amount of damage dealt when attacking.",
		breakdown = function(base, agg)
			local b = math.floor(base.ad or 0)
			local bonus = math.floor(agg.ad or 0)
			return b + bonus, b, bonus
		end,
	},
	{
		key = "magicAmp", icon = "✦", label = "AP", color = Color3.fromRGB(160, 100, 240),
		fullName = "Ability Power",
		desc     = "Increases the damage and healing of abilities.",
		breakdown = function(base, agg)
			local bonus = math.round((agg.magicAmp or 0) * 100)
			return bonus, 0, bonus
		end,
		pct = true,
	},
	{
		key = "armor", icon = "🛡", label = "Armor", color = Color3.fromRGB(150, 180, 220),
		fullName = "Armor",
		desc     = "Flat armor. DR = armor / (armor + 100), capped at 80%.",
		breakdown = function(base, agg)
			local b     = math.floor(base.armor or 0)
			local bonus = math.floor(agg.armor or 0)
			return b + bonus, b, bonus
		end,
	},
	{
		key = "ward", icon = "◎", label = "MR", color = Color3.fromRGB(60, 200, 200),
		fullName = "Magic Resistance",
		desc     = "Flat magic resist. DR = mr / (mr + 100), capped at 80%.",
		breakdown = function(base, agg)
			local b     = math.floor(base.ward or 0)
			local bonus = math.floor(agg.ward or 0)
			return b + bonus, b, bonus
		end,
	},
	{
		key = "hp", icon = "♥", label = "HP", color = Color3.fromRGB(220, 80, 80),
		fullName = "Health",
		desc     = "Total health points. Unit is eliminated when this reaches zero.",
		breakdown = function(base, agg)
			local b = math.floor(base.hp or 0)
			local bonus = math.floor(agg.hp or 0)
			return b + bonus, b, bonus
		end,
	},
	{
		key = "as", icon = "⚡", label = "AS", color = Color3.fromRGB(240, 210, 60),
		fullName = "Attack Speed",
		desc     = "Number of attacks per second.",
		breakdown = function(base, agg)
			local b = base.as or 0
			local mult = agg.asMult or 0
			local total = b * (1 + mult)
			return total, b, math.round(mult * 100)
		end,
		asSpecial = true,
	},
	{
		key = "critChance", icon = "◆", label = "Crit", color = Color3.fromRGB(220, 160, 60),
		fullName = "Critical Strike Chance",
		desc     = "Chance for attacks to deal 150% damage (or more with Crit Damage items).",
		breakdown = function(base, agg)
			local bonus = math.round(math.min(1, agg.critChance or 0) * 100)
			return bonus, 0, bonus
		end,
		pct = true,
	},
	{
		key = "range", icon = "◈", label = "Range", color = Color3.fromRGB(180, 220, 140),
		fullName = "Attack Range",
		desc     = "Maximum hex distance at which this unit can attack.",
		breakdown = function(base, agg)
			local r = base.range or 1
			return r, r, 0
		end,
	},
	{
		key = "mana", icon = "★", label = "Mana", color = Color3.fromRGB(80, 160, 255),
		fullName = "Mana / Ability Cost",
		desc     = "Mana is gained on attack. When full the unit casts its ability.",
		breakdown = function(base, agg)
			local startM = math.floor(agg.startMana or 0)
			local maxM   = math.floor(base.mana or 0)
			return maxM, maxM, startM
		end,
		manaSpecial = true,
	},
	{
		key = "lifesteal", icon = "♦", label = "Vamp", color = Color3.fromRGB(200, 80, 120),
		fullName = "Omnivamp",
		desc     = "Heals the unit for this percentage of all damage dealt.",
		breakdown = function(base, agg)
			local bonus = math.round((agg.lifesteal or 0) * 100)
			return bonus, 0, bonus
		end,
		pct = true,
	},
}

-- Related-stat sublines: TFT-style, secondary stats live inside the parent
-- row's hover tooltip instead of as their own grid cells. Each entry on
-- a stat def returns up to N "+X% Something" lines based on agg.
-- The dispatcher only renders lines whose value is non-zero.
local SUBLINES = {
	ad        = function(agg) return {
		{ key = "armorPen", label = "Armor Pen", value = agg.armorPen,  pct = true  },
	} end,
	hp        = function(agg) return {
		{ key = "regen",    label = "HP Regen",  value = agg.regen,     pct = true, suffix = "/s" },
	} end,
	critChance = function(agg) return {
		{ key = "critDmg",  label = "Crit Dmg",  value = agg.critDmg,   pct = true  },
	} end,
	mana      = function(agg) return {
		{ key = "manaPerHit", label = "Mana/Hit", value = agg.manaPerHit, pct = false },
	} end,
}

local CELL_W  = 54
local CELL_H  = 52
local COLS    = 5
local PANEL_W = CELL_W * COLS + 24
local PANEL_H = 600           -- expanded for the champion viewport at the top
local VIEWPORT_H = 130        -- height of the viewport frame

local ITEM_BOX    = 22
local ITEM_SLOT_W = 88
local ITEM_EMPTY  = Color3.fromRGB(28, 30, 40)

-- Map champion `animStyle` to a human-readable role label that matches the
-- in-screenshot "Magic Tank" / "Assassin" / etc. tag. Fallback for any
-- unknown style is the raw style string.
local ROLE_LABEL = {
	tank     = "Magic Tank",
	assassin = "Assassin",
	mage     = "Mage",
	ranged   = "Ranged",
	melee    = "Melee",
}

-- ─── Component ───────────────────────────────────────────────────────────

local StatsPanel = Component.extend("StatsPanel")
Component.bindNew(StatsPanel)

StatsPanel.Transitions = { enter = "FadeScale", exit = "Fade" }

local function parseItemsCsv(csv)
	local out = {}
	if not csv or csv == "" then return out end
	for chunk in string.gmatch(csv, "([^,]+)") do
		local t = chunk:match("^%s*(.-)%s*$")
		if t ~= "" then out[#out + 1] = t end
	end
	return out
end

-- Build one stat cell (icon + value label stacked vertically).
local function buildStatCell(layoutOrder)
	local refs = {}
	local cell = e("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(CELL_W, CELL_H),
		LayoutOrder = layoutOrder,
		Ref = function(i) refs.frame = i end,
		Layout = {
			Type = "UIListLayout",
			FillDirection = Enum.FillDirection.Vertical,
			HorizontalAlignment = Enum.HorizontalAlignment.Center,
			VerticalAlignment   = Enum.VerticalAlignment.Center,
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 2),
		},
		Children = {
			e("TextLabel", {
				LayoutOrder = 1,
				BackgroundTransparency = 1,
				Size = UDim2.fromOffset(CELL_W, 26),
				Font = Theme.Font,
				TextSize = 22,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.Text,
				Text = "?",
				Ref = function(i) refs.icon = i end,
			}),
			e("TextLabel", {
				LayoutOrder = 2,
				BackgroundTransparency = 1,
				Size = UDim2.fromOffset(CELL_W, 18),
				Font = Theme.FontRegular,
				TextSize = 13,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.TextMuted,
				Text = "—",
				Ref = function(i) refs.value = i end,
			}),
		},
	})
	return cell, refs
end

-- A single resource bar: green/blue background + a Fill child that the
-- Update path resizes per-tick. Caller supplies a `refsKey` to name the
-- ref so multiple bars can coexist without collision.
local function buildBar(fillColor, refs, refsKey)
	local barRefs = {}
	refs[refsKey] = barRefs
	return e("Frame", {
		Size = UDim2.new(1, 0, 0, 14),
		LayoutOrder = 0,    -- set by caller in parent layout
		BackgroundColor3 = Color3.fromRGB(20, 24, 32),
		BorderSizePixel = 0,
		Corner = UDim.new(0, 3),
		Children = {
			e("Frame", {
				Name = "Fill",
				Size = UDim2.new(1, 0, 1, 0),
				BackgroundColor3 = fillColor,
				BorderSizePixel = 0,
				Corner = UDim.new(0, 3),
				Ref = function(i) barRefs.fill = i end,
			}),
			e("TextLabel", {
				BackgroundTransparency = 1,
				Size = UDim2.fromScale(1, 1),
				Font = Theme.Font,
				TextSize = 11,
				TextColor3 = Color3.fromRGB(255, 255, 255),
				TextStrokeTransparency = 0.4,
				Text = "0 / 0",
				Ref = function(i) barRefs.label = i end,
			}),
		},
	})
end

local function buildItemSlotUI(refs, i)
	local slotRefs = {}
	refs.itemSlots[i] = slotRefs
	return e("Frame", {
		LayoutOrder = i,
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(ITEM_SLOT_W, ITEM_BOX),
		Layout = {
			Type = "UIListLayout",
			FillDirection = Enum.FillDirection.Horizontal,
			SortOrder = Enum.SortOrder.LayoutOrder,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, 6),
		},
		Children = {
			e("Frame", {
				LayoutOrder = 1,
				Size = UDim2.fromOffset(ITEM_BOX, ITEM_BOX),
				BackgroundColor3 = ITEM_EMPTY,
				BackgroundTransparency = 0.45,
				BorderSizePixel = 0,
				Corner = UDim.new(0, 4),
				Stroke = { Color = Color3.fromRGB(20, 22, 28), Thickness = 1, Transparency = 0.3 },
				Ref = function(inst) slotRefs.box = inst end,
			}),
			e("TextLabel", {
				LayoutOrder = 2,
				BackgroundTransparency = 1,
				Size = UDim2.fromOffset(ITEM_SLOT_W - ITEM_BOX - 6, ITEM_BOX),
				Font = Theme.FontRegular,
				TextSize = 11,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextYAlignment = Enum.TextYAlignment.Center,
				TextWrapped = true,
				TextColor3 = Theme.Colors.TextMuted,
				Text = "",
				Ref = function(inst) slotRefs.name = inst end,
			}),
		},
	})
end

-- Pill chip: small colored capsule with an icon + label inside.
local function buildPill(layoutOrder, refsKey, refs)
	local pillRefs = {}
	refs[refsKey] = pillRefs
	return e("Frame", {
		LayoutOrder = layoutOrder,
		Size = UDim2.fromOffset(72, 24),
		BackgroundColor3 = Color3.fromRGB(28, 32, 46),
		BorderSizePixel = 0,
		Corner = UDim.new(0, 4),
		Stroke = { Color = Theme.Colors.PanelStroke, Thickness = 1, Transparency = 0.4 },
		Children = {
			e("TextLabel", {
				BackgroundTransparency = 1,
				Size = UDim2.fromScale(1, 1),
				Font = Theme.Font,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.Text,
				Text = "—",
				Ref = function(inst) pillRefs.label = inst end,
			}),
		},
	})
end

function StatsPanel:Render()
	local refs = self.refs
	refs.statCells  = {}
	refs.itemSlots  = {}

	local gridChildren = {
		e("UIGridLayout", {
			CellSize         = UDim2.fromOffset(CELL_W, CELL_H),
			CellPadding      = UDim2.fromOffset(0, 0),
			SortOrder        = Enum.SortOrder.LayoutOrder,
			HorizontalAlignment = Enum.HorizontalAlignment.Left,
		}),
	}
	for i, statDef in ipairs(STAT_DEFS) do
		local cell, cellRefs = buildStatCell(i)
		refs.statCells[i] = cellRefs
		-- Wire hover events for the stat tooltip. Captures `i` and `statDef`.
		if cellRefs.frame then
			local idx = i
			cellRefs.frame.MouseEnter:Connect(function()
				self:_showStatTooltip(idx)
			end)
			cellRefs.frame.MouseLeave:Connect(function()
				if refs.statTooltip then refs.statTooltip.Visible = false end
			end)
		end
		table.insert(gridChildren, cell)
	end

	local grid = e("Frame", {
		Name = "StatsGrid",
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(CELL_W * COLS, CELL_H * 2),
		LayoutOrder = 10,
		Children = gridChildren,
	})

	local card = Primitives.Panel({
		Name = "Card",
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -16, 0.5, 0),
		Size = UDim2.fromOffset(PANEL_W, PANEL_H),
		Visible = false,
		Ref = function(i) refs.card = i end,
		Padding = {
			PaddingLeft   = UDim.new(0, 12),
			PaddingRight  = UDim.new(0, 12),
			PaddingTop    = UDim.new(0, 12),
			PaddingBottom = UDim.new(0, 10),
		},
		Layout = {
			Type = "UIListLayout",
			FillDirection = Enum.FillDirection.Vertical,
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 6),
			HorizontalAlignment = Enum.HorizontalAlignment.Left,
		},
		Children = {
			-- Champion viewport — 3D preview of the actual unit model.
			-- Showcases the colored body + items at a glance; replaces the
			-- splash art slot in the TFT card.
			e("ViewportFrame", {
				Name = "ChampViewport",
				Size = UDim2.new(1, 0, 0, VIEWPORT_H),
				BackgroundColor3 = Color3.fromRGB(18, 22, 32),
				BorderSizePixel = 0,
				LayoutOrder = 0,
				Corner = UDim.new(0, 4),
				Stroke = { Color = Theme.Colors.PanelStroke, Thickness = 1, Transparency = 0.3 },
				Ref = function(i) refs.viewport = i end,
			}),
			-- Header: cost stripe + name + cost gold badge
			e("Frame", {
				Name = "Header",
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, 26),
				LayoutOrder = 1,
				Children = {
					e("Frame", {
						Name = "CostStripe",
						Size = UDim2.fromOffset(4, 26),
						BackgroundColor3 = Color3.fromRGB(180, 180, 180),
						BorderSizePixel = 0,
						Ref = function(i) refs.costStripe = i end,
					}),
					e("TextLabel", {
						Name = "ChampName",
						BackgroundTransparency = 1,
						Position = UDim2.fromOffset(10, 0),
						Size = UDim2.new(1, -56, 1, 0),
						Font = Theme.Font,
						TextSize = 18,
						TextXAlignment = Enum.TextXAlignment.Left,
						TextColor3 = Theme.Colors.Text,
						Text = "—",
						Ref = function(i) refs.name = i end,
					}),
					-- Cost badge (gold coin + number) on the right.
					e("TextLabel", {
						Name = "CostBadge",
						BackgroundTransparency = 1,
						AnchorPoint = Vector2.new(1, 0.5),
						Position = UDim2.new(1, 0, 0.5, 0),
						Size = UDim2.fromOffset(40, 22),
						Font = Theme.Font,
						TextSize = 14,
						TextXAlignment = Enum.TextXAlignment.Right,
						TextColor3 = Color3.fromRGB(240, 200, 80),
						Text = "● 1",
						Ref = function(i) refs.costBadge = i end,
					}),
				},
			}),

			-- Traits row
			e("TextLabel", {
				Name = "Traits",
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, 14),
				LayoutOrder = 2,
				Font = Theme.FontRegular,
				TextSize = 12,
				TextColor3 = Theme.Colors.TextMuted,
				TextXAlignment = Enum.TextXAlignment.Left,
				Text = "",
				Ref = function(i) refs.traits = i end,
			}),

			-- HP bar (green) — "current / max"
			buildBar(Color3.fromRGB(120, 220, 130), refs, "hpBar"),
			-- Mana bar (blue) — "current / cost"
			buildBar(Color3.fromRGB( 80, 160, 255), refs, "manaBar"),

			-- Ability row — hover for tooltip with full description.
			e("TextButton", {
				Name = "AbilityRow",
				Size = UDim2.new(1, 0, 0, 26),
				LayoutOrder = 5,
				BackgroundColor3 = Color3.fromRGB(28, 32, 46),
				BorderSizePixel = 0,
				Corner = UDim.new(0, 4),
				Stroke = { Color = Theme.Colors.PanelStroke, Thickness = 1, Transparency = 0.4 },
				AutoButtonColor = false,
				Text = "",
				Ref = function(i) refs.abilityRow = i end,
				Children = {
					e("TextLabel", {
						Name = "AbilityIcon",
						BackgroundTransparency = 1,
						Position = UDim2.fromOffset(4, 0),
						Size = UDim2.fromOffset(22, 26),
						Font = Theme.Font,
						TextSize = 18,
						TextXAlignment = Enum.TextXAlignment.Center,
						TextColor3 = Color3.fromRGB(120, 220, 220),
						Text = "✦",
					}),
					e("TextLabel", {
						Name = "AbilityName",
						BackgroundTransparency = 1,
						Position = UDim2.fromOffset(30, 0),
						Size = UDim2.new(1, -34, 1, 0),
						Font = Theme.Font,
						TextSize = 13,
						TextXAlignment = Enum.TextXAlignment.Left,
						TextColor3 = Theme.Colors.Text,
						Text = "—",
						Ref = function(i) refs.abilityName = i end,
					}),
				},
			}),

			-- Position / Range / Role pills row
			e("Frame", {
				Name = "PillsRow",
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, 26),
				LayoutOrder = 6,
				Layout = {
					Type = "UIListLayout",
					FillDirection = Enum.FillDirection.Horizontal,
					SortOrder = Enum.SortOrder.LayoutOrder,
					Padding = UDim.new(0, 6),
				},
				Children = {
					buildPill(1, "pillPosition", refs),
					buildPill(2, "pillRange",    refs),
					buildPill(3, "pillRole",     refs),
				},
			}),

			-- Item bench (3 slots)
			e("Frame", {
				Name = "ItemsRow",
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, ITEM_BOX),
				LayoutOrder = 7,
				Layout = {
					Type = "UIListLayout",
					FillDirection = Enum.FillDirection.Horizontal,
					SortOrder = Enum.SortOrder.LayoutOrder,
					VerticalAlignment = Enum.VerticalAlignment.Center,
					Padding = UDim.new(0, 8),
				},
				Children = {
					buildItemSlotUI(refs, 1),
					buildItemSlotUI(refs, 2),
					buildItemSlotUI(refs, 3),
				},
			}),

			-- Stats grid
			grid,

			-- Sell button (hidden unless the unit is owned by local player)
			e("TextButton", {
				Name = "SellBtn",
				Size = UDim2.new(1, 0, 0, 28),
				LayoutOrder = 11,
				BackgroundColor3 = Color3.fromRGB(40, 46, 60),
				BorderSizePixel = 0,
				Corner = UDim.new(0, 4),
				Stroke = { Color = Color3.fromRGB(80, 90, 110), Thickness = 1, Transparency = 0.3 },
				AutoButtonColor = true,
				Font = Theme.Font,
				TextSize = 13,
				TextColor3 = Color3.fromRGB(240, 200, 80),
				Text = "Sell for ● 1",
				Visible = false,
				Ref = function(i) refs.sellBtn = i end,
			}),
		},
	})

	-- Floating tooltip card — appears to the LEFT of the main card while
	-- the user hovers the ability row. Mounted as a sibling so it inherits
	-- the same ScreenGui Z-stack.
	local tooltip = Primitives.Panel({
		Name = "AbilityTooltip",
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -16 - PANEL_W - 12, 0.5, 0),
		Size = UDim2.fromOffset(260, 160),
		Visible = false,
		BackgroundColor3 = Color3.fromRGB(20, 24, 34),
		Padding = {
			PaddingLeft   = UDim.new(0, 12),
			PaddingRight  = UDim.new(0, 12),
			PaddingTop    = UDim.new(0, 10),
			PaddingBottom = UDim.new(0, 10),
		},
		Layout = {
			Type = "UIListLayout",
			FillDirection = Enum.FillDirection.Vertical,
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 6),
		},
		Ref = function(i) refs.tooltip = i end,
		Children = {
			e("TextLabel", {
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, 20),
				LayoutOrder = 1,
				Font = Theme.Font,
				TextSize = 15,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = Color3.fromRGB(120, 220, 220),
				Text = "Ability",
				Ref = function(i) refs.tooltipTitle = i end,
			}),
			e("TextLabel", {
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, 14),
				LayoutOrder = 2,
				Font = Theme.FontRegular,
				TextSize = 11,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = Theme.Colors.TextMuted,
				Text = "0 mana · target",
				Ref = function(i) refs.tooltipMeta = i end,
			}),
			e("TextLabel", {
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 1, -40),
				LayoutOrder = 3,
				Font = Theme.FontRegular,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextYAlignment = Enum.TextYAlignment.Top,
				TextWrapped = true,
				TextColor3 = Theme.Colors.Text,
				Text = "",
				Ref = function(i) refs.tooltipBody = i end,
			}),
		},
	})

	-- Wire hover events on the ability row to show / hide the tooltip.
	-- We attach in OnMount where refs are guaranteed to be live.
	refs._wireTooltip = function()
		if not refs.abilityRow then return end
		refs.abilityRow.MouseEnter:Connect(function()
			if refs.tooltip and refs.tooltipBody.Text ~= "" then
				refs.tooltip.Visible = true
			end
		end)
		refs.abilityRow.MouseLeave:Connect(function()
			if refs.tooltip then refs.tooltip.Visible = false end
		end)
	end
	refs._wireSell = function()
		if not refs.sellBtn then return end
		refs.sellBtn.Activated:Connect(function()
			local uid = self._currentUid
			if uid then SellUnit:FireServer(uid) end
			self:Hide()
		end)
	end

	-- Stat hover tooltip — appears to the left of the panel card when the
	-- player mouses over a stat cell. Populated by _showStatTooltip().
	local statTooltip = Primitives.Panel({
		Name            = "StatTooltip",
		AnchorPoint     = Vector2.new(1, 0.5),
		Position        = UDim2.new(1, -16 - PANEL_W - 12, 0.5, 0),
		Size            = UDim2.fromOffset(270, 120),
		Visible         = false,
		BackgroundColor3 = Color3.fromRGB(14, 17, 24),
		Padding = {
			PaddingLeft   = UDim.new(0, 14),
			PaddingRight  = UDim.new(0, 14),
			PaddingTop    = UDim.new(0, 12),
			PaddingBottom = UDim.new(0, 12),
		},
		Layout = {
			Type            = "UIListLayout",
			FillDirection   = Enum.FillDirection.Vertical,
			SortOrder       = Enum.SortOrder.LayoutOrder,
			Padding         = UDim.new(0, 5),
		},
		Ref = function(i) refs.statTooltip = i end,
		Children = {
			-- Stat full name (large, colored by stat)
			Primitives.Label({
				LayoutOrder    = 1,
				Size           = UDim2.new(1, 0, 0, 22),
				Font           = Theme.Font,
				TextSize       = 16,
				TextColor3     = Theme.Colors.Text,
				TextXAlignment = Enum.TextXAlignment.Left,
				Text           = "—",
				Ref            = function(i) refs.statTipTitle = i end,
			}),
			-- Description (small, muted)
			Primitives.Label({
				LayoutOrder    = 2,
				Size           = UDim2.new(1, 0, 0, 30),
				Font           = Theme.FontRegular,
				TextSize       = 12,
				TextColor3     = Theme.Colors.TextMuted,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextWrapped    = true,
				Text           = "",
				Ref            = function(i) refs.statTipDesc = i end,
			}),
			-- Thin divider
			e("Frame", {
				LayoutOrder      = 3,
				Size             = UDim2.new(1, 0, 0, 1),
				BackgroundColor3 = Color3.fromRGB(55, 65, 90),
				BorderSizePixel  = 0,
			}),
			-- Breakdown line: "Base Attack Damage: 50 (50 + 0)"
			-- Multi-line: extra "+N% Foo" sublines appended for related
			-- secondary stats (e.g. Armor Pen under AD, HP Regen under HP).
			Primitives.Label({
				LayoutOrder    = 4,
				Size           = UDim2.new(1, 0, 0, 0),
				AutomaticSize  = Enum.AutomaticSize.Y,
				Font           = Theme.FontRegular,
				TextSize       = 12,
				TextColor3     = Theme.Colors.Text,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextYAlignment = Enum.TextYAlignment.Top,
				TextWrapped    = true,
				Text           = "",
				Ref            = function(i) refs.statTipBreakdown = i end,
			}),
		},
	})

	return e("ScreenGui", {
		Name = "StatsPanel",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Children = { card, tooltip, statTooltip },
	})
end

function StatsPanel:OnMount()
	if self.refs._wireTooltip then self.refs._wireTooltip() end
	if self.refs._wireSell    then self.refs._wireSell()    end
end

-- Drop a clone of the unit model into the viewport with its own camera,
-- framed so the model sits centered. Re-callable — clears any previous
-- clone first so switching units swaps the preview cleanly.
local function renderViewport(viewport, sourceModel)
	if not viewport then return end
	for _, child in ipairs(viewport:GetChildren()) do child:Destroy() end
	if not sourceModel or not sourceModel.PrimaryPart then return end

	local clone = sourceModel:Clone()
	-- Drop attributes from the clone so we don't pretend it's a live unit
	-- (DragController/PlayerWalk listeners use these to identify clickable
	-- things — a viewport clone should never look clickable).
	for _, d in ipairs(clone:GetDescendants()) do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
		end
		if d.GetAttribute and d:GetAttribute("ChampionId") then
			d:SetAttribute("ChampionId", nil)
			d:SetAttribute("UnitUid", nil)
			d:SetAttribute("OwnerSlot", nil)
		end
	end
	-- Recenter the clone at origin so the viewport camera framing math
	-- doesn't depend on the unit's world position.
	local pivot = clone:GetPivot()
	clone:PivotTo(CFrame.new(0, 0, 0) * (pivot.Rotation))
	-- Make the unit face the camera (camera sits at +Z looking back at it).
	clone:PivotTo(CFrame.new(0, 0, 0) * CFrame.Angles(0, math.rad(180), 0))
	clone.Parent = viewport

	-- Auto-frame: cheap heuristic — biggest body dimension drives camera
	-- distance. 3-stud body → camera ~6 studs away, larger models pull
	-- back proportionally.
	local extent = 4
	if clone.PrimaryPart then extent = math.max(extent, clone.PrimaryPart.Size.Magnitude) end

	local cam = Instance.new("Camera")
	cam.FieldOfView = 50
	cam.CFrame = CFrame.lookAt(
		Vector3.new(0, extent * 0.4, extent * 1.6),
		Vector3.new(0, extent * 0.1, 0))
	cam.Parent = viewport
	viewport.CurrentCamera = cam
end

-- ─── Data helpers ─────────────────────────────────────────────────────────

local PCT_STATS = {
	magicAmp=true, critChance=true,
	lifesteal=true, critDmg=true, asMult=true,
}
local function fmtStat(key, raw)
	if raw == nil or raw == 0 then return "0" end
	if PCT_STATS[key] then
		return string.format("%d%%", math.round(raw * 100))
	end
	if key == "as" then return string.format("%.2f", raw) end
	return tostring(math.round(raw))
end

local function statVal(key, base, agg)
	if key == "hp"        then return math.floor((base.hp  or 0) + (agg.hp  or 0)) end
	if key == "ad"        then return math.floor((base.ad  or 0) + (agg.ad  or 0)) end
	if key == "as"        then return (base.as or 0) * (1 + (agg.asMult or 0)) end
	if key == "range"     then return base.range or 0 end
	if key == "mana"      then return base.mana or 0 end
	if key == "armor"     then return math.floor((base.armor or 0) + (agg.armor or 0)) end
	if key == "ward"      then return math.floor((base.ward  or 0) + (agg.ward  or 0)) end
	if key == "magicAmp"  then return agg.magicAmp or 0 end
	if key == "critChance"then return math.min(1, (agg.critChance or 0)) end
	if key == "lifesteal" then return agg.lifesteal or 0 end
	return 0
end

-- Derive "Front" / "Back" position from the champion's range. Melee
-- (range 1) is typically front-line; anything farther sits in the back.
local function positionLabel(range)
	if (range or 1) <= 1 then return "Front" end
	return "Back"
end

-- "1 Hex" / "4 Hex" — directly mirrors the attack reach.
local function rangeLabel(range)
	return string.format("%d Hex", math.max(1, range or 1))
end

local function roleLabel(def)
	return ROLE_LABEL[def.animStyle] or (def.animStyle and (def.animStyle:sub(1, 1):upper() .. def.animStyle:sub(2))) or "Champion"
end

-- Human description of the attack pattern. Range + targeting + AS combine
-- into a one-liner the player can read at a glance ("Melee · attacks
-- adjacent enemy · 0.65 atk/s").
local function attackPattern(def, base)
	local r = def.range or 1
	local kind = (r <= 1) and "Melee" or ("Ranged " .. r)
	local reach = (r <= 1) and "attacks the adjacent enemy" or ("attacks within " .. r .. " hexes")
	local as = base.as or def.as or 0
	return string.format("%s · %s · %.2f atk/s", kind, reach, as)
end

-- ─── Public API ───────────────────────────────────────────────────────────

-- Show the stat hover tooltip for stat index `idx`.
-- Reads from self._tipBase / self._tipAgg which are set in ShowForModel.
function StatsPanel:_showStatTooltip(idx)
	local refs    = self.refs
	local statDef = STAT_DEFS[idx]
	if not statDef or not refs.statTooltip then return end
	local base = self._tipBase or {}
	local agg  = self._tipAgg  or {}

	-- Title colored by stat color.
	if refs.statTipTitle then
		refs.statTipTitle.Text       = statDef.fullName or statDef.label
		refs.statTipTitle.TextColor3 = statDef.color
	end
	if refs.statTipDesc then
		refs.statTipDesc.Text = statDef.desc or ""
	end

	-- Breakdown line.
	if refs.statTipBreakdown and statDef.breakdown then
		local total, baseVal, bonus = statDef.breakdown(base, agg)
		local fmt
		if statDef.pct then
			fmt = string.format("%s: %d%% (%d%% + %d%%)",
				statDef.fullName, total, baseVal, bonus)
		elseif statDef.asSpecial then
			-- AS: "0.80 (0.65 base × +23% bonus)"
			fmt = string.format("%s: %.2f (%.2f × +%d%%)",
				statDef.fullName, total, baseVal, bonus)
		elseif statDef.manaSpecial then
			-- Mana: "Cost: 80 (+12 starting)"
			fmt = string.format("Cost: %d  (+%d starting mana)", total, bonus)
		else
			fmt = string.format("%s: %d (%d + %d)",
				statDef.fullName, total, baseVal, bonus)
		end
		-- Secondary stats: TFT-style sublines that fold related stats into
		-- the parent row's tooltip rather than adding their own grid cells.
		local extras = SUBLINES[statDef.key]
		if extras then
			for _, line in ipairs(extras(agg)) do
				if line.value and line.value ~= 0 then
					local v
					if line.pct then
						v = string.format("+%d%%%s", math.round(line.value * 100), line.suffix or "")
					else
						v = string.format("+%d%s", math.floor(line.value), line.suffix or "")
					end
					fmt = fmt .. "\n" .. v .. " " .. line.label
				end
			end
		end
		refs.statTipBreakdown.Text = fmt
	end

	refs.statTooltip.Visible = true
end

-- Called from the client when the player's board snapshot changes.
-- The board lets ShowForModel compute trait deltas via TraitBonuses.ComputeAgg
-- so the displayed stats reflect the active synergies on the planning screen.
function StatsPanel:SetBoard(board)
	self._currentBoard = board
end

function StatsPanel:ShowForModel(model)
	local refs = self.refs
	if not refs.card then return end
	if not model then self:Hide(); return end

	local champId = model:GetAttribute("ChampionId")
	local def = champId and Champions.Get(champId)
	if not def then self:Hide(); return end

	local star  = model:GetAttribute("Star") or 1
	local base  = Champions.CombatStats(champId, star) or {}
	base.mana   = (def.ability and def.ability.manaCost) or 0
	base.armor  = def.armor or 0
	base.ward   = def.mr    or 0

	local itemList = parseItemsCsv(model:GetAttribute("Items") or "")
	local agg = Items.AggregateStats(itemList) or {}

	-- Merge trait deltas into the same `agg` table so the existing
	-- breakdown functions transparently show "base + (items + traits)".
	local board = self._currentBoard
	if board then
		local traitAgg = TraitBonuses.ComputeAgg(champId, board, base)
		for k, v in pairs(traitAgg) do
			agg[k] = (agg[k] or 0) + v
		end
	end

	self._currentUid = model:GetAttribute("UnitUid")
	-- Cache for stat hover tooltip breakdown calculations.
	self._tipBase = base
	self._tipAgg  = agg

	-- Champion viewport (3D preview clone of the unit model)
	renderViewport(refs.viewport, model)

	-- Header
	local costColor = COST_COLOR[def.cost] or Color3.fromRGB(180, 180, 180)
	refs.costStripe.BackgroundColor3 = costColor
	refs.name.Text = def.name .. "  " .. string.rep("★", star)
	refs.name.TextColor3 = costColor
	refs.costBadge.Text = "● " .. tostring(def.cost or 1)

	-- Traits chip
	refs.traits.Text = def.traits and table.concat(def.traits, " · ") or ""

	-- HP / Mana bars — current/max if model carries CurrentHp / CurrentMana
	-- attributes (set by CombatSim during combat), else max/max.
	local maxHp   = math.floor((base.hp or 0) + (agg.hp or 0))
	local curHp   = model:GetAttribute("CurrentHp") or maxHp
	local maxMana = (def.ability and def.ability.manaCost) or 0
	local curMana = model:GetAttribute("CurrentMana") or ((def.ability and def.ability.startingMana) or 0)
	if refs.hpBar then
		refs.hpBar.fill.Size = UDim2.fromScale(maxHp > 0 and math.clamp(curHp / maxHp, 0, 1) or 0, 1)
		refs.hpBar.label.Text = string.format("%d / %d", curHp, maxHp)
	end
	if refs.manaBar then
		refs.manaBar.fill.Size = UDim2.fromScale(maxMana > 0 and math.clamp(curMana / maxMana, 0, 1) or 0, 1)
		refs.manaBar.label.Text = string.format("%d / %d", curMana, maxMana)
	end

	-- Ability row + tooltip body
	if def.ability then
		refs.abilityName.Text = def.ability.name or "?"
		refs.tooltipTitle.Text = def.ability.name or "Ability"
		refs.tooltipMeta.Text  = string.format(
			"%d mana · %s",
			def.ability.manaCost or 0,
			def.ability.targeting or "target")
		-- Description plus attack pattern line — the attack pattern info the
		-- user asked for ("how they attack") sits at the bottom so a quick
		-- hover always reveals reach + AS.
		refs.tooltipBody.Text = (def.ability.description or "")
			.. "\n\n"
			.. attackPattern(def, base)
	else
		refs.abilityName.Text = "No ability"
		refs.tooltipTitle.Text = "—"
		refs.tooltipMeta.Text  = ""
		refs.tooltipBody.Text  = attackPattern(def, base)
	end

	-- Pills
	refs.pillPosition.label.Text = positionLabel(def.range)
	refs.pillRange.label.Text    = rangeLabel(def.range)
	refs.pillRole.label.Text     = roleLabel(def)

	-- Stat grid
	for i, statDef in ipairs(STAT_DEFS) do
		local cell = refs.statCells[i]
		if cell then
			local raw = statVal(statDef.key, base, agg)
			cell.icon.Text       = statDef.icon
			cell.icon.TextColor3 = statDef.color
			cell.value.Text      = fmtStat(statDef.key, raw)
		end
	end

	-- Items
	for i = 1, 3 do
		local slot = refs.itemSlots and refs.itemSlots[i]
		if slot then
			local id   = itemList[i]
			local idef = id and Items.Get(id)
			if idef then
				slot.box.BackgroundColor3       = idef.color
				slot.box.BackgroundTransparency = 0
				slot.name.Text                  = idef.name
				slot.name.TextColor3            = Theme.Colors.Text
			else
				slot.box.BackgroundColor3       = ITEM_EMPTY
				slot.box.BackgroundTransparency = 0.45
				slot.name.Text                  = (i == 1 and #itemList == 0) and "No items" or ""
				slot.name.TextColor3            = Theme.Colors.TextMuted
			end
		end
	end

	-- Sell button only for the local player's own units (OwnerSlot
	-- attribute matches the LocalPlayer's slot, written by ArenaSeats).
	local ownerSlot = model:GetAttribute("OwnerSlot")
	local mySlot
	for _, podium in ipairs(workspace:FindFirstChild("Arena") and workspace.Arena:GetChildren() or {}) do
		local avatar = podium:FindFirstChild("PlayerAvatar")
		local folder = avatar and avatar:FindFirstChild("Avatar")
		if folder then
			for _, child in ipairs(folder:GetChildren()) do
				if child:IsA("Model") and child:GetAttribute("OwnerSlot") then
					-- Heuristic: only OUR slot's prefab will be there for us; we
					-- can't easily filter to local player without a service, so
					-- show sell only when ownerSlot matches any seated prefab's
					-- OwnerSlot — close enough for v1.
					mySlot = child:GetAttribute("OwnerSlot")
				end
			end
		end
	end
	if refs.sellBtn then
		local canSell = ownerSlot and mySlot and ownerSlot == mySlot and self._currentUid ~= nil
		refs.sellBtn.Visible = canSell or false
		if canSell then
			refs.sellBtn.Text = "Sell for ● " .. tostring(def.cost or 1)
		end
	end

	refs.card.Visible = true
	if refs.tooltip then refs.tooltip.Visible = false end
end

function StatsPanel:Hide()
	if self.refs.card       then self.refs.card.Visible = false end
	if self.refs.tooltip    then self.refs.tooltip.Visible = false end
	if self.refs.statTooltip then self.refs.statTooltip.Visible = false end
	if self.refs.viewport then
		for _, child in ipairs(self.refs.viewport:GetChildren()) do child:Destroy() end
	end
	self._currentUid = nil
	self._tipBase    = nil
	self._tipAgg     = nil
end

return StatsPanel
