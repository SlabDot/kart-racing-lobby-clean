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
local TweenService      = game:GetService("TweenService")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))
local Tokens     = require(Framework:WaitForChild("Tokens"))
local Touch      = require(Framework:WaitForChild("Touch"))

local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local Config       = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))
local SoundManager = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("SoundManager"))

local COST_COLOR = {
	[1] = Color3.fromRGB(180, 180, 180),
	[2] = Color3.fromRGB(120, 200, 120),
	[3] = Color3.fromRGB(80, 160, 220),
	[4] = Color3.fromRGB(200, 100, 220),
	[5] = Color3.fromRGB(240, 200, 80),
}

-- ── Feel tunables ────────────────────────────────────────────────────────
-- Card reactions: hover lifts to BASE→HOVER, a buy "punch" peaks at PUNCH
-- then settles to whichever rest scale matches the cursor state, and a
-- can't-afford click does a quick wobble through OVERSHOOT/UNDERSHOOT
-- before returning. Scale is isolated via UIScale so it never fights with
-- OnUpdate-driven Background/Stroke writes.
local CARD_SCALE_BASE      = 1.0
local CARD_SCALE_HOVER     = 1.07
local CARD_SCALE_PUNCH     = 1.14
local CARD_WOBBLE_OVER     = 1.04
local CARD_WOBBLE_UNDER    = 0.94
local HOVER_TWEEN_DUR      = 0.10
local PUNCH_UP_DUR         = 0.07
local PUNCH_DOWN_DUR       = 0.13
local WOBBLE_STEP_DUR      = 0.06
local WOBBLE_BACK_DUR      = 0.10

-- Number tick: gold counts up/down toward target rather than snapping.
local GOLD_TWEEN_DUR       = 0.30
local XP_BAR_TWEEN_DUR     = 0.35
local SELL_OVERLAY_FADE    = 0.10
local SELL_OVERLAY_REST_T  = 0.20  -- the "open" transparency of the red sell box

-- ── Streak bar tunables ──────────────────────────────────────────────────
-- TFT pays out at consecutive 2/3/4/5+ streaks. We render four pips that
-- light up to abs(streak)-1 (so a 2-streak lights one pip, a 5+-streak
-- lights all four). Color is win-green or loss-red based on streak sign.
local STREAK_PIP_COUNT     = 4
local STREAK_COLOR_WIN     = Color3.fromRGB(120, 220, 140)
local STREAK_COLOR_LOSS    = Color3.fromRGB(230, 110, 110)
local STREAK_COLOR_OFF     = Color3.fromRGB(60, 70, 90)
local INCOME_TOOLTIP_W     = 260
local INCOME_TOOLTIP_FADE  = 0.08
-- RichText color hex (for inline muted progression hints).
local TIP_MUTED_HEX        = "rgb(150,160,180)"
local TIP_WIN_HEX          = "rgb(120,220,140)"
local TIP_LOSS_HEX         = "rgb(230,110,110)"
local TIP_GOLD_HEX         = "rgb(255,196,64)"

