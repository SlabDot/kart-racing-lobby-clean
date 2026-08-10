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
	-- AI fill. Travels with the party either way: an in-lobby match takes it straight, and a reserved
	-- one reads it back off TeleportData (MatchHost), so the grid a rematch rebuilds is the one that
	-- was just raced whichever server ran it.
	bots: number?,
	botTeamIds: { string }?,
	-- This match is somebody's first race. Travels so the coach can pick them up wherever the match
	-- ends up running (their own reserved hub, or an in-lobby arena).
	tutorial: boolean?,
	-- Pin the map instead of putting a ballot up. The tutorial's; nothing else names one.
	mapName: string?,
	mapBallot: { string }?,
}

MatchLaunch.Lobby = "lobby"
MatchLaunch.Teleport = "teleport"

local warnedLobbyFallback = false

-- Where a match with these options runs. Reads config only, so callers can branch on it too.
function MatchLaunch.destination(runHere: boolean?): string
	if runHere then
		return MatchLaunch.Lobby
	end
	-- We ARE a match server. A rematch accepted on the win screen must relaunch right here, or every
	-- rematch reserves a fresh server and bounces the party through another teleport — and the one we
	-- are standing on empties and dies. Import is lazy: MatchService is MatchOnly, so on a lobby
	-- server it is loaded but never started, and this branch is false there anyway.
	if MatchmakingConfig.IsMatchPlace() and Import("MatchService"):ShouldRunRaceLoop() then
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
		-- The AI fill travels too, so a queue that timed out short-handed races the shape it promised
		-- on the far side instead of arriving as a 1v0. MatchHost reads these back.
		bots = req.bots,
		botTeamIds = req.botTeamIds,
		tutorial = req.tutorial,
		mapName = req.mapName,
		mapBallot = req.mapBallot,
	}
end

-- Rewrite `req` into the only shape a match can legally have: each player once, each userId on at
-- most one team, no team member who isn't in the party.
--
-- Every front-end reaches here (pads, Play menu, duel, rematch, debug) and each can race another one:
-- a player committed on a pad the same tick a menu ticket forms, a rematch relaunching while an
-- accepter has already requeued, two same-named queue stations sharing a runtime. `teams` is a list of
-- lists, so a userId that survives twice sits on BOTH sides of a 2v2 — the scoreboard, the podium and
-- the win payout all read it as two racers. Fixing it at each front-end fixes it until the next race
-- appears; fixing it here makes it unrepresentable. The issues are warned, not swallowed, so the race
-- that caused one is still visible in the log.
local function normalize(req: Request): { string }
	local issues: { string } = {}

	local players: { Player } = {}
	local inParty: { [number]: boolean } = {}
	for _, p in req.players do
		if inParty[p.UserId] then
			table.insert(issues, `{p.Name} listed twice in the party`)
		else
			inParty[p.UserId] = true
			table.insert(players, p)
		end
	end
	req.players = players

	-- Empty teams stay empty: that's the caller saying "FFA, you decide", and the destination builds
	-- one team per player from the party it actually receives.
	if type(req.teams) ~= "table" or #req.teams == 0 then
		req.teams = {}
		return issues
	end

	local teams: { { number } } = {}
	local placed: { [number]: boolean } = {}
	for _, team in req.teams do
		local kept: { number } = {}
		for _, uid in team do
			if placed[uid] then
				table.insert(issues, `userId {uid} was on two teams`)
			elseif not inParty[uid] then
				table.insert(issues, `userId {uid} was on a team but not in the party`)
			else
				placed[uid] = true
				table.insert(kept, uid)
			end
		end
		if #kept > 0 then
			table.insert(teams, kept)
		end
	end
	-- A party member no team claimed still has to race for a side; giving them their own beats
	-- spawning them tagged T0 against everyone.
	for _, p in players do
		if not placed[p.UserId] then
			table.insert(issues, `{p.Name} was in the party but on no team`)
			table.insert(teams, { p.UserId })
		end
	end
	req.teams = teams
	return issues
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
	local issues = normalize(req)
	if #issues > 0 then
		warn(string.format("[MatchLaunch] %s party normalised: %s",
			tostring(req.modeId), table.concat(issues, "; ")))
	end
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
			mapName = req.mapName,
			mapBallot = req.mapBallot,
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
