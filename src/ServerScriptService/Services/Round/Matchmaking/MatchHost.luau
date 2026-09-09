--@title: MatchHost
--[[@description:
	Runs the match on a RESERVED match server: the far side of MatchLaunch's teleport.

	The lobby reserves a server, teleports the party in, and sends the whole plan as TeleportData —
	teams, mode, and the AI fill. This waits for that party to land, hands it to MatchManager (the
	same code that runs an in-lobby match; there is nothing special about a match server except that
	it hosts exactly one). Afterwards the party keeps the server as its own lobby.

	This is what MatchmakingConfig's header used to say had to be "restored". It doesn't: the deleted
	Services/Round/MatchPlace was a whole round LOOP, and none of that is needed — MatchManager and
	Match are not MatchOnly, so they already load and run here, and a reserved server already loads the
	full stack (the MatchOnly gate only REMOVES modules on a lobby server).

	Three things it owns that an in-lobby match never needs:
	  • ARRIVAL. A teleport is not instant and not guaranteed. It holds for ArrivalTimeout, starts as
	    soon as everyone expected is here, and races with whoever made it rather than stranding them.
	  • THE HANDOVER. A finished match used to teleport everyone home — a public instance of this place
	    picked per player, which splits up the party the cross-server queue gathered out of several
	    lobbies. They keep this server instead, and there is nothing to switch on for it: the pads, the
	    queues and training have been running here since boot, refusing only until the grid was built
	    (MatchService:HostedMatchDone). The idle window before the handover is long enough for a REMATCH
	    to relaunch here (MatchLaunch.destination returns Lobby on a match server) — but only when one is
	    coming, which RematchService.pending() answers. Only a tutorial, or a host that never got a match
	    to run, still sends anyone home.
	  • STRAGGLERS. Anyone who lands while the hosted match is running is on the wrong server and goes
	    home. Once it is over this is a lobby, and a joiner is just a joiner.

	MatchOnly: on the lobby place this module is loaded but never started. ]]

local Players = game:GetService("Players")
local StarterPlayer = game:GetService("StarterPlayer")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportService = game:GetService("TeleportService")

local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)
local DriverSeat = require(ReplicatedStorage.Scripts.Kart.Util.DriverSeat)
local MatchModes = require(ReplicatedStorage.Config.MatchModes)
local BotFill = require(script.Parent.BotFill)
local TutorialConfig = require(ReplicatedStorage.Config.TutorialConfig)
local Log = require(ReplicatedStorage.Scripts.Log)
local Import = require(script:FindFirstAncestor("Services").Import)
local TeleportGuard = require(script:FindFirstAncestor("Services").Core.TeleportGuard)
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
-- And how long it waits when the match that just ended has NO rematch coming: the vote was taken
-- on the win screen and RematchService.close settled it before this loop ever sees an idle
-- server, so the full IdleReturnSeconds would be a party staring at a finished track waiting on
-- a decision already made. Not zero: the snapshot empties a beat before a relaunch registers.
local NO_REMATCH_IDLE_RETURN = 3

local hostedTutorial = false -- a first race is the one hosted match whose party still goes home after it
local hosting = false -- the hosted match is on a grid: a joiner is a straggler until it ends
local returning: { [number]: boolean } = {}

-- WHAT THE PARTY IS WAITING FOR, in words. The boot screen covers the whole arrival (docs/loading.md)
-- and had nothing to say for it: a ranked party sat under a percentage counting to 100 while this
-- waited on the rest of the roster, and dropped into the reserved server's lobby when the screen's
-- fixed budget ran out. A PLAYER ATTRIBUTE, not a remote: that screen runs from ReplicatedFirst,
-- before ReplicatedStorage has replicated. It is also the heartbeat that keeps the hold up -- silence
-- ends it, not a clock -- so every path out of the host loop must clear it.
local ARRIVAL_ATTR = "MatchArrivalStatus"

-- WALK THROUGH THE ARRIVAL (Studio, dev). The pretence above starts the instant anyone is here, which
-- skips the one stretch a hub can never show: landing to grid, where the party is planted and every
-- lobby service refuses them (MatchService:HostedMatchPending). Set this on Workspace and the wait is
-- real — ArrivalTimeout, or until you clear the attribute. Read live, so it works mid-Play.
local FORCE_ARRIVAL_ATTR = "Kart_ForceMatchArrival"

local function announce(text: string?)
	for _, p in Players:GetPlayers() do
		p:SetAttribute(ARRIVAL_ATTR, text)
	end
end

