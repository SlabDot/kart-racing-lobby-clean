--[[
	Shop bar (bottom-center) — TFT-style with player column.

	State shape consumed by :Update:
	  {
	    gold       = number,
	    level      = number,
	    xp         = number,
	    xpNeed     = number,
	    shop       = { [1..5] = championId | false },
	    benchFull  = boolean,
	  }

	Callbacks (set via props):
	  onBuy(index), onRefresh(), onBuyXP()
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService  = game:GetService("UserInputService")
local TweenService      = game:GetService("TweenService")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local Config    = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))

local function isMobile()
	return UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled
end

local COST_COLOR = {
	[1] = Color3.fromRGB(180, 180, 180),
	[2] = Color3.fromRGB(120, 200, 120),
	[3] = Color3.fromRGB(80, 160, 220),
	[4] = Color3.fromRGB(200, 100, 220),
	[5] = Color3.fromRGB(240, 200, 80),
}

local Shop = Component.extend("Shop")
Component.bindNew(Shop)

local function buildCard(self, index)
	local refs = self.refs
	local cardRefs = {}
	refs.cards[index] = cardRefs
	local cardW = isMobile() and 130 or 110
	local cardH = isMobile() and 108 or 94

	local card = Primitives.Panel({
		Size = UDim2.fromOffset(cardW, cardH),
		LayoutOrder = index,
		Padding = { PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6) },
		Ref = function(i) cardRefs.frame = i end,
		Children = {
			Primitives.Label({
				Text = "",
				Size = UDim2.new(1, -12, 0, 22),
				Position = UDim2.fromOffset(6, 4),
				TextXAlignment = Enum.TextXAlignment.Center,
				Font = Theme.Font,
				TextSize = 16,
				Ref = function(i) cardRefs.name = i end,
			}),
			Primitives.Label({
				Text = "—",
				Size = UDim2.new(1, -12, 0, 16),
				Position = UDim2.fromOffset(6, 26),
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.TextMuted,
				TextSize = 11,
				Ref = function(i) cardRefs.traits = i end,
			}),
			e("Frame", {
				BackgroundColor3 = Color3.fromRGB(0, 0, 0),
				BackgroundTransparency = 0.4,
				Size = UDim2.new(1, 0, 0, 24),
				Position = UDim2.new(0, 0, 1, -24),
				BorderSizePixel = 0,
				Children = {
					Primitives.Label({
						Text = "0",
						Size = UDim2.fromScale(1, 1),
						TextXAlignment = Enum.TextXAlignment.Center,
						TextColor3 = Theme.Colors.Gold,
						Font = Theme.Font,
						TextSize = 15,
						Ref = function(i) cardRefs.cost = i end,
					}),
				},
			}),
			e("TextButton", {
				BackgroundTransparency = 1,
				Size = UDim2.fromScale(1, 1),
				Text = "",
				AutoButtonColor = false,
				Events = {
					MouseButton1Click = function()
						if self.props.onBuy then self.props.onBuy(index) end
					end,
					MouseEnter = function()
						local cardRefs = refs.cards[index]
						if cardRefs and cardRefs.currentId and self.props.onHoverCard then
							self.props.onHoverCard(cardRefs.currentId)
						end
					end,
					MouseLeave = function()
						if self.props.onHoverCard then self.props.onHoverCard(nil) end
					end,
				},
			}),
			-- "You already own one" shine. Toggled in OnUpdate; pulses while
			-- the card represents a champion present on the player's board
			-- or bench, so identical units stand out at a glance.
			e("UIStroke", {
				Color = Color3.fromRGB(255, 220, 120),
				Thickness = 3,
				Transparency = 1,
				ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
				Ref = function(i) cardRefs.matchStroke = i end,
			}),
		},
	})
	return card
end

