--[[
	StatueTooltip — small mouse-following tooltip shown while the cursor is
	over an in-world statue (augment orb or patron pedestal).

	TFT reference: hovering an augment icon in the HUD pops a compact card
	near the cursor with name + description. Same idea here, except the
	"icon" is the in-world statue rather than a HUD chip.

	API:
	  :ShowAugments(augmentIds)   -- table of augment id strings
	  :ShowPatron(godId)          -- god id from SpaceGods.Defs
	  :Hide()

	The panel tracks the mouse each RenderStepped while Enabled. Anchoring
	is bottom-right of the cursor, with a screen-edge clamp so it never
	clips off.
--]]

local Players           = game:GetService("Players")
local UserInputService  = game:GetService("UserInputService")
local RunService        = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local Augments  = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Augments"))
local SpaceGods = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("SpaceGods"))

local StatueTooltip = Component.extend("StatueTooltip")
Component.bindNew(StatueTooltip)

local PANEL_W = 280
local CURSOR_OFFSET = Vector2.new(18, 18)      -- bottom-right of cursor
local MAX_AUG_ROWS = 3                          -- TFT caps at 3 augments

local RARITY_COLOR = {
	silver    = Color3.fromRGB(180, 195, 215),
	gold      = Color3.fromRGB(255, 196,  64),
	prismatic = Color3.fromRGB(200, 130, 255),
}

local function tupleColor(t)
	if typeof(t) == "table" and #t >= 3 then
		return Color3.fromRGB(t[1], t[2], t[3])
	end
	return Theme.Colors.Accent
end

-- Build a single augment row (icon + name + 2-line desc). Returns the
-- frame plus a refs table so :ShowAugments can repopulate without
-- re-rendering the whole tooltip.
local function buildAugmentRow(i)
	local r = {}
	local row = e("Frame", {
		LayoutOrder = i,
		Size = UDim2.new(1, 0, 0, 56),
		BackgroundColor3 = Color3.fromRGB(20, 24, 36),
		BorderSizePixel = 0,
		Corner = UDim.new(0, 4),
		Visible = false,
		Ref = function(inst) r.frame = inst end,
		Children = {
			-- Rarity stripe.
			e("Frame", {
				Size = UDim2.fromOffset(3, 56),
				BackgroundColor3 = RARITY_COLOR.silver,
				BorderSizePixel = 0,
				Ref = function(inst) r.stripe = inst end,
			}),
			-- Icon.
			e("TextLabel", {
				Position = UDim2.fromOffset(10, 6),
				Size = UDim2.fromOffset(28, 28),
				BackgroundTransparency = 1,
				Font = Enum.Font.GothamBold,
				TextSize = 22,
				TextColor3 = Theme.Colors.Accent,
				Text = "?",
				Ref = function(inst) r.icon = inst end,
			}),
			-- Name.
			e("TextLabel", {
				Position = UDim2.fromOffset(44, 4),
				Size = UDim2.new(1, -48, 0, 16),
				BackgroundTransparency = 1,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = Theme.Colors.Text,
				Text = "",
				Ref = function(inst) r.name = inst end,
			}),
			-- Description.
			e("TextLabel", {
				Position = UDim2.fromOffset(44, 22),
				Size = UDim2.new(1, -48, 0, 30),
				BackgroundTransparency = 1,
				Font = Enum.Font.Gotham,
				TextSize = 11,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextYAlignment = Enum.TextYAlignment.Top,
				TextWrapped = true,
				TextColor3 = Theme.Colors.TextMuted,
				Text = "",
				Ref = function(inst) r.desc = inst end,
			}),
		},
	})
	return row, r
end