-- Compute the next-round income breakdown from the current state. Mirrors
-- RoundManager.awardIncome but is read-only — used to drive the income
-- tooltip. The augment edges (noInterest, interestCapBoost, …) are not
-- modeled here: the tooltip is a hint, not a contract.
local function computeIncomePreview(state)
	local eco = Config.Economy
	local gold = state.gold or 0
	local base = eco.IncomePerRound

	-- Interest: 1g per 10g held, capped at InterestMax.
	-- nextInterestGold is the threshold *amount of gold* at which the next
	-- interest tick is earned (nil at cap).
	local interestRate = math.floor(gold / 10) * eco.InterestPerTen
	local interest = math.min(interestRate, eco.InterestMax)
	local interestAtCap = interest >= eco.InterestMax
	local nextInterestGold, nextInterestBonus
	if not interestAtCap then
		nextInterestGold = (interestRate + 1) * 10
		nextInterestBonus = math.min(interest + eco.InterestPerTen, eco.InterestMax)
	end

	-- Streak: |streak| → gold via StreakBonus[2..5]. Sub-2 = 0g (no payout).
	local streak = state.streak or 0
	local streakAbs = math.abs(streak)
	local streakBucket = math.min(math.max(streakAbs, 0), 5)
	local streakGold = eco.StreakBonus[streakBucket] or 0
	local streakAtMax = streakAbs >= 5
	-- Next bonus tier: scan upwards for the first tier that pays strictly
	-- more than the current bucket. Returns the tier (e.g. 4) and its
	-- payout (e.g. 2g) so the tooltip can show "+2g at 4".
	local nextStreakTier, nextStreakBonus
	if not streakAtMax then
		for tier = streakAbs + 1, 5 do
			local b = eco.StreakBonus[tier]
			if b and b > streakGold then
				nextStreakTier = tier
				nextStreakBonus = b
				break
			end
		end
	end

	local winBonus = (state.lastResult == "win") and 1 or 0
	return {
		gold              = gold,
		base              = base,
		interest          = interest,
		interestCap       = eco.InterestMax,
		interestAtCap     = interestAtCap,
		nextInterestGold  = nextInterestGold,
		nextInterestBonus = nextInterestBonus,
		streak            = streak,
		streakGold        = streakGold,
		streakAtMax       = streakAtMax,
		nextStreakTier    = nextStreakTier,
		nextStreakBonus   = nextStreakBonus,
		winBonus          = winBonus,
		lastResult        = state.lastResult,
		total             = base + interest + streakGold + winBonus,
	}
end

-- Tween a card's UIScale to `target` over `dur`. Cancels any in-flight
-- tween on the same card so back-to-back hover/click events don't fight.
-- Returns the tween for callers that want to chain `.Completed`.
local function tweenCardScale(cardRefs, target, dur, style, dir)
	if not cardRefs.scale then return end
	if cardRefs.scaleTween then cardRefs.scaleTween:Cancel() end
	local tw = TweenService:Create(
		cardRefs.scale,
		TweenInfo.new(dur, style or Enum.EasingStyle.Quad, dir or Enum.EasingDirection.Out),
		{ Scale = target }
	)
	cardRefs.scaleTween = tw
	tw:Play()
	return tw
end

-- Rest scale depends on whether the cursor is currently over the card —
-- a buy click that lands during hover should settle to the hover scale,
-- not back to base.
local function restScale(cardRefs)
	return cardRefs.hovered and CARD_SCALE_HOVER or CARD_SCALE_BASE
end

