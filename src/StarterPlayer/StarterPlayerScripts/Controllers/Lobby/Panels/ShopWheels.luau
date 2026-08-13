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
local IconBadge = require(SharedUI:WaitForChild("IconBadge"))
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
local BULK_TIERS = { 1, 3, 8 }
-- The authored "+N more" tile. Kept in the art but never shown: the row cycles through the whole pool
-- now, so there is nothing left over for it to stand for. Named here so it stays out of the ranking.
local EXTRA_TILE = "AdditionalSlots"
-- How often the cycler wakes to see whose turn it is, and the offset between neighbouring lanes' first
-- turn. Lanes have different dwells, so they drift apart on their own -- the stagger is only so the
-- opening seconds don't flip several at once.
local LANE_TICK = 0.25
local LANE_STAGGER = 0.8

-- What each wheel is bought WITH. The Basic Skin Wheel is the Volts crate and the Exclusive one is paid,
-- which is what stops the second shelf being the same purchase at a second price. A Robux tier is its
-- own dashboard product (ShopConfig, shelf "wheels"): a quantity cannot ride a purchase prompt, so the
-- bulk tiers are three products rather than one bought three times.
local CRATE_PRODUCT: { [string]: { [number]: string } } = {
	crate_gold = {
		[1] = "One Exclusive Wheel",
		[3] = "Three Exclusive Wheels",
		[8] = "Eight Exclusive Wheels",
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

type Tier = { chip: GuiObject, qty: number, label: TextLabel?, count: TextLabel?, product: string?, affordable: boolean? }
type Pip = { gradients: { UIGradient }, phase: number }
type Slot = {
	card: GuiObject,
	crateId: string,
	buttons: { Tier },
	wheel: GuiObject?,
	wheelIcon: GuiObject?,
	sheen: GuiObject?,
	tiles: { GuiObject },
	lanes: { Lane },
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
-- and every can would be framed against nothing. Once that open has happened the row is laid out, so
-- every later repaint mounts its own cans directly and this queue stays empty.
local pendingSprays: { { host: GuiObject, skinId: string } } = {}
local laidOut = false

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
-- otherwise wear whatever the designer happened to paste. Blank the image and show the authored Glyph
-- instead -- a spray has no icon of its own, and its Pattern is a tiling wrap that reads as noise at
-- pip size.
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
	if glyph then
		glyph.Text = emoji or "❔"
		glyph.Visible = true
	end
end

-- Where a drop LIVES. Clicking a pip takes you to the surface that owns it rather than trying to sell
-- it here: a crate preview is a look at the pool, and the answer to "what is that?" is the garage
-- strip it sits on. Volts has no such home, so it goes to the packs on this same page.
type Hooks = { toVolts: (() -> ())?, armReturn: (() -> ())? }
-- Held rather than passed down: the drop row repaints on its own clock now, so the paint is no longer
-- reached only from bind's argument list.
local boundHooks: Hooks? = nil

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

-- The whole table, rarest first. That order is what each lane then walks, so a lane shows its best
-- before its worst. Ties break on odds, so two Mythics sort the longer shot first.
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
				isSkin = reward.kind == "AbilitySkins" or reward.kind == "ModelSkins",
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

-- Authored tiles numbered by RANK -- the drop pips are Slot1..SlotN (1 wears the rarest drop, the last
-- one the commonest) and the buy chips are Buy1..BuyN in BULK_TIERS order. Sorted on that number rather
-- than taken in child order: the rows lay out on LayoutOrder and every tile ships 0, so ties fall back
-- to the order the designer happened to add them in, which is neither the authored numbering nor stable
-- across an edit. Stamping the rank as the LayoutOrder is what makes the row read in its own order.
--
-- Quantity is deliberately NOT in a chip's name. The art said "Claim 8" while the shelf sold five, and
-- a name that can disagree with what is charged is worse than no name at all; BULK_TIERS is the only
-- place a tier's size is written.
local function rankedTiles(holder: Instance, mirrored: boolean?): ({ GuiObject }, GuiObject?)
	local ranked: { { node: GuiObject, rank: number } } = {}
	local extra: GuiObject? = nil
	for _, child in guiChildren(holder) do
		local rank = tonumber(string.match(child.Name, "(%d+)$"))
		if child.Name == EXTRA_TILE then
			extra = child
		elseif rank then
			table.insert(ranked, { node = child, rank = rank })
		end
	end
	table.sort(ranked, function(a, b)
		return a.rank < b.rank
	end)
	-- A UIListLayout always lays ascending LayoutOrder left to right, so a row that READS right to left
	-- is the same order counted down from zero.
	local step = if mirrored then -1 else 1
	local out: { GuiObject } = {}
	for i, entry in ranked do
		entry.node.LayoutOrder = step * i
		table.insert(out, entry.node)
	end
	if extra then
		extra.LayoutOrder = step * (#out + 1) -- the overflow count belongs after the drops it stands for
	end
	return out, extra
end

-- Which way the drop row READS. The two cards are mirror images of each other -- Basic's row hangs off
-- the right of its wheel and Golden's off the left -- so rank 1 sits at the end the row is packed
-- against and the row runs away from the art, which is also where the overflow tile has to land.
-- Taken off the layout's own alignment rather than a per-card list here: it is the same property that
-- decides which side the row is on, so re-hanging a card in Studio moves its reading order with it.
--
-- Only the DROPS mirror. The buy chips run x1 → x5 left to right on both cards even where their row is
-- right-aligned, because that one reads as a size ladder rather than as a strip hung off the art.
local function readsRightToLeft(holder: Instance): boolean
	local layout = holder:FindFirstChildOfClass("UIListLayout")
	return layout ~= nil
		and layout.FillDirection == Enum.FillDirection.Horizontal
		and layout.HorizontalAlignment == Enum.HorizontalAlignment.Right
end

-- The row is a LADDER and each tile owns one rung of it for good, RAREST FIRST: Slot1 is the Mythic
-- skins and it is always the Mythic skins, then Legendary, Epic and Rare skins, then the sprays down
-- to the Rare ones on the last tile. A tile never shows another band's drop, so the top of the ladder
-- is a fixed place you look rather than wherever a shuffle put it this second.
--
-- Slot1 leading is not the same as Slot1 being on the LEFT: the Basic card's row is right-aligned and
-- reads right to left (see readsRightToLeft), so its rank 1 sits at the end the row is packed against.
-- The order below is in RANK, and the layout decides which side that is.
--
-- Commons are never previewed. They are two thirds of the Basic Wheel, so showing them in proportion
-- would fill five of seven tiles with the thing you get anyway; the row is what you are hoping for.
local BAND_ORDER = {
	{ rarity = "Mythic", skins = true },
	{ rarity = "Legendary", skins = true },
	{ rarity = "Epic", skins = true },
	{ rarity = "Rare", skins = true },
	{ rarity = "Mythic", skins = false },
	{ rarity = "Legendary", skins = false },
	{ rarity = "Epic", skins = false },
	{ rarity = "Rare", skins = false },
}

-- A lane turns its whole band over in about this long WHATEVER the band's size, which is the point:
-- the seven epic skins flick past while the two mythics sit still long enough to be looked at. One
-- shared period would either race through the mythics or freeze the epics.
local BAND_CYCLE = 40
local DWELL_MIN, DWELL_MAX = 5, 18

type Lane = { tile: GuiObject, rows: { any }, at: number, dwell: number, nextAt: number }

-- One lane per tile. Bands are taken in ladder order and the empty ones drop out, so the Exclusive
-- Wheel -- which has no sprays at all -- starts its row at the skins instead of showing three blanks.
local function lanesFor(rows: { any }, tiles: { GuiObject }): { Lane }
	local pools: { { any } } = {}
	for _, band in BAND_ORDER do
		local members = {}
		for _, row in rows do
			if row.rarity == band.rarity and (row.isSkin == true) == band.skins then
				table.insert(members, row)
			end
		end
		if #members > 0 then
			table.insert(pools, members)
		end
	end
	-- Fewer bands than tiles: the spare tiles go to whichever band is most crowded, and that band then
	-- SPLITS its members between them (every t-th one) rather than showing the same drop twice.
	local shares = table.create(#pools, 1)
	for _ = 1, #tiles - #pools do
		local best, bestScore = 0, 0
		for i, members in pools do
			local score = #members / (shares[i] + 1)
			if score > bestScore then
				best, bestScore = i, score
			end
		end
		if best == 0 then
			break
		end
		shares[best] += 1
	end

	local lanes: { Lane } = {}
	for i, members in pools do
		for j = 1, shares[i] do
			local tile = tiles[#lanes + 1]
			if not tile then
				break
			end
			local slice = {}
			for k = j, #members, shares[i] do
				table.insert(slice, members[k])
			end
			table.insert(lanes, {
				tile = tile,
				rows = slice,
				at = 1,
				dwell = math.clamp(BAND_CYCLE / math.max(1, #slice), DWELL_MIN, DWELL_MAX),
				-- Staggered on the way in, or every lane whose dwell happens to divide evenly flips on
				-- the same frame and the row reads as one board rather than seven.
				nextAt = 0,
			})
		end
	end
	return lanes
end

-- Each pip is one drop: its real icon where a config has one, its odds, and its tier in the art.
-- The pip ships the ability card's exact tree (Main + its rim stroke + a Glow halo) drawn in
-- Legendary, so the tier goes on through AbilityCard rather than being hand-tinted here -- one drop
-- reads the same colour in the crate preview as it will in the garage.
local function paintPip(pip: GuiObject, row: any, index: number): Pip?
	do
		if not row then
			pip.Visible = false
			return nil
		end
		pip.Visible = true
		local chance = pip:FindFirstChild("Chance")
		if chance and chance:IsA("TextLabel") then
			-- Precision follows the number down. The kart-skin tail runs to 0.002%, and a fixed one or
			-- two decimals prints that as "0.0%" -- which reads as impossible rather than as rare, and
			-- is the one thing an odds label must never do.
			chance.Text = if row.odds < 0.01
				then string.format("%.3f%%", row.odds)
				elseif row.odds < 0.1 then string.format("%.2f%%", row.odds)
				elseif row.odds < 1 then string.format("%.1f%%", row.odds)
				else string.format("%d%%", math.round(row.odds))
		end

		local main = pip:FindFirstChild("Main")
		local icon = main and main:FindFirstChild("AbilityIcon")
		if main then
			local can = main:FindFirstChild("SprayViewport")
			if row.spray then
				-- The can IS the icon; the flat slot underneath would show through it.
				if icon and icon:IsA("ImageLabel") then
					icon.ImageTransparency = 1
					local glyph = icon:FindFirstChild("Glyph")
					if glyph then
						glyph.Visible = false
					end
				end
				if laidOut then
					SprayPreview.mount(main :: GuiObject, row.spray)
				else
					table.insert(pendingSprays, { host = main, skinId = row.spray })
				end
			else
				if can then
					can:Destroy()
				end
				if icon and icon:IsA("ImageLabel") then
					paintIcon(icon, row.image, row.emoji)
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

		-- The pip is a Frame, so the pointer needs something to land on: an authored transparent `Hit`
		-- button filling it. Bound once, on the first paint that sees it -- a repaint re-tints the same
		-- tile rather than rebuilding the row, so binding every time would stack handlers on it.
		local hit = pip:FindFirstChild("Hit") :: TextButton?
		if not hit then
			warn(`[ShopWheels] {pip.Name} has no Hit button; that drop cannot be clicked`)
			return {
				gradients = AbilityCard.paint(pip, row.rarity),
				phase = AbilityCard.phaseFor(index),
			}
		end
		if pipRoute[hit] == nil then
			UIAnim.bindButton(hit, {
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
				goTo(route, boundHooks)
			end)
		end
		pipRoute[hit] = row.reward

		return {
			gradients = AbilityCard.paint(pip, row.rarity),
			phase = AbilityCard.phaseFor(index),
		}
	end
end

-- Every lane at once, for the first draw and for a rebind. A lane TICK repaints only its own tile.
local function paintPips(slot: Slot): { Pip }
	local painted: { Pip } = {}
	for i, tile in slot.tiles do
		local lane = slot.lanes[i]
		local pip = paintPip(tile, if lane then lane.rows[lane.at] else nil, i)
		if pip then
			table.insert(painted, pip)
		end
	end
	return painted
end

-- ONE loop for the whole card, ticking lanes as their own dwell comes up rather than a thread each:
-- seven timers that mostly have nothing to do is seven threads to leak when the panel closes.
-- The swap carries no motion. The row is a reference strip you read, and something popping or fading
-- on a timer pulls the eye off whatever the player was actually looking at.
local function cyclePips(slot: Slot): () -> ()
	local alive = true
	task.spawn(function()
		local now = os.clock()
		for i, lane in slot.lanes do
			lane.nextAt = now + lane.dwell + i * LANE_STAGGER
		end
		while alive do
			task.wait(LANE_TICK)
			now = os.clock()
			for i, lane in slot.lanes do
				if #lane.rows > 1 and now >= lane.nextAt then
					lane.at = (lane.at % #lane.rows) + 1
					lane.nextAt = now + lane.dwell
					local pip = paintPip(lane.tile, lane.rows[lane.at], i)
					if pip then
						slot.pips[i] = pip
					end
				end
			end
		end
	end)
	return function()
		alive = false
	end
end

-- Affordability is a look, not a lock: the button stays live so the server still answers, and the
-- refusal toast is what teaches the price. Greying it out silently would just look broken.
-- Robux tiers are never dimmed -- what a player has in Robux is not ours to know, and a chip greyed on
-- a guess would read as unavailable.
local function paintAffordability(volts: number)
	for _, slot in slots do
		for _, tier in slot.buttons do
			local total = ItemShopConfig.totalCostOf(slot.crateId, tier.qty)
			local canAfford = tier.product ~= nil or total == nil or volts >= total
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
			-- The chip says PRICE and quantity in two authored slots, not one "BUY 3 ⚡900" string: the
			-- number you are deciding on is the price, and a count welded to the front of it is what made
			-- the row read as three buttons all called BUY.
			if tier.count then
				(tier.count :: TextLabel).Text = `x{tier.qty}`
			end
			if tier.label then
				local label = tier.label :: TextLabel
				if tier.product then
					-- Robux rides Roblox's own inline glyph, so it needs no mark parked beside it.
					IconBadge.prefix(label, nil, nil, if price then Money.robux(price) else "…")
				elseif cost then
					-- The tier's own total, never unit x qty: three wheels are 139, not 147.
					IconBadge.prefix(label, IconConfig.VOLTS, IconConfig.VOLTS_GLYPH,
						Money.comma(ItemShopConfig.totalCostOf(slot.crateId, tier.qty) or 0))
				else
					IconBadge.prefix(label, nil, nil, "—")
				end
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
	laidOut = true
	for _, pending in pendingSprays do
		if pending.host.Parent then
			SprayPreview.mount(pending.host, pending.skinId)
		end
	end
	table.clear(pendingSprays)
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
		for _, lane in slot.lanes do
			if #lane.rows > 1 then
				table.insert(motionStops, cyclePips(slot))
				break -- one loop drives every lane on the card
			end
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
	table.clear(pendingSprays)
	laidOut = false
	boundHooks = hooks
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
		local items = card:FindFirstChild("Items")
		local tiles: { GuiObject } = {}
		if items then
			local extra
			tiles, extra = rankedTiles(items, readsRightToLeft(items))
			if extra then
				extra.Visible = false
			end
		end
		local slot: Slot = {
			card = card,
			crateId = crateId,
			buttons = {},
			wheel = if wheel and wheel:IsA("GuiObject") then wheel else nil,
			wheelIcon = if wheelIcon and wheelIcon:IsA("GuiObject") then wheelIcon else nil,
			sheen = if sheen and sheen:IsA("GuiObject") then sheen else nil,
			tiles = tiles,
			lanes = lanesFor(previewDrops(crateId), tiles),
			pips = {},
			unavailable = if unavailable and unavailable:IsA("GuiObject") then unavailable else nil,
		}

		local buttons = card:FindFirstChild("Buttons")
		for tierIndex, chip in (if buttons then (rankedTiles(buttons)) else {}) do
			local qty = BULK_TIERS[tierIndex]
			local hit = chip:FindFirstChild("Main")
			if not (qty and hit and hit:IsA("GuiButton")) then
				chip.Visible = qty ~= nil
				continue
			end
			local label = chip:FindFirstChild("Title")
			local count = chip:FindFirstChild("BuyCount")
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
				count = if count and count:IsA("TextLabel") then count else nil,
				product = product,
			})
		end

		slot.pips = paintPips(slot)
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