function StatueTooltip:Render()
	local refs = self.refs
	refs.augRows = {}

	-- Augment list section.
	local augRowFrames = {}
	for i = 1, MAX_AUG_ROWS do
		local row, rowRefs = buildAugmentRow(i)
		refs.augRows[i] = rowRefs
		table.insert(augRowFrames, row)
	end

	local augSection = e("Frame", {
		LayoutOrder = 2,
		BackgroundTransparency = 1,
		AutomaticSize = Enum.AutomaticSize.Y,
		Size = UDim2.new(1, 0, 0, 0),
		Visible = false,
		Ref = function(inst) refs.augSection = inst end,
		Layout = {
			Type = "UIListLayout",
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 4),
		},
		Children = augRowFrames,
	})

	local augEmpty = Primitives.Label({
		LayoutOrder = 3,
		Text = "No augments yet.",
		TextSize = 12,
		TextColor3 = Theme.Colors.TextMuted,
		TextXAlignment = Enum.TextXAlignment.Center,
		Size = UDim2.new(1, 0, 0, 18),
		Visible = false,
		Ref = function(inst) refs.augEmpty = inst end,
	})

	-- Patron section.
	local patronSection = e("Frame", {
		LayoutOrder = 2,
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 78),
		Visible = false,
		Ref = function(inst) refs.patronSection = inst end,
		Children = {
			e("TextLabel", {
				BackgroundTransparency = 1,
				Position = UDim2.fromOffset(0, 0),
				Size = UDim2.new(1, 0, 0, 20),
				Font = Enum.Font.GothamBold,
				TextSize = 15,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = Theme.Colors.Text,
				Text = "—",
				Ref = function(inst) refs.godName = inst end,
			}),
			e("TextLabel", {
				BackgroundTransparency = 1,
				Position = UDim2.fromOffset(0, 20),
				Size = UDim2.new(1, 0, 0, 14),
				Font = Enum.Font.Gotham,
				TextSize = 11,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = Theme.Colors.TextMuted,
				Text = "",
				Ref = function(inst) refs.godTitle = inst end,
			}),
			e("TextLabel", {
				BackgroundTransparency = 1,
				Position = UDim2.fromOffset(0, 38),
				Size = UDim2.new(1, 0, 0, 40),
				Font = Enum.Font.Gotham,
				TextSize = 11,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextYAlignment = Enum.TextYAlignment.Top,
				TextWrapped = true,
				TextColor3 = Color3.fromRGB(200, 205, 220),
				Text = "",
				Ref = function(inst) refs.godBoon = inst end,
			}),
		},
	})

	local card = Primitives.Panel({
		Name = "StatueTooltipPanel",
		AnchorPoint = Vector2.new(0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		Size = UDim2.fromOffset(PANEL_W, 0),
		BackgroundColor3 = Color3.fromRGB(16, 20, 30),
		Ref = function(inst) refs.card = inst end,
		Padding = {
			PaddingLeft   = UDim.new(0, 10),
			PaddingRight  = UDim.new(0, 10),
			PaddingTop    = UDim.new(0, 8),
			PaddingBottom = UDim.new(0, 8),
		},
		Layout = {
			Type = "UIListLayout",
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 6),
		},
		Children = {
			-- Title bar.
			Primitives.Label({
				LayoutOrder = 1,
				Text = "—",
				Font = Theme.Font,
				TextSize = 13,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = Theme.Colors.Accent,
				Size = UDim2.new(1, 0, 0, 16),
				Ref = function(inst) refs.heading = inst end,
			}),
			augSection,
			augEmpty,
			patronSection,
		},
	})

	return e("ScreenGui", {
		Name = "StatueTooltip",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 60,
		Enabled = false,
		Ref = function(inst) refs.root = inst end,
		Children = { card },
	})
end

-- Re-position the panel to follow the cursor each frame. Clamped to screen
-- bounds so it never clips when the orb is near the edge.
local function trackMouse(self)
	if not self.refs.root or not self.refs.root.Enabled then return end
	if not self.refs.card then return end

	local mouse = UserInputService:GetMouseLocation()
	local panelSize = self.refs.card.AbsoluteSize
	local viewport = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize
		or Vector2.new(1920, 1080)

	local x = mouse.X + CURSOR_OFFSET.X
	local y = mouse.Y + CURSOR_OFFSET.Y
	-- Flip to the left of the cursor if we'd run off the right edge.
	if x + panelSize.X > viewport.X - 8 then
		x = mouse.X - panelSize.X - CURSOR_OFFSET.X
	end
	-- Flip above the cursor if we'd run off the bottom edge.
	if y + panelSize.Y > viewport.Y - 8 then
		y = mouse.Y - panelSize.Y - CURSOR_OFFSET.Y
	end
	x = math.max(8, x)
	y = math.max(8, y)
	self.refs.card.Position = UDim2.fromOffset(x, y)
end

function StatueTooltip:OnMount()
	self:Track(RunService.RenderStepped:Connect(function()
		trackMouse(self)
	end))
end

function StatueTooltip:ShowAugments(augmentIds)
	local refs = self.refs
	if not refs.root then return end
	augmentIds = augmentIds or {}

	refs.heading.Text = string.format("★  ACTIVE AUGMENTS  (%d)", #augmentIds)
	refs.augSection.Visible = true
	refs.patronSection.Visible = false

	local any = false
	for i = 1, MAX_AUG_ROWS do
		local rr = refs.augRows[i]
		local id = augmentIds[i]
		local def = id and Augments.Get(id)
		if rr then
			if def then
				any = true
				local rarityColor = RARITY_COLOR[def.rarity] or RARITY_COLOR.silver
				local accentColor = tupleColor(def.color)
				rr.stripe.BackgroundColor3 = rarityColor
				rr.icon.Text = def.icon or "?"
				rr.icon.TextColor3 = accentColor
				rr.name.Text = def.name or id
				rr.name.TextColor3 = rarityColor
				rr.desc.Text = Augments.FormatDescription(def)
				rr.frame.Visible = true
			else
				rr.frame.Visible = false
			end
		end
	end
	refs.augEmpty.Visible = not any
	refs.root.Enabled = true
	trackMouse(self)   -- snap into place immediately, no first-frame flash
end

function StatueTooltip:ShowPatron(godId)
	local refs = self.refs
	if not refs.root then return end
	local def = godId and SpaceGods.Get(godId)

	refs.heading.Text = "✦  PATRON GOD"
	refs.augSection.Visible = false
	refs.augEmpty.Visible = false
	refs.patronSection.Visible = true

	if def then
		local color = tupleColor(def.color)
		refs.godName.Text = string.upper(def.name or "?")
		refs.godName.TextColor3 = color
		refs.godTitle.Text = def.title or ""
		refs.godBoon.Text = (def.boon and def.boon.desc) or ""
	else
		refs.godName.Text = "—"
		refs.godName.TextColor3 = Theme.Colors.TextMuted
		refs.godTitle.Text = "No patron yet"
		refs.godBoon.Text = ""
	end
	refs.root.Enabled = true
	trackMouse(self)
end

function StatueTooltip:Hide()
	if self.refs.root then self.refs.root.Enabled = false end
end

return StatueTooltip
