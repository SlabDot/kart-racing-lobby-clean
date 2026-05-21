--!nonstrict
-- Lobby/Match/Queue: server-side N-player queue with countdown + launch.
--
-- Flow:
--   1. Server defines a queue (Queue.create) with min/max players, countdown,
--      and either a placeId (auto-teleport via Reserve) or an onLaunch callback.
--   2. Players join from any UI (Queue.join). Queue fills up.
--   3. Once count >= minPlayers, the countdown starts. If count reaches
--      maxPlayers the countdown is short-circuited to fastFillSecs.
--   4. If count drops below minPlayers during the countdown, it cancels.
--   5. At t=0 the first maxPlayers entries are taken and launched. Stragglers
--      stay in the queue for the next batch.
--
-- All state is server-authoritative; clients drive joins through whatever
-- remote they want (Lobby.init() wires a default one for you).
--
-- Queue.create("Ranked", {
--   maxPlayers     = 8,
--   minPlayers     = 4,
--   countdownSecs  = 15,                       -- normal wait
--   fastFillSecs   = 3,                        -- when queue is full
--   placeId        = 12345,                    -- optional: auto-teleport
--   teleportData   = function(batch) return { ... } end,   -- optional
--   onLaunch       = function(batch) ... end,  -- optional: custom handoff
-- })
--
-- Queue.join("Ranked", player)            -> ok, err
-- Queue.leave("Ranked", player)
-- Queue.size("Ranked")                    -> number
-- Queue.position("Ranked", player)        -> 1-indexed slot or nil
-- Queue.players("Ranked")                 -> { Player }
-- Queue.state("Ranked")                   -> { phase, secsLeft, count, min, max }
-- Queue.destroy("Ranked")
--
-- Signals (all fire (queueName, ...) so a single listener can serve many queues):
--   Queue.Joined          (name, player, count)
--   Queue.Left            (name, player, count)
--   Queue.CountdownStart  (name, secs)
--   Queue.CountdownTick   (name, secsLeft, players)
--   Queue.CountdownStop   (name, reason)       reason = "underflow" | "manual"
--   Queue.Launched        (name, players)
--   Queue.LaunchFailed    (name, err, players)

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService        = game:GetService("RunService")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Lobby    = Packages.Lobby
local Signal   = require(Packages.Signal)
local Reserve  = require(Lobby.Match.Reserve)

assert(RunService:IsServer(), "Lobby.Match.Queue is server-only")

local Queue = {}

Queue.Joined         = Signal.new()
Queue.Left           = Signal.new()
Queue.CountdownStart = Signal.new()
Queue.CountdownTick  = Signal.new()
Queue.CountdownStop  = Signal.new()
Queue.Launched       = Signal.new()
Queue.LaunchFailed   = Signal.new()

local _queues = {}  -- [name] = state table

local function findIndex(list, player): number?
	for i, p in ipairs(list) do
		if p == player then return i end
	end
	return nil
end

local function stopCountdown(q, reason: string)
	if q.phase ~= "counting" then return end
	q.phase    = "waiting"
	q.endsAt   = nil
	q.thread   = nil
	Queue.CountdownStop:Fire(q.name, reason)
end

local function maybeStartCountdown(q)
	if q.phase ~= "waiting" then return end
	if #q.list < q.minPlayers then return end

	local full = #q.list >= q.maxPlayers
	local secs = full and q.fastFillSecs or q.countdownSecs
	q.phase  = "counting"
	q.endsAt = os.clock() + secs
	Queue.CountdownStart:Fire(q.name, secs)

	q.thread = task.spawn(function()
		while q.phase == "counting" do
			local left = math.max(0, math.ceil(q.endsAt - os.clock()))
			Queue.CountdownTick:Fire(q.name, left, q:players())
			if left <= 0 then break end
			task.wait(1)
		end
		if q.phase ~= "counting" then return end  -- canceled
		q.phase = "launching"
		-- Take the first maxPlayers as the batch; rest stay for next round.
		local batch = {}
		while #batch < q.maxPlayers and #q.list > 0 do
			table.insert(batch, table.remove(q.list, 1))
		end
		for _, p in ipairs(batch) do q.indexOf[p] = nil end

		local ok, err = pcall(function()
			if q.onLaunch then
				q.onLaunch(batch)
			elseif q.placeId then
				local data = nil
				if q.teleportData then data = q.teleportData(batch) end
				local p = Reserve.send({
					placeId      = q.placeId,
					players      = batch,
					teleportData = data,
				})
				-- We don't await: TeleportAsync returns quickly; failures
				-- come through Reserve.Failed / our own LaunchFailed signal.
				p:catch(function(e) Queue.LaunchFailed:Fire(q.name, e, batch) end)
			else
				error("Queue '" .. q.name .. "' has no placeId or onLaunch", 0)
			end
		end)
		if ok then
			Queue.Launched:Fire(q.name, batch)
		else
			-- Put the batch back at the front so they don't lose their slot.
			for i = #batch, 1, -1 do
				table.insert(q.list, 1, batch[i])
				q.indexOf[batch[i]] = nil
			end
			-- Rebuild indices.
			for i, p in ipairs(q.list) do q.indexOf[p] = i end
			Queue.LaunchFailed:Fire(q.name, err, batch)
		end

		-- Reset to waiting; if leftovers still meet min, immediately recount.
		q.phase  = "waiting"
		q.endsAt = nil
		q.thread = nil
		maybeStartCountdown(q)
	end)
