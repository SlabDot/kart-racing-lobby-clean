--@title: MatchLaunch
--[[@description:
	Starts a formed party's match. The ONE place that chooses between running it in this server
	(MatchManager arenas) and reserving a server to teleport the party to, builds the TeleportData
	the destination reads back, and reports the outcome.

	Both front-ends hand a party here and act on `done`: the queue pads (LobbyQueueService) and the
	Play menu / rematch bar (MatchmakingService). Neither knows how a match is launched — they had a
	copy each, and each copy grew its own bug.
]]

local RunService = game:GetService("RunService")
local TeleportService = game:GetService("TeleportService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchManager = Import("MatchManager")
local Analytics = Import("Analytics")

local MatchLaunch = {}

export type Request = {
	players: { Player },
	-- One entry per team, userIds. The destination keeps these pairings (MatchService.AssignTeams
	-- honours them on a teleport; MatchManager takes them directly in-lobby).
	teams: { { number } },
	modeId: string,
	teamSize: number,
	-- Run in THIS server whatever the config says — the Play menu's "Lobby" channel, where playing
	-- here is the player's choice rather than a fallback. Omit for "teleport if configured".
	runHere: boolean?,
	-- AI fill, carried so a rematch rebuilds the grid it just raced on. In-lobby only; a teleported
	-- match has the destination decide its own fill.
	bots: number?,
	botTeamIds: { string }?,
}

MatchLaunch.Lobby = "lobby"
MatchLaunch.Teleport = "teleport"

local warnedLobbyFallback = false

-- Where a match with these options runs. Reads config only, so callers can branch on it too.
function MatchLaunch.destination(runHere: boolean?): string
	if runHere then
		return MatchLaunch.Lobby
	end
	local placeId = MatchmakingConfig.MatchPlaceId
	if placeId ~= nil and placeId ~= 0 and not RunService:IsStudio() then
		return MatchLaunch.Teleport
	end
	-- Once per server, not per launch: with MatchPlaceId unset this branch is EVERY match, and
	-- "why did nobody teleport?" has no other answer in the log.
	if not warnedLobbyFallback then
		warnedLobbyFallback = true
		warn(string.format(
			"[MatchLaunch] matches run IN-LOBBY (no teleport): %s. Set MatchmakingConfig.MatchPlaceId to teleport to a reserved server.",
			if RunService:IsStudio() then "Studio can't reserve servers" else "MatchmakingConfig.MatchPlaceId is 0/unset"
		))
	end
	return MatchLaunch.Lobby
end

-- The payload MatchService.ingestTeleportData reads on the far side. funnelSessions is keyed by
-- STRING userId: TeleportData is JSON-serialised across the teleport, which would stringify a
-- numeric key anyway. Per-user sessions, not one for the party — the Match funnel starts on this
-- server and finishes on the other, and a shared id would merge every member's run into one.
local function teleportData(req: Request)
	local expected: { number } = {}
	local funnelSessions: { [string]: string } = {}
	for _, p in req.players do
		table.insert(expected, p.UserId)
		funnelSessions[tostring(p.UserId)] = Analytics.sessionId(p, "Match") or Analytics.beginSession(p, "Match")
	end
	return {
		mode = req.modeId,
		teamSize = req.teamSize,
		expectedUserIds = expected,
		teams = req.teams,
		funnelSessions = funnelSessions,
	}
end

local function finish(done: ((boolean, string?) -> ())?, ok: boolean, reason: string?)
	if not done then
		return
	end
	local called, err = pcall(done, ok, reason)
	if not called then
		warn(`[MatchLaunch] done handler errored: {err}`)
	end
end

-- Never yields. `done(ok, reason)` fires once the outcome is known: immediately for an in-lobby
-- match, after the reserve + teleport round-trip otherwise. A caller that latched its queue releases
-- it there — on failure the party is still standing in this server and must be able to try again.
function MatchLaunch.start(req: Request, done: ((ok: boolean, reason: string?) -> ())?)
	if #req.players == 0 then
		finish(done, false, "no-players")
		return
	end

	for _, p in req.players do
		Analytics.funnel(p, "Match", "TeleportIssued", { teamSize = req.teamSize })
	end

	if MatchLaunch.destination(req.runHere) == MatchLaunch.Lobby then
		-- modeId/teamSize travel with the party so the match can offer a rematch of the thing that was
		-- actually played; without them the win screen has no idea what mode it just ran.
		local id = MatchManager:Begin({
			players = req.players,
			teams = req.teams,
			modeId = req.modeId,
			teamSize = req.teamSize,
			bots = req.bots,
			botTeamIds = req.botTeamIds,
		})
		if not id then
			-- Begin refuses at MAX_CONCURRENT or with no loadable map. Reporting it is what stops a
			-- full queue station retrying every couple of seconds for the rest of the server's life.
			finish(done, false, "begin-failed")
			return
		end
		-- Only this path reports arrival: on a teleport the destination server logs it from the
		-- carried funnel session (MatchService.ingestTeleportData), once the party is really there.
		for _, p in req.players do
			Analytics.funnel(p, "Match", "MatchArrived", { teamSize = req.teamSize })
		end
		finish(done, true, nil)
		return
	end

	local placeId = MatchmakingConfig.MatchPlaceId
	local data = teleportData(req)
	task.spawn(function()
		local reserved, code = pcall(function()
			return TeleportService:ReserveServer(placeId)
		end)
		if not reserved or type(code) ~= "string" then
			warn(string.format("[MatchLaunch] ReserveServer(%d) failed for %d player(s): %s",
				placeId, #req.players, tostring(code)))
			finish(done, false, "reserve-failed")
			return
		end
		local opts = Instance.new("TeleportOptions")
		opts.ReservedServerAccessCode = code
		opts:SetTeleportData(data)
		local sent, err = pcall(function()
			TeleportService:TeleportAsync(placeId, req.players, opts)
		end)
		if not sent then
			warn(string.format("[MatchLaunch] TeleportAsync(%d) failed for %d player(s): %s",
				placeId, #req.players, tostring(err)))
			finish(done, false, "teleport-failed")
			return
		end
		finish(done, true, nil)
	end)
end

return MatchLaunch
