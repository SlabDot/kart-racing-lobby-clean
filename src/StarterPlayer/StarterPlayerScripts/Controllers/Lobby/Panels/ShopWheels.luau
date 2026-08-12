--!strict
--@title: ShopWheels
--[[@description:
	The Wheels section of the shop: one card per crate, each sold in bulk tiers. "Wheel" is the
	player-facing name for a crate -- the prize-wheel reveal is what opening one looks like, so the
	shelf is branded after the payoff rather than after the item.

	Bound by ExclusiveShopController; not a lifecycle module.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local CrateConfig = require(Config.CrateConfig)
local CatalogKinds = require(Config.CatalogKinds)
local AbilitySkinConfig = require(Config.AbilitySkinConfig)
local IconConfig = require(Config.IconConfig)
local ItemConfig = require(Config.ItemConfig)
local ItemShopConfig = require(Config.ItemShopConfig)
local KartShopConfig = require(Config.KartShopConfig)
local RarityConfig = require(Config.RarityConfig)
local PolicyConfig = require(Config.PolicyConfig)
local Network = require(ReplicatedStorage.Scripts.Network)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Money = require(SharedUI:WaitForChild("Money"))
local AbilityCard = require(SharedUI:WaitForChild("AbilityCard"))
local Telemetry = require(SharedUI:WaitForChild("Telemetry"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local PrizeModel = require(Controllers:WaitForChild("Rewards"):WaitForChild("PrizeModel"))
local Garage = Controllers:WaitForChild("Lobby"):WaitForChild("Garage")
local SprayPreview = require(Garage:WaitForChild("SprayPreview"))
local KartShowcase = require(Garage:WaitForChild("KartShowcaseController"))

local ShopWheels = {}

-- Keyed off the card's NAME, then its authored Title, and only then its order: this panel has already
-- been broken once by code that assumed an ordering the art was free to change. The title is the copy
-- ("Basic Skin Wheel" today) and belongs to the designer; the name is the contract.
local CRATE_BY_NAME = {
	["Basic Wheel"] = "crate_basic",
	["Basic Skin Wheel"] = "crate_basic",
	["Golden Wheel"] = "crate_gold",
	["Exclusive Wheel"] = "crate_gold",
	["Exclusive Skin Wheel"] = "crate_gold",
}
local CRATE_BY_TITLE = CRATE_BY_NAME
local CRATE_ORDER = { "crate_basic", "crate_gold" }

-- The wheel on each card idles by FLOATING, not by turning: neither render is centred on its own hub,
-- so a spin swings the whole image around a point off the axle and reads as a wobble rather than as a
-- wheel rolling. A rise with a little bank keeps the art upright. The two banks oppose so the pair
-- reads as two objects rather than one card pasted twice.
-- `rise` is a fraction of the CARD, which is a wide, short thing -- 0.02 of it is about five pixels
-- and reads as nothing. 0.035 is the same motion at a size you can actually see on this shelf.
local WHEEL_BOB = {
	crate_basic = { rise = 0.035, period = 2.1, tilt = 5 },
	crate_gold = { rise = 0.035, period = 2.1, tilt = -5, phase = 0.5 },
}
local SHEEN_PULSE, SHEEN_PERIOD = 1.05, 3.2
-- Authored button order per card. A Volts tier is ONE request carrying a quantity, not N requests: the
-- server rate-limits buys, so an eight-tap loop would be throttled halfway through.
local BULK_TIERS = { 1, 3, 5 }

-- What each wheel is bought WITH. The Basic Skin Wheel is the Volts crate and the Exclusive one is paid,
-- which is what stops the second shelf being the same purchase at a second price. A Robux tier is its
-- own dashboard product (ShopConfig, shelf "wheels"): a quantity cannot ride a purchase prompt, so the
-- bulk tiers are three products rather than one bought three times.
local CRATE_PRODUCT: { [string]: { [number]: string } } = {
	crate_gold = {
		[1] = "One Exclusive Wheel",
		[3] = "Three Exclusive Wheels",
		[5] = "Five Exclusive Wheels",
	},
}

local BUY_MOTION = { hover = 1.08, press = 0.92, wobble = 6 }
-- Bigger than the buy chips': a pip is a small tile in a row of seven, and it has to lift out of its
-- neighbours to read as the thing under the pointer.
local PIP_MOTION = { hover = 1.14, press = 0.95, wobble = 8 }
local DIM = 0.55 -- unaffordable tier
-- Chip motion: a light crosses the price, and the ramp behind it drifts. Staggered by tier so the row
-- lights left to right instead of flashing as one bar.
local CHIP_GLEAM_GAP = 3.4
local CHIP_SHINE = { amount = 0.22, period = 3.1 }
local TOP_TIER_PULSE, TOP_TIER_PERIOD = 1.05, 1.9

type Tier = { chip: GuiObject, qty: number, label: TextLabel?, product: string?, affordable: boolean? }
type Pip = { gradients: { UIGradient }, phase: number }
type Slot = {
	card: GuiObject,
	crateId: string,
	buttons: { Tier },
	wheel: GuiObject?,
	wheelIcon: GuiObject?,
	sheen: GuiObject?,
	pips: { Pip },
	unavailable: GuiObject?,
}
local slots: { Slot } = {}
-- Every ambient loop the section owns (pip shimmer, wheel spin, sheen breath). Started when the panel
-- opens and dropped when it closes: these run off tweens and RenderStepped, which neither know nor care
-- that the shop is off screen, and a second open would stack another set on top.
local motionStops: { () -> () } = {}
local animating = false
-- Which drop each pip's hit button currently points at. The handler reads this rather than closing
-- over a drop, so a repaint re-aims the same button instead of stacking another connection on it.
local pipRoute: { [GuiButton]: any } = {}
-- Weak keys: the cards belong to the authored panel, and this must not be what keeps a rebound one alive.
local warnedNoOverlay: { [GuiObject]: boolean } = setmetatable({}, { __mode = "k" }) :: any
-- Spray cans are mounted on first OPEN, not at bind. SprayPreview frames the can off the host's
-- AbsoluteSize, and the shop binds while the panel is still hidden -- where every pip measures zero
-- and every can would be framed against nothing.
local pendingSprays: { { host: GuiObject, skinId: string } } = {}

-- What actually floats on a card. Found by searching for the Icon at ANY depth and then walking back
-- out to the card's own child, so wrapping the art (in a CanvasGroup, say) moves the whole wrapper
-- instead of sliding the image around inside its own buffer -- and doesn't silently stop the float,
-- which is exactly what a direct FindFirstChild("Icon") did the first time the art was re-nested.
local function wheelArt(card: GuiObject): GuiObject?
	local icon = card:FindFirstChild("Icon", true)
	if not icon then
		return nil
	end
	local node: Instance = icon
	while node.Parent and node.Parent ~= card do
		node = node.Parent
	end
	return if node:IsA("GuiObject") then node else nil
end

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

-- Where a drop LIVES. Clicking a pip takes you to the surface that owns it rather than trying to sell
-- it here: a crate preview is a look at the pool, and the answer to "what is that?" is the garage
-- strip it sits on. Volts has no such home, so it goes to the packs on this same page.
type Hooks = { toVolts: (() -> ())?, armReturn: (() -> ())? }

-- The kinds whose home is the garage, i.e. the ones that take the player OFF this page.
local LEAVES_SHOP = { Paints = true, AbilitySkins = true, Abilities = true, ModelSkins = true, Karts = true }

local function goTo(reward: any, hooks: Hooks?)
	local kind, id = reward.kind, reward.id
	-- Mark where the shop was BEFORE the garage opens over it, so leaving the garage comes back to this
	-- shelf rather than to the top of a shop the player has to find their place in again. Only for the
	-- kinds that actually leave: arming on a jump WITHIN the page would leave a mark behind that pulls
	-- the player back here the next time they close the garage for their own reasons.
	if LEAVES_SHOP[kind] and hooks and hooks.armReturn then
		hooks.armReturn()
	end
	if kind == "Paints" then
		KartShowcase.OpenTo("sprays", id)
	elseif kind == "AbilitySkins" then
		-- The strip belongs to the ABILITY, not to the skin: a skin id alone names nothing the garage
		-- can focus, so it is resolved back to its ability first.
		local _, abilityId = AbilitySkinConfig.findSkin(id)
		KartShowcase.OpenTo("abilitySkins", abilityId)
	elseif kind == "Abilities" then
		KartShowcase.OpenTo("abilities", id)
	elseif kind == "ModelSkins" then
		KartShowcase.OpenTo("karts", string.match(id, "^(Kart%d+)_") or id)
	elseif kind == "Karts" then
		KartShowcase.OpenTo("karts", id)
	elseif hooks and hooks.toVolts then
		hooks.toVolts() -- Volts, and anything else with no garage home of its own
	end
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
				reward = reward,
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

-- Each pip is one drop: its real icon where a config has one, its odds, and its tier in the art.
-- The pip ships the ability card's exact tree (Main + its rim stroke + a Glow halo) drawn in
-- Legendary, so the tier goes on through AbilityCard rather than being hand-tinted here -- one drop
-- reads the same colour in the crate preview as it will in the garage.
local function paintPips(card: GuiObject, crateId: string, hooks: Hooks?): { Pip }
	local painted: { Pip } = {}
	local items = card:FindFirstChild("Items")
	if not items then
		return painted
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

		local outer = pip:FindFirstChild("Outer")
		local stroke = outer and outer:FindFirstChildWhichIsA("UIStroke")
		if stroke then
			stroke.Color = RarityConfig.color(row.rarity)
		end
		-- The halo carries the tier through its gradient now, so its own tint has to go back to white:
		-- ImageColor3 MULTIPLIES the ramp, and the tier colour over the tier ramp reads as a muddier
		-- version of itself rather than as the tier.
		local glow = pip:FindFirstChild("Glow")
		if glow and glow:IsA("ImageLabel") then
			glow.ImageColor3 = Color3.new(1, 1, 1)
		end

		-- The pip is a Frame, so the pointer needs something to land on. Built once and reused: a repaint
		-- re-tints the same tile rather than rebuilding the row, so a second Hit would stack a second
		-- set of handlers on it.
		local hit = pip:FindFirstChild("Hit") :: TextButton?
		if not hit then
			local made = Instance.new("TextButton")
			made.Name = "Hit"
			made.Size = UDim2.fromScale(1, 1)
			made.BackgroundTransparency = 1
			made.Text = ""
			made.ZIndex = 50
			made.Parent = pip
			hit = made
			UIAnim.bindButton(made, {
				target = pip,
				hover = PIP_MOTION.hover,
				press = PIP_MOTION.press,
				wobble = PIP_MOTION.wobble,
				lights = if glow and glow:IsA("GuiObject") then { glow } else nil,
			})
		end
		-- Rebound on every paint: which drop a pip shows is data, and a handler captured at build time
		-- would keep sending you to whatever was in that slot the first time the shelf was drawn.
		if pipRoute[hit] == nil then
			hit.Activated:Connect(function()
				local route = pipRoute[hit]
				if not route then
					return
				end
				UIAnim.punch(pip, 1.12)
				UiSound.play(UiSound.TICK, 0.4, 1.5)
				goTo(route, hooks)
			end)
		end
		pipRoute[hit] = row.reward

		table.insert(painted, {
			gradients = AbilityCard.paint(pip, row.rarity),
			phase = AbilityCard.phaseFor(i),
		})
	end
	if #rows > #pips then
		print(`[ShopWheels] {crateId}: {#pips} pips for {#rows} drops — the {#rows - #pips} commonest are not previewed`)
	end
	return painted
end

-- Affordability is a look, not a lock: the button stays live so the server still answers, and the
-- refusal toast is what teaches the price. Greying it out silently would just look broken.
-- Robux tiers are never dimmed -- what a player has in Robux is not ours to know, and a chip greyed on
-- a guess would read as unavailable.
local function paintAffordability(volts: number)
	for _, slot in slots do
		local cost = ItemShopConfig.costOf(slot.crateId)
		for _, tier in slot.buttons do
			local canAfford = tier.product ~= nil or cost == nil or volts >= cost * tier.qty
			-- Only on a change: Volts ticks on every earn, and re-firing a fade each tick restarts it
			-- mid-flight and parks the chip at whatever alpha it had reached.
			if tier.affordable ~= canAfford then
				tier.affordable = canAfford
				UIAnim.fadeTree(tier.chip, if canAfford then 0 else DIM, 0.12)
			end
		end
	end
end

local function robuxFor(product: string): number?
	local store = Monetization.storefront()
	if not (type(store) == "table" and type(store.products) == "table") then
		return nil
	end
	for _, row in store.products do
		if row.product == product then
			return row.robux
		end
	end
	return nil
end

-- A Robux chip is only drawn once its dashboard product answers with a price: an unmade product would
-- otherwise show a button that prompts nothing. A card with no priced tier at all falls back to the
-- authored Unavailable overlay, which is the same story the Volts card tells when it isn't listed.
local function paintPrices()
	-- A wheel is a paid random item, and some accounts may not be offered one (docs/monetization.md).
	-- That is the SAME answer as a card with no live price -- there is nothing here you can buy -- so it
	-- folds into `sellable` and wears the authored Unavailable overlay rather than getting a state of
	-- its own. The shelf stays on the page: it is what the wheels ARE, and pulling it would leave the
	-- rail with a tab pointing at nothing.
	local restricted = PolicyConfig.restricted(Players.LocalPlayer)
	for _, slot in slots do
		local cost = ItemShopConfig.costOf(slot.crateId)
		local sellable = not restricted and cost ~= nil
		for _, tier in slot.buttons do
			local price = if tier.product then robuxFor(tier.product) else nil
			if restricted then
				-- Every tier, not just the Robux ones: the Volts chip is the whole of the Basic Wheel's
				-- buy row, and leaving it live under an overlay is a button you can still press.
				tier.chip.Visible = false
			elseif tier.product then
				tier.chip.Visible = price ~= nil
				sellable = sellable or price ~= nil
			else
				tier.chip.Visible = true -- put the Volts chip back when the restriction lifts
			end
			if tier.label then
				local amount = if tier.product
					then (if price then Money.robux(price) else nil)
					elseif cost then `{IconConfig.VOLTS_GLYPH}{Money.comma(cost * tier.qty)}`
					else nil
				;(tier.label :: TextLabel).Text = if amount then `BUY {tier.qty} {amount}` else `BUY {tier.qty}`
			end
		end
		if slot.unavailable then
			(slot.unavailable :: GuiObject).Visible = not sellable
		elseif not sellable then
			-- Nothing to sell and no authored overlay to say so, which leaves the card looking like art
			-- with its buy row missing. Once per card, not per repaint: this runs on every storefront push.
			if not warnedNoOverlay[slot.card] then
				warnedNoOverlay[slot.card] = true
				warn(`[ShopWheels] {slot.card.Name} has no Unavailable frame; copy the one on Golden Wheel`)
			end
		end
	end
end

function ShopWheels.refresh(volts: number)
	paintAffordability(volts)
end

-- The storefront is a round trip and can be republished under an open panel, so prices are painted on
-- arrival rather than at bind.
function ShopWheels.refreshPrices()
	paintPrices()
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

-- Ambient motion, held to the frames the section is actually on screen. Called by the controller from
-- the panel's setOpen; safe to call twice with the same state.
function ShopWheels.setActive(on: boolean)
	if on == animating then
		return
	end
	animating = on
	for _, stop in motionStops do
		stop()
	end
	table.clear(motionStops)
	if not on then
		return
	end
	for _, slot in slots do
		for _, pip in slot.pips do
			table.insert(motionStops, UIAnim.shine(pip.gradients, { phase = pip.phase }))
		end
		local bob = WHEEL_BOB[slot.crateId]
		if slot.wheel and bob then
			local opts = table.clone(bob) :: any
			-- The wrapper travels, the picture inside it banks: a CanvasGroup rotates the texture it
			-- already rasterised, which comes out softer than turning the image itself.
			opts.tiltNode = slot.wheelIcon
			table.insert(motionStops, UIAnim.bob(slot.wheel, opts))
		end
		if slot.sheen then
			table.insert(motionStops, UIAnim.pulse(slot.sheen, SHEEN_PULSE, SHEEN_PERIOD))
		end

		local top = slot.buttons[#slot.buttons]
		for index, tier in slot.buttons do
			-- gleam over shine on the price: the chip's own ramp is the green that says "buy", and
			-- sliding it turns the pill a different colour rather than lighting the number.
			local stop = UIAnim.gleam(tier.label, { gap = CHIP_GLEAM_GAP, delay = index * 0.45 })
			table.insert(motionStops, stop)
			local plate = tier.chip:FindFirstChild("Background")
			local ramp = plate and plate:FindFirstChildOfClass("UIGradient")
			if ramp then
				local opts = table.clone(CHIP_SHINE) :: any
				opts.phase = index * 0.31
				table.insert(motionStops, UIAnim.shine({ ramp }, opts))
			end
			-- The biggest tier is the value pick, and the only one that says so: its halo breathes so
			-- the eye lands there first without a second badge on an already busy card.
			local halo = if tier == top then tier.chip:FindFirstChild("Glow") else nil
			if halo and halo:IsA("GuiObject") then
				table.insert(motionStops, UIAnim.pulse(halo, TOP_TIER_PULSE, TOP_TIER_PERIOD))
			end
		end
	end
end

function ShopWheels.bind(section: GuiObject, hooks: Hooks?)
	ShopWheels.setActive(false)
	table.clear(slots)
	for index, card in guiChildren(section) do
		local title = card:FindFirstChild("Title")
		local named = CRATE_BY_NAME[card.Name]
		local titled = named or (if title and title:IsA("TextLabel") then CRATE_BY_TITLE[title.Text] else nil)
		local crateId = titled or CRATE_ORDER[index]
		if titled == nil and crateId then
			warn(`[ShopWheels] card {index} is not a known wheel by name or title; falling back to order -> {crateId}`)
		end
		if not crateId then
			card.Visible = false
			continue
		end
		card.Visible = true
		-- The card wears the item's own name (after the lookup above has read the authored text), so
		-- renaming a wheel is one edit in ItemConfig rather than one per surface it appears on.
		local item = ItemConfig.get(crateId)
		if title and title:IsA("TextLabel") and item then
			title.Text = item.name
		end

		local products = CRATE_PRODUCT[crateId]
		if not (products or ItemShopConfig.costOf(crateId)) then
			warn(`[ShopWheels] {crateId} has neither an ItemShopConfig listing nor a product; its card shows as unavailable`)
		end

		local wheel = wheelArt(card)
		local wheelIcon = card:FindFirstChild("Icon", true)
		local sheen = card:FindFirstChild("Shine")
		if not wheel then
			warn(`[ShopWheels] {card.Name} has no Icon anywhere under it; its wheel will not float`)
		end
		local unavailable = card:FindFirstChild("Unavailable")
		local slot: Slot = {
			card = card,
			crateId = crateId,
			buttons = {},
			wheel = if wheel and wheel:IsA("GuiObject") then wheel else nil,
			wheelIcon = if wheelIcon and wheelIcon:IsA("GuiObject") then wheelIcon else nil,
			sheen = if sheen and sheen:IsA("GuiObject") then sheen else nil,
			pips = {},
			unavailable = if unavailable and unavailable:IsA("GuiObject") then unavailable else nil,
		}

		local buttons = card:FindFirstChild("Buttons")
		for tierIndex, chip in (if buttons then guiChildren(buttons) else {}) do
			local qty = BULK_TIERS[tierIndex]
			local hit = chip:FindFirstChild("Main")
			if not (qty and hit and hit:IsA("GuiButton")) then
				chip.Visible = qty ~= nil
				continue
			end
			local label = chip:FindFirstChild("Title")
			local product = if products then products[qty] else nil

			local glow = chip:FindFirstChild("Glow")
			UIAnim.bindButton(hit, {
				target = chip,
				hover = BUY_MOTION.hover,
				press = BUY_MOTION.press,
				wobble = BUY_MOTION.wobble,
				lights = if glow and glow:IsA("GuiObject") then { glow } else nil,
			})
			hit.Activated:Connect(function()
				-- A wheel is a paid random item, so a restricted account is answered here rather than
				-- being sent to a server that will only refuse. The shelf is hidden for them anyway --
				-- this is for the frame between the policy landing and the panel repainting.
				if PolicyConfig.restricted(Players.LocalPlayer) then
					UIAnim.punch(chip, 0.94)
					Notice.fail(PolicyConfig.REFUSAL_TITLE, PolicyConfig.REFUSAL_BODY)
					return
				end
				UIAnim.punch(chip, 1.1)
				-- The wheel is the product: kicking it on the buy is what ties the press to the thing
				-- being bought rather than to the pill that was clicked.
				if slot.wheel then
					UIAnim.punch(slot.wheel, 1.12)
				end
				UiSound.play(UiSound.TICK, 0.45, 1.6)
				if product then
					Telemetry.step("Purchase", "ItemViewed", { itemId = product })
					Monetization:PromptProduct(product)
				else
					Network:FireServer("ShopBuyRequest", crateId, qty)
				end
			end)
			table.insert(slot.buttons, {
				chip = chip,
				qty = qty,
				label = if label and label:IsA("TextLabel") then label else nil,
				product = product,
			})
		end

		slot.pips = paintPips(card, crateId, hooks)
		table.insert(slots, slot)
	end
	paintPrices()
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
