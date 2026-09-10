--!strict
--@title: TokenConfig
--[[@description:
	A TOKEN is a spare copy of something you already own, sitting in the inventory as an ordinary
	item so it can be stacked, gifted and traded. Buying an ability you own, or rolling a skin you
	own, mints one instead of paying Volts back.

	The token IS its item id -- "token:Abilities:UFO" -- so the whole inventory stack (backpack grid,
	the detail card, the gift picker, reward notices) works on it without a second inventory.

	Temporary abilities are the other half: "tempab:1800:UFO" is thirty minutes of UFO, granted from
	quests / level-ups / codes / ranked rewards. Same trading, different USE. See docs/trading.md.
]]

local CatalogKinds = require(script.Parent.CatalogKinds)
local CrateConfig = require(script.Parent.CrateConfig)
local PriceConfig = require(script.Parent.PriceConfig)
local AbilitySkinConfig = require(script.Parent.AbilitySkinConfig)
local AbilityConfigs = require(game:GetService("ReplicatedStorage").Scripts.Abilities)

local TokenConfig = {}

local PREFIX = "token"
local TEMP_PREFIX = "tempab"

TokenConfig.MAX_STACK = 99

-- The three temporary lengths, in seconds. A grant asking for anything else is refused rather than
-- rounded: the label on the card is the contract, and an unlisted length has no label.
TokenConfig.Durations = { 900, 1800, 3600 }

-- Spelled out: "30m" beside a name reads as a quantity (30 million) rather than as a clock.
local DURATION_LABEL = { [900] = "15 MIN", [1800] = "30 MIN", [3600] = "1 HR" }
local DURATION_WORDS = { [900] = "15 minutes", [1800] = "30 minutes", [3600] = "an hour" }


export type Token = {
	kind: string, -- a CatalogKinds kind
	id: string,
	seconds: number?, -- set on a temporary ability; nil means a permanent unlock
}

function TokenConfig.isDuration(seconds: number): boolean
	return DURATION_LABEL[seconds] ~= nil
end

function TokenConfig.idFor(kind: string, id: string): string
	return `{PREFIX}:{kind}:{id}`
end

-- nil for a length nobody drew a label for.
function TokenConfig.tempIdFor(abilityId: string, seconds: number): string?
	if not TokenConfig.isDuration(seconds) then
		return nil
	end
	return `{TEMP_PREFIX}:{seconds}:{abilityId}`
end

-- Split off the first two fields only: an AbilitySkins id is itself "<AbilityId>:<SkinId>", so the
-- tail is whatever is left rather than the next field.
function TokenConfig.parse(itemId: string): Token?
	local kind, id = itemId:match(`^{PREFIX}:([^:]+):(.+)$`)
	if kind and CatalogKinds.Kinds[kind] then
		return { kind = kind, id = id }
	end
	local seconds, abilityId = itemId:match(`^{TEMP_PREFIX}:(%d+):(.+)$`)
	local n = tonumber(seconds)
	if n and abilityId and TokenConfig.isDuration(n) then
		return { kind = "Abilities", id = abilityId, seconds = n }
	end
	return nil
end

function TokenConfig.isToken(itemId: string): boolean
	return TokenConfig.parse(itemId) ~= nil
end

-- The ItemConfig row a token wears, built from what the underlying thing already calls itself.
-- ItemConfig.get falls through to here, so every inventory surface draws a token without knowing
-- tokens exist.
function TokenConfig.item(itemId: string): any?
	local token = TokenConfig.parse(itemId)
	if not token then
		return nil
	end
	local look = CatalogKinds.look({ kind = token.kind, id = token.id })
	local seconds = token.seconds
	return {
		name = if seconds then `{look.name} ({DURATION_LABEL[seconds]})` else look.name,
		icon = look.icon,
		image = TokenConfig.imageFor(token),
		rarity = look.rarity,
		kind = "token",
		value = 0, -- tokens are traded, never sold: a sale price would print Volts out of a duplicate
		maxStack = TokenConfig.MAX_STACK,
		desc = if seconds
			then `Unlock {look.name} for {DURATION_WORDS[seconds]}. Casual races and training only.`
			else `A spare {look.name}. Unlock it, or gift it to someone.`,
	}
end

-- The art a token wears, where the thing it stands for has any: an ability's own icon, a skin's.
-- Everything else falls back to its kind's emoji, which is what `icon` above is for.
function TokenConfig.imageFor(token: Token): string?
	if token.kind == "Abilities" then
		local ability = AbilityConfigs.get(token.id)
		return ability and ability.Image
	end
	if token.kind == "AbilitySkins" then
		local skin, abilityId = AbilitySkinConfig.findSkin(token.id)
		if skin and skin.Icon then
			return skin.Icon
		end
		local ability = if abilityId then AbilityConfigs.get(abilityId) else nil
		return ability and ability.Image
	end
	return nil
end

-- Which wheel a spare is measured against: the one that mints most of them, and the cheapest thing
-- in the game that mints any.
local SPARE_WHEEL = "crate_basic"

-- Half a wheel for everything an ability is not (see AbilitySellShare below). A token is normally traded, never sold -- while it can
-- still be redeemed a sale price would print Volts out of a duplicate. One for something you ALREADY
-- OWN can never be redeemed though (InventoryService:RedeemToken refuses it outright), so this is
-- what is left to do with it, and the CALLER is what decides it is dead.
--
-- Flat, on the same reasoning the duplicate refund is built on (CrateConfig.refundFor): every pull
-- costs the same, so a rarer spare paying more would make owning the good half of the pool the
-- profitable state. Priced off the WHEEL and not off the thing, or a spare Mythic skin would be worth
-- more Volts than any kart is sold for.
TokenConfig.SellShare = 0.5

-- A permanent ABILITY spare is the exception: an ability carries a price of its own, so a duplicate is
-- worth most of it rather than a slice of the cheapest wheel. The gap is the sink -- buying one you
-- already own and selling the spare back costs you the remainder, so it can never be farmed.
-- A RENTAL is not an unlock and stays on the wheel price.
TokenConfig.AbilitySellShare = 0.7

function TokenConfig.sellValue(itemId: string): number
	local token = TokenConfig.parse(itemId)
	if not token then
		return 0
	end
	if token.kind == "Abilities" and not token.seconds then
		-- A starter is priced 0 because it is not for sale, not because it is worthless: a spare of one
		-- falls back to the wheel rather than offering "Sell +0".
		local price = PriceConfig.voltsOr("Abilities", token.id)
		if price > 0 then
			return math.floor(price * TokenConfig.AbilitySellShare)
		end
	end
	return math.floor(CrateConfig.wheelWorth(SPARE_WHEEL) * TokenConfig.SellShare)
end

-- The name without its "(15m)" tail, for a surface that already shows the clock: the backpack tile and
-- the item card both wear a loan badge, and the suffix beside one is a stutter. The full form stays on
-- everything that has no badge to read -- a notice, a gift line, the trade log.
function TokenConfig.untimed(name: string, seconds: number?): string
	local label = if seconds then DURATION_LABEL[seconds] else nil
	if not label then
		return name
	end
	return (name:gsub(`%s*%({label}%)$`, ""))
end

function TokenConfig.durationLabel(seconds: number): string
	return DURATION_LABEL[seconds] or `{math.floor(seconds / 60)} MIN`
end

return TokenConfig
