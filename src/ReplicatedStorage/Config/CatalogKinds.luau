--!strict
--@title: CatalogKinds
--[[@description:
	What a purchasable KIND is, one row each: the developer product it sells under, the profile field
	that records owning one, the `grant` field a bundle or crate drop names it by, which ids exist,
	and how one describes itself.

	Every surface reads from here -- the server's Catalog and crate roller, the shop's cards, the
	garage's ownership check, the reward reveal -- so a sixth kind is a row here plus its price tables
	in PriceConfig, and nothing else. See docs/monetization.md.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local KartShopConfig = require(script.Parent.KartShopConfig)
local KartSkinConfig = require(script.Parent.KartSkinConfig)
local AbilitySkinConfig = require(script.Parent.AbilitySkinConfig)
local AbilityShopConfig = require(script.Parent.AbilityShopConfig)
local ItemConfig = require(script.Parent.ItemConfig)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)

local CatalogKinds = {}

export type Kind = {
	prefix: string, -- developer product is "<prefix>: <id>"
	grantField: string, -- the ShopConfig.Grant / crate-drop field naming this kind
	ownedField: string, -- profile field listing what the player owns
	-- Whether a legacy "<owner>:<id>" entry in that field still counts. True only where ownership was
	-- once recorded per-kart / per-ability before these became global unlocks; asserting it where it
	-- was never used is how two surfaces end up disagreeing about the same item.
	legacyPrefixed: boolean?,
	ids: () -> { string },
	-- Ids an ADMIN may hand over, where that is wider than what anyone can obtain: the admin-only
	-- abilities and the personal karts. Only the gift panel reads it -- the shop, the crates and the
	-- ownership checks all stay on `ids`, so widening this can't put an admin item up for sale.
	adminIds: (() -> { string })?,
	describe: (string) -> (string, string), -- id -> display name, rarity tier
	sellable: ((string) -> boolean)?, -- extra bar beyond having a price (admin-only variants)
}

CatalogKinds.Kinds = {
	Karts = {
		prefix = "Kart",
		grantField = "karts",
		ownedField = "OwnedKarts",
		ids = function()
			local out = {}
			for _, id in KartConfigs.allKartIds() do
				-- Kart8 exists only as another kart's skin model, not as a kart you can own.
				if id:match("^Kart%d+$") and not KartSkinConfig.isSkinModel(id) then
					table.insert(out, id)
				end
			end
			return out
		end,
		-- The special karts too: they belong to an allowlist rather than a price, and
		-- handing one over is the only way anyone off it ever drives one.
		adminIds = function()
			local out = {}
			for _, id in KartConfigs.allKartIds() do
				if KartSkinConfig.isSkinModel(id) then
					continue
				end
				if id:match("^Kart%d+$") or KartShopConfig.isSpecialKart(id) then
					table.insert(out, id)
				end
			end
			return out
		end,
		describe = function(id)
			local desc = KartConfigs.descriptorOf(id)
			return (desc and desc.Name) or id, (desc and desc.Rarity) or "Common"
		end,
	},

	Abilities = {
		prefix = "Ability",
		grantField = "abilities",
		ownedField = "OwnedAbilities",
		ids = AbilityConfigs.playerIds,
		-- Abilities/Admin/* included; the parked (Disabled) ones are not -- every grant path refuses those,
		-- so listing one is a card that can only ever fail.
		adminIds = function()
			local out = {}
			for _, id in AbilityConfigs.allIds() do
				if not AbilityConfigs.isDisabled(id) then
					table.insert(out, id)
				end
			end
			return out
		end,
		describe = function(id)
			local ability = AbilityConfigs.get(id)
			return (ability and ability.Name) or id, AbilityShopConfig.rarityOf(id)
		end,
	},

	Paints = {
		prefix = "Paint",
		grantField = "paints",
		ownedField = "OwnedKartSkins",
		legacyPrefixed = true,
		ids = function()
			local out = {}
			for _, skin in KartShopConfig.Skins do
				table.insert(out, skin.Id)
			end
			return out
		end,
		describe = function(id)
			local skin = KartShopConfig.skinById(id)
			return (skin and skin.Name) or id, KartShopConfig.rarityOf(id)
		end,
	},

	ModelSkins = {
		prefix = "Kart Skin",
		grantField = "modelSkins",
		ownedField = "OwnedKartModelSkins",
		ids = function()
			local out = {}
			for _, skins in KartSkinConfig.Skins do
				for _, skin in skins do
					table.insert(out, skin.Id)
				end
			end
			return out
		end,
		describe = function(id)
			local skin = KartSkinConfig.findSkin(id)
			return (skin and skin.Name) or id, (skin and skin.Rarity) or "Common"
		end,
	},

	AbilitySkins = {
		prefix = "Ability Skin",
		grantField = "abilitySkins",
		ownedField = "OwnedAbilitySkins",
		legacyPrefixed = true,
		ids = function()
			local out = {}
			for _, skins in AbilitySkinConfig.Skins do
				for _, skin in skins do
					table.insert(out, skin.Id)
				end
			end
			return out
		end,
		describe = function(id)
			local skin = AbilitySkinConfig.findSkin(id)
			return (skin and skin.Name) or id, (skin and skin.Rarity) or "Common"
		end,
		sellable = function(id)
			local skin = AbilitySkinConfig.findSkin(id)
			return skin ~= nil and not skin.AdminOnly
		end,
	},
} :: { [string]: Kind }

-- Dictionary order is not guaranteed in Luau, so anything walking every kind walks this.
CatalogKinds.List = { "Karts", "Abilities", "Paints", "ModelSkins", "AbilitySkins" }

-- ANALYTICS RESOURCES ─────────────────────────────────────────────────────────
-- Keyed by AnalyticsConfig.RewardKind rather than by the kind names above, so a call sits beside the
-- Analytics.reward it accompanies carrying the same first argument.
--
-- Which Economy-dashboard resource a grant's HOLDINGS report under. Roblox charts five
-- currencies-or-resources and this experience spends all five: Volts, Robux, Trophies, and the two
-- below. A kart and its two skin economies are ONE resource because they are one thing a player
-- shops for -- likewise an ability and its skins -- and the fold costs no detail, since the
-- dashboard breaks its sources-and-sinks table down by itemSku, which stays the bare item id.
--
-- `item` is deliberately absent: an inventory quantity is not an unlock, and there is no sixth slot.
CatalogKinds.Resource = {
	kart = "Karts",
	kartSkin = "Karts",
	kartModelSkin = "Karts",
	ability = "Abilities",
	abilitySkin = "Abilities",
} :: { [string]: string }

local KIND_OF_REWARD = {
	kart = "Karts",
	ability = "Abilities",
	kartSkin = "Paints",
	kartModelSkin = "ModelSkins",
	abilitySkin = "AbilitySkins",
}

-- Every owned-list field folded into one resource, so a balance counts across all of them -- "Skins"
-- is three lists. Derived rather than written out: a sixth kind picking up a resource above appears
-- here on its own.
function CatalogKinds.resourceFields(resource: string): { string }
	local out = {}
	for rewardKind, name in CatalogKinds.Resource do
		local spec = if name == resource then CatalogKinds.Kinds[KIND_OF_REWARD[rewardKind]] else nil
		if spec then
			table.insert(out, spec.ownedField)
		end
	end
	table.sort(out)
	return out
end

-- Product-name OVERRIDES, for a product whose dashboard name can't follow the "<prefix>: <id>"
-- convention. MonetizationService maps products by name at startup, so an override must match the
-- dashboard EXACTLY.
CatalogKinds.ProductOverrides = {} :: { [string]: string } -- "<kind>:<id>" -> product name

-- Developer-product IDS, which outrank both the convention and an override wherever one is listed:
-- an id survives the product being renamed on the dashboard, a name does not. The comment is the
-- dashboard's display name at the time of writing -- it is documentation, nothing reads it.
CatalogKinds.ProductIds = {
	["Karts:Kart1"] = 3612561645, -- Toy Car
	["Karts:Kart7"] = 3612561685, -- Truck
	["Karts:Kart3"] = 3612561741, -- Golf Kart
	["Karts:Kart2"] = 3612561798, -- ATV
	["Karts:Kart4"] = 3612561825, -- Formula Car
	["Karts:Kart6"] = 3612561862, -- Super Car

	-- Kart1_HoverKart has NO row and must not get one. It is a leaderboard reward with no Robux price
	-- (PriceConfig.Robux.ModelSkins), so an id here sells nothing -- and the id it used to carry,
	-- 3612562066, is the Volt pack's (ShopConfig "VoltPack1"). Two rows claiming one product id means
	-- whichever registers its receipt handler last wins, and the purchase grants the wrong thing.
	["ModelSkins:Kart5_HotShot"] = 3612562122, -- Hotshot
	["ModelSkins:Kart7_RoadHog"] = 3612562182, -- Road Hog
	["ModelSkins:Kart3_Ambulance"] = 3612562224, -- Ambulance
	["ModelSkins:Kart2_Voltquad"] = 3612562265, -- Voldquad
	["ModelSkins:Kart4_ApexGT"] = 3612562312, -- Apex GT
	["ModelSkins:Kart6_Hypercar"] = 3612562386, -- Hypercar
	["ModelSkins:Kart4_BananaDenis"] = 3710180952, -- denis
	["ModelSkins:Kart7_AmethystTruck"] = 3711417964, -- Amethyst Truck (250 copies; see docs/skins.md)

	["Abilities:Magnetizer"] = 3612563236, -- Magnetizer
	["Abilities:MiniMode"] = 3612563274, -- Mini Mode
	["Abilities:SlimeThrow"] = 3612563322, -- Slime Throw
	-- TNTDrop is a free starter now and Jump took its place in the priced roster; the dashboard
	-- product was renamed with them, so this id moved rather than being duplicated.
	["Abilities:Jump"] = 3612563373, -- Jump
	["Abilities:BEWARE"] = 3612563415, -- BEWARE!
	["Abilities:BalloonBoost"] = 3612563454, -- Balloon Boost
	["Abilities:DiscoFever"] = 3612563496, -- Dance Party
	["Abilities:GiantMode"] = 3612563532, -- Giant Mode
	["Abilities:Invisibility"] = 3612563612, -- Invisibility
	["Abilities:Rocket"] = 3612563654, -- Rocket Launcher
	["Abilities:UFO"] = 3612563697, -- UFO
	["Abilities:BlackHole"] = 3612563734, -- Black Hole
	-- Made later than the block above, hence the id jump. It was priced all along but unpinned, so it
	-- was matching by the "Ability: OilSpill" name alone and showed no Robux button at all.
	["Abilities:OilSpill"] = 3711368386, -- Oil Spill

	["AbilitySkins:Magnetizer_Voidpull"] = 3612563829, -- Voidpull
	["AbilitySkins:SlimeThrow_Tomato"] = 3612563864, -- Tomato Throw
	["AbilitySkins:TNTDrop_TimeBomb"] = 3612563913, -- Time Bomb
	["AbilitySkins:BEWARE_Industrial"] = 3612564078, -- Industrial
	["AbilitySkins:BalloonBoost_Paraglider"] = 3612564176, -- Paraglider
	["AbilitySkins:DiscoFever_Sun"] = 3612564237, -- The Sun
	["AbilitySkins:Rocket_Wingman"] = 3612564322, -- Wingman
	["AbilitySkins:UFO_Mothership"] = 3612564391, -- Mothership
	["AbilitySkins:BlackHole_Tornado"] = 3612564433, -- Tornado
	["AbilitySkins:BlackHole_Singularity"] = 3612564464, -- Singularity
	["AbilitySkins:Shield_Aegis"] = 3612570784, -- Guardian
	["AbilitySkins:NitroBoost_Blue"] = 3612570872, -- Blue flame
	["AbilitySkins:Jump_Chopper"] = 3612571202, -- Chopper
} :: { [string]: number }

function CatalogKinds.productId(kind: string, id: string): number?
	return CatalogKinds.ProductIds[`{kind}:{id}`]
end

function CatalogKinds.productName(kind: string, id: string): string
	local override = CatalogKinds.ProductOverrides[`{kind}:{id}`]
	if override then
		return override
	end
	local spec = CatalogKinds.Kinds[kind]
	return if spec then `{spec.prefix}: {id}` else id
end

function CatalogKinds.adminIds(kind: string): { string }
	local spec = CatalogKinds.Kinds[kind]
	if not spec then
		return {}
	end
	return if spec.adminIds then spec.adminIds() else spec.ids()
end

-- Ids a RANDOM draw may hand over, which is narrower than `ids`: a personal skin is somebody's
-- property and a Gamepass one would undercut the pass. Shared so the ladder's roll and the surface
-- ADVERTISING that roll cannot disagree about what is in the pool.
function CatalogKinds.rollableIds(kind: string): { string }
	local spec = CatalogKinds.Kinds[kind]
	if not spec then
		return {}
	end
	local out: { string } = {}
	for _, id in spec.ids() do
		local skin = KartSkinConfig.findSkin(id)
		if skin and (KartSkinConfig.isPersonal(skin) or skin.Source == "Gamepass") then
			continue
		end
		table.insert(out, id)
	end
	return out
end

function CatalogKinds.describe(kind: string, id: string): (string, string)
	local spec = CatalogKinds.Kinds[kind]
	if not spec then
		return id, "Common"
	end
	return spec.describe(id)
end

-- REWARDS ─────────────────────────────────────────────────────────────────────
-- A reward is a (kind, id, qty) triple, where `kind` is one of the five above plus the two that are
-- granted but never "owned": Volts and Items. One vocabulary for what a crate rolled, what a bundle
-- contained and what a card is selling, so each is described in exactly one place.

export type Reward = {
	kind: string,
	id: string,
	qty: number?,
	duplicate: boolean?,
	-- Paints only: the kart this spray unlocked FOR. A crate scopes a spray to one kart, the shop sells
	-- it for all of them, and nil is that outright unlock. Kept beside the id rather than folded into
	-- it so every price and name lookup still works on a plain "Crimson".
	kart: string?,
}

export type Look = {
	name: string,
	rarity: string,
	icon: string, -- emoji; catalogue kinds have no glyph of their own, so they share one per kind
}

local KIND_ICON = {
	Karts = "🏎️",
	Abilities = "✨",
	Paints = "🎨",
	ModelSkins = "🚙",
	AbilitySkins = "🌟",
	Volts = "⚡",
}

function CatalogKinds.look(reward: Reward): Look
	if reward.kind == "Volts" then
		return { name = `{reward.qty or 0} Volts`, rarity = "Common", icon = KIND_ICON.Volts }
	end
	-- A RENTAL is a promise of a tier, not of an ability: which one it pays is rolled per player when
	-- it lands (docs/trading.md), so the id it is previewed under is "<rarity>:<minutes>" and this is
	-- the only place that has to know that.
	if reward.kind == "Rentals" then
		local rarity, minutes = string.match(reward.id, "^(.-):(%d+)$")
		return {
			name = `{rarity or "Random"} Ability ({minutes or "?"} min)`,
			-- "Random" is not a tier, and RarityConfig.rank is asked for one downstream.
			rarity = if rarity == nil or rarity == "Random" then "Common" else rarity,
			icon = KIND_ICON.Abilities,
		}
	end
	if reward.kind == "Items" then
		local item = ItemConfig.get(reward.id)
		local count = if (reward.qty or 1) > 1 then ` ×{reward.qty}` else ""
		return {
			name = (if item then item.name else reward.id) .. count,
			rarity = if item then item.rarity else "Common",
			icon = if item then item.icon else "❔",
		}
	end
	local name, rarity = CatalogKinds.describe(reward.kind, reward.id)
	-- A paint is NAMED for its colour alone ("Candy", "Diamond"), which reads as some other kind of
	-- thing wherever it stands next to karts and skins. Every surface that showed one was appending the
	-- word itself, so it belongs here with the rest of the vocabulary. `describe` is deliberately left
	-- bare -- it answers "what is this id", which ownership and grant paths ask.
	if reward.kind == "Paints" then
		name ..= " Spray"
	end
	return { name = name, rarity = rarity, icon = KIND_ICON[reward.kind] or "❔" }
end

-- Flatten a grant into the rewards it hands over, in a stable order. Used to preview a crate's drop
-- table and to label what a bundle contains -- both of which have to read the same table the server
-- will actually run.
function CatalogKinds.rewardsOf(grant: any): { Reward }
	local out: { Reward } = {}
	if grant.volts and grant.volts > 0 then
		table.insert(out, { kind = "Volts", id = "Volts", qty = grant.volts })
	end
	if grant.items then
		for itemId, qty in grant.items do
			table.insert(out, { kind = "Items", id = itemId, qty = qty })
		end
	end
	for _, rental in grant.rentals or {} do
		table.insert(out, { kind = "Rentals", id = `{rental.rarity or "Random"}:{rental.minutes}` })
	end
	for _, kind in CatalogKinds.List do
		local ids = grant[CatalogKinds.Kinds[kind].grantField]
		if ids then
			for _, id in ids do
				table.insert(out, { kind = kind, id = id })
			end
		end
	end
	return out
end

-- Does an owned-ids list contain `id`? Takes the list rather than reading it, so the client (replica)
-- and the server (profile) can share one matching rule.
function CatalogKinds.listHas(list: any, kind: string, id: string): boolean
	if type(list) ~= "table" then
		return false
	end
	local legacy = CatalogKinds.Kinds[kind] ~= nil and CatalogKinds.Kinds[kind].legacyPrefixed == true
	for _, entry in list do
		if entry == id or (legacy and type(entry) == "string" and entry:match(":" .. id .. "$")) then
			return true
		end
	end
	return false
end

-- listHas's twin: the same list with `id` gone, plus whether anything went. Taking something back has
-- to match the same way owning it does, or a legacy "<owner>:<id>" entry survives the revoke and the
-- player still owns what was just removed.
function CatalogKinds.listWithout(list: any, kind: string, id: string): ({ any }, boolean)
	local kept: { any } = {}
	if type(list) ~= "table" then
		return kept, false
	end
	local legacy = CatalogKinds.Kinds[kind] ~= nil and CatalogKinds.Kinds[kind].legacyPrefixed == true
	local removed = false
	for _, entry in list do
		if entry == id or (legacy and type(entry) == "string" and entry:match(":" .. id .. "$")) then
			removed = true
		else
			table.insert(kept, entry)
		end
	end
	return kept, removed
end

return CatalogKinds
