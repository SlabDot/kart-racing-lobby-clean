--!strict
--@title: MatchmakingConfig
--[[@description:
	Where a formed party's match runs, and when a queue stops waiting for humans.

	TWO DESTINATIONS, one switch:
	  • MatchPlaceId = 0 (default) — every match runs IN-LOBBY on a MatchManager arena slot. No
	    teleport, instant start, all matches share this server's CPU. This is what ships.
	  • MatchPlaceId ~= 0 — MatchLaunch reserves a server of that place and teleports the party to
	    it with the whole plan in TeleportData (teams, mode, and the AI fill). MatchHost picks that
	    up on the far side and runs the same MatchManager match there. One match per server.

	SET MatchPlaceId TO **THIS PLACE'S OWN ID** unless you have a real reason not to. A reserved
	instance of the same place is already a match server (PrivateServerId set, no owner), it has the
	same lobby geometry the post-race return spawns players into, and the trip home is a teleport
	back to a public server of the same place — no second place to keep in sync. A separate match
	place needs LobbyPlaceId set below and its own copy of the lobby build.

	Studio can never reserve a server, so a Studio session always runs matches in-lobby whatever this
	says. Test the reserved flow on a published place.
]]

local MatchmakingConfig = {
	-- 0 = in-lobby arenas (see above). Set to this place's id to arm reserved match servers.
	MatchPlaceId = 0,

	-- Where a match server sends players when it is done. 0 = back to MatchPlaceId's own place,
	-- which is right for the recommended same-place setup. Set it only when the match place is a
	-- DIFFERENT place from the lobby.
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
			"GoldenWheelDisplay",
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
	BotFillSeconds = 30,

	-- HOW MANY bots a fill may add, per human in the match. This is a CEILING, never a target: it can
	-- only shrink a grid the mode already defines, so at 10 every mode up to 5v5 (nine empty seats for
	-- a lone queuer) forms at its authored size and this stops binding at all.
	--
	-- It was 1, which shrank a solo queuer's 5v5 to a 1v1 -- and two karts is also exactly the count
	-- `Match.abandoned` calls a dead race. Every respawn destroys a kart model for a beat (a death, a
	-- fall, /unstuck, a Selection kart swap), so that grid had no slack: one blink and the race called
	-- itself off mid-way. The abort now has to see it twice, but a grid this thin is worth avoiding on
	-- its own -- a 1v1 against one bot is not the mode anybody queued for.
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
	MaxBotsPerHuman = 10,

	-- THE PAD STATIONS' own bot fill (LobbyQueueService), kept as a separate number so the two waits
	-- can be tuned against each other. This is the station's wait in SECONDS: when it runs out the
	-- empty seats become AI racers rather than launching a smaller format. 0 = the pads launch
	-- human-only. Either way a station needs two occupied pads — a real opponent — before its timer
	-- counts at all: nobody watches a countdown to a lobby of AI.
	PadBotFillSeconds = 20,

	-- PER-MODE overrides of that wait, by mode id. A 1v1 station has one empty seat to dress and a 5v5
	-- has nine, so one number cannot be right for both: the small formats start fast, the big ones stay
	-- open long enough for the rest of the lobby to walk over. Anything absent falls back to the number
	-- above.
	PadWaitSeconds = {
		["1v1"] = 15,
		["2v2"] = 30,
		["3v3"] = 30,
		["5v5"] = 45,
	},

	-- A pad station whose timer ran out and dressed the empty seats with AI reserves its own server
	-- instead of racing on an arena here. A station that FILLED with humans is untouched — racing in
	-- this server with the people stood next to you is the whole point of walking up to a pad.
	--
	-- Listed modes stay here either way: a bot-filled 1v1 is two karts, never worth a server of its own.
	-- Falls back to an in-lobby arena on its own when MatchPlaceId is 0 or in Studio.
	PadBotMatchesGoPrivate = true,
	PadPrivateExemptModes = { "1v1" },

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
	-- What an onboarding group waits for real humans first. 0 = start now. Raise it to give a busy
	-- server a chance to pair two newcomers with each other before either one gets the AI grid.
	OnboardingBotFillSeconds = 0,
	-- The channel an onboarding queue is forced onto whichever tile was pressed, and whether the match
	-- it forms is allowed to stay in this server. "global" + false = the same trip a normal global
	-- match takes: its own reserved server, the party alone on it (see MatchLaunch). Falls back to an
	-- in-lobby arena on its own when MatchPlaceId is 0 or in Studio, so this is safe to leave armed.
	OnboardingChannel = "global",
	OnboardingRunsHere = false,

	-- WHERE A MATCH RUNS is decided by the front-end, not by whether bots filled it: the queue pads
	-- always race on an arena in this server, the Play menu always reserves one (its "lobby" channel
	-- is the player asking to stay). Bot fill travels either way — MatchHost rebuilds the same grid on
	-- the far side. The old BotFillRunsHere knob kept queued bot matches here and is gone with it.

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

-- TUTORIAL ONLY. True on the dedicated tutorial place. Ordinary matchmaking must refuse to run here:
-- the whole point of a separate place is that a first race is never sharing a server with people who
-- already know how to play.
function MatchmakingConfig.IsTutorialPlace(): boolean
	return MatchmakingConfig.TutorialPlaceId ~= 0 and game.PlaceId == MatchmakingConfig.TutorialPlaceId
end

-- Where a tutorial's reserved server is taken from. Falls back to the ordinary match place (and then
-- to in-lobby) when no tutorial place is configured, so this is safe to leave at 0.
function MatchmakingConfig.TutorialTargetPlaceId(): number
	if MatchmakingConfig.TutorialPlaceId ~= 0 then
		return MatchmakingConfig.TutorialPlaceId
	end
	return MatchmakingConfig.MatchPlaceId
end

-- Name set for one part of TutorialSkip, for the boot scripts and UI.init to test against.
function MatchmakingConfig.tutorialSkipSet(kind: "Services" | "Controllers" | "Screens"): { [string]: boolean }
	local set = {}
	for _, name in MatchmakingConfig.TutorialSkip[kind] do
		set[name] = true
	end
	return set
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

-- Whether a pad match that needed AI to fill its seats stays in this server.
function MatchmakingConfig.PadBotMatchRunsHere(modeId: string?): boolean
	if not MatchmakingConfig.PadBotMatchesGoPrivate then
		return true
	end
	for _, id in MatchmakingConfig.PadPrivateExemptModes do
		if id == modeId then
			return true
		end
	end
	return false
end

-- The place a finished match server returns players to.
function MatchmakingConfig.HomePlaceId(): number
	if MatchmakingConfig.LobbyPlaceId ~= 0 then
		return MatchmakingConfig.LobbyPlaceId
	end
	return game.PlaceId
end

return MatchmakingConfig
