--[[
	CurrencyHUD — top-left badge showing account level + XP bar + coin
	counter. Reads from the client ProfileStore (no remote of its own).

	Layout:
	  [LV 5]   [coin] 245
	  ===xp==========

	Updates on every ProfileStore.Changed push.
--]]

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))
local Tokens     = require(Framework:WaitForChild("Tokens"))

local CurrencyHUD = Component.extend("CurrencyHUD")
Component.bindNew(CurrencyHUD)

CurrencyHUD.Transitions = { enter = "Fade", exit = "Fade" }

-- XP curve mirror — same numbers as server `ProfileLevel.XpToNext` so the
-- bar fills correctly without a server round-trip. Duplicated here so the
-- client doesn't need to require a ServerScriptService module.
local BASE_XP   = 100
local CURVE_EXP = 1.4
local function xpToNext(level)
	if level >= 100 then return math.huge end
	return math.floor(BASE_XP * (level ^ CURVE_EXP))
end

function CurrencyHUD:Render()
	local refs = self.refs
	-- All platform-conditional sizing lives in Tokens.Currency so the
	-- card can be retuned in one place.
	local cardW = Tokens.Pick(Tokens.Currency.CardW)
	local cardH = Tokens.Pick(Tokens.Currency.CardH)
	local posY  = Tokens.Pick(Tokens.Currency.TopY)

	local panel = Primitives.Panel({
		Name = "Card",
		AnchorPoint = Vector2.new(0, 0),
		Position = UDim2.fromOffset(Tokens.Currency.LeftX, posY),
		Size = UDim2.fromOffset(cardW, cardH),
		BackgroundColor3 = Color3.fromRGB(18, 22, 32),
		Padding = {
			PaddingLeft   = UDim.new(0, 10),
			PaddingRight  = UDim.new(0, 10),
			PaddingTop    = UDim.new(0, 8),
			PaddingBottom = UDim.new(0, 8),
		},
		Ref = function(inst) refs.card = inst end,
		Children = {
			-- Level pill.
			Primitives.Label({
				Position = UDim2.fromOffset(0, 0),
				Size = UDim2.fromOffset(54, 20),
				Font = Theme.Font,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = Color3.fromRGB(255, 220, 100),
				Text = "LV 1",
				Ref = function(inst) refs.levelLabel = inst end,
			}),
			-- Coin badge (right side).
			Primitives.Label({
				Position = UDim2.new(1, -100, 0, 0),
				Size = UDim2.fromOffset(100, 20),
				Font = Theme.Font,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Right,
				TextColor3 = Color3.fromRGB(240, 200, 80),
				Text = "● 0",
				Ref = function(inst) refs.coinLabel = inst end,
			}),
			-- XP bar background.
			e("Frame", {
				Position = UDim2.fromOffset(0, 26),
				Size = UDim2.new(1, 0, 0, 8),
				BackgroundColor3 = Color3.fromRGB(28, 32, 44),
				BorderSizePixel = 0,
				Corner = UDim.new(0, 3),
				Children = {
					e("Frame", {
						Name = "Fill",
						Size = UDim2.new(0, 0, 1, 0),
						BackgroundColor3 = Color3.fromRGB(120, 200, 255),
						BorderSizePixel = 0,
						Corner = UDim.new(0, 3),
						Ref = function(inst) refs.xpFill = inst end,
					}),
				},
			}),
			-- XP text under the bar.
			Primitives.Label({
				Position = UDim2.fromOffset(0, 36),
				Size = UDim2.new(1, 0, 0, 12),
				Font = Theme.FontRegular,
				TextSize = 11,
				TextXAlignment = Enum.TextXAlignment.Right,
				TextColor3 = Theme.Colors.TextMuted,
				Text = "0 / 100 XP",
				Ref = function(inst) refs.xpLabel = inst end,
			}),
		},
	})

	return e("ScreenGui", {
		Name = "CurrencyHUD",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 10,
		Ref = function(inst) refs.root = inst end,
		Children = { panel },
	})
end

function CurrencyHUD:Update(snapshot)
	if not snapshot then return end
	local refs = self.refs
	local lvl = snapshot.level or 1
	local xp  = snapshot.xp or 0
	local need = xpToNext(lvl)

	refs.levelLabel.Text = ("LV %d"):format(lvl)
	refs.coinLabel.Text  = ("● %s"):format(tostring(snapshot.coins or 0))
	local frac = need > 0 and math.clamp(xp / need, 0, 1) or 0
	refs.xpFill.Size = UDim2.new(frac, 0, 1, 0)
	if need == math.huge then
		refs.xpLabel.Text = "MAX"
	else
		refs.xpLabel.Text = ("%d / %d XP"):format(xp, need)
	end
end

return CurrencyHUD
