--!nonstrict
-- Lobby/Match/Queue: server-side N-player queue with countdown + launch.
--
-- Flow:
--   1. Server defines a queue (Queue.create) with min/max players, countdown,
--      and either a placeId (auto-teleport via Reserve) or an onLaunch callback.
--   2. Players join from any UI (Queue.join). Queue fills up.
--   3. Once count >= minPlayers, the countdown starts. If count later reaches
--      maxPlayers the countdown shortens to fastFillSecs.
--   4. If count drops below minPlayers during the countdown, it cancels.
--   5. At t=0 the first maxPlayers entries are taken and launched. Stragglers
--      stay in the queue for the next batch.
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

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService        = game:GetService("RunService")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Lobby    = Packages.Lobby
local Signal   = require(Packages.Signal)
local Reserve  = require(Lobby.Match.Reserve)

assert(RunService:IsServer(), "Lobby.Match.Queue is server-only")

local Queue = {}

Queue.Joined         = Signal.new()  -- (name, player, count)
Queue.Left           = Signal.new()  -- (name, player, count)
Queue.CountdownStart = Signal.new()  -- (name, secs)
Queue.CountdownTick  = Signal.new()  -- (name, secsLeft, players)
Queue.CountdownStop  = Signal.new()  -- (name, reason)
Queue.Launched       = Signal.new()  -- (name, players)
Queue.LaunchFailed   = Signal.new()  -- (name, err, players)

local _queues = {}  -- [name] = state table

local function playersCopy(q): { Player }
	local out = {}; for _, p in ipairs(q.list) do table.insert(out, p) end
	return out
end

local function rebuildIndex(q)
	table.clear(q.indexOf)
	for i, p in ipairs(q.list) do q.indexOf[p] = i end
end

local function stopCountdown(q, reason: string)
	if q.phase ~= "counting" then return end
	q.phase    = "waiting"
	q.endsAt   = nil
	q.thread   = nil
	Queue.CountdownStop:Fire(q.name, reason)
end

local maybeStartCountdown

local function launch(q)
	q.phase = "launching"
	-- Snapshot the batch atomically so Queue.leave during launch can't corrupt it.
	local batch = {}
	while #batch < q.maxPlayers and #q.list > 0 do
		table.insert(batch, table.remove(q.list, 1))
	end
	rebuildIndex(q)

	local function requeue()
		-- Put the batch back at the front so they don't lose their slot.
		for i = #batch, 1, -1 do table.insert(q.list, 1, batch[i]) end
		rebuildIndex(q)
	end

	local function fail(err)
		requeue()
		Queue.LaunchFailed:Fire(q.name, err, batch)
		q.phase  = "waiting"
		q.endsAt = nil
		q.thread = nil
		maybeStartCountdown(q)
	end

	local function ok()
		Queue.Launched:Fire(q.name, batch)
		q.phase  = "waiting"
		q.endsAt = nil
		q.thread = nil
		-- Tail call after the launched signal so listeners see "waiting" again
		-- before any next countdown announcement.
		maybeStartCountdown(q)
	end

	if q.onLaunch then
		local success, err = pcall(q.onLaunch, batch)
		if success then ok() else fail(err) end
		return
	end
	if not q.placeId then
		fail("Queue '" .. q.name .. "' has no placeId or onLaunch")
		return
	end
	local data = nil
	if q.teleportData then
		local dOk, d = pcall(q.teleportData, batch)
		if dOk then data = d end
	end
	Reserve.send({
		placeId      = q.placeId,
		players      = batch,
		teleportData = data,
	})
		:andThen(ok)
		:catch(fail)
end

maybeStartCountdown = function(q)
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
			Queue.CountdownTick:Fire(q.name, left, playersCopy(q))
			if left <= 0 then break end
			task.wait(1)
		end
		if q.phase ~= "counting" then return end  -- canceled
		launch(q)
	end)
end

local function shortenIfFull(q)
	-- If a new join pushes us to maxPlayers mid-countdown, snap to fastFillSecs.
	if q.phase ~= "counting" then return end
	if #q.list < q.maxPlayers then return end
	local fastEnd = os.clock() + q.fastFillSecs
	if fastEnd < q.endsAt then q.endsAt = fastEnd end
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
	_queues[name] = q
	return q
end

function Queue.join(name: string, player: Player): (boolean, string?)
	local q = _queues[name]; if not q then return false, "unknown queue" end
	if player.Parent ~= Players then return false, "player not in server" end
	if q.indexOf[player] then return false, "already in queue" end
	if q.phase == "launching" then return false, "queue is launching" end
	table.insert(q.list, player)
	q.indexOf[player] = #q.list
	Queue.Joined:Fire(name, player, #q.list)
	maybeStartCountdown(q)
	shortenIfFull(q)
	return true
end

function Queue.leave(name: string, player: Player): boolean
	local q = _queues[name]; if not q then return false end
	if q.phase == "launching" then
		-- Can't mutate mid-launch. Most callers won't hit this; the
		-- launch will finish in the same frame and they can try again.
		return false
	end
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
	local q = _queues[name]; return q and playersCopy(q) or {}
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
	q.phase = "destroyed"
	if q.thread then pcall(task.cancel, q.thread) end
	_queues[name] = nil
end

function Queue.list(): { string }
	local out = {}; for n in pairs(_queues) do table.insert(out, n) end
	return out
end

Players.PlayerRemoving:Connect(function(p)
	for n in pairs(_queues) do Queue.leave(n, p) end
end)

return Queue
