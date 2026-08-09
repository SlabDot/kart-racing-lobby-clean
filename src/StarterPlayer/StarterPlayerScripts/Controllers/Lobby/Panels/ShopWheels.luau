--!strict
--@title: ShopWheels
--[[@description:
	The Wheels section of the shop: one card per crate, each sold in bulk tiers. "Wheel" is the
	player-facing name for a crate -- the prize-wheel reveal is what opening one looks like, so the
	shelf is branded after the payoff rather than after the item.

	Bound by ExclusiveShopController; not a lifecycle module.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local CrateConfig = require(Config.CrateConfig)
local CatalogKinds = require(Config.CatalogKinds)
local IconConfig = require(Config.IconConfig)
local ItemConfig = require(Config.ItemConfig)
local ItemShopConfig = require(Config.ItemShopConfig)
local KartShopConfig = require(Config.KartShopConfig)
local RarityConfig = require(Config.RarityConfig)
local Network = require(ReplicatedStorage.Scripts.Network)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Money = require(SharedUI:WaitForChild("Money"))
local PrizeModel = require(Controllers:WaitForChild("Rewards"):WaitForChild("PrizeModel"))
local SprayPreview = require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("SprayPreview"))

local ShopWheels = {}

-- Keyed off the card's authored Title, not its child order: both cards are named "Frame", and this
-- panel has already been broken once by code that assumed an ordering the art was free to change.
-- Order is only the fallback, for a card whose title has been reworded.
local CRATE_BY_TITLE = {
	["Basic Wheel"] = "crate_basic",
	["Exclusive Wheel"] = "crate_gold",
}
local CRATE_ORDER = { "crate_basic", "crate_gold" }
-- Authored button order per card. Each is ONE request carrying a quantity, not N requests: the
-- server rate-limits buys, so a ten-tap loop would be throttled halfway through.
local BULK_TIERS = { 1, 5, 10 }

local BUY_MOTION = { hover = 1.08, press = 0.92, wobble = 6 }
local DIM = 0.55 -- unaffordable tier

type Tier = { chip: GuiObject, qty: number, affordable: boolean? }
type Slot = { card: GuiObject, crateId: string, buttons: { Tier } }
local slots: { Slot } = {}
-- Spray cans are mounted on first OPEN, not at bind. SprayPreview frames the can off the host's
-- AbsoluteSize, and the shop binds while the panel is still hidden -- where every pip measures zero
-- and every can would be framed against nothing.
local pendingSprays: { { host: GuiObject, skinId: string } } = {}

local function guiChildren(parent: Instance): { GuiObject }
	local out: { GuiObject } = {}
	for _, c in parent:GetChildren() do
		if c:IsA("GuiObject") then
			table.insert(out, c)
		end
	end
	return out
end

-- A drop's own art. PrizeModel.icon already answers this for the four kinds that have a real image
-- (Karts, Abilities, ModelSkins, AbilitySkins); the two it returns nil for are covered here. Items
-- have no image field at all in ItemConfig -- every one is an emoji -- so they fall through to the
-- glyph, and a plain paint has nothing but a Color3.
function ShopWheels.iconFor(reward: any): string?
	local image = PrizeModel.icon(reward)
	if image then
		return image
	end
	if reward.kind == "Volts" then
		return IconConfig.VOLTS
	end
	-- Paints deliberately return nothing: a spray is SOLD as a can, and its Pattern is the tiling wrap
	-- meant to be seen stretched over a kart panel -- at pip size it reads as anonymous noise. The can
	-- goes in as a SprayPreview viewport instead, the same object the garage tiles show.
	return nil
end

-- The authored pip is an ImageLabel holding one sample icon, so a drop with no art of its own would
-- otherwise wear whatever the designer happened to paste. Blank the image and show the emoji instead.
-- Built on demand rather than authored, the same way IconBadge makes its own overlay.
local function paintIcon(slot: ImageLabel, image: string?, emoji: string?)
	local glyph = slot:FindFirstChild("Glyph") :: TextLabel?
	if image then
		slot.Image = image
		slot.ImageTransparency = 0
		if glyph then
			glyph.Visible = false
		end
		return
	end
	slot.ImageTransparency = 1
	if not glyph then
		local made = Instance.new("TextLabel")
		made.Name = "Glyph"
		made.BackgroundTransparency = 1
		made.Size = UDim2.fromScale(1, 1)
		made.AnchorPoint = Vector2.new(0.5, 0.5)
		made.Position = UDim2.fromScale(0.5, 0.5)
		made.TextScaled = true
		made.Text = ""
		made.ZIndex = slot.ZIndex + 1
		made.Parent = slot
		glyph = made
	end
	;(glyph :: TextLabel).Text = emoji or "❔"
	;(glyph :: TextLabel).Visible = true
end

-- Rarest first: with seven pips against a nine-to-thirteen drop table, the ones worth showing are the
-- ones you are hoping for. Ties break on rarity so two 1% drops still sort Mythic above Epic.
local function previewDrops(crateId: string)
	local drops = CrateConfig.dropsFor(crateId)
	if not drops then
		return {}
	end
	local odds = CrateConfig.oddsFor(crateId)
	local rows = {}
	for index, drop in drops do
		local reward = CatalogKinds.rewardsOf(drop)[1]
		if reward then
			local look = CatalogKinds.look(reward)
			table.insert(rows, {
				odds = odds[index] or 0,
				rarity = look.rarity,
				name = look.name,
				emoji = look.icon,
				image = ShopWheels.iconFor(reward),
				spray = if reward.kind == "Paints" then reward.id else nil,
			})
		end
	end
	table.sort(rows, function(a, b)
		local ra, rb = RarityConfig.rank(a.rarity), RarityConfig.rank(b.rarity)
		if ra ~= rb then
			return ra > rb
		end
		return a.odds < b.odds
	end)
	return rows
end

-- Each pip is one drop: its real icon where a config has one, its odds, and its tier on the rim.
local function paintPips(card: GuiObject, crateId: string)
	local items = card:FindFirstChild("Items")
	if not items then
		return
	end
	local pips = guiChildren(items)
	local rows = previewDrops(crateId)
	for i, pip in pips do
		local row = rows[i]
		if not row then
			pip.Visible = false
			continue
		end
		pip.Visible = true
		local chance = pip:FindFirstChild("Chance")
		if chance and chance:IsA("TextLabel") then
			chance.Text = if row.odds < 1 then string.format("%.1f%%", row.odds) else string.format("%d%%", math.round(row.odds))
		end

		local main = pip:FindFirstChild("Main")
		local slot = main and main:FindFirstChild("AbilityIcon")
		if main then
			local can = main:FindFirstChild("SprayViewport")
			if row.spray then
				-- The can IS the icon; the flat slot underneath would show through it.
				if slot and slot:IsA("ImageLabel") then
					slot.ImageTransparency = 1
					local glyph = slot:FindFirstChild("Glyph")
					if glyph then
						glyph.Visible = false
					end
				end
				table.insert(pendingSprays, { host = main, skinId = row.spray })
			else
				if can then
					can:Destroy()
				end
				if slot and slot:IsA("ImageLabel") then
					paintIcon(slot, row.image, row.emoji)
				end
			end
		end

		local tint = RarityConfig.color(row.rarity)
		local outer = pip:FindFirstChild("Outer")
		local stroke = outer and outer:FindFirstChildWhichIsA("UIStroke")
		if stroke then
			stroke.Color = tint
		end
		local glow = pip:FindFirstChild("Glow")
		if glow and glow:IsA("ImageLabel") then
			glow.ImageColor3 = tint
		end
	end
	if #rows > #pips then
		print(`[ShopWheels] {crateId}: {#pips} pips for {#rows} drops — the {#rows - #pips} commonest are not previewed`)
	end
end

-- Affordability is a look, not a lock: the button stays live so the server still answers, and the
-- refusal toast is what teaches the price. Greying it out silently would just look broken.
local function paintAffordability(volts: number)
	for _, slot in slots do
		local cost = ItemShopConfig.costOf(slot.crateId)
		for _, tier in slot.buttons do
			local canAfford = cost == nil or volts >= cost * tier.qty
			-- Only on a change: Volts ticks on every earn, and re-firing a fade each tick restarts it
			-- mid-flight and parks the chip at whatever alpha it had reached.
			if tier.affordable ~= canAfford then
				tier.affordable = canAfford
				UIAnim.fadeTree(tier.chip, if canAfford then 0 else DIM, 0.12)
			end
		end
	end
end

function ShopWheels.refresh(volts: number)
	paintAffordability(volts)
end

-- Called once the panel is on screen and laid out. mount() reuses its own SprayViewport child, so a
-- second open re-frames the cans rather than stacking another set.
function ShopWheels.mountSprays()
	for _, pending in pendingSprays do
		if pending.host.Parent then
			SprayPreview.mount(pending.host, pending.skinId)
		end
	end
end

function ShopWheels.bind(section: GuiObject)
	table.clear(slots)
	for index, card in guiChildren(section) do
		local title = card:FindFirstChild("Title")
		local titled = if title and title:IsA("TextLabel") then CRATE_BY_TITLE[title.Text] else nil
		local crateId = titled or CRATE_ORDER[index]
		if titled == nil and crateId then
			warn(`[ShopWheels] card {index} title is not a known wheel; falling back to order -> {crateId}`)
		end
		if not crateId then
			card.Visible = false
			continue
		end
		card.Visible = true

		local cost = ItemShopConfig.costOf(crateId)

		-- The overlay's authored copy is about availability, and an unlisted crate is exactly that:
		-- priced nowhere, so nothing can sell it.
		local unavailable = card:FindFirstChild("Unavailable")
		if unavailable and unavailable:IsA("GuiObject") then
			unavailable.Visible = cost == nil
		end
		if not cost then
			warn(`[ShopWheels] {crateId} has no ItemShopConfig listing; its card shows as unavailable`)
		end

		local slot: Slot = { card = card, crateId = crateId, buttons = {} }

		local buttons = card:FindFirstChild("Buttons")
		for tierIndex, chip in (if buttons then guiChildren(buttons) else {}) do
			local qty = BULK_TIERS[tierIndex]
			local hit = chip:FindFirstChild("Main")
			if not (qty and hit and hit:IsA("GuiButton")) then
				chip.Visible = qty ~= nil
				continue
			end
			local label = chip:FindFirstChild("Title")
			if label and label:IsA("TextLabel") then
				-- Glyph rather than IconConfig.VOLTS: the chip is a small pill and the mark belongs against
				-- the NUMBER, which IconBadge.prefix can only park at the head of the whole string.
				label.Text = if cost then `Buy {qty}  ·  {IconConfig.VOLTS_GLYPH}{Money.comma(cost * qty)}` else `Buy {qty}`
			end

			local glow = chip:FindFirstChild("Glow")
			UIAnim.bindButton(hit, {
				target = chip,
				hover = BUY_MOTION.hover,
				press = BUY_MOTION.press,
				wobble = BUY_MOTION.wobble,
				lights = if glow and glow:IsA("GuiObject") then { glow } else nil,
			})
			hit.Activated:Connect(function()
				UIAnim.punch(chip, 1.1)
				UiSound.play(UiSound.TICK, 0.45, 1.6)
				Network:FireServer("ShopBuyRequest", crateId, qty)
			end)
			table.insert(slot.buttons, { chip = chip, qty = qty })
		end

		paintPips(card, crateId)
		table.insert(slots, slot)
	end
end

-- The label a purchase result should show. Kept here so the controller does not have to know that a
-- "wheel" is an item id.
function ShopWheels.nameOf(itemId: string): string?
	if not CrateConfig.isCrate(itemId) then
		return nil
	end
	local item = ItemConfig.get(itemId)
	return if item then item.name else itemId
end

return ShopWheels
