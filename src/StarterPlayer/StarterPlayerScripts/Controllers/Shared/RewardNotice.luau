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

	`shortOnVolts` is the other half of the same job: what the game says when the answer is no because
	of the price -- and where it sends the player next.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local CatalogKinds = require(Config.CatalogKinds)
local IconConfig = require(Config.IconConfig)
local ItemConfig = require(Config.ItemConfig)
local RarityConfig = require(Config.RarityConfig)

local Notice = require(script.Parent:WaitForChild("Notice"))
local Money = require(script.Parent:WaitForChild("Money"))

local RewardNotice = {}

type Reward = CatalogKinds.Reward

-- Where the thing IS now, in the words on the hotbar button that opens it. A player who just paid for
-- something and cannot find it has been sold a disappointment, and "it's in your inventory" names no
-- button in this game.
local BACKPACK, GARAGE = "Backpack", "Garage"

-- An item or a Volts payout is only ever handed over by a till, so its heading can say so. An UNLOCK
-- can arrive from a purchase, a wheel, a gift or a code, and "Purchase Complete" over a crate drop is
-- a lie -- so the catalogue kinds lead with what happened to the thing instead of how it was paid for.
local BOUGHT_TITLE, UNLOCK_TITLE = "Purchase Complete", "Unlocked!"
-- From here up the TIER leads the line: pulling a Mythic is the moment the whole shop exists for, and
-- neither of the headings above is a sentence to celebrate it with.
local HEADLINE_RARITY = "Epic"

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

-- The NAME on its own. CatalogKinds.look folds the count into an item's name ("Basic Skin Wheel ×3"),
-- and the sentence below puts the count in front of it -- asking with a qty would print it twice.
local function nameOf(reward: Reward): string
	return CatalogKinds.look({ kind = reward.kind, id = reward.id }).name
end

local function rarityOf(reward: Reward): string?
	return if CatalogKinds.Kinds[reward.kind] then CatalogKinds.look(reward).rarity else nil
end

-- `reward.kart` is a kart ID ("Kart5"), which is what every per-kart grant carries. The player has
-- never seen that string anywhere in the game, so it goes through the same describe the shop cards use.
local function kartName(kartId: string): string
	return CatalogKinds.look({ kind = "Karts", id = kartId }).name
end

-- One reward as the sentence it deserves: what landed, and where it went.
local function sentence(reward: Reward): string
	if reward.kind == "Volts" then
		return `{Money.comma(reward.qty or 0)} Volts added to your balance!`
	end
	local name = nameOf(reward)
	local qty = reward.qty or 1
	if reward.kind == "Items" then
		local count = if qty > 1 then `×{qty} ` else ""
		return `{count}{name} added to your {BACKPACK}!`
	end
	-- A spray from a wheel unlocks on ONE kart, and saying which is the difference between a player
	-- finding it and a player deciding the game ate it.
	if reward.kart then
		return `{name} unlocked for your {kartName(reward.kart)} in the {GARAGE}!`
	end
	-- No second "unlocked": the heading above already said that, and a card that says it twice in two
	-- lines reads as filler rather than as news.
	return `{name} is waiting in your {GARAGE}!`
end

-- The rarest thing in the grant is what the toast is ABOUT: a bundle that pays Volts and a Mythic skin
-- is news about the skin. A TIERED reward wins a tie, so a pack of Volts bundled with a Common kart
-- still leads on the kart -- the Volts are the wrapping, and Grants happens to list them first.
local function headline(rewards: { Reward }): (Reward?, number)
	local best: Reward?, bestRank, bestTiered = nil, -1, false
	for _, reward in rewards do
		local tiered = rarityOf(reward) ~= nil
		local rank = RarityConfig.rank(rarityOf(reward))
		if rank > bestRank or (rank == bestRank and tiered and not bestTiered) then
			best, bestRank, bestTiered = reward, rank, tiered
		end
	end
	return best, bestRank
end

export type Opts = {
	title: string?, -- overrides the tier/purchase heading
	duration: number?,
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
	local hero, rank = headline(fresh)
	if not hero then
		return
	end
	local body = sentence(hero)
	if #fresh > 1 then
		-- The rest are counted, not listed: four sentences in a card that is on screen for three
		-- seconds is a card nobody finishes reading.
		local rest = #fresh - 1
		body = `{body} +{rest} more {if rest == 1 then "reward" else "rewards"}.`
	end
	local tier = rarityOf(hero)
	local heading: string
	if tier and rank >= RarityConfig.rank(HEADLINE_RARITY) then
		heading = `{tier} Unlocked!`
	else
		heading = if tier then UNLOCK_TITLE else BOUGHT_TITLE
	end
	Notice.ok(o.title or heading, body, { icon = iconFor(hero), duration = o.duration })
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

-- "No" is only half an answer; the other half is where Volts come from. A refusal for PRICE takes the
-- player to the packs instead of leaving them to go and find them -- which is the whole reason the
-- Volts shelf exists, and the one thing a player who just failed to buy something is in the mood for.
--
-- After a beat, not on the same frame: the toast is what explains the jump, and a shop that opens
-- itself the instant a button is pressed reads as a misclick rather than as an answer.
local JUMP_DELAY = 0.5

function RewardNotice.shortOnVolts()
	Notice.fail("Not enough Volts", "Opening the Volts packs…", { icon = IconConfig.VOLTS })
	task.delay(JUMP_DELAY, function()
		-- Lazily, and it has to be: the shop's own shelves require the garage, which requires this --
		-- a require at the top of this file would close that ring.
		local Import = require(script.Parent:WaitForChild("Import")) :: any
		Import("ExclusiveShopController").OpenTo("Volts")
	end)
end

-- A developer product is CONSUMABLE: Roblox will sell the same kart twice, and the second one is paid
-- back in Volts (ProductHandlers). Red, because being charged for something you already had is bad
-- news however fairly it was settled -- and until now the only trace of it was a server warning.
function RewardNotice.duplicate(kind: string, id: string, volts: number)
	local reward = { kind = kind, id = id }
	local name = nameOf(reward)
	Notice.fail("Already Owned", `Refunded {Money.comma(volts)} Volts for {name}.`, { icon = iconFor(reward) })
end

return RewardNotice
