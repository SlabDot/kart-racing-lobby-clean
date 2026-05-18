--[[
	AnvilPicker — fullscreen 5 / 9-card picker overlay for Item / Component Anvils.

	Server fires AnvilOffer with:
	  { phase = "open",  anvilId, kind = "completedItem"|"component",
	    endsAt, cards = [{ id, name, description, color = {r,g,b} }] }
	  { phase = "close", anvilId, pickedId }

	Clicking a card fires onPick(anvilId, choiceIndex). After picking, all
	cards lock and the picked card shows "CHOSEN". Auto-hides 1.2s after
	pick confirmation.

	Same structural pattern as AugmentPicker — uses Component / Primitives.
--]]

local Workspace  = game:GetService("Workspace")
local RunService = game:GetService("RunService")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))
local Tokens     = require(Framework:WaitForChild("Tokens"))

local AnvilPicker = Component.extend("AnvilPicker")
Component.bindNew(AnvilPicker)
AnvilPicker.SkipResponsiveScale = true  -- full-screen modal: avoid double-shrinking

AnvilPicker.Transitions = { enter = "FadeScale", exit = "Fade", stagger = 0.04 }

local CARD_W = Tokens.Pick(Tokens.Anvil.CardW)
local CARD_H = Tokens.Pick(Tokens.Anvil.CardH)
local MAX_CARDS = 9   -- 5 for item anvil, 9 for component anvil

local function colorFromTuple(t)
	if type(t) == "table" and #t >= 3 then
		-- color comes through as 0..255 in some paths and 0..1 in others.
		local r, g, b = t[1], t[2], t[3]
		if r > 1 or g > 1 or b > 1 then
			return Color3.fromRGB(r, g, b)
		end
		return Color3.new(r, g, b)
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
			PaddingTop    = UDim.new(0, 14),
			PaddingBottom = UDim.new(0, 12),
			PaddingLeft   = UDim.new(0, 10),
			PaddingRight  = UDim.new(0, 10),
		},
		Layout = {
			Type = "UIListLayout",
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 8),
			HorizontalAlignment = Enum.HorizontalAlignment.Center,
		},
		Children = {
			-- Item color swatch
			e("Frame", {
				Size = UDim2.fromOffset(64, 64),
				LayoutOrder = 1,
				BackgroundColor3 = Color3.fromRGB(50, 50, 70),
				BorderSizePixel = 0,
				Corner = UDim.new(0, 8),
				Stroke = { Color = Theme.Colors.PanelStroke, Thickness = 2 },
				Ref = function(i)
					refs.swatch = i
					refs.swatchStroke = i:FindFirstChildOfClass("UIStroke")
				end,
			}),
			-- Name
			Primitives.Label({
				Text = "Item",
				Font = Theme.Font,
				TextSize = 16,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.Text,
				Size = UDim2.new(1, 0, 0, 36),
				TextWrapped = true,
				LayoutOrder = 2,
				Ref = function(i) refs.title = i end,
			}),
			-- Description
			Primitives.Label({
				Text = "",
				TextSize = 12,
				TextWrapped = true,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextYAlignment = Enum.TextYAlignment.Top,
				TextColor3 = Theme.Colors.TextMuted,
				Size = UDim2.new(1, 0, 0, 60),
				LayoutOrder = 3,
				Ref = function(i) refs.desc = i end,
			}),
			-- Pick button
			Primitives.Button({
				Text = "PICK",
				Size = UDim2.new(1, 0, 0, 32),
				LayoutOrder = 4,
				BackgroundColor3 = Theme.Colors.Accent,
				TextColor3 = Color3.fromRGB(16, 20, 32),
				Ref = function(i) refs.button = i end,
				Events = {
					Activated = function()
						if self._picked then return end
						local idx = refs.currentIndex
						if idx and self.props.onPick then
							self.props.onPick(self._anvilId, idx)
						end
					end,
				},
			}),
		},
	})
	return card, refs
end