-- Buy "punch": quick up, slower settle. Played on every click so the user
-- gets the same tactile bump regardless of server outcome on successful buys.
local function playPunch(cardRefs)
	local up = tweenCardScale(cardRefs, CARD_SCALE_PUNCH, PUNCH_UP_DUR)
	if not up then return end
	up.Completed:Connect(function(state)
		if state ~= Enum.PlaybackState.Completed then return end
		tweenCardScale(cardRefs, restScale(cardRefs), PUNCH_DOWN_DUR, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
	end)
end

-- Reject wobble: small overshoot, undershoot, then settle. Communicates
-- "no" without touching colors (which OnUpdate owns).
local function playReject(cardRefs)
	local s1 = tweenCardScale(cardRefs, CARD_WOBBLE_OVER, WOBBLE_STEP_DUR)
	if not s1 then return end
	s1.Completed:Connect(function(state)
		if state ~= Enum.PlaybackState.Completed then return end
		local s2 = tweenCardScale(cardRefs, CARD_WOBBLE_UNDER, WOBBLE_STEP_DUR)
		if not s2 then return end
		s2.Completed:Connect(function(state2)
			if state2 ~= Enum.PlaybackState.Completed then return end
			tweenCardScale(cardRefs, restScale(cardRefs), WOBBLE_BACK_DUR)
		end)
	end)
end

local Shop = Component.extend("Shop")
Component.bindNew(Shop)

-- Shop bar slides up from the bottom edge so the player sees it "dock"
-- when planning starts. Exit slides back down at combat phase.
Shop.Transitions = { enter = "SlideUp", exit = "SlideUp" }

local function buildCard(self, index)
	local refs = self.refs
	local cardRefs = {}
	refs.cards[index] = cardRefs
	local cardW = Tokens.Pick(Tokens.Shop.CardW)
	local cardH = Tokens.Pick(Tokens.Shop.CardH)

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
				TextSize = Tokens.Pick(Tokens.Shop.NameTextSize),
				Ref = function(i) cardRefs.name = i end,
			}),
			Primitives.Label({
				Text = "—",
				Size = UDim2.new(1, -12, 0, 16),
				Position = UDim2.fromOffset(6, 26),
				TextXAlignment = Enum.TextXAlignment.Center,
				TextColor3 = Theme.Colors.TextMuted,
				TextSize = Tokens.Pick(Tokens.Shop.TraitsTextSize),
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
						TextSize = Tokens.Pick(Tokens.Shop.CostTextSize),
						Ref = function(i) cardRefs.cost = i end,
					}),
				},
			}),
			e("TextButton", {
				BackgroundTransparency = 1,
				Size = UDim2.fromScale(1, 1),
				Text = "",
				AutoButtonColor = false,
				-- Activated (not Activated) so taps register on touch.
				-- Hover lift + ShopTooltip trigger route through Touch.BindHover
				-- so mobile gets tap-toggle, desktop keeps MouseEnter/Leave.
				Ref = function(btn)
					btn.Activated:Connect(function()
						local cr = refs.cards[index]
						if cr then
							local cost = cr.currentCost
							local affordable = cr.currentId and cost
								and (self._gold or 0) >= cost
							if affordable then
								playPunch(cr)
								SoundManager.play("buy")
							else
								playReject(cr)
								SoundManager.play("error")
							end
						end
						if self.props.onBuy then self.props.onBuy(index) end
					end)
					self:Track(Touch.BindHover(btn,
						function()
							local cr = refs.cards[index]
							if cr then
								cr.hovered = true
								if not cr.scaleTween or cr.scaleTween.PlaybackState ~= Enum.PlaybackState.Playing then
									tweenCardScale(cr, CARD_SCALE_HOVER, HOVER_TWEEN_DUR)
								end
								if cr.currentId and self.props.onHoverCard then
									self.props.onHoverCard(cr.currentId)
								end
							end
						end,
						function()
							local cr = refs.cards[index]
							if cr then
								cr.hovered = false
								if not cr.scaleTween or cr.scaleTween.PlaybackState ~= Enum.PlaybackState.Playing then
									tweenCardScale(cr, CARD_SCALE_BASE, HOVER_TWEEN_DUR)
								end
							end
							if self.props.onHoverCard then self.props.onHoverCard(nil) end
						end))
				end,
			}),
			-- UIScale used by hover/punch/wobble tweens. Lives on the card
			-- frame so the entire visual (background + labels + stroke)
			-- scales together; layout treats the un-scaled size so neighbor
			-- cards don't shift when this one lifts.
			e("UIScale", {
				Scale = 1,
				Ref = function(i) cardRefs.scale = i end,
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
	local btnH = Tokens.Pick(Tokens.Shop.BtnH)
	local btnTextSize  = Tokens.Pick(Tokens.Shop.BtnTextSize)
	local lockTextSize = Tokens.Pick(Tokens.Shop.LockTextSize)

	-- Build the streak pips up front so we can hand the array to the
	-- Pips frame's Children list. Each pip stores its ref into
	-- refs.streakPips so OnUpdate can recolor them per streak length.
	refs.streakPips = {}
	local pipChildren = {}
	for i = 1, STREAK_PIP_COUNT do
		table.insert(pipChildren, e("Frame", {
			LayoutOrder = i,
			Size = UDim2.fromOffset(10, 10),
			BackgroundColor3 = STREAK_COLOR_OFF,
			BorderSizePixel = 0,
			Corner = UDim.new(1, 0),
			Ref = function(inst) refs.streakPips[i] = inst end,
		}))
	end
	refs._pipChildren = pipChildren  -- referenced from the Pips frame below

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
			-- Row 3: Gold row — coin icon + value, hoverable to surface the
			-- next-round income breakdown. The wrap-frame is the hover
			-- target so the entire row (icon + value) acts as one button,
			-- not just the value label.
			e("Frame", {
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, 26),
				LayoutOrder = 3,
				Ref = function(i) refs.goldRow = i end,
				Children = {
					-- Coin disc — drawn as a 20px circle with a "G" centered
					-- inside. Renders the same on every platform vs an emoji
					-- glyph (which depends on font fallbacks).
					e("Frame", {
						AnchorPoint = Vector2.new(0, 0.5),
						Position = UDim2.new(0, 0, 0.5, 0),
						Size = UDim2.fromOffset(20, 20),
						BackgroundColor3 = Color3.fromRGB(255, 200, 60),
						BorderSizePixel = 0,
						Corner = UDim.new(1, 0),
						Stroke = {
							Color = Color3.fromRGB(180, 130, 30),
							Thickness = 1.5,
							Transparency = 0.1,
						},
						Children = {
							Primitives.Label({
								Text = "G",
								Font = Enum.Font.GothamBold,
								TextSize = 12,
								TextColor3 = Color3.fromRGB(80, 50, 0),
								Size = UDim2.fromScale(1, 1),
								TextXAlignment = Enum.TextXAlignment.Center,
								TextYAlignment = Enum.TextYAlignment.Center,
							}),
						},
					}),
					Primitives.Label({
						Text = "0",
						Font = Theme.Font,
						TextSize = 22,
						TextColor3 = Theme.Colors.Gold,
						Size = UDim2.new(1, -28, 1, 0),
						Position = UDim2.fromOffset(26, 0),
						TextXAlignment = Enum.TextXAlignment.Right,
						Ref = function(i) refs.gold = i end,
					}),
					-- Invisible button covering the entire row — captures
					-- hover so the tooltip handler doesn't have to track
					-- two separate sub-rects (icon + label).
					e("TextButton", {
						BackgroundTransparency = 1,
						Size = UDim2.fromScale(1, 1),
						Text = "",
						AutoButtonColor = false,
						Ref = function(btn)
							-- Touch.BindHover routes MouseEnter/Leave on
							-- desktop and tap-toggle on touch so mobile
							-- players can still see the income preview.
							self:Track(Touch.BindHover(btn,
								function() if self._showIncomeTip then self:_showIncomeTip(true)  end end,
								function() if self._showIncomeTip then self:_showIncomeTip(false) end end))
						end,
					}),
				},
			}),
			-- Row 4: Streak bar — four pips + a small bonus label. Lit pips
			-- show consecutive W/Ls of length 2/3/4/5+. Same hover behavior
			-- as the gold row so either surface opens the income tooltip.
			e("Frame", {
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, 14),
				LayoutOrder = 4,
				Ref = function(i) refs.streakRow = i end,
				Children = {
					e("Frame", {
						Name = "Pips",
						BackgroundTransparency = 1,
						AnchorPoint = Vector2.new(0, 0.5),
						Position = UDim2.new(0, 0, 0.5, 0),
						Size = UDim2.new(1, -32, 1, 0),
						Layout = {
							Type = "UIListLayout",
							FillDirection = Enum.FillDirection.Horizontal,
							SortOrder = Enum.SortOrder.LayoutOrder,
							VerticalAlignment = Enum.VerticalAlignment.Center,
							Padding = UDim.new(0, 4),
						},
						Ref = function(i) refs.streakPipsParent = i end,
						Children = refs._pipChildren,
					}),
					Primitives.Label({
						Text = "",
						Font = Theme.Font,
						TextSize = 12,
						TextColor3 = Theme.Colors.TextMuted,
						AnchorPoint = Vector2.new(1, 0.5),
						Position = UDim2.new(1, 0, 0.5, 0),
						Size = UDim2.fromOffset(32, 14),
						TextXAlignment = Enum.TextXAlignment.Right,
						Ref = function(i) refs.streakBonusLabel = i end,
					}),
					e("TextButton", {
						BackgroundTransparency = 1,
						Size = UDim2.fromScale(1, 1),
						Text = "",
						AutoButtonColor = false,
						Ref = function(btn)
							-- Touch.BindHover routes MouseEnter/Leave on
							-- desktop and tap-toggle on touch so mobile
							-- players can still see the income preview.
							self:Track(Touch.BindHover(btn,
								function() if self._showIncomeTip then self:_showIncomeTip(true)  end end,
								function() if self._showIncomeTip then self:_showIncomeTip(false) end end))
						end,
					}),
				},
			}),
			-- Row 5: Buy XP button
			Primitives.Button({
				Text = "Buy XP (4g)",
				Size = UDim2.new(1, 0, 0, btnH),
				LayoutOrder = 5,
				BackgroundColor3 = Color3.fromRGB(80, 150, 220),
				TextColor3 = Color3.fromRGB(255, 255, 255),
				TextSize = btnTextSize,
				Events = {
					Activated = function()
						SoundManager.play("levelup")
						if self.props.onBuyXP then self.props.onBuyXP() end
					end,
				},
			}),
			-- Row 6: Refresh + Lock side-by-side. The lock square is fixed-
			-- width; Refresh fills the remaining row width.
			e("Frame", {
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, btnH),
				LayoutOrder = 6,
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
						TextSize = btnTextSize,
						Events = {
							Activated = function()
								SoundManager.play("refresh")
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
						TextSize = lockTextSize,
						Events = {
							Activated = function()
								SoundManager.play("lock")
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

	-- Sized so 5 cards + player column fit inside a 1280-wide screen without
	-- horizontal overflow. The bar uses AutomaticSize.X so it hugs its
	-- content; these numbers cap the per-card footprint, they don't pad it.
	local cardW = Tokens.Pick(Tokens.Shop.CardW)
	local cardH = Tokens.Pick(Tokens.Shop.CardH)
	local colW  = Tokens.Pick(Tokens.Shop.ColW)
	local colH  = Tokens.Pick(Tokens.Shop.ColH)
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
											Activated = function()
												SoundManager.play("sell")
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
			-- Income preview tooltip — sibling of ShopBar so its size and
			-- visibility don't perturb the bar's horizontal UIListLayout.
			-- Hidden by default; pops above the player column on hover of
			-- either the gold row or the streak bar. Position is set
			-- dynamically in _showIncomeTip from goldRow.AbsolutePosition.
			e("Frame", {
				Name = "IncomeTooltip",
				BackgroundColor3 = Color3.fromRGB(18, 22, 30),
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
				Visible = false,
				AutomaticSize = Enum.AutomaticSize.Y,
				Size = UDim2.fromOffset(INCOME_TOOLTIP_W, 0),
				AnchorPoint = Vector2.new(0, 1),
				Position = UDim2.fromOffset(0, 0),
				ZIndex = 50,
				Corner = UDim.new(0, 6),
				Stroke = {
					Color = Color3.fromRGB(80, 100, 140),
					Thickness = 1,
					Transparency = 1,
				},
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
					Padding = UDim.new(0, 4),
				},
				Ref = function(i) refs.incomeTip = i end,
				Children = {
					Primitives.Label({
						Text = "Next round income",
						Font = Enum.Font.GothamBold,
						TextSize = 13,
						TextColor3 = Color3.fromRGB(255, 220, 140),
						Size = UDim2.new(1, 0, 0, 18),
						TextXAlignment = Enum.TextXAlignment.Left,
						LayoutOrder = 1,
						ZIndex = 51,
					}),
					e("Frame", {
						Size = UDim2.new(1, 0, 0, 1),
						BackgroundColor3 = Color3.fromRGB(80, 100, 140),
						BorderSizePixel = 0,
						LayoutOrder = 2,
						ZIndex = 51,
					}),
					Primitives.Label({
						Text = "",
						RichText = true,
						Font = Theme.Font,
						TextSize = 13,
						TextColor3 = Theme.Colors.Text,
						Size = UDim2.new(1, 0, 0, 16),
						TextXAlignment = Enum.TextXAlignment.Left,
						LayoutOrder = 3,
						ZIndex = 51,
						Ref = function(i) refs.incomeTipBase = i end,
					}),
					Primitives.Label({
						Text = "",
						RichText = true,
						Font = Theme.Font,
						TextSize = 13,
						TextColor3 = Theme.Colors.Text,
						Size = UDim2.new(1, 0, 0, 16),
						TextXAlignment = Enum.TextXAlignment.Left,
						LayoutOrder = 4,
						ZIndex = 51,
						Ref = function(i) refs.incomeTipInterest = i end,
					}),
					Primitives.Label({
						Text = "",
						RichText = true,
						Font = Theme.Font,
						TextSize = 13,
						TextColor3 = Theme.Colors.Text,
						Size = UDim2.new(1, 0, 0, 16),
						TextXAlignment = Enum.TextXAlignment.Left,
						LayoutOrder = 5,
						ZIndex = 51,
						Ref = function(i) refs.incomeTipStreak = i end,
					}),
					Primitives.Label({
						Text = "",
						RichText = true,
						Font = Theme.Font,
						TextSize = 13,
						TextColor3 = Theme.Colors.Text,
						Size = UDim2.new(1, 0, 0, 16),
						TextXAlignment = Enum.TextXAlignment.Left,
						LayoutOrder = 6,
						ZIndex = 51,
						Ref = function(i) refs.incomeTipWin = i end,
					}),
					e("Frame", {
						Size = UDim2.new(1, 0, 0, 1),
						BackgroundColor3 = Color3.fromRGB(80, 100, 140),
						BorderSizePixel = 0,
						LayoutOrder = 7,
						ZIndex = 51,
					}),
					Primitives.Label({
						Text = "",
						RichText = true,
						Font = Enum.Font.GothamBold,
						TextSize = 14,
						TextColor3 = Theme.Colors.Gold,
						Size = UDim2.new(1, 0, 0, 18),
						TextXAlignment = Enum.TextXAlignment.Left,
						LayoutOrder = 8,
						ZIndex = 51,
						Ref = function(i) refs.incomeTipTotal = i end,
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
		-- Tween the bar fill; cancel any in-flight tween so rapid XP
		-- gains don't queue up multiple competing animations.
		if self._xpTween then self._xpTween:Cancel() end
		self._xpTween = TweenService:Create(
			refs.xpFill,
			TweenInfo.new(XP_BAR_TWEEN_DUR, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ Size = UDim2.new(frac, 0, 1, 0) }
		)
		self._xpTween:Play()
	end
	if state.gold ~= nil then
		-- Cache for the click-affordability predictor before the tick.
		self._gold = gold
		self:_tickGold(gold)
	end
	-- Streak bar + last-result drive the income tooltip; stash for later.
	if state.streak ~= nil then self._streak = state.streak end
	if state.lastResult ~= nil then self._lastResult = state.lastResult end
	self:_updateStreakBar()
	-- If the tooltip is currently open, refresh its contents in place.
	if refs.incomeTip and refs.incomeTip.Visible then
		self:_renderIncomeTip()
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
				cardRefs.currentCost = champ.cost
			end
		else
			cardRefs.frame.BackgroundColor3 = Color3.fromRGB(20, 22, 28)
			cardRefs.name.Text = ""
			cardRefs.traits.Text = ""
			cardRefs.cost.Text = ""
			setMatchShine(cardRefs, false)
			cardRefs.currentId = nil
			cardRefs.currentCost = nil
		end
	end
end

-- Animate the gold label counting toward `target` from whatever value is
-- currently displayed. Uses a NumberValue as the tween source so we can
-- drive the label text from its Changed signal. Cancels prior tween so
-- bursts of state pushes don't stack.
function Shop:_tickGold(target)
	local label = self.refs.gold
	if not label then return end
	local from = self._displayedGold or tonumber(label.Text) or target
	if from == target then
		label.Text = tostring(target)
		self._displayedGold = target
		return
	end
	if self._goldTween then self._goldTween:Cancel() end
	if self._goldConn then self._goldConn:Disconnect() end
	if self._goldNV then self._goldNV:Destroy() end

	local nv = Instance.new("NumberValue")
	nv.Value = from
	self._goldNV = nv
	self._goldConn = nv.Changed:Connect(function(v)
		local rounded = math.floor(v + 0.5)
		label.Text = tostring(rounded)
		self._displayedGold = rounded
	end)
	local tw = TweenService:Create(
		nv,
		TweenInfo.new(GOLD_TWEEN_DUR, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Value = target }
	)
	self._goldTween = tw
	tw.Completed:Connect(function()
		label.Text = tostring(target)
		self._displayedGold = target
		if self._goldConn then self._goldConn:Disconnect() self._goldConn = nil end
		if self._goldNV then self._goldNV:Destroy() self._goldNV = nil end
		if self._goldTween == tw then self._goldTween = nil end
	end)
	tw:Play()
end

-- Streak bar: light pip[i] when abs(streak) > i (so streak of 2 lights pip 1,
-- streak of 5+ lights all four). Color depends on streak sign — win-green
-- for positive, loss-red for negative. The bonus label to the right shows
-- the current streak gold payout (empty when streak isn't yet 2).
function Shop:_updateStreakBar()
	local refs = self.refs
	if not refs.streakPips then return end
	local streak = self._streak or 0
	local lit = math.min(math.abs(streak), STREAK_PIP_COUNT + 1) - 1
	local color = streak > 0 and STREAK_COLOR_WIN
		or (streak < 0 and STREAK_COLOR_LOSS or STREAK_COLOR_OFF)
	for i = 1, STREAK_PIP_COUNT do
		local pip = refs.streakPips[i]
		if pip then
			pip.BackgroundColor3 = (i <= lit) and color or STREAK_COLOR_OFF
		end
	end
	if refs.streakBonusLabel then
		local eco = Config.Economy
		local absStreak = math.min(math.abs(streak), 5)
		local bonus = eco.StreakBonus[absStreak] or 0
		if bonus > 0 then
			refs.streakBonusLabel.Text = "+" .. tostring(bonus) .. "g"
			refs.streakBonusLabel.TextColor3 = color
		else
			refs.streakBonusLabel.Text = ""
		end
	end
end

-- Populate the income tooltip from the cached state. Called both on hover
-- (initial open) and on OnUpdate while the tooltip is visible. Uses
-- RichText so we can inline a muted progression hint ("+1g at 40g",
-- "(MAX)") on the same line as each row.
function Shop:_renderIncomeTip()
	local refs = self.refs
	if not refs.incomeTip then return end
	local preview = computeIncomePreview({
		gold       = self._gold,
		streak     = self._streak,
		lastResult = self._lastResult,
	})

	local function muted(s)
		return string.format(' <font color="%s">%s</font>', TIP_MUTED_HEX, s)
	end
	local function goldVal(n)
		return string.format('<font color="%s">+%dg</font>', TIP_GOLD_HEX, n)
	end

	-- Base income — always 5g; flat.
	refs.incomeTipBase.Text = "Base: " .. goldVal(preview.base)

	-- Interest row. Always shows held gold; trailing hint flips between
	-- "+1g at Xg" (progressing) and "MAX" (at cap).
	local interestHint
	if preview.interestAtCap then
		interestHint = muted(("(MAX at %dg)"):format(preview.interestCap * 10))
	else
		interestHint = muted(("(have %dg, +1g at %dg)"):format(
			preview.gold, preview.nextInterestGold))
	end
	refs.incomeTipInterest.Text = "Interest: " .. goldVal(preview.interest) .. interestHint

	-- Streak row. Visible whenever |streak| ≥ 1 so the player can read
	-- progression even before the +1g threshold (e.g. "1 win, +1g at 2").
	-- The label is colored green for wins, red for losses; the value
	-- stays in gold-yellow.
	local streakAbs = math.abs(preview.streak)
	if streakAbs >= 1 then
		local isWin = preview.streak > 0
		local labelColor = isWin and TIP_WIN_HEX or TIP_LOSS_HEX
		local kind = isWin and "Win" or "Loss"
		local valStr = (preview.streakGold > 0)
			and goldVal(preview.streakGold)
			or string.format('<font color="%s">+0g</font>', TIP_MUTED_HEX)
		local hint = ""
		if preview.streakAtMax then
			hint = muted("(MAX)")
		elseif preview.nextStreakTier then
			hint = muted(("(+%dg at %d)"):format(preview.nextStreakBonus, preview.nextStreakTier))
		end
		refs.incomeTipStreak.Text = string.format(
			'<font color="%s">%s streak (%d):</font> %s%s',
			labelColor, kind, streakAbs, valStr, hint)
		refs.incomeTipStreak.Visible = true
	else
		refs.incomeTipStreak.Text = ""
		refs.incomeTipStreak.Visible = false
	end

	-- Win bonus (the flat +1g for winning last round).
	if preview.winBonus > 0 then
		refs.incomeTipWin.Text = string.format(
			'<font color="%s">Win:</font> %s%s',
			TIP_WIN_HEX, goldVal(preview.winBonus), muted("(last round)"))
		refs.incomeTipWin.Visible = true
	else
		refs.incomeTipWin.Text = ""
		refs.incomeTipWin.Visible = false
	end

	refs.incomeTipTotal.Text = ("Total next round: +%dg"):format(preview.total)
end

-- Show/hide the income tooltip. On show, fade in + reposition above the
-- gold row using its AbsolutePosition (the tooltip is a ScreenGui-level
-- sibling so it draws above ShopBar and ignores its UIListLayout).
function Shop:_showIncomeTip(show)
	local refs = self.refs
	if not refs.incomeTip then return end
	if self._incomeTipTween then self._incomeTipTween:Cancel() self._incomeTipTween = nil end
	local fadeInfo = TweenInfo.new(INCOME_TOOLTIP_FADE, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	if show then
		self:_renderIncomeTip()
		-- Position: anchor (0, 1) means the tooltip's bottom-left meets
		-- the chosen point. Set it to the player column's top-left minus
		-- a small gap so the tooltip floats just above the gold row.
		local row = refs.goldRow
		if row then
			local ap = row.AbsolutePosition
			refs.incomeTip.Position = UDim2.fromOffset(ap.X, ap.Y - 6)
		end
		refs.incomeTip.Visible = true
		refs.incomeTip.BackgroundTransparency = 1
		local strokeChild = refs.incomeTip:FindFirstChildOfClass("UIStroke")
		if strokeChild then strokeChild.Transparency = 1 end
		self._incomeTipTween = TweenService:Create(refs.incomeTip, fadeInfo, { BackgroundTransparency = 0.05 })
		self._incomeTipTween:Play()
		if strokeChild then
			TweenService:Create(strokeChild, fadeInfo, { Transparency = 0.15 }):Play()
		end
	else
		local tip = refs.incomeTip
		self._incomeTipTween = TweenService:Create(tip, fadeInfo, { BackgroundTransparency = 1 })
		local strokeChild = tip:FindFirstChildOfClass("UIStroke")
		if strokeChild then
			TweenService:Create(strokeChild, fadeInfo, { Transparency = 1 }):Play()
		end
		self._incomeTipTween:Play()
		task.delay(INCOME_TOOLTIP_FADE, function()
			-- Don't hide if a new MouseEnter re-opened the tooltip during the fade.
			if tip and tip.BackgroundTransparency >= 0.99 then
				tip.Visible = false
			end
		end)
	end
end

-- Driven by DragController. info = { name, sellValue, star } while a unit is
-- in hand; nil when no drag is active. Fades in/out so the overlay doesn't
-- pop on top of the shop bar the instant the player picks something up.
function Shop:SetDragState(info)
	local refs = self.refs
	if not refs.sellOverlay or not refs.sellLabel then return end
	if self._sellTween then self._sellTween:Cancel() self._sellTween = nil end
	local info_in = TweenInfo.new(SELL_OVERLAY_FADE, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	if info then
		refs.sellLabel.Text = ("SELL  %s  —  %dg"):format(info.name, info.sellValue)
		refs.sellOverlay.Visible = true
		refs.sellOverlay.BackgroundTransparency = 1
		refs.sellLabel.TextTransparency = 1
		self._sellTween = TweenService:Create(refs.sellOverlay, info_in, { BackgroundTransparency = SELL_OVERLAY_REST_T })
		self._sellTween:Play()
		TweenService:Create(refs.sellLabel, info_in, { TextTransparency = 0 }):Play()
	else
		-- Capture refs locally so a fast pickup-then-drop sequence doesn't
		-- hide the overlay we just re-shown.
		local overlay, label = refs.sellOverlay, refs.sellLabel
		self._sellTween = TweenService:Create(overlay, info_in, { BackgroundTransparency = 1 })
		TweenService:Create(label, info_in, { TextTransparency = 1 }):Play()
		self._sellTween:Play()
		task.delay(SELL_OVERLAY_FADE, function()
			-- Only hide if no new drag state arrived during the fade.
			if overlay and overlay.BackgroundTransparency >= 0.99 then
				overlay.Visible = false
			end
		end)
	end
end

return Shop