local function buildPlayerColumn(self, width, height)
	local refs = self.refs
	local mobile = isMobile()
	local btnH = mobile and 34 or 30

	return Primitives.Panel({
		Size = UDim2.fromOffset(width, height),
		LayoutOrder = 0,
		BackgroundColor3 = Color3.fromRGB(26, 30, 40),
		Padding = {
			PaddingLeft = UDim.new(0, 10),
			PaddingRight = UDim.new(0, 10),
			PaddingTop = UDim.new(0, 8),
			PaddingBottom = UDim.new(0, 8),
		},
		Layout = {
			Type = "UIListLayout",
			FillDirection = Enum.FillDirection.Vertical,
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 6),
		},
		Children = {
			-- Row 1: Level label
			Primitives.Label({
				Text = "Level 1",
				Font = Theme.Font,
				TextSize = 15,
				Size = UDim2.new(1, 0, 0, 16),
				TextXAlignment = Enum.TextXAlignment.Left,
				LayoutOrder = 1,
				Ref = function(i) refs.levelLabel = i end,
			}),
			-- Row 2: XP bar
			e("Frame", {
				Size = UDim2.new(1, 0, 0, 10),
				BackgroundColor3 = Color3.fromRGB(45, 50, 65),
				BorderSizePixel = 0,
				LayoutOrder = 2,
				Corner = UDim.new(1, 0),
				Stroke = {
					Color = Theme.Colors.PanelStroke,
					Thickness = 1,
					Transparency = 0.4,
				},
				Children = {
					e("Frame", {
						Size = UDim2.new(0, 0, 1, 0),
						BackgroundColor3 = Color3.fromRGB(120, 200, 255),
						BorderSizePixel = 0,
						Corner = UDim.new(1, 0),
						Ref = function(i) refs.xpFill = i end,
					}),
					Primitives.Label({
						Text = "0/0",
						Font = Theme.Font,
						TextSize = 11,
						Size = UDim2.fromScale(1, 1),
						TextXAlignment = Enum.TextXAlignment.Center,
						TextColor3 = Theme.Colors.Text,
						Ref = function(i) refs.xpLabel = i end,
					}),
				},
			}),
			-- Row 3: Gold row
			e("Frame", {
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, 26),
				LayoutOrder = 3,
				Children = {
					Primitives.Label({
						Text = "GOLD",
						Font = Theme.Font,
						TextSize = 11,
						TextColor3 = Theme.Colors.TextMuted,
						Size = UDim2.new(0.5, 0, 1, 0),
						TextXAlignment = Enum.TextXAlignment.Left,
						TextYAlignment = Enum.TextYAlignment.Center,
					}),
					Primitives.Label({
						Text = "0",
						Font = Theme.Font,
						TextSize = 22,
						TextColor3 = Theme.Colors.Gold,
						Size = UDim2.new(0.5, 0, 1, 0),
						Position = UDim2.fromScale(0.5, 0),
						TextXAlignment = Enum.TextXAlignment.Right,
						Ref = function(i) refs.gold = i end,
					}),
				},
			}),
			-- Row 4: Buy XP button
			Primitives.Button({
				Text = "Buy XP (4g)",
				Size = UDim2.new(1, 0, 0, btnH),
				LayoutOrder = 4,
				BackgroundColor3 = Color3.fromRGB(80, 150, 220),
				TextColor3 = Color3.fromRGB(255, 255, 255),
				TextSize = mobile and 16 or 14,
				Events = {
					MouseButton1Click = function()
						if self.props.onBuyXP then self.props.onBuyXP() end
					end,
				},
			}),
			-- Row 5: Refresh + Lock side-by-side. The lock square is fixed-
			-- width; Refresh fills the remaining row width.
			e("Frame", {
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, btnH),
				LayoutOrder = 5,
				Layout = {
					Type = "UIListLayout",
					FillDirection = Enum.FillDirection.Horizontal,
					SortOrder = Enum.SortOrder.LayoutOrder,
					VerticalAlignment = Enum.VerticalAlignment.Center,
					Padding = UDim.new(0, 4),
				},
				Children = {
					Primitives.Button({
						Text = "Refresh (2g)",
						Size = UDim2.new(1, -(btnH + 4), 1, 0),
						LayoutOrder = 1,
						BackgroundColor3 = Color3.fromRGB(120, 180, 120),
						TextColor3 = Color3.fromRGB(20, 30, 20),
						TextSize = mobile and 16 or 14,
						Events = {
							MouseButton1Click = function()
								if self.props.onRefresh then self.props.onRefresh() end
							end,
						},
					}),
					Primitives.Button({
						Text = "🔒",
						Size = UDim2.fromOffset(btnH, btnH),
						LayoutOrder = 2,
						BackgroundColor3 = Color3.fromRGB(60, 70, 90),
						TextColor3 = Theme.Colors.TextMuted,
						TextSize = mobile and 18 or 16,
						Events = {
							MouseButton1Click = function()
								if self.props.onToggleLock then self.props.onToggleLock() end
							end,
						},
						Ref = function(i) refs.lockButton = i end,
					}),
				},
			}),
		},
	})
