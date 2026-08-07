--!strict
--@title: MatchmakingConfig
--[[@description:
	Where the lobby queue sends a full party. Today: NOWHERE — every match runs in-lobby on a
	MatchManager arena, and MatchPlaceId must stay 0.

	MatchPlaceId = 0 means "not configured" → no teleport, so the queue runs the match right here.
	Setting it non-zero re-arms the old reserved-server teleport (ReserveServer(this place) +
	TeleportAsync with LobbyQueueService.buildTeleportData) — but the round loop that reserved server
	needed was DELETED with Services/Round/MatchPlace, so a teleported party would land in an empty
	world and never race. Restoring that model means restoring a round loop first.
]]

local MatchmakingConfig = {
	MatchPlaceId = 0,
}

-- Kept as the gate on the MatchOnly modules (ServerInit / ClientInit skip their Init/Start, and
-- MatchService:ShouldRunRaceLoop). False everywhere while MatchPlaceId is 0 — see above.
function MatchmakingConfig.IsMatchPlace(): boolean
	return MatchmakingConfig.MatchPlaceId ~= 0 and game.PlaceId == MatchmakingConfig.MatchPlaceId
end

return MatchmakingConfig
