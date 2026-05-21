--!nonstrict
-- Mech/Rounds: round-based game lifecycle. Wraps Mech/StateMachine to drive
-- Intermission -> Playing -> Results, loop forever. Caller supplies per-state
-- enter/exit/update hooks; package owns timing and player-count gating.
--
-- local Rounds = require(Packages.Mech.Rounds)
-- Rounds.configure({
--   intermissionSecs = 20,
--   roundSecs        = 180,
--   minPlayers       = 2,
--   states = {
--     Intermission = { enter = fn, exit = fn },
--     Playing      = { enter = fn, exit = fn, update = fn },
--     Results      = { enter = fn, exit = fn },
--   },
-- })
-- Rounds.start()
-- Rounds.endRound(winner)             -- force-finish Playing early
-- Rounds.state()    -> "Intermission" | "Playing" | "Results"
-- Rounds.timeLeft() -> seconds remaining in current state
-- Rounds.PlayerJoined:Connect(function(player) end)   -- joins mid-round
-- Rounds.StateChanged:Connect(function(from, to) end)

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Signal = require(script.Parent.Parent.Signal)
local Maid   = require(script.Parent.Parent.Maid)
local StateMachine = require(script.Parent.StateMachine)

local Rounds = {}

local _cfg = {
	intermissionSecs = 15,
	roundSecs        = 120,
	minPlayers       = 1,
	states           = {},
}

local _fsm           -- StateMachine instance
local _maid          -- master Maid; cleared on stop
local _stateExpiry   -- os.clock() time when current state should auto-advance
local _stateDuration -- length of current state
local _winner        -- last reported winner from endRound
local _started       = false

Rounds.PlayerJoined  = Signal.new()
Rounds.StateChanged  = Signal.new()

local STATE_DURATIONS = {
	Intermission = function() return _cfg.intermissionSecs end,
	Playing      = function() return _cfg.roundSecs end,
	Results      = function() return 5 end,
}

local function callUserHook(name, hook, ...)
	if not hook then return end
	local ok, err = pcall(hook, ...)
	if not ok then warn("[Mech/Rounds] " .. name .. " hook errored: " .. tostring(err)) end
end

local function setExpiry(state)
	local fn = STATE_DURATIONS[state]
	_stateDuration = fn and fn() or 0
	_stateExpiry = os.clock() + _stateDuration
end

function Rounds.configure(cfg)
	for k, v in pairs(cfg) do _cfg[k] = v end
end

local function buildStates()
	local user = _cfg.states or {}
	return {
		Intermission = {
			on = { begin = "Playing" },
			enter = function() setExpiry("Intermission"); callUserHook("Intermission.enter", user.Intermission and user.Intermission.enter) end,
			exit  = function() callUserHook("Intermission.exit", user.Intermission and user.Intermission.exit) end,
		},
		Playing = {
			on = { finish = "Results" },
			enter = function() setExpiry("Playing"); _winner = nil; callUserHook("Playing.enter", user.Playing and user.Playing.enter) end,
			exit  = function() callUserHook("Playing.exit", user.Playing and user.Playing.exit, _winner) end,
			update = function(_, dt) callUserHook("Playing.update", user.Playing and user.Playing.update, dt) end,
		},
		Results = {
			on = { reset = "Intermission" },
			enter = function() setExpiry("Results"); callUserHook("Results.enter", user.Results and user.Results.enter, _winner) end,
			exit  = function() callUserHook("Results.exit", user.Results and user.Results.exit) end,
		},
	}
end

function Rounds.start()
	if _started then return end
	_started = true
	_maid = Maid.new()

	_fsm = StateMachine.new({ initial = "Intermission", states = buildStates() })
	_maid:Give(_fsm.Changed:Connect(function(from, to)
		Rounds.StateChanged:Fire(from, to)
	end))

	_maid:Give(Players.PlayerAdded:Connect(function(player)
		Rounds.PlayerJoined:Fire(player)
	end))

	_maid:Give(RunService.Heartbeat:Connect(function(dt)
		_fsm:step(dt)
		if os.clock() < _stateExpiry then return end
		local s = _fsm:current()
		if s == "Intermission" then
			if #Players:GetPlayers() >= _cfg.minPlayers then
				_fsm:fire("begin")
			else
				setExpiry("Intermission") -- requeue; keep waiting
			end
		elseif s == "Playing" then
			_fsm:fire("finish")
		elseif s == "Results" then
			_fsm:fire("reset")
		end
	end))
end

function Rounds.stop()
	if not _started then return end
	_started = false
	if _maid then _maid:Destroy(); _maid = nil end
	_fsm = nil
end

function Rounds.endRound(winner)
	if not _fsm or _fsm:current() ~= "Playing" then return end
	_winner = winner
	_fsm:fire("finish")
end

function Rounds.state()
	return _fsm and _fsm:current() or nil
end

function Rounds.timeLeft()
	if not _stateExpiry then return 0 end
	return math.max(0, _stateExpiry - os.clock())
end

return Rounds
