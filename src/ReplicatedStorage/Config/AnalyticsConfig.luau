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
			-- Account levels up to the ranked unlock (RankConfig.Unlock.MinLevel); a skipped level backfills truthfully.
			"Level2",
			"Level3",
			"Level4",
			"Level5",
		},
	},

	-- The first race. Spans two places exactly like Match does when the tutorial gets its own reserved
	-- hub: Offered/Launched are logged in the lobby, everything from Arrived on is logged wherever the
	-- match actually runs. Dropping off between Launched and Arrived is a failed teleport; between
	-- Started and Finished is someone quitting mid-race.
	-- The first race, in the order a player actually meets it. The gaps between steps are the whole
	-- point: Started -> Go is the countdown, Go -> FirstLap is whether they can drive at all,
	-- AbilityUsed -> Shielded is whether the ability lessons produced a player who ANSWERS rather than
	-- one who merely pressed a card once.
	-- EVERY STEP IS A GATE THEY CANNOT SKIP PAST, in the order they happen. That is a hard requirement,
	-- not a style: Roblox auto-completes earlier steps when a later one lands, so a step that is merely
	-- *possible* rather than *required* is marked done for everyone who gets past it. `AbilityUsed` and
	-- `Shielded` used to sit here and reported 100% for exactly that reason -- anyone who reached
	-- `Finished` backfilled them. Both are custom events now (TutorialAbilityUsed, TutorialShielded),
	-- where a player who never did it is honestly absent.
	Tutorial = {
		kind = "recurring",
		steps = {
			"Offered", -- a first-timer's profile was seen in the lobby
			"Launched", -- the match request was accepted
			-- The race has them: their coach attached, on whichever server is running it. A drop here is
			-- a launch that was refused or a teleport that never landed, and the two are told apart by
			-- the TutorialLaunchRefused event rather than by a step of their own.
			--
			-- `TeleportIssued` used to sit above this and reported 100.00% for every run: the tutorial
			-- does not travel (MatchmakingConfig.TutorialPlaceId is 0), so its match answers inside
			-- start() and the step fired in the same breath as `Launched`, with `Arrived` following it
			-- one call later. Three steps, one gate. Same trap as LobbyGuide's `Merchant` below.
			"Arrived", -- they are in the race (a drop here is a launch that never produced one)
			"Started", -- their kart exists and the coach attached
			"Countdown", -- their kart is parked on the grid (still behind the ability picker)
			"MapLoaded", -- the Loading phase reached them: the picker is behind them
			"Lights", -- the 3-2-1 started
			"Round1", -- round one's lights went green (was `Go`); a drop here means they never left the grid
			"FirstMove", -- the kart actually moved: the one step that catches "never found the gas"
			"FirstLap", -- they completed a lap
			-- Gates only because beginners plays every round (MatchModes.playAllRounds).
			"Round1Over", -- the round-one break reached them
			"Round2", -- round two's green light
			"Lesson2Cued", -- the shield card was put in front of them
			"Round2Over",
			"Round3",
			"Lesson3Cued", -- the bomb card was put in front of them
			-- MID-RACE, and the widest gap in the ladder before it existed: FirstLap to RaceEnded is
			-- roughly a minute of lessons, and every quit inside it read as one drop with no shape. A
			-- gate rather than a milestone -- the sequence walking off its last lesson, answered or
			-- timed out -- so it splits "quit during the lessons" from "quit after them".
			"LessonsDone",
			-- THE RESULTS SCREEN, split into its two halves, because between them is where first-timers
			-- were actually being lost and `Finished` could not see it: it reports when the match RELEASES
			-- them, which is the far side of a 16s screen (RoundConfig.PostRaceTime). Somebody who raced
			-- the whole way and quit on the podium never reached it, and read as a drop back at FirstLap
			-- -- "the race lost them" when the race had worked.
			"RaceEnded", -- PostRace began with them still in the match
			"ResultsShown", -- the win screen's buttons actually landed (~1.9s of reveal later)
			"Finished", -- the race let them go: they pressed one, or teardown returned them
		},
	},

	-- The lobby beats that follow the first race (Services/Round/Tutorial/LobbyGuideService).
	--
	-- ITS OWN FUNNEL, not four more Tutorial steps, and the reason is mechanical rather than editorial.
	-- A recurring step greater than 1 with no open session is silently dropped, and a session belongs
	-- to the server that opened it. Tutorial's opens on the hub at `Offered`; these beats run after a
	-- round trip through a reserved match server, so as Tutorial steps they would have logged nothing
	-- at all on the teleport path. Starting at step 1 here means the session opens on whichever lobby
	-- server the player is actually standing in.
	--
	-- The cost is that the race-to-lobby drop is a join across two funnels rather than one ladder.
	-- ONE STEP PER THING THE PLAYER DOES. `Merchant` and `Queue` -- the two arrows GOING UP -- were
	-- steps here and reported 100.00% for the whole of their life, because neither is a gate: the guide
	-- raises the merchant arrow in the same tick as `Returned`, and the queue arrow in the same tick as
	-- `Bought`, so they could never differ from the step before them by a single player. The same trap
	-- as Tutorial's `AbilityUsed` below, one level worse: those were things the player could skip, these
	-- were things the SERVER did. The guide's own beats are the only gates it has.
	LobbyGuide = {
		kind = "recurring",
		steps = {
			-- The race is over and they are standing in a lobby with a profile that finished it. This is
			-- the JOIN between the two funnels: Tutorial ends at Finished on the match server, this
			-- picks them up on the hub, and a drop between them is a player the race lost on the way
			-- home (a failed return teleport) rather than one who ignored the arrow.
			"Returned",
			"Bought", -- they bought Mini Mode: they now own something they chose
			"Queued", -- they queued; onboarding has handed off to the game loop
			"Opened", -- the second race paid a wheel and they opened it: a spray they now own
			"Wore", -- ...and put it on the kart. The reason to race a third time
			-- ...and came back OUT of the garage. A real gate, unlike the arrows going up: the spray goes
			-- on inside the garage, so nobody is here in the same tick as `Wore`, and a player who never
			-- finds the X stalls in a panel the last arrow cannot be drawn behind.
			"Left",
			"Raced", -- ...and took it out. Onboarding is over: they are in the loop by their own hand
		},
	},

	-- Getting IN. Every step is a thing that must happen before the player can do anything, so the
	-- drop-off between any two is a load they didn't wait out. Deliberately carries no fields: the one
	-- breakdown worth having here is device (a phone loads nothing like a PC), but device is reported
	-- BY the client and lands mid-boot, so at step 1 it is still "unknown" -- and breakdowns are
	-- computed from step 1 only. The device cut lives on the SessionEnd event instead, where it is
	-- always known. Leaving is NOT a step here; see Analytics.SessionEnd for why it can't be.
	Session = {
		kind = "recurring",
		steps = {
			"Joined", -- the connection landed; the server can see them
			"ProfileLoaded", -- their data came back (a drop here is a DataStore stall)
			"CharacterSpawned", -- they exist in the world
			"ScreenLifted", -- the boot overlay came down: controllers up, authored UI dressed
		},
	},

	-- The core loop, and the only funnel that spans two places: steps 1-3 run in the lobby, 4-8 on
	-- the reserved match server. The session id rides on TeleportData so both halves join up.
	Match = {
		kind = "recurring",
		steps = {
			-- Gates only, in the order they happen -- see "A step must be a gate" in docs/analytics.md.
			-- Things a player can reach the results screen WITHOUT doing are custom events instead:
			-- MatchFirstLap (you can sit still all race), MatchLoadoutLocked (selection can time out),
			-- MatchOvertime. Map VOTING is likewise not a step: a single-candidate ballot skips the
			-- phase entirely, so it would read as complete for those matches anyway.
			"QueuePad", -- standing on a pad; this is what OPENS the session
			"QueueFull", -- the queue committed to starting (roster full, or everyone pressed ready)
			"TeleportIssued", -- the party was sent
			"MatchArrived", -- they are on the match server
			"MapChosen", -- the ballot resolved (or was skipped for a single candidate)
			"GridSelection", -- the kart + ability picker opened
			"GridSpawned", -- karts are on the grid
			"MapLoaded", -- everyone's track finished streaming in
			"CountdownStart", -- lights running
			"RaceStart", -- the racing phase began
			"RaceFinish", -- the race ended with them still in it
			"ResultsSeen", -- the post-race phase reached them
			-- Past the finish, so nothing below backfills anything above: these are the CONTINUATION
			-- tail, and are honest precisely because they are last.
			"RematchOffered",
			"Requeued", -- they went again, by rematch or by re-entering the queue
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
	-- The moment the boot overlay is actually gone is only observable on the client. Safe to trust: a
	-- client that lies about it can only make its own loading look better or worse, and it implies no
	-- purchase, reward or race result.
	Session = { ScreenLifted = true },
	-- Same shape as ScreenLifted: whether a panel finished revealing is only knowable on the client, and
	-- a client that lies about it moves nothing but its own results-screen timing. `Finished` is NOT
	-- here -- that one implies a race result and stays server-only.
	Tutorial = { ResultsShown = true },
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
	LevelReward = "LevelReward",
	VoltPickup = "VoltPickup",
	CodeReward = "CodeReward",
	SocialReward = "SocialReward",
	LapReward = "LapReward",
	OvertimeReward = "OvertimeReward",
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
	AdminGrant = "AdminGrant",
	GuideTopUp = "GuideTopUp",
	RankReward = "RankReward",
	RankedWin = "RankedWin",
	RankedLoss = "RankedLoss",
	RankedForfeit = "RankedForfeit",
	SeasonReset = "SeasonReset",
})

