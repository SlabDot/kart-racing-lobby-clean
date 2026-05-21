--!nonstrict
-- Mech/Pads: standable purchase-pad platforms. Step on, pay, trigger.
--
-- Pads.create(padPart, {
--   price = 100, currency = "Cash",
--   label = "Unlock Floor 2",
--   onPurchase = function(player) ... end,
--   canBuy = function(player) return true end,   -- optional gate (prereqs)
-- })
-- Uses Mech/Zone for detection and Mech/Currency for the spend.

local Zone     = require(script.Parent.Zone)
local Currency = require(script.Parent.Currency)
local UI       = require(script.Parent.Parent.UI.Core)
local Theme    = require(script.Parent.Parent.UI.Theme)
local Format   = require(script.Parent.Parent.Format)
local Maid     = require(script.Parent.Parent.Maid)

local Pads = {}

function Pads.create(part: BasePart, cfg)
	assert(part:IsA("BasePart"), "Pads.create: part must be a BasePart")
	local zone = Zone.new({ part }, { pollHz = 6 })
	local maid = Maid.new()
	maid:Give(zone)

	-- Build a label above the pad.
	local bb = Instance.new("BillboardGui")
	bb.AlwaysOnTop = true
	bb.Size = UDim2.fromOffset(220, 80)
	bb.StudsOffset = Vector3.new(0, 4, 0)
	bb.LightInfluence = 0
	bb.Parent = part

	local card = UI.Frame{
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Theme.color("panel"),
		BackgroundTransparency = 0.1,
		UI.Corner(8),
		UI.Stroke(1, Theme.color("stroke")),
	}
	card.Parent = bb
	UI.Text{
		Text = cfg.label or "",
		Size = UDim2.new(1, 0, 0, 28),
		Position = UDim2.fromOffset(0, 6),
		TextColor3 = Theme.color("text"),
		Font = Theme.font("display"), TextSize = 18,
		TextXAlignment = Enum.TextXAlignment.Center,
	}.Parent = card
	UI.Text{
		Text = "$" .. Format.Number(cfg.price or 0),
		Size = UDim2.new(1, 0, 0, 32),
		Position = UDim2.fromOffset(0, 36),
		TextColor3 = Theme.color("cash"),
		Font = Theme.font("display"), TextSize = 24,
		TextXAlignment = Enum.TextXAlignment.Center,
	}.Parent = card

	maid:Give(zone.entered:Connect(function(player)
		if cfg.canBuy and not cfg.canBuy(player) then return end
		local price = cfg.price or 0
		if Currency.balance(player, cfg.currency or "Cash") < price then return end
		if not Currency.spend(player, cfg.currency or "Cash", price) then return end
		cfg.onPurchase(player)
		if cfg.oneShot ~= false then
			maid:Destroy()
			bb:Destroy()
		end
	end))

	return { zone = zone, billboard = bb, Destroy = function() maid:Destroy(); bb:Destroy() end }
end

return Pads
