--!strict
--@title: RewardNotice
--[[@description:
	The "you got something" toast. ONE composer for every surface that hands the player an item, so a
	wheel bought for Robux, a spray bought for Volts and a skin that lands while the garage is open all
	read as the same game talking.

	Callers pass CatalogKinds rewards -- (kind, id, qty) and nothing else. The words, the icon and WHERE
	the thing now lives all follow from the kind, which is what stopped six buy paths drifting into six
	wordings for one event ("Bought X!", "Purchased", and four surfaces that said nothing at all).

	A purchase made for ROBUX cannot be composed here: only the server knows what a receipt granted.
	Those arrive on the RewardGranted remote (MonetizationController) and land in the same door.

	`shortOnVolts` is the other half of the same job: what the game says -- and now offers -- when the
	answer is no because of the price.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local NoticeConfig = require(Config.NoticeConfig)
local CatalogKinds = require(Config.CatalogKinds)
local IconConfig = require(Config.IconConfig)
local ItemConfig = require(Config.ItemConfig)
local RarityConfig = require(Config.RarityConfig)

local Notice = require(script.Parent:WaitForChild("Notice"))
local Money = require(script.Parent:WaitForChild("Money"))
local VoltTopUp = require(script.Parent:WaitForChild("VoltTopUp"))

local RewardNotice = {}

type Reward = CatalogKinds.Reward

-- Only the one-line fallback still needs a verb -- see NoticeCore.Reward. An UNLOCK can arrive from a
-- purchase, a wheel, a gift or a code, so it never claims one; an item or a Volts payout comes from a
-- till OR from a reward ladder, and `opts.received` is which -- "Bought" over a level-up is a lie.
local BOUGHT_VERB, UNLOCK_VERB = NoticeConfig.Reward.Bought, NoticeConfig.Reward.Unlocked
local RECEIVED_VERB = NoticeConfig.Reward.Received

-- Two systems can notice the same unlock -- the receipt lands on the RewardGranted remote while the
-- garage's own ownership watcher sees the profile change -- and the player must be told once. Keyed by
-- kind:id, and ONLY for the catalogue kinds: an item or a Volts payout comes from exactly one path, so
-- deduping those would swallow a genuine second purchase of the same wheel.
local DEDUPE = 6
local announced: { [string]: number } = {}

local function keyOf(reward: Reward): string?
	return if CatalogKinds.Kinds[reward.kind] then `{reward.kind}:{reward.id}` else nil
end

local function claimed(reward: Reward): boolean
	local key = keyOf(reward)
	if not key then
		return false
	end
	local at = announced[key]
	announced[key] = os.clock()
	return at ~= nil and os.clock() - at < DEDUPE
end

-- A reward's own art, for the card's icon slot. Paints deliberately have none: a spray is a tiling
-- wrap meant to be seen stretched over a kart panel, and at badge size it reads as noise -- the toast
-- keeps its authored badge instead.
local function iconFor(reward: Reward): string?
	if reward.kind == "Volts" then
		return IconConfig.VOLTS
	end
	if reward.kind == "Items" then
		local item = ItemConfig.get(reward.id)
		return if item then item.image else nil
	end
	-- Lazy, and this is the reason: PrizeModel pulls in the kart and ability asset trees, and a toast
	-- is the first thing that needs them -- not this module's require, which rides the boot path.
	local Import = require(script.Parent:WaitForChild("Import")) :: any
	return Import("PrizeModel").icon(reward)
end

-- WHERE THE THING NOW LIVES. The badge DRAWS it and the subtitle SAYS it, and both come from this one
-- table so they cannot drift -- a card whose icon points at the Backpack while its line reads Garage is
-- worse than either half alone.
--
-- The glyphs are the hotbar's own, so the receipt is drawn like the button the player would press to go
-- and look at what they got. Not the item's own art, which at badge size is a shrunken second copy of
-- the card they just bought it from.
local SURFACE: { [string]: { icon: string, where: string } } = {
	Items = { icon = IconConfig.BACKPACK, where = NoticeConfig.Reward.InBackpack },
	Volts = { icon = IconConfig.VOLTS, where = NoticeConfig.Reward.Banked },
	Karts = { icon = IconConfig.KART, where = NoticeConfig.Reward.InGarage },
	Paints = { icon = IconConfig.KART, where = NoticeConfig.Reward.InGarage },
	ModelSkins = { icon = IconConfig.KART, where = NoticeConfig.Reward.InGarage },
	-- An ability and its skins are equipped on the garage's Abilities tab, not a surface of their own.
	Abilities = { icon = IconConfig.ABILITY, where = NoticeConfig.Reward.InGarage },
	AbilitySkins = { icon = IconConfig.ABILITY, where = NoticeConfig.Reward.InGarage },
}

-- The NAME on its own. CatalogKinds.look folds the count into an item's name ("Basic Skin Wheel ×3"),
-- and the sentence below puts the count in front of it -- asking with a qty would print it twice.
local function nameOf(reward: Reward): string
	return CatalogKinds.look({ kind = reward.kind, id = reward.id }).name
end

local function rarityOf(reward: Reward): string?
	return if CatalogKinds.Kinds[reward.kind] then CatalogKinds.look(reward).rarity else nil
end

-- Items sit outside CatalogKinds, so `rarityOf` has nothing to say about a wheel -- but a wheel HAS a
-- tier (ItemConfig), and it is the tier the gift line wears.
local function tierOf(reward: Reward): string?
	if reward.kind == "Items" then
		local item = ItemConfig.get(reward.id)
		return if item then item.rarity else nil
	end
	return rarityOf(reward)
end

-- `reward.kart` is a kart ID ("Kart5"), which is what every per-kart grant carries. The player has
-- never seen that string anywhere in the game, so it goes through the same describe the shop cards use.
local function kartName(kartId: string): string
	return CatalogKinds.look({ kind = "Karts", id = kartId }).name
end

-- One reward in as few words as carry it: WHAT landed, and nothing else. A toast is one line of about
-- forty characters, and the verb in front of this already spends six of them -- so the sentences this
-- used to write ("Basic Skin Wheel ×3 added to your Backpack!") came out at half size over two lines.
-- The destination is gone with them: a player who just bought from the shop does not need a third of
-- the line spent telling them the Backpack is where the Backpack button leads.
local function sentence(reward: Reward): string
	if reward.kind == "Volts" then
		return NoticeConfig.fill(NoticeConfig.Reward.Volts, { amount = Money.comma(reward.qty or 0) })
	end
	local name = nameOf(reward)
	local qty = reward.qty or 1
	if reward.kind == "Items" then
		return NoticeConfig.fill(NoticeConfig.Reward.Item,
			{ name = name, count = if qty > 1 then ` ×{qty}` else "" })
	end
	-- A spray from a wheel unlocks on ONE kart, and saying which is the difference between a player
	-- finding it and a player deciding the game ate it.
	if reward.kart then
		return NoticeConfig.fill(NoticeConfig.Reward.ForKart, { name = name, kart = kartName(reward.kart) })
	end
	return NoticeConfig.fill(NoticeConfig.Reward.Unlock, { name = name })
end

-- The rarest thing in the grant is what the toast is ABOUT: a bundle that pays Volts and a Mythic skin
-- is news about the skin. A TIERED reward wins a tie, so a pack of Volts bundled with a Common kart
-- still leads on the kart -- the Volts are the wrapping, and Grants happens to list them first.
local function headline(rewards: { Reward }): Reward?
	local best: Reward?, bestRank, bestTiered = nil, -1, false
	for _, reward in rewards do
		local tiered = rarityOf(reward) ~= nil
		local rank = RarityConfig.rank(rarityOf(reward))
		if rank > bestRank or (rank == bestRank and tiered and not bestTiered) then
			best, bestRank, bestTiered = reward, rank, tiered
		end
	end
	return best
end

export type Opts = {
	title: string?, -- overrides the card's headline; the fallback line keeps its own verb
	duration: number?,
	received: boolean?, -- earned, not bought: a level-up or a ranked tier
}

-- One toast for a whole grant. Rewards already announced (see DEDUPE) drop out, and a grant left with
-- nothing to say says nothing rather than showing an empty card.
function RewardNotice.granted(rewards: { Reward }, opts: Opts?)
	local fresh: { Reward } = {}
	for _, reward in rewards do
		if not claimed(reward) then
			table.insert(fresh, reward)
		end
	end
	if #fresh == 0 then
		return
	end
	local o = opts or {}
	local hero = headline(fresh)
	if not hero then
		return
	end
	-- The rest are counted, not listed: four sentences in a card that is on screen for three seconds is
	-- a card nobody finishes reading.
	local extras = #fresh - 1

	-- THE HEADLINE IS A TITLE, and it names the thing: "Bought Basic Skin Wheel ×3!", never a bare
	-- "Bought!" (which says only what the player just did) and never a bare "Basic Skin Wheel ×3"
	-- (which is a label, not news). Verb AND thing, which is rule 0's own shape in docs/notifications.
	local what = sentence(hero)
	if extras > 0 then
		what = NoticeConfig.fill(NoticeConfig.Reward.AndMore, { line = what, count = extras })
	end
	-- A tiered kind keeps Unlocked either way: it describes what happened to the thing, not who paid.
	-- A DUPLICATE is the exception: it unlocked nothing -- the copy the player already had is untouched
	-- and what they bought is a spare token, so Unlocked is a lie and the garage is where it is NOT.
	local untiered = if o.received then RECEIVED_VERB else BOUGHT_VERB
	local spare = hero.duplicate == true
	local head = o.title or NoticeConfig.fill(NoticeConfig.Reward.Line,
		{ verb = if rarityOf(hero) and not spare then UNLOCK_VERB else untiered, what = what })

	-- The subtitle is the surface to go and find it on -- the backpack for a spare, wherever the kind
	-- lives for a first copy.
	local surface = if spare then SURFACE.Items else SURFACE[hero.kind]

	Notice.panel(head, if surface then surface.where else nil, {
		icon = if surface then surface.icon else iconFor(hero),
		duration = o.duration,
		-- The same title, for a client with no card art: it already stands on its own as one line.
		line = head,
	})
end

-- SOMEONE HANDED IT TO YOU. Same grant, different news: nobody bought this and nothing was unlocked by
-- playing, so the sentence names the giver and says where the thing went — a player who did not ask
-- for it has no surface open to find it in. The item's own name wears its tier ramp (a Basic Skin
-- Wheel is Rare, so it reads blue) while the rest of the line stays white: this is not a verdict, and
-- the green a toast normally spends saying "it worked" would be answering a question nobody asked.
--
-- No dedupe: two admins handing out the same wheel are two gifts, and swallowing one is worse than
-- showing both.
function RewardNotice.gifted(by: string, rewards: { Reward }, opts: Opts?)
	local hero = headline(rewards)
	if not hero or #by == 0 then
		return
	end
	local o = opts or {}
	local name = nameOf(hero)
	-- Only a stackable ITEM carries a count. A kart or an ability is one thing you either own or do
	-- not, and "x1 ATV" counts something that has no count. Volts already read as a number in the name.
	local counted = hero.kind == "Items"
	local line = if counted
		then NoticeConfig.fill(NoticeConfig.Reward.Gift, { by = by, count = hero.qty or 1, name = name })
		else NoticeConfig.fill(NoticeConfig.Reward.GiftOne, { by = by, name = name })
	Notice.ok(line, {
		icon = iconFor(hero),
		duration = o.duration,
		highlight = name,
		highlightRarity = tierOf(hero),
	})
end

-- Shorthand for the common single-reward call, so a caller with a (kind, id) in hand does not have to
-- build a list to say one thing.
function RewardNotice.one(kind: string, id: string, qty: number?, opts: Opts?)
	RewardNotice.granted({ { kind = kind, id = id, qty = qty } }, opts)
end

-- "I am showing this one myself." The garage plays a full-screen payoff for an unlock it is looking at,
-- and a toast riding over the top of it says the same news twice -- so it claims the id and the
-- purchase notice that follows drops out on the same dedupe every other double would.
function RewardNotice.claim(kind: string, id: string)
	local key = keyOf({ kind = kind, id = id })
	if key then
		announced[key] = os.clock()
	end
end

-- The refusal, and the way out of it in one press. Given what the thing cost, the smallest pack that
-- covers the shortfall is prompted on the spot (VoltTopUp) -- the answer to "you need 320 more" is the
-- pack that hands over 525, not a shelf the player has to go and read. The panel they were on stays
-- where it was, which is what the trip to the Volts tab used to cost them.
--
-- `cost` is optional and a refusal that cannot name one still works: no price to size a pack against
-- means the toast alone, exactly as before. Returns the pack prompted, so a caller with somewhere
-- else to send the player can tell the offer from the toast.
function RewardNotice.shortOnVolts(cost: number?): VoltTopUp.Pack?
	local short = VoltTopUp.shortfall(cost)
	Notice.fail(
		if short > 0
			then NoticeConfig.fill(NoticeConfig.Say.NeedMoreVolts, { amount = Money.comma(short) })
			else NoticeConfig.Text.NotEnoughVolts,
		{ icon = IconConfig.VOLTS }
	)
	return VoltTopUp.prompt(cost)
end

-- A developer product is CONSUMABLE: Roblox will sell the same kart twice, and the second one is paid
-- back in Volts (ProductHandlers). Red, because being charged for something you already had is bad
-- news however fairly it was settled -- and until now the only trace of it was a server warning.
function RewardNotice.duplicate(kind: string, id: string, volts: number)
	local reward = { kind = kind, id = id }
	Notice.fail(NoticeConfig.fill(NoticeConfig.Say.RefundedDuplicate, { volts = Money.comma(volts) }), { icon = iconFor(reward) })
end

return RewardNotice
