--[[
	Carousel — TFT-style shared champion+component pick.

	Server fires CarouselOffer with:
	  { phase = "open",   mode = "carousel", pedestals = [...], endsAt }
	  { phase = "update", pedestals = [...] }                  -- on any pick
	  { phase = "close" }                                      -- round end

	Each pedestal: { index, championId, componentId, claimedBy, claimedName }.
	Click any unclaimed pedestal → fires onPick(pedestalIndex). Server
	re-broadcasts the updated ring so everyone sees who took what.

	This is the "scripted carousel" — visuals are a flat row of cards. When
	the physical in-world ring lands later, it'll mirror the same data and
	the click-pick path stays usable as a fallback.
--]]

local Workspace  = game:GetService("Workspace")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Champions  = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local Items      = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Items"))

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))
local Tokens     = require(Framework:WaitForChild("Tokens"))

local Carousel = Component.extend("Carousel")
Component.bindNew(Carousel)
Carousel.SkipResponsiveScale = true  -- full-screen modal: avoid double-shrinking

Carousel.Transitions = { enter = "FadeScale", exit = "Fade", stagger = 0.04 }

local CARD_W = Tokens.Pick(Tokens.Carousel.CardW)
local CARD_H = Tokens.Pick(Tokens.Carousel.CardH)
local MAX_CARDS = 9   -- ring caps at MaxPlayers + 1; we provision enough slots

local COST_COLOR = {
	[1] = Color3.fromRGB(180, 195, 215),
	[2] = Color3.fromRGB(120, 220, 140),
	[3] = Color3.fromRGB(80, 160, 240),
	[4] = Color3.fromRGB(200, 120, 240),
	[5] = Color3.fromRGB(255, 196, 64),
}

local function championName(id)
	if not id then return "?" end
	local def = Champions.Get(id)
	return def and def.name or id
end

local function championCost(id)
	if not id then return 1 end
	local def = Champions.Get(id)
	return def and def.cost or 1
end

local function componentName(id)
	if not id then return "—" end
	local def = Items.Get(id)
	return def and def.name or id
end

local function buildCard(self, layoutOrder)
	local refs = {}
	local card = Primitives.Panel({
		Size = UDim2.fromOffset(CARD_W, CARD_H),
		LayoutOrder = layoutOrder,
		Visible = false,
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
			PaddingTop    = UDim.new(0, 12),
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
			Primitives.Label({
				Text = "CHAMPION",
				TextSize = 11,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.TextMuted,
				Size = UDim2.new(1, 0, 0, 12),
				LayoutOrder = 1,
			}),
			Primitives.Label({
				Text = "?",
				Font = Theme.Font,
				TextSize = 20,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.Text,
				Size = UDim2.new(1, 0, 0, 26),
				LayoutOrder = 2,
				Ref = function(i) refs.championName = i end,
			}),
			Primitives.Label({
				Text = "★",
				Font = Theme.Font,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.Accent,
				Size = UDim2.new(1, 0, 0, 16),
				LayoutOrder = 3,
				Ref = function(i) refs.cost = i end,
			}),
			Primitives.Label({
				Text = "+ COMPONENT",
				TextSize = 11,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.TextMuted,
				Size = UDim2.new(1, 0, 0, 12),
				LayoutOrder = 4,
			}),
			Primitives.Label({
				Text = "—",
				Font = Theme.FontRegular,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.Text,
				Size = UDim2.new(1, 0, 0, 20),
				LayoutOrder = 5,
				Ref = function(i) refs.componentName = i end,
			}),
			Primitives.Label({
				Text = "",
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Color3.fromRGB(120, 220, 140),
				Size = UDim2.new(1, 0, 0, 16),
				LayoutOrder = 6,
				Ref = function(i) refs.claimedBy = i end,
			}),
			Primitives.Button({
				Text = "PICK",
				Size = UDim2.new(1, 0, 0, 38),
				LayoutOrder = 7,
				BackgroundColor3 = Theme.Colors.Accent,
				TextColor3 = Color3.fromRGB(20, 24, 32),
				Ref = function(i) refs.button = i end,
				Events = {
					Activated = function()
						if self._haveIPicked then return end
						local idx = refs.currentIndex
						if idx and self.props.onPick then self.props.onPick(idx) end
					end,
				},
			}),
		},
	})
	return card, refs
