--!strict
--@title: MatchmakingConfig
--[[@description:
	Where a formed party's match runs, and when a queue stops waiting for humans.

	TWO DESTINATIONS, one switch — MatchesTravel:
	  • ON (the default) — MatchLaunch reserves a server and teleports the party to it with the whole
	    plan in TeleportData (teams, mode, and the AI fill). MatchHost picks that up on the far side
	    and runs the same MatchManager match there. One match per server. Which place it reserves is
	    MatchTargetPlaceId(): THIS one unless MatchPlaceId names another.
	  • OFF — every match runs IN-LOBBY on a MatchManager arena slot. No teleport, instant start, all
	    matches share this server's CPU.

	A reserved instance of this place is already a match server (PrivateServerId set, no owner), it has
	the same lobby geometry the post-race return spawns players into, and the trip home is a teleport
	back to a public server of the same place — no second place to keep in sync. That is why nothing
	here needs a place id pasted into it. A SEPARATE match place needs MatchPlaceId, LobbyPlaceId and
	its own copy of the lobby build.

	Travelling is also what makes the CROSS-SERVER queue work at all (GlobalQueue): two people in
	different lobby servers can only meet somewhere neither of them is, so with this off matchmaking
	is back to the people standing in your own server, filled out with bots.

	READ IT THROUGH MatchTargetPlaceId(), never off MatchPlaceId: the id alone says which place, never
	whether. Studio can never reserve a server, so a Studio session always runs matches in-lobby
	whatever this says. Test the reserved flow on a published place.
]]