-- Volts moved by staff or by the lobby guide's safety net. Real ledger flow, but nothing the player
-- did, so the earn/spend dailies must not count it -- and a quest payout is itself an earn, which
-- would let an earn quest finish itself and cascade into the next one.
AnalyticsConfig.UncreditedTransactions = table.freeze({
	[AnalyticsConfig.Transaction.QuestReward] = true,
	[AnalyticsConfig.Transaction.AdminGrant] = true,
	[AnalyticsConfig.Transaction.GuideTopUp] = true,
})

AnalyticsConfig.CURRENCY_SOFT = "Volts"
AnalyticsConfig.CURRENCY_HARD = "Robux"
-- The ranked ladder's trophies. A real balance that moves both ways -- a lost match is a Sink -- so
-- it earns a resource slot rather than riding a custom event: it is the one number that answers
-- "how much does a ranked player actually gain per match, and at which tier".
AnalyticsConfig.CURRENCY_RANK = "Trophies"

-- The Economy dashboard holds FIVE currencies-or-resources and all five are spoken for: Volts,
-- Robux and Trophies above, plus Karts and Abilities (CatalogKinds.Resource folds each item kind
-- into the one a player shops for). A sixth does not fail, it just never charts -- so a new one has
-- to displace a row here rather than join it.
AnalyticsConfig.RESOURCE_BUDGET = 5

