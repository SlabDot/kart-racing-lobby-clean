--[[
	MatchLifecycle — owns when the round loop is allowed to start.

	State machine:
	  WAITING   -- collecting players (from a lobby teleport) or alone in
	               Studio. RoundManager has NOT started yet.
	  COUNTDOWN -- quorum reached (all expected players present, or wait
	               timeout fired). Brief reveal so the UI can flash a
	               "starting in 5…" counter.
	  RUNNING   -- onStart() has fired (typically RoundManager.Start).
	  ENDED     -- terminal. Set externally when the round loop ends.

	Init(opts):
	  expectedUserIds  list[number]  -- userIds expected from the lobby
	                                    teleport. nil → solo / dev mode.
	  waitTimeout      number        -- max seconds in WAITING (default 30)
	  countdownSeconds number        -- seconds in COUNTDOWN (default 5)
	  onStart          function()    -- called once when RUNNING begins
	  onPlayerArrived  function(p)   -- called per player as they arrive
	  onPlayerLost     function(p)   -- called when a player disconnects

	Public:
	  GetState() / IsRunning() / IsEnded()
	  MarkEnded()    -- caller (RoundManager loop) flips us to ENDED.

	Single Init() per server boot; subsequent calls are ignored.
--]]

local Players = game:GetService("Players")

local MatchLifecycle = {}

local STATE_WAITING   = "WAITING"
local STATE_LOADING   = "LOADING"
local STATE_COUNTDOWN = "COUNTDOWN"
local STATE_RUNNING   = "RUNNING"
local STATE_ENDED     = "ENDED"

local state           = STATE_WAITING
local initialized     = false
local opts            = nil
local expectedSet     = nil     -- { [userId] = true } or nil for solo
local arrivedSet      = {}      -- { [userId] = true }
local waitDeadline    = nil     -- os.clock() value
local loadingDeadline   = nil
local countdownDeadline = nil
local stateChangedCb  = nil     -- optional broadcast hook (set later)

local function setState(newState)
	if state == newState then return end
	state = newState
	if stateChangedCb then stateChangedCb(state) end
end

local function expectedTotal()
	if not expectedSet then return 1 end  -- solo mode: 1 is "everyone"
	local n = 0
	for _ in pairs(expectedSet) do n = n + 1 end
	return n
end

local function arrivedTotal()
	local n = 0
	for _ in pairs(arrivedSet) do n = n + 1 end
	return n
end

-- Quorum: all expected players are here. Solo mode: any 1 player counts.
local function haveQuorum()
	if not expectedSet then
		return arrivedTotal() >= 1
	end
	for uid in pairs(expectedSet) do
		if not arrivedSet[uid] then return false end
	end
	return true
end

local fillEmptyCb = nil

local function startLoading()
	if state ~= STATE_WAITING then return end
	-- Final hook before the countdown begins: give the bootstrap a chance
	-- to fill any empty slots with bots so a match never goes to combat
	-- with empty podiums. Called from EVERY WAITING→LOADING transition:
	-- quorum reached (incl. solo dev mode), wait timeout, and the
	-- explicit "Simulate" button.
	if fillEmptyCb then
		local ok, err = pcall(fillEmptyCb)
		if not ok then warn("[MatchLifecycle] fillEmptyCb error:", err) end
	end
	setState(STATE_LOADING)
	loadingDeadline = os.clock() + (opts.loadingSeconds or 2.5)
end

local function startCountdown()
	if state == STATE_RUNNING or state == STATE_ENDED then return end
	setState(STATE_COUNTDOWN)
	countdownDeadline = os.clock() + (opts.countdownSeconds or 5)
end

local function startRunning()
	if state == STATE_RUNNING or state == STATE_ENDED then return end
	setState(STATE_RUNNING)
	if opts.onStart then
		task.spawn(opts.onStart)
	end
end