-- STANDING STILL UNTIL THE MATCH OWNS THEM. A reserved server ships the whole lobby build, training
-- pad included, so an arrival who walks off the spawn during the wait can be standing in the training
-- area when the grid is built -- a racer the round then never gets. Nobody loses anything to it: the
-- boot screen is over their view for the whole window.
local plantConns: { [Player]: RBXScriptConnection } = {}

local function plant(character: Model)
	local hum = character:WaitForChild("Humanoid", 5)
	if hum and hum:IsA("Humanoid") then
		hum.WalkSpeed, hum.JumpPower, hum.JumpHeight = 0, 0, 0
	end
end

local function release(player: Player)
	local conn = plantConns[player]
	if conn then
		conn:Disconnect()
		plantConns[player] = nil
	end
	local char = player.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	-- The mount's zeroes are not ours to write over: it saved the real values and restores them itself.
	if hum and hum:IsA("Humanoid") and not DriverSeat.mountHolds(hum) then
		hum.WalkSpeed = StarterPlayer.CharacterWalkSpeed
		hum.JumpPower = StarterPlayer.CharacterJumpPower
		hum.JumpHeight = StarterPlayer.CharacterJumpHeight
	end
end

-- Idempotent, so the arrival loop calls it every poll and picks up whoever landed since.
local function plantParty(on: boolean)
	for _, p in Players:GetPlayers() do
		if not on then
			release(p)
		else
			if not plantConns[p] then
				plantConns[p] = p.CharacterAdded:Connect(plant)
			end
			if p.Character then
				task.spawn(plant, p.Character)
			end
		end
	end
end

-- Every way out of the host loop runs through here. A screen still holding for news that stopped
-- coming, or a character left at WalkSpeed 0, is worse than whatever went wrong upstream of it.
local function standDown()
	announce(nil)
	plantParty(false)
