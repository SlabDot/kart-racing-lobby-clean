--!strict

--@title: DataTemplate
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Per-player persistent data schema. Cloned for new profiles and
	Reconcile'd into existing ones, so added fields backfill on next load.

	Do not store Instances, userdata (Vector3/CFrame/Color3), functions,
	mixed numeric+string tables, or gappy numeric tables. The
	OwnedGamepasses / PurchaseIdCache / GiftHistory fields are for
	MonetizationService; drop them if you don't use it.
]]

local ownedGamepasses: { [string]: { owned: boolean, awarded: boolean } } = { 
	["VIP"] = { owned = false, awarded = false },
}
local purchaseIdCache: { number } = { }
local giftHistory: { { GifterUserId: number, RecipientUserId: number, ItemType: string, ItemId: string | number, ItemName: string, Timestamp: number, PurchaseId: number? } } = { }

return {
	Coins = 0,

	-- Race record. Races counts every round you were spawned into; Wins counts
	-- rounds where your team (or you, in FFA) topped the score. Laps is lifetime laps
	-- completed (feeds the leaderboard); RobuxSpent is lifetime Robux across products/passes.
	Wins = 0,
	Races = 0,
	Laps = 0,
	RobuxSpent = 0,

	-- Current consecutive-win streak: +1 per won round, reset to 0 on a non-win. Feeds the
	-- "Win Streaks" leaderboard + the streak fire-flame.
	WinStreak = 0,

	-- Lifetime play counts keyed by id, bumped once per race (RoundService). Drive the
	-- "Most Played" kart + abilities on the player profile card.
	KartPlays = {} :: { [string]: number },
	AbilityPlays = {} :: { [string]: number },

	-- Progression (see Config.Progression): Level is 1-based, XP is progress
	-- INTO the current level (not lifetime). XP comes from racing.
	Level = 1,
	XP = 0,

	-- Daily quests (see Config.QuestConfig). Day is the UTC date the set was
	-- rolled for; Progress/Claimed are keyed by quest id and reset with Day.
	Quests = {
		Day = "",
		Progress = {} :: { [string]: number },
		Claimed = {} :: { [string]: boolean },
	},
	-- Consecutive-UTC-days-played streak; multiplies quest rewards.
	Streak = {
		Count = 0,
		LastDay = "",
	},

	-- Base roster is owned by everyone (the selection phase lets you pick any of them).
	-- "Default" stays in the catalog as a spawn backup. New karts that should NOT be
	-- free go in KartConfigs but are left out of this list and gated by the shop.
	EquippedKart = "Kart1",
	OwnedKarts = { "Kart1", "Kart2", "Kart3", "Kart4", "Kart5", "Kart6", "Kart7", "Kart8", "Default" },

	-- 3-slot ability loadout (keys Q/E/R). EquippedAbility mirrors slot 1 for
	-- single-ability readers and is kept in sync on every loadout change.
	EquippedAbilities = { "Jump", "BalloonBoost", "GiantMode" },
	EquippedAbility = "Jump",
	OwnedAbilities = { "Jump", "BalloonBoost", "GiantMode" },

	-- Cosmetic skin per ability, keyed by ability id. Missing = default look.
	-- Assets live at RS.Shared.Assets.AbilityAssets.<AbilityId>.Skins.<skinId>/...
	EquippedAbilitySkins = {} :: { [string]: string },
	OwnedAbilitySkins = {} :: { string },  -- entries formatted as "<AbilityId>:<SkinId>"

	-- Generic item inventory (see Config.ItemConfig): itemId -> quantity. Holds crates,
	-- consumables, materials, cosmetics. Equipped cosmetics use the Equipped* fields above.
	Inventory = {} :: { [string]: number },

	-- Team id. "FFA" = free-for-all, "Red"/"Blue" for 2-team modes. Spawn
	-- stamps this onto the kart Model for client team-aware systems.
	TeamId = "FFA",

	OwnedGamepasses = ownedGamepasses,
	PurchaseIdCache = purchaseIdCache,
	GiftHistory = giftHistory,
}