end

function Shop:Render()
	local refs = self.refs
	refs.cards = {}

	local mobile = isMobile()
	-- Sized so 5 cards + player column fit inside a 1280-wide screen without
	-- horizontal overflow. The bar uses AutomaticSize.X so it hugs its
	-- content; these numbers cap the per-card footprint, they don't pad it.
	local cardW = mobile and 130 or 110
	local cardH = mobile and 108 or 94
	local colW  = mobile and 150 or 130
	local colH  = mobile and 156 or 136
	local barH  = math.max(cardH, colH) + 20

	local cards = {}
	for i = 1, Config.Economy.ShopSize do
		table.insert(cards, buildCard(self, i))
	end

	local cardAreaW = cardW * Config.Economy.ShopSize + 8 * (Config.Economy.ShopSize - 1)

	return e("ScreenGui", {
		Name = "Shop",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Children = {
			Primitives.Panel({
				Name = "ShopBar",
				AnchorPoint = Vector2.new(0.5, 1),
				Position = UDim2.new(0.5, 0, 1, -16),
				Size = UDim2.fromOffset(0, barH),
				AutomaticSize = Enum.AutomaticSize.X,
				Padding = {
					PaddingLeft = UDim.new(0, 10),
					PaddingRight = UDim.new(0, 10),
					PaddingTop = UDim.new(0, 10),
					PaddingBottom = UDim.new(0, 10),
				},
				Layout = {
					Type = "UIListLayout",
					FillDirection = Enum.FillDirection.Horizontal,
					SortOrder = Enum.SortOrder.LayoutOrder,
					Padding = UDim.new(0, 8),
					VerticalAlignment = Enum.VerticalAlignment.Center,
				},
				Children = {
					buildPlayerColumn(self, colW, colH),
					-- Cards area: holds the 5 shop cards AND the SELL overlay.
					-- The overlay only covers this area (not the player column),
					-- so the Buy XP / Refresh / Lock buttons stay live while a
					-- unit is in hand and only the character cards swap into
					-- a sell prompt.
					e("Frame", {
						Name = "CardsArea",
						BackgroundTransparency = 1,
						Size = UDim2.fromOffset(cardAreaW, math.max(cardH, colH)),
						LayoutOrder = 1,
						Children = {
							e("Frame", {
								Name = "Cards",
								BackgroundTransparency = 1,
								Size = UDim2.fromScale(1, 1),
								Layout = {
									Type = "UIListLayout",
									FillDirection = Enum.FillDirection.Horizontal,
									SortOrder = Enum.SortOrder.LayoutOrder,
									Padding = UDim.new(0, 8),
									VerticalAlignment = Enum.VerticalAlignment.Center,
								},
								Children = cards,
							}),

							-- SELL prompt — hidden by default; DragController
							-- flips it on whenever a unit is in hand. Click
							-- anywhere on it to confirm sell.
							e("Frame", {
								Name = "SellOverlay",
								BackgroundColor3 = Color3.fromRGB(170, 30, 30),
								BackgroundTransparency = 0.2,
								Size = UDim2.fromScale(1, 1),
								Visible = false,
								ZIndex = 20,
								BorderSizePixel = 0,
								Corner = UDim.new(0, 6),
								Ref = function(i) refs.sellOverlay = i end,
								Children = {
									Primitives.Label({
										Text = "SELL — 0g",
										Size = UDim2.fromScale(1, 1),
										TextXAlignment = Enum.TextXAlignment.Center,
										TextYAlignment = Enum.TextYAlignment.Center,
										Font = Theme.Font,
										TextSize = 24,
										TextColor3 = Color3.fromRGB(255, 240, 240),
										TextStrokeTransparency = 0.4,
										ZIndex = 21,
										Ref = function(i) refs.sellLabel = i end,
									}),
									e("TextButton", {
										BackgroundTransparency = 1,
										Size = UDim2.fromScale(1, 1),
										Text = "",
										AutoButtonColor = false,
										ZIndex = 22,
										Events = {
											MouseButton1Click = function()
												if self.props.onSellCarried then self.props.onSellCarried() end
											end,
										},
									}),
								},
							}),
						},
					}),
				},
			}),
		},
	})