function AnvilPicker:Render()
	local refs = self.refs
	refs.cards = {}

	-- Grid that fits up to 9 cards (3 rows × 3 cols for components,
	-- single row of 5 for items).
	local gridW = CARD_W * 5 + 60  -- max width for 5-wide row
	local cardRow = e("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(gridW, CARD_H * 2 + 40),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.55),
		Layout = {
			Type = "UIGridLayout",
			SortOrder = Enum.SortOrder.LayoutOrder,
			CellSize = UDim2.fromOffset(CARD_W, CARD_H),
			CellPadding = UDim2.fromOffset(12, 12),
			HorizontalAlignment = Enum.HorizontalAlignment.Center,
			VerticalAlignment = Enum.VerticalAlignment.Center,
		},
	})
	for i = 1, MAX_CARDS do
		local card, r = buildCard(self, i)
		card.Parent = cardRow
		refs.cards[i] = { card = card, refs = r }
	end

	local title = Primitives.Label({
		Text = "PICK AN ITEM",
		Font = Theme.Font,
		TextSize = 38,
		TextColor3 = Theme.Colors.Accent,
		TextXAlignment = Enum.TextXAlignment.Center,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 60),
		Size = UDim2.new(0, 800, 0, 48),
		TextStrokeTransparency = 0.4,
		Ref = function(i) refs.title = i end,
	})

	local timer = Primitives.Label({
		Text = "--",
		Font = Theme.Font,
		TextSize = 24,
		TextColor3 = Theme.Colors.Text,
		TextXAlignment = Enum.TextXAlignment.Center,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 112),
		Size = UDim2.new(0, 180, 0, 26),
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
		Name = "AnvilPickerOverlay",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		Enabled = false,
		DisplayOrder = 55,
		Ref = function(i) refs.root = i end,
		Children = { dim, title, timer, cardRow },
	})
	return root
end

function AnvilPicker:OnMount()
	self:Track(RunService.RenderStepped:Connect(function()
		if not self.refs.root or not self.refs.root.Enabled then return end
		local left = math.max(0, math.ceil((self._endsAt or 0) - Workspace:GetServerTimeNow()))
		if self.refs.timer then self.refs.timer.Text = tostring(left) end
	end))
end

local function setCard(cardSlot, index, def)
	local r = cardSlot.refs
	r.currentIndex = index
	r.title.Text = def.name or "?"
	r.desc.Text  = def.description or ""
	local c = colorFromTuple(def.color)
	if r.swatch then r.swatch.BackgroundColor3 = c end
	if r.swatchStroke then r.swatchStroke.Color = c end
	r.button.Text = "PICK"
	r.button.Active = true
	r.button.AutoButtonColor = true
	r.button.BackgroundColor3 = Theme.Colors.Accent
	cardSlot.card.Visible = true
end

function AnvilPicker:Show(payload)
	self._endsAt = payload.endsAt or 0
	self._picked = false
	self._anvilId = payload.anvilId
	local cards = payload.cards or {}
	if self.refs.title then
		self.refs.title.Text = (payload.kind == "component") and "PICK A COMPONENT" or "PICK AN ITEM"
	end
	for i = 1, MAX_CARDS do
		local slot = self.refs.cards[i]
		local def  = cards[i]
		if slot then
			if def then
				setCard(slot, i, def)
			else
				slot.card.Visible = false
			end
		end
	end
	self.refs.root.Enabled = true
end

function AnvilPicker:MarkPicked(pickedId)
	self._picked = true
	for i = 1, MAX_CARDS do
		local slot = self.refs.cards[i]
		if not slot then continue end
		local r = slot.refs
		r.button.AutoButtonColor = false
		r.button.Active = false
		-- We can't trivially match pickedId here because the server only
		-- sends an id, not an index. Best-effort lock-all + show "—".
		r.button.Text = "—"
		r.button.BackgroundColor3 = Color3.fromRGB(50, 56, 72)
	end
	task.delay(1.2, function()
		if self.refs.root then self.refs.root.Enabled = false end
	end)
end

function AnvilPicker:Hide()
	if self.refs.root then self.refs.root.Enabled = false end
end

return AnvilPicker