-- Grants that move no CURRENCY (a crate drop, an admin grant, the item half of a purchase). They
-- ride one custom event with these two closed sets as its dimensions. The item itself is also an
-- economy event against its CatalogKinds.Resource -- LogEconomyEvent tracks resources, not only
-- currency -- so this event is the per-grant count and that one is the holdings.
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
	Code = "code", -- redeemed with /code
	Social = "social", -- the lobby TV's group reward
	Rank = "rank", -- a ranked tier reached for the first time
	Level = "level", -- an account level reached for the first time (LevelRewardConfig)
	Token = "token", -- a spare copy redeemed out of the inventory (Config/TokenConfig)
	Tutorial = "tutorial", -- handed over by onboarding (the guide's first spray)
})

-- Which SOURCE the non-currency half of a grant is, given the transaction its Volts half was logged
-- under. Grants.apply runs one table for a product, a wheel, a code and a quest alike, and every
-- caller already names its transaction -- without this the crate that dropped a skin and the shop
-- that sold one are the same row on the dashboard.
AnalyticsConfig.SourceOfTransaction = table.freeze({
	[AnalyticsConfig.Transaction.CratePayout] = AnalyticsConfig.RewardSource.Crate,
	[AnalyticsConfig.Transaction.QuestReward] = AnalyticsConfig.RewardSource.Quest,
	[AnalyticsConfig.Transaction.LevelReward] = AnalyticsConfig.RewardSource.Level,
	[AnalyticsConfig.Transaction.CodeReward] = AnalyticsConfig.RewardSource.Code,
	[AnalyticsConfig.Transaction.SocialReward] = AnalyticsConfig.RewardSource.Social,
	[AnalyticsConfig.Transaction.AdminGrant] = AnalyticsConfig.RewardSource.Admin,
	[AnalyticsConfig.Transaction.RankReward] = AnalyticsConfig.RewardSource.Rank,
})

