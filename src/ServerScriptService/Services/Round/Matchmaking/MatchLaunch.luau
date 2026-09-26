--@title: MatchLaunch
--[[@description:
	Starts a formed party's match. The ONE place that chooses between running it in this server
	(MatchManager arenas) and reserving a server to teleport the party to, builds the TeleportData
	the destination reads back, and reports the outcome.

	Both front-ends hand a party here and act on `done`: the queue pads (LobbyQueueService) and the
	Play menu / rematch bar (MatchmakingService). Neither knows how a match is launched — they had a
	copy each, and each copy grew its own bug.
]]

local Players = game:GetService("Players")
local TeleportService = game:GetService("TeleportService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)
local TutorialConfig = require(ReplicatedStorage.Config.TutorialConfig)
local RankConfig = require(ReplicatedStorage.Config.RankConfig)
local Network = require(ReplicatedStorage.Scripts.Network)
local Log = require(ReplicatedStorage.Scripts.Log)
local Import = require(script:FindFirstAncestor("Services").Import)
local TeleportGuard = require(script:FindFirstAncestor("Services").Core.TeleportGuard)
local MatchManager = Import("MatchManager")
local Analytics = Import("Analytics")

local MatchLaunch = {}

-- Both halves of a launch fail transiently — a reservation refused mid-hiccup, a TeleportAsync that
-- throws on a flooded region — and a party that gets one attempt reads that as the pad doing nothing.
local ATTEMPTS = 3
local RETRY_GAP = 3
-- Told to the party so a teleport is never a frozen lobby: the client raises the loading overlay on
-- "launching" and takes it down on "failed" (TeleportScreen). One remote for every front-end,
-- because this is the only module that teleports.
local STATUS = "MatchLaunchStatus"
-- "You are about to be teleported." The boot loading screen holds on this instead of lifting
-- (ReplicatedFirst/LoadingScreen): a player who arrives and is sent straight out again — a first-timer
-- meeting the tutorial — would otherwise be shown the lobby for a few seconds, have it taken away, and
-- be handed a second loading screen on the far side. An attribute rather than the status remote
-- because it has to be readable by a client that has not finished booting and has no remotes yet.
local PENDING_ATTR = "TeleportPending"

local function setPending(players: { Player }, pending: boolean)
	for _, p in players do
		if p.Parent then
			p:SetAttribute(PENDING_ATTR, if pending then true else nil)
		end
	end
end

local function tell(players: { Player }, payload: { [string]: any })
	for _, p in players do
		if p.Parent then
			pcall(function()
				Network:FireClient(STATUS, p, payload)
			end)
		end
	end
end

-- Whoever is still standing here. Every attempt re-asks: a party member who left between two of them
-- is not someone to teleport, and TeleportAsync throws on a player who has gone.
local function present(players: { Player }): { Player }
	local alive: { Player } = {}
	for _, p in players do
		if p.Parent then
			table.insert(alive, p)
		end
	end
	return alive
end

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
	-- A CROSS-SERVER MATCH (GlobalQueue). The server is already reserved and other lobby servers are
	-- teleporting their own members into the same code, so this launch skips the reservation, sends
	-- only the players standing HERE, and may never fall back to an in-lobby match — that would be a
	-- second, half-empty race running against the one everyone else is travelling to.
	accessCode: string?,
	-- The whole roster, when `players` is only this server's share of it. MatchHost waits on this, so
	-- without it a cross-server match would start the moment the local half landed.
	expectedUserIds: { number }?,
}

MatchLaunch.Lobby = "lobby"
MatchLaunch.Teleport = "teleport"

local loggedLobbyFallback = false

