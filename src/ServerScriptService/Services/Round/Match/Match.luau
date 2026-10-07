--@title: Match
--[[@description:
	One instanced race on its OWN map instance ("arena slot"), driven by MatchManager: Voting →
	Selection → Loading → Countdown → Racing → PostRace, then payout and teardown. Every round/lap/vote
	event is FireClient'd to THIS match's members only, so the shared HUDs work per-layer unchanged.
	A series mode (MatchModes.bestOf) repeats Selection → Countdown → Racing → result on the same
	arena until a side has the rounds; only the last one pays out and tears down.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Services = ServerScriptService.Services

local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local RoundConfig = require(Config.RoundConfig)
local MapConfig = require(Config.MapConfig)
local DuoConfig = require(Config.DuoConfig)
local MatchModes = require(Config.MatchModes)
local TutorialConfig = require(Config.TutorialConfig)
local Rewards = require(Config.Rewards)
local VoltDropConfig = require(Config.VoltDropConfig)
local Progression = require(Config.Progression)
local RankConfig = require(Config.RankConfig)
local PriceConfig = require(Config.PriceConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local MapService = Import("MapService")
local GridCamera = Import("GridCamera")
local KartProgress = Import("KartProgress")
local WatchDog = Import("WatchDog")
local RaceVolts = Import("RaceVolts")
local ItemStats = Import("ItemStatsService")
local KartWager = Import("KartWager")
local QuestService = Import("QuestService")
local BadgeService = Import("BadgeService")
local KartService = require(Services.KartService.Main)
local PlayerRider = require(Services.KartService.Lifecycle.PlayerRider)
local DataService = Import("DataService")
local LobbySpawnService = Import("LobbySpawnService")
local MatchLayer = require(Shared.MatchLayer)
local MatchScene = require(Shared.MatchScene)
local KartPlacement = require(Shared.Kart.Util.KartPlacement)
local AbilitySweep = require(Shared.Abilities.Util.AbilitySweep)
local LapTracker = Import("LapTracker")
local BotDriver = Import("BotDriver")
local BotSkill = Import("BotSkill")
local RoadPath = Import("Scripts/RoadPath")
local FlagMarshal = Import("FlagMarshal")
local PodiumShowcase = Import("PodiumShowcase")
local ShowcasePrep = Import("ShowcasePrep")
local MatchLog = Import("MatchLog")
local HubRemotes = Import("HubRemotes")
local VoteSession = Import("VoteSession")
local Series = Import("Series")
local DuoMode = Import("DuoMode")
local BanVote = Import("BanVote")
local Analytics = Import("Analytics")
local AnalyticsConfig = require(Config.AnalyticsConfig)
local RematchService = Import("RematchService")

-- Voting is deliberately absent: a single-candidate ballot skips the phase, so MapChosen reports it.
local FUNNEL_STEP_BY_PHASE = {
	[Enums.Phase.Selection] = "GridSelection",
	[Enums.Phase.Loading] = "MapLoaded",
	[Enums.Phase.Countdown] = "CountdownStart",
	[Enums.Phase.Racing] = "RaceStart",
	[Enums.Phase.PostRace] = "ResultsSeen",
}

-- WHO THIS RACE WAS AGAINST. Nothing else in analytics can tell an AI grid from a lobby full of
-- people: the Match funnel's three dimensions are spent on device/teamSize/mapName, and RaceFinished's
-- on map/kart/won. Fired at the lights and again at the flag with the SAME label, so the drop between
-- them is finish rate per kind of field.
local MATCH_FIELD_EVENT = "MatchField"
local FIELD = table.freeze({ humans = "humans", mixed = "mixed", solo = "solo-bots" })

-- Grace between firing WinnerShowcase (clients release local kart control) and the server planting
-- the podium poses, so the anchored Body CFrame is what the now-frozen clients see.
local SHOWCASE_FREEZE_LEAD = 0.25

-- The lead must cover the banner's whole reveal AND the tail of its 3.9s sting, or the showcase cue
-- lands under it and the end of a race sounds like three cues at once.
local RESULT_BANNER_DELAY = 0.35
local RESULT_BANNER_LEAD = 3.9

-- Past LobbySpawnService's own settle window, so a landing still waiting on the floor to stream is
-- not reported as a loss.
local HOME_ASSERT_DELAY = 8

-- Must be a kart with a MODEL ("Default" is a stat preset with none). Mirrors Lifecycle/Spawn.
local FALLBACK_KART = "Kart5"

local BOT_VOTE_WARMUP = 4
local PREFETCH_TIMEOUT = 6
-- Dropping the focus on the frame the character is welded 100k studs away leaves the client's
-- streaming centre chasing a position it hasn't received, so the driver arrives before the ground.
local STREAM_HOLD_AFTER_SPAWN = 5

local Match = {}

-- This server's live ranked/normal split since boot (per-profile lifetime counts are on the profile).
Match.Played = { ranked = 0, normal = 0 }

-- Lap credit is a float (an outnumbered side's laps are multiplied), so "level" is a tolerance.
local CREDIT_EPS = 1e-4
-- The concede bands were tuned against a 30s sudden death; the hidden cap is longer.
local OVERTIME_CONCEDE_SPAN = 30

-- WHAT COUNTS AS A TIE IS PER MODE: FFA ties on the top lap count, a team mode on the sides' TOTAL
-- lap credit (scoredWinnerTeam) — reading teams as "two racers share the top lap" sends an already-won
-- team into sudden death against itself. Zero laps anywhere is a no-result, never a tie.
local function overtimeContenders(
	results: { any },
	isFFA: boolean,
	teamOf: { [number]: number },
	lapCredit: { [number]: number }
): { number }?
	if (RoundConfig.OvertimeDuration or 0) <= 0 then
		return nil
	end
	if isFFA then
		local best = 0
		for _, entry in results do
			best = math.max(best, entry.lap or 0)
		end
		if best <= 0 then
			return nil
		end
		local tied = {}
		for _, entry in results do
			if (entry.lap or 0) == best then
				table.insert(tied, entry.userId)
			end
		end
		return if #tied >= 2 then tied else nil
	end
	local score: { [number]: number } = {}
	for _, entry in results do
		local ti = teamOf[entry.userId]
		if ti then
			score[ti] = (score[ti] or 0) + (lapCredit[entry.userId] or 0)
		end
	end
	local best = 0
	for _, s in score do
		best = math.max(best, s)
	end
	if best <= 0 then
		return nil
	end
	local level: { [number]: boolean } = {}
	local sides = 0
	for ti, s in score do
		if math.abs(s - best) <= CREDIT_EPS then
			level[ti] = true
			sides += 1
		end
	end
	if sides < 2 then
		return nil
	end
	local contenders = {}
	for _, entry in results do
		if level[teamOf[entry.userId] or 0] then
			table.insert(contenders, entry.userId)
		end
	end
	return if #contenders >= 2 then contenders else nil
end

-- slotOffset is this match's arena-slot translation; modeId == DuoConfig.ModeId splits each team into
-- a driver + back-seat gunner (see DuoMode).
function Match.new(id: string, players: { Player }, candidates: { string }, teams: { { number } }, onEnd: (any) -> (), botCount: number?, slotOffset: Vector3?, botTeamIds: { string }?, modeId: string?)
	local self = { id = id }
	local fillBots = botCount or 0
	self.players = players
	self.modeId = modeId -- RankGuard asks it whether admin commands may touch this match
	self.bots = fillBots
	self.phase = nil :: string?
	self.kartUnlockWatch = nil :: RBXScriptConnection?
	self.mapName = nil :: string?

	-- The field this race actually ran, latched at the lights (see phase). nil until then.
	local fieldTag: string? = nil
	local fieldHumans = 0

	local mapHandle: any = nil
	local releaseMarshal: (() -> ())? = nil -- set only on a SHARED arena: the rig is a per-match copy
	local releaseProps: (() -> ())? = nil

	local teamOf: { [number]: number } = {}
	local teamRoster: { [number]: { number } } = {}
	local teamStartSize: { [number]: number } = {}
	for ti, team in teams do
		teamRoster[ti] = table.clone(team)
		teamStartSize[ti] = #team
		for _, uid in team do
			teamOf[uid] = ti
		end
	end

	-- Bots are team members, not scenery. Their owner ids don't exist until the grid is built, but
	-- their SIDES are known now (botTeamIds is "T1"/"T2"/… per bot), and the team shape has to be
	-- right before the first player kart is tagged — teamTagFor runs during grid assignment. A side
	-- made only of bots gets its roster here, so `teams` holding just the human is not read as FFA.
	local fieldSkill: number? = nil
	if fillBots > 0 then
		-- The AI racers' names + avatars come off real accounts, fetched over the web. Started here,
		-- a whole vote and selection before the grid exists, so the pool is warm by the time it does.
		BotDriver.prewarm()
		-- HOW HARD THIS FIELD IS, decided here and never revisited: BotSkill is how these players have
		-- been finishing lately, and every bot's tier is rolled around it. Difficulty is a grid chosen
		-- before the lights rather than something the governor does to them mid-corner.
		fieldSkill = BotSkill.forField(players, modeId)
		BotDriver.setSkill(id, fieldSkill, BotSkill.strongKitUnlocked(players))
	end
	local botTeamIndex: { number } = {}
	-- HOW MANY BOTS EACH SIDE IS OWED, before any of them exists. Their owner ids are only handed out
	-- at spawnGrid, so until then teamRoster holds nothing for a side made only of AI — and every head
	-- count read that as a side that had gone quiet. contestLost saw one live side out of two and
	-- called the match off inside the first poll of the vote, which is every bot-filled match dying
	-- before it ever reached a grid. Counted here, spent by teamSizeNow as the roster fills.
	local botSeats: { [number]: number } = {}
	for i, tag in (botTeamIds or {}) do
		local ti = tonumber(tag:match("^T(%d+)$"))
		botTeamIndex[i] = ti or 0
		if ti then
			teamRoster[ti] = teamRoster[ti] or {}
			teamStartSize[ti] = (teamStartSize[ti] or 0) + 1
			botSeats[ti] = (botSeats[ti] or 0) + 1
		end
	end

	local sideCount = 0
	for _ in teamRoster do
		sideCount += 1
	end
	MatchLog.event(id, "grid: %d human(s) + %d bot(s) across %d side(s), mode=%s",
		#players, fillBots, sideCount, tostring(modeId))
	if #players + fillBots < 2 then
		MatchLog.warn(id, "this grid has nothing to race — it will be called off at the first phase."
			.. " Whoever launched it sent no AI fill")
	end

	-- A lap is worth (biggest rival side / your side), scaled as the lap LANDS rather than at the
	-- buzzer, and never below 1.
	local lapCredit: { [number]: number } = {}
	-- Never reset between rounds: the payout's lap gate is for the match, not its last round.
	local matchLaps: { [number]: number } = {}
	local overtakeXp: { [number]: number } = {}
	-- Point-to-point map: a run only banks at the far end, so a field that never gets there earns no
	-- lap credit at all. Read by scoredWinnerTeam.
	local sprintMap = false
	-- A bot has no profile, so the win screen reads its kart/name/face from here.
	local botKartIds: { [number]: string } = {}
	local botUsers: { [number]: string } = {}
	local botAvatars: { [number]: number } = {}

	-- A bot never disconnects, so it always counts present: absent would pay its teammate the
	-- outnumbered multiplier for a partner sitting right there on the track.
	local function teamSizeNow(teamId: number): number
		local n = 0
		local seated = 0
		for _, uid in teamRoster[teamId] or {} do
			if uid < 0 then
				seated += 1
				n += 1
			else
				local p = Players:GetPlayerByUserId(uid)
				if p and p.Parent == Players then
					n += 1
				end
			end
		end
		-- Bots owed but not yet handed out, netted against the seated ones so none is counted twice.
		return n + math.max((botSeats[teamId] or 0) - seated, 0)
	end

	-- Measured against the BIGGEST rival side, not the sum of everyone else.
	local function teamMultiplier(teamId: number?): number
		local mine = if teamId then teamSizeNow(teamId) else 0
		if mine <= 0 then
			return 1
		end
		local biggest = 0
		for ti in teamRoster do
			if ti ~= teamId then
				biggest = math.max(biggest, teamSizeNow(ti))
			end
		end
		return math.max(1, biggest / mine)
	end

	-- Sides, not karts: a 2v2 whose whole red side quits is two team-mates driving alone, which a head
	-- count of the grid cannot see.
	local function sidesAlive(): (number, number)
		local alive, total = 0, 0
		for ti in teamRoster do
			total += 1
			if teamSizeNow(ti) > 0 then
				alive += 1
			end
		end
		return alive, total
	end

	local function contestLost(): boolean
		local alive, total = sidesAlive()
		return total >= 2 and alive < 2
	end

	-- The one side still standing, or nil while it is still a race. What a walkover is settled on.
	local function lastSideStanding(): number?
		local alive, total = sidesAlive()
		if total < 2 or alive ~= 1 then
			return nil
		end
		for ti in teamRoster do
			if teamSizeNow(ti) > 0 then
				return ti
			end
		end
		return nil
	end

	-- Every rival side walked out: the survivors take the match whatever the lap credit says. The
	-- quitters pay through LeavePenalty instead.
	local walkoverTeam: number? = nil

	-- MatchManager expands FFA into one team per player, so an all-singleton roster IS FFA. Measured
	-- over the FULL sides (bots included), or a 2v2 against AI reads as FFA and loses team colours.
	local isFFA = true
	for _, size in teamStartSize do
		if size > 1 then
			isFFA = false
			break
		end
	end
	local function teamTagFor(userId: number): string
		return if isFFA then "FFA" else "T" .. tostring(teamOf[userId] or 0)
	end

	-- Can this match stake a personal kart? Same shape test RoundService uses (KartWager.duelShape).
	local biggestTeam = 0
	for _, team in teams do
		biggestTeam = math.max(biggestTeam, #team)
	end
	local isDuel = KartWager.duelShape(#players, #teams, biggestTeam, fillBots)

	-- Admin chat command overrides (/skip, /endrace, /fastwin, /endmatch), each consumed by the phase
	-- that acts on it so PostRace still plays at full length after a rushed race.
	local dev = { skip = false, rush = false, endRace = false, abort = false, winnerId = nil :: number? }
	self.dev = dev

	-- BEST OF N (docs/series-mode.md). nil for an ordinary one-race match.
	local mode = if modeId then MatchModes.byId(modeId) else nil
	local series = if MatchModes.rounds(mode) > 1 then Series.new(modeId) else nil
	local function roundNo(): number
		return if series then series.round else 1
	end

	-- The side TutorialConfig.RoundResults hands `round` to, given the player's own side; nil = raced honestly.
	local function scriptedTeamFor(round: number, mine: number): number?
		local want = (TutorialConfig.RoundResults or {})[round]
		if want == nil then
			return nil
		end
		if want then
			return mine
		end
		for ti in teamRoster do
			if ti ~= mine then
				return ti
			end
		end
		return nil
	end

	-- A resumed tutorial banks the rounds already played as scripted, so it still ends the way the script does.
	local resumer = players[1]
	if series and modeId == TutorialConfig.ModeId and resumer and teamOf[resumer.UserId] then
		local startRound = Import("TutorialService").resumeRound(resumer)
		for _ = 2, math.min(startRound, series.rounds) do
			series.credit(scriptedTeamFor(series.round, teamOf[resumer.UserId]))
			series.round += 1
		end
	end
	-- Build-once work keys off this, not round 1: a resumed tutorial opens on round 2 with no grid built.
	local openingRound = roundNo()
	-- PostRace is the win screen only once the series is done: leaving a ROUND result is still walking
	-- out of a live match.
	local function onWinScreen(): boolean
		return self.phase == Enums.Phase.PostRace and (series == nil or series.over())
	end
	-- The SIDE's combined lap credit that ends the race early; the clock stays the cap under it.
	local lapGoal: number? = mode and mode.lapGoal
	local function racerLapGoal(): number?
		return if lapGoal and lapGoal > 1 then math.ceil(lapGoal / ((mode and mode.teamSize) or 1)) else lapGoal
	end
	local function sideCredit(side: number?): number
		local total = 0
		for uid, ti in teamOf do
			if ti == side then
				total += lapCredit[uid] or 0
			end
		end
		return total
	end
	-- Each kart's LapGoal is its share (bot fade, Tab), SideLapGoal/SideLaps what the side races to.
	local function stampGoal(kart: Instance, userId: number)
		kart:SetAttribute("LapGoal", racerLapGoal())
		kart:SetAttribute("SideLapGoal", lapGoal)
		kart:SetAttribute("SideLaps", if lapGoal then math.floor(sideCredit(teamOf[userId]) + 0.5) else nil)
	end

	-- Each racer's start-pad floor, for the on-death respawn (so a fall/death isn't a DNF).
	local spawnFloors: { [number]: CFrame } = {}
	-- ...and each bot's, so a later round re-parks the same AI field instead of spawning a second one.
	local botFloors: { [number]: CFrame } = {}
	local spawnTeamTag: { [number]: string } = {}
	local lastSpawnKart: { [number]: string } = {} -- so a mid-Selection swap re-spawns
	local lastSpawnModelSkin: { [number]: string } = {} -- the model skin they raced in; the 1v1 stake
	local gridSpawned = false
	-- MapLoaded acks are collected from the start of the match, not just while the gate is open: most
	-- clients stream the track during Selection and ack there.
	local mapLoaded: { [number]: boolean } = {}

	-- A REMATCH BEGINS BEFORE THIS MATCH HAS FINISHED TEARING DOWN and takes the same people; teardown
	-- works per PLAYER, so without this it despawns the new match's kart and clears the id it just set.
	local function stillOurs(p: Player): boolean
		local mid = p:GetAttribute(MatchLayer.KART_ATTR)
		return mid == nil or mid == "" or mid == id
	end

	local function members(): { Player }
		local out = {}
		for _, p in players do
			if p.Parent == Players then
				table.insert(out, p)
			end
		end
		return out
	end

	-- Before the grid exists, the roster it WILL have; after, the karts really on the track — which
	-- also excludes a player whose kart failed to spawn. A member with no kart is not an opponent.
	local function racersOnTrack(): number
		if not gridSpawned then
			return #members() + fillBots
		end
		local n = 0
		local kf = MatchScene.kartsFolder(id)
		if kf then
			for _, m in kf:GetChildren() do
				if m:IsA("Model") then
					n += 1
				end
			end
		end
		return n
	end

	-- self.soloOk exempts a match from needing an opponent — only the isolation debug tools want that.
	local function abandoned(): boolean
		if #members() == 0 then
			return true
		end
		if self.soloOk then
			return false
		end
		if contestLost() then
			return true
		end
		return racersOnTrack() < 2
	end

	-- Not "is the grid empty" but "has it STAYED empty": a kart is destroyed and rebuilt on every death,
	-- fall, /unstuck and Selection swap, so this must outlast a LoadCharacter round-trip.
	local ABANDON_GRACE = 6
	local abandonSince: number? = nil
	local function thinFor(): number
		return if abandonSince then os.clock() - (abandonSince :: number) else 0
	end
	local function abandonedForReal(): boolean
		if #members() == 0 then
			return true
		end
		-- A side going dark is not a dip: nobody rebuilds a player who left, so skip the grace.
		if not self.soloOk and contestLost() then
			return true
		end
		if not abandoned() then
			if abandonSince then
				MatchLog.event(id, "grid recovered after %.1fs — %d racer(s) back on track",
					os.clock() - (abandonSince :: number), racersOnTrack())
				abandonSince = nil
			end
			return false
		end
		local now = os.clock()
		if not abandonSince then
			abandonSince = now
			-- Logged when the grid THINS, not when the abort fires: by then the picture has moved on.
			MatchLog.event(id, "grid thinned — %d kart(s) on track, %d member(s), %d bot(s) alive; %ds to abort",
				racersOnTrack(), #members(), #BotDriver.roster(id), ABANDON_GRACE)
		end
		return now - (abandonSince :: number) >= ABANDON_GRACE
	end

	local function layerAttr(p: Player, name: string): string
		local v = p:GetAttribute(name)
		return if typeof(v) == "string" then v else ""
	end

	-- Racers carry ViewMatchId too, so a watcher is the one with no MatchId of its own (same test
	-- ZoneService uses for Zone.Spectate).
	local function watchers(): { Player }
		local out = {}
		for _, p in Players:GetPlayers() do
			if layerAttr(p, MatchLayer.VIEW_ATTR) == id and layerAttr(p, MatchLayer.KART_ATTR) == "" then
				table.insert(out, p)
			end
		end
		return out
	end

	local function send(remoteName: string, payload: any)
		for _, p in members() do
			-- Teardown's last phase() must not reach someone the rematch has already put on a new grid.
			if stillOurs(p) then
				Network:FireClient(remoteName, p, payload)
			end
		end
	end

	-- End-of-race presentation only: mid-match phases drive participant-only UI (vote, pickers).
	local function sendViewers(remoteName: string, payload: any)
		send(remoteName, payload)
		for _, p in watchers() do
			Network:FireClient(remoteName, p, payload)
		end
	end

	local function racerName(entry: any): string
		local p = Players:GetPlayerByUserId(entry.userId)
		return if p then p.DisplayName else (botUsers[entry.userId] or entry.user or "A racer")
	end

	-- FIND-only, never MatchScene.scene(): that is create-or-get, and teardown phases Intermission
	-- AFTER destroying the scene — asking there would resurrect it as a ghost match on the board.
	local function sceneFolder(): Folder?
		local root = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
		local f = root and root:FindFirstChild(MatchScene.sceneId(id))
		return if f and f:IsA("Folder") then f :: Folder else nil
	end

	-- THE SERIES, ONTO THE SCENE. A watcher receives no mid-match phase packet -- those drive
	-- participant-only UI -- so the count reaches them the way the race clock does, off the folder that
	-- replicates to everyone the match is streamed to. Every side is stamped, zeroes included: a plate
	-- reading a missing attribute cannot tell "no points yet" from "not published".
	local function publishSeriesScene()
		if not series then
			return
		end
		local scene = sceneFolder()
		if not scene then
			return
		end
		scene:SetAttribute("SeriesRound", series.round)
		scene:SetAttribute("SeriesRounds", series.rounds)
		scene:SetAttribute("SeriesNeeded", series.needed)
		scene:SetAttribute("SeriesOver", series.over())
		scene:SetAttribute("SeriesLapGoal", lapGoal)
		for sideId in teamRoster do
			scene:SetAttribute("SeriesWins" .. tostring(sideId), series.winsFor(sideId))
		end
	end

	-- Answers the replay a client asks for on BootGate.onRelease, having bowed out of the phase it
	-- missed. The REMAINING time is replayed, never the original duration.
	local lastPhase: { name: string, duration: number?, data: any?, at: number }? = nil
	-- Forward-declared: the resync above re-deals a live ban/map vote, both built far below here.
	local ban = nil
	local liveVote = nil

	local function phase(name: string, duration: number?, data: any?, includeWatchers: boolean?)
		self.phase = name
		lastPhase = { name = name, duration = duration, data = data, at = os.clock() }
		MatchLog.event(id, "phase: %s%s", name, if duration then (" (" .. tostring(duration) .. "s)") else "")
		-- ROUND ONE ONLY: a funnel step is a gate passed once (docs/analytics), and a series passing the
		-- same five three times reports a funnel nobody can drop out of.
		local funnelStep = if roundNo() == 1 then FUNNEL_STEP_BY_PHASE[name] else nil
		if funnelStep then
			for _, p in members() do
				Analytics.funnel(p, "Match", funnelStep, { mapName = self.mapName })
			end
		end
		-- Read once, at the lights: by the flag the quitters are gone, and a 1v1 whose opponent left
		-- would report as an AI grid it never was. Overtime re-enters Racing, hence the latch.
		if name == Enums.Phase.Racing and fieldTag == nil then
			local field = members()
			fieldHumans = #field
			fieldTag = if fillBots == 0 then FIELD.humans elseif fieldHumans <= 1 then FIELD.solo else FIELD.mixed
			for _, p in field do
				Analytics.custom(p, MATCH_FIELD_EVENT, fieldHumans, { modeId or "?", fieldTag, "start" })
			end
		end
		-- After ResultsSeen: the offer only reaches a player once the win screen is up, and a round
		-- result mid-series is not that screen.
		if name == Enums.Phase.PostRace and not (series and not series.over()) then
			RematchService.offer(id)
		end
		-- Spectators receive no mid-match RoundPhase, so their HUD reads phase + clock off the scene
		-- folder, which replicates to anyone the match is streamed to.
		local scene = sceneFolder()
		if scene then
			-- Constant for the match's life, written every phase because this is the one place that
			-- reliably has both the scene and `modeId`.
			if scene:GetAttribute("Map") ~= self.mapName then
				scene:SetAttribute("Map", self.mapName)
			end
			if scene:GetAttribute("Mode") ~= modeId then
				scene:SetAttribute("Mode", modeId)
			end
			scene:SetAttribute("Phase", name)
			local endsAt = if name == Enums.Phase.Racing and duration
				then workspace:GetServerTimeNow() + duration
				else nil
			scene:SetAttribute("RaceEndsAt", endsAt)
			-- The release INSTANT, not a tick, so a spectator tuning in on "2" picks it up at 2. It
			-- must survive into Racing: the openings anchored to it run a few seconds past GO.
			if name == Enums.Phase.Countdown then
				scene:SetAttribute("CountdownEndsAt",
					if duration then workspace:GetServerTimeNow() + duration else nil)
			elseif name ~= Enums.Phase.Racing then
				scene:SetAttribute("CountdownEndsAt", nil)
			end
			scene:SetAttribute("Overtime", nil) -- sudden death is raised inside Racing; any edge ends it
			publishSeriesScene()
		end
		-- ReplicatedFirst's loading screen runs before ReplicatedStorage has replicated, so an
		-- attribute is the only channel it can hear the phase on.
		for _, p in members() do
			p:SetAttribute("MatchPhase", name)
		end
		-- Rides EVERY phase rather than its own remote, so a resync replays it with its phase -- and the
		-- goal with it: the series plate is raised at Selection and has to letter its rule line there,
		-- a countdown before the phase that used to be the first to carry one.
		if series or lapGoal then
			data = data or {}
			data.lapGoal = lapGoal
			if series then
				data.series = series.payload()
			end
		end
		local payload = { phase = name, duration = duration, data = data }
		if includeWatchers then
			sendViewers("RoundPhase", payload)
		else
			send("RoundPhase", payload)
		end
	end

	-- Hold until every member's client reports in, or until each is past the dress ceiling HubRemotes
	-- counts from their OWN join — this runs up to three times, so a per-hold ceiling would stack.
	local function awaitDressedClients(what: string?)
		local startedAt = os.clock()
		local announced = false
		while true do
			local waiting: { string } = {}
			local holding = false
			for _, p in members() do
				if not HubRemotes.clientReady(p) then
					table.insert(waiting, p.Name)
					holding = holding or HubRemotes.awaitingDress(p)
				end
			end
			if #waiting == 0 then
				if os.clock() - startedAt > 0.3 then
					MatchLog.event(id, "held %s %.1fs for the party's clients — all ready now",
						tostring(what or "the grid"), os.clock() - startedAt)
				end
				return
			end
			if not holding then
				MatchLog.warn(id, "starting %s with %d client(s) past their dress ceiling and still"
					.. " loading (%s); they get the resync instead (held %.1fs)",
					tostring(what or "the grid"), #waiting, table.concat(waiting, ", "),
					os.clock() - startedAt)
				return
			end
			if not announced then
				announced = true
				MatchLog.event(id, "holding %s for %d client(s) still on their boot screen: %s",
					tostring(what or "the grid"), #waiting, table.concat(waiting, ", "))
			end
			task.wait(0.25)
		end
	end

	-- Replay the live phase to ONE player, on their RoundPhaseSyncRequest.
	function self.resync(p: Player)
		local last = lastPhase
		if not last or teamOf[p.UserId] == nil then
			return
		end
		local left = if last.duration then math.max(0, last.duration - (os.clock() - last.at)) else nil
		Network:FireClient("RoundPhase", p, { phase = last.name, duration = left, data = last.data })
		-- The phase alone cannot restore the ban screen: the client declines to open the picker while
		-- data.ban is set, waiting on a packet already sent once.
		if ban and last.name == Enums.Phase.Selection then
			ban.reopenFor(p)
		end
		if liveVote and last.name == Enums.Phase.Voting then
			liveVote.syncTo(p)
		end
		MatchLog.trace(id, "resynced %s to %s (%ss left)", p.Name, last.name,
			if left then string.format("%.0f", left) else "-")
	end

	-- Per PLAYER, not per step: teardown's step() pcall still let a throw on the first player skip
	-- everyone after them.
	local function forEachPlayer(list: { Player }, what: string, fn: (Player) -> ())
		for _, p in list do
			local ok, err = pcall(fn, p)
			if not ok then
				MatchLog.warn(id, "%s failed for %s: %s", what, p.Name, tostring(err))
			end
		end
	end
	-- Same guarantees, run CONCURRENTLY and under a ceiling. For a step whose per-player work yields on
	-- something outside our control -- destroyKart calls LoadCharacter, which waits on the avatar fetch --
	-- serialized means the whole grid waits for the SUM of everyone's wait before anyone is sent home.
	local function forEachPlayerAsync(list: { Player }, what: string, timeout: number, fn: (Player) -> ())
		local pending = #list
		if pending == 0 then
			return
		end
		local done: { [Player]: true } = {}
		for _, p in list do
			task.spawn(function()
				local ok, err = pcall(fn, p)
				if not ok then
					MatchLog.warn(id, "%s failed for %s: %s", what, p.Name, tostring(err))
				end
				done[p] = true
				pending -= 1
			end)
		end
		local deadline = os.clock() + timeout
		while pending > 0 and os.clock() < deadline do
			task.wait(0.05)
		end
		if pending > 0 then
			local late: { string } = {}
			for _, p in list do
				if not done[p] then
					table.insert(late, p.Name)
				end
			end
			MatchLog.warn(id, "%s still running after %.0fs for %s -- going home without waiting on it",
				what, timeout, table.concat(late, ", "))
		end
	end

	-- The flag carries the match id, not `true`: a rematch starts while this match is still tearing
	-- down, and AbilityService only honours a lock naming the player's CURRENT match.
	local function lockAbilities(locked: boolean)
		forEachPlayer(players, "lockAbilities", function(p)
			if locked then
				p:SetAttribute("AbilitiesLocked", id)
			elseif p:GetAttribute("AbilitiesLocked") == id then
				p:SetAttribute("AbilitiesLocked", nil)
			end
		end)
	end

	local function setLayer(active: boolean)
		forEachPlayer(players, "setLayer", function(p)
			if active then
				-- Anything still on the player when this race claims them is by definition stale.
				p:SetAttribute("AbilitiesLocked", nil)
				p:SetAttribute(MatchLayer.VIEW_ATTR, id)
				p:SetAttribute(MatchLayer.KART_ATTR, id) -- read by kart spawn
			else
				-- Each attribute tested on its own: a spectator's view layer is not their match layer.
				if p:GetAttribute(MatchLayer.VIEW_ATTR) == id then
					p:SetAttribute(MatchLayer.VIEW_ATTR, "")
				end
				if p:GetAttribute(MatchLayer.KART_ATTR) == id then
					p:SetAttribute(MatchLayer.KART_ATTR, "")
					p:SetAttribute("MatchGridPos", nil)
					p:SetAttribute("MatchPhase", nil)
				end
			end
		end)
		lockAbilities(false)
	end

	-- Clients stop drawing these bodies the moment the layer lands (LayerVisibilityController), so pin
	-- them: an invisible avatar that can still be walked around the lobby is worse than a visible one.
	local function pinCharacter(p: Player, pinned: boolean)
		-- Before the anchor: there is nothing to anchor until stowMembers' body is back.
		if not pinned then
			PlayerRider.restore(p)
		end
		local character = p.Character
		local hrp = character and character:FindFirstChild("HumanoidRootPart")
		if hrp and hrp:IsA("BasePart") then
			hrp.AssemblyLinearVelocity = Vector3.zero
			hrp.Anchored = pinned
		end
	end

	-- Called at SELECTION, not at claim: MatchViewController only claims the camera when a phase packet
	-- arrives, and stowing earlier leaves the vote's camera pointed at nothing.
	-- canDraw, not enabled(): stowing someone whose avatar never published leaves no rig to draw.
	local function stowMembers()
		forEachPlayer(players, "stow", function(p)
			if PlayerRider.canDraw(p) then
				PlayerRider.stow(p)
			end
		end)
	end

	local function pinCharacters(pinned: boolean)
		forEachPlayer(players, "pinCharacter", function(p)
			if not pinned and not stillOurs(p) then
				return -- their new match owns their body now
			end
			pinCharacter(p, pinned)
		end)
	end

	-- Without this a spectator's ViewMatchId outlives the scene and only the client's 3Hz "my target
	-- vanished" poll ever ends their spectate.
	local function clearWatchers()
		local live = watchers()
		-- Cover before the attributes: clearing them is what ends spectate on the client, and its exit
		-- handlers cut the camera on that same change.
		Import("ZoneService").coverAndWait(live)
		for _, p in live do
			p:SetAttribute(MatchLayer.VIEW_KART_ATTR, 0)
			p:SetAttribute(MatchLayer.VIEW_ATTR, "")
		end
	end

	local function lockMyKarts(locked: boolean)
		local folder = MatchScene.kartsFolder(id)
		if not folder then
			return
		end
		for _, kart in folder:GetChildren() do
			if kart:IsA("Model") then
				KartService:SetLockedForRound(kart, locked)
			end
		end
		-- Every spawn path stamps Parked=true and the sweep above only reaches karts that exist at
		-- that instant, so a kart entering the folder mid-race would stay locked for the whole race.
		if not locked and not self.kartUnlockWatch then
			self.kartUnlockWatch = folder.ChildAdded:Connect(function(kart)
				if kart:IsA("Model") and self.phase == Enums.Phase.Racing then
					task.defer(function()
						if kart.Parent then
							KartService:SetLockedForRound(kart, false)
						end
					end)
				end
			end)
		end
	end

	-- ADDS a focus rather than assigning ReplicationFocus: that property is one slot, so assigning it
	-- would move the streaming centre off a character still standing in the lobby. Adding keeps both
	-- loaded and leaves the property nil, which MatchStreaming's kart focus needs to seed itself.
	local streamFocus: BasePart? = nil
	-- Released against WHO WE GAVE IT TO, never who is still a member: a player dropped from the roster
	-- between the add and the release would keep a focus on a far-off arena for the rest of the session.
	local focusHeldBy: { [Player]: BasePart } = {}
	local warnedNoFocusApi = false
	local function setStreamFocus(part: BasePart?)
		for p, held in focusHeldBy do
			pcall(function()
				p:RemoveReplicationFocus(held)
			end)
			focusHeldBy[p] = nil
		end
		if part then
			for _, p in members() do
				-- Recorded as held only on success, or the release acts on a focus that was refused.
				local ok, err = pcall(function()
					p:AddReplicationFocus(part)
				end)
				if ok then
					focusHeldBy[p] = part
				elseif not warnedNoFocusApi then
					warnedNoFocusApi = true
					MatchLog.warn(id, "AddReplicationFocus refused (%s) - the grid cannot be streamed to members before their karts exist",
						tostring(err))
				end
			end
		end
		streamFocus = part
	end

	-- A DRAWN rider has no body (stowMembers destroyed it) and a parked kart, so there is nothing to
	-- hand streaming back to — release the grid focus and the track streams out from under them.
	local function hasLiveAnchor(p: Player): boolean
		if p.Character then
			return true
		end
		local focus = p.ReplicationFocus
		return focus ~= nil and not KartPlacement.isParked(focus.Parent)
	end

	-- Guarded on `part` still being the live focus, so a later setStreamFocus is not clobbered by an
	-- in-flight release.
	local function releaseStreamFocusSoon(part: BasePart?)
		task.delay(STREAM_HOLD_AFTER_SPAWN, function()
			if streamFocus ~= part then
				return
			end
			for p, held in focusHeldBy do
				if hasLiveAnchor(p) then
					pcall(function()
						p:RemoveReplicationFocus(held)
					end)
					focusHeldBy[p] = nil
				end
			end
			-- Anyone still holding it keeps the grid for the race (teardown takes it back). It should be
			-- nobody — say who, because it means MatchStreaming never gave them an anchor.
			if next(focusHeldBy) == nil then
				streamFocus = nil
			else
				for p in focusHeldBy do
					MatchLog.warn(id, "%s kept the grid stream focus: no body and no kart focus to hand it to", p.Name)
				end
			end
		end)
	end

	local function checkpointPositions(): { Vector3 }
		local pts: { Vector3 } = {}
		local gameLogic = mapHandle and mapHandle.gameLogic()
		local folder = gameLogic and gameLogic:FindFirstChild("Checkpoints")
		if folder then
			local byIndex: { [number]: Vector3 } = {}
			for _, c in folder:GetChildren() do
				if c:IsA("BasePart") then
					local idx = tonumber(c.Name:match("^Checkpoint(%d+)$"))
					if idx then
						byIndex[idx] = c.Position
					end
				end
			end
			local i = 1
			while byIndex[i] do
				table.insert(pts, byIndex[i])
				i += 1
			end
		end
		return pts
	end

	-- The spawn and the Selection re-sync below MUST ask the same question, or "did their pick change?"
	-- is true on every poll and the grid respawns forever.
	local function kartIdFor(p: Player): string
		return TutorialConfig.forcedKartFor(p) or DataService:Get(p, "EquippedKart") or FALLBACK_KART
	end

	local function spawnKartFor(p: Player, floor: CFrame, teamTag: string): Model?
		local kartId = kartIdFor(p)
		local model = KartService:SpawnFor(p, kartId, floor)
		if model then
			model:SetAttribute("TeamId", teamTag)
			-- THE SIDE AS A NUMBER, which TeamId cannot carry: an all-singleton roster is presented as an
			-- FFA (a 1v1 included), so every kart in one is tagged "FFA" and the side is lost. Anything
			-- that has to tell one side from another on the client reads this instead.
			model:SetAttribute("SideId", teamOf[p.UserId])
			-- What LapDisplay renders "1/2" from; a kart rebuilt mid-race carries it too (respawnRacer).
			stampGoal(model, p.UserId)
			KartService:SetLockedForRound(model, true)
			-- Lazy require: AbilityService pulls in Round.LapService.
			local AbilityService = Import("AbilityService")
			-- Repaired before the stamp, or the grid shows the saved rack until GO swaps it (a tutorial's forced one).
			AbilityService.normalizeLoadout(p)
			AbilityService.stampLoadout(p, model)
		end
		lastSpawnKart[p.UserId] = kartId
		-- Captured at the grid, not at payout, so a post-race unequip can't dodge losing the stake.
		lastSpawnModelSkin[p.UserId] = KartWager.racedSkin(DataService, p, kartId)
		return model
	end

	local function promoteGunner(shooter: Player, lostDriverId: number): boolean
		-- This match's pads FIRST: a gunner never drives, so their GetLastRoadCFrame is a previous
		-- arena slot tens of thousands of studs away, and being non-nil it would win.
		local floor = spawnFloors[lostDriverId]
			or spawnFloors[shooter.UserId]
			or KartService:GetLastRoadCFrame(shooter)
		if not floor then
			return false
		end
		local model = spawnKartFor(shooter, floor, spawnTeamTag[lostDriverId] or teamTagFor(shooter.UserId))
		if model and self.phase == Enums.Phase.Racing then
			KartService:SetLockedForRound(model, false)
		end
		return model ~= nil
	end

	local duo = if modeId == DuoConfig.ModeId then DuoMode.new(id, teams, promoteGunner) else nil

	-- One ban per SIDE, ranked only. Built off teamRoster, not `teams`, so an all-bot side is a voter.
	-- workspace Kart_BanVote forces it into an ordinary match — the only way to walk it in Studio.
	if RankConfig.Ban.Enabled
		and (RankConfig.isRanked(modeId) or workspace:GetAttribute("Kart_BanVote") == true) then
		local sides: { [number]: { number } } = {}
		for ti in teamRoster do
			sides[ti] = table.clone(teamRoster[ti])
		end
		ban = BanVote.new(id, sides)
	end

	-- Must run before the grid spawns, so the loadout stamped onto a kart is already the legal one.
	local function applyBans(banned: { string })
		local AbilityService = Import("AbilityService")
		for _, p in members() do
			AbilityService.setBans(p, banned)
		end
		BotDriver.setBans(id, banned)
	end

	-- Lobby AND off the roster: a racer the grid could not seat keeps the layer attributes and a results
	-- row otherwise, so they are shown DEFEAT for a race they sat out in the lobby.
	local function evictToLobby(p: Player, why: string): boolean
		local index = table.find(players, p)
		if not index then
			return false
		end
		table.remove(players, index)
		local ti = teamOf[p.UserId]
		local side = ti and teamRoster[ti]
		local at = side and table.find(side, p.UserId)
		if side and at then
			table.remove(side, at)
		end
		teamOf[p.UserId] = nil
		Import("GunnerService").dropRidesFor(p.UserId)
		KartService:DespawnFor(p)
		pinCharacter(p, false)
		p:SetAttribute(MatchLayer.KART_ATTR, "")
		p:SetAttribute(MatchLayer.VIEW_ATTR, "")
		p:SetAttribute("MatchGridPos", nil)
		p:SetAttribute("MatchPhase", nil)
		LobbySpawnService.returnToLobby(p)
		Network:FireClient("RoundPhase", p, { phase = Enums.Phase.Intermission })
		MatchLog.event(id, "%s dropped from the match: %s", p.Name, why)
		return true
	end

	local function spawnGrid()
		local pads = mapHandle.getSpawnParts()

		-- Spawn anchors only (excluded from Track collision), so hiding them is purely cosmetic and the
		-- arena instance is destroyed at teardown — no restore needed.
		for _, pad in pads do
			if pad:IsA("BasePart") then
				pad.Transparency = 1
			end
		end

		-- Pad authoring is inconsistent and kart forward is local -X, so a raw pad.CFrame leaves karts
		-- sideways; GridCamera's resolver is the same one the grid camera uses.
		local headingYaw: number? = nil
		do
			local h = GridCamera.trackForward(pads, mapHandle.gameLogic())
			if h then
				headingYaw = math.atan2(h.Z, -h.X)
			end
		end
		local function floorCFrameFor(pad: BasePart): CFrame
			local top = pad.Position + Vector3.new(0, pad.Size.Y / 2, 0)
			if headingYaw then
				return CFrame.new(top) * CFrame.fromOrientation(0, headingYaw, 0)
			end
			return pad.CFrame + Vector3.new(0, pad.Size.Y / 2, 0)
		end

		-- Gunners take no pad: they ride their driver's kart, which is mounted once the grid is up.
		local ordered = {}
		local riders: { Player } = {}
		for _, p in players do
			if duo and duo.isShooter(p.UserId) then
				table.insert(riders, p)
			else
				table.insert(ordered, p)
			end
		end
		-- The grid is drawn, not inherited: upstream hands the party over in a fixed order. Teams still
		-- start contiguous — only which side gets the front row, and who leads it, is random.
		local gridRank: { [number]: number } = {}
		do
			local ids: { number } = {}
			for ti in teamRoster do
				table.insert(ids, ti)
			end
			table.sort(ids)
			for i = #ids, 2, -1 do
				local j = math.random(1, i)
				ids[i], ids[j] = ids[j], ids[i]
			end
			for rank, ti in ids do
				gridRank[ti] = rank
			end
		end
		for i = #ordered, 2, -1 do
			local j = math.random(1, i)
			ordered[i], ordered[j] = ordered[j], ordered[i]
		end
		table.sort(ordered, function(a, b)
			return (gridRank[teamOf[a.UserId] or 0] or 99) < (gridRank[teamOf[b.UserId] or 0] or 99)
		end)

		-- Assign pads first, mount second, so every player can be prefetched in one parallel batch
		-- between the two: mounting snaps the character ~100k studs in a frame, and a client that has
		-- not streamed the arena lands on no floor.
		local assigned: { { player: Player, floor: CFrame, teamTag: string } } = {}
		local unseated: { { player: Player, why: string } } = {}
		for i, p in ordered do
			local pad = pads[i]
			if not pad then
				-- Collected, not evicted mid-loop: evictToLobby rewrites the roster `ordered` came from.
				table.insert(unseated, { player = p, why = string.format("no pad (%d players, %d pads)", #ordered, #pads) })
				continue
			end
			local floor = floorCFrameFor(pad)
			local teamTag = teamTagFor(p.UserId)
			spawnFloors[p.UserId] = floor
			spawnTeamTag[p.UserId] = teamTag
			table.insert(assigned, { player = p, floor = floor, teamTag = teamTag })
		end

		-- A gunner owns no pad but is welded onto their driver's kart on the same 100k-stud jump.
		local prefetch: { { player: Player, floor: CFrame } } = table.clone(assigned) :: any
		for _, r in riders do
			local floor = spawnFloors[duo and duo.driverIdOf(r.UserId) or 0]
			if floor then
				table.insert(prefetch, { player = r, floor = floor })
			end
		end

		local pending = #prefetch
		for _, a in prefetch do
			task.spawn(function()
				local t0 = os.clock()
				local ok, err = pcall(function()
					a.player:RequestStreamAroundAsync(a.floor.Position, PREFETCH_TIMEOUT)
				end)
				if not ok then
					MatchLog.event(id, "prefetch FAILED for %s: %s", a.player.Name, tostring(err))
				else
					MatchLog.trace(id, "prefetch %s took %dms", a.player.Name, math.floor((os.clock() - t0) * 1000))
				end
				pending -= 1
			end)
		end
		local deadline = os.clock() + PREFETCH_TIMEOUT
		while pending > 0 and os.clock() < deadline do
			task.wait(0.05)
		end
		if pending > 0 then
			MatchLog.event(id, "prefetch timed out — %d player(s) still unstreamed; spawning anyway", pending)
		end

		local placed = 0
		for _, a in assigned do
			local model = spawnKartFor(a.player, a.floor, a.teamTag)
			if model then
				placed += 1
			else
				MatchLog.event(id, "SPAWN FAILED for %s at %s — no kart, player not moved onto the grid",
					a.player.Name, tostring(a.floor.Position))
				table.insert(unseated, { player = a.player, why = "kart failed to spawn" })
			end
		end
		-- Before the roster is read again. A failed spawn keeps its spawnFloors pad, so the bot fill
		-- below still starts past it.
		for _, u in unseated do
			evictToLobby(u.player, u.why)
		end
		MatchLog.event(id, "grid spawned: %d/%d placed @ %s", placed, #ordered, tostring(pads[1] and pads[1].Position))
		-- Bots start after every pad a PLAYER claimed, not after the ones that spawned successfully: a
		-- failed kart still owns its pad for the mid-race respawn.
		if fillBots > 0 then
			-- Side tags go through the SAME collapse the players do: a bot carrying a raw "T2" into an
			-- FFA match is a side nobody else is on. botTeamIndex keeps the real indices for scoring.
			local botTags = if isFFA then table.create(#(botTeamIds or {}), "FFA") else botTeamIds
			BotDriver.spawnOnPads(id, pads, #assigned + 1, fillBots, true, checkpointPositions(), botTags,
				RoadPath.read(mapHandle.gameLogic()), modeId)
			-- The bots exist now, so their owner ids can join the sides reserved above.
			for i, bd in BotDriver.roster(id) do
				local pad = pads[#assigned + i]
				if pad then
					-- The same pose spawnOnPads used, drop included: parkAt plants a bot exactly here.
					botFloors[bd.ownerId] = floorCFrameFor(pad) + Vector3.new(0, 3, 0)
				end
				local ti = botTeamIndex[i]
				if ti and ti > 0 then
					teamOf[bd.ownerId] = ti
					table.insert(teamRoster[ti], bd.ownerId)
				end
				botKartIds[bd.ownerId] = bd.kartId
				botUsers[bd.ownerId] = bd.user
				botAvatars[bd.ownerId] = bd.avatarId
				MatchLog.trace(id, "bot %s (%s) on team %s as %d", bd.name, bd.tier, tostring(ti), bd.ownerId)
			end
		end
		-- THE SIDES, ONTO EVERY KART ON THE GRID. Walked rather than looked up: MatchScene's owner index
		-- is fed by ChildAdded, which is deferred, so a kart built a moment ago is not in it yet -- the
		-- AI's karts never got their side, and a 1v1 dealt one icon. The attribute is set at creation,
		-- so the folder always knows.
		local karts = MatchScene.kartsFolder(id)
		for _, kart in (if karts then karts:GetChildren() else {}) do
			local ownerId = if kart:IsA("Model") then tonumber(kart:GetAttribute("OwnerUserId")) else nil
			local side = if ownerId then teamOf[ownerId] else nil
			if side then
				kart:SetAttribute("SideId", side)
				stampGoal(kart, ownerId :: number)
			end
		end
		gridSpawned = true
		for _, p in members() do
			Analytics.funnel(p, "Match", "GridSpawned")
		end
	end

	local function resyncSelectionKarts()
		for _, p in members() do
			local floor = spawnFloors[p.UserId]
			if floor then
				local want = kartIdFor(p)
				if want ~= lastSpawnKart[p.UserId] then
					spawnKartFor(p, floor, spawnTeamTag[p.UserId] or teamTagFor(p.UserId))
				end
			end
		end
	end

	-- Mid-race death: back into a kart at the last on-road pose, else the start pad. MatchId is still
	-- set, so the new kart re-inherits the layer.
	local function respawnRacer(player: Player, character: Model)
		if not character:FindFirstChild("HumanoidRootPart") then
			character:WaitForChild("HumanoidRootPart", 5)
		end
		if player.Parent ~= Players or player.Character ~= character then
			return
		end
		-- Dying is a reposition, so it shares Unstuck's clock: a own-Humanoid kill is client-writable
		-- (docs/anticheat.md). Serve the wait rather than refusing, or a real death strands them.
		local owed = KartService:RecoveryCooldownRemaining(player)
		if owed > 0 then
			task.wait(owed)
			if player.Parent ~= Players or player.Character ~= character then
				return
			end
		end

		local target = KartService:GetLastRoadCFrame(player) or spawnFloors[player.UserId]
		if not target then
			return
		end
		local model = KartService:SpawnFor(player, nil, target)
		KartService:StampRecovery(player)
		if model then
			model:SetAttribute("TeamId", teamTagFor(player.UserId))
			model:SetAttribute("SideId", teamOf[player.UserId])
			stampGoal(model, player.UserId)
			Import("AbilityService").stampLoadout(player, model) -- fresh model: re-publish the spectator mirror
		end
	end

	-- The despawn hands bodies back (LoadCharacter), so the ceiling is what stops one slow avatar fetch
	-- holding the whole party on the podium. LobbySpawnService sweeps anyone whose body lands late.
	local DESPAWN_TIMEOUT = 3
	local function despawnAll()
		forEachPlayerAsync(players, "despawn", DESPAWN_TIMEOUT, function(p)
			if stillOurs(p) then
				KartService:DespawnFor(p)
			end
		end)
	end

	-- Reset each racer in place (unseat, clear cloak fade / Mini-Giant scale, zero momentum) and
	-- pivot to the lobby spawn -- shared with TrainingService. In-place, not a respawn, so the
	-- race/ability HUD controllers survive. MatchId is already "" here via setLayer(false).
	local function returnToLobby()
		forEachPlayer(players, "returnToLobby", function(p)
			-- Logged, not just skipped. The skip is right -- a rematch that already claimed them owns
			-- their body now -- but it is also the one way a player is left in the arena with nothing
			-- recorded anywhere, so a stale id on this line looked exactly like a clean teardown.
			if not stillOurs(p) then
				MatchLog.event(id, "not sending %s home: they now belong to match %s",
					p.Name, tostring(p:GetAttribute(MatchLayer.KART_ATTR)))
				-- We covered their screen at the top of teardown and are now not the ones moving them, so
				-- nothing downstream will release it -- give it back rather than leaving them behind a
				-- wheel until the hand-driven hold times out.
				Import("ZoneService").settleCover(p)
				return
			end
			LobbySpawnService.returnToLobby(p)
		end)
	end

	-- Leaving the win screen early. The roster pivot only runs at teardown, so without this the player
	-- who pressed Leave sits in the arena watching their own kart until PostRace runs out. Dropped from
	-- the roster as well: that same teardown must not yank them out of the lobby a second time.
	-- PostRace only — a mid-race exit is a forfeit, which is a different feature.
	local function releasePlayer(p: Player): boolean
		if not onWinScreen() then
			return false
		end
		local index = table.find(players, p)
		if not index then
			return false
		end
		table.remove(players, index)
		-- Before the pivot, and before they leave the roster's reach: a duo gunner is welded to their
		-- driver's Body, which DespawnFor doesn't touch (they own no kart) and returnToLobby can't undo
		-- (it strips no welds) — the pivot would be reeled straight back to the arena seat. Teardown's
		-- duo.stop() is the only other dismount, and it runs off the roster this line just removed them from.
		Import("GunnerService").dropRidesFor(p.UserId)
		KartService:DespawnFor(p)
		p:SetAttribute(MatchLayer.KART_ATTR, "")
		p:SetAttribute(MatchLayer.VIEW_ATTR, "")
		LobbySpawnService.returnToLobby(p)
		-- Off the roster, so teardown's Intermission will never reach them: anything keyed off the phase
		-- (lighting preset, music, race HUD) would stay in match mode for the rest of the session.
		Network:FireClient("RoundPhase", p, { phase = Enums.Phase.Intermission })
		MatchLog.event(id, "%s left the win screen", p.Name)
		return true
	end
	self.releasePlayer = releasePlayer

	-- 1v1 stake: if the beaten player was racing a personal kart of their own, the winner takes a
	-- copy. Runs after the payout loop so `entry.won` is already resolved.
	local function settleDuel(results: { any })
		if not isDuel then
			return
		end
		for _, entry in results do
			entry.racedModelSkin = lastSpawnModelSkin[entry.userId]
		end
		KartWager.settleFromResults(results)
	end

	-- No lap credit anywhere on a sprint map: the side whose racer got furthest takes it, but only if
	-- it is strictly ahead -- a grid that never moved is a no-result, not a win for whoever sorted first.
	local function progressWinnerTeam(results: { any }): number?
		local best: { [number]: number } = {}
		for _, entry in results do
			local ti = teamOf[entry.userId]
			if ti then
				best[ti] = math.max(best[ti] or 0, tonumber(entry.progress) or 0)
			end
		end
		local leadId: number?, leadBy = nil, 0
		local runnerUp = 0
		for ti, prog in best do
			if prog > leadBy then
				leadId, leadBy, runnerUp = ti, prog, leadBy
			elseif prog > runnerUp then
				runnerUp = prog
			end
		end
		if leadId == nil or leadBy - runnerUp <= CREDIT_EPS then
			return nil
		end
		MatchLog.event(id, "no laps banked, team %d leads on progress (%.2f vs %.2f)", leadId, leadBy, runnerUp)
		return leadId
	end

	-- Team match: the side with the most lap credit wins, NOT the side the fastest single racer is on.
	-- Equal credit tie-breaks on the team's best finishing position. No credit anywhere = no winner,
	-- except on a sprint map, where progress decides it (progressWinnerTeam).
	local function scoredWinnerTeam(results: { any }): number?
		local score: { [number]: number } = {}
		local bestPos: { [number]: number } = {}
		for _, entry in results do
			local ti = teamOf[entry.userId]
			if ti then
				score[ti] = (score[ti] or 0) + (lapCredit[entry.userId] or 0)
				bestPos[ti] = math.min(bestPos[ti] or math.huge, tonumber(entry.position) or math.huge)
			end
		end
		local bestId: number? = nil
		local bestScore, bestPlace = 0, math.huge
		for ti, s in score do
			local pos = bestPos[ti] or math.huge
			MatchLog.event(id, "team %d: %.2f lap credit (x%.2f), best place %s",
				ti, s, teamMultiplier(ti), tostring(pos))
			if s > bestScore or (s == bestScore and pos < bestPlace) then
				bestId, bestScore, bestPlace = ti, s, pos
			end
		end
		if bestScore > 0 then
			return bestId
		end
		return if sprintMap then progressWinnerTeam(results) else nil
	end

	-- Every team in finishing order, so a three-sided mode can pay a SECOND place. Same ordering the
	-- winner is picked by -- lap credit, tie-broken on the team's best finishing position -- just kept
	-- whole instead of collapsed to its first entry. FFA rosters are all singletons, so this ranks
	-- individual racers there, which is exactly what 1v1v1 wants.
	local function rankTeams(results: { any }): { [number]: number }
		local score: { [number]: number } = {}
		local bestPos: { [number]: number } = {}
		local order: { number } = {}
		for _, entry in results do
			local ti = teamOf[entry.userId]
			if ti then
				if score[ti] == nil then
					table.insert(order, ti)
				end
				score[ti] = (score[ti] or 0) + (lapCredit[entry.userId] or 0)
				bestPos[ti] = math.min(bestPos[ti] or math.huge, tonumber(entry.position) or math.huge)
			end
		end
		table.sort(order, function(a, b)
			if score[a] ~= score[b] then
				return score[a] > score[b]
			end
			return (bestPos[a] or math.huge) < (bestPos[b] or math.huge)
		end)
		local place: { [number]: number } = {}
		for i, ti in order do
			place[ti] = i
		end
		return place
	end

	-- forcedTeam: sudden death / a dev-forced winner already decided it; their team takes the match
	-- whatever the lap credit says.
	-- Set when the race is cut short by an empty grid: a full win payout for a race that lasted
	-- twenty seconds against nobody is the cheapest farm in the game. Volts banked DURING those
	-- seconds (laps, bolts) still stand -- this only caps the end-of-race placement pay.
	local EARLY_VOLTS_PER_SECOND = 5 / 60
	local earlyPayoutCap: number? = nil
	-- How much of the grid was AI, as a payout scale. Bot-farming is the cheapest exploit in a racer and
	-- the payout is the right place to answer it -- nobody gets flagged, nobody gets grabbed, a player
	-- who wants a quiet race against bots still gets one and still gets paid, just less.
	local function botFieldMultiplier(): number
		local total = #players + fillBots
		if fillBots <= 0 or total <= 0 then
			return 1
		end
		local floor = Rewards.BotFieldPayoutFloor or 1
		local botShare = fillBots / total
		return 1 + (floor - 1) * botShare
	end

	-- THE TUTORIAL'S ROUNDS ARE SCRIPTED (TutorialConfig.RoundResults): win, lose, win. Returns the side
	-- that round is to be handed to, or nil to race it honestly. The side is found the way payout finds
	-- it -- off a results row with a real player behind it -- so an all-bot round scripts nothing.
	local function tutorialRoundTeam(results: { any }): number?
		if modeId ~= TutorialConfig.ModeId then
			return nil
		end
		local mine: number? = nil
		for _, entry in results do
			if teamOf[entry.userId] and Players:GetPlayerByUserId(entry.userId) then
				mine = teamOf[entry.userId]
				break
			end
		end
		return if mine then scriptedTeamFor(roundNo(), mine) else nil
	end

	-- Sudden death is a lesson of its own, so the tutorial keeps it for the round that decides the match.
	local function overtimeAllowed(): boolean
		if modeId ~= TutorialConfig.ModeId then
			return true
		end
		return roundNo() >= (TutorialConfig.OvertimeFromRound or 1)
	end

	local function tutorialForcedContenders(results: { any }): { number }?
		if modeId ~= TutorialConfig.ModeId or not TutorialConfig.OvertimeEveryRound then
			return nil
		end
		local all = {}
		for _, entry in results do
			table.insert(all, entry.userId)
		end
		return if #all >= 2 then all else nil
	end

	local function payout(results: { any }, forcedTeam: number?)
		local winnerTeam = forcedTeam
		if winnerTeam == nil then
			winnerTeam = if isFFA then (results[1] and teamOf[results[1].userId]) else scoredWinnerTeam(results)
		end
		-- A FIRST RACE CANNOT BE LOST -- the MATCH, that is. Its rounds are scripted win/lose/win
		-- (TutorialConfig.RoundResults) and the middle one is meant to be dropped; this is what makes the
		-- series still theirs at the end. Its order is staged either way, so scoring it honestly would
		-- report on the staging (docs/tutorial-design). The whole SIDE takes it, or the ally bot's
		-- podium frame disagrees.
		if modeId == TutorialConfig.ModeId then
			for _, entry in results do
				if teamOf[entry.userId] and Players:GetPlayerByUserId(entry.userId) then
					winnerTeam = teamOf[entry.userId]
					break
				end
			end
		end
		local rates = Rewards.forMode(modeId)
		local ranked = RankConfig.isRanked(modeId)
		Match.Played[if ranked then "ranked" else "normal"] += 1
		-- A `second` payout only means anything with three or more sides. In a two-team mode second
		-- place IS the loser, and paying it as a podium place would make losing a 5v5 worth more than
		-- winning a 1v1.
		local placeOf = if #teams >= 3 then rankTeams(results) else nil
		local minLaps = Rewards.MinLapsForPayout or 0
		for _, entry in results do
			entry.lapScore = lapCredit[entry.userId] or entry.lap or 0
			-- Surfaced to the client win screen (WinStatsController): the team to group by, and whether
			-- this row won. Set for BOTS too, before the payout bails on them — a bot on the winning side
			-- has to read as a winner or the podium frames the wrong karts in a 2v2.
			local won = winnerTeam ~= nil and teamOf[entry.userId] == winnerTeam
			entry.won = won
			entry.teamId = teamOf[entry.userId]
			-- THE FIRST RACE, said by the mode rather than left for the client to infer. The win screen's
			-- "now in the shop" card is the only thing a tutorial result has to say, and it used to be
			-- guessed from an untouched XP bar -- which a race that pays a lap no longer looks like.
			entry.tutorial = modeId == TutorialConfig.ModeId or nil
			local p = Players:GetPlayerByUserId(entry.userId)
			if p and not entry.tutorial then
				entry.unlock = Import("LobbyGuideService").unlockAfterRace(p)
			end
			if not p then
				entry.kartId = botKartIds[entry.userId] or entry.kartId
				entry.user = botUsers[entry.userId]
				entry.avatarId = botAvatars[entry.userId]
				entry.coins = 0 -- a bot row still renders on the win screen; it just earns nothing
				continue
			end
			DataService:Increment(p, "Races", 1)
			-- Where they finished, blended into the rating the NEXT grid is drawn around. Against the
			-- whole field, bots included: beating three AI karts is the only signal a solo player makes.
			BotSkill.record(p, entry.position, #results, modeId)
			Analytics.matchPlayed(p)
			DataService:Increment(p, "Laps", entry.lap or 0)
			-- The kart model the win screen renders in the viewport formation.
			entry.kartId = DataService:Get(p, "EquippedKart")
			if won then
				DataService:Increment(p, "Wins", 1)
				DataService:Increment(p, "WinStreak", 1)
				local streak = tonumber(DataService:Get(p, "WinStreak")) or 0
				-- A parked offer is worth nothing once the live streak has caught it back up on its own.
				if streak >= (tonumber(DataService:Get(p, "LostStreak")) or 0) then
					DataService:Set(p, "LostStreak", 0)
				end
				-- Every run of PriceConfig.StreakRecoverRefundEvery wins pays back one rung of the buy-back
				-- ladder, so the price a player is quoted falls the same way it rose. Floored at 0: the
				-- ladder cannot go cheaper than its first rung.
				if PriceConfig.streakRefundsRung(streak) then
					local rung = tonumber(DataService:Get(p, "StreakRecoverRung")) or 0
					if rung > 0 then
						DataService:Set(p, "StreakRecoverRung", rung - 1)
					end
				end
			elseif not self.keepStreak then
				-- The offer holds the BIGGEST streak lost, not the newest, and outlives later races: losing a
				-- fresh 3 must not overwrite a 50 that is still on the table.
				local wiped = tonumber(DataService:Get(p, "WinStreak")) or 0
				local parked = tonumber(DataService:Get(p, "LostStreak")) or 0
				DataService:Set(p, "LostStreak", math.max(parked, wiped))
				DataService:Set(p, "WinStreak", 0)
			end
			DataService:Increment(p, if ranked then "RankedMatches" else "NormalMatches", 1)
			-- A FIRST RACE'S RESULT. Nothing else sees it: the tutorial's own funnel tracks how far they
			-- got, never whether they won, and its coach is long gone by payout.
			if modeId == TutorialConfig.ModeId then
				Import("TutorialService").recordResult(p, won, entry.position)
			end
			-- Trophies. Inert unless this mode is named in RankConfig.RankedModes; the result rides on
			-- the entry so the win screen can draw the rank move off the same numbers that were written.
			if ranked then
				entry.rank = Import("RankService").settle(p, won, modeId)
			end
			-- Read off the profile, not MonetizationService:HasGamepass -- that falls back to a
			-- UserOwnsGamePassAsync web call, and this runs per player inside the payout loop.
			local vip = DataService:Get(p, { "OwnedGamepasses", "VIP", "owned" }) == true
			local mult = if vip then (Rewards.VipPayoutMultiplier or 1) else 1
			mult *= botFieldMultiplier()
			if MapConfig.HasObstacles(self.mapName) then
				mult *= Rewards.HardMapPayoutMultiplier or 1
			end
			local tier = if vip then "vip" else "std"
			-- ANTI-FARM GATE. A racer who never completed a lap is paid nothing for the match however it
			-- ended — a bot parked on the grid takes a share of a team win by doing nothing, and that is
			-- the entire reason to write one. Volts already earned DURING the race are untouched: each of
			-- those required the thing it paid for.
			local raced = math.max(entry.lap or 0, matchLaps[entry.userId] or 0) >= minLaps
			entry.noPayoutReason = if raced then nil else "no lap completed"

			local place = if placeOf then placeOf[teamOf[entry.userId] or -1] else nil
			local rate
			if won then
				rate = rates.win or 0
			elseif place == 2 and rates.second then
				rate = rates.second
			else
				rate = rates.lose or 0
			end
			entry.place = place

			local base = if raced then math.floor(rate * mult) else 0
			local bonus = if raced and entry.finished then math.floor((rates.finishBonus or Rewards.FinishBonus or 0) * mult) else 0
			local coins = base + bonus
			if earlyPayoutCap and coins > earlyPayoutCap then
				coins = earlyPayoutCap
				base = math.min(base, coins)
				bonus = coins - base
				entry.earlyEnd = true
			end
			-- Laps, overtime and bolts already banked mid-race. Paid at the time, so it is only carried
			-- here for the win screen's total -- and it is the first claim on the race's Volt ceiling.
			entry.raceVolts = RaceVolts.earned(entry.userId)
			-- THE ROUND'S CEILING (Rewards.MaxVoltsPerRace). Every source a race can pay from shares one
			-- allowance, spent in the order the player earned it: the bolts they already banked, then the
			-- placement, then an account level, then a kart level. Trimming from the end means the Volts
			-- taken away are always the ones they never saw, and the levels themselves still land.
			local budget = math.max((Rewards.MaxVoltsPerRace or math.huge) - entry.raceVolts, 0)
			if coins > budget then
				coins = budget
				base = math.min(base, coins)
				bonus = coins - base
			end
			budget -= coins
			entry.coins = coins
			if coins > 0 then
				DataService:Increment(p, "Coins", coins)
			else
				MatchLog.event(id, "no payout for %d: %s", entry.userId, entry.noPayoutReason or "zero rate")
			end
			-- Two events, one increment: the dashboard can separate placement pay from the
			-- finish bonus. Map rides as a custom field, not the sku -- RoundService's copy of
			-- this payout has to log the same sku or the source splits across two buckets.
			if base > 0 then
				Analytics.earnedVolts(p, base, AnalyticsConfig.Transaction.RacePayout, nil, { self.mapName, tier })
			end
			if bonus > 0 then
				Analytics.earnedVolts(p, bonus, AnalyticsConfig.Transaction.FinishBonus, nil, { self.mapName, tier })
			end

			Analytics.funnel(p, "Match", "RaceFinish", { mapName = self.mapName })
			if entry.finished then
				Analytics.onboarding(p, "FirstRaceFinish")
				-- `Races` already counts this one (above), so 2 is the race after the tutorial's.
				if modeId ~= TutorialConfig.ModeId and (tonumber(DataService:Get(p, "Races")) or 0) >= 2 then
					Analytics.onboarding(p, "SecondRaceFinish")
				end
			end
			Analytics.custom(p, "RaceFinished", 1, { self.mapName, entry.kartId, tostring(won) })
			if fieldTag then
				Analytics.custom(p, MATCH_FIELD_EVENT, fieldHumans, { modeId or "?", fieldTag, "finish" })
			end

			local xp = entry.lap * (Rewards.XPPerLap or 0)
			if entry.finished then
				xp += Rewards.XPFinish or 0
			end
			if won then
				xp += Rewards.XPWin or 0
			end
			entry.xp = xp
			if xp > 0 then
				local level = tonumber(DataService:Get(p, "Level")) or 1
				local curXp = tonumber(DataService:Get(p, "XP")) or 0
				-- THE FIRST RACE ENDS HALF WAY TO LEVEL 2, whatever it earned. A first race pays enough
				-- to level on its own, and a tutorial that ends by levelling you spends the ladder's
				-- opening reward before the player knows there is a ladder. Landing mid-bar says the
				-- thing the bar exists to say: one more race.
				if level == 1 and curXp == 0 then
					xp = math.floor(Progression.xpToNext(1) * (Rewards.FirstRaceXPFill or 0.5))
					entry.xp = xp
				elseif level == 1 and Rewards.SecondRaceFinishesLevel1 then
					-- The race after that one pays the rest of the bar: two races to level 2 is what the
					-- tutorial's half-full bar promised.
					xp = math.max(xp, Progression.xpToNext(1) - curXp)
					entry.xp = xp
				end
				local nl, nx, gained = Progression.grant(level, curXp, xp)
				-- The win screen animates the bar ACROSS this race, so it is handed both ends of it: the
				-- client cannot read a "before" that the writes below have already replaced.
				entry.levelBefore, entry.xpBefore = level, curXp
				entry.levelAfter, entry.xpAfter = nl, nx
				DataService:Set(p, "XP", nx)
				if gained > 0 then
					DataService:Set(p, "Level", nl)
					entry.newLevel = nl
					Import("LevelRewardService").pay(p, nl)
					Analytics.levelUp(p, AnalyticsConfig.LevelScope.Account, nl)
					for reached = level + 1, nl do
						local step = `Level{reached}`
						if table.find(AnalyticsConfig.Funnels.Onboarding.steps, step) then
							Analytics.onboarding(p, step)
						end
					end
					-- Parity with RoundService: an in-lobby arena race used to level you up and pay
					-- nothing for it, so the same level was worth 100 Volts or 0 depending on which
					-- server you happened to race on.
					local levelVolts = math.min((Rewards.LevelUpVolts or 0) * gained, budget)
					budget -= levelVolts
					if levelVolts > 0 then
						entry.levelVolts = levelVolts
						DataService:Increment(p, "Coins", levelVolts)
						Analytics.earnedVolts(p, levelVolts, AnalyticsConfig.Transaction.LevelUp)
					end
				end
			end

			-- Same result row RoundService feeds the dailies with. Without this, a daily is only
			-- completable on a reserved match server -- in-lobby arena races counted for nothing.
			QuestService.AddRaceResult(p, entry)

			if type(self.mapName) == "string" and self.mapName ~= "" then
				DataService:Increment(p, { "MapPlays", self.mapName }, 1)
			end

			-- Paid out = they were still here when the race ended, which is the half of "matches played"
			-- worth separating from "matches joined" (WatchDog's leave line prints both).
			WatchDog.matchFinished(p)

			local kartId = DataService:Get(p, "EquippedKart")
			if type(kartId) == "string" and kartId ~= "" then
				DataService:Increment(p, { "KartPlays", kartId }, 1)
				local kl = KartProgress.accrue(DataService, p, kartId, won, budget, overtakeXp[entry.userId])
				if kl then
					entry.kartXp = kl.xpGain
					entry.kartLevel = kl.level
					entry.kartLevelsGained = kl.levelsGained
					entry.kartVolts = kl.volts
				end
			end
			-- Last of the stat writers: the garage stat sheet's "Volts earned" row sums entry.coins,
			-- levelVolts and kartVolts, and all three are only stamped by this point.
			ItemStats.recordRace(p, kartId, DataService:Get(p, "EquippedAbilities"), entry)
			BadgeService.matchFinished(p, players)
		end
	end

	-- Raised the moment a PRE-RACE phase finds the match no longer has a contest in it. Not a `dev`
	-- field: dev.abort is an admin asking for teardown, this is the match deciding for itself, and the
	-- two want different logging.
	local dead = false
	local function callOffIfAbandoned(where: string): boolean
		if dead then
			return true
		end
		if not abandoned() then
			return false
		end
		dead = true
		-- warn, not event: a match ending itself is never routine, and Log is muted where it matters.
		MatchLog.warn(id, "called off during %s — %d player(s), %d racer(s) on track (grid spawned=%s)",
			where, #members(), racersOnTrack(), tostring(gridSpawned))
		return true
	end

	-- task.wait(duration) that /skip, /fastwin or /endmatch can cut short. false = it was cut.
	-- An abandoned match cuts it short too: every pre-race phase is a wait, and waiting out a vote or a
	-- countdown for a grid nobody is on just delays the teardown by up to a minute.
	--
	-- `keepPresentation` is the post-race exception. Winning because the last opponent quit ALSO makes
	-- the match abandoned, so the plain check cut the victory banner, the podium and the scoreboard
	-- after a fraction of a second and dropped the winner straight back in the lobby — the one result
	-- screen you most want to see. The presentation runs its full length for whoever is still here;
	-- a match nobody is left in still cuts.
	local function holdPhase(duration: number, keepPresentation: boolean?): boolean
		local deadline = os.clock() + duration
		while os.clock() < deadline do
			if dev.skip or dev.rush or dev.abort then
				dev.skip = false
				return false
			end
			if keepPresentation then
				if #members() == 0 then
					return false
				end
			elseif callOffIfAbandoned("hold") then
				return false
			end
			task.wait(0.1)
		end
		return true
	end

	-- The ballot's own hold. Same clock as holdPhase, plus the one thing a vote can know that a plain
	-- timer can't: everyone has already picked. From then on the rest of the ballot is dead time — a
	-- 1v1 usually has both votes in within seconds — so it is cut to VoteHurryTime and the clients are
	-- told, once. Not ended outright: the last tally (and a changed mind) still gets a moment.
	local function holdVote(vote: any, duration: number)
		local deadline = os.clock() + duration
		local hurried = false
		while os.clock() < deadline do
			if dev.skip or dev.rush or dev.abort then
				dev.skip = false
				return
			end
			if callOffIfAbandoned("Voting") then
				return
			end
			if not hurried and vote.allVoted() then
				hurried = true
				local left = vote.hurry(RoundConfig.VoteHurryTime)
				deadline = os.clock() + left
				MatchLog.trace(id, "vote: everyone in — %.1fs left", left)
			end
			task.wait(0.1)
		end
	end

	-- THE LOADING GATE. Holds the start until every racer has acked the track (MapLoaded), because the
	-- karts are parked for all of Loading anyway — the wait costs nothing, and starting without it drops
	-- whoever is still streaming into a countdown over an empty world, then into a race they spend
	-- catching up to. Ends the instant the last ack lands, and gives up at MapLoadTimeout so one client
	-- that will never answer can't hold the whole grid.
	local function awaitMapLoaded()
		local started = os.clock()
		local minimumUntil = started + RoundConfig.LoadingTime
		local deadline = started + RoundConfig.MapLoadTimeout
		local lastWaiting = -1
		local waiting = 0
		while true do
			local live = members()
			waiting = 0
			for _, p in live do
				if not mapLoaded[p.UserId] then
					waiting += 1
				end
			end
			-- On change only: this is a loading screen counting down, not a progress bar.
			if waiting ~= lastWaiting then
				lastWaiting = waiting
				send("MatchLoadProgress", { waiting = waiting, total = #live })
			end
			if dev.rush or dev.abort or callOffIfAbandoned("Loading") then
				break
			end
			if dev.skip then
				dev.skip = false
				break
			end
			if waiting == 0 and os.clock() >= minimumUntil then
				break
			end
			if os.clock() >= deadline then
				MatchLog.event(id, "map gate timed out — starting with %d player(s) still loading", waiting)
				break
			end
			task.wait(0.2)
		end
		-- Always closed out, timeout included: the client's status line is waiting to be told to stop.
		send("MatchLoadProgress", { waiting = 0, total = #members(), done = true })
		MatchLog.trace(id, "map gate cleared in %.1fs", os.clock() - started)
	end

	local function teamIds(): { number }
		local ids: { number } = {}
		for ti in teamRoster do
			table.insert(ids, ti)
		end
		table.sort(ids)
		return ids
	end

	-- BETWEEN ROUNDS: the grid rebuilt in place, which is why a later round costs a countdown rather
	-- than a loading screen. false = there is no contest left to run another round of.
	local function prepareRound(): boolean
		AbilitySweep.purge(id) -- nothing the last round left behind carries into the next one
		ShowcasePrep.resetAllKarts(MatchScene.kartsFolder(id))
		ShowcasePrep.sweepClones()
		forEachPlayer(members(), "regrid", function(p)
			if duo and duo.isShooter(p.UserId) then
				return
			end
			local floor = spawnFloors[p.UserId]
			if floor then
				spawnKartFor(p, floor, spawnTeamTag[p.UserId] or teamTagFor(p.UserId))
			end
		end)
		if duo then
			duo.mountAll()
		end
		for ownerId, cf in botFloors do
			BotDriver.parkAt(ownerId, cf)
		end
		-- Every seat badge is the ROUND's, and a bot's kart is never rebuilt -- the next grid would wear
		-- the last round's laps until the fresh tracker's first broadcast. The catch-up band is the same
		-- deal with teeth: it is SLEWED, so whoever was last stays boosted for seconds of the next round.
		local karts = MatchScene.kartsFolder(id)
		for _, kart in (if karts then karts:GetChildren() else {}) do
			if kart:IsA("Model") then
				for _, attr in { "LapScore", "SideLaps", "Lap", "Place", "CatchupBonus", "CatchupAccel" } do
					kart:SetAttribute(attr, nil)
				end
			end
		end
		return not callOffIfAbandoned("RoundBreak")
	end

	-- The round's own result: the point landing on the series plate, the score in chat, its own banner,
	-- back to the picker. RoundWon/RoundLost, never VICTORY -- that word belongs to the match, and a
	-- round that borrowed it read as the whole thing being over three times. No podium and no payout
	-- either, for the same reason.
	local function showRoundResult(roundResults: { any }, roundJust: number, roundTeam: number?)
		-- roundTeam is nil when a round settled nothing, which the plate says in its own words.
		if not series then
			return
		end
		for _, entry in roundResults do
			entry.won = roundTeam ~= nil and teamOf[entry.userId] == roundTeam
		end
		-- NOT A PHASE. PostRace here told every client the race was over, so the whole in-game HUD
		-- retracted -- ability bar, boards and the series plate with them -- and the point landed on an
		-- empty screen followed by several seconds of nothing. The round break is the RACING phase with
		-- the karts parked: the score rides its own remote, so the plate updates in place and plays the
		-- +1 over the track the round was just won on.
		lockMyKarts(true) -- nobody drives during the beat; prepareRound puts them back on the grid
		-- THE ROUND'S OWN BANNER, per player, because the two sides are told different things. Only on a
		-- round that was actually settled: a level one has no verdict to draw, and "lost" would be a lie.
		-- RoundWon/RoundLost are the lesser pair of Victory/Defeat (BannerConfig) -- the match still gets
		-- the big word at the end, and these must not read as it arriving early.
		if roundTeam then
			for _, p in members() do
				local mine = teamOf[p.UserId]
				if mine then
					Network:FireClient("ShowBanner", p, { kind = if mine == roundTeam then "RoundWon" else "RoundLost" })
				end
			end
		end
		-- WHOSE round it was, not just the new score: a client knows which side it is on, but nothing on
		-- the wire says which side just took the round -- a level one is not "the leader won".
		local packet = series.payload()
		packet.roundWinner = roundTeam
		sendViewers("SeriesScore", packet)
		publishSeriesScene() -- ...and for a watcher who tunes in after the packet has gone
		holdPhase(RoundConfig.SeriesRoundEndTime, true)
	end

	function self.run()
		local conns: { RBXScriptConnection } = {}
		local lap: any = nil
		local tornDown = false

		-- One guaranteed teardown, run on normal end AND on any error in the body below. Without this
		-- a throw anywhere mid-run would strand the party — players keep their MatchId (so they can
		-- never re-queue or get pivoted home) and the karts/bots/scene leak. Idempotent.
		local function teardown()
			if tornDown then
				return
			end
			tornDown = true
			local teardownBegan = os.clock()
			if self.kartUnlockWatch then
				self.kartUnlockWatch:Disconnect()
				self.kartUnlockWatch = nil
			end
			-- EVERY step is protected. Teardown is what gives the players back — their body unpinned,
			-- their MatchId cleared, their podium ability lock dropped — and a throw in any one line
			-- used to skip every line after it, which is how a party ended up anchored in mid-air,
			-- still "in" a dead match, refused every cast as race-over.
			-- Timed as well as protected: every step here can YIELD, and a step waiting on a client ack
			-- that never comes strands the party just as thoroughly as a throw while logging nothing.
			local SLOW_STEP = 0.5
			local function step(what: string, fn: () -> ())
				local began = os.clock()
				local ok, err = pcall(fn)
				local took = os.clock() - began
				if not ok then
					MatchLog.warn(id, "teardown step %s failed after %.1fs: %s", what, took, tostring(err))
				elseif took >= SLOW_STEP then
					MatchLog.warn(id, "teardown step %s took %.1fs -- this is what the players are waiting on", what, took)
				end
			end

			-- Before anything moves: despawning the karts releases the drivers' cameras, which snap back
			-- to a character still standing in the arena. The zone attribute does not flip until
			-- setLayer(false) several steps down, far too late to cover that.
			-- LobbySpawnService.landInto releases it once each player is home.
			step("cover", function()
				local live = {}
				for _, p in players do
					if p.Parent == Players and stillOurs(p) then
						table.insert(live, p)
					end
				end
				Import("ZoneService").coverAndWait(live)
			end)
			if duo then
				step("duo.stop", duo.stop) -- unweld every gunner before the karts and the arena go
			end
			if ban then
				step("ban.clear", function()
					local AbilityService = Import("AbilityService")
					for _, p in players do
						AbilityService.setBans(p, nil) -- the ban was this race's, not this session's
					end
				end)
			end
			for _, c in conns do
				c:Disconnect()
			end
			table.clear(conns)
			if lap then
				step("lap.stop", lap.stop)
			end
			-- Idempotent, and the racing path already stopped it: this is for the ends that never reach
			-- that line (called off, abandoned, a throw mid-race), where the raid would keep its heartbeat.
			step("invasion", function()
				Import("RaceEventDirector").stop(id)
			end)
			step("despawn", despawnAll)
			step("unpin", function()
				pinCharacters(false)
			end)
			step("bots", function()
				BotDriver.clearLayer(id) -- remove this match's AI racers before the scene is dropped
			end)
			step("streamFocus", function()
				setStreamFocus(nil) -- release any Selection-time stream focus (e.g. an early-error teardown)
			end)
			step("layer", function()
				setLayer(false)
			end)
			step("watchers", clearWatchers)
			step("layerState", function()
				KartService:SetFallRescueYForLayer(id, nil) -- drop this layer's per-match rescue plane
				BotDriver.setMapFallY(id, nil)
				KartService:SetRoadNodesForLayer(id, nil) -- drop this layer's scoped RoadNodes
				KartService:SetKillVolumesForLayer(id, nil) -- ...and its scoped kill volumes
			end)
			task.wait(0.15) -- let the kart unmount settle, else the pivot below gets stomped
			step("returnToLobby", returnToLobby)
			-- ASSERT THE HANDOFF. The pivot is deferred and can be refused, or beaten by a floor that
			-- has not streamed, and nothing ever asked whether it took -- a player left in the arena
			-- produced no log at all, so the bug report was the only signal there was. The sweep in
			-- LobbySpawnService is what recovers them; this is the line that names who lost them.
			task.delay(HOME_ASSERT_DELAY, function()
				for _, p in players do
					if p.Parent ~= Players or not stillOurs(p) then
						continue
					end
					-- Home is not the whole handoff. A player standing on the lobby deck still carrying a view
					-- layer is in the Spectate zone watching a match that no longer exists, and every symptom
					-- of that reads as "the return did not work" without ever failing the pivot check.
					local view = p:GetAttribute(MatchLayer.VIEW_ATTR)
					local kart = p:GetAttribute(MatchLayer.KART_ATTR)
					local stale = (typeof(view) == "string" and view ~= "") or (typeof(kart) == "string" and kart ~= "")
					if not LobbySpawnService.isHome(p) or stale or p.Character == nil then
						MatchLog.warn(id, "%s was not handed back cleanly: home=%s zone=%s MatchId=%q ViewMatchId=%q character=%s",
							p.Name, tostring(LobbySpawnService.isHome(p)), tostring(p:GetAttribute("Zone")),
							tostring(kart), tostring(view), tostring(p.Character ~= nil))
					end
				end
			end)
			-- Outwait the deferred pivot, don't guess at it: 0.2 here against a 0.3 delay was the
			-- roster free-falling in a deleted arena for the difference.
			task.wait(LobbySpawnService.PIVOT_DELAY + 0.1)
			step("scene", function()
				MatchScene.destroyScene(id) -- karts despawned + players cleared → drop the empty scene
			end)
			if releaseMarshal then
				step("marshal", releaseMarshal)
				releaseMarshal = nil
			end
			if releaseProps then
				step("props", releaseProps)
				releaseProps = nil
			end
			if mapHandle then
				-- Releases the slot too, and only destroys the arena when no other match still shares it.
				step("arena", function()
					Import("MatchManager"):ReleaseArena(id)
				end)
				mapHandle = nil
			end
			step("phase", function()
				phase(Enums.Phase.Intermission, nil, nil) -- clears the client race HUD back to lobby
			end)
			MatchLog.event(id, "ended in %.1fs", os.clock() - teardownBegan)
			if onEnd then
				onEnd(self)
			end
		end
		self.cleanup = teardown

		local ok, err = pcall(function()
			setLayer(true)
			pinCharacters(true)

			-- Listening from here rather than from inside awaitMapLoaded: a client whose track streams
			-- in during Selection acks then, and an ack fired before the gate opened must not be lost.
			table.insert(conns, Network.OnServerEvent("MapLoaded"):Connect(function(p)
				if teamOf[p.UserId] ~= nil then
					mapLoaded[p.UserId] = true
				end
			end))

			-- LEAVING A LIVE MATCH IS A FORFEIT, and it is the quitter's alone: the side left behind
			-- settles nothing, because a match called off before the lights never reaches payout. The
			-- win screen is not a live match -- a player who walks out of PostRace has already raced --
			-- and neither is an admin-forced race, which keeps streaks by the same argument (/ffa).
			table.insert(conns, Players.PlayerRemoving:Connect(function(p)
				if teamOf[p.UserId] == nil or onWinScreen() then
					return
				end
				if self.keepStreak then
					return
				end
				MatchLog.event(id, "%s left during %s -- forfeit", p.Name, tostring(self.phase))
				Import("LeavePenalty").forfeit(p, modeId)
			end))

			-- VOTE: this match's members ballot on their own candidates (scoped to members, not server-wide).
			-- A one-map ballot is not a vote — it is a screen between the player and their race with a
			-- single button on it, and the answer was decided when the ballot was built. The tutorial
			-- runs exactly one map on purpose (TutorialConfig.MapBallot), so this is the path it takes.
			local winner: string
			-- When the ballot actually ran: the instant the winning tile may be covered.
			local revealUntil: number? = nil
			if #candidates <= 1 then
				winner = candidates[1]
				MatchLog.event(id, "vote SKIPPED — the ballot had one candidate (%s)", winner)
			else
				-- BEFORE THE BALLOT OPENS, not just before Selection. A vote is the first thing a match
				-- shows and the only one with a deadline the player has to beat: opening it over a boot
				-- screen spends somebody's whole ballot for them. Costs an ordinary match nothing --
				-- those players have been in the lobby for minutes and pass on the first poll.
				awaitDressedClients("the map vote")
				phase(Enums.Phase.Voting, RoundConfig.VoteTime, { candidates = candidates })
				MatchLog.event(id, "VOTE OPEN for %ds — ballot {%s}, %d voter(s)", RoundConfig.VoteTime,
					table.concat(candidates, ", "), #members())
				local vote = VoteSession.new(members(), candidates, RoundConfig.VoteTime, fillBots)
				liveVote = vote
				-- The AI racers vote on their own race. Off the ballot thread: the field is reserved
				-- (rolled early and held for the grid) only once the identity pool has real accounts in
				-- it, so the names on the tiles are the names that turn up, with their own faces.
				if fillBots > 0 then
					task.spawn(function()
						BotDriver.awaitIdentities(fillBots, BOT_VOTE_WARMUP)
						local voters = BotDriver.reserveGrid(id, fillBots, modeId, fieldSkill)
						local rows: { { userId: number, name: string? } } = {}
						for i, v in voters do
							table.insert(rows, { userId = v.userId or -i, name = v.display })
						end
						vote.addBots(rows)
					end)
				end
				holdVote(vote, RoundConfig.VoteTime)
				winner = vote.close()
				revealUntil = os.clock() + RoundConfig.VoteRevealTime
				liveVote = nil
			end
			if dev.abort or callOffIfAbandoned("Voting") then
				return -- nothing has been built yet; teardown just puts whoever is left back in the lobby
			end
			self.mapName = winner
			MatchLog.event(id, "vote CLOSED → %s", winner)
			-- Both branches above land here -- the ballot that was voted on and the one that was skipped
			-- for having a single candidate -- which is what makes this a step every match passes.
			for _, p in members() do
				Analytics.funnel(p, "Match", "MapChosen", { mapName = winner })
			end

			-- The arena for this match: its own clone at its own slot, or a share of one already loaded
			-- for this map when MatchShareArenas is on. On a failed load, fall back to any other candidate
			-- that loads (the slot is empty, so a duplicate translate is fine).
			-- Lazy require: MatchManager requires Match to build one, so this cannot be a top-level dep.
			local MatchManager = Import("MatchManager")
			mapHandle = MatchManager:AcquireArena(winner, slotOffset, id)
			if not mapHandle then
				for _, name in candidates do
					mapHandle = MatchManager:AcquireArena(name, slotOffset, id)
					if mapHandle then
						winner = name
						self.mapName = name
						break
					end
				end
			end
			if not mapHandle then
				error(`no loadable map for match {id}`)
			end
			MatchLog.trace(id, "arena loaded: %s @ slot %s", self.mapName or "?", tostring(slotOffset))
			KartService:SetFallRescueYForLayer(id, mapHandle.getFallRescueY())
			BotDriver.setMapFallY(id, mapHandle.getFallRescueY())
			KartService:SetRoadNodesForLayer(id, mapHandle.gameLogic())
			KartService:SetKillVolumesForLayer(id, mapHandle.gameLogic())
			-- A POINT-TO-POINT MAP IS DRIVEN ONCE (RoadNodes `Loop` = false, as LongHallway is), so a goal
			-- of more than one lap is a promise the track cannot keep: the run banks at the far end and
			-- the round ends there whatever the goal says. Clamped BEFORE any phase letters the rule line,
			-- or the plate reads "first to 2 laps" over a race that was always going to end on the first.
			if lapGoal and lapGoal > 1 then
				local path = RoadPath.read(mapHandle.gameLogic())
				if path and not path.loop then
					lapGoal = 1
					MatchLog.event(id, "%s is point-to-point -- this round's lap goal is 1", tostring(self.mapName))
				end
			end

			-- Camera pose + grid centre framing this arena's start grid, sent to members so the match
			-- view swings onto the real spawn (the grid centre is also the client's stream anchor).
			local gridCamera, gridPos = GridCamera.compute(mapHandle.getSpawnParts(), mapHandle.gameLogic())

			-- THE GRID, AS AN ATTRIBUTE, BEFORE ANY PHASE GOES OUT.
			--
			-- A client still on its boot screen cannot be told anything over a remote it has not
			-- resolved yet, and this is exactly the case on a tutorial server: the party arrives, the
			-- match begins on the same tick, and the players' clients are still loading. The boot screen
			-- warms the track off this attribute (ReplicatedFirst/LoadingScreen), which replicates on its
			-- own and does not care when the client started listening.
			for _, p in members() do
				p:SetAttribute("MatchGridPos", gridPos)
			end

			-- ...AND ONLY THEN THE PHASES, once the party's clients can actually receive one.
			--
			-- Everything from here is built for someone to look at: the ability picker, the camera on
			-- the grid, the karts and the bots. A client still on its boot screen gets none of it — the
			-- picker and the camera bow out under BootGate, the arena has not streamed to it (the grid
			-- prefetch times out on it every time), and its HUD binds to a kart that appeared while it
			-- was not listening. The resync in MatchManager repairs what it can; not starting until
			-- there is someone there is better than repairing.
			--
			-- This is the tutorial server's whole problem: MatchHost begins the moment the Player
			-- objects exist, seconds before any of their clients are dressed. It costs an ordinary match
			-- nothing — those players have been in the lobby for minutes and pass on the first poll.
			awaitDressedClients()

			-- THE WINNER'S BEAT, served here rather than at the close so the arena load above overlaps it.
			-- Selection covers the screen the moment its packet lands, so a hold that lived only on the
			-- client was being served underneath that cover and the result was never read.
			while revealUntil and os.clock() < revealUntil do
				if dev.abort or dev.rush or dev.skip then
					break
				end
				task.wait(0.1)
			end

			local gridFocus = mapHandle.getSpawnParts()[1]
			MatchLog.event(id, "grid view: pads=%d pose=%s gridPos=%s focus=%s",
				#mapHandle.getSpawnParts(), tostring(gridCamera ~= nil), tostring(gridPos),
				gridFocus and gridFocus:GetFullName() or "nil")

			-- Carried ACROSS the rounds below, so the match is paid out on the last round's standings.
			local results: { any } = {}
			local forcedTeam: number? = nil
			local marshalNodes: any = nil
			local racing = false

			-- THE ROUND. One pass for an ordinary match, one per round of a series: everything a match
			-- does ONCE is gated on roundNo() == openingRound inside it (docs/series-mode.md).
			while true do

				-- SELECTION: clients open the ability loadout pick; equips persist live via the existing
				-- AbilityEquipRequest remote, so spawnGrid just reads EquippedKart. ReplicationFocus streams
				-- the far arena to the still-in-lobby clients for the camera. End early once every human
				-- member has locked in (SelectionReady) so nobody sits on "waiting for players".
				-- A later round of a series only opens the picker when the mode asks for a re-pick, and gets
				-- its own shorter clock when it does -- it is a re-pick, not a first choice.
				local pickTime = if roundNo() ~= openingRound
					then (RoundConfig.SeriesReselectTime or RoundConfig.SelectionTime)
					elseif modeId == TutorialConfig.ModeId then TutorialConfig.SelectionTime
					else RoundConfig.SelectionTime
				local wantSelection = pickTime > 0 and (roundNo() == openingRound or RoundConfig.SeriesReselect)
				if wantSelection then
					-- A later round opens the same picker over a field that is already stowed, gridded and
					-- streamed in -- so everything below that builds one runs on the first round only.
					local firstRound = roundNo() == openingRound
					if firstRound then
						setStreamFocus(gridFocus)
					end
					-- Duo runs its role pick at the HEAD of Selection (the grid can't be built before we know
					-- who drives), so the phase clock covers both steps and the ability picker opens after.
					-- Ranked spends the head of Selection on the ban vote for the same reason duo spends it on
					-- the seat pick: the picker below must open on a roster that is already decided.
					local banTime = if ban and firstRound then RankConfig.Ban.Time else 0
					local selectionTime = pickTime
						+ (if duo and firstRound then DuoConfig.RoleTime else 0)
						+ banTime
					-- Both flags mean "a vote runs at the head of THIS Selection" -- what the client holds the
					-- picker back for, and a later round must not wait on a packet nobody will send.
					phase(Enums.Phase.Selection, selectionTime, {
						mapName = winner,
						cameraCFrame = gridCamera,
						gridPos = gridPos,
						duo = duo ~= nil and firstRound,
						ban = ban ~= nil and firstRound,
					})
					-- After the packet: the client claims its camera off this phase, and the body goes once
					-- something else is driving the view. A match with no Selection window never gets here and
					-- keeps its bodies until spawnKart stows them, which is where this used to live.
					if ban and firstRound then
						applyBans(ban.run(banTime, RoundConfig.SelectionTime))
					end
					if duo and firstRound then
						duo.pickRoles(DuoConfig.RoleTime, RoundConfig.SelectionTime)
					end
					if firstRound then
						-- IMMEDIATELY BEFORE THE GRID, not before the ban/role vote. The body is a player's streaming
						-- anchor until their kart becomes one, so taking it away any earlier leaves them with neither
						-- for the whole of that vote -- 12s of holding on nothing but Match's grid focus. Both votes
						-- run after the phase packet either way, which is the claim stowing had to wait for.
						forEachPlayerAsync(members(), "awaitAvatar", PlayerRider.AVATAR_WAIT + 1, PlayerRider.awaitAvatar)
						stowMembers()
						-- Populate the grid NOW so players watch their karts (locked, collision-off) while they pick.
						spawnGrid()
						if duo then
							duo.mountAll()
						end
						-- Drivers are on the grid, so let streaming follow the character (not the far grid anchor).
						releaseStreamFocusSoon(gridFocus)
					elseif not prepareRound() then
						-- AFTER the phase packet, never before it: that packet is what swings the camera off the
						-- kart and onto the grid, so the karts are put back while the view is already looking at
						-- where they are going. Moved first, the player watched their own kart teleport.
						return -- called off between rounds; teardown puts whoever is left back in the lobby
					end

					local ready: { [number]: boolean } = {}
					local readyConn = Network.OnServerEvent("SelectionReady"):Connect(function(p)
						if teamOf[p.UserId] ~= nil and not ready[p.UserId] then
							ready[p.UserId] = true
							-- Custom, not a step: selection times out on its own, so plenty of players race
							-- without ever locking in and would be credited with it by the grid steps.
							Analytics.custom(p, "MatchLoadoutLocked")
						end
					end)
					local deadline = os.clock() + pickTime
					while os.clock() < deadline do
						resyncSelectionKarts() -- reflect live kart swaps on the grid
						local live = members()
						local allReady = #live > 0
						for _, p in live do
							-- A gunner is never shown the ability picker, so it can never report ready.
							if duo and duo.isShooter(p.UserId) then
								continue
							end
							if not ready[p.UserId] then
								allReady = false
								break
							end
						end
						if allReady or dev.rush or dev.abort or callOffIfAbandoned("Selection") then
							break
						end
						if dev.skip then
							dev.skip = false
							break
						end
						task.wait(0.2)
					end
					readyConn:Disconnect()
					if callOffIfAbandoned("Selection") then
						return -- the grid is up, but teardown despawns it; better than a countdown to nobody
					end
					resyncSelectionKarts() -- catch a last-instant swap before the grid locks in
				elseif roundNo() > openingRound and not prepareRound() then
					return -- no picker to hide the reset behind, but the field still has to be re-gridded
				end

				-- THE TRACK IS LOADED ONCE: a later round is already sitting in the arena it would load.
				if roundNo() == openingRound then
					phase(Enums.Phase.Loading, RoundConfig.LoadingTime, { mapName = winner, cameraCFrame = gridCamera, gridPos = gridPos })
					-- Spawn here only on the dev fast-path (SelectionTime <= 0); otherwise the grid is already up.
					if not gridSpawned then
						-- The fast path skipped Selection, so the arena has never been pinned and the client has
						-- had no chance to receive it before the mount. Pin it across the spawn, then hand back.
						setStreamFocus(gridFocus)
						spawnGrid()
						releaseStreamFocusSoon(gridFocus)
					end
					awaitMapLoaded()
					if dev.abort or callOffIfAbandoned("Loading") then
						return
					end

					-- Flag marshal walks out and raises the flag; the 3-2-1 only starts once it's UP (real
					-- start-line feel). Still "Loading" on the client while he raises, so no numbers tick early.
					-- nil when the map ships no FlagMarshal folder — then it's just the plain countdown.
					local nodes, marshalCleanup = mapHandle.acquireFlagMarshal(id)
					marshalNodes = nodes
					if nodes and marshalCleanup then
						-- The copy is PersistentPerPlayer, so it reaches nobody until it is pinned. Hand it to
						-- MatchStreaming rather than pinning members here: spectators are on this layer too.
						local MatchStreaming = Import("MatchStreaming")
						local rig = nodes.rig
						MatchStreaming.registerLayerModel(id, rig)
						releaseMarshal = function()
							MatchStreaming.unregisterLayerModel(id, rig)
							marshalCleanup()
						end
					end
					-- Same deal for the knock-props: on a shared arena this match gets its own copy of the
					-- authored set, so a barrel it knocks over is still standing for the race beside it.
					local propContainer, propCleanup = mapHandle.acquireProps(id)
					if propContainer and propCleanup then
						local MatchStreaming = Import("MatchStreaming")
						MatchStreaming.registerLayerModel(id, propContainer)
						releaseProps = function()
							MatchStreaming.unregisterLayerModel(id, propContainer)
							propCleanup()
						end
					end
				end

				-- THE FIRST START ONLY. He is a 4.5s ceremony -- walk out, stand, raise -- which is the right
				-- price for the start of a match and far too much between two rounds of one, where the field
				-- is already sitting on the grid waiting to go again.
				local marshal = if roundNo() == openingRound then FlagMarshal.begin(marshalNodes) else nil
				if marshal and not dev.rush then
					marshal.awaitFlagUp(8)
				end

				phase(Enums.Phase.Countdown, RoundConfig.CountdownTime, { mapName = winner })
				local waved = false
				for i = RoundConfig.CountdownTime, 1, -1 do
					send("Countdown", i)
					-- The flag's swing has to START inside the "1" beat, or the drop reads a beat after GO.
					local lead = if i == 1 and marshal then math.clamp(FlagMarshal.GO_LEAD, 0, 0.9) else 0
					if not holdPhase(1 - lead) then
						break
					end
					if lead > 0 then
						marshal.go()
						waved = true
						if not holdPhase(lead) then
							break
						end
					end
				end
				-- Last gate before the karts are released. Past this line the race has happened as far as
				-- the players are concerned, so an abandonment from here on ENDS the race (with results and
				-- payout) instead of calling it off.
				if callOffIfAbandoned("Countdown") then
					return
				end
				-- LAST-CHANCE SPAWN, before the unlock so the retry is released with everyone else. A grid
				-- spawn can fail (a template that hasn't replicated, a client that never streamed in) and
				-- until now that player raced the whole match with no kart — present on the leaderboard,
				-- never moving. Their pad is still reserved (spawnFloors keeps it for exactly this), so it
				-- costs one attempt: a racer who starts a beat late is recoverable, one with no kart is not.
				for _, p in members() do
					if not MatchScene.findByOwner(p.UserId) and not (duo and duo.isShooter(p.UserId)) then
						local floor = spawnFloors[p.UserId]
						if floor then
							MatchLog.event(id, "no kart for %s at GO — retrying the grid spawn", p.Name)
							spawnKartFor(p, floor, spawnTeamTag[p.UserId] or teamTagFor(p.UserId))
						end
					end
				end

				send("Countdown", 0) -- "GO!" on the beat right after "1"
				if marshal and not waved then
					marshal.go() -- countdown was cut short (dev skip / abort path) — wave now
				end
				lockAbilities(false) -- the previous round's result screen locked them; this round is live
				lockMyKarts(false)
				-- Seed the start-line ability cooldown the instant the lights go (lazy require: AbilityService
				-- pulls in Round.LapService, so a top-level require would risk a load cycle).
				local AbilityService = Import("AbilityService")
				for _, m in members() do
					-- Repair the rack before the flag, not after someone finds a slot that won't fire: a
					-- short/holed/duplicated loadout (a revoked ability, a legacy profile, an admin trim)
					-- reads in-race as "my ability does nothing". normalizeLoadout fills from what they own,
					-- falling back to the starters, so everyone starts with three castable slots.
					AbilityService.normalizeLoadout(m)
					AbilityService.primeRaceStart(m)
					AbilityService.recordRaceLoadout(m)
				end
				BotDriver.release(id) -- AI racers off the line at GO, same instant as players

				-- Time-limited race: run for a fixed duration (map override, else the global default), then rank
				-- by laps + progress. The duration rides the phase payload so the HUD counts the same clock down.
				-- With a lap goal set (a series round) this is the CAP rather than the length: the round ends
				-- at the goal, and the clock is only what settles a field that never reaches it.
				local mapCfg = MapConfig.Get(winner)
				-- MODE first: the clock is a property of the match being played (a 5v5 needs longer than a
				-- 1v1), and only a map with its own explicit override outranks the global default under it.
				local raceDuration = (mode and mode.duration) or (mapCfg and mapCfg.RaceDuration) or RoundConfig.RaceDuration
				-- The MAP stretches the mode's clock (MapConfig.DurationScale): a hard variant is a longer
				-- race than its normal twin, and the mode has no way to know which one it is running.
				raceDuration *= (mapCfg and mapCfg.DurationScale) or 1
				-- ...except an UNTIMED map, which outranks the mode: a sprint ends at the far end
				-- (sprintWinnerId below), and a lap-track clock just ends it with nobody having finished.
				if mapCfg and mapCfg.Untimed then
					raceDuration = mapCfg.RaceDuration or RoundConfig.UntimedRaceCap or raceDuration
				end
				phase(Enums.Phase.Racing, raceDuration, { mapName = winner })
				-- Gunners are deliberately not tracked: they cross no checkpoint, and their pair's result is
				-- mirrored onto them at the buzzer (DuoMode.mirrorResults).
				local racers = if duo then duo.driverMembers(members()) else members()
				-- Bots are tracked alongside the humans: same laps, same standings, same results rows. It is
				-- what makes an AI side a real opponent rather than a moving decoration.
				local botRacers: { { ownerId: number, name: string } } = {}
				for _, bd in BotDriver.roster(id) do
					table.insert(botRacers, { ownerId = bd.ownerId, name = bd.name })
				end
				lap = LapTracker.new(winner, mapHandle.gameLogic(), mapHandle.getLapDetection(), racers, send, botRacers,
					modeId ~= TutorialConfig.ModeId)
				sprintMap = lap.isSprint()
				-- Pace the AI field off the same standings the scoreboard shows (BotGovernor): bots ease
				-- off when they pull away and press when they drop back, so the race stays a race. The
				-- mode's profile decides how tight that leash is — beginners is the tightest.
				if fillBots > 0 then
					lap.onStandings(function(standings)
						BotDriver.pace(id, standings)
					end)
				end
				-- Only a NEW best place pays, so two karts swapping back and forth cannot farm each other.
				local bestPlace: { [number]: number } = {}
				lap.onStandings(function(standings)
					for place, row in standings do
						local userId = row.userId
						local best = bestPlace[userId]
						bestPlace[userId] = math.min(best or place, place)
						if not best or place >= best or userId <= 0 then
							continue
						end
						local p = Players:GetPlayerByUserId(userId)
						if not p or not stillOurs(p) then
							continue
						end
						local paid = overtakeXp[userId] or 0
						local xp = math.max(math.min((best - place) * (Rewards.KartXPOvertake or 0),
							(Rewards.KartXPOvertakeMax or 0) - paid), 0)
						overtakeXp[userId] = paid + xp
						Network:FireClient("KartOvertake", p, { place = place, xp = xp })
					end
				end)
				if duo then
					duo.startWatch()
				end

				-- Bank each lap at the multiplier that is live WHEN IT LANDS. onLap carries the running total,
				-- not a delta, and the node-loop counter can jump more than one lap at a time.
				local creditedLap: { [number]: number } = {}
				lap.onLap(function(userId: number, lapNo: number)
					local prev = creditedLap[userId] or 0
					if lapNo <= prev then
						return
					end
					creditedLap[userId] = lapNo
					matchLaps[userId] = (matchLaps[userId] or 0) + (lapNo - prev)
					local mult = teamMultiplier(teamOf[userId])
					lapCredit[userId] = (lapCredit[userId] or 0) + (lapNo - prev) * mult
					-- PUBLISHED, because the board was reading the wrong number. A side wins on CREDIT, and
					-- a board that summed raw laps told an outnumbered racer they were losing a race they
					-- were winning: solo against a pair, four laps of yours beat their three each, and the
					-- row still read 4 against 6. Rounded here so every surface spells one number (a 2v3
					-- credits 1.5 a lap) and the row total stays the sum of the seat badges.
					local scoreKart = MatchScene.findByOwner(userId)
					if scoreKart then
						scoreKart:SetAttribute("LapScore", math.floor((lapCredit[userId] or 0) + 0.5))
					end
					if lapGoal then
						local side = teamOf[userId]
						for uid, ti in teamOf do
							local mate = if ti == side then MatchScene.findByOwner(uid) else nil
							if mate then
								stampGoal(mate, uid)
							end
						end
					end
					if mult > 1 then
						MatchLog.event(id, "lap %d for %d counted x%.2f (outnumbered)", lapNo, userId, mult)
					end
					local racer = Players:GetPlayerByUserId(userId)
					if racer then
						-- A custom event and NOT a funnel step: this is a time race, so a player who never
						-- moves still reaches the results screen -- as a step every one of them would have
						-- been credited with a lap by the steps that follow.
						if prev == 0 then
							Analytics.custom(racer, "MatchFirstLap")
						end
					end
				end)
				-- POINT-TO-POINT: an open road chain is driven ONCE, so the first racer to bank the run takes
				-- the race there and then rather than driving out a clock with no track left. Their SIDE takes
				-- it in a team mode (promoteId feeds payout below). raceDuration stays the cap for a field
				-- that never reaches the line.
				local sprintWinnerId: number? = nil
				lap.onLap(function(userId: number)
					-- Asked INSIDE the listener: the tracker only reads the map road chain (and so only knows
					-- whether it loops) in lap.start, which runs after this is registered.
					if lap.isSprint() then
						sprintWinnerId = sprintWinnerId or userId
					end
				end)
				-- FIRST SIDE TO THE GOAL takes the round on the lap that banks it; registered after the credit
				-- listener, so the lap that lands is already in sideCredit.
				local goalWinnerId: number? = nil
				if lapGoal then
					lap.onLap(function(userId: number)
						if goalWinnerId == nil and sideCredit(teamOf[userId]) >= (lapGoal :: number) - 1e-6 then
							goalWinnerId = userId
						end
					end)
				end
				-- ONCE PER MATCH: the track allowance is per race, and re-seeding it pays a series three times.
				if roundNo() == openingRound then
					for _, racer in racers do
						RaceVolts.beginRace(racer.UserId, modeId)
					end
				end
				lap.start()

				-- Recover mid-race deaths into a kart on the track (see respawnRacer). Bound ONCE and gated on
				-- `racing`: a per-round connection would hand one death three karts by the third round.
				racing = true
				if roundNo() == openingRound then
					for _, p in members() do
						-- Not the gunners: a fresh character is re-seated by DuoMode's watch, not handed a kart.
						if duo and duo.isShooter(p.UserId) then
							continue
						end
						table.insert(conns, p.CharacterAdded:Connect(function(char)
							if racing then
								task.spawn(respawnRacer, p, char)
							end
						end))
					end
				end

				local devEnded = false
				local raceStart = os.clock()
				local deadline = raceStart + raceDuration
				-- The finale: the last stretch of the clock lays Volts down the road ahead of the field, so
				-- the closing lap is worth driving from anywhere in the order. It runs on through sudden
				-- death and is swept when the racing stops.
				local finaleAt = deadline - VoltDropConfig.Finale.Seconds
				local finale: any = nil
				-- The race's events, as a RUNNING ORDER rather than a pile: raid, quiet, rocks, quiet, raid,
				-- then the finish is theirs. The director refuses itself on anything but a hard map, so this
				-- is a call that normally does nothing (RaceEventConfig.Plan).
				Import("RaceEventDirector").start(mapHandle.root, id, self.mapName, raceDuration)
				while os.clock() < deadline do
					task.wait(0.25)
					if not finale and os.clock() >= finaleAt then
						finale = Import("VoltDropService").startFinale(mapHandle.root, id)
					end
					-- Was `#members() == 0` — it only ended a race nobody was in, and let the far more
					-- common case run its full length: the last opponent quits (or was never on the grid)
					-- and the survivor drives a solo lap for two minutes. Falling out here lands on the
					-- normal results path, so they still get the win and the payout for what they raced.
					if abandonedForReal() then
						-- The breakdown is the diagnosis -- karts vs members vs bots says WHICH side
						-- vanished, which is the question the old one-number line could not answer.
						earlyPayoutCap = math.max(1, math.floor((os.clock() - raceStart) * EARLY_VOLTS_PER_SECOND))
						MatchLog.event(id, "RACE ENDED EARLY after %.1fs thin — %d kart(s) on track, %d member(s), %d bot(s) alive; payout capped at %d",
							thinFor(), racersOnTrack(), #members(), #BotDriver.roster(id), earlyPayoutCap)
						-- A WALKOVER, not a result: every rival side has gone quiet, so the survivors take
						-- the match whatever the lap board says.
						walkoverTeam = lastSideStanding()
						break
					end
					if sprintWinnerId then
						MatchLog.event(id, "SPRINT: %d crossed the line after %.1fs - race over",
							sprintWinnerId, os.clock() - raceStart)
						break
					end
					if goalWinnerId then
						MatchLog.event(id, "LAP GOAL: %d reached %d lap(s) after %.1fs - round over",
							goalWinnerId, lapGoal or 0, os.clock() - raceStart)
						break
					end
					if dev.endRace or dev.rush or dev.skip or dev.abort then
						devEnded = true
						break
					end
				end
				-- Consumed here: everything past this point is the result presentation, which /endrace is
				-- asking to SEE, not to skip as well. A forced end also skips sudden death.
				dev.skip = false
				dev.endRace = false
				dev.rush = false

				-- SUDDEN DEATH: the next contender lap wins. The window is hidden from players; if it runs out,
				-- a random contender takes it. What "level" means is per-mode — see overtimeContenders.
				local overtimeWinnerId: number? = nil
				-- A round with a goal is decided the moment someone reaches it, so there is nothing to break.
				local contenders = if devEnded or sprintWinnerId or goalWinnerId or not overtimeAllowed()
					then nil
					else overtimeContenders(lap.results(), isFFA, teamOf, lapCredit) or tutorialForcedContenders(lap.results())
				-- A series breaks its ties on a shorter clock: the rounds either side of a level one are
				-- what actually settle the match.
				local overtimeDuration = if series then RoundConfig.SeriesOvertimeDuration else RoundConfig.OvertimeDuration
				if contenders and #members() > 0 then
					-- A scripted round stays scripted: only the side it is handed to can take the sudden-death lap.
					local scriptTeam = tutorialRoundTeam(lap.results())
					local isContender: { [number]: boolean } = {}
					for _, userId in contenders do
						if scriptTeam == nil or teamOf[userId] == scriptTeam then
							isContender[userId] = true
						end
					end
					lap.onLap(function(userId: number)
						if overtimeWinnerId == nil and isContender[userId] then
							overtimeWinnerId = userId
						end
					end)
					-- Paid to the tied leaders, not the field: reaching sudden death IS the achievement, and it
					-- lands while the wallet cue can still be seen (the result screen is a phase away).
					for _, userId in contenders do
						local racer = Players:GetPlayerByUserId(userId)
						if racer then
							RaceVolts.overtime(racer)
						end
					end
					MatchLog.event(id, "OVERTIME: %s tied (%d contender(s)) — sudden death for %ds",
						if isFFA then "racers" else "sides", #contenders, overtimeDuration)
					sendViewers("RaceOvertime", { contenders = contenders })
					if finale then
						finale.overtime()
					end
					local otScene = sceneFolder()
					if otScene then
						otScene:SetAttribute("Overtime", true)
						otScene:SetAttribute("RaceEndsAt", nil)
					end
					-- A mode that concedes sudden death (the tutorial) is fed how far through the window the
					-- race is, and eases off across the run to the line rather than at the banner — see
					-- BotDriver.concede. Every other mode's profile carries no band and this does nothing.
					-- Only when a HUMAN is in the tie: an all-bot sudden death has nobody to concede to, and a
					-- field easing off to decide it between themselves is just a slow lap to watch.
					local humanContender = false
					for _, userId in contenders do
						if userId > 0 and isContender[userId] then
							humanContender = true
							break
						end
					end
					local otStart = os.clock()
					local otDeadline = otStart + overtimeDuration
					while os.clock() < otDeadline and overtimeWinnerId == nil do
						if humanContender then
							BotDriver.concede(id, (os.clock() - otStart) / OVERTIME_CONCEDE_SPAN)
						end
						task.wait(0.1)
						if abandonedForReal() then
							walkoverTeam = walkoverTeam or lastSideStanding()
							break -- sudden death with one racer left is decided already
						end
					end
					BotDriver.concede(id, nil)
					if overtimeWinnerId == nil and not walkoverTeam then
						local pool = {}
						for userId in isContender do
							table.insert(pool, userId)
						end
						if #pool > 0 then
							overtimeWinnerId = pool[math.random(#pool)]
						end
					end
					MatchLog.event(id, "overtime over: winner %s", tostring(overtimeWinnerId))
				end

				racing = false
				BotDriver.stopCasting(id) -- race over: bots stop firing abilities (they still pose for the podium)
				lockAbilities(true) -- no cast may land between here and the podium
				lap.stop()
				if finale then
					finale.stop()
				end
				-- The director refuses a second start while its show is live: a round that leaves one running
				-- gives the next one no events at all.
				Import("RaceEventDirector").stop(id)
				Import("OznInvasionService").stop(id)

				if dev.abort then
					return -- /endmatch: straight to teardown, no payout and no win screen
				end

				results = lap.results()
				if duo then
					duo.mirrorResults(results) -- a pair is paid as a pair
				end
				-- The finishing lap is the win -- a sprint run, a lap goal reached or a sudden-death lap --
				-- even if the racer it beat is fractionally further along by the time the tracker stops.
				-- /endrace promotes alike.
				local promoteId = sprintWinnerId or goalWinnerId or overtimeWinnerId or dev.winnerId
				dev.winnerId = nil
				if promoteId then
					for i, entry in results do
						if entry.userId == promoteId then
							table.remove(results, i)
							table.insert(results, 1, entry)
							break
						end
					end
					for i, entry in results do
						entry.position = i
					end
				end
				-- walkoverTeam first: a sudden-death lap driven by someone who then quit must not hand the
				-- match to a side that is no longer here.
				forcedTeam = walkoverTeam or (if promoteId then teamOf[promoteId] else nil)

				-- THE ROUND IS SCORED HERE, the match below it. A one-race mode falls straight through; a
				-- series banks the round, shows it, resets the grid and comes back for the next one.
				if series then
					-- forcedTeam first: somebody who quit must not be handed a scripted win. The script then
					-- outranks the real standings, which is the whole point of it.
					local roundTeam = forcedTeam
						or tutorialRoundTeam(results)
						or (if isFFA then (results[1] and teamOf[results[1].userId]) else scoredWinnerTeam(results))
					local roundJust = series.round
					series.credit(roundTeam, walkoverTeam ~= nil)
					-- COUNTED FIRST: "is it over" is about the round that would come NEXT -- asked on the one
					-- just played, a drawn third round starts a fourth.
					series.round += 1
					-- A walkover has nobody left to race the rest of the series against, so it ends here and
					-- pays out as the match result it has become.
					if series.over() or walkoverTeam then
						forcedTeam = series.winner() or series.leader() or forcedTeam
						MatchLog.event(id, "SERIES over after %d round(s): team %s takes it (%s)",
							roundJust, tostring(forcedTeam), series.scoreLine(teamIds()))
						break -- the match result below is this round's result screen; it gets no round banner
					end
					showRoundResult(results, roundJust, roundTeam)
					lapCredit = {}
					continue
				end
				break
			end

			payout(results, forcedTeam)
			settleDuel(results)
			phase(Enums.Phase.PostRace, RoundConfig.PostRaceTime, { mapName = self.mapName }, true)

			-- Win screen cleanup: wipe EVERY kart's lingering ability effects / rigs / scale (not just the
			-- podium winners) and sweep decoy clones, so nothing dirty carries into the victory shot. The
			-- clients drop their local world VFX + props off the same WinnerShowcase signal.
			AbilitySweep.purge(id)
			ShowcasePrep.resetAllKarts(MatchScene.kartsFolder(id))
			ShowcasePrep.sweepClones()

			-- Victory podium cinematic: the winning karts (FFA → top 3; team → the winning team) snap
			-- onto the map's authored Showcase.Spot markers; the client holds a fixed camera (Showcase.Camera)
			-- and the authored WinPanel draws its banner over them, THEN its stat cards. No markers
			-- (or nobody scored) skips straight to the cards.
			local showcase = PodiumShowcase.build(results, MatchScene.kartsFolder(id), mapHandle.gameLogic(), RoundConfig.ShowcaseTime)
			-- Held from here so it streams in under the banners: a racer who stopped short of the podium
			-- is streaming wherever their kart stands (LongHallway's podium is 14k studs from its grid).
			local showcaseMarkers = if showcase then mapHandle.gameLogic() and mapHandle.gameLogic():FindFirstChild("Showcase") else nil
			local podiumFocus = showcaseMarkers and showcaseMarkers:FindFirstChildWhichIsA("BasePart", true)
			if podiumFocus then
				setStreamFocus(podiumFocus)
			end

			-- Sent per racer, never broadcast: this is "did YOU win". Spectators get nothing (they lost
			-- nothing), and the bot rows resolve to no Player through their negative owner ids.
			task.wait(RESULT_BANNER_DELAY)
			for _, entry in results do
				local p = Players:GetPlayerByUserId(entry.userId)
				if p and p.Parent == Players then
					Network:FireClient("ShowBanner", p, { kind = if entry.won then "Victory" else "Defeat" })
				end
			end
			task.wait(RESULT_BANNER_LEAD)
			local postRaceElapsed = RESULT_BANNER_DELAY + RESULT_BANNER_LEAD

			if showcase and RoundConfig.ShowcaseTime > 0 then
				sendViewers("WinnerShowcase", showcase.payload)
				task.wait(SHOWCASE_FREEZE_LEAD) -- let clients freeze before we plant the poses
				ShowcasePrep.hideNonWinners(MatchScene.kartsFolder(id), showcase) -- only the winning karts stay in shot
				PodiumShowcase.present(showcase)
				-- Two beats: 0.5 catches a freeze that lost the 0.25s lead to ping, 1.5 a mobile
				-- client hitching through the camera cut. Each restage is a fresh replication delta.
				for _, beat in { 0.5, 1.5 } do
					task.delay(beat, function()
						PodiumShowcase.restage(showcase)
					end)
				end
				sendViewers("Scoreboard", results) -- results overlay ON TOP of the framed, frozen karts
				holdPhase(RoundConfig.ShowcaseTime, true)
				postRaceElapsed += SHOWCASE_FREEZE_LEAD + RoundConfig.ShowcaseTime
			else -- no showcase ran → show the results card on its own
				sendViewers("Scoreboard", results)
			end
			holdPhase(math.max(0, RoundConfig.PostRaceTime - postRaceElapsed), true)
		end)

		if not ok then
			MatchLog.warn(id, "run error: %s", tostring(err))
		end
		teardown()
	end

	return self
end

return Match
