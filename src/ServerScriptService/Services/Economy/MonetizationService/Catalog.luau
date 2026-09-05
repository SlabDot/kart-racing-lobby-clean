--!strict

--@title: Catalog
--[[@description:
	The server's half of a purchasable kind: how to hand one over, and who already has it. What a kind
	IS -- its ids, its product name, its owned-items field -- comes from Config/CatalogKinds, so this
	file only holds what needs a service.

	Sellable means PRICED: an id worth 0 Volts is not for sale, whatever currency is offered, which is
	what keeps crate-only skins out of the shop instead of listing them at the conversion floor.

	Wired up by MonetizationService; do not require directly.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local PriceConfig = require(Config.PriceConfig)
local CatalogKinds = require(Config.CatalogKinds)
local KartSkinConfig = require(Config.KartSkinConfig)
local AnalyticsConfig = require(Config.AnalyticsConfig)
local Import = require(script:FindFirstAncestor("Services").Import)

local Catalog = {}

Catalog.ORDER = CatalogKinds.List

export type Verbs = {
	owns: (Player, string) -> boolean,
	-- (player, id, source, scope) -- `scope` is Paints-only; see Catalog.grant.
	grant: (Player, string, string?, string?) -> boolean,
	-- Take it back. Reached only from the admin gift panel -- nothing a player does revokes anything --
	-- so each one also repairs whatever the loss breaks (a rack slot, an equipped kart, a worn skin).
	revoke: (Player, string) -> boolean,
	-- Optional gate for the PROMPT only: a model skin is useless without its kart. Receipts never
	-- consult it -- by then the money is spent, and refusing the grant would be theft.
	requires: ((Player, string) -> (boolean, string?))?,
	-- Optional SUPPLY: how many copies of this id will ever exist, or nil for the unlimited ones.
	-- Unlike `requires` the receipt does consult this one (through LimitedStockService.claim), because
	-- the cap is only real if the last copy can be refused -- and a refused receipt is paid back in
	-- Volts rather than kept, the same way a duplicate is.
	limitOf: ((string) -> number?)?,
}

-- Services load after this module, so every one of them is reached lazily. Import caches, so the
-- indirection costs a table lookup after the first call.
Catalog.Kinds = {
	Karts = {
		owns = function(player, id)
			return Import("KartShopService").ownsKart(player, id)
		end,
		grant = function(player, id, source)
			return Import("KartShopService").GrantKart(player, id, source)
		end,
		revoke = function(player, id)
			return Import("KartShopService").RevokeKart(player, id)
		end,
	},

	Abilities = {
		owns = function(player, id)
			return Import("AbilityService").ownsAbility(player, id)
		end,
		grant = function(player, id, source)
			return Import("AbilityService").GrantAbility(player, id, source)
		end,
		revoke = function(player, id)
			return Import("AbilityService").RevokeAbility(player, id)
		end,
	},

	Paints = {
		owns = function(player, id)
			return Import("KartShopService").ownsSkin(player, id)
		end,
		grant = function(player, id, source, scope)
			return Import("KartShopService").GrantSkin(player, id, source, scope)
		end,
		revoke = function(player, id)
			return Import("KartShopService").RevokeSkin(player, id)
		end,
	},

	ModelSkins = {
		owns = function(player, id)
			return Import("KartShopService").ownsModelSkin(player, id)
		end,
		grant = function(player, id, source)
			return Import("KartShopService").GrantModelSkin(player, id, source)
		end,
		revoke = function(player, id)
			return Import("KartShopService").RevokeModelSkin(player, id)
		end,
		limitOf = KartSkinConfig.limitOf,
		-- No `requires`. A skin is bought once and worn on whatever you own now or later, so needing the
		-- kart first only meant the shop refused to sell a look for a kart the player was saving up for.
		-- EQUIPPING still needs the kart (KartShopService.equipModelSkin): there is nothing to put it on.
	},

	AbilitySkins = {
		owns = function(player, id)
			return Import("AbilitySkinService").ownsAbilitySkin(player, id)
		end,
		grant = function(player, id, source)
			return Import("AbilitySkinService").GrantAbilitySkin(player, id, source)
		end,
		revoke = function(player, id)
			return Import("AbilitySkinService").RevokeAbilitySkin(player, id)
		end,
		-- No `requires`, for the same reason as ModelSkins above. Equipping still needs the ability.
	},
} :: { [string]: Verbs }

export type Entry = {
	kind: string,
	id: string,
	robux: number,
	product: string,
	-- Set only where CatalogKinds pins one. Where it is set it is the ONLY key used, so renaming the
	-- product on the dashboard cannot unlist the item; where it is nil the product name is matched.
	productId: number?,
}

-- Derived from static config, so both are built once and never invalidated.
local entries: { Entry }? = nil
local sellableIds: { [string]: { [string]: true } } = {}

-- Everything for sale, priced and named. The caller decides which of these have a live product.
function Catalog.entries(): { Entry }
	if entries then
		return entries
	end
	local out: { Entry } = {}
	for _, kind in CatalogKinds.List do
		local spec = CatalogKinds.Kinds[kind]
		local set = {}
		for _, id in spec.ids() do
			-- Priced in EITHER currency. This used to ask only for a Volts price, which quietly closed
			-- the catalogue to both skin economies: kart and ability skins are Robux-or-crate by design
			-- (PriceConfig.Volts.ModelSkins / .AbilitySkins are deliberately empty), so every one of them
			-- answered 0 and canBuy refused a perfectly good Robux purchase with "not-for-sale".
			--
			-- The Robux side is read from the AUTHORED table, never PriceConfig.robux(): that one falls
			-- back to converting the Volts price, so it answers for everything and would make the check
			-- meaningless.
			local authoredRobux = (PriceConfig.Robux :: any)[kind]
			authoredRobux = if authoredRobux then authoredRobux[id] else nil
			local priced = PriceConfig.voltsOr(kind :: any, id) > 0 or (authoredRobux or 0) > 0
			if priced and (spec.sellable == nil or spec.sellable(id)) then
				set[id] = true
				table.insert(out, {
					kind = kind,
					id = id,
					robux = PriceConfig.robux(kind :: any, id),
					product = CatalogKinds.productName(kind, id),
					productId = CatalogKinds.productId(kind, id),
				})
			end
		end
		sellableIds[kind] = set
	end
	entries = out
	return out
end

-- Can this player be shown a purchase prompt for it? Refusing here is the ONLY protection against
-- paying Robux for something already owned -- a developer product is consumable and Roblox will sell
-- the same one twice without complaint.
--
-- `spareOk` says the caller is happy for a second copy to land as a SPARE: buying an ability you own
-- off the stock shelf mints a tradeable token, the same object a Volts duplicate mints, so ownership
-- is not a refusal there. It stays one for a spray, which has no spare to mint, and for a GIFT, where
-- an owner would receive nothing they can see.
function Catalog.canBuy(player: Player, kind: string, id: string, spareOk: boolean?): (boolean, string?)
	local verbs = Catalog.Kinds[kind]
	if not verbs then
		return false, "unknown-kind"
	end
	Catalog.entries() -- fills sellableIds on the first call
	if not (sellableIds[kind] and sellableIds[kind][id]) then
		return false, "not-for-sale"
	end
	if verbs.owns(player, id) and not (spareOk and kind ~= "Paints") then
		return false, "owned"
	end
	if Catalog.isLimited(kind, id) and Import("LimitedStockService").isSoldOut(id) then
		return false, "sold-out"
	end
	if verbs.requires then
		local ok, reason = verbs.requires(player, id)
		if not ok then
			return false, reason
		end
	end
	return true, nil
end

-- Does this id have a finite supply? Asked by the prompt gate and by the receipt handler, which has
-- to claim a copy before it grants one.
function Catalog.isLimited(kind: string, id: string): boolean
	local verbs = Catalog.Kinds[kind]
	return verbs ~= nil and verbs.limitOf ~= nil and verbs.limitOf(id) ~= nil
end

function Catalog.owns(player: Player, kind: string, id: string): boolean
	local verbs = Catalog.Kinds[kind]
	return verbs ~= nil and verbs.owns(player, id)
end

-- OWNS IT FOR REAL. An admin's temporary grant -- a Disco Party ability, a forced kart -- is written
-- into the same OwnedKarts / OwnedAbilities list a purchase is (AdminLoan, which is what survives the
-- granting server dying), so `owns` answers yes for something the player is only holding. Every path
-- that asks "is there anything left to give this player" has to ask THIS instead, or the event makes
-- its own ability unbuyable and unredeemable for as long as it runs.
--
-- The grant paths already know what to do about it: GrantAbility settles the loan into real ownership
-- rather than refusing, so handing one over during an event is what makes it permanent.
function Catalog.ownsOutright(player: Player, kind: string, id: string): boolean
	if not Catalog.owns(player, kind, id) then
		return false
	end
	local spec = CatalogKinds.Kinds[kind]
	return not (spec ~= nil and Import("AdminLoan").holds(player, spec.ownedField, id))
end

-- Would a SPARE of this be dead in the player's hands -- nothing left for USE to do with it? Asked
-- before one is minted (Grants), before one is redeemed (InventoryService:RedeemToken), and before one
-- is sold (ShopService), so all three agree on what a spare is still good for.
--
-- Paints are the exception ownership alone gets wrong: a spray unlocks per KART, so a spare is still
-- good while any owned kart is missing it. Owning no kart at all is not dead either -- that is the
-- outright-unlock fallback a nil-kart Paints grant takes.
function Catalog.spareIsDead(player: Player, kind: string, id: string): boolean
	if kind == "Paints" then
		local KartShop = Import("KartShopService")
		return #KartShop.ownedDrivableKarts(player) > 0 and #KartShop.spraySpots(player, id) == 0
	end
	return Catalog.ownsOutright(player, kind, id)
end

-- Hand it over. False means the player already had it -- the caller pays that back rather than
-- taking Robux for nothing.
--
-- `scope` narrows what the unlock covers, for the one kind that has a narrower form: a Paints grant
-- scoped to a kartId unlocks that spray on that kart alone. Every other kind ignores it.
function Catalog.grant(player: Player, kind: string, id: string, source: string?, scope: string?): boolean
	local verbs = Catalog.Kinds[kind]
	if not verbs then
		return false
	end
	return verbs.grant(player, id, source or AnalyticsConfig.RewardSource.Purchase, scope)
end

-- Take it back. False means they didn't have it to begin with.
function Catalog.revoke(player: Player, kind: string, id: string): boolean
	local verbs = Catalog.Kinds[kind]
	if not verbs then
		return false
	end
	return verbs.revoke(player, id)
end

return Catalog