-- Which place a launch of this mode reserves on. The tutorial has its own, so a first race never
-- shares a server with people who already know how to play; everything else uses the match place.
-- Both fall through to 0 (run in-lobby) when unset, which is what Studio always gets.
-- Public because GlobalQueue reserves the server itself: a cross-server match is claimed on one
-- server and teleported into from several, so the reservation happens before any of them calls start.
function MatchLaunch.targetPlaceFor(modeId: string?): number
	if modeId ~= nil and modeId == TutorialConfig.ModeId then
		return MatchmakingConfig.TutorialTargetPlaceId()
	end
	-- Ranked has its own destination and it is armed by default: a ladder race is always worth a
	-- private server, whether or not casual matches have been sent off this one yet.
	if RankConfig.isRanked(modeId) then
		return MatchmakingConfig.RankedTargetPlaceId()
	end
	return MatchmakingConfig.MatchTargetPlaceId()
end

-- Where a match with these options runs. Reads config only, so callers can branch on it too.
-- `modeId` picks the destination place; omit it and you get the ordinary match place, which is the
-- right answer for every caller that is not the tutorial.
function MatchLaunch.destination(runHere: boolean?, modeId: string?): string
	if runHere then
		return MatchLaunch.Lobby
	end
	-- A match server STILL ON ITS OWN MATCH relaunches here, so a rematch does not reserve a fresh
	-- server and leave the one being stood on to empty and die. ONLY while it hosts: a party that KEEPS
	-- a finished match server as its lobby is matchmaking like anyone else, and answering Lobby for ever
	-- switched the cross-server queue off there (GlobalQueue.available), so Play saw nobody but the
	-- people already on this server and every match it formed was the bot fill.
	-- Import is lazy: both are MatchOnly, and this branch is false on a lobby server anyway.
	if MatchmakingConfig.HostsReservedMatches() and Import("MatchService"):ShouldRunRaceLoop()
		and (Import("MatchHost").hosting() or Import("MatchService"):HostedMatchPending())
	then
		return MatchLaunch.Lobby
	end
	-- A tutorial goes to the TUTORIAL place when one is configured; everything else to the match
	-- place. Read per request rather than once, because the two destinations are different places.
	local placeId = MatchLaunch.targetPlaceFor(modeId)
	if placeId ~= nil and placeId ~= 0 and not MatchmakingConfig.IsStudioSession() then
		return MatchLaunch.Teleport
	end
	-- Once per server, not per launch: with MatchPlaceId unset this branch is EVERY match, and
	-- "why did nobody teleport?" has no other answer in the log.
	if not loggedLobbyFallback then
		loggedLobbyFallback = true
		Log.print(string.format(
			"[MatchLaunch] matches run IN-LOBBY (no teleport): %s. Set MatchmakingConfig.MatchPlaceId to teleport to a reserved server.",
			if MatchmakingConfig.IsStudioSession() then "Studio can't reserve servers" else "MatchmakingConfig.MatchPlaceId is 0/unset"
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
	-- The Tutorial funnel has the same problem the Match one does, and worse: it opens on THIS server
	-- at `Offered`, but every step from `Arrived` on is logged over there. Without the id travelling,
	-- a step above 1 with no open session is dropped and the whole coached half of the funnel — seven
	-- steps — records nothing on the teleport path.
	local tutorialSessions: { [string]: string } = {}
	local tutorial = req.modeId == TutorialConfig.ModeId
	for _, p in req.players do
		if not req.expectedUserIds then
			table.insert(expected, p.UserId)
		end
		-- The tutorial is not a queued match: it has its own funnel, and opening a Match run here would
		-- backfill Queued/QueueFull for a race nobody queued for.
		if not tutorial then
			funnelSessions[tostring(p.UserId)] = Analytics.sessionId(p, "Match") or Analytics.beginSession(p, "Match")
		end
		if tutorial then
			tutorialSessions[tostring(p.UserId)] =
				Analytics.sessionId(p, "Tutorial") or Analytics.beginSession(p, "Tutorial")
		end
	end
	return {
		mode = req.modeId,
		teamSize = req.teamSize,
		expectedUserIds = req.expectedUserIds or expected,
		teams = req.teams,
		funnelSessions = funnelSessions,
		tutorialSessions = tutorialSessions,
		-- The AI fill travels too, so a queue that timed out short-handed races the shape it promised
		-- on the far side instead of arriving as a 1v0. MatchHost reads these back.
		bots = req.bots,
		botTeamIds = req.botTeamIds,
		tutorial = req.tutorial,
		-- The party rides along, because it only ever existed in this server's memory: without it a
		-- group that travels is three strangers the moment they land (PartyService.TravelSnapshot).
		parties = Import("PartyService").TravelSnapshot(req.players),
		mapName = req.mapName,
		mapBallot = req.mapBallot,
		-- WHERE HOME IS. The destination cannot work this out for itself: MatchmakingConfig.HomePlaceId
		-- falls back to `game.PlaceId`, which on the TUTORIAL place is the tutorial place — so a finished
		-- first race sent the player to a public tutorial instance instead of the lobby, where nothing
		-- queues (IsTutorialPlace refuses) and nothing sends them on. The launching server is the one
		-- that knows, so it says.
		homePlaceId = game.PlaceId,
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

	-- Who may legally appear on a team. Normally the party standing here, but a CROSS-SERVER match
	-- names its whole roster and only some of them are ours: pruning the rest would hand the far side
	-- a 1v0 and put everyone who travelled from another lobby on no team at all.
	local inMatch = inParty
	if req.expectedUserIds then
		inMatch = {}
		for _, uid in req.expectedUserIds do
			inMatch[uid] = true
		end
	end

	local teams: { { number } } = {}
	local placed: { [number]: boolean } = {}
	for _, team in req.teams do
		local kept: { number } = {}
		for _, uid in team do
			if placed[uid] then
				table.insert(issues, `userId {uid} was on two teams`)
			elseif not inMatch[uid] then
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

-- Run the party's match on THIS server. Returns the match id, or nil if MatchManager refused.
-- modeId/teamSize travel with it so the match can offer a rematch of the thing that was actually
-- played; without them the win screen has no idea what mode it just ran.
local function beginHere(req: Request): string?
	local id = MatchManager:Begin({
		players = present(req.players),
		teams = req.teams,
		modeId = req.modeId,
		teamSize = req.teamSize,
		bots = req.bots,
		botTeamIds = req.botTeamIds,
		mapName = req.mapName,
		mapBallot = req.mapBallot,
	})
	if not id then
		return nil
	end
	-- Only this path reports arrival: on a teleport the destination server logs it from the carried
	-- funnel session (MatchService.ingestTeleportData), once the party is really there.
	for _, p in req.players do
		Analytics.funnel(p, "Match", "MatchArrived", { teamSize = req.teamSize })
	end
	return id
end

-- Reserve a server, retrying. Returns the access code and the reserved instance's PrivateServerId,
-- or nil when every attempt failed. The second value is what lets MatchHost prove the server it landed
-- on is the one we made: `owner == 0` only says SOMEBODY reserved it, and a Team Test says that too.
local function reserve(placeId: number, req: Request): (string?, string?)
	for attempt = 1, ATTEMPTS do
		local ok, code, serverId = pcall(function()
			return TeleportService:ReserveServer(placeId)
		end)
		if ok and type(code) == "string" then
			return code, if type(serverId) == "string" then serverId else nil
		end
		warn(string.format("[MatchLaunch] ReserveServer(%d) attempt %d/%d failed for %d player(s): %s",
			placeId, attempt, ATTEMPTS, #req.players, tostring(code)))
		if attempt < ATTEMPTS then
			tell(present(req.players), { state = "retrying", modeId = req.modeId, tutorial = req.tutorial, attempt = attempt + 1, of = ATTEMPTS })
			task.wait(RETRY_GAP)
		end
	end
	return nil, nil
end

-- Every attempt at the trip is spent. THE BACKUP: run the match right here instead. A party that
-- cannot be moved can still race — an arena on this server is what the whole game does when
-- MatchPlaceId is 0, so this is a downgrade in isolation, not in capability. Only if that is refused
-- too is the launch actually a failure, and only then is the party told.
--
-- Reported as a custom event rather than a funnel step: the Match funnel is an ordered list of things
-- that happen to a healthy run, and a failure spliced into it would make every launch look like it
-- reached a later step than it did. The drop between TeleportIssued and MatchArrived is what tracks
-- this in the funnel; the event is what says WHY.
local function failed(req: Request, placeId: number, reason: string, done: ((boolean, string?) -> ())?)
	-- Nobody is travelling any more, so nothing may still be holding a loading screen for it.
	setPending(req.players, false)
	for _, p in present(req.players) do
		Analytics.custom(p, "TeleportFailed", 1, { reason, tostring(placeId), req.modeId or "?" })
	end
	warn(string.format("[MatchLaunch] %s launch to place %d gave up (%s) for %d player(s) — falling back to an in-lobby match",
		tostring(req.modeId), placeId, reason, #req.players))

	-- ...except into a match somebody else is already hosting. A cross-server launch shares its
	-- reserved server with players travelling from other lobbies, so an arena here would be a second
	-- race with a fraction of the grid, and the rest of the roster would still be waiting on the far
	-- side for people who are never coming.
	if req.accessCode then
		tell(present(req.players), { state = "failed", modeId = req.modeId, reason = reason })
		finish(done, false, reason)
		return
	end

	if #present(req.players) > 0 and beginHere(req) then
		tell(present(req.players), { state = "fallback", modeId = req.modeId })
		finish(done, true, "ran-here")
		return
	end
	tell(present(req.players), { state = "failed", modeId = req.modeId, reason = reason })
	finish(done, false, reason)
end

-- The other half of "TeleportAsync returned" not meaning "they went". A trip that fails afterwards
-- surfaces here, and the party is still standing in this server behind a loading screen (PENDING_ATTR)
-- that nothing else will ever take down. Not tied to a request — whoever this names is not travelling,
-- whatever they were last told — so it drops the screen and says so.
TeleportService.TeleportInitFailed:Connect(function(player: Player, result, message)
	-- THE SIGNAL IS GLOBAL: it fires for every teleport this server started, including ones that are
	-- nothing to do with a match — an AFK recycle, a stranded-player rejoin. The pending hold is what
	-- says this one was ours, so without the test a recycle that failed would report a TeleportFailed
	-- against a match nobody launched.
	if player.Parent ~= Players or player:GetAttribute(PENDING_ATTR) ~= true then
		return
	end
	setPending({ player }, false)
	tell({ player }, { state = "failed", reason = "teleport-init-failed" })
	warn(string.format("[MatchLaunch] teleport failed after the call for %s (%s): %s — screen dropped",
		player.Name, tostring(result), tostring(message)))
	Analytics.custom(player, "TeleportFailed", 1, { "init-failed", tostring(result), "?" })
end)

-- Public: raise the "about to travel" hold before start() is called, so the reserve round-trip is
-- spent behind the boot screen rather than in a lobby the player is about to be taken out of.
-- start() raises it anyway, and every failure path drops it.
function MatchLaunch.markPending(players: { Player }, pending: boolean)
	setPending(players, pending)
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
	if req.runHere and MatchmakingConfig.botsTravel(req.bots) then
		req.runHere = nil
	end

	for _, p in req.players do
		Analytics.funnel(p, "Match", "TeleportIssued", { teamSize = req.teamSize })
	end

	-- WHERE THIS ONE IS GOING, said once per launch. Log.printf like the rest of the launch trace:
	-- "did it teleport or not" is the first fork in every match report, but it is a report you go and
	-- ask for (workspace.LogVerbose) rather than one every live server writes per match.
	local where = if req.accessCode
		then "a reserved server (cross-server claim)"
		else MatchLaunch.destination(req.runHere, req.modeId)
	Log.printf("[MatchLaunch] %s: %d player(s) + %d bot(s), runHere=%s -> %s",
		tostring(req.modeId), #req.players, req.bots or 0, tostring(req.runHere), where)

	-- A cross-server match has a destination already: the code GlobalQueue reserved for the whole
	-- roster. Where it runs is not this server's decision to re-take.
	if not req.accessCode and MatchLaunch.destination(req.runHere, req.modeId) == MatchLaunch.Lobby then
		local id = beginHere(req)
		if not id then
			-- Begin refuses at MAX_CONCURRENT or with no loadable map. Reporting it is what stops a
			-- full queue station retrying every couple of seconds for the rest of the server's life.
			finish(done, false, "begin-failed")
			return
		end
		finish(done, true, nil)
		return
	end

	local placeId = MatchLaunch.targetPlaceFor(req.modeId)
	local data = teleportData(req)
	task.spawn(function()
		-- The screen goes up BEFORE the reserve, which is the part that yields: without it the party
		-- stands in the lobby through the whole round-trip with nothing saying anything is happening.
		setPending(req.players, true)
		tell(req.players, { state = "launching", modeId = req.modeId, tutorial = req.tutorial })

		local code, serverId = req.accessCode, nil
		if not code then
			code, serverId = reserve(placeId, req)
		end
		if not code then
			failed(req, placeId, "reserve-failed", done)
			return
		end
		data.serverId = serverId
		Log.printf("[MatchLaunch] reserved place %d: accessCode=%s privateServerId=%s",
			placeId, if code then "<set>" else "<none>", serverId or "<none, old ReserveServer?>")
		local opts = Instance.new("TeleportOptions")
		opts.ReservedServerAccessCode = code
		opts:SetTeleportData(data)
		-- WHAT WE ARE SENDING, printed against MatchService's "what landed" line on the other side. The
		-- two together are the only way to tell a plan that was never built from one that was built and
		-- lost — and the two halves run on different PLACES, which publish separately, so the interesting
		-- case is one side being older than the other.
		Log.printf(
			"[MatchLaunch] plan -> place %d: mode=%s roster=%d teams=%d bots=%s map=%s ballot=%d tutorial=%s home=%d",
			placeId, tostring(data.mode), #data.expectedUserIds, #(data.teams or {}),
			tostring(data.bots), tostring(data.mapName),
			#(data.mapBallot or {}), tostring(data.tutorial), data.homePlaceId)

		for attempt = 1, ATTEMPTS do
			local party = present(req.players)
			if #party == 0 then
				failed(req, placeId, "party-left", done)
				return
			end
			-- Before the call, not after: TeleportAsync can land a player on the far server (and fire
			-- PlayerRemoving here) before it returns, and a departure marked late is a departure already
			-- logged as a quit.
			for _, p in party do
				Analytics.markTeleport(p)
			end
			local sent, err = TeleportGuard.send(placeId, party, opts, "MatchLaunch (party -> reserved match server)")
			if sent then
				finish(done, true, nil)
				return
			end
			for _, p in party do
				Analytics.clearTeleport(p) -- still here; a later quit is a real one
			end
			warn(string.format("[MatchLaunch] TeleportAsync(%d) attempt %d/%d failed for %d player(s): %s",
				placeId, attempt, ATTEMPTS, #party, tostring(err)))
			if TeleportGuard.blocked() then
				break
			end
			if attempt < ATTEMPTS then
				tell(party, { state = "retrying", modeId = req.modeId, tutorial = req.tutorial, attempt = attempt + 1, of = ATTEMPTS })
				task.wait(RETRY_GAP)
			end
		end
		failed(req, placeId, "teleport-failed", done)
	end)
end

return MatchLaunch
