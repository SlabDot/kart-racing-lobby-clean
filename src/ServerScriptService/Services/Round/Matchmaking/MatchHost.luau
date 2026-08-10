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

local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchService = Import("MatchService")
local MatchManager = Import("MatchManager")
local MatchLog = Import("MatchLog")

local MatchHost = {}

local POLL = 0.5
-- Teleports fail. Each retry is a fresh TeleportAsync for whoever is still here; past this they are
-- left on a live server rather than kicked, and the warning is the only trace either way.
local RETURN_RETRIES = 3
local RETURN_RETRY_GAP = 4

local started = false -- the match has been handed to MatchManager; late arrivals go home from here
local returning: { [number]: boolean } = {}

local function homePlaceId(): number
	return MatchmakingConfig.HomePlaceId()
end

-- Send `players` back to the lobby place. Retries, because a failed teleport leaves them on a server
-- with nothing to do and no way off it.
local function sendHome(players: { Player })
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
			local ok, err = pcall(function()
				TeleportService:TeleportAsync(homePlaceId(), alive)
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
		end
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
	local plan = MatchService:GetTeleportPlan()
	local deadline = os.clock() + MatchmakingConfig.ArrivalTimeout
	local party, complete = arrivals(plan.roster)
	while not complete and os.clock() < deadline do
		task.wait(POLL)
		party, complete = arrivals(plan.roster)
	end
	if #party == 0 then
		-- Nobody made it. Nothing to host and nobody to tell; the empty server closes itself.
		warn("[MatchHost] no player from the expected roster arrived — this server has nothing to run")
		return
	end
	if not complete then
		warn(string.format("[MatchHost] starting with %d of %d expected — the rest never arrived",
			#party, plan.roster and #plan.roster or #party))
	end

	local id = MatchManager:Begin({
		players = party,
		teams = plan.teams,
		modeId = plan.modeId,
		teamSize = plan.teamSize,
		bots = plan.bots,
		botTeamIds = plan.botTeamIds,
	})
	started = true
	if not id then
		-- No map, or Begin refused. There is no second thing for this server to do, so don't strand
		-- them watching an empty lobby: straight home.
		warn("[MatchHost] MatchManager refused the hosted match — sending the party home")
		sendHome(party)
		return
	end
	MatchLog.event(id, "hosted on reserved server %s: %d player(s), %d bot(s)",
		game.JobId, #party, plan.bots or 0)

	-- The match owns the players from here. Once nothing is running (including a rematch, which
	-- relaunches on this same server), send everyone home.
	local idleSince: number? = nil
	while true do
		task.wait(POLL)
		local live = #MatchManager:GetActiveSnapshot()
		if live > 0 then
			idleSince = nil
		else
			idleSince = idleSince or os.clock()
			if os.clock() - (idleSince :: number) >= MatchmakingConfig.IdleReturnSeconds then
				sendHome(Players:GetPlayers())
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
				sendHome({ player })
			end
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		returning[player.UserId] = nil
	end)

	task.spawn(function()
		local ok, err = pcall(runHostedMatch)
		if not ok then
			warn("[MatchHost] host loop failed: " .. tostring(err))
			sendHome(Players:GetPlayers())
		end
	end)
end

return MatchHost
