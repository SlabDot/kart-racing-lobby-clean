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

	-- THE TUTORIAL PLACE. A second place in this universe running THE SAME BUILD, whose only job is
	-- first races: TutorialService reserves a server of THIS id instead of MatchPlaceId, so a
	-- first-timer's tutorial never lands on an instance that also serves ordinary matches.
	--
	-- It is a match place in every mechanical sense — the round loop runs there, MatchHost picks up
	-- the plan and sends them home afterwards — which is why IsMatchPlace() answers true for it.
	-- What makes it "tutorial only" is IsTutorialPlace() below: ordinary matchmaking refuses to
	-- launch or queue there, so nothing but the tutorial can ever run on it.
	--
	-- 0 = no separate tutorial place; tutorials go wherever ordinary matches go.
	TutorialPlaceId = 86810949236587,

	-- BOT FILL, OFF. Nonzero = once the longest-waiting group in a queue has waited this many seconds
	-- the match starts with AI racers in the empty slots, counted from when that group JOINED.
	--
	-- 0 means no queue ever launches against bots: a pad station needs two occupied pads (a real
	-- opponent) before its timer starts counting at all, and the Play-menu queue waits for humans.
	BotFillSeconds = 0,

	-- Keep bot-filled matches in THIS server even when MatchPlaceId is armed. On by default because
	-- reserving a whole server for one human and three bots costs an instance and ~10s of teleport to
	-- gain nothing — the bots are simulated by whichever server runs the match either way. Turn it
	-- off to push them out too (the plan travels; MatchHost rebuilds the same grid).
	BotFillRunsHere = true,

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

-- The place a finished match server returns players to.
function MatchmakingConfig.HomePlaceId(): number
	if MatchmakingConfig.LobbyPlaceId ~= 0 then
		return MatchmakingConfig.LobbyPlaceId
	end
	return game.PlaceId
end

return MatchmakingConfig
