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

local Workspace         = game:GetService("Workspace")
local RunService        = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))
local Tokens     = require(Framework:WaitForChild("Tokens"))

local SpaceGods = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("SpaceGods"))

local SpaceGodPicker = Component.extend("SpaceGodPicker")
Component.bindNew(SpaceGodPicker)
SpaceGodPicker.SkipResponsiveScale = true  -- full-screen modal: avoid double-shrinking

SpaceGodPicker.Transitions = { enter = "FadeScale", exit = "Fade", stagger = 0.08 }

local CARD_W      = Tokens.Pick(Tokens.SpaceGod.CardW)
local CARD_H      = Tokens.Pick(Tokens.SpaceGod.CardH)
local PORTRAIT_H  = 200       -- top "splash" panel height inside the card

local function colorFromTuple(t)
	if typeof(t) == "table" and #t >= 3 then
		return Color3.new(t[1], t[2], t[3])
	end
	return Theme.Colors.Accent
end

local function buildCard(self, slotIndex)
	local refs = {}

	-- Top "portrait" panel — full-width, tinted in the god's color with a
	-- gradient fade to the card body. The giant glyph stands in for the
	-- champion splash art until real art lands.
	local portrait = e("Frame", {
		Name = "Portrait",
		Size = UDim2.new(1, 0, 0, PORTRAIT_H),
		BackgroundColor3 = Color3.fromRGB(80, 90, 110),
		BorderSizePixel = 0,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 0),
		ClipsDescendants = true,
		Ref = function(inst)
			refs.portrait = inst
			-- Gradient: top vivid → bottom faded into card bg.
			local grad = Instance.new("UIGradient")
			grad.Rotation = 90
			grad.Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0.0, Color3.fromRGB(255, 255, 255)),
				ColorSequenceKeypoint.new(1.0, Color3.fromRGB(40, 46, 60)),
			})
			grad.Transparency = NumberSequence.new({
				NumberSequenceKeypoint.new(0.0, 0.05),
				NumberSequenceKeypoint.new(1.0, 0.65),
			})
			grad.Parent = inst
		end,
		Children = {
			-- Giant glyph centered.
			e("TextLabel", {
				BackgroundTransparency = 1,
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				Size = UDim2.fromOffset(160, 160),
				Font = Theme.Font,
				TextSize = 140,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextStrokeTransparency = 0.4,
				TextColor3 = Color3.fromRGB(255, 255, 255),
				Text = "★",
				Ref = function(i) refs.icon = i end,
			}),
		},
	})

	local card = Primitives.Panel({
		Size = UDim2.fromOffset(CARD_W, CARD_H),
		LayoutOrder = slotIndex,
		BackgroundColor3 = Color3.fromRGB(22, 26, 38),
		Stroke = {
			Color = Theme.Colors.PanelStroke,
			Thickness = 3,
			Transparency = 0.1,
		},
		Ref = function(i)
			refs.card = i
			refs.stroke = i:FindFirstChildOfClass("UIStroke")
		end,
		Children = {
			-- Portrait sits flush against the top of the card; the rest of
			-- the children are absolutely-positioned below it.
			portrait,
			-- Name (right under portrait).
			e("TextLabel", {
				BackgroundTransparency = 1,
				Position = UDim2.new(0, 0, 0, PORTRAIT_H + 10),
				Size = UDim2.new(1, 0, 0, 32),
				Font = Theme.Font,
				TextSize = 26,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.Text,
				Text = "—",
				Ref = function(i) refs.godName = i end,
			}),
			-- Title (small muted).
			e("TextLabel", {
				BackgroundTransparency = 1,
				Position = UDim2.new(0, 0, 0, PORTRAIT_H + 42),
				Size = UDim2.new(1, 0, 0, 18),
				Font = Theme.FontRegular,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.TextMuted,
				Text = "title",
				Ref = function(i) refs.title = i end,
			}),
			-- Boon description (the god's signature passive — pulled
			-- from SpaceGods.Defs[id].boon.desc).
			e("TextLabel", {
				BackgroundTransparency = 1,
				Position = UDim2.new(0, 16, 0, PORTRAIT_H + 66),
				Size = UDim2.new(1, -32, 0, 38),
				Font = Theme.FontRegular,
				TextSize = 13,
				TextWrapped = true,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextYAlignment = Enum.TextYAlignment.Top,
				TextColor3 = Color3.fromRGB(200, 205, 220),
				Text = "",
				Ref = function(i) refs.boonDesc = i end,
			}),
			-- Divider before the offer label.
			e("Frame", {
				Position = UDim2.new(0.5, 0, 0, PORTRAIT_H + 112),
				AnchorPoint = Vector2.new(0.5, 0),
				Size = UDim2.new(0.7, 0, 0, 1),
				BackgroundColor3 = Theme.Colors.PanelStroke,
				BackgroundTransparency = 0.5,
				BorderSizePixel = 0,
			}),
			-- Offer label (the actual rolled reward; absent for patron mode).
			e("TextLabel", {
				BackgroundTransparency = 1,
				Position = UDim2.new(0, 16, 0, PORTRAIT_H + 122),
				Size = UDim2.new(1, -32, 0, 50),
				Font = Theme.Font,
				TextSize = 18,
				TextWrapped = true,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextYAlignment = Enum.TextYAlignment.Center,
				TextColor3 = Theme.Colors.Accent,
				Text = "",
				Ref = function(i) refs.offerLabel = i end,
			}),
			-- PICK button (anchored to the bottom of the card).
			Primitives.Button({
				Text = "PICK",
				AnchorPoint = Vector2.new(0.5, 1),
				Position = UDim2.new(0.5, 0, 1, -16),
				Size = UDim2.new(1, -32, 0, 42),
				BackgroundColor3 = Theme.Colors.Accent,
				TextColor3 = Color3.fromRGB(20, 24, 32),
				Ref = function(i) refs.button = i end,
				Events = {
					Activated = function()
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

	-- Mobile stacks the two god cards vertically so they fit on a phone.
	local stackV = (Tokens.Pick(Tokens.SpaceGod.StackDir) == "Vertical")
	local cardGap = Tokens.Pick(Tokens.SpaceGod.CardGap)
	local rowW = stackV and CARD_W           or (CARD_W * 2 + cardGap)
	local rowH = stackV and (CARD_H * 2 + cardGap) or CARD_H
	local cardRow = e("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(rowW, rowH),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.55),
		Layout = {
			Type = "UIListLayout",
			FillDirection = stackV and Enum.FillDirection.Vertical
				or Enum.FillDirection.Horizontal,
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, cardGap),
			VerticalAlignment = Enum.VerticalAlignment.Center,
			HorizontalAlignment = Enum.HorizontalAlignment.Center,
		},
	})

	local card1, cardRefs1 = buildCard(self, 1)
	card1.Parent = cardRow
	refs.cards[1] = cardRefs1

	-- "VS" badge between the two cards — gold circle with neon glyph.
	-- LayoutOrder slots it between the cards (1 and 3).
	card1.LayoutOrder = 1
	local vsBadge = e("Frame", {
		LayoutOrder = 2,
		Size = UDim2.fromOffset(70, 70),
		BackgroundColor3 = Color3.fromRGB(30, 34, 48),
		BorderSizePixel = 0,
		Corner = UDim.new(1, 0),
		Stroke = {
			Color = Color3.fromRGB(255, 196, 64),
			Thickness = 2,
			Transparency = 0.2,
		},
		Children = {
			e("TextLabel", {
				BackgroundTransparency = 1,
				Size = UDim2.fromScale(1, 1),
				Font = Theme.Font,
				TextSize = 26,
				TextColor3 = Color3.fromRGB(255, 196, 64),
				TextStrokeTransparency = 0.4,
				Text = "VS",
			}),
		},
	})
	vsBadge.Parent = cardRow

	local card2, cardRefs2 = buildCard(self, 2)
	card2.LayoutOrder = 3
	card2.Parent = cardRow
	refs.cards[2] = cardRefs2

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
		Ref = function(i) refs.title = i end,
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
		Ref = function(i) refs.subtitle = i end,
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

	-- Portrait tint = the god's identity color (gradient fades it into the
	-- card body). Glyph reads in white-on-tint for contrast.
	if cardRefs.portrait then cardRefs.portrait.BackgroundColor3 = accent end
	cardRefs.icon.Text = card.icon or "★"

	cardRefs.godName.Text = string.upper(card.godName or "?")
	cardRefs.godName.TextColor3 = accent
	cardRefs.title.Text   = card.title or ""

	-- Boon description — pulled from local SpaceGods data so we don't need
	-- to inflate the wire payload. Blank if this god has no boon defined.
	if cardRefs.boonDesc then
		local def = card.godId and SpaceGods.Get(card.godId)
		cardRefs.boonDesc.Text = (def and def.boon and def.boon.desc) or ""
	end

	cardRefs.offerLabel.Text = card.label or ""
	cardRefs.offerLabel.TextColor3 = accent
	cardRefs.stroke.Color = accent
	cardRefs.button.Active = true
	cardRefs.button.AutoButtonColor = true
	cardRefs.button.Text = "PICK"
	cardRefs.button.BackgroundColor3 = accent
	cardRefs.button.TextColor3 = Color3.fromRGB(20, 24, 32)
end

function SpaceGodPicker:Show(payload)
	self._endsAt = payload.endsAt or 0
	-- Same overlay serves both flows. `mode = "patron"` swaps the title so
	-- start-of-match feels distinct from the per-round X-4 offer pick.
	if self.refs.title and self.refs.subtitle then
		if payload.mode == "patron" then
			self.refs.title.Text    = "CHOOSE YOUR PATRON GOD"
			self.refs.subtitle.Text = "Walk to an altar — your patron sticks for the match"
		else
			self.refs.title.Text    = "THE SPACE GODS OFFER"
			self.refs.subtitle.Text = "Pick ONE reward"
		end
	end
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
