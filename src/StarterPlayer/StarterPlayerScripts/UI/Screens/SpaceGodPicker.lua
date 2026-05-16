--[[
	SpaceGodPicker — fullscreen two-card pick during Space God rounds.

	Server fires SpaceGodOffer with { phase = "open", endsAt, cards = {A, B} }
	at round start; we render two big god cards. Player clicks one →
	onPick(cardIndex) fires `SpaceGodPick(index)` upstream. Server confirms
	with { phase = "close", pickedIndex }.

	Cards are tinted by the god's color and show:
	  • God name (large)
	  • Title (subtitle)
	  • The rolled offer's label (body)
	  • A big PICK button

	Same structural pattern as Carousel / AugmentPicker — see those for the
	overlay/dim/ZIndex baseline.
]]

local Workspace  = game:GetService("Workspace")
local RunService = game:GetService("RunService")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local SpaceGodPicker = Component.extend("SpaceGodPicker")
Component.bindNew(SpaceGodPicker)

local CARD_W = 280
local CARD_H = 380

local function colorFromTuple(t)
	if typeof(t) == "table" and #t >= 3 then
		return Color3.new(t[1], t[2], t[3])
	end
	return Theme.Colors.Accent
end

local function buildCard(self, slotIndex)
	local refs = {}
	local card = Primitives.Panel({
		Size = UDim2.fromOffset(CARD_W, CARD_H),
		LayoutOrder = slotIndex,
		BackgroundColor3 = Color3.fromRGB(28, 32, 46),
		Stroke = {
			Color = Theme.Colors.PanelStroke,
			Thickness = 3,
			Transparency = 0.1,
		},
		Ref = function(i)
			refs.card = i
			refs.stroke = i:FindFirstChildOfClass("UIStroke")
		end,
		Padding = {
			PaddingTop    = UDim.new(0, 20),
			PaddingBottom = UDim.new(0, 20),
			PaddingLeft   = UDim.new(0, 18),
			PaddingRight  = UDim.new(0, 18),
		},
		Layout = {
			Type = "UIListLayout",
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 10),
			HorizontalAlignment = Enum.HorizontalAlignment.Center,
		},
		Children = {
			-- God icon (large glyph).
			Primitives.Label({
				Text = "★",
				Font = Theme.Font,
				TextSize = 64,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.Accent,
				Size = UDim2.new(1, 0, 0, 72),
				LayoutOrder = 1,
				Ref = function(i) refs.icon = i end,
			}),
			Primitives.Label({
				Text = "GOD",
				Font = Theme.Font,
				TextSize = 30,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.Text,
				Size = UDim2.new(1, 0, 0, 36),
				LayoutOrder = 2,
				Ref = function(i) refs.godName = i end,
			}),
			Primitives.Label({
				Text = "title",
				Font = Theme.FontRegular,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.TextMuted,
				Size = UDim2.new(1, 0, 0, 18),
				LayoutOrder = 3,
				Ref = function(i) refs.title = i end,
			}),
			-- Divider.
			e("Frame", {
				Size = UDim2.new(0.7, 0, 0, 1),
				BackgroundColor3 = Theme.Colors.PanelStroke,
				BackgroundTransparency = 0.5,
				BorderSizePixel = 0,
				LayoutOrder = 4,
			}),
			-- Offer label.
			Primitives.Label({
				Text = "+ Reward",
				Font = Theme.Font,
				TextSize = 22,
				TextWrapped = true,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextYAlignment = Enum.TextYAlignment.Center,
				TextColor3 = Theme.Colors.Accent,
				Size = UDim2.new(1, 0, 0, 100),
				LayoutOrder = 5,
				Ref = function(i) refs.offerLabel = i end,
			}),
			Primitives.Button({
				Text = "PICK",
				Size = UDim2.new(1, 0, 0, 46),
				LayoutOrder = 6,
				BackgroundColor3 = Theme.Colors.Accent,
				TextColor3 = Color3.fromRGB(20, 24, 32),
				Ref = function(i) refs.button = i end,
				Events = {
					MouseButton1Click = function()
						if self.props.onPick then self.props.onPick(slotIndex) end
					end,
				},
			}),
		},
	})
	return card, refs
end

