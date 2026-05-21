--!nonstrict
-- Mech/StateMachine: a tiny FSM for round/match/event lifecycles.
--
-- local fsm = StateMachine.new({
--   initial = "Lobby",
--   states = {
--     Lobby     = { on = { start = "Countdown" }, enter = fn, exit = fn, update = fn },
--     Countdown = { on = { tick = "Combat" } },
--     Combat    = { on = { winner = "Results" } },
--     Results   = { on = { restart = "Lobby" } },
--   },
-- })
-- fsm:fire("start")
-- fsm.Changed:Connect(function(from, to, eventName) end)
-- fsm:step(dt)   -- calls current state's update if defined

local Signal = require(script.Parent.Parent.Signal)

local StateMachine = {}
StateMachine.__index = StateMachine

function StateMachine.new(cfg)
	assert(cfg.initial and cfg.states, "StateMachine.new: cfg.initial and cfg.states required")
	local self = setmetatable({
		_states = cfg.states,
		_current = nil,
		Changed = Signal.new(),
	}, StateMachine)
	self:goto(cfg.initial, "_init")
	return self
end

function StateMachine:current() return self._current end

function StateMachine:goto(name, eventName)
	local newState = self._states[name]
	if not newState then error("[StateMachine] unknown state: " .. name) end
	local from = self._current
	if from then
		local def = self._states[from]
		if def and def.exit then pcall(def.exit, self) end
	end
	self._current = name
	if newState.enter then pcall(newState.enter, self) end
	self.Changed:Fire(from, name, eventName)
end

function StateMachine:fire(event, ...)
	local def = self._states[self._current]
	if not def or not def.on then return false end
	local next = def.on[event]
	if not next then return false end
	if type(next) == "function" then
		local target = next(self, ...)
		if target then self:goto(target, event); return true end
		return false
	else
		self:goto(next, event)
		return true
	end
end

function StateMachine:step(dt)
	local def = self._states[self._current]
	if def and def.update then def.update(self, dt) end
end

return StateMachine
