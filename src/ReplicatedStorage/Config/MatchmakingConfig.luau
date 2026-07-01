--!strict
--@title: MatchmakingConfig
--[[@description:
	Where the lobby queue sends a full party. ONE-PLACE model (default): the match runs in a RESERVED
	instance of THIS same place — on a matchup the queue calls TeleportService:ReserveServer(this place)
	+ TeleportAsync(party) with the station's TeleportData (mode / teamSize / expectedUserIds / teams,
	see LobbyQueueService.buildTeleportData). A public instance is the lobby/hub; a reserved instance
	(PrivateServerId set, no owner) is a match server (MatchService.isReservedMatchServer →
	ShouldRunRaceLoop → RoundService runs vote → selection → race). Point MatchPlaceId at a DIFFERENT
	PlaceId only if the round system lives in a separate place.

	MatchPlaceId = 0 means "not configured" → no teleport: a LOBBY-ONLY place. The queue then runs the
	match RIGHT HERE in-lobby (MatchManager arenas) instead. `game.PlaceId` is 0 in an unpublished
	Studio place, so Studio testing automatically uses the in-lobby path (no teleport); a published
	place reserves + teleports.
]]

local MatchmakingConfig = {
	-- This place IS the match place (reserved instances host matches). Set a different id only for a
	-- separate round-system place; set 0 to force lobby-only / in-lobby matchmaking.
	MatchPlaceId = game.PlaceId,
}

-- True only when THIS running place IS the configured match place (so its PlaceId matches).
-- The lobby place has a different PlaceId — or MatchPlaceId is unset — so this is false there,
-- which is what keeps the round loop from ever running in the lobby. Gated by ServerInit /
-- ClientInit (skip the MatchOnly modules) and MatchService:ShouldRunRaceLoop.
function MatchmakingConfig.IsMatchPlace(): boolean
	return MatchmakingConfig.MatchPlaceId ~= 0 and game.PlaceId == MatchmakingConfig.MatchPlaceId
end

return MatchmakingConfig
