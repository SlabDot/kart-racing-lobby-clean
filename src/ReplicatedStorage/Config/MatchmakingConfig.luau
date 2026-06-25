--!strict
--@title: MatchmakingConfig
--[[@description:
	Where the lobby queue sends a full party. The round-system game lives in a SEPARATE place,
	so set MatchPlaceId to that place's id. The queue reserves a private server of that place
	(TeleportService:ReserveServer) and teleports the party there with the station's TeleportData
	(mode / teamSize / expectedUserIds / teams) — see LobbyQueueService.buildTeleportData.

	MatchPlaceId = 0 means "not configured": this is treated as a LOBBY-ONLY place. The
	round/match system (RoundService loop, map loading, the to-the-map teleport) never loads
	here — not even on a reserved instance of the lobby — and the queue holds players in the
	lobby instead of teleporting them into a broken race. Fill in the real id to enable races.
]]

local MatchmakingConfig = {
	-- TODO: set to the round-system game's PlaceId.
	MatchPlaceId = 0,
}

-- True only when THIS running place IS the configured match place (so its PlaceId matches).
-- The lobby place has a different PlaceId — or MatchPlaceId is unset — so this is false there,
-- which is what keeps the round loop from ever running in the lobby. Gated by ServerInit /
-- ClientInit (skip the MatchOnly modules) and MatchService:ShouldRunRaceLoop.
function MatchmakingConfig.IsMatchPlace(): boolean
	return MatchmakingConfig.MatchPlaceId ~= 0 and game.PlaceId == MatchmakingConfig.MatchPlaceId
end

return MatchmakingConfig
