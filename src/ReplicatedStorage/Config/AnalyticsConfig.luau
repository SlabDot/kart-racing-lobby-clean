--!strict
--@title: AnalyticsConfig
--[[@description:
	Every funnel, its ordered steps, and what a client is allowed to report. Step NUMBERS are the
	index into `steps` and exist only here -- call sites name a step, never a number, so the lobby
	place and the match place can never disagree about which step is which. See docs/analytics.md.
]]

export type Funnel = {
	kind: "onboarding" | "recurring",
	steps: { string },
}

local AnalyticsConfig = {}

AnalyticsConfig.Funnels = {
	-- One-time, LogOnboardingFunnelStepEvent (no session id). First minutes of a first session.
	Onboarding = {
		kind = "onboarding",
		steps = {
			"Joined",
			"ProfileLoaded",
			"LobbySpawn",
			"FirstQueuePad",
			"FirstMatchJoin",
			"FirstRaceFinish",
		},
	},

	-- The first race. Spans two places exactly like Match does when the tutorial gets its own reserved
	-- hub: Offered/Launched are logged in the lobby, everything from Arrived on is logged wherever the
	-- match actually runs. Dropping off between Launched and Arrived is a failed teleport; between
	-- Started and Finished is someone quitting mid-race.
	Tutorial = {
		kind = "recurring",
		steps = {
			"Offered",
			"Launched",
			"Arrived",
			"Started",
			"FirstLap",
			"AbilityUsed",
			"Finished",
		},
	},

	-- The core loop, and the only funnel that spans two places: steps 1-3 run in the lobby, 4-8 on
	-- the reserved match server. The session id rides on TeleportData so both halves join up.
	Match = {
		kind = "recurring",
		steps = {
			"QueuePad",
			"QueueFull",
			"TeleportIssued",
			"MatchArrived",
			"GridSelection",
			"RaceStart",
			"RaceFinish",
			"ResultsSeen",
		},
	},

	-- Robux and Volts both, separated by the `currency` field rather than by funnel, so the two are
	-- directly comparable.
	Purchase = {
		kind = "recurring",
		steps = {
			"ShopOpened",
			"ItemViewed",
			"PromptShown",
			"PaymentFinished",
			"ItemGranted",
		},
	},

	Garage = {
		kind = "recurring",
		steps = {
			"GarageOpened",
			"KartSelected",
			"SkinPreviewed",
			"PurchasePrompted",
			"Equipped",
		},
	},

	Crate = {
		kind = "recurring",
		steps = {
			"CrateObtained",
			"OpenPressed",
			"RewardShown",
		},
	},
} :: { [string]: Funnel }

-- Steps a CLIENT may report over the Telemetry remote: UI moments the server cannot observe.
-- Anything implying a purchase, a reward or a race result is logged from the server path only --
-- a client that could report those could inflate them. Server-side steps are rejected here even
-- if the funnel itself is client-reportable.
AnalyticsConfig.ClientSteps = {
	Purchase = { ShopOpened = true, ItemViewed = true },
	Garage = { KartSelected = true, SkinPreviewed = true },
}

-- Custom-field values are capped at 8000 unique COMBINATIONS across the whole experience, so a
-- field may only ever hold a small closed set. Never a userId, matchId, timestamp or score.
-- Roblox breaks charts down on Enum.AnalyticsCustomFieldKeys (CustomField01..03) only; anything
-- else still ships but is not chartable, so each funnel names at most three.
AnalyticsConfig.Fields = {
	Onboarding = { "device" },
	Match = { "device", "teamSize", "mapName" },
	Purchase = { "currency", "itemKind", "itemId" },
	Garage = { "kartId", "skinId", "currency" },
	Crate = { "crateId", "rarity" },
}

-- Guards the cardinality cap: a field value longer than this, or one that parses as a number the
-- caller forgot to bucket, is dropped with a warning rather than silently eating the budget.
AnalyticsConfig.MaxFieldLength = 32

-- Volts (the Coins field) flows. Named here so the dashboard's transaction-type breakdown has a
-- closed vocabulary instead of whatever string each call site happened to pass.
AnalyticsConfig.Flow = table.freeze({
	Source = "Source",
	Sink = "Sink",
})

AnalyticsConfig.Transaction = table.freeze({
	RacePayout = "RacePayout",
	FinishBonus = "FinishBonus",
	LevelUp = "LevelUp",
	KartLevelUp = "KartLevelUp",
	QuestReward = "QuestReward",
	VoltPickup = "VoltPickup",
	CodeReward = "CodeReward",
	LapReward = "LapReward",
	OvertimeReward = "OvertimeReward",
	AbilityHitReward = "AbilityHitReward",
	GamepassAward = "GamepassAward",
	ProductPurchase = "ProductPurchase",
	GamepassPurchase = "GamepassPurchase",
	ItemSold = "ItemSold",
	ItemUsed = "ItemUsed",
	CratePayout = "CratePayout",
	DuplicateRefund = "DuplicateRefund",
	ShopPurchase = "ShopPurchase",
	KartPurchase = "KartPurchase",
	SkinPurchase = "SkinPurchase",
	AbilityPurchase = "AbilityPurchase",
})

AnalyticsConfig.CURRENCY_SOFT = "Volts"
AnalyticsConfig.CURRENCY_HARD = "Robux"

-- Grants that move no currency (a crate drop, an admin grant, the item half of a purchase). They
-- can't be economy events -- LogEconomyEvent only speaks currency -- so they ride one custom event
-- with these two closed sets as its dimensions.
AnalyticsConfig.RewardKind = table.freeze({
	Kart = "kart",
	KartSkin = "kartSkin",
	KartModelSkin = "kartModelSkin",
	Ability = "ability",
	AbilitySkin = "abilitySkin",
	Item = "item",
})

AnalyticsConfig.RewardSource = table.freeze({
	Purchase = "purchase",
	Crate = "crate",
	Quest = "quest",
	Admin = "admin",
	Gift = "gift", -- handed over by another player, out of their own inventory
	Duel = "duel", -- a personal kart won off its owner in a 1v1 (KartWager)
	Innate = "innate", -- a dev's own personal kart, re-granted on every profile load
})

AnalyticsConfig.LevelScope = table.freeze({
	Account = "account",
	Kart = "kart",
})

-- Client -> server funnel-step reports per second. A shop tab flick is a couple of steps; anything
-- past this is a client with a loop in it.
AnalyticsConfig.ClientReportRate = 3

function AnalyticsConfig.stepNumber(funnelName: string, stepName: string): number?
	local funnel = AnalyticsConfig.Funnels[funnelName]
	if not funnel then
		return nil
	end
	return table.find(funnel.steps, stepName)
end

return AnalyticsConfig
