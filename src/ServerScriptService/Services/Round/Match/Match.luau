--@title: Match
--[[@description:
	One instanced race on its OWN map instance ("arena slot"): spawns a queue-formed party onto that
	instance's spawn grid (karts inherit the player's MatchId so clients only see/collide their own
	layer), runs Voting → Selection → Loading → Countdown → Racing → PostRace, tracks laps via a
	per-match LapTracker, pays out, then despawns and returns players to the lobby. All round/lap/vote
	network events are fired to THIS match's members only (FireClient), so the existing race HUD +
	vote + selection controllers work per-layer with no changes. Closure-table handle (no metatables),
	driven by MatchManager: the match votes on its candidates, loads that map at its slot offset, and
	destroys it on teardown.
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
local ChatAnnounce = Import("ChatAnnounce")
local HubRemotes = Import("HubRemotes")
local VoteSession = Import("VoteSession")
local DuoMode = Import("DuoMode")
local BanVote = Import("BanVote")
local Analytics = Import("Analytics")
local AnalyticsConfig = require(Config.AnalyticsConfig)
local RematchService = Import("RematchService")

-- Voting is deliberately absent: a single-candidate ballot skips the phase, so as a step it would
-- read complete for those matches anyway. "the map was decided" is reported as MapChosen instead,
-- from the one line both branches pass through.
local FUNNEL_STEP_BY_PHASE = {
	[Enums.Phase.Selection] = "GridSelection",
	[Enums.Phase.Loading] = "MapLoaded",
	[Enums.Phase.Countdown] = "CountdownStart",
	[Enums.Phase.Racing] = "RaceStart",
	[Enums.Phase.PostRace] = "ResultsSeen",
}

-- Grace between firing WinnerShowcase (clients release local kart control) and the server planting
-- the podium poses, so the anchored Body CFrame is what the now-frozen clients see.
local SHOWCASE_FREEZE_LEAD = 0.25

-- The personal result comes before the podium: a beat of quiet after the buzzer, then VICTORY /
-- DEFEAT slams on each racer's own screen, then the cinematic once it has cleared. The lead covers the
-- banner's whole reveal (BannerConfig hold 1.7 + 0.91s of drop and exit) AND the tail of its 3.9s
-- sting -- the art clearing is not the beat ending, and the showcase sting landing under it was what
-- made the end of a race sound like three cues at once.
local RESULT_BANNER_DELAY = 0.35
local RESULT_BANNER_LEAD = 3.9

-- When teardown checks that it really did send everyone home. Past LobbySpawnService's own settle
-- window, so a landing that is merely waiting on the lobby floor to stream is not reported as a loss.
local HOME_ASSERT_DELAY = 8

-- Must be a kart with a MODEL. "Default" is a stat preset with no template, so it could only ever
-- fail to spawn; Kart5 is the free starter every profile owns. Mirrors Lifecycle/Spawn's own fallback.
local FALLBACK_KART = "Kart5"

-- Longest the AI field will wait for real accounts to arrive before it votes anyway. Off the ballot
-- thread, so this only ever costs the bots their place near the front of the tally.
local BOT_VOTE_WARMUP = 4
-- Per-player budget for streaming the arena in before we mount them onto the grid.
local PREFETCH_TIMEOUT = 6
-- How long the arena keeps its replication focus AFTER the grid spawns. Dropping it the same frame
-- the character is welded 100k studs away left the client's streaming centre chasing a position it
-- hadn't received yet, so the driver could arrive before the ground did.
local STREAM_HOLD_AFTER_SPAWN = 5

local Match = {}

-- Matches this SERVER has paid out since it booted, ranked against everything else. Per-profile
-- lifetime counts live on the profile (RankedMatches/NormalMatches); this is the live split, which is
-- the one that answers "is anybody actually queueing ranked". Read by /matches.
Match.Played = { ranked = 0, normal = 0 }

-- Lap credit is a float (an outnumbered side's laps are multiplied), so "level" is a tolerance.
local CREDIT_EPS = 1e-4

-- The racers who can still win this at the buzzer, or nil when the result is already decided (or
-- overtime is off). Lap count, not the progress scalar: a metre of racing line is not a win.
--
-- WHAT COUNTS AS A TIE DEPENDS ON THE MODE. Reading it as "two racers share the top lap count"
-- regardless is why every 2v2 and 3v3 went to sudden death: a team match is won on the side's TOTAL
-- lap credit (see scoredWinnerTeam), so 10+10+9 against 10+8+7 is a clear win -- but both sides have
-- a racer on lap 10 and that test called it a tie. It also called two TEAMMATES sharing the top lap
-- count a tie, which sent a team that had already won into sudden death against itself.
--   FFA   every roster is a singleton, so the racers sharing the top lap count ARE the tie.
--   Teams the SIDES level on lap credit are the tie, and every racer on one of them is a contender:
--         the next lap any of them completes is the credit that breaks it.
-- A grid that completed NO laps is not a tie either. It used to be one -- every racer sat on lap 0,
-- which the test read as level -- so a race nobody drove bought itself an overtime window and then
-- ended with no winner anyway (scoredWinnerTeam pays nothing on zero credit). Sudden death breaks a
-- tie between racers who earned one; it is not a retry for a race that never happened.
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

-- id: unique layer string; players: the party; candidates: the map ballot; teams: { { userId } };
-- onEnd(self): called when the match is fully torn down; botCount: AI racers to fill the grid;
-- modeId: DuoConfig.ModeId turns each team into a driver + a back-seat gunner (see DuoMode).
-- slotOffset: this match's arena-slot translation (where its own map instance is loaded);
function Match.new(id: string, players: { Player }, candidates: { string }, teams: { { number } }, onEnd: (any) -> (), botCount: number?, slotOffset: Vector3?, botTeamIds: { string }?, modeId: string?)
	local self = { id = id }
	local fillBots = botCount or 0
	self.players = players -- the party roster (read by MatchManager:GetActiveSnapshot for the board)
	self.modeId = modeId -- what this match IS; RankGuard asks it whether admin commands may touch it
	self.bots = fillBots
	self.phase = nil :: string?
	self.kartUnlockWatch = nil :: RBXScriptConnection?
	self.mapName = nil :: string? -- set to the vote winner once resolved (read by GetActiveSnapshot)

	local mapHandle: any = nil -- this match's MapInstance.Handle; loaded after the vote, destroyed on teardown
	local releaseMarshal: (() -> ())? = nil -- set only on a SHARED arena, where the marshal rig is a per-match copy
	local releaseProps: (() -> ())? = nil -- ditto for the arena's knock-props: this match's own copies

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
		BotDriver.setSkill(id, fieldSkill)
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

	-- WHAT THIS MATCH IS MADE OF, counted over the sides the bots have joined. A grid that cannot hold
	-- a race calls itself off inside the first poll of the vote, and the only trace used to be a ballot
	-- that resolved in a few milliseconds — which reads as a broken vote, not as a match launched dead.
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

	-- A lap is worth (biggest rival side / your side) to its team, so one racer against two counts every
	-- lap double and against three triple — whether the team started short or lost someone. Scaled as
	-- the lap LANDS, not at the buzzer: laps driven while the team was whole are worth what they were
	-- then. Never below 1 — being the bigger side is its own advantage, not a penalty.
	local lapCredit: { [number]: number } = {}
	-- Which kart each bot is driving, filled when the grid spawns. The win screen renders a row's kart
	-- from entry.kartId, and a bot has no profile to read one off.
	local botKartIds: { [number]: string } = {}
	local botUsers: { [number]: string } = {}
	local botAvatars: { [number]: number } = {}

	-- Live head count of a side. A bot never disconnects, so it is always present — counting it absent
	-- would pay its teammate the outnumbered multiplier for a partner sitting right there on the track.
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
		-- The bots this side is owed but has not been handed yet (pre-grid). Netted against the ones
		-- already in the roster, so a side is never counted twice once spawnGrid seats them.
		return n + math.max((botSeats[teamId] or 0) - seated, 0)
	end

	-- How outnumbered this side is, measured against the BIGGEST rival side (a three-way mode is
	-- outnumbered by whoever is deepest, not by the sum of everyone else). In FFA every side is a
	-- singleton, so this is 1 there by construction.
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

	-- Sides that still have somebody on them, and how many sides there are. Bots count as present, so
	-- an AI side never goes quiet. Below two of them there is nobody left to race, however many karts
	-- are still on the track: a 2v2 whose whole red side quits is two team-mates driving alone, and a
	-- head count of the grid cannot see that.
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

	-- The other side is GONE -- every human on it has left and it has no bots. A 1v1 is one player per
	-- side, so this is also what makes a duel end the moment the loser walks out.
	local function contestLost(): boolean
		local alive, total = sidesAlive()
		return total >= 2 and alive < 2
	end

	-- WHO IS LEFT when the contest is over: the one side still standing, or nil while it is still a
	-- race (or when the grid emptied entirely). This is what a walkover is settled on -- see the early
	-- exit in the racing loop.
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

	-- Set when the race is cut short because every rival side walked out. THE SURVIVORS TAKE THE MATCH,
	-- whatever the lap credit says: scoring them against a grid that stopped driving handed a loss --
	-- and in ranked a trophy charge -- to the side that did nothing but stay. The quitters pay for the
	-- match themselves through LeavePenalty; nobody is charged twice for the same walkout.
	local walkoverTeam: number? = nil

	-- MatchManager expands FFA into one team per player, so an all-singleton roster IS FFA. Tagging
	-- those karts "T1"/"T2" would have clients read every racer as their own team (allies, colour).
	-- Measured over the FULL sides (bots included): a 2v2 against AI arrives here as one human team
	-- plus a bot side, and reading that as FFA drops the team colours, the ally plates and the board.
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

	-- Dev overrides for the admin chat commands (/skip, /endrace, /fastwin, /endmatch — see
	-- KartService/AdminCommands). Nothing in a normal match ever writes them; each is consumed by the
	-- phase that acts on it, so PostRace still plays at full length after a rushed race.
	local dev = { skip = false, rush = false, endRace = false, abort = false, winnerId = nil :: number? }
	self.dev = dev

	-- Each racer's start-pad floor, for the on-death respawn (so a fall/death isn't a DNF).
	local spawnFloors: { [number]: CFrame } = {}
	local spawnTeamTag: { [number]: string } = {}
	local lastSpawnKart: { [number]: string } = {} -- last kartId spawned per player, so a mid-Selection swap re-spawns
	local lastSpawnModelSkin: { [number]: string } = {} -- the model skin they raced in; the 1v1 stake
	local gridSpawned = false
	-- Who has reported the arena streamed in on their OWN machine (the MapLoaded ack). Collected from
	-- the start of the match, not just while the loading gate is open: most clients stream the track
	-- during Selection and ack there, long before the gate asks.
	local mapLoaded: { [number]: boolean } = {}

	-- A REMATCH BEGINS BEFORE THIS MATCH HAS FINISHED TEARING DOWN, and it takes the same people.
	-- Everything in teardown works per PLAYER rather than per layer, so without this test the ending
	-- match despawns the new match's kart, clears the MatchId it just set (which unpins the player in
	-- MatchStreaming, so the new arena never streams) and pivots them to the lobby mid-countdown.
	-- A player already cleared to "" is still ours to finish tidying; one carrying another match's id
	-- is not. Same guard `releasePlayer` gives the player who leaves the win screen early.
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

	-- THE CONTEST TEST. A match is worth running while it has someone to show it to (a human) and
	-- someone to race against. Bots count as opponents — a lone human against five bots is a real
	-- race — so the case this catches is the one nothing caught before: the last opponent leaves, or
	-- never spawns, and the survivor is left driving a 120-second solo lap around an empty track.
	-- Who is actually racing. Before the grid exists that's the roster it WILL have; after, it's the
	-- karts really on the track — which is the honest count, because it also excludes a player whose
	-- kart failed to spawn. A member with no kart is a passenger, not an opponent.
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

	-- self.soloOk (set by MatchManager from the party) exempts a match from needing an opponent. Only
	-- the isolation debug tools want that: startSplit puts each connected player in a match of their
	-- own precisely to prove two one-kart matches stay separate. A match with NOBODY in it still ends.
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

	-- THE IN-RACE ABORT: not "is the grid empty" but "has it STAYED empty". A kart model is destroyed
	-- and rebuilt on every death, fall, /unstuck and Selection kart swap, so racersOnTrack() dips for a
	-- beat as a matter of routine -- and the racing loop used to end the race on whichever poll landed
	-- in that dip. Everyone actually leaving is not transient and still ends it on the spot.
	-- In seconds, since the two callers poll at different rates; long enough to outlast a death, which
	-- waits out a whole LoadCharacter round-trip before the new kart exists.
	local ABANDON_GRACE = 6
	local abandonSince: number? = nil
	local function thinFor(): number
		return if abandonSince then os.clock() - (abandonSince :: number) else 0
	end
	local function abandonedForReal(): boolean
		if #members() == 0 then
			return true
		end
		-- A side that has gone dark is not a dip. The grace is there for a kart model that vanishes for
		-- a beat (a death, a swap); nobody rebuilds a player who left the server, so a 1v1 whose
		-- opponent quits ends on the spot rather than six seconds later.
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
			-- Logged the moment the grid THINS, not when the abort fires: by then the picture has moved
			-- on, and "which one of them vanished" is the whole question. Bots are counted off the
			-- driver rather than the scene, so a bot missing from the folder shows up as the mismatch.
			MatchLog.event(id, "grid thinned — %d kart(s) on track, %d member(s), %d bot(s) alive; %ds to abort",
				racersOnTrack(), #members(), #BotDriver.roster(id), ABANDON_GRACE)
		end
		return now - (abandonSince :: number) >= ABANDON_GRACE
	end

	local function layerAttr(p: Player, name: string): string
		local v = p:GetAttribute(name)
		return if typeof(v) == "string" then v else ""
	end

	-- Lobby spectators pinned to this match. Racers carry ViewMatchId too, so a watcher is the one with
	-- no MatchId of its own -- same test ZoneService uses to derive Zone.Spectate.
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
			-- Teardown's last phase() must not reach someone the rematch has already put on a new grid:
			-- it would reset their race HUD to the lobby mid-countdown. No-op while a match is running.
			if stillOurs(p) then
				Network:FireClient(remoteName, p, payload)
			end
		end
	end

	-- send() plus this match's spectators. Only the end-of-race presentation uses it: mid-match phases
	-- drive participant-only UI (vote, kart/ability picker) that a watcher must never be handed.
	local function sendViewers(remoteName: string, payload: any)
		send(remoteName, payload)
		for _, p in watchers() do
			Network:FireClient(remoteName, p, payload)
		end
	end

	-- MATCH NEWS in the chat window, to the racers and the people watching them and nobody else: a
	-- lobby full of players who never joined this race has no use for who quit it. Same stillOurs
	-- guard send() carries, so a line cannot land in the rematch that has already taken these players.
	local function say(body: string, racersOnly: boolean?)
		local to = {}
		for _, p in members() do
			if stillOurs(p) then
				table.insert(to, p)
			end
		end
		if not racersOnly then
			for _, p in watchers() do
				table.insert(to, p)
			end
		end
		ChatAnnounce.system(to, body)
	end

	-- The result, once, in words, and only to the people who raced it -- a spectator has the win screen
	-- in front of them and does not need it repeated in chat. A side is named after whoever on it finished highest -- "T2 wins"
	-- means nothing to the person reading it -- and a bot is named off its persona, the only name
	-- channel it has.
	local function announceResult(results: { any })
		local top, winners = nil, 0
		for _, entry in results do
			if entry.won then
				top = top or entry
				winners += 1
			end
		end
		if not top then
			say("Race over. Nobody scored a lap.", true)
			return
		end
		local p = Players:GetPlayerByUserId(top.userId)
		local name = if p then p.DisplayName else (botUsers[top.userId] or top.user or "A racer")
		say(if winners > 1 then `Race over. {name}'s team wins!` else `Race over. {name} wins!`, true)
	end

	-- FIND-only, never MatchScene.scene(): that one is create-or-get on the server, and teardown phases
	-- Intermission AFTER destroying the scene — so asking for it there would resurrect the folder (and its
	-- four subfolders) as a ghost match that the world Matches board would then paint forever.
	local function sceneFolder(): Folder?
		local root = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
		local f = root and root:FindFirstChild(MatchScene.sceneId(id))
		return if f and f:IsA("Folder") then f :: Folder else nil
	end

	-- The last phase sent, and when. THE RESYNC ANSWER: a client that was still booting when a phase
	-- went out dropped it on the floor — the ability picker, the match camera and the vote all bow out
	-- while BootGate is up — and every one of them asks for a replay on BootGate.onRelease. Nothing
	-- answered, so a player whose boot outlasted the Selection broadcast got no ability pick, no camera
	-- on the grid and never acked the map. That is every first race on the tutorial server, where
	-- MatchHost begins the moment the Player objects exist, seconds before their clients are dressed.
	--
	-- The REMAINING time is replayed, not the original duration: a picker that opens with 15s left on a
	-- phase which has 4s to run is a clock the player watches lie to them.
	local lastPhase: { name: string, duration: number?, data: any?, at: number }? = nil
	-- Forward-declared: the resync below re-deals a live ban vote, and the vote itself is only built
	-- once the roster is known, far below here.
	local ban = nil
	-- Same for the MAP vote, and for the same reason: the grid opens on its own OpenVote packet, not
	-- on the phase, so replaying the phase to a client that booted mid-ballot showed them nothing at
	-- all -- they sat out the vote and their screen lifted onto a map somebody else had picked.
	local liveVote = nil

	local function phase(name: string, duration: number?, data: any?, includeWatchers: boolean?)
		self.phase = name
		lastPhase = { name = name, duration = duration, data = data, at = os.clock() }
		MatchLog.event(id, "phase: %s%s", name, if duration then (" (" .. tostring(duration) .. "s)") else "")
		local funnelStep = FUNNEL_STEP_BY_PHASE[name]
		if funnelStep then
			for _, p in members() do
				Analytics.funnel(p, "Match", funnelStep, { mapName = self.mapName })
			end
		end
		-- After ResultsSeen, because the offer only reaches a player once the win screen is up. Its
		-- session opens at launch (the button has to exist before the screen draws), which is why the
		-- step cannot be logged there.
		if name == Enums.Phase.PostRace then
			RematchService.offer(id)
		end
		-- Spectators receive no mid-match RoundPhase (it drives participant-only UI), so the two things
		-- their HUD needs — what phase this match is in and when the clock runs out — ride the scene
		-- folder, which replicates to anyone the match is streamed to.
		local scene = sceneFolder()
		if scene then
			-- Which MODE is racing here. Constant for the match's life, written on every phase because
			-- this is the one place that reliably has both the scene and `modeId`. It is what lets a
			-- watcher tell a first race from a 2v2 without a remote (SpectateService's filter).
			if scene:GetAttribute("Mode") ~= modeId then
				scene:SetAttribute("Mode", modeId)
			end
			scene:SetAttribute("Phase", name)
			local endsAt = if name == Enums.Phase.Racing and duration
				then workspace:GetServerTimeNow() + duration
				else nil
			scene:SetAttribute("RaceEndsAt", endsAt)
			-- The 3-2-1 as an INSTANT (when the karts are released) rather than a tick. A tick only
			-- tells you a countdown is happening; the instant tells you where it already is, which is
			-- what lets a spectator tuning in on "2" pick it up at 2 instead of replaying from 3.
			-- ...and it SURVIVES into Racing: the openings anchored to the release (the nameplate
			-- rack + streak reveal) run a few seconds past GO, and clearing it on the Racing phase cut
			-- them off on the beat. CountdownController ignores a release already long gone.
			if name == Enums.Phase.Countdown then
				scene:SetAttribute("CountdownEndsAt",
					if duration then workspace:GetServerTimeNow() + duration else nil)
			elseif name ~= Enums.Phase.Racing then
				scene:SetAttribute("CountdownEndsAt", nil)
			end
			scene:SetAttribute("Overtime", nil) -- sudden death is raised inside Racing; any edge ends it
		end
		-- THE SAME NEWS FOR A CLIENT THAT HAS NO REMOTES. ReplicatedFirst's loading screen holds an
		-- arrival on a reserved server until the race actually starts, and it runs before
		-- ReplicatedStorage has replicated -- so an attribute is the only channel it can hear this on.
		for _, p in members() do
			p:SetAttribute("MatchPhase", name)
		end
		local payload = { phase = name, duration = duration, data = data }
		if includeWatchers then
			sendViewers("RoundPhase", payload)
		else
			send("RoundPhase", payload)
		end
	end

	-- Hold until every member's client has reported in (HubRemotes.clientReady), or until each of them
	-- is past the ceiling HubRemotes counts from their OWN join. Bounded and never fatal: a client that
	-- never reports still gets its race, a beat late, which beats the rest of the party waiting on it.
	-- Polled rather than signalled — the fact arrives on a remote this module does not own, and one
	-- poll a quarter-second costs nothing next to a race.
	--
	-- THE CEILING IS PER PLAYER, not per hold. This runs twice (the ballot, then Selection) and on a
	-- reserved server MatchHost has already run it once: a fresh 25s each time meant one slow client
	-- could be waited out three times over, which is a 1v1 standing in a lobby for a minute and a
	-- quarter before the vote opens.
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
				MatchLog.warn(id, "gave up after %.1fs — starting %s with %d client(s) past their dress"
					.. " ceiling and still loading (%s); they get the resync instead",
					os.clock() - startedAt, tostring(what or "the grid"), #waiting, table.concat(waiting, ", "))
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

	-- Replay the live phase to ONE player, on their request (RoundPhaseSyncRequest). Fired by every
	-- controller that had to bow out under BootGate, so this is what makes a late-dressed client catch
	-- up instead of sitting out the phase it missed.
	function self.resync(p: Player)
		local last = lastPhase
		if not last or teamOf[p.UserId] == nil then
			return
		end
		local left = if last.duration then math.max(0, last.duration - (os.clock() - last.at)) else nil
		Network:FireClient("RoundPhase", p, { phase = last.name, duration = left, data = last.data })
		-- The phase alone cannot restore the ban screen: the client declines to open the picker while
		-- data.ban is set, waiting on a packet that was already sent once and missed.
		if ban and last.name == Enums.Phase.Selection then
			ban.reopenFor(p)
		end
		if liveVote and last.name == Enums.Phase.Voting then
			liveVote.syncTo(p)
			MatchLog.warn(id, "vote re-sent to %s (booted mid-ballot)", p.Name)
		end
		MatchLog.trace(id, "resynced %s to %s (%ss left)", p.Name, last.name,
			if left then string.format("%.0f", left) else "-")
	end

	-- ONE PLAYER'S FAILURE MUST NOT COST THE REST OF THE ROSTER THEIRS. Teardown protects each STEP
	-- (see step()), which still let a throw on the first player skip every player after them inside it
	-- -- in a 1v1 that is one racer home and one left standing in the arena.
	local function forEachPlayer(list: { Player }, what: string, fn: (Player) -> ())
		for _, p in list do
			local ok, err = pcall(fn, p)
			if not ok then
				MatchLog.warn(id, "%s failed for %s: %s", what, p.Name, tostring(err))
			end
		end
	end

	-- MatchId stays set through PostRace (it's what the scene + HUDs key off), and tryActivate treats
	-- "in a match" as castable — so without this flag a cast during the podium would re-spawn the
	-- ability VFX the win-screen sweep just cleared.
	-- The flag carries the match id, not `true`: a rematch starts while this match is still tearing
	-- down, so a lock left behind by THIS race would otherwise refuse every cast in the NEXT one as
	-- "race-over". AbilityService only honours a lock that names the player's current match.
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
				-- Taking the layer clears the lock outright, whatever raised it. A lock is only ever
				-- valid for the match that set it, so anything still on the player at the moment this
				-- race claims them is by definition stale -- and the race must not have to trust the
				-- previous one's teardown to have cleaned up after itself.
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
					p:SetAttribute("MatchGridPos", nil) -- a grid this match no longer owns; see the stamp in run()
					p:SetAttribute("MatchPhase", nil)
				end
			end
		end)
		lockAbilities(false)
	end

	-- The party's bodies stand in the lobby until the grid mounts them, which is a vote and an arena
	-- load away. Clients stop drawing them the moment the layer lands (LayerVisibilityController), so
	-- pin them too — an invisible avatar that can still be walked around the lobby is worse than a
	-- visible one. DriverMount unanchors on the way into the seat; teardown covers everyone it never
	-- reached (a sat-out racer, an abandoned vote).
	local function pinCharacter(p: Player, pinned: boolean)
		-- Hands back a body stowMembers took, for a match that ends before any kart exists (despawn
		-- covers everyone who got one). Before the anchor: there is nothing to anchor until it is back.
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

	-- A claimed player is GONE from the lobby, and the body is the last thing to hear about it: it
	-- stands on the queue pad through the selection and the arena load before the grid mounts it.
	-- Where the rider will be DRAWN at spawn (PlayerRider) the body is not needed for any of that, so
	-- take it away and there is nothing to anchor, nothing for every other lobby client to hide, and
	-- nothing to replicate.
	--
	-- AT SELECTION, not at claim: the client's camera has no subject of its own here, and
	-- MatchViewController only claims it when a phase packet arrives. Stowing at claim took the body
	-- away in the same instant the vote's camera was being set up, and the vote ran with the camera
	-- pointed at nothing. By Selection the claim is live and holds until the kart chase cam takes over.
	--
	-- canDraw, not enabled(): stowing someone whose avatar never published leaves them with no body to
	-- weld and no rig to draw, which is a racer sitting in an invisible seat the watchdog then fights.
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

	-- Spectators leave with the match they were watching. Without this their ViewMatchId outlives the
	-- scene we are about to destroy, and the only thing that ever ends their spectate is the client's
	-- 3Hz "my target vanished" poll -- which strands them in Zone.Spectate if it doesn't land.
	local function clearWatchers()
		local live = watchers()
		-- Cover before the attributes, same rule the roster gets at the top of teardown: clearing these is
		-- what ends spectate on the client, and its exit handlers cut the camera on that same change.
		Import("ZoneService").coverAndWait(live)
		for _, p in live do
			p:SetAttribute(MatchLayer.VIEW_KART_ATTR, 0)
			p:SetAttribute(MatchLayer.VIEW_ATTR, "")
		end
	end

	local function lockMyKarts(locked: boolean)
		local folder = MatchScene.kartsFolder(id) -- this match's own scene Karts folder
		if not folder then
			return
		end
		for _, kart in folder:GetChildren() do
			if kart:IsA("Model") then
				KartService:SetLockedForRound(kart, locked)
			end
		end
		-- NOBODY RACES PARKED. Every spawn path stamps Parked=true, and the GO sweep above only
		-- reaches karts that exist at that instant -- a kart (re)entering the folder mid-race (a
		-- respawn, a retry racing the GO beat) stayed locked forever and every cast refused
		-- "parked" for the rest of the race. One watcher for the whole match's life mops that up.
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

	-- StreamingEnabled streams around each player's character; during Selection the character is still
	-- in the lobby, so this match's arena (parked at a far slot offset) never reaches the client and the
	-- selection camera would frame empty space.
	--
	-- ADDS a focus rather than assigning ReplicationFocus. That property is a single slot, so pointing
	-- it at the arena moved the streaming centre 100k studs off a character who was still standing in
	-- the lobby -- streaming the ground out from under them mid-vote. Adding keeps both loaded, and
	-- leaves the property itself nil so MatchStreaming's kart focus (which only seeds when it is nil)
	-- still takes effect once the grid spawns.
	local streamFocus: BasePart? = nil
	-- Released against WHO WE GAVE IT TO, never against who is still a member. A player dropped from the
	-- roster between the add and the release -- a rematch decline, an early abort, a teardown that
	-- reassigns them -- would otherwise keep a focus on an arena a hundred thousand studs away for the
	-- rest of their session, splitting their streaming budget with empty space so the lobby only ever
	-- half-fills. Removing a focus a player no longer holds is a no-op, so this stays safe on someone
	-- who has already been moved into the next match.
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
				-- Recorded as held only on success. Recording it either way was a lie the release then acted
				-- on, and a refused Add left the arena reaching that member by luck with nothing said.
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

	-- "Handing streaming back to the character" is a lie for a DRAWN rider: stowMembers destroyed the
	-- body, and their kart is parked 150k studs out, so releasing the grid left them anchored on empty
	-- space -- the track streamed out from under a kart that then fell through the floor for the rest of
	-- the race. Release only once there is something real to hand it to.
	local function hasLiveAnchor(p: Player): boolean
		if p.Character then
			return true
		end
		local focus = p.ReplicationFocus
		return focus ~= nil and not KartPlacement.isParked(focus.Parent)
	end

	-- Hand streaming back to the character, but not on the frame it teleports. Guarded on `part` still
	-- being the live focus so a later setStreamFocus isn't clobbered by an in-flight release.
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
			-- Anyone still holding it keeps the grid for the race. That is a second streaming centre on the
			-- start line rather than a racer in the void; teardown's setStreamFocus(nil) takes it back. It
			-- should be nobody -- say who, because it means MatchStreaming never gave them an anchor.
			if next(focusHeldBy) == nil then
				streamFocus = nil
			else
				for p in focusHeldBy do
					MatchLog.warn(id, "%s kept the grid stream focus: no body and no kart focus to hand it to", p.Name)
				end
			end
		end)
	end

	-- This match's arena checkpoint positions (for the bots' waypoints), ordered Checkpoint1..N.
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

	-- Spawn (or re-spawn) one player's kart at their grid pad, locked for the round. Parked -> peers'
	-- contact resolver ignores it, so the crowded grid never shoves during Selection/Loading/Countdown;
	-- lockMyKarts(false) at GO restores collision. Records the kartId so a live Selection swap re-spawns.
	-- The kart this player races. A tutorial forces the starter (TutorialConfig); everyone else drives
	-- what the garage equipped. Both the spawn and the Selection re-sync below MUST ask the same
	-- question, or "did their pick change?" is true on every poll and the grid respawns forever.
	local function kartIdFor(p: Player): string
		return TutorialConfig.forcedKartFor(p) or DataService:Get(p, "EquippedKart") or FALLBACK_KART
	end

	local function spawnKartFor(p: Player, floor: CFrame, teamTag: string): Model?
		local kartId = kartIdFor(p)
		local model = KartService:SpawnFor(p, kartId, floor)
		if model then
			model:SetAttribute("TeamId", teamTag)
			KartService:SetLockedForRound(model, true)
			-- Lazy require for the same reason the GO block's is: AbilityService pulls in Round.LapService.
			Import("AbilityService").stampLoadout(p, model)
		end
		lastSpawnKart[p.UserId] = kartId
		-- Captured at the grid, not read back at payout: the stake is the kart they actually RACED,
		-- so a post-race unequip can't dodge losing it.
		lastSpawnModelSkin[p.UserId] = KartWager.racedSkin(DataService, p, kartId)
		return model
	end

	-- A gunner whose driver left takes the wheel: same kart spawn the grid uses, at whatever the pair
	-- last held, and unlocked immediately if the race is already running.
	local function promoteGunner(shooter: Player, lostDriverId: number): boolean
		-- This match's pads FIRST. A gunner never drives, so they are never in the road-pose sampler and
		-- their GetLastRoadCFrame is whatever they last drove — a previous arena slot or the training
		-- area, tens of thousands of studs away — and being non-nil it would win over the right answer.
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

	-- One ban per SIDE, ranked only. Built off teamRoster rather than `teams` so a side made only of
	-- bots is a voter too: it is listed there with no user ids, which is what BanVote reads as the AI's.
	-- workspace Kart_BanVote forces the vote into an ordinary match, which is the only way to walk it
	-- in Studio: a ranked race needs a queue, and the ban is the half of it with a screen.
	if RankConfig.Ban.Enabled
		and (RankConfig.isRanked(modeId) or workspace:GetAttribute("Kart_BanVote") == true) then
		local sides: { [number]: { number } } = {}
		for ti in teamRoster do
			sides[ti] = table.clone(teamRoster[ti])
		end
		ban = BanVote.new(id, sides)
	end

	-- Take the banned abilities off every member's rack. Runs before the grid spawns, so the loadout
	-- stamped onto a kart is already the legal one.
	local function applyBans(banned: { string })
		local AbilityService = Import("AbilityService")
		for _, p in members() do
			AbilityService.setBans(p, banned)
		end
		BotDriver.setBans(id, banned)
	end

	-- Put a player back in the lobby and take them OFF the roster, mid-match. A racer the grid could
	-- not seat is not a racer: leaving them listed kept the layer attributes on them (invisible to the
	-- lobby, HUD stuck in match mode) and still handed them a results row, so a player who never reached
	-- the track was shown DEFEAT for a race they sat out in the lobby.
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

		-- Hide the green start-pad markers — with karts now sitting on the grid through Selection they'd
		-- otherwise show under every kart. They're spawn anchors only (excluded from Track collision), so
		-- invisibility is purely cosmetic; the arena instance is destroyed at teardown, no restore needed.
		for _, pad in pads do
			if pad:IsA("BasePart") then
				pad.Transparency = 1
			end
		end

		-- Face every kart DOWN THE TRACK, not however the spawn pad happens to be rotated — pad authoring
		-- is inconsistent and kart forward is local -X (MathUtil.forwardFromYaw), so a raw pad.CFrame
		-- leaves karts sideways. Shared resolver (RoadNodes tangent → Checkpoint1 → LapDetection → pad)
		-- keeps the grid parallel, matches the grid camera, and survives maps with no checkpoints.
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
		-- The grid is drawn, not inherited. Everything upstream hands the party over in a fixed order
		-- (pad 1..N on a queue station, join order in the Play menu), so without this the third pad is
		-- always the third car off the line. Teams still start contiguous -- only WHICH team gets the
		-- front row, and who leads it, is random.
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
		-- between the two. Mounting snaps the character ~100k studs in a single frame, and a client that
		-- hasn't streamed the arena yet lands on no floor and falls — the void spawn. returnToLobby
		-- already prefetches on the way OUT for exactly this reason; the inbound jump had no equivalent.
		local assigned: { { player: Player, floor: CFrame, teamTag: string } } = {}
		local unseated: { { player: Player, why: string } } = {}
		for i, p in ordered do
			local pad = pads[i]
			if not pad then
				-- More racers than the map has pads. Collected here rather than evicted mid-loop: `ordered`
				-- is what this loop walks, and evictToLobby rewrites the roster it was built from.
				table.insert(unseated, { player = p, why = string.format("no pad (%d players, %d pads)", #ordered, #pads) })
				continue
			end
			local floor = floorCFrameFor(pad)
			local teamTag = teamTagFor(p.UserId)
			spawnFloors[p.UserId] = floor
			spawnTeamTag[p.UserId] = teamTag
			table.insert(assigned, { player = p, floor = floor, teamTag = teamTag })
		end

		-- A gunner is welded onto their driver's kart the same frame it spawns, which is the same
		-- 100k-stud jump — so they are streamed in with the grid even though they never own a pad.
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
		-- Everyone the grid could not seat goes home NOW, before the roster is read again. A failed spawn
		-- keeps its spawnFloors pad so the bot fill below still starts past it; a padless player never
		-- had one to keep.
		for _, u in unseated do
			evictToLobby(u.player, u.why)
		end
		MatchLog.event(id, "grid spawned: %d/%d placed @ %s", placed, #ordered, tostring(pads[1] and pads[1].Position))
		-- Fill the rest of the grid with AI racers, held on the line until the countdown's GO. The
		-- checkpoints only set the grid facing + fall plane — bots STEER off the map's road path, not by them.
		-- Bots start after every pad a PLAYER claimed, not after the ones that spawned successfully: a
		-- failed kart still owns its pad (spawnFloors holds it for the mid-race respawn), so counting
		-- successes here would drop a bot on top of a player who is about to be recovered onto it.
		if fillBots > 0 then
			-- Bots get their side tag through the SAME collapse the players do (teamTagFor): an
			-- all-singleton match is FFA, and a bot carrying a raw "T2" into one is a side nobody else
			-- is on. That is what a 1v1 against AI looked like — the player's kart said FFA, the bot's
			-- said T2, so the mini leaderboard drew the Team board with one team in it, the bot's.
			-- botTeamIndex above keeps the real indices; scoring and the podium are unaffected.
			local botTags = if isFFA then table.create(#(botTeamIds or {}), "FFA") else botTeamIds
			BotDriver.spawnOnPads(id, pads, #assigned + 1, fillBots, true, checkpointPositions(), botTags,
				RoadPath.read(mapHandle.gameLogic()), modeId)
			-- The bots exist now, so their owner ids can join the sides reserved above. Everything that
			-- scores a team (lap credit, the winning side, the podium) is keyed by userId and reads them
			-- from here.
			for i, bd in BotDriver.roster(id) do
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
		gridSpawned = true
		for _, p in members() do
			Analytics.funnel(p, "Match", "GridSpawned")
		end
	end

	-- During Selection the grid is already populated; if a player swaps kart in the picker, re-spawn
	-- their kart (still locked) so the grid always shows their real choice before the race starts.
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

	-- Put a racer back in a kart after a mid-race death (last on-road pose, else start pad), so
	-- they keep racing instead of being stranded / pulled to the lobby. MatchId is still set on
	-- the player, so the new kart re-inherits the layer.
	local function respawnRacer(player: Player, character: Model)
		if not character:FindFirstChild("HumanoidRootPart") then
			character:WaitForChild("HumanoidRootPart", 5)
		end
		if player.Parent ~= Players or player.Character ~= character then
			return
		end
		-- Dying is a reposition, so it is charged to the same clock as Unstuck: a player who just used
		-- one waits out the remainder here rather than laundering a fresh one through their own
		-- Humanoid (client-writable for your own character -- docs/anticheat.md). Serve the wait
		-- instead of refusing, or a legitimate death strands them mid-race.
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
			Import("AbilityService").stampLoadout(player, model) -- fresh model: re-publish the spectator mirror
		end
	end

	local function despawnAll()
		forEachPlayer(players, "despawn", function(p)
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
		if self.phase ~= Enums.Phase.PostRace then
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

	-- Team match: the side with the most lap credit wins, NOT the side the fastest single racer is on.
	-- Equal credit tie-breaks on the team's best finishing position. No credit anywhere = no winner.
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
		return if bestScore > 0 then bestId else nil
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

	local function payout(results: { any }, forcedTeam: number?)
		local winnerTeam = forcedTeam
		if winnerTeam == nil then
			winnerTeam = if isFFA then (results[1] and teamOf[results[1].userId]) else scoredWinnerTeam(results)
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
			local p = Players:GetPlayerByUserId(entry.userId)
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
				-- A parked offer is worth nothing once the live streak has caught it back up on its own.
				if (tonumber(DataService:Get(p, "WinStreak")) or 0) >= (tonumber(DataService:Get(p, "LostStreak")) or 0) then
					DataService:Set(p, "LostStreak", 0)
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
			local tier = if vip then "vip" else "std"
			-- ANTI-FARM GATE. A racer who never completed a lap is paid nothing for the match however it
			-- ended — a bot parked on the grid takes a share of a team win by doing nothing, and that is
			-- the entire reason to write one. Volts already earned DURING the race are untouched: each of
			-- those required the thing it paid for.
			local raced = (entry.lap or 0) >= minLaps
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
			end
			Analytics.custom(p, "RaceFinished", 1, { self.mapName, entry.kartId, tostring(won) })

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
				local kl = KartProgress.accrue(DataService, p, kartId, won, budget)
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
		say("Not enough racers left. The match has been called off.")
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
			if self.kartUnlockWatch then
				self.kartUnlockWatch:Disconnect()
				self.kartUnlockWatch = nil
			end
			-- EVERY step is protected. Teardown is what gives the players back — their body unpinned,
			-- their MatchId cleared, their podium ability lock dropped — and a throw in any one line
			-- used to skip every line after it, which is how a party ended up anchored in mid-air,
			-- still "in" a dead match, refused every cast as race-over.
			local function step(what: string, fn: () -> ())
				local ok, err = pcall(fn)
				if not ok then
					MatchLog.warn(id, "teardown step %s failed: %s", what, tostring(err))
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
					if p.Parent == Players and stillOurs(p) and not LobbySpawnService.isHome(p) then
						MatchLog.warn(id, "%s never made it back to the lobby", p.Name)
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
			MatchLog.event(id, "ended")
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
				if teamOf[p.UserId] == nil or self.phase == Enums.Phase.PostRace then
					return
				end
				say(`{p.DisplayName} left the match.`)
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
				MatchLog.warn(id, "vote SKIPPED — the ballot had one candidate (%s)", winner)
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

			-- SELECTION: clients open the ability loadout pick; equips persist live via the existing
			-- AbilityEquipRequest remote, so spawnGrid just reads EquippedKart. ReplicationFocus streams
			-- the far arena to the still-in-lobby clients for the camera. End early once every human
			-- member has locked in (SelectionReady) so nobody sits on "waiting for players".
			if RoundConfig.SelectionTime and RoundConfig.SelectionTime > 0 then
				setStreamFocus(gridFocus)
				-- Duo runs its role pick at the HEAD of Selection (the grid can't be built before we know
				-- who drives), so the phase clock covers both steps and the ability picker opens after.
				-- Ranked spends the head of Selection on the ban vote for the same reason duo spends it on
				-- the seat pick: the picker below must open on a roster that is already decided.
				local banTime = if ban then RankConfig.Ban.Time else 0
				local selectionTime = RoundConfig.SelectionTime + (if duo then DuoConfig.RoleTime else 0) + banTime
				phase(Enums.Phase.Selection, selectionTime,
					{ mapName = winner, cameraCFrame = gridCamera, gridPos = gridPos, duo = duo ~= nil, ban = ban ~= nil })
				-- After the packet: the client claims its camera off this phase, and the body goes once
				-- something else is driving the view. A match with no Selection window never gets here and
				-- keeps its bodies until spawnKart stows them, which is where this used to live.
				if ban then
					applyBans(ban.run(banTime, RoundConfig.SelectionTime))
				end
				if duo then
					duo.pickRoles(DuoConfig.RoleTime, RoundConfig.SelectionTime)
				end
				-- IMMEDIATELY BEFORE THE GRID, not before the ban/role vote. The body is a player's streaming
				-- anchor until their kart becomes one, so taking it away any earlier leaves them with neither
				-- for the whole of that vote -- 12s of holding on nothing but Match's grid focus. Both votes
				-- run after the phase packet either way, which is the claim stowing had to wait for.
				stowMembers()
				-- Populate the grid NOW so players watch their karts (locked, collision-off) while they pick.
				spawnGrid()
				if duo then
					duo.mountAll()
				end
				-- Drivers are on the grid, so let streaming follow the character (not the far grid anchor).
				releaseStreamFocusSoon(gridFocus)

				local ready: { [number]: boolean } = {}
				local readyConn = Network.OnServerEvent("SelectionReady"):Connect(function(p)
					if teamOf[p.UserId] ~= nil and not ready[p.UserId] then
						ready[p.UserId] = true
						-- Custom, not a step: selection times out on its own, so plenty of players race
						-- without ever locking in and would be credited with it by the grid steps.
						Analytics.custom(p, "MatchLoadoutLocked")
					end
				end)
				local deadline = os.clock() + RoundConfig.SelectionTime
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
			end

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
			local marshalNodes, marshalCleanup = mapHandle.acquireFlagMarshal(id)
			if marshalNodes and marshalCleanup then
				-- The copy is PersistentPerPlayer, so it reaches nobody until it is pinned. Hand it to
				-- MatchStreaming rather than pinning members here: spectators are on this layer too.
				local MatchStreaming = Import("MatchStreaming")
				local rig = marshalNodes.rig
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

			local marshal = FlagMarshal.begin(marshalNodes)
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
			local mapCfg = MapConfig.Get(winner)
			-- MODE first: the clock is a property of the match being played (a 5v5 needs longer than a
			-- 1v1), and only a map with its own explicit override outranks the global default under it.
			local mode = if modeId then MatchModes.byId(modeId) else nil
			local raceDuration = (mode and mode.duration) or (mapCfg and mapCfg.RaceDuration) or RoundConfig.RaceDuration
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
			lap = LapTracker.new(winner, mapHandle.gameLogic(), mapHandle.getLapDetection(), racers, send, botRacers)
			-- Pace the AI field off the same standings the scoreboard shows (BotGovernor): bots ease
			-- off when they pull away and press when they drop back, so the race stays a race. The
			-- mode's profile decides how tight that leash is — beginners is the tightest.
			if fillBots > 0 then
				lap.onStandings(function(standings)
					BotDriver.pace(id, standings)
				end)
			end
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
			for _, racer in racers do
				RaceVolts.beginRace(racer.UserId, modeId)
			end
			lap.start()

			-- Recover mid-race deaths into a kart on the track (see respawnRacer).
			local racing = true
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

			local devEnded = false
			local raceStart = os.clock()
			local deadline = raceStart + raceDuration
			-- The finale: the last stretch of the clock lays Volts down the road ahead of the field, so
			-- the closing lap is worth driving from anywhere in the order. It runs on through sudden
			-- death and is swept when the racing stops.
			local finaleAt = deadline - VoltDropConfig.Finale.Seconds
			local finale: any = nil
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
					if walkoverTeam then
						say("Every other side left the race. The win goes to whoever stayed.")
					end
					break
				end
				if sprintWinnerId then
					MatchLog.event(id, "SPRINT: %d crossed the line after %.1fs - race over",
						sprintWinnerId, os.clock() - raceStart)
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

			-- SUDDEN DEATH: the buzzer on a level score isn't a result, it's a tie broken by a progress
			-- scalar nobody can see. Race on instead — the first contender to complete another lap takes
			-- it (their SIDE takes it, in a team mode); if nobody does inside the window, the normal
			-- ranking stands. What "level" means is per-mode — see overtimeContenders.
			local overtimeWinnerId: number? = nil
			local contenders = if devEnded or sprintWinnerId
				then nil
				else overtimeContenders(lap.results(), isFFA, teamOf, lapCredit)
			if contenders and #members() > 0 then
				local isContender: { [number]: boolean } = {}
				for _, userId in contenders do
					isContender[userId] = true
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
					if isFFA then "racers" else "sides", #contenders, RoundConfig.OvertimeDuration)
				sendViewers("RaceOvertime", { duration = RoundConfig.OvertimeDuration, contenders = contenders })
				if finale then
					finale.overtime()
				end
				local otScene = sceneFolder()
				if otScene then
					otScene:SetAttribute("Overtime", true)
					otScene:SetAttribute("RaceEndsAt", workspace:GetServerTimeNow() + RoundConfig.OvertimeDuration)
				end
				-- A mode that concedes sudden death (the tutorial) is fed how far through the window the
				-- race is, and eases off across the run to the line rather than at the banner — see
				-- BotDriver.concede. Every other mode's profile carries no band and this does nothing.
				-- Only when a HUMAN is in the tie: an all-bot sudden death has nobody to concede to, and a
				-- field easing off to decide it between themselves is just a slow lap to watch.
				local humanContender = false
				for _, userId in contenders do
					if userId > 0 then
						humanContender = true
						break
					end
				end
				local otStart = os.clock()
				local otDeadline = otStart + RoundConfig.OvertimeDuration
				while os.clock() < otDeadline and overtimeWinnerId == nil do
					if humanContender then
						BotDriver.concede(id, (os.clock() - otStart) / RoundConfig.OvertimeDuration)
					end
					task.wait(0.1)
					if abandonedForReal() then
						walkoverTeam = walkoverTeam or lastSideStanding()
						break -- sudden death with one racer left is decided already
					end
				end
				BotDriver.concede(id, nil)
				MatchLog.event(id, "overtime over: winner %s", tostring(overtimeWinnerId))
			end

			racing = false
			BotDriver.stopCasting(id) -- race over: bots stop firing abilities (they still pose for the podium)
			lockAbilities(true) -- no cast may land between here and the podium
			lap.stop()
			if finale then
				finale.stop()
			end

			if dev.abort then
				return -- /endmatch: straight to teardown, no payout and no win screen
			end

			local results = lap.results()
			if duo then
				duo.mirrorResults(results) -- a pair is paid as a pair
			end
			-- The finishing lap is the win -- a sprint run or a sudden-death lap -- even if the racer it
			-- beat is fractionally further along by the time the tracker stops. /endrace promotes alike.
			local promoteId = sprintWinnerId or overtimeWinnerId or dev.winnerId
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
			payout(results, walkoverTeam or (if promoteId then teamOf[promoteId] else nil))
			announceResult(results)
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
