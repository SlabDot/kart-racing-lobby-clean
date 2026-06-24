--!strict
--@title: MatchmakingConfig
--[[@description:
	Where the lobby queue sends a full party. The round-system game lives in a SEPARATE place,
	so set MatchPlaceId to that place's id. The queue reserves a private server of that place
	(TeleportService:ReserveServer) and teleports the party there with the station's TeleportData
	(mode / teamSize / expectedUserIds / teams) — see LobbyQueueService.buildTeleportData.

	MatchPlaceId = 0 means "not configured": LobbyQueueService falls back to reserving a server
	of THIS place and warns, so the flow still runs in dev until the real id is filled in.
]]

return {
	-- TODO: set to the round-system game's PlaceId.
	MatchPlaceId = 0,
}
