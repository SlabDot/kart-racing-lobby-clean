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

	-- BOT FILL. Once the longest-waiting group in a queue has waited this many seconds, the match
	-- starts with AI racers in the empty slots instead of holding a player for a lobby that may never
	-- fill. Counted from when that group JOINED the queue, so the wait a player feels is the wait
	-- that's measured. 0 disables it and a short queue waits forever.
	BotFillSeconds = 45,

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
function MatchmakingConfig.IsMatchPlace(): boolean
	return MatchmakingConfig.MatchPlaceId ~= 0 and game.PlaceId == MatchmakingConfig.MatchPlaceId
end

-- The place a finished match server returns players to.
function MatchmakingConfig.HomePlaceId(): number
	if MatchmakingConfig.LobbyPlaceId ~= 0 then
		return MatchmakingConfig.LobbyPlaceId
	end
	return game.PlaceId
end

return MatchmakingConfig
