--[[
	AugmentPicker — fullscreen 3-card augment pick overlay.

	Server fires AugmentOffer with:
	  { phase = "open",  augments = [{ id, name, description, rarity, icon, color }], endsAt }
	  { phase = "close", pickedId }

	Clicking a card fires onPick(augmentId) which sends AugmentPick to server.
	After picking, all cards lock and the picked card shows "CHOSEN". The
	overlay auto-hides 1.2s after pick confirmation.
--]]

local Workspace = game:GetService("Workspace")
local RunService = game:GetService("RunService")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))
local Tokens     = require(Framework:WaitForChild("Tokens"))

local AugmentPicker = Component.extend("AugmentPicker")
Component.bindNew(AugmentPicker)
AugmentPicker.SkipResponsiveScale = true  -- full-screen modal: avoid double-shrinking

-- Modal entrance: scale-pop with stagger so the 3 cards land in sequence
-- (Phase 2c "show at steps" ask). Exit fades the whole panel.
AugmentPicker.Transitions = { enter = "FadeScale", exit = "Fade", stagger = 0.06 }

local CARD_W = Tokens.Pick(Tokens.Picker.CardW)
local CARD_H = Tokens.Pick(Tokens.Picker.CardH)

local RARITY_COLOR = {
	silver    = Color3.fromRGB(180, 195, 215),
	gold      = Color3.fromRGB(255, 196,  64),
	prismatic = Color3.fromRGB(200, 130, 255),
}

local function colorFromTuple(t)
	if type(t) == "table" and #t >= 3 then
		return Color3.new(t[1], t[2], t[3])
	end
	return Theme.Colors.Accent
end

local function buildCard(self, layoutOrder)
	local refs = {}
	local card = Primitives.Panel({
		Size = UDim2.fromOffset(CARD_W, CARD_H),
		LayoutOrder = layoutOrder,
		BackgroundColor3 = Color3.fromRGB(22, 26, 40),
		Stroke = { Color = Theme.Colors.PanelStroke, Thickness = 3, Transparency = 0.1 },
		Ref = function(i)
			refs.card = i
			refs.stroke = i:FindFirstChildOfClass("UIStroke")
		end,
		Padding = {
			PaddingTop    = UDim.new(0, 18),
			PaddingBottom = UDim.new(0, 16),
			PaddingLeft   = UDim.new(0, 16),
			PaddingRight  = UDim.new(0, 16),
		},
		Layout = {
			Type = "UIListLayout",
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 10),
			HorizontalAlignment = Enum.HorizontalAlignment.Center,
		},
		Children = {
			-- Rarity badge
			Primitives.Label({
				Text = "SILVER",
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = RARITY_COLOR.silver,
				Size = UDim2.new(1, 0, 0, 14),
				LayoutOrder = 1,
				Ref = function(i) refs.rarity = i end,
			}),
			-- Icon circle
			e("Frame", {
				Size = UDim2.fromOffset(100, 100),
				LayoutOrder = 2,
				BackgroundColor3 = Color3.fromRGB(16, 20, 32),
				BorderSizePixel = 0,
				Corner = UDim.new(1, 0),
				Stroke = { Color = Theme.Colors.PanelStroke, Thickness = 2 },
				Ref = function(i) refs.iconRing = i:FindFirstChildOfClass("UIStroke") end,
				Children = {
					Primitives.Label({
						Text = "?",
						Font = Theme.Font,
						TextSize = 52,
						TextXAlignment = Enum.TextXAlignment.Center,
						TextColor3 = Theme.Colors.Accent,
						Size = UDim2.fromScale(1, 1),
						Ref = function(i) refs.icon = i end,
					}),
				},
			}),
			-- Name
			Primitives.Label({
				Text = "Augment",
				Font = Theme.Font,
				TextSize = 22,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.Text,
				Size = UDim2.new(1, 0, 0, 28),
				LayoutOrder = 3,
				Ref = function(i) refs.title = i end,
			}),
			-- Description
			Primitives.Label({
				Text = "Description.",
				TextSize = 14,
				TextWrapped = true,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextYAlignment = Enum.TextYAlignment.Top,
				TextColor3 = Theme.Colors.TextMuted,
				Size = UDim2.new(1, 0, 0, 64),
				LayoutOrder = 4,
				Ref = function(i) refs.desc = i end,
			}),
			-- Pick button
			Primitives.Button({
				Text = "PICK",
				Size = UDim2.new(1, 0, 0, 44),
				LayoutOrder = 5,
				BackgroundColor3 = Theme.Colors.Accent,
				TextColor3 = Color3.fromRGB(16, 20, 32),
				Ref = function(i) refs.button = i end,
				Events = {
					Activated = function()
						if self._picked then return end
						local id = refs.currentId
						if id and self.props.onPick then self.props.onPick(id) end
					end,
				},
			}),
		},
	})
	return card, refs
