--@title: MatchHost
--[[@description:
	Runs the match on a RESERVED match server: the far side of MatchLaunch's teleport.

	The lobby reserves a server, teleports the party in, and sends the whole plan as TeleportData —
	teams, mode, and the AI fill. This waits for that party to land, hands it to MatchManager (the
	same code that runs an in-lobby match; there is nothing special about a match server except that
	it hosts exactly one), and sends everyone home when it's over.

	This is what MatchmakingConfig's header used to say had to be "restored". It doesn't: the deleted
	Services/Round/MatchPlace was a whole round LOOP, and none of that is needed — MatchManager and
	Match are not MatchOnly, so they already load and run here, and a reserved server already loads the
	full stack (the MatchOnly gate only REMOVES modules on a lobby server).

	Three things it owns that an in-lobby match never needs:
	  • ARRIVAL. A teleport is not instant and not guaranteed. It holds for ArrivalTimeout, starts as
	    soon as everyone expected is here, and races with whoever made it rather than stranding them.
	  • THE TRIP HOME. Nothing else would ever move them off this server. The idle window before it
	    fires is deliberately long enough for a REMATCH to relaunch here (MatchLaunch.destination
	    returns Lobby on a match server precisely so it can).
	  • STRAGGLERS. Anyone who lands after the match is under way is on the wrong server; they go home.

	MatchOnly: on the lobby place this module is loaded but never started. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportService = game:GetService("TeleportService")
local RunService = game:GetService("RunService")

local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)
local MatchModes = require(ReplicatedStorage.Config.MatchModes)
local BotFill = require(script.Parent.BotFill)
local TutorialConfig = require(ReplicatedStorage.Config.TutorialConfig)
local Log = require(ReplicatedStorage.Scripts.Log)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchService = Import("MatchService")
local MatchManager = Import("MatchManager")
local MatchLog = Import("MatchLog")
local Analytics = Import("Analytics")

local MatchHost = {}

local POLL = 0.5
-- Teleports fail. Each retry is a fresh TeleportAsync for whoever is still here; past this they are
-- left on a live server rather than kicked, and the warning is the only trace either way.
local RETURN_RETRIES = 3
local RETURN_RETRY_GAP = 4
-- How long a finished TUTORIAL server waits before sending its player back to the lobby: nothing. It
-- has no rematch to hold the server open for and nothing else to offer, so the only delay left is the
-- poll below. The match has already ENDED by the time this is read — PostRace, the win screen and the
-- teardown all ran inside `live > 0` — so this cuts dead time, never the end of the race.
local TUTORIAL_IDLE_RETURN = 0

local started = false -- the match has been handed to MatchManager; late arrivals go home from here
local returning: { [number]: boolean } = {}

-- The launching server said where home is (MatchLaunch's teleportData). Preferred over the config
-- answer because HomePlaceId() falls back to `game.PlaceId`, and on the TUTORIAL place that is the
-- tutorial place: a finished first race went to a public tutorial instance, where matchmaking refuses
-- to run (IsTutorialPlace) and nothing would ever move them on again.
local function homePlaceId(): number
	local sent = MatchService:GetTeleportPlan().homePlaceId
	if type(sent) == "number" and sent > 0 then
		return sent
	end
	local configured = MatchmakingConfig.HomePlaceId()
	if configured == game.PlaceId and MatchmakingConfig.IsTutorialPlace() then
		warn("[MatchHost] no home place in the teleport plan and this IS the tutorial place — set"
			.. " MatchmakingConfig.LobbyPlaceId, or the party goes back to another tutorial server")
	end
	return configured
end

-- Send `players` back to the lobby place. Retries, because a failed teleport leaves them on a server
-- with nothing to do and no way off it.
--
-- No reserve code, so home is a PUBLIC server of the launching place — which is what the first race's
-- PLAY AGAIN and Leave both want. `data` rides in the TeleportData for the hub to read back off
-- GetJoinData (the tutorial's autoQueue mode); nil sends them home with nothing to say.
function MatchHost.sendHome(players: { Player }, data: { [string]: any }?)
	local pending: { Player } = {}
	for _, p in players do
		if p.Parent == Players and not returning[p.UserId] then
			returning[p.UserId] = true
			table.insert(pending, p)
		end
	end
	if #pending == 0 then
		return
	end
	local opts: TeleportOptions? = nil
	if data then
		local built = Instance.new("TeleportOptions")
		built:SetTeleportData(data)
		opts = built
	end
	task.spawn(function()
		for attempt = 1, RETURN_RETRIES do
			local alive: { Player } = {}
			for _, p in pending do
				if p.Parent == Players then
					table.insert(alive, p)
				end
			end
			if #alive == 0 then
				return
			end
			for _, p in alive do
				Analytics.markTeleport(p) -- going home is not leaving; see Analytics.markTeleport
			end
			-- Same cover as the trip out (TeleportScreen reads this): the way home is a teleport too,
			-- and without it the last thing a first race does is drop the player onto an emptying match
			-- server for a few seconds before the screen changes under them.
			Import("MatchLaunch").markPending(alive, true)
			if RunService:IsStudio() then
				-- Studio cannot teleport anywhere. Under Kart_ForceMatchServer this path IS reached, and
				-- three failed attempts per player would bury the thing being tested in warnings.
				Log.printf("[MatchHost] (Studio) would send %d player(s) home to place %d", #alive, homePlaceId())
				return
			end
			local ok, err = pcall(function()
				TeleportService:TeleportAsync(homePlaceId(), alive, opts)
			end)
			if ok then
				return
			end
			warn(string.format("[MatchHost] return teleport attempt %d/%d failed for %d player(s): %s",
				attempt, RETURN_RETRIES, #alive, tostring(err)))
			task.wait(RETURN_RETRY_GAP)
		end
		for _, p in pending do
			returning[p.UserId] = nil -- let a later sweep try again rather than never trying
			Analytics.clearTeleport(p) -- every attempt failed; they're stuck here, so a quit is a quit
		end
		-- Nobody is travelling any more, so nothing may still be holding a screen over it.
		Import("MatchLaunch").markPending(pending, false)
	end)
end

-- Everyone here who the lobby said to expect. Returns the party and whether the roster is complete,
-- so the caller can start early the moment the last one lands.
local function arrivals(roster: { number }?): ({ Player }, boolean)
	if not roster or #roster == 0 then
		return Players:GetPlayers(), false -- no roster sent: whoever is here IS the party
	end
	local here: { Player } = {}
	for _, uid in roster do
		local p = Players:GetPlayerByUserId(uid)
		if p and p.Parent == Players then
			table.insert(here, p)
		end
	end
	return here, #here == #roster
end

local function runHostedMatch()
	-- RE-READ EVERY POLL, never snapshotted. This runs from Start, which is server boot — BEFORE anyone
	-- has arrived, so at that instant the plan is empty: MatchService fills it from the first arrival's
	-- join data. Reading it once up here meant `plan` was all nils forever, and every symptom followed
	-- from that one line: no roster (so the arrival wait always ran the full ArrivalTimeout and logged
	-- "1 of 1" from the fallback), no bots, no teams, no map pin — a solo grid in front of a random
	-- ballot that then called itself off. The far side had the whole plan the entire time; this just
	-- never looked at it again.
	local plan = MatchService:GetTeleportPlan()
	-- STUDIO PRETENCE (Kart_ForceMatchServer / `/matchserver`). MatchHost only starts in Studio when
	-- that flag is set, so this IS the flag: nobody was teleported here, no plan is coming, and there is
	-- nothing to hold the grid for.
	local pretend = RunService:IsStudio()
	local deadline = os.clock() + (if pretend then 0 else MatchmakingConfig.ArrivalTimeout)
	local party, complete = arrivals(plan.roster)
	while not complete and os.clock() < deadline do
		task.wait(POLL)
		plan = MatchService:GetTeleportPlan()
		party, complete = arrivals(plan.roster)
	end
	plan = MatchService:GetTeleportPlan()
	if #party == 0 then
		-- Nobody made it. Nothing to host and nobody to tell; the empty server closes itself.
		warn("[MatchHost] no player from the expected roster arrived — this server has nothing to run")
		return
	end
	if not complete and not pretend then
		warn(string.format("[MatchHost] starting with %d of %d expected — the rest never arrived",
			#party, plan.roster and #plan.roster or #party))
	end

	-- A TUTORIAL REBUILDS ITS OWN GRID. The plan is the primary source, but a first race's shape is a
	-- config constant that BOTH places already ship — so when the payload arrives short, the answer is
	-- known here rather than lost. Seen live: `bots=nil teams=0` while mode, map and tutorial all came
	-- through, which left one kart on the grid with nothing to race and the round calling itself off
	-- before the player saw anything.
	--
	-- Only for a tutorial, and only for what is actually missing: an ordinary match has no config to
	-- fall back on and must keep racing exactly the shape that was queued, short-handed or not.
	local bots, botTeamIds = plan.bots, plan.botTeamIds
	local mapName, mapBallot = plan.mapName, plan.mapBallot
	local teams, modeId, teamSize = plan.teams, plan.modeId, plan.teamSize

	-- The plan the lobby WOULD have sent, built here because there is no lobby: without it this asks
	-- MatchManager for a match with no mode and gets refused, which tests nothing. Everything after this
	-- point — Begin, the idle window, the trip home — is the real hosted path, which is the point of the
	-- flag. Mode comes off Workspace.Kart_ForceMatchMode; the empty seats are dressed by the same bot
	-- fill a short-handed queue uses.
	if pretend and not modeId then
		local wanted = workspace:GetAttribute("Kart_ForceMatchMode")
		local mode = MatchModes.byId(if type(wanted) == "string" then wanted else "2v2")
		if not mode then
			warn(string.format("[MatchHost] Kart_ForceMatchMode %q is not a mode — nothing to host", tostring(wanted)))
			return
		end
		modeId = mode.id
		teams = { {} }
		for _, p in party do
			table.insert(teams[1], p.UserId)
		end
		local shape = BotFill.shape({ #party }, mode.teamCount, mode.teamSize)
		teamSize = if shape then shape.teamSize else mode.teamSize
		botTeamIds = if shape
			then BotFill.teamIds(shape, function(i)
				return if teams[i] then #teams[i] else 0
			end)
			else {}
		bots = #(botTeamIds :: { string })
		Log.printf("[MatchHost] (Studio) pretending to be a match server: hosting %s with %d human(s)"
			.. " + %d bot(s). Set Workspace.Kart_ForceMatchMode to change the mode.",
			modeId, #party, bots)
	end
	if plan.tutorial then
		if (bots or 0) == 0 and #TutorialConfig.BotTeamIds > 0 then
			bots, botTeamIds = #TutorialConfig.BotTeamIds, TutorialConfig.BotTeamIds
			warn(string.format("[MatchHost] tutorial arrived with no AI fill — rebuilding %d bot(s) from"
				.. " TutorialConfig. The launching place is sending an incomplete plan.", bots))
		end
		if not mapName then
			mapName, mapBallot = TutorialConfig.MapName, TutorialConfig.MapBallot
			warn("[MatchHost] tutorial arrived with no map — pinning TutorialConfig.MapName so a first"
				.. " race doesn't open on a vote screen")
		end
	elseif (bots or 0) == 0 and #party < 2 and not pretend then
		-- Nothing to rebuild from, so all this can do is name it: a solo grid with no fill races nobody
		-- and is called off a moment later, which reads as the match being broken rather than as the
		-- party having arrived with an empty plan.
		warn(string.format("[MatchHost] hosting %d player(s) with NO bots — the plan carried no AI fill", #party))
	end

	Log.printf("[MatchHost] hosting: mode=%s party=%d teams=%d bots=%s map=%s ballot=%d tutorial=%s",
		tostring(modeId), #party, #(teams or {}), tostring(bots), tostring(mapName),
		#(mapBallot or {}), tostring(plan.tutorial))

	local id = MatchManager:Begin({
		players = party,
		teams = teams,
		modeId = modeId,
		teamSize = teamSize,
		bots = bots,
		botTeamIds = botTeamIds,
		-- Carried through, or the pinned map is dropped on arrival and the hosted match builds its own
		-- random ballot — which is a map vote in front of a first race that is configured not to have one.
		mapName = mapName,
		mapBallot = mapBallot,
	})
	started = true
	if not id then
		-- No map, or Begin refused. There is no second thing for this server to do, so don't strand
		-- them watching an empty lobby: straight home.
		warn("[MatchHost] MatchManager refused the hosted match — sending the party home")
		MatchHost.sendHome(party)
		return
	end
	MatchLog.event(id, "hosted on reserved server %s: %d player(s), %d bot(s)",
		game.JobId, #party, plan.bots or 0)

	-- The match owns the players from here. Once nothing is running (including a rematch, which
	-- relaunches on this same server), send everyone home.
	--
	-- A TUTORIAL GOES HOME AT ONCE. The long idle window exists for ONE thing: giving a party the room
	-- to accept a rematch on this server rather than bouncing out and back. A first race has no rematch
	-- to wait for — the win screen doesn't even offer it — so every second of that window is a
	-- first-timer sitting on a finished track wondering what happens next. The win screen has already
	-- played out by then; this is the wait AFTER it.
	local idleWindow = if plan.tutorial then TUTORIAL_IDLE_RETURN else MatchmakingConfig.IdleReturnSeconds
	local idleSince: number? = nil
	while true do
		task.wait(POLL)
		local live = #MatchManager:GetActiveSnapshot()
		if live > 0 then
			idleSince = nil
		else
			idleSince = idleSince or os.clock()
			if os.clock() - (idleSince :: number) >= idleWindow then
				-- THE FIRST RACE IS FINISHED, and this is the last moment anyone can say so: the profile
				-- has to be stamped BEFORE the teleport, because the coach that normally notices (its
				-- 0.5s poll watching the match layer clear) loses that race against an instant return —
				-- and a player who raced but is never marked Completed is offered the tutorial again on
				-- their next join. Idempotent, so the coach reaching it first costs nothing.
				if plan.tutorial then
					local Tutorial = Import("TutorialService")
					for _, p in Players:GetPlayers() do
						pcall(Tutorial.complete, p)
					end
				end
				MatchHost.sendHome(Players:GetPlayers())
				idleSince = nil
			end
		end
	end
end

function MatchHost:Init() end

function MatchHost:Start()
	-- Belt and braces: the MatchOnly attribute already keeps this off a lobby server, and this is the
	-- same question asked the same way.
	if not MatchService:ShouldRunRaceLoop() then
		return
	end

	-- A player who lands after the grid is built is on the wrong server — a teleport that resolved
	-- late, or someone who followed a friend into a reserved instance. There is no lobby here for
	-- them to wait in.
	Players.PlayerAdded:Connect(function(player)
		if started then
			task.wait(1) -- let their TeleportData ingest first, in case they are a legitimate late arrival
			if started and not MatchManager:MatchOf(player) then
				MatchHost.sendHome({ player })
			end
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		returning[player.UserId] = nil
	end)

	-- TELEPORTASYNC RETURNING CLEANLY IS NOT AN ARRIVAL. A trip that fails after the call comes back
	-- here, asynchronously, instead of as an error — and `returning` is already stamped by then, so the
	-- idle sweep skips that player for ever and they are left on a finished match server with nothing
	-- to do and nothing that will ever move them. Un-stamping is what lets the next sweep try again.
	TeleportService.TeleportInitFailed:Connect(function(player: Player, result, message)
		returning[player.UserId] = nil
		Import("MatchLaunch").markPending({ player }, false)
		warn(string.format("[MatchHost] return teleport failed for %s (%s): %s — the idle sweep retries",
			player.Name, tostring(result), tostring(message)))
	end)

	task.spawn(function()
		local ok, err = pcall(runHostedMatch)
		if not ok then
			warn("[MatchHost] host loop failed: " .. tostring(err))
			MatchHost.sendHome(Players:GetPlayers())
		end
	end)
end

return MatchHost