end

local function recheckUnderflow(q)
	if q.phase == "counting" and #q.list < q.minPlayers then
		stopCountdown(q, "underflow")
	end
end

function Queue.create(name: string, cfg)
	assert(not _queues[name], "Queue '" .. name .. "' already exists")
	assert(cfg.maxPlayers and cfg.maxPlayers > 0, "Queue.create: maxPlayers required")

	local q = {
		name           = name,
		minPlayers     = cfg.minPlayers or 1,
		maxPlayers     = cfg.maxPlayers,
		countdownSecs  = cfg.countdownSecs or 15,
		fastFillSecs   = cfg.fastFillSecs or 3,
		placeId        = cfg.placeId,
		teleportData   = cfg.teleportData,
		onLaunch       = cfg.onLaunch,
		list           = {},        -- ordered { Player }
		indexOf        = {},        -- [player] = index
		phase          = "waiting", -- "waiting" | "counting" | "launching"
		endsAt         = nil,
		thread         = nil,
	}
	function q:players()
		local out = {}; for _, p in ipairs(self.list) do table.insert(out, p) end
		return out
	end

	_queues[name] = q
	return q
end

function Queue.join(name: string, player: Player): (boolean, string?)
	local q = _queues[name]; if not q then return false, "unknown queue" end
	if q.indexOf[player] then return false, "already in queue" end
	if q.phase == "launching" then return false, "queue is launching" end
	table.insert(q.list, player)
	q.indexOf[player] = #q.list
	Queue.Joined:Fire(name, player, #q.list)
	maybeStartCountdown(q)
	return true
end

function Queue.leave(name: string, player: Player): boolean
	local q = _queues[name]; if not q then return false end
	local idx = q.indexOf[player]; if not idx then return false end
	table.remove(q.list, idx)
	q.indexOf[player] = nil
	for i = idx, #q.list do q.indexOf[q.list[i]] = i end
	Queue.Left:Fire(name, player, #q.list)
	recheckUnderflow(q)
	return true
end

function Queue.size(name: string): number
	local q = _queues[name]; return q and #q.list or 0
end

function Queue.position(name: string, player: Player): number?
	local q = _queues[name]; return q and q.indexOf[player] or nil
end

function Queue.players(name: string): { Player }
	local q = _queues[name]; return q and q:players() or {}
end

function Queue.state(name: string)
	local q = _queues[name]; if not q then return nil end
	local secsLeft = nil
	if q.phase == "counting" and q.endsAt then
		secsLeft = math.max(0, math.ceil(q.endsAt - os.clock()))
	end
	return {
		phase    = q.phase,
		secsLeft = secsLeft,
		count    = #q.list,
		min      = q.minPlayers,
		max      = q.maxPlayers,
	}
end

function Queue.stopCountdown(name: string)
	local q = _queues[name]; if not q then return end
	stopCountdown(q, "manual")
end

function Queue.destroy(name: string)
	local q = _queues[name]; if not q then return end
	if q.thread then pcall(task.cancel, q.thread) end
	_queues[name] = nil
end

function Queue.list(): { string }
	local out = {}; for n in pairs(_queues) do table.insert(out, n) end
	return out
end

-- A leaving player should be pulled from every queue they're in.
Players.PlayerRemoving:Connect(function(p)
	for n in pairs(_queues) do Queue.leave(n, p) end
end)

return Queue