-- Tick: a single coroutine that walks the WAITING → LOADING → COUNTDOWN →
-- RUNNING transition. Started once from Init.
local function runStateMachine()
	-- WAITING phase: bail out early on quorum, otherwise wait for the
	-- timeout to fire.
	while state == STATE_WAITING do
		if haveQuorum() then
			startLoading()
			break
		end
		-- Empty server (every expected player disconnected, or solo who
		-- left during WAITING) → skip the rest of the timeout and end
		-- immediately. Saves a 30s idle on an abandoned match server.
		if arrivedTotal() == 0 and #Players:GetPlayers() == 0 then
			setState(STATE_ENDED)
			return
		end
		if waitDeadline and os.clock() >= waitDeadline then
			startLoading()
			break
		end
		task.wait(0.25)
	end

	-- LOADING: bots are filled, profile data is fetching, the lobby is
	-- populated. Hold long enough for players to actually see the matchup
	-- before the countdown begins.
	while state == STATE_LOADING do
		if os.clock() >= loadingDeadline then
			startCountdown()
			break
		end
		task.wait(0.1)
	end

	-- COUNTDOWN: just wait for the deadline.
	while state == STATE_COUNTDOWN do
		if os.clock() >= countdownDeadline then
			startRunning()
			break
		end
		task.wait(0.1)
	end
end

-- Called from Main.server.lua's PlayerAdded handler. We don't connect to
-- PlayerAdded ourselves because Main already wires the join sequence
-- (slot assignment, state creation, shop roll) and call order matters.
local function onPlayerArrived(player)
	arrivedSet[player.UserId] = true
	if opts and opts.onPlayerArrived then opts.onPlayerArrived(player) end
end

local function onPlayerLost(player)
	arrivedSet[player.UserId] = nil
	if opts and opts.onPlayerLost then opts.onPlayerLost(player) end
end

function MatchLifecycle.Init(initOpts)
	if initialized then return end
	initialized = true
	opts = initOpts or {}

	-- Build the expected set from the userId list (if any).
	if opts.expectedUserIds and #opts.expectedUserIds > 0 then
		expectedSet = {}
		for _, uid in ipairs(opts.expectedUserIds) do
			expectedSet[uid] = true
		end
	else
		expectedSet = nil  -- solo / dev mode
	end

	waitDeadline = os.clock() + (opts.waitTimeout or 30)

	-- Catch up on anyone already in the server (Studio solo, or a fast
	-- lobby teleport that landed players before Init ran).
	for _, p in ipairs(Players:GetPlayers()) do
		onPlayerArrived(p)
	end

	Players.PlayerAdded:Connect(onPlayerArrived)
	Players.PlayerRemoving:Connect(onPlayerLost)

	task.spawn(runStateMachine)
end

function MatchLifecycle.GetState()
	return state
end

function MatchLifecycle.IsRunning()
	return state == STATE_RUNNING
end

function MatchLifecycle.IsEnded()
	return state == STATE_ENDED
end

function MatchLifecycle.MarkEnded()
	setState(STATE_ENDED)
end

-- The bootstrap (which owns BotManager + SlotManager) registers a callback
-- that fills empty slots with bots. Used by:
--   • Solo / dev mode (quorum hits with 1 real player, 7 empty)
--   • Wait-timeout (humans never showed)
--   • Explicit "Simulate" button
-- All three converge on startCountdown() which invokes the callback once.
function MatchLifecycle.SetFillEmptyCallback(fn)
	fillEmptyCb = fn
end

-- Pre-match "Simulate" button entry point. Skips the wait timer so the
-- countdown can begin immediately. The actual bot fill is done by
-- startCountdown() via fillEmptyCb, so this is just "skip the wait".
function MatchLifecycle.RequestSimulate()
	if state ~= STATE_WAITING then return false end
	waitDeadline = os.clock()
	return true
end

-- Optional: a broadcaster (later) can register here to push state
-- transitions over a remote so the client can render an overlay.
function MatchLifecycle.SetStateChangedCallback(fn)
	stateChangedCb = fn
end

-- Diagnostic counters for the future MatchOverlay UI.
function MatchLifecycle.GetCounts()
	return arrivedTotal(), expectedTotal()
end

function MatchLifecycle.GetWaitSecondsLeft()
	if state == STATE_WAITING and waitDeadline then
		return math.max(0, math.ceil(waitDeadline - os.clock()))
	end
	if state == STATE_LOADING and loadingDeadline then
		return math.max(0, math.ceil(loadingDeadline - os.clock()))
	end
	if state == STATE_COUNTDOWN and countdownDeadline then
		return math.max(0, math.ceil(countdownDeadline - os.clock()))
	end
	return 0
end

return MatchLifecycle