end

function AugmentPicker:Render()
	local refs = self.refs
	refs.cards = {}

	-- Mobile stacks the cards vertically so they fit in the narrow viewport
	-- without overflowing horizontally; desktop keeps the original row.
	local stackVertical = (Tokens.Pick(Tokens.Picker.StackDir) == "Vertical")
	local cardGap = Tokens.Pick(Tokens.Picker.CardGap)
	local rowW = stackVertical and CARD_W           or (CARD_W * 3 + cardGap * 2 + 8)
	local rowH = stackVertical and (CARD_H * 3 + cardGap * 2) or CARD_H
	local cardRow = e("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(rowW, rowH),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.52),
		Layout = {
			Type = "UIListLayout",
			FillDirection = stackVertical and Enum.FillDirection.Vertical
				or Enum.FillDirection.Horizontal,
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, cardGap),
			VerticalAlignment   = Enum.VerticalAlignment.Center,
			HorizontalAlignment = Enum.HorizontalAlignment.Center,
		},
	})
	for i = 1, 3 do
		local card, r = buildCard(self, i)
		card.Parent = cardRow
		refs.cards[i] = r
	end

	local title = Primitives.Label({
		Text = "CHOOSE AN AUGMENT",
		Font = Theme.Font,
		TextSize = 38,
		TextColor3 = Theme.Colors.Accent,
		TextXAlignment = Enum.TextXAlignment.Center,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 70),
		Size = UDim2.new(0, 800, 0, 48),
		TextStrokeTransparency = 0.4,
	})

	local timer = Primitives.Label({
		Text = "--",
		Font = Theme.Font,
		TextSize = 26,
		TextColor3 = Theme.Colors.Text,
		TextXAlignment = Enum.TextXAlignment.Center,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 124),
		Size = UDim2.new(0, 180, 0, 30),
		Ref = function(i) refs.timer = i end,
	})

	local dim = e("Frame", {
		Name = "Dim",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.fromRGB(0, 0, 0),
		BackgroundTransparency = 0.40,
		BorderSizePixel = 0,
		ZIndex = 0,
	})

	local root = e("ScreenGui", {
		Name = "AugmentPickerOverlay",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		Enabled = false,
		DisplayOrder = 55,
		Ref = function(i) refs.root = i end,
		Children = { dim, title, timer, cardRow },
	})
	return root
end

function AugmentPicker:OnMount()
	self:Track(RunService.RenderStepped:Connect(function()
		if not self.refs.root or not self.refs.root.Enabled then return end
		local left = math.max(0, math.ceil((self._endsAt or 0) - Workspace:GetServerTimeNow()))
		if self.refs.timer then self.refs.timer.Text = tostring(left) end
	end))
end

local function setCard(cardRefs, def)
	cardRefs.currentId = def.id
	cardRefs.icon.Text = def.icon or "?"
	local accent = colorFromTuple(def.color)
	cardRefs.icon.TextColor3 = accent
	if cardRefs.iconRing then cardRefs.iconRing.Color = accent end
	cardRefs.title.Text = def.name or "?"
	cardRefs.desc.Text  = def.description or ""
	local rColor = RARITY_COLOR[def.rarity] or Theme.Colors.TextMuted
	cardRefs.rarity.Text = string.upper(def.rarity or "common")
	cardRefs.rarity.TextColor3 = rColor
	if cardRefs.stroke then cardRefs.stroke.Color = rColor end
	cardRefs.button.Text = "PICK"
	cardRefs.button.Active = true
	cardRefs.button.AutoButtonColor = true
	cardRefs.button.BackgroundColor3 = Theme.Colors.Accent
end

function AugmentPicker:Show(payload)
	self._endsAt = payload.endsAt or 0
	self._picked = false
	local augments = payload.augments or {}
	for i = 1, 3 do
		local cr = self.refs.cards[i]
		local def = augments[i]
		if cr and def then setCard(cr, def) end
	end
	self.refs.root.Enabled = true
end

function AugmentPicker:MarkPicked(pickedId)
	self._picked = true
	for i = 1, 3 do
		local cr = self.refs.cards[i]
		if not cr then continue end
		cr.button.AutoButtonColor = false
		cr.button.Active = false
		if cr.currentId == pickedId then
			cr.button.Text = "CHOSEN ✓"
			cr.button.BackgroundColor3 = Color3.fromRGB(100, 220, 130)
		else
			cr.button.Text = "—"
			cr.button.BackgroundColor3 = Color3.fromRGB(50, 56, 72)
		end
	end
	task.delay(1.2, function()
		if self.refs.root then self.refs.root.Enabled = false end
	end)
end

function AugmentPicker:Hide()
	if self.refs.root then self.refs.root.Enabled = false end
end

return AugmentPicker