end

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
	-- The way home is a teleport too, so the party has to be carried over it exactly as it was carried
	-- here — otherwise a group races together and arrives in the hub disbanded.
	local travelling = Import("PartyService").TravelSnapshot(pending)
	if travelling then
		data = if data then table.clone(data) else {}
		data.parties = travelling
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
			if MatchmakingConfig.IsStudioSession() then
				-- Studio cannot teleport anywhere. Under Kart_ForceMatchServer this path IS reached, and
				-- three failed attempts per player would bury the thing being tested in warnings.
				Log.printf("[MatchHost] (Studio) would send %d player(s) home to place %d", #alive, homePlaceId())
				return
			end
			local ok, err = TeleportGuard.send(homePlaceId(), alive, opts, "MatchHost.sendHome (tutorial, or a host with no match to run)")
			if ok then
				return
			end
			warn(string.format("[MatchHost] return teleport attempt %d/%d failed for %d player(s): %s",
				attempt, RETURN_RETRIES, #alive, tostring(err)))
			if TeleportGuard.blocked() then
				break
			end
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

-- ONE PLAYER PRESSING LEAVE on the win screen. Nobody is teleported for it: the lobby they were
-- released into is this server's own, and it becomes a real one the moment the match ends. A TUTORIAL
-- server is the exception -- matchmaking refuses to run on the tutorial place, so there is genuinely
-- nothing here for its leaver.
function MatchHost.leave(player: Player)
	if not hostedTutorial then
		return
	end
	MatchHost.sendHome({ player })
end

-- A PLAYER OBJECT IS NOT A CLIENT THAT CAN ACT. `arrivals` counts the Player, which exists the
-- instant the teleport lands -- their controllers are still loading for seconds after that. Starting
-- on the Player alone opened the map VOTE at a client with nothing running to receive it.
--
-- HubRemotes owns the answer (ClientBootDone, fired by ClientInit) and Match reads the same one
-- before the ballot. One definition of awake, not two. Their boot SCREEN may well still be up: on a
-- match server it holds until this ballot lands, which is what makes the arrival read as one load
-- into the vote rather than a blink through a lobby nobody can use.
local function allBooted(party: { Player }): boolean
	local HubRemotes = Import("HubRemotes")
	for _, p in party do
		if not HubRemotes.clientReady(p) then
			return false
		end
	end
	return true
end

-- Anyone still inside their own dress ceiling (HubRemotes, counted from their join). What ends the
-- boot hold below, instead of what is left of the arrival budget: a player who lands late deserves
-- the same few seconds as one who landed first, and the ceiling is shared with the two holds Match
-- runs after this one so the three cannot add up.
local function anyAwaitingDress(party: { Player }): boolean
	local HubRemotes = Import("HubRemotes")
	for _, p in party do
		if HubRemotes.awaitingDress(p) then
			return true
		end
	end
	return false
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
	local pretend = MatchmakingConfig.IsStudioSession()
	local deadline = os.clock() + MatchmakingConfig.ArrivalTimeout
	local party, complete = arrivals(plan.roster)
	-- The wait, said out loud under the boot screen and counted down so it reads as bounded rather than
	-- hung. The roster is the honest denominator; without one there is nobody named to be waiting for.
	local function reportArrival()
		local expect = if plan.roster and #plan.roster > 0 then #plan.roster else math.max(#party, 1)
		announce(string.format("Waiting for players (%d/%d)\226\128\166 %ds", #party, expect,
			math.max(0, math.ceil(deadline - os.clock()))))
	end
	plantParty(true)
	reportArrival()
	while not complete and os.clock() < deadline do
		task.wait(POLL)
		plan = MatchService:GetTeleportPlan()
		party, complete = arrivals(plan.roster)
		plantParty(true)
		reportArrival()
		-- Studio pretence: this runs at server boot, BEFORE anyone has joined, and no roster is coming
		-- to say who to wait for. Whoever is here is the party, the moment anyone is here at all —
		-- without this the loop sat out the full ArrivalTimeout and then hosted nothing.
		if pretend and #party > 0 and workspace:GetAttribute(FORCE_ARRIVAL_ATTR) ~= true then
			break
		end
	end
	-- ...and then for their CLIENTS, on each player's own ceiling rather than on what is left of the
	-- arrival deadline. A grid nobody can see yet is worth a few seconds; a party that landed at the
	-- end of the arrival budget used to get none of them here and spend them in Match's holds instead,
	-- with the players standing in this server's lobby for the whole of it.
	announce("Getting everyone ready\226\128\166")
	local bootWaitFrom = os.clock()
	while not allBooted(party) and anyAwaitingDress(party) do
		task.wait(POLL)
		party = (arrivals(plan.roster))
	end
	do
		local waiting: { string } = {}
		local HubRemotes = Import("HubRemotes")
		for _, p in party do
			if not HubRemotes.clientReady(p) then
				table.insert(waiting, p.Name)
			end
		end
		if #waiting == 0 then
			-- The wait doing its job is not news; the else-branch below is, and it names the clients
			-- that never reported in.
			Log.printf("[MatchHost] all %d client(s) reported ready after %.1fs — starting",
				#party, os.clock() - bootWaitFrom)
		else
			warn(string.format("[MatchHost] starting after %.1fs with %d of %d client(s) that never"
				.. " reported in (%s) — they get the map vote from the resync or not at all",
				os.clock() - bootWaitFrom, #waiting, #party, table.concat(waiting, ", ")))
		end
	end
	plan = MatchService:GetTeleportPlan()
	-- THE ONLY THING THAT PROVES WE ARE A MATCH SERVER. Every boot-time signal a reserved instance has,
	-- a TEAM TEST server has too -- PrivateServerId set, no owner, IsStudio false, a real JobId and
	-- PlaceVersion -- so IsMatchServer cannot tell them apart and says yes to both. A plan can: the
	-- lobby that reserved us put one in the TeleportData, and nobody was teleported into a Team Test.
	-- Without this the fallback in `arrivals` raced whoever was standing there and then spent the rest
	-- of the session trying to teleport them "home".
	-- PROOF, not inference. ReserveServer handed the lobby the id of the instance it created and the
	-- plan carried it here; `owner == 0` only ever said SOMEBODY reserved this server, which a Team Test
	-- also satisfies. Logged rather than enforced for now -- an older plan carries no serverId at all.
	if plan.serverId then
		local mine = game.PrivateServerId == plan.serverId
		Log.printf("[MatchHost] reserved-server check: plan.serverId=%s ours=%s -> %s",
			tostring(plan.serverId), tostring(game.PrivateServerId),
			if mine then "MATCH (this is the server the lobby reserved)" else "MISMATCH")
	else
		Log.print("[MatchHost] reserved-server check: the plan carried no serverId — cannot prove this"
			.. " instance is the one we reserved")
	end
	if not pretend and not plan.modeId then
		standDown()
		MatchService:HostedMatchDone()
		warn("[MatchHost] no match plan arrived — nobody was teleported here, so this is not a match"
			.. " server (a Team Test looks exactly like one). Hosting nothing.")
		return
	end
	if #party == 0 then
		-- Nobody made it. Nothing to host and nobody to tell; the empty server closes itself.
		standDown()
		MatchService:HostedMatchDone()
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
			standDown()
			MatchService:HostedMatchDone()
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
		-- Nothing to rebuild from, so all this can do is name it. Match warns for the grid itself when
		-- it calls the round off, so this stays a report rather than a second row saying the same thing.
		Log.printf("[MatchHost] hosting %d player(s) with NO bots — the plan carried no AI fill", #party)
	end

	Log.printf("[MatchHost] hosting: mode=%s party=%d teams=%d bots=%s map=%s ballot=%d tutorial=%s",
		tostring(modeId), #party, #(teams or {}), tostring(bots), tostring(mapName),
		#(mapBallot or {}), tostring(plan.tutorial))

	announce("Starting the match\226\128\166")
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
	hostedTutorial = plan.tutorial == true
	-- MatchId is stamped from here, so the ordinary "are you busy" gates can take over from the blanket
	-- refusal the arrival window needed — including for whoever presses Leave on the win screen.
	MatchService:HostedMatchDone()
	-- The match owns them from here: MatchId is stamped, the training pad refuses on it, and the next
	-- thing the boot screen hears is the first phase.
	standDown()
	if not id then
		-- No map, or Begin refused. There is no second thing for this server to do, so don't strand
		-- them watching an empty lobby: straight home.
		warn("[MatchHost] MatchManager refused the hosted match — sending the party home")
		MatchHost.sendHome(party)
		return
	end
	hosting = true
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
	local RematchService = Import("RematchService")
	local function idleWindow(): number
		if plan.tutorial then
			return TUTORIAL_IDLE_RETURN
		end
		return if RematchService.pending() then MatchmakingConfig.IdleReturnSeconds else NO_REMATCH_IDLE_RETURN
	end
	local idleSince: number? = nil
	while true do
		task.wait(POLL)
		local live = #MatchManager:GetActiveSnapshot()
		if live > 0 then
			idleSince = nil
		else
			idleSince = idleSince or os.clock()
			if os.clock() - (idleSince :: number) >= idleWindow() then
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
					MatchHost.sendHome(Players:GetPlayers())
					idleSince = nil
				else
					-- THE PARTY KEEPS THE SERVER. Home is a public instance of this place picked per
					-- player, so the trip back splits up the group the cross-server queue gathered out of
					-- several lobbies. This one is the same lobby build and they are already on it together.
					hosting = false
					Log.print("[MatchHost] match over — the party keeps this server as its lobby")
					return
				end
			end
		end
	end
end

-- Is this server's own match still on? Read by MatchLaunch: a launch relaunches HERE while it is,
-- and travels once the party is only keeping the server as a lobby.
function MatchHost.hosting(): boolean
	return hosting
end

function MatchHost:Init() end

function MatchHost:Start()
	-- Belt and braces: the MatchOnly attribute already keeps this off a lobby server, and this is the
	-- same question asked the same way.
	if not MatchService:ShouldRunRaceLoop() then
		return
	end


	-- A player who lands while the hosted match is running is on the wrong server — a teleport that
	-- resolved late, or someone who followed a friend into a reserved instance — and there is no lobby
	-- here for them to wait in. Once that match is over there is: `hosting` is false and a joiner is
	-- just a joiner.
	Players.PlayerAdded:Connect(function(player)
		if hosting then
			task.wait(1) -- let their TeleportData ingest first, in case they are a legitimate late arrival
			if hosting and not MatchManager:MatchOf(player) then
				MatchHost.sendHome({ player })
			end
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		returning[player.UserId] = nil
		local conn = plantConns[player]
		if conn then
			conn:Disconnect()
			plantConns[player] = nil
		end
	end)

	-- TELEPORTASYNC RETURNING CLEANLY IS NOT AN ARRIVAL. A trip that fails after the call comes back
	-- here, asynchronously, instead of as an error — and `returning` is already stamped by then, so the
	-- idle sweep skips that player for ever and they are left on a finished match server with nothing
	-- to do and nothing that will ever move them. Un-stamping is what lets the next sweep try again.
	TeleportService.TeleportInitFailed:Connect(function(player: Player, result, message)
		if not returning[player.UserId] then
			return -- somebody else's teleport; claiming it as a return sends a false trail
		end
		returning[player.UserId] = nil
		Import("MatchLaunch").markPending({ player }, false)
		warn(string.format("[MatchHost] return teleport failed for %s (%s): %s — the idle sweep retries",
			player.Name, tostring(result), tostring(message)))
	end)

	task.spawn(function()
		local ok, err = pcall(runHostedMatch)
		if not ok then
			standDown()
			hosting = false
			MatchService:HostedMatchDone()
			warn("[MatchHost] host loop failed: " .. tostring(err))
			MatchHost.sendHome(Players:GetPlayers())
		end
	end)
end

return MatchHost
