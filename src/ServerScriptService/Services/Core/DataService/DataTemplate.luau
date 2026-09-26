--!strict

--@title: DataTemplate
--@author: Catalinz9 <P
--@date: 04/22/26
--[[@description:
	Per-player persistent data schema. Cloned for new profiles and
	Reconcile'd into existing ones, so added fields backfill on next load.

	Do not store Instances, userdata (Vector3/CFrame/Color3), functions,
	mixed numeric+string tables, or gappy numeric tables. The
	OwnedGamepasses / PurchaseIdCache / GiftHistory fields are for
	MonetizationService; drop them if you don't use it.
]]

-- Every pass in ShopConfig.Gamepasses needs a row, so an existing profile reconciles one in rather
-- than having it built at runtime. Gamepasses.ensureRecord covers a missing one either way, but a pass
-- listed here exists from the first frame instead of the first time ownership is checked.
local ownedGamepasses: { [string]: { owned: boolean, awarded: boolean } } = {
	["VIP"] = { owned = false, awarded = false },
	["SlimeBundle"] = { owned = false, awarded = false },
	["VIPBundle"] = { owned = false, awarded = false },
}
-- purchaseId -> unix time it was granted. A MAP, not a list: a list has to be capped, and a capped
-- list drops old ids that Roblox can still re-deliver. Legacy array profiles are converted on read
-- (MonetizationService/Products).
local purchaseIdCache: { [string]: number } = { }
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

	-- Matches STARTED through matchmaking (the Play menu queue), which is what decides whether a
	-- player is still inside the onboarding window — see MatchmakingConfig.OnboardingMatches. Counted
	-- separately from Races because Races includes the tutorial and any pad race, and the window is
	-- about the queue: the first couple of times someone presses Play, nobody should be made to wait.
	MatchmadeRaces = 0,

	-- Matches FINISHED, split by ladder: a ranked race is one whose mode is named in
	-- RankConfig.RankedModes, every other race is Normal. Counted at payout (Round/Match/Match), so a
	-- match somebody left before the buzzer is not one they played. `/matchcount` reads both.
	RankedMatches = 0,
	NormalMatches = 0,

	-- Live matches walked out of, ranked and casual (Round/Match/LeavePenalty). Never bumped by
	-- leaving the win screen: the race is over by then and nothing is owed.
	Forfeits = 0,

	-- ADAPTIVE DIFFICULTY, 0..1 (Round/Bots/BotSkill). How well this player races, moved a little by
	-- where they finish each race; the AI grid built for their next one is drawn around it. An
	-- estimate, never a rank -- it is not shown anywhere and nothing else reads it.
	BotSkill = 0.40,

	-- Lifetime SECONDS connected, credited by PlaytimeService — time in the lobby counts, not just
	-- time racing. Feeds the "Time Played" leaderboard.
	Playtime = 0,

	-- Lifetime totals for the quest stats that have no counter of their own (spend / crates /
	-- abilities). Wins/Races/Laps/Playtime above already ARE lifetime, so they are never mirrored
	-- here — QuestService.lifetimeOf reads whichever of the two holds a given stat.
	Lifetime = {} :: { [string]: number },

	-- Claimed lifetime ladder steps (QuestConfig.Achievements), id -> true. Baselined marks the
	-- one-time pass that closes off steps an existing account already satisfied, so a profile with 200
	-- races behind it doesn't cash the whole ladder on the login after this shipped.
	Achievements = {} :: { [string]: boolean },
	AchievementsBaselined = false,

	-- Armin's Volts (the training area drip, VoltDropConfig.Training): Day is the UTC date Count is
	-- for, Count the Volts banked off those spots that day. On the profile rather than in memory
	-- because a session counter is cleared by the rejoin it is supposed to stop.
	TrainingVolts = { Day = "", Count = 0 },

	-- Redeemed code name -> os.time() it was used. Keyed by name rather than kept as a list so the
	-- "already used this" check is a lookup, and so a code retired from CodeConfig still blocks a
	-- second redemption by anyone who had it.
	RedeemedCodes = {},

	-- The lobby TV's group reward (Economy.SocialRewardService). Claimed is the one-time gate;
	-- LikeAsked is the "are you sure you liked the game?" beat, which fires once and then lets the
	-- next press through -- a like cannot be verified from a server.
	GroupRewardClaimed = false,
	GroupRewardLikeAsked = false,

	-- Current consecutive-win streak: +1 per won round, reset to 0 on a non-win. Feeds the
	-- "Win Streaks" leaderboard + the streak fire-flame.
	WinStreak = 0,
	-- The biggest streak a non-win has wiped and not been bought back yet: it survives later races and
	-- only ever moves UP, so a 50 stays on the table after a fresh streak of 3 dies. Cleared by buying
	-- it back (StreakRecoverService) or by rebuilding it -- a WinStreak that reaches it wins it outright.
	-- The rung is how many buy-backs this account has EVER paid for, and it only climbs: a win used to
	-- put it back to the first rung, which made a 50 recoverable for 25 Volts as often as they liked.
	LostStreak = 0,
	StreakRecoverRung = 0,

	-- The ranked ladder (Config.RankConfig; Round/Ranked/RankService is the only writer). Trophies is
	-- the live rating and Peak the season's high-water mark. Placements counts COMPLETED placement
	-- matches and Streak the wins in a row inside that run, which is what a placement win is paid on
	-- top of its tier -- kept apart because a loss zeroes Streak and still counts a Placement. Season
	-- is the ladder generation this record belongs to; an older one is soft-reset on the next settle,
	-- which is what LastTrophies is read for. ClaimedTiers is tierId -> true and does NOT reset with the season: a tier reward is
	-- paid once per account, or Grandmaster hands out five wheels every season.
	Ranked = {
		Trophies = 0,
		Peak = 0,
		Placements = 0,
		Streak = 0,
		Season = 0,
		LastTrophies = 0,
		Wins = 0,
		Losses = 0,
		-- Ranked matches quit part-way through. Counted apart from Losses (which a forfeit bumps too)
		-- so "how often does this account abandon a race" is answerable on its own.
		Leaves = 0,
		ClaimedTiers = {} :: { [string]: boolean },
	},

	-- Lifetime play counts keyed by id, bumped once per race (RoundService). Drive the
	-- "Most Played" kart + abilities on the player profile card.
	KartPlays = {} :: { [string]: number },
	AbilityPlays = {} :: { [string]: number },
	-- Keyed by MapConfig name; drives the profile card's backdrop.
	MapPlays = {} :: { [string]: number },

	-- Per-kart level + XP (see Config.Progression + Round.KartProgress), keyed by kart id. The kart you
	-- raced with levels up from play; XP is progress INTO the current level. Missing kart = level 1, 0 XP.
	KartLevels = {} :: { [string]: number },
	KartXP = {} :: { [string]: number },

	-- The garage Stats sheet (see Config.ItemStatsConfig + Gameplay.ItemStatsService, the only writer):
	-- id -> statKey -> total. Nested, and written as a WHOLE-TABLE Set per flush so the client's
	-- OnChange fires — the live driving keys (distance, drift, bumps…) would otherwise be a write per
	-- pose packet. A missing id or key is 0.
	KartStats = {} :: { [string]: { [string]: number } },
	AbilityStats = {} :: { [string]: { [string]: number } },

	-- Progression (see Config.Progression): Level is 1-based, XP is progress
	-- INTO the current level (not lifetime). XP comes from racing.
	Level = 1,
	XP = 0,
	-- Levels of the reward ladder (Config.LevelRewardConfig) that have already paid, keyed by level as
	-- a STRING -- a DataStore turns a numeric key into one anyway, and the two spellings would read as
	-- two different claims. Written before the grant, so a double payout is impossible; an empty book
	-- on a profile above level 1 is an account that predates the ladder and gets baselined, not paid.
	ClaimedLevels = {} :: { [string]: boolean },

	-- Daily quests (see Config.QuestConfig). Day is the UTC date the set was
	-- rolled for; Set is the rolled subset of quest ids for that day; Progress/Claimed are keyed by
	-- quest id and reset with Day. (A legacy profile with no Set is migrated on next rollDaily.)
	Quests = {
		Day = "",
		Set = {} :: { string },
		Progress = {} :: { [string]: number },
		Claimed = {} :: { [string]: boolean },
	},
	-- The hourly shop shelf (see Config.HourlyShopConfig), rolled once and kept. Same shape as Quests
	-- above and for the same reason: it is a per-period roll, and the period key is what expires it.
	--
	-- STORED rather than re-derived, unlike the ability and kart shelves, because this draw is weighted
	-- by what the player owns -- so re-deriving it returns a DIFFERENT five as soon as they buy anything,
	-- and the shelf they were looking at is gone. Cycle is the hour it was rolled for; Rerolls is how
	-- many times they paid to skip ahead within it; Paid/Sprays are the drawn ids, a spray's stored as
	-- "<kartId>:<skinId>" since which kart it unlocks on is part of the offer.
	HourlyShop = {
		Cycle = -1,
		Rerolls = 0,
		Paid = {} :: { string },
		Sprays = {} :: { string },
	},
	-- The ability shelf (Config.StockShopConfig) is a pure function of the clock, so nothing about it is
	-- stored -- except for a player who PAID Robux to restock early: Cycle is the cycle they bought in,
	-- Salt the private roll it bought, and both expire when the cycle turns over. On the profile rather
	-- than in memory so a rejoin or a server hop inside that cycle lands back on the shelf they paid for.
	StockShop = {
		Cycle = -1,
		Salt = 0,
	},
	-- Which experience events the RSVP prompt has already been raised for: { [eventId] = { n, at } }.
	-- See docs/event-prompts.md.
	EventPrompts = {} :: { [string]: { n: number, races: number, at: number } },

	-- Highest onboarding funnel step already reported (see Config.AnalyticsConfig). Roblox discards a
	-- repeated one-time step anyway; this stops a returning player's every join from spending rate
	-- limit re-sending the whole funnel.
	Onboarding = {
		Step = 0,
	},

	-- First-race tutorial (Config/TutorialConfig). `Done` is set when the tutorial is successfully
	-- LAUNCHED, not when it is completed: a player who quits or whose teleport dies mid-flow must not
	-- be sent back into it on every join. `Completed` is the honest one, and is what the funnel
	-- reports against.
	-- `Guide` is the post-race lobby walkthrough (Config/LobbyGuideConfig): "" while it still owes
	-- beats, "done" once they have been walked. Kept apart from Completed so the race and the lobby
	-- beats can be reset independently.
	-- `GuideTries` is how many SESSIONS have opened the beats. The guide used to be marked done the
	-- moment it started, so a player who left mid-beat -- or pressed PLAY AGAIN, which gives them up --
	-- was never shown the shelf again. It now defers instead, and this is the ceiling on that: a beat
	-- that has been offered LobbyGuideConfig.MaxSessions times has been declined, not missed.
	Tutorial = {
		Done = false,
		Completed = false,
		Attempts = 0,
		-- How the first race actually WENT, which Completed cannot say: it is true for a player who came
		-- last as much as for one who won. "" until a result lands, then "won" or "lost" for the most
		-- recent attempt; Wins counts them across attempts.
		Result = "",
		Wins = 0,
		Guide = "",
		GuideTries = 0,
		GuideToppedUp = false,
		GuideSprayToppedUp = false,
		-- Races on the profile when the guide's ability was bought; -1 until then.
		GuideRacesAtBuy = -1,
		ResumeRound = 0,
	},

	-- Consecutive-UTC-days-played streak; multiplies quest rewards.
	Streak = {
		Count = 0,
		LastDay = "",
	},

	-- Kart5 is the only free starter ("Default" is the spawn backup). Every other kart is gated by
	-- the Kart showcase shop (KartShopConfig.Prices) and added here on purchase.
	EquippedKart = "Kart5",
	OwnedKarts = { "Kart5", "Default" },

	-- One-time ownership resets: the old prototype granted every kart/ability free. On first load these
	-- strip a legacy profile back to the starter set ONCE (then flip true), so purchases after persist.
	KartOwnershipResetV1 = false,
	AbilityOwnershipResetV1 = false,

	-- Stamped ({ at, kind }) when a catalogue-leak repair ran on this profile (LeakGuard, /purge, or
	-- the queued StripCatalog) — the support answer to "why did my stuff disappear". false = never.
	LeakRepair = false :: any,

	-- 3-slot ability loadout (keys Q/E/R). EquippedAbility mirrors slot 1 for
	-- single-ability readers and is kept in sync on every loadout change.
	EquippedAbilities = { "TNTDrop", "NitroBoost", "Shield" },
	EquippedAbility = "TNTDrop",
	OwnedAbilities = { "TNTDrop", "NitroBoost", "Shield" },

	-- The loadout the player last RACED with, stamped at GO by AbilityService.recordRaceLoadout and
	-- shown on the lobby's ThreeAbillitiesDisplay. Training never writes it. Defaulting to the starters
	-- is what makes "has never raced" show the default three without a fallback anywhere else.
	LastMatchAbilities = { "TNTDrop", "NitroBoost", "Shield" },

	-- Cosmetic skin per ability, keyed by ability id. Missing = default look.
	-- Assets live at RS.Shared.Assets.AbilityAssets.<AbilityId>.Skins.<skinId>/...
	EquippedAbilitySkins = {} :: { [string]: string },
	OwnedAbilitySkins = {} :: { string },  -- entries formatted as "<AbilityId>:<SkinId>"

	-- Cosmetic PAINT per kart, keyed by kart id. Missing = the kart's default colours.
	-- Recolours the chassis on spawn (KartShopConfig.applySkin).
	EquippedKartSkins = {} :: { [string]: string },
	OwnedKartSkins = {} :: { string },  -- global paint ids unlocked from crates (legacy "<KartId>:<SkinId>" entries still honoured)

	-- Cosmetic MODEL skin per kart (a full model swap, e.g. Kart5's premium skin is the Kart8 model).
	-- Missing = the kart's own model. Config: RS.Config.KartSkinConfig. Cosmetic only (stats unchanged).
	EquippedKartModelSkins = {} :: { [string]: string },
	OwnedKartModelSkins = {} :: { string },

	-- Cosmetics the player has actually LOOKED AT in the garage, as "<OwnedListKey>:<id>" entries
	-- (Scripts.CosmeticNew). The garage badges owned-minus-this, so a spray from a crate keeps its dot
	-- until it is clicked, across rejoins. Seeded rather than defaulted empty: a profile that predates
	-- this would otherwise read its whole wardrobe as new, hence the flag below.
	SeenCosmetics = {} :: { string },
	CosmeticsSeeded = false,

	-- Generic item inventory (see Config.ItemConfig): itemId -> quantity. Holds crates,
	-- consumables, materials, cosmetics, and the TOKENS a duplicate purchase mints (Config.TokenConfig).
	-- Equipped cosmetics use the Equipped* fields above.
	Inventory = {} :: { [string]: number },

	-- RENTED abilities: abilityId -> the unix time the rental ends (Gameplay.TempAbilityService, the
	-- only writer). Deliberately NOT in OwnedAbilities -- a rental must stay buyable, must not show up
	-- in ranked, and must not survive as ownership if the server that granted it dies.
	TempAbilities = {} :: { [string]: number },

	-- Staff role granted at runtime by the tag manager (see Config.RoleConfig). "" = none; the
	-- RoleConfig.Staff list is separate and always applies on top.
	Role = "",

	-- Self-applied "go incognito": suppresses the plate and the chat prefix without touching the rank.
	RoleHidden = false,

	-- Team id. "FFA" = free-for-all, "Red"/"Blue" for 2-team modes. Spawn
	-- stamps this onto the kart Model for client team-aware systems.
	TeamId = "FFA",

	-- Client preferences: the Settings panel's toggles/sliders/dropdowns AND the keybind overrides,
	-- flat as attributeName -> value (see SettingsService for the key rules). One map rather than a
	-- field per setting: the panel's row list is data (SettingsController.TABS) and every new row would
	-- otherwise need a schema change to survive a rejoin. Values are only ever strings/numbers/bools.
	Settings = {} :: { [string]: any },

	OwnedGamepasses = ownedGamepasses,
	PurchaseIdCache = purchaseIdCache,
	GiftHistory = giftHistory,
}
