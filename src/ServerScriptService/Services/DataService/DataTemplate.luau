--!strict

--@title: DataTemplate
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Per player persistent data schema. The table returned here is
	cloned for every new profile and Reconcile'd into existing
	profiles, so any new field you add is backfilled on next load
	without wiping existing player data.

	Whatever you put here is what DataService:Get/:Set reaches for
	and what replicates to the client. Leaderstats can mirror any
	top level field listed in the sibling Leaderstats module, with
	the type inferred from the initial value here (number / string /
	boolean).

	Do not store Instances, userdata (Vector3, CFrame, Color3) or
	functions. Do not create mixed tables (numeric + string keys in
	one table). Do not leave gaps in numeric tables.

	The OwnedGamepasses / PurchaseIdCache / GiftHistory fields are
	used by MonetizationService. Leave them in if you use the
	Monetization package, remove them otherwise.
]]

local ownedGamepasses: { [string]: { owned: boolean, awarded: boolean } } = { 
	["VIP"] = { owned = false, awarded = false },
}
local purchaseIdCache: { number } = { }
local giftHistory: { { GifterUserId: number, RecipientUserId: number, ItemType: string, ItemId: string | number, ItemName: string, Timestamp: number, PurchaseId: number? } } = { }

return {
	Coins = 0,

	EquippedKart = "Default",
	OwnedKarts = { "Default" },

	EquippedAbility = "Jump",
	OwnedAbilities = { "Jump" },

	-- Cosmetic skin per ability. Keys are ability ids ("NitroBoost",
	-- "Invisibility", ...). Empty / missing = default look. Skin assets
	-- live at RS.Shared.AbilityAssets.<AbilityId>.Skins.<skinId>/...
	-- and override only the slots they author.
	EquippedAbilitySkins = {} :: { [string]: string },
	OwnedAbilitySkins = {} :: { string },  -- entries formatted as "<AbilityId>:<SkinId>"

	-- Matchmaking-assigned team id. "FFA" = no team / free-for-all,
	-- "Red"/"Blue" for 2-team modes. Spawn stamps this onto the kart
	-- Model so client systems (teammate markers, team-aware abilities)
	-- can read it. Not persisted across sessions in production —
	-- matchmaking should overwrite it each round — but stored here so
	-- the test GUI / admin commands can flip teams in dev.
	TeamId = "FFA",

	OwnedGamepasses = ownedGamepasses,
	PurchaseIdCache = purchaseIdCache,
	GiftHistory = giftHistory,
}