AnalyticsConfig.LevelScope = table.freeze({
	Account = "account",
	Kart = "kart",
})

-- How far a leaving player got, as the SessionEnd dimension. While the boot is still running the value
-- is the furthest Session step they reached -- the step names above, plus this one for a player gone
-- before the funnel opened at all.
AnalyticsConfig.SESSION_STAGE_NONE = "Connecting"

-- ...and what that dimension carries once the boot ladder is exhausted. Every player past the last
-- Session step reports it forever, so a quit on the win screen and a quit in the lobby used to read
-- identically -- which is the half of the drop-off nobody could see. From there on the value is WHERE
-- they were standing instead, so the one dimension answers "how far did they get" before the boot is
-- done and "what were they looking at" after it, with no value meaning both.
--
-- Race phases are prefixed rather than reported bare: `Loading` is a map load mid-match and means
-- nothing like the boot's own load, and two steps of one dimension may not share a name.
AnalyticsConfig.LEAVE_PLACE_UNKNOWN = "Unknown"

-- The same value as a sentence, for the WatchDog leave line. A dashboard dimension has to be a stable
-- closed-set token; a log line read by a person wants prose, and `left after 2m10s in Race:PostRace`
-- is neither. Derived FROM the value rather than decided alongside it, so the console and the
-- dashboard still cannot come to different conclusions about one departure.
--
-- Each label carries its OWN preposition: "in the lobby" and "on the win screen" are both right and a
-- single one in the format string makes one of them wrong.
local LEAVE_PLACE_LABEL: { [string]: string } = {
	Lobby = "in the lobby",
	Queue = "in the queue",
	Garage = "in the garage",
	Training = "in training",
	Spectate = "while spectating",
	["Race:Voting"] = "on the map vote",
	["Race:Selection"] = "on the kart picker",
	["Race:Loading"] = "while the map loaded",
	["Race:Countdown"] = "on the countdown",
	["Race:Racing"] = "mid-race",
	["Race:PostRace"] = "on the win screen",
	["Race:Intermission"] = "in the intermission",
}

function AnalyticsConfig.leavePlaceLabel(place: string): string
	return LEAVE_PLACE_LABEL[place] or `in {place}`
end

function AnalyticsConfig.leavePlace(zone: string?, phase: string?): string
	if typeof(zone) ~= "string" or zone == "" then
		return AnalyticsConfig.LEAVE_PLACE_UNKNOWN
	end
	if zone == "Match" and typeof(phase) == "string" and phase ~= "" then
		return `Race:{phase}`
	end
	return zone
end

-- Buckets a per-session count into a closed set. A raw count is a dimension with no ceiling, and the
-- 8000-unique-combination budget is experience-wide -- one unbucketed integer crossed with two other
-- fields eats it. The low numbers are exact because that is where the interesting answer is: nobody
-- needs 7 told apart from 8, everybody needs 0 told apart from 1.
function AnalyticsConfig.countBucket(n: number): string
	if n <= 2 then
		return tostring(math.max(0, math.floor(n)))
	elseif n <= 5 then
		return "3-5"
	elseif n <= 10 then
		return "6-10"
	end
	return "11+"
end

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