end

function Carousel:Render()
	local refs = self.refs
	refs.cards = {}

	local cardRow = e("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(CARD_W * MAX_CARDS + 10 * (MAX_CARDS - 1), CARD_H),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.55),
		Layout = {
			Type = "UIListLayout",
			FillDirection = Enum.FillDirection.Horizontal,
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 10),
			VerticalAlignment = Enum.VerticalAlignment.Center,
			HorizontalAlignment = Enum.HorizontalAlignment.Center,
		},
	})
	for i = 1, MAX_CARDS do
		local card, cardRefs = buildCard(self, i)
		card.Parent = cardRow
		refs.cards[i] = cardRefs
	end

	local title = Primitives.Label({
		Text = "CAROUSEL",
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
		Text = "Pick a champion + component. First-come wins each pedestal.",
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

	local root = e("ScreenGui", {
		Name = "CarouselOverlay",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		Enabled = false,
		DisplayOrder = 50,
		Ref = function(i) refs.root = i end,
		Children = { dim, title, subtitle, timer, cardRow },
	})
	return root
end

function Carousel:OnMount()
	self:Track(RunService.RenderStepped:Connect(function()
		if not self.refs.root or not self.refs.root.Enabled then return end
		local left = math.max(0, math.ceil((self._endsAt or 0) - Workspace:GetServerTimeNow()))
		if self.refs.timer then self.refs.timer.Text = tostring(left) end
	end))
end

local function styleCard(refs, ped, haveIPicked)
	refs.currentIndex = ped and ped.index or nil
	if not ped then
		refs.card.Visible = false
		return
	end
	refs.card.Visible = true
	refs.championName.Text = championName(ped.championId)
	local cost = championCost(ped.championId)
	refs.cost.Text = string.rep("★", cost)
	refs.cost.TextColor3 = COST_COLOR[cost] or Theme.Colors.Accent
	refs.componentName.Text = componentName(ped.componentId)

	if ped.claimedBy then
		refs.claimedBy.Text = "Taken by " .. (ped.claimedName or "?")
		refs.button.Text = "TAKEN"
		refs.button.BackgroundColor3 = Color3.fromRGB(60, 66, 80)
		refs.button.AutoButtonColor = false
		refs.button.Active = false
		refs.stroke.Color = Color3.fromRGB(80, 86, 100)
		refs.stroke.Transparency = 0.5
	else
		refs.claimedBy.Text = ""
		if haveIPicked then
			refs.button.Text = "—"
			refs.button.BackgroundColor3 = Color3.fromRGB(60, 66, 80)
			refs.button.AutoButtonColor = false
			refs.button.Active = false
		else
			refs.button.Text = "PICK"
			refs.button.BackgroundColor3 = Theme.Colors.Accent
			refs.button.AutoButtonColor = true
			refs.button.Active = true
		end
		refs.stroke.Color = COST_COLOR[cost] or Theme.Colors.PanelStroke
		refs.stroke.Transparency = 0.1
	end
end

function Carousel:_renderPedestals(pedestals)
	-- Did *I* already pick? Driven by whether my userId shows up as a
	-- claimer; the screen flips into a read-only "watch" state once I have.
	local myUserId = game.Players.LocalPlayer.UserId
	local haveIPicked = false
	for _, ped in ipairs(pedestals or {}) do
		if ped.claimedBy == myUserId then haveIPicked = true; break end
	end
	self._haveIPicked = haveIPicked

	for i = 1, MAX_CARDS do
		styleCard(self.refs.cards[i], pedestals and pedestals[i] or nil, haveIPicked)
	end
end

function Carousel:Show(payload)
	self._endsAt = payload.endsAt or 0
	self:_renderPedestals(payload.pedestals)
	self.refs.root.Enabled = true
end

function Carousel:Update(payload)
	-- Re-render after a pick state change.
	if payload.pedestals then
		self:_renderPedestals(payload.pedestals)
	end
end

function Carousel:Close()
	-- Auto-hide a moment after close so players see the final state.
	task.delay(1.4, function()
		if self.refs.root then self.refs.root.Enabled = false end
	end)
end

function Carousel:Hide()
	if self.refs.root then self.refs.root.Enabled = false end
end

return Carousel