end

-- Tally champion IDs currently owned (board + bench, any star).
local function ownedCounts(state)
	local out = {}
	local function add(slot)
		if slot and slot.championId then
			out[slot.championId] = (out[slot.championId] or 0) + 1
		end
	end
	if state.board then for _, s in pairs(state.board) do add(s) end end
	if state.bench then for _, s in pairs(state.bench) do add(s) end end
	return out
end

local function setMatchShine(cardRefs, on)
	local stroke = cardRefs.matchStroke
	if not stroke then return end
	if cardRefs.matchTween then
		cardRefs.matchTween:Cancel()
		cardRefs.matchTween = nil
	end
	if on then
		stroke.Transparency = 0
		-- Slow breathe between fully visible and half-faded for the shine.
		local tween = TweenService:Create(
			stroke,
			TweenInfo.new(0.9, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
			{ Transparency = 0.55 }
		)
		tween:Play()
		cardRefs.matchTween = tween
	else
		stroke.Transparency = 1
	end
end

function Shop:OnUpdate(state)
	local refs = self.refs
	local shop = state.shop
	local gold = state.gold or 0
	local owned = ownedCounts(state)

	if state.level ~= nil then
		refs.levelLabel.Text = "Lv. " .. tostring(state.level)
	end
	if state.xp ~= nil or state.xpNeed ~= nil then
		local x = state.xp or 0
		local n = state.xpNeed or 0
		refs.xpLabel.Text = string.format("%d/%d", x, n)
		local frac = (n > 0) and math.clamp(x / n, 0, 1) or 1
		refs.xpFill.Size = UDim2.new(frac, 0, 1, 0)
	end
	if state.gold ~= nil then
		refs.gold.Text = tostring(gold)
	end
	if state.shopLocked ~= nil then
		if state.shopLocked then
			refs.lockButton.BackgroundColor3 = Theme.Colors.Accent
			refs.lockButton.TextColor3 = Color3.fromRGB(20, 22, 28)
		else
			refs.lockButton.BackgroundColor3 = Color3.fromRGB(60, 70, 90)
			refs.lockButton.TextColor3 = Theme.Colors.TextMuted
		end
	end

	for i = 1, Config.Economy.ShopSize do
		local cardRefs = refs.cards[i]
		local id = shop and shop[i]
		if id and id ~= false then
			local champ = Champions.Get(id)
			if champ then
				cardRefs.frame.BackgroundColor3 = Theme.Colors.Panel
				cardRefs.frame.Visible = true
				cardRefs.name.Text = champ.name
				cardRefs.name.TextColor3 = COST_COLOR[champ.cost] or Theme.Colors.Text
				cardRefs.traits.Text = table.concat(champ.traits, " · ")
				cardRefs.cost.Text = tostring(champ.cost) .. "g"
				cardRefs.cost.TextColor3 = gold >= champ.cost
					and Theme.Colors.Gold
					or Color3.fromRGB(160, 80, 80)
				setMatchShine(cardRefs, (owned[id] or 0) > 0)
				cardRefs.currentId = id
			end
		else
			cardRefs.frame.BackgroundColor3 = Color3.fromRGB(20, 22, 28)
			cardRefs.name.Text = ""
			cardRefs.traits.Text = ""
			cardRefs.cost.Text = ""
			setMatchShine(cardRefs, false)
			cardRefs.currentId = nil
		end
	end
end

-- Driven by DragController. info = { name, sellValue, star } while a unit is
-- in hand; nil when no drag is active.
function Shop:SetDragState(info)
	local refs = self.refs
	if not refs.sellOverlay or not refs.sellLabel then return end
	if info then
		refs.sellLabel.Text = ("SELL  %s  —  %dg"):format(info.name, info.sellValue)
		refs.sellOverlay.Visible = true
	else
		refs.sellOverlay.Visible = false
	end
end

return Shop
