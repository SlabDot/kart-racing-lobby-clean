--[[
	TraitTooltip — hover card shown next to the Traits rail.

	Public API:
	  :Show(traitName, count, anchorY)  -- anchorY is the row's screen-space Y center
	  :Hide()
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))
local Layout     = require(Framework:WaitForChild("Layout"))

local Traits = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Traits"))

-- The rail sits at x=80, width=190 → its right edge is x=270. Park the
-- tooltip a small gap further right.
local LEFT_X  = 280
local PANEL_W = 280

local CATEGORY_LABEL = {
	origin    = "Origin",
	class     = "Class",
	singleton = "Unique",
}

local function cleanDesc(text)
	if not text then return "" end
	text = text:gsub("&nbsp;", " ")
	text = text:gsub("@[^@]+@", "?")
	text = text:gsub("{{[^}]+}}", "")
	text = text:gsub("%s+", " ")
	return text:match("^%s*(.-)%s*$")
end

local TraitTooltip = Component.extend("TraitTooltip")
Component.bindNew(TraitTooltip)

function TraitTooltip:Render()
	local refs = self.refs

	local card = Primitives.Panel({
		Name = "TraitTooltipCard",
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.fromOffset(LEFT_X, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		Size = UDim2.fromOffset(PANEL_W, 0),
		Visible = false,
		ZIndex = 40,
		Ref = function(i) refs.card = i end,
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
			HorizontalAlignment = Enum.HorizontalAlignment.Left,
		},
		Children = {
			-- Header: name (left) + category chip (right).
			e("Frame", {
				LayoutOrder = 1,
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, 20),
				Children = {
					e("TextLabel", {
						BackgroundTransparency = 1,
						Size = UDim2.new(0.7, 0, 1, 0),
						Font = Theme.Font,
						TextSize = 15,
						TextXAlignment = Enum.TextXAlignment.Left,
						TextColor3 = Theme.Colors.Text,
						Text = "",
						Ref = function(i) refs.name = i end,
					}),
					e("TextLabel", {
						BackgroundTransparency = 1,
						Position = UDim2.new(0.7, 0, 0, 0),
						Size = UDim2.new(0.3, 0, 1, 0),
						Font = Theme.FontRegular,
						TextSize = 11,
						TextXAlignment = Enum.TextXAlignment.Right,
						TextColor3 = Theme.Colors.TextMuted,
						Text = "",
						Ref = function(i) refs.category = i end,
					}),
				},
			}),
			-- Description (wraps).
			e("TextLabel", {
				LayoutOrder = 2,
				BackgroundTransparency = 1,
				AutomaticSize = Enum.AutomaticSize.Y,
				Size = UDim2.new(1, 0, 0, 0),
				Font = Theme.FontRegular,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextYAlignment = Enum.TextYAlignment.Top,
				TextWrapped = true,
				TextColor3 = Theme.Colors.Text,
				Text = "",
				Ref = function(i) refs.desc = i end,
			}),
			-- Tier breakpoint ladder (rendered each Show()).
			e("Frame", {
				LayoutOrder = 3,
				BackgroundTransparency = 1,
				AutomaticSize = Enum.AutomaticSize.Y,
				Size = UDim2.new(1, 0, 0, 0),
				Layout = {
					Type = "UIListLayout",
					FillDirection = Enum.FillDirection.Vertical,
					SortOrder = Enum.SortOrder.LayoutOrder,
					Padding = UDim.new(0, 2),
				},
				Ref = function(i) refs.ladder = i end,
			}),
		},
	})

	return e("ScreenGui", {
		Name = "TraitTooltip",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		-- Float above PermanentHUD so the trait detail card isn't clipped
		-- by neighbouring rails (Shop, ItemBench, etc.).
		DisplayOrder = Layout.Z.Tooltip,
		Children = { card },
	})
end

-- Tear down ladder rows from the previous trait before we render this one.
local function clearLadder(parent)
	for _, child in ipairs(parent:GetChildren()) do
		if child:IsA("GuiObject") then child:Destroy() end
	end
end