function SpaceGodPicker:Render()
	local refs = self.refs
	refs.cards = {}

	local cardRow = e("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(CARD_W * 2 + 40, CARD_H),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.55),
		Layout = {
			Type = "UIListLayout",
			FillDirection = Enum.FillDirection.Horizontal,
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 40),
			VerticalAlignment = Enum.VerticalAlignment.Center,
			HorizontalAlignment = Enum.HorizontalAlignment.Center,
		},
	})
	for i = 1, 2 do
		local card, cardRefs = buildCard(self, i)
		card.Parent = cardRow
		refs.cards[i] = cardRefs
	end

	local title = Primitives.Label({
		Text = "THE SPACE GODS OFFER",
		Font = Theme.Font,
		TextSize = 36,
		TextColor3 = Theme.Colors.Accent,
		TextXAlignment = Enum.TextXAlignment.Center,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 60),
		Size = UDim2.new(0, 700, 0, 44),
		TextStrokeTransparency = 0.4,
	})

	local subtitle = Primitives.Label({
		Text = "Pick ONE reward",
		Font = Theme.FontRegular,
		TextSize = 16,
		TextColor3 = Theme.Colors.TextMuted,
		TextXAlignment = Enum.TextXAlignment.Center,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 108),
		Size = UDim2.new(0, 800, 0, 22),
	})

	local timer = Primitives.Label({
		Text = "--",
		Font = Theme.Font,
		TextSize = 28,
		TextColor3 = Theme.Colors.Text,
		TextXAlignment = Enum.TextXAlignment.Center,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 136),
		Size = UDim2.new(0, 200, 0, 32),
		Ref = function(i) refs.timer = i end,
	})

	local dim = e("Frame", {
		Name = "Dim",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.fromRGB(0, 0, 0),
		BackgroundTransparency = 0.35,
		BorderSizePixel = 0,
		ZIndex = 0,
	})

	return e("ScreenGui", {
		Name = "SpaceGodOverlay",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		Enabled = false,
		DisplayOrder = 55,
		Ref = function(i) refs.root = i end,
		Children = { dim, title, subtitle, timer, cardRow },
	})
end

function SpaceGodPicker:OnMount()
	self:Track(RunService.RenderStepped:Connect(function()
		if not self.refs.root or not self.refs.root.Enabled then return end
		local left = math.max(0, math.ceil((self._endsAt or 0) - Workspace:GetServerTimeNow()))
		if self.refs.timer then self.refs.timer.Text = tostring(left) end
	end))
end

local function setCard(cardRefs, card)
	if not card then
		cardRefs.card.Visible = false
		return
	end
	cardRefs.card.Visible = true
	local accent = colorFromTuple(card.color)
	cardRefs.icon.Text = card.icon or "★"
	cardRefs.icon.TextColor3 = accent
	cardRefs.godName.Text = string.upper(card.godName or "?")
	cardRefs.title.Text   = card.title or ""
	cardRefs.offerLabel.Text = card.label or ""
	cardRefs.offerLabel.TextColor3 = accent
	cardRefs.stroke.Color = accent
	cardRefs.button.Active = true
	cardRefs.button.AutoButtonColor = true
	cardRefs.button.Text = "PICK"
	cardRefs.button.BackgroundColor3 = Theme.Colors.Accent
end

function SpaceGodPicker:Show(payload)
	self._endsAt = payload.endsAt or 0
	for i = 1, 2 do
		local card = payload.cards and payload.cards[i]
		if self.refs.cards[i] then setCard(self.refs.cards[i], card) end
	end
	self.refs.root.Enabled = true
end

function SpaceGodPicker:MarkPicked(pickedIndex)
	for i = 1, 2 do
		local cardRefs = self.refs.cards[i]
		if cardRefs then
			cardRefs.button.AutoButtonColor = false
			cardRefs.button.Active = false
			if i == pickedIndex then
				cardRefs.button.Text = "PICKED"
				cardRefs.button.BackgroundColor3 = Color3.fromRGB(120, 220, 130)
			else
				cardRefs.button.Text = "—"
				cardRefs.button.BackgroundColor3 = Color3.fromRGB(60, 66, 80)
			end
		end
	end
	task.delay(1.2, function()
		if self.refs.root then self.refs.root.Enabled = false end
	end)
end

function SpaceGodPicker:Hide()
	if self.refs.root then self.refs.root.Enabled = false end
end

return SpaceGodPicker
