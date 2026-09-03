--@title: MatchManager
--[[@description:
	Drives the in-lobby (instanced) matches. Each match loads its OWN copy of the map it voted for,
	into its own arena slot far from the lobby and from every other match (see MapInstance) — two
	matches racing the same map are two clones, not one shared one. The lobby queue calls
	MatchManager:Begin(party) when a station fills — no teleport, the race runs right here. Caps
	concurrency. Not the legacy auto-loop RoundService (which stays disabled in the lobby); this is
	on-demand, party-formed matches.

	party = { players: { Player }, teams: { { userId } }?, bots: number? }   -- teams nil ⇒ FFA; bots fill the grid
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Services = ServerScriptService.Services

local Network = require(Shared.Network)
local MapConfig = require(Config.MapConfig)
local RoundConfig = require(Config.RoundConfig)
local TutorialConfig = require(Config.TutorialConfig)
local MatchLayer = require(Shared.MatchLayer)
local RateLimit = require(Shared.RateLimit)
local Import = require(script:FindFirstAncestor("Services").Import)
local MapService = Import("MapService")
local KartService = require(Services.KartService.Main)
local TrainingService = Import("TrainingService")
local Match = Import("Match")
local MatchLog = Import("MatchLog")
local RematchService = Import("RematchService")
local Log = require(Shared.Log)

-- Raised from 6 on 2026-08-19: a full lobby was hitting the cap and every party past it was dropped
-- with "begin-failed" rather than queued. The grid below holds 54 slots, so this is a perf ceiling
-- rather than a geometry one -- and an UNMEASURED one. The biggest map is ~7000 instances, so 50
-- live arenas is ~350k; measure with /matchmaking before trusting it.
local MAX_CONCURRENT = 50

local MatchManager = {}

local sharedMap: string? = nil -- only the MatchDebug SIM path (EnsureMapLoaded); real matches use arenas
local active: { [string]: any } = {}
local activeCount = 0
local counter = 0

-- Arena slots: each live match loads its own map instance translated far from the lobby (and from
-- every other match) into empty space, so concurrent matches on different maps never overlap.
-- Laid out as a grid rather than the old single line, and handed out NEAREST THE ORIGIN FIRST.
-- Distance from the origin is the thing that matters: float32 resolution at 140k studs out is
-- coarser than the epsilons the collide-and-slide sweep works in (leftover=0.001), and a kart there
-- sits on the track with the throttle down and does not move. A line starting at x=0,z=100000 only
-- reached that corner on its sixth match; a raw grid put the FIRST match in it. Sorting by magnitude
-- means slot 0 is now closer in than the old layout's was, and the bad corners are load-only.
-- Spacing is unchanged: 20000 is 2.5x the widest authored map (Underwater, 8051 studs).
local SLOT_SPACING = 20000
local SLOT_HALF_SPAN = 4 -- columns run -4..4 * spacing, so x stays inside +/-80000
local SLOT_ROWS_Z = { 50000, 70000, 90000, -50000, -70000, -90000 }
local VOTE_CANDIDATES = 5 -- ballot size (matches the authored vote grid; Random is added by VoteSession)
local usedSlots: { [number]: boolean } = {}

local slotPositions: { Vector3 } = {}
for _, z in SLOT_ROWS_Z do
	for col = -SLOT_HALF_SPAN, SLOT_HALF_SPAN do
		table.insert(slotPositions, Vector3.new(col * SLOT_SPACING, 0, z))
	end
end
table.sort(slotPositions, function(a, b)
	return a.Magnitude < b.Magnitude
end)

assert(MAX_CONCURRENT <= #slotPositions, "MAX_CONCURRENT exceeds the arena grid")

local function slotPosition(i: number): Vector3
	return slotPositions[i + 1]
end

local function allocSlot(): (number, Vector3)
	local i = 0
	while usedSlots[i] do
		i += 1
	end
	usedSlots[i] = true
	return i, slotPosition(i)
end

local function freeSlot(i: number)
	usedSlots[i] = nil
end

-- SHARED ARENAS (ON; set the workspace attribute "MatchShareArenas" to false for the old
-- clone-per-match behaviour). One loaded map serves every match that voted for it: three matches on
-- Underwater cost one ~7000-instance arena rather than three. Safe because the dynamic half of a
-- match is already scoped -- karts are PersistentPerPlayer and pinned per layer by MatchStreaming,
-- ability VFX/props live in the match's own MatchScene folder, and the podium only reads spot
-- CFrames. The arena keeps NO layer stamp in this mode (it has no single owner); the matches on it
-- tag themselves instead, which is what MatchLayer.arenaFor reads.
local SHARE_ATTR = "MatchShareArenas"
local sharedArenas: { [string]: { handle: any, refs: number, slot: number } } = {}

local function sharingEnabled(): boolean
	return workspace:GetAttribute(SHARE_ATTR) ~= false
end

-- A match owns its own slot from Begin (see release()); only a SHARED arena owns one here, because
-- it outlives whichever match happened to load it.
local heldBy: { [string]: any } = {} -- matchId -> the handle it is currently holding

-- `slotOffset` is the match's own slot, and is where an exclusive arena loads. A shared one ignores
-- it and takes a slot of its own.
function MatchManager:AcquireArena(mapName: string, slotOffset: Vector3?, matchId: string): any
	self:ReleaseArena(matchId) -- a retry after a failed load must not strand the first attempt
	local handle
	if sharingEnabled() then
		local entry = sharedArenas[mapName]
		if entry then
			entry.refs += 1
			handle = entry.handle
		else
			local slot, offset = allocSlot()
			handle = MapService:LoadInstance(mapName, offset, nil)
			if not handle then
				freeSlot(slot)
				return nil
			end
			sharedArenas[mapName] = { handle = handle, refs = 1, slot = slot }
		end
	else
		handle = MapService:LoadInstance(mapName, slotOffset, matchId)
		if not handle then
			return nil
	end
	end
	heldBy[matchId] = handle
	if handle.root then
		handle.root:SetAttribute(MatchLayer.arenaTag(matchId), true)
	end
	return handle
end

-- Idempotent, and called from BOTH the match's own teardown and the manager's release(): teardown
-- runs unprotected, so an error on the way out must not strand an arena in the world forever.
-- Which arena a match holds is looked up rather than passed, because a match whose first-choice map
-- failed to load is holding a different one than it asked for.
function MatchManager:ReleaseArena(matchId: string)
	local handle = heldBy[matchId]
	if not handle then
		return
	end
	heldBy[matchId] = nil
	if handle.root and handle.root.Parent then
		handle.root:SetAttribute(MatchLayer.arenaTag(matchId), nil)
	end
	-- A shared arena outlives the match, so nothing else takes its bolts with it.
	Import("VoltDropService").sweepLayer(matchId)
	local entry = sharedArenas[handle.name]
	if entry and entry.handle == handle then
		entry.refs -= 1
		if entry.refs > 0 then
			return
		end
		sharedArenas[handle.name] = nil
		freeSlot(entry.slot)
	end
	pcall(handle.destroy)
end

-- Every configured map the library can actually build. Its own function so the ballot log can
-- report the count without repeating the filter.
local function loadableNames(): { string }
	local loadable: { string } = {}
	for _, name in MapConfig.GetAll() do
		if MapService:Exists(name) then
			table.insert(loadable, name)
		end
	end
	return loadable
end

-- A shuffled ballot of up to VOTE_CANDIDATES loadable maps for one match's vote.
local function pickCandidates(): { string }
	local loadable = loadableNames()
	for i = #loadable, 2, -1 do
		local j = math.random(1, i)
		loadable[i], loadable[j] = loadable[j], loadable[i]
	end
	local out: { string } = {}
	for i = 1, math.min(#loadable, VOTE_CANDIDATES) do
		out[i] = loadable[i]
	end
	return MapConfig.OrderBallot(out)
end

-- Load THE shared map once (the first loadable map in MapConfig). All matches layer on it.
local function ensureMap(): boolean
	if sharedMap then
		return true
	end
	for _, name in MapConfig.GetAll() do
		if MapService:Exists(name) then
			-- On a slot, not at baked coords. Bot-only SIM matches race on this map, and the authored
			-- coordinates put it ~700 studs from the lobby (Desert overlaps Training) — close enough
			-- that every lobby player streamed in the map and the sim's bots, which is both a bandwidth
			-- leak and a false negative for the isolation the sim exists to test. The slot is never
			-- freed: the shared map latches for the server's life.
			local slot, offset = allocSlot()
			local model = MapService:Load(name, offset)
			if model then
				sharedMap = name
				KartService:SetFallRescueY(MapService:GetFallRescueY())
				local _, _, gameLogic = MapService:GetCurrent()
				KartService:SetKillVolumes(gameLogic)
				Log.print(`[MatchManager] shared map loaded: {name}`)
				return true
			end
			freeSlot(slot)
		end
	end
	warn("[MatchManager] no loadable map (MapConfig entry with a matching folder in the map library)")
	return false
end

function MatchManager:ActiveCount(): number
	return activeCount
end

-- Is this layer id still a running match? A player carrying an id that answers false here is held by
-- nobody: `active` is written before the match claims anyone and dropped only once its teardown has
-- returned them, so anything outside it is a dead match's leftovers.
function MatchManager:IsLive(id: string?): boolean
	return typeof(id) == "string" and active[id] ~= nil
end

-- Live snapshot of every running match (for the world "Matches" board / debug). One entry per match:
-- its id, the shared map, current phase, the connected players' display names, and AI-racer count.
function MatchManager:GetActiveSnapshot(): { { id: string, mapName: string?, phase: string?, players: { string }, botCount: number } }
	local out = {}
	for id, match in active do
		local names: { string } = {}
		for _, p in match.players do
			if p.Parent == Players then
				table.insert(names, p.DisplayName)
			end
		end
		table.insert(out, { id = id, mapName = match.mapName, phase = match.phase, players = names, botCount = match.bots or 0 })
	end
	table.sort(out, function(a, b)
		return a.id < b.id
	end)
	return out
end

-- The live matches, for the dev commands (/skip, /endrace, /fastwin, /endmatch). MatchOf resolves
-- through the player's own layer attribute, so a spectator's ViewMatchId finds the match too.
function MatchManager:All(): { any }
	local out = {}
	for _, match in active do
		table.insert(out, match)
	end
	table.sort(out, function(a, b)
		return a.id < b.id
	end)
	return out
end

function MatchManager:MatchOf(player: Player): any?
	for _, attr in { MatchLayer.KART_ATTR, MatchLayer.VIEW_ATTR } do
		local id = player:GetAttribute(attr)
		if typeof(id) == "string" and id ~= "" and active[id] then
			return active[id]
		end
	end
	return nil
end

-- Load the shared race map if it isn't already (so callers — e.g. MatchDebug — can place karts on
-- the real track instead of the lobby). Returns true once a map is live.
function MatchManager:EnsureMapLoaded(): boolean
	return ensureMap()
end

function MatchManager:Begin(party: { players: { Player }, teams: { { number } }?, bots: number?, botTeamIds: { string }?, modeId: string?, teamSize: number?, mapName: string?, mapBallot: { string }? }): string?
	if not party or type(party.players) ~= "table" or #party.players == 0 then
		return nil
	end
	if activeCount >= MAX_CONCURRENT then
		warn("[MatchManager] at capacity — match request dropped")
		return nil
	end

	-- Never put a player who's already in a match into a second one: their kart would inherit the new
	-- layer while the old match still lists them, and the old match's teardown would despawn it out
	-- from under this one. Drop any already-in-match member (the queue path can't hit this, but the
	-- debug entrypoints can).
	local players: { Player } = {}
	local inParty: { [number]: boolean } = {}
	for _, p in party.players do
		local mid = p:GetAttribute("MatchId")
		if inParty[p.UserId] then
			warn(string.format("[MatchManager] %s listed twice in the party — ignoring the repeat", p.Name))
		elseif typeof(mid) == "string" and mid ~= "" then
			warn(string.format("[MatchManager] %s already in match %q — not starting a duplicate", p.Name, mid))
		else
			inParty[p.UserId] = true
			table.insert(players, p)
		end
	end
	if #players == 0 then
		return nil
	end
	-- A roster the grid cannot seat is the caller's bug, but the players pay for it: Match evicts the
	-- surplus back to the lobby, and being claimed and then dropped is worse than never being claimed.
	-- The winning map's own pad count still trims below this — it is not known until the vote resolves.
	while #players > RoundConfig.MaxPlayers do
		local dropped = table.remove(players)
		if dropped then
			inParty[dropped.UserId] = nil
			warn(string.format("[MatchManager] party of %d is over the %d-racer grid — %s left out",
				#party.players, RoundConfig.MaxPlayers, dropped.Name))
		end
	end

	-- Reset any player matchmaking straight out of the training area BEFORE the match spawns them:
	-- clears InTraining + the training kart + the go-back watcher. Otherwise the training kart lingers,
	-- InTraining skews the ability/lighting gates, and the go-back poll can despawn the race kart
	-- mid-match. The queue pads exclude training players, but /matchmaking and direct begins don't.
	for _, p in players do
		if TrainingService.isTraining(p) then
			TrainingService.leaveTraining(p)
		end
	end

	-- Teams are re-derived from the party that SURVIVED the filter above, never taken on trust: a
	-- caller's list can name someone we just dropped, or the same userId on two sides (which is one
	-- player racing against themselves). Everyone left over gets their own team, which is also the
	-- FFA case — `teams` empty means the caller never had sides in mind.
	local teams: { { number } } = {}
	local placed: { [number]: boolean } = {}
	for _, team in (type(party.teams) == "table" and party.teams or {}) :: { { number } } do
		local kept: { number } = {}
		for _, uid in team do
			if inParty[uid] and not placed[uid] then
				placed[uid] = true
				table.insert(kept, uid)
			end
		end
		if #kept > 0 then
			table.insert(teams, kept)
		end
	end
	for _, p in players do
		if not placed[p.UserId] then
			table.insert(teams, { p.UserId })
		end
	end

	-- A caller that names a map gets exactly that one on the ballot, and Match skips the Voting phase
	-- outright for a single-candidate ballot — that is how the tutorial starts on Desert with no vote.
	-- A caller may name the whole ballot (the tutorial) or a single map. Unknown ids are dropped
	-- rather than trusted — a ballot naming a map that does not load is a vote whose winner cannot
	-- be built, which surfaces as a match that dies after the countdown.
	local candidates: { string } = {}
	for _, name in (if type(party.mapBallot) == "table" then party.mapBallot else {}) :: { string } do
		if typeof(name) == "string" and MapConfig.Get(name) and not table.find(candidates, name) then
			table.insert(candidates, name)
		end
	end
	local ballotSource = if #candidates > 0 then "caller ballot" else nil
	if #candidates == 0 and typeof(party.mapName) == "string" then
		if MapConfig.Get(party.mapName) then
			candidates = { party.mapName }
			ballotSource = "caller mapName"
		else
			ballotSource = `caller mapName {party.mapName} is not a known map`
		end
	end
	if #candidates == 0 then
		candidates = pickCandidates()
		ballotSource = "picked from the library"
	end
	if #candidates == 0 then
		warn("[MatchManager] no loadable maps — match request dropped")
		return nil
	end
	-- WHY THIS BALLOT. A healthy ballot is the common case and says nothing in a live server. The two
	-- ways it goes wrong stay loud, because both are indistinguishable from a broken vote from the
	-- outside and only ever show up on a server nobody can attach a Studio session to: a
	-- one-candidate ballot skips the vote outright (Match), and a library that could not load every
	-- configured map silently shrinks the pool.
	local loadable, configured = #loadableNames(), #MapConfig.GetAll()
	local ballotLine = string.format("[MatchManager] ballot (%s): {%s} | %d of %d configured map(s) loadable",
		tostring(ballotSource), table.concat(candidates, ", "), loadable, configured)
	if #candidates <= 1 then
		warn(ballotLine .. "  <-- SINGLE CANDIDATE: the vote is SKIPPED")
	elseif loadable < configured then
		warn(ballotLine .. "  <-- MAPS MISSING from the library")
	else
		Log.print(ballotLine)
	end
	local slotIndex, slotOffset = allocSlot()

	counter += 1
	local id = "M" .. counter

	-- ONE idempotent release, called by both the normal end and the run-error path. It used to be two
	-- copies of the same three lines, and freeing an arena slot TWICE is not harmless: the second free
	-- hands out a slot a later match is already loaded into, and two arenas at one offset puts two
	-- matches in the same coordinates — exactly what the slot system exists to prevent. Reachable
	-- because teardown calls onEnd unprotected, so anything throwing in there (RematchService.close)
	-- surfaces as run() throwing, after the slot was already given back.
	local released = false
	local function release()
		if released then
			return
		end
		released = true
		if active[id] then
			active[id] = nil
			activeCount -= 1
		end
		MatchManager:ReleaseArena(id) -- no-op once the match's own teardown has done it
		freeSlot(slotIndex)
		-- After freeSlot: a rematch relaunches straight into the slot this match just gave up.
		RematchService.close(id)
	end

	local match = Match.new(id, players, candidates, teams, function(m)
		release()
		Log.print(`[MatchManager] match {m.id} ended ({activeCount} active)`)
	end, party.bots, slotOffset, party.botTeamIds, party.modeId)
	-- Debug isolation runs (MatchDebug.startSplit) are one player per match on purpose; everything
	-- else has to have someone to race, or Match calls itself off.
	match.soloOk = party.solo == true
	-- An admin sweeping the lobby into a race nobody asked for must not cost them a streak they earned
	-- in matches they chose. Losing is still recorded everywhere else; only the reset is skipped.
	match.keepStreak = party.keepStreak == true
	active[id] = match
	activeCount += 1
	-- NO REMATCH FOR THE TUTORIAL. "Play that again" is the wrong offer at the end of a first race:
	-- the point of it is to reach the actual game, and the lessons only run once anyway (Tutorial.Done
	-- is set at launch), so a rematch would replay the race with the coaching silent.
	--
	-- Opening no session is the whole mechanism — RematchBarController already draws its authored
	-- `UnavailableAndLeave` variant when there is nothing to replay, so this needs no client change and
	-- no new state: the end screen simply shows Leave.
	if party.modeId ~= TutorialConfig.ModeId then
		RematchService.open(id, players, {
			modeId = party.modeId,
			teamSize = party.teamSize,
			teams = teams,
			bots = party.bots,
			botTeamIds = party.botTeamIds,
		})
	end
	MatchLog.event(id, "begin — %d player(s), %d bot(s), slot %d, ballot {%s} (%d active)",
		#players, party.bots or 0, slotIndex, table.concat(candidates, ", "), activeCount)

	task.spawn(function()
		local ok, err = pcall(match.run)
		if not ok then
			warn(`[MatchManager] match {id} error: {err}`)
			release() -- run() throwing outside its own teardown would strand the session
		end
	end)
	return id
end

function MatchManager:Init()
	-- Ensure the race/lap remotes exist even though the legacy RoundService/LapService are
	-- disabled in the lobby place (they'd otherwise be created lazily on first fire).
	for _, name in
		{
			"RoundPhase", "Countdown", "Scoreboard", "KartDriveEnable", "MatchInfo", "LapUpdated",
			"RacePositions", "RacerFinished", "LapRejected",
			-- Sudden death, and the full-screen VICTORY / DEFEAT / OVERTIME / +1 LAP banners. Both are
			-- fired late in a match (or never), and RaceBannerController connects them at startup.
			"RaceOvertime", "ShowBanner",
			-- Victory podium cinematic: the client WinnerShowcaseController + WinStatsController attach
			-- OnClientEvent listeners at startup; pre-create it here (RoundService:Init, which normally
			-- makes it, is disabled in the lobby) so their WaitForChild doesn't infinite-yield in Start.
			"WinnerShowcase",
			-- Client → server: fired when a player has locked their whole loadout, so Selection can end
			-- early once everyone's ready instead of always burning the full SelectionTime.
			"SelectionReady",
			-- The loading gate (Match.awaitMapLoaded): clients ack the arena once it has streamed in
			-- around the grid, and the server reports back how many it is still holding for.
			"MapLoaded", "MatchLoadProgress",
			-- Per-match vote remotes (VoteSession): created here so clients attach their listeners at
			-- startup, before the first match's OpenVote fires.
			"OpenVote", "VoteUpdated", "VoteResolved", "VoteHurry", "CastVote",
			-- Leave, pressed on the win screen: get me out of this match NOW rather than at the end of
			-- PostRace (see Start).
			"MatchExit",
			-- Duo (driver / gunner) role pick, opened at the head of Selection by DuoMode.
			"DuoRoleOpen", "DuoRolePick", "DuoRoleState",
		}
	do
		Network.getRemoteEvent(name)
	end
end

function MatchManager:Start()
	-- Warm the AI identity pool for the whole server, not just from the first match. It is web-backed
	-- (friends + account lookups) and BotDriver.take() never yields, so a bot that spawns against a
	-- dry pool gets a generated name and NO avatar — permanently, because renaming it mid-race would
	-- be worse. Started here, it is ready long before anyone reaches a grid.
	Import("BotDriver").prewarm()

	-- THE RESYNC. Every controller that bows out under BootGate — the ability picker, the match camera,
	-- the vote — asks for the live phase again the moment the boot screen leaves, and until now nobody
	-- answered: a client whose boot outlasted the Selection broadcast simply never got a picker or a
	-- camera. Costs one FireClient to one player; the match refuses anyone who is not in it.
	local syncLimit = RateLimit.New(4)
	Network.OnServerEvent("RoundPhaseSyncRequest"):Connect(function(player)
		if not syncLimit:CheckRate(player) then
			return
		end
		local match = self:MatchOf(player)
		if match and match.resync then
			match.resync(player)
		end
	end)

	-- No payload to validate: the match is resolved from the caller's own layer attribute, and the
	-- match itself refuses anything but PostRace. Rate-limited anyway — it despawns a kart and pivots
	-- a character, so it is not free to spam.
	local exitLimit = RateLimit.New(2)
	Network.OnServerEvent("MatchExit"):Connect(function(player)
		if not exitLimit:CheckRate(player) then
			return
		end
		local match = self:MatchOf(player)
		if match and match.releasePlayer and match.releasePlayer(player) then
			RematchService.drop(player)
			Import("MatchHost").leave(player) -- no-op unless this is the reserved server hosting the match
		end
	end)
end

return MatchManager