local function buildLadderRow(threshold, isActive, tierColor, effectText)
	local row = Instance.new("Frame")
	row.BackgroundTransparency = 1
	row.AutomaticSize = Enum.AutomaticSize.Y
	row.Size = UDim2.new(1, 0, 0, 0)

	local dot = Instance.new("Frame")
	dot.Size = UDim2.fromOffset(8, 8)
	dot.Position = UDim2.new(0, 0, 0, 5)
	dot.BorderSizePixel = 0
	dot.BackgroundColor3 = isActive and tierColor or Color3.fromRGB(60, 70, 90)
	Instance.new("UICorner", dot).CornerRadius = UDim.new(1, 0)
	dot.Parent = row

	local breakpoint = Instance.new("TextLabel")
	breakpoint.BackgroundTransparency = 1
	breakpoint.Position = UDim2.new(0, 14, 0, 0)
	breakpoint.Size = UDim2.fromOffset(28, 16)
	breakpoint.Font = Theme.Font
	breakpoint.TextSize = 12
	breakpoint.TextXAlignment = Enum.TextXAlignment.Left
	breakpoint.TextColor3 = isActive and tierColor or Theme.Colors.TextMuted
	breakpoint.Text = string.format("(%d)", threshold)
	breakpoint.Parent = row

	local effect = Instance.new("TextLabel")
	effect.BackgroundTransparency = 1
	effect.Position = UDim2.new(0, 46, 0, 0)
	effect.Size = UDim2.new(1, -46, 0, 0)
	effect.AutomaticSize = Enum.AutomaticSize.Y
	effect.Font = isActive and Theme.Font or Theme.FontRegular
	effect.TextSize = 11
	effect.TextWrapped = true
	effect.TextXAlignment = Enum.TextXAlignment.Left
	effect.TextYAlignment = Enum.TextYAlignment.Top
	effect.TextColor3 = isActive and Theme.Colors.Text or Theme.Colors.TextMuted
	effect.Text = effectText or ""
	effect.Parent = row

	return row
end

function TraitTooltip:Show(traitName, count, anchorY)
	local refs = self.refs
	if not refs.card then return end
	local def = traitName and Traits.Get(traitName)
	if not def then self:Hide(); return end

	count = count or 0
	local tier, nextThreshold = Traits.TierFor(traitName, count)

	-- Header.
	refs.name.Text = traitName
	refs.name.TextColor3 = def.color or Theme.Colors.Text
	refs.category.Text = CATEGORY_LABEL[def.category] or def.category or ""

	refs.desc.Text = cleanDesc(def.description)

	-- Breakpoint ladder. Each threshold = one row; active tier highlighted.
	clearLadder(refs.ladder)
	local effects = def.tierEffects or {}
	for i, threshold in ipairs(def.tiers) do
		local isActive = i <= tier
		local tierColor = Traits.TierColors and Traits.TierColors[i] or Theme.Colors.Accent
		local row = buildLadderRow(threshold, isActive, tierColor, effects[i])
		row.LayoutOrder = i
		row.Parent = refs.ladder
	end

	-- Current count summary line, appended after the ladder.
	local summary = Instance.new("TextLabel")
	summary.LayoutOrder = #def.tiers + 1
	summary.BackgroundTransparency = 1
	summary.Size = UDim2.new(1, 0, 0, 16)
	summary.Font = Theme.Font
	summary.TextSize = 11
	summary.TextXAlignment = Enum.TextXAlignment.Left
	summary.TextColor3 = (tier > 0) and (def.color or Theme.Colors.Accent) or Theme.Colors.TextMuted
	if nextThreshold then
		summary.Text = string.format("You have %d  ·  next tier at %d", count, nextThreshold)
	else
		summary.Text = string.format("You have %d  ·  max tier", count)
	end
	summary.Parent = refs.ladder

	-- Pin the card vertically at the hovered row's Y, clamping into screen bounds
	-- after AutomaticSize has had a chance to compute the panel height.
	if anchorY then
		refs.card.Position = UDim2.fromOffset(LEFT_X, anchorY)
	end

	refs.card.Visible = true
end

function TraitTooltip:Hide()
	if self.refs.card then self.refs.card.Visible = false end
end

return TraitTooltip