local MatchmakingConfig = {
	-- MATCHES TRAVEL, and it is ON. This is the switch the header's "set MatchPlaceId to this place's
	-- own id" advice was really asking for, without anyone having to paste an id: with MatchPlaceId
	-- left at 0 a match reserves an instance of THIS place, which is already a match server (same
	-- build, same lobby geometry to return into, nothing to keep in sync).
	--
	-- It is also what makes the CROSS-SERVER queue (GlobalQueue) do anything: two people in different
	-- lobby servers can only meet on a server neither of them is on, so a queue with nowhere to send a
	-- formed match stays local and fills with bots instead. Turn this off and matchmaking goes back to
	-- "the people standing in your own server".
	--
	-- Studio can never reserve a server, so a Studio session still runs every match in-lobby.
	MatchesTravel = true,

	-- WHICH place that is. 0 = this one, which is the recommendation; an id sends matches to a separate
	-- match place, which then needs LobbyPlaceId set and its own copy of the lobby build. Read through
	-- MatchTargetPlaceId() below, never directly — on its own this value cannot tell you whether
	-- anything travels.
	MatchPlaceId = 0,

	-- RANKED TRAVELS, and it is ON. A ladder race reserves its own server -- and that is also what
	-- puts ranked on the CROSS-SERVER queue, which is the reason it is on: while this was false the
	-- ranked queue only ever saw your own lobby server, so two players queueing 1v1 from different
	-- servers each waited out RankConfig.BotFill and raced a bot instead of each other.
	RankedTravels = true,

	-- Which place ranked reserves once RankedTravels is on. By default one of THIS place: same build,
	-- same lobby geometry to return into, no second place to keep in sync. Independent of MatchPlaceId
	-- above, so casual can stay in-lobby while ranked travels. 0 = this place; an id sends it elsewhere.
	-- Studio cannot reserve anything either way, so a Studio ranked match always runs in-lobby.
	RankedPlaceId = 0,

	-- Where a match server sends players when it is done -- which today is only the exceptions: a
	-- tutorial, or a host that could not run its match. An ordinary party KEEPS the server it raced on
	-- as its own lobby (MatchService:HostedMatchPending). 0 = back to MatchPlaceId's own place, which is
	-- right for the recommended same-place setup. Set it only when the match place is a DIFFERENT place
	-- from the lobby.
	LobbyPlaceId = 0,

	-- THE TUTORIAL PLACE, and it is OFF. A second place in this universe running the same build, whose
	-- only job is first races: TutorialService would reserve a server of THIS id instead of
	-- MatchPlaceId, and a first-timer's tutorial would never share an instance with people who
	-- already know how to play.
	--
	-- 0 because a first race that leaves is a first race nobody in this server can watch. A new player
	-- teleported to a private hub is invisible from the lobby for the whole of their first race —
	-- there is no spectating them, no seeing the moment they quit, and no being in the room when the
	-- thing you are tuning goes wrong. With MatchPlaceId also 0 the tutorial runs as an in-lobby
	-- arena, layer-scoped like every other match, and stays where it can be watched.
	--
	-- The place still exists; put 86810949236587 back to arm it. IsTutorialPlace() and TutorialSkip
	-- below are dead while this is 0 and are what that place needs when it is not.
	TutorialPlaceId = 0,

	-- WHAT A TUTORIAL PLACE DOES NOT LOAD. A tutorial server exists to run one first race and send the
	-- player home, so it never grows a lobby: no shelves, no pads, no training area, no NPCs. The
	-- modules below are skipped there exactly like MatchOnly is skipped on a lobby server -- still
	-- require()-able, they simply get no Init/Start -- which is also what stops CodeService reading a
	-- `codes` experience config that place has no use for.
	--
	-- BY MODULE NAME, matched anywhere in the tree. Anything a RACE touches must stay off this list:
	-- the tutorial runs the same round loop as every other match (VoltDropService, QuestService,
	-- TrainingService and DummyRider are all reached from inside one, which is why they are absent).
	--
	-- InteractiblePropService is absent for the same reason and it is easy to misread as training-only:
	-- the box/barrel/cone/wheel knock props are tagged inside RACE MAPS too, cloned per arena, so the
	-- first race needs it (and ExplosiveBarrelController, which plays the boom). The BounceBall balls
	-- really are training-area furniture, found by name in the lobby Workspace, so those stay skipped.
	TutorialSkip = {
		Services = {
			"CodeService",
			"ShopService",
			"HourlyShopService",
			"StockShopService",
			"KartStockService",
			"KartStandService",
			"SocialRewardService",
			"AbilityShopDisplay",
			"LobbyNpcIdle",
			"GarageStreaming",
			"DuelService",
			"DuoService",
			"TrainingDummyService",
			"TrainingVolts",
			"TrainingDisplay",
			"BounceBallService",
			"FootballService",
			"FootballBall",
			"FootballDisplay",
		},
		Controllers = {
			"ShopController",
			"ShopAudio",
			"ShopBundles",
			"ShopCodes",
			"ShopHourly",
			"ShopWheels",
			"StockShopController",
			"ExclusiveShopController",
			"ChancesController",
			"QuestsController",
			"TasksPanelController",
			"GiftPickerController",
			"InviteFriendsController",
			"AbilityShopDisplay",
			"WheelStands",
			"KartStandDisplay",
			"LikeRewardsBoard",
			"LobbyNpcLook",
			"LobbyTrackAnimator",
			"SpotlightWatcher",
			"LeaderboardTabsController",
			"JumpPadController",
			"TrainingDummyRider",
			"BounceBallController",
			"FootballBallView",
			"TrainingButtonController",
			"AbilitySwitchPanel",
		},

		-- AUTHORED SCREENS, by ScreenGui name. Skipping a controller stops the BEHAVIOUR but leaves the
		-- art: the lobby chrome is authored in StarterGui (docs/ui-system.md), so a tutorial server
		-- still copied the hotbar, the garage and the leaderboards into PlayerGui and showed whatever
		-- Enabled Studio saved. UI.init retires these instead -- forced off, and held off against the
		-- late StarterGui copy, a respawn re-copy and enableContainers.
		--
		-- ModalBackgrounds is deliberately absent: it is the scrim every modal dims behind, shared with
		-- screens that DO run here.
		Screens = {
			"LobbyUI",
			"KartsGarage",
			"Leaderboard",
			"LeaderboardDisplay",
			"LikeRewards",
		},
	},

	-- BOT FILL. Once the longest-waiting group in a queue has waited this many seconds the match starts
	-- with AI racers in the empty slots, counted from when that group JOINED. Nobody stares at a
	-- spinner for longer than this.
	--
	-- 0 = the Play-menu queue never launches against bots and simply waits for humans.
	--
	-- MENU QUEUE ONLY. The pad stations count their own wait off PadBotFillSeconds below.
	BotFillSeconds = 20,

	-- PER-MODE overrides of that wait, by mode id -- the menu queue's twin of PadWaitSeconds below.
	-- A twelve-seat grid cannot gather in the same half minute a 1v1 does, so ffa holds the queue open
	-- long enough for a lobby to walk over. Read through MenuWaitFor, never directly.
	ModeBotFillSeconds = {
		ffa = 60,
	},

	-- LAUNCH EARLY, by mode id: once this many HUMANS are queued the match forms immediately with bots
	-- in the seats still empty, rather than sitting out the rest of the wait for a full grid that a
	-- lobby this size is never going to produce. Absent = a mode only launches early when it is full.
	-- Capped at the mode's own seat count by EarlyLaunchFor.
	-- Roughly two thirds of the grid, per mode: a 3v3 that has gathered four races those four with two
	-- bots behind them rather than holding the queue open for a sixth this population does not have.
	--
	-- RANKED IS IN TOO, on the same fraction. A ladder queue that never fills is worth less to the
	-- ladder than a short grid: the humans present still race each other for rating, the AI only
	-- dresses the seats nobody was going to take. ranked1v1 has no entry because two thirds of two
	-- seats IS the full grid -- an early launch there would be one human against a bot, which is the
	-- one ranked match that would actually be worthless.
	EarlyLaunchHumans = {
		["1v1v1"] = 2,
		["2v2"] = 3,
		["2v2v2"] = 4,
		["3v3"] = 4,
		["4v4"] = 5,
		["5v5"] = 6,
		ffa = 8,
		ranked2v2 = 3,
		ranked3v3 = 4,
	},

	-- HOW MANY bots a fill may add, per human in the match. This is a CEILING, never a target: it can
	-- only shrink a grid the mode already defines. At 1 a grid is never more than half AI, which is
	-- what makes the SMALL FORMATS reachable: two players who queued 3v3 and found nobody else race a
	-- real 2v2 (two humans, two bots) instead of a 3v3 that is four fifths robots. Four of them get
	-- the authored 3v3, because four humans can carry two bots.
	--
	-- It was 10, which is high enough that it never bound at all -- every mode formed at its authored
	-- size however few people turned up, so a lone queuer's 5v5 was nine bots and a lap around an
	-- empty-feeling grid. It sat there because at 1 a SOLO queuer drops to a 1v1 against one bot, and
	-- two karts is exactly the count `Match.abandoned` calls a dead race: every respawn destroys a kart
	-- model for a beat (a death, a fall, /unstuck, a Selection kart swap) and the race used to call
	-- itself off on whichever poll landed in the dip. `abandonedForReal` now holds a 6s grace over that,
	-- so a thin grid survives the blink and the cap can do its job.
	--
	-- Shrinking keeps the mode's number of SIDES wherever the seat count allows it and only then drops
	-- one (BotFill.shape). The mode id, its rewards and its race clock are unchanged: the player
	-- queued for that mode and it is still that mode, with a smaller grid.
	--
	-- Fractional is fine (0.5 = one bot per two humans). math.huge = every empty seat filled, whatever
	-- the human count. 0 = never launch with bots at all, same as BotFillSeconds = 0.
	--
	-- The TUTORIAL is exempt: its one-human-three-bots grid is a scripted lesson, built by
	-- TutorialConfig.BotTeamIds and launched without going through a queue.
	MaxBotsPerHuman = 1,

	-- SKILL BANDING: who a queue is willing to seat together. Ranked bands on the ladder TIER
	-- (RankConfig.Tiers, 1..14); everything else on account level in LevelsPerStep-sized steps. A party
	-- is rated by its BEST member, so it cannot walk a smurf into a lower bracket.
	--
	-- The band WIDENS with the wait and then drops entirely, because a band a small population cannot
	-- fill is a queue that never launches. Both queues read this -- the local one (MatchmakingService)
	-- and the cross-server one (GlobalQueue), where the rating rides on the entry.
	Skill = {
		Enabled = true,
		-- Rating steps apart two groups may be the moment they queue. 1 = the tier either side.
		StartWidth = 1,
		-- Seconds of waiting that buy one more step of give.
		WidenEvery = 15,
		-- When the band gives up and the oldest group races whoever is there, at any rating.
		--
		-- A CEILING, not a schedule: the band opens at this OR OpenLead seconds before that queue's own
		-- bot fill, whichever comes first (SkillBand.openFor). Opening after the fill would mean it never
		-- opened at all -- the bots would have taken the players first, and an off-band human is a better
		-- race than an AI grid. So this binds only where the fill is switched off (humans-only), and every
		-- other queue opens off its own wait: 20s casual, 45..90s up the ranked ladder (RankConfig.BotFill).
		OpenAfter = 120,
		-- How long the band stays open before the bots arrive. The whole point of widening is to find an
		-- off-band human rather than an AI grid, and it needs a beat in which to actually do it.
		OpenLead = 10,
		-- How many account levels make one step outside ranked.
		LevelsPerStep = 5,
	},

	-- THE PAD STATIONS' own bot fill (LobbyQueueService), kept as a separate number so the two waits
	-- can be tuned against each other. This is the station's wait in SECONDS: when it runs out the
	-- empty seats become AI racers rather than launching a smaller format. 0 = the pads launch
	-- human-only. Either way a station needs two occupied pads — a real opponent — before its timer
	-- counts at all: nobody watches a countdown to a lobby of AI.
	PadBotFillSeconds = 15,

	-- PER-MODE overrides of that wait, by mode id. A 1v1 station has one empty seat to dress and a 5v5
	-- has nine, so one number cannot be right for both: the small formats start fast, the big ones stay
	-- open long enough for the rest of the lobby to walk over. Anything absent falls back to the number
	-- above.
	PadWaitSeconds = {
		["1v1"] = 12,
		["2v2"] = 20,
		["3v3"] = 25,
		["5v5"] = 35,
	},

	-- ONBOARDING. A player's first few trips through the Play menu skip the wait entirely: the match
	-- forms the moment they press it, with AI racers in every other seat.
	--
	-- WHY. The first thirty seconds of a queue is the worst thing a new player can be shown — an empty
	-- server reads as a dead game, and it reads that way before they have driven a metre. The field
	-- they get instead is drawn around them (BotConfig.Skill), so it is a race rather than a demo.
	--
	-- Counted per profile as MatchmadeRaces (the Play menu queue only — pad races and the tutorial
	-- don't spend the window), and it applies only when EVERY member of a queuing party is inside it:
	-- a newcomer who pressed Play with a friend already has the human this exists to replace.
	OnboardingMatches = 2,
	-- What an onboarding group waits for real humans first. 0 started the race in the same breath as
	-- the press, which put a player who had just bought an ability on a grid before they had let go of
	-- the button. A few seconds is not a queue -- it is the beat that makes pressing Play feel like
	-- asking for something -- and on a busy server it is also long enough to pair two newcomers with
	-- each other before either one gets the AI grid.
	OnboardingBotFillSeconds = 6,
	-- The channel an onboarding queue is forced onto whichever tile was pressed, and whether the match
	-- it forms is allowed to stay in this server.
	--
	-- RUNS HERE, and that is the point: an onboarding match is bots by definition, so the reserved
	-- server it used to take meant a brand-new player was teleported out and back for each of their
	-- first races, one loading screen after another, having just been teleported home from the
	-- tutorial. They race on an arena in this server instead -- where the lobby can see them.
	OnboardingChannel = "global",
	OnboardingRunsHere = true,

	-- WHERE A MATCH RUNS. A match leaves this server only when it has a reason to: it formed ACROSS
	-- servers (GlobalQueue claimed it), AI filled its seats, or it is ranked. Everything else -- the
	-- pads, the "lobby" channel, and a Play-menu match that paired humans who were already here --
	-- races on an arena in this server, where the lobby can watch it. See MatchmakingService's
	-- `runHere` and MatchLaunch.destination; the old BotFillRunsHere knob is gone.

	-- MATCH SERVER (MatchHost). How long it holds the grid for players still teleporting in before
	-- racing with whoever made it, and how long it stays idle after a match ends before sending
	-- everyone home. The idle window is what lets a REMATCH relaunch on the same server instead of
	-- bouncing the party through the lobby and back.
	ArrivalTimeout = 25,
	IdleReturnSeconds = 20,
}

-- Kept as the gate on the MatchOnly modules (ServerInit / ClientInit skip their Init/Start, and
-- MatchService:ShouldRunRaceLoop). False while MatchPlaceId is 0 — see above.
--
-- The TUTORIAL place counts: it hosts a real match (the `beginners` race) and needs the same round
-- loop and the same MatchOnly services. Its difference is what may be LAUNCHED there, not how a match
-- runs once it is — see IsTutorialPlace.
function MatchmakingConfig.IsMatchPlace(): boolean
	local id = game.PlaceId
	if MatchmakingConfig.MatchPlaceId ~= 0 and id == MatchmakingConfig.MatchPlaceId then
		return true
	end
	return MatchmakingConfig.TutorialPlaceId ~= 0 and id == MatchmakingConfig.TutorialPlaceId
end

-- Can a RESERVED instance of this place host a match? Wider than IsMatchPlace, and deliberately kept
-- apart from it: ranked reserves a server of this place while MatchPlaceId is still 0, so the reserved
-- instance must run the round loop -- but the PUBLIC servers of the same place are still the lobby.
-- IsMatchPlace answers "this whole place is match servers", which is what AfkService and the in-lobby
-- match HUD read; answering it yes here would take the AFK handling off the hub.
function MatchmakingConfig.HostsReservedMatches(): boolean
	return MatchmakingConfig.IsMatchPlace()
		or MatchmakingConfig.MatchTargetPlaceId() == game.PlaceId
		or MatchmakingConfig.RankedTargetPlaceId() == game.PlaceId
end

-- TEAM TEST IS NOT RunService:IsStudio(). Its server DataModel reports false, so every IsStudio()
-- guard in the game silently stops guarding -- while the clients are still Studio clients and Roblox
-- still refuses every teleport. A live server always carries a JobId; nothing launched from Studio does.
function MatchmakingConfig.IsStudioSession(): boolean
	return game:GetService("RunService"):IsStudio() or game.JobId == ""
end

-- CAN A MATCH RUN ON THIS SERVER? A hub is not "the place matches never happen" -- it is where every
-- match that does not travel runs, and ranked does not travel today. The MatchOnly strip in ServerInit
-- keys off this rather than off IsMatchServer: a hub that stripped MapService still built an arena and
-- a grid, but MapService:Init is what creates workspace.CurrentMap, so the map had nowhere to load and
-- the round opened on the bare road.
function MatchmakingConfig.RunsLocalMatches(): boolean
	if MatchmakingConfig.IsStudioSession() or workspace:GetAttribute("Kart_ForceHub") == true then
		return true -- nothing here can be reserved, so every match is in-lobby
	end
	return MatchmakingConfig.MatchTargetPlaceId() == 0 or MatchmakingConfig.RankedTargetPlaceId() == 0
end

-- IS THIS SERVER HOSTING ONE MATCH? The question almost everything actually means when it reaches
-- for IsMatchPlace, and the two are NOT the same once MatchPlaceId is this place's own id — which is
-- the recommended setting, and which makes IsMatchPlace true on the public lobby servers too. A
-- reserved instance is the one with a PrivateServerId and no owner; everything else is the hub.
--
-- Shared rather than server-only because the client has to ask it as well — but a client cannot read
-- `PrivateServerId` at all: Roblox refuses it ("cannot be checked on the client"). It reads the answer
-- ServerInit stamped onto Workspace instead, which arrives with the initial snapshot.
function MatchmakingConfig.IsMatchServer(): boolean
	if not MatchmakingConfig.HostsReservedMatches() then
		return false
	end
	-- TEAM TEST. Measured: it sets PrivateServerId with owner 0, reports IsStudio false, a real JobId
	-- and a real PlaceVersion -- every field a reserved match server has, so nothing below can tell
	-- them apart and the whole session comes up as a match server with no lobby. Set this on Workspace
	-- to test the lobby in Team Test. UNCONDITIONAL, and loud in ServerInit, because the thing it has
	-- to override is indistinguishable from the real one: clear it before publishing.
	if workspace:GetAttribute("Kart_ForceHub") == true then
		return false
	end
	if MatchmakingConfig.IsStudioSession() then
		-- Studio can never be reserved, so it is the hub — unless it is pretending, which is the only
		-- way to walk through what a party arrives into on a match server (/matchserver, mirroring
		-- Kart_ForceMatchServer's tutorial twin). Workspace because the CLIENT has to read the same
		-- answer and `PrivateServerId` is empty there.
		return workspace:GetAttribute("Kart_ForceMatchServer") == true
	end
	if game:GetService("RunService"):IsClient() then
		return workspace:GetAttribute("RaceServer") == true
	end
	return game.PrivateServerId ~= "" and game.PrivateServerOwnerId == 0
end

-- IS THIS A SERVER A PLAYER BOUGHT? Not the same question as IsMatchServer: both are reserved
-- instances, but a private server has an OWNER and never hosts the matchmaker's parties. Nothing here
-- is a match rule -- it gates the toys a private server is allowed to hand everybody (free cam).
--
-- Client branch for the same reason IsMatchServer has one: `PrivateServerOwnerId` reads 0 on a client,
-- so it reads the answer ServerInit stamped onto Workspace. Studio can never be bought, so
-- `Kart_ForcePrivateServer` is the only way to walk through what an owner's guests get.
function MatchmakingConfig.IsPrivateServer(): boolean
	if workspace:GetAttribute("Kart_ForcePrivateServer") == true then
		return true
	end
	if game:GetService("RunService"):IsClient() then
		return workspace:GetAttribute("PrivateServer") == true
	end
	return game.PrivateServerOwnerId ~= 0
end

-- TUTORIAL ONLY. True on the dedicated tutorial place. Ordinary matchmaking must refuse to run here:
-- the whole point of a separate place is that a first race is never sharing a server with people who
-- already know how to play.
function MatchmakingConfig.IsTutorialPlace(): boolean
	return MatchmakingConfig.TutorialPlaceId ~= 0 and game.PlaceId == MatchmakingConfig.TutorialPlaceId
end

-- Where an ordinary match's reserved server is taken from. 0 = nowhere: run it on an arena in this
-- server. Mirrors RankedTargetPlaceId, and every caller must go through one of the two rather than
-- reading MatchPlaceId: the id alone says WHICH place, never WHETHER.
function MatchmakingConfig.MatchTargetPlaceId(): number
	if not MatchmakingConfig.MatchesTravel then
		return 0
	end
	if MatchmakingConfig.MatchPlaceId ~= 0 then
		return MatchmakingConfig.MatchPlaceId
	end
	return game.PlaceId
end

-- Where a tutorial's reserved server is taken from. 0 -- run it in-lobby -- unless a tutorial place
-- is named above, and it does NOT fall through to the ordinary match place: a first race that
-- teleports is a first race nobody in this server can watch, and it would start doing that the
-- moment casual matches began to travel rather than because anyone decided the tutorial should.
function MatchmakingConfig.TutorialTargetPlaceId(): number
	return MatchmakingConfig.TutorialPlaceId
end

-- Name set for one part of TutorialSkip, for the boot scripts and UI.init to test against.
function MatchmakingConfig.tutorialSkipSet(kind: "Services" | "Controllers" | "Screens"): { [string]: boolean }
	local set = {}
	for _, name in MatchmakingConfig.TutorialSkip[kind] do
		set[name] = true
	end
	return set
end

-- The menu queue's bot-fill wait for one mode, in seconds. Negative means humans only.
function MatchmakingConfig.MenuWaitFor(modeId: string?): number
	local wait = (modeId and MatchmakingConfig.ModeBotFillSeconds[modeId]) or MatchmakingConfig.BotFillSeconds
	return if wait > 0 then wait else -1
end

-- How many humans launch this mode early, with bots in the rest of the grid. 0 = only a full grid
-- launches before the wait runs out.
function MatchmakingConfig.EarlyLaunchFor(modeId: string, seats: number): number
	local n = MatchmakingConfig.EarlyLaunchHumans[modeId]
	if not n or n <= 0 then
		return 0
	end
	return math.min(n, seats)
end

-- The pad station's bot-fill wait for one mode, in seconds. 0 means the pads launch human-only.
function MatchmakingConfig.PadWaitFor(modeId: string?): number
	local base = MatchmakingConfig.PadBotFillSeconds
	if base <= 0 then
		return 0
	end
	local override = modeId and MatchmakingConfig.PadWaitSeconds[modeId]
	return if override then override else base
end

-- Where a ranked match's reserved server is taken from. 0 = nowhere: run it in this server.
function MatchmakingConfig.RankedTargetPlaceId(): number
	if not MatchmakingConfig.RankedTravels then
		return 0 -- 0 is what every caller already reads as "run it here"
	end
	if MatchmakingConfig.RankedPlaceId ~= 0 then
		return MatchmakingConfig.RankedPlaceId
	end
	return game.PlaceId
end

-- The place a finished match server returns players to.
function MatchmakingConfig.HomePlaceId(): number
	if MatchmakingConfig.LobbyPlaceId ~= 0 then
		return MatchmakingConfig.LobbyPlaceId
	end
	return game.PlaceId
end

return MatchmakingConfig
