--!nonstrict
-- Input/Actions: rebindable action map. Declare named actions, bind callbacks
-- that fire on Begin/End, and rebind keys at runtime.
--
-- Actions.declare("Jump", { default = Enum.KeyCode.Space, gamepad = Enum.KeyCode.ButtonA })
-- Actions.rebind("Jump", Enum.KeyCode.LeftControl)
-- Actions.bind("Jump", function(state) if state == "Begin" then jump() end end)
-- Actions.isDown("Jump") -> bool
-- local snap = Actions.snapshot(); Actions.restore(snap)

local UserInputService = game:GetService("UserInputService")
local ContextActionService = game:GetService("ContextActionService")

local Signal = require(script.Parent.Parent.Parent.Signal)

local Actions = {}

local CAS_PREFIX = "_InputActions_"

local actions = {}      -- [name] = { default, gamepad, touch, current, currentGamepad, down }
local callbacks = {}    -- [name] = { [id] = fn }
local nextCbId = 0

Actions.Changed = Signal.new()  -- (name, state)

local function bindToCAS(name)
	local def = actions[name]
	if not def then return end
	local key = CAS_PREFIX .. name
	pcall(function() ContextActionService:UnbindAction(key) end)
	local inputs = {}
	if def.current then table.insert(inputs, def.current) end
	if def.currentGamepad and def.currentGamepad ~= def.current then
		table.insert(inputs, def.currentGamepad)
	end
	if #inputs == 0 then return end
	ContextActionService:BindAction(key, function(_, state)
		local s
		if state == Enum.UserInputState.Begin then s = "Begin"
		elseif state == Enum.UserInputState.End then s = "End"
		else return Enum.ContextActionResult.Pass end
		def.down = s == "Begin"
		Actions.Changed:Fire(name, s)
		local list = callbacks[name]
		if list then for _, fn in pairs(list) do task.spawn(fn, s) end end
		return Enum.ContextActionResult.Pass
	end, false, table.unpack(inputs))
end

function Actions.declare(name: string, cfg)
	cfg = cfg or {}
	local def = actions[name]
	if def then
		-- Re-declare: refresh defaults but preserve current binding.
		def.default = cfg.default or def.default
		def.gamepad = cfg.gamepad or def.gamepad
		def.touch = cfg.touch or def.touch
	else
		actions[name] = {
			default = cfg.default,
			gamepad = cfg.gamepad,
			touch = cfg.touch,
			current = cfg.default,
			currentGamepad = cfg.gamepad,
			down = false,
		}
	end
	bindToCAS(name)
end

function Actions.rebind(name: string, input)
	local def = actions[name]; if not def then return end
	def.current = input
	bindToCAS(name)
end

function Actions.rebindGamepad(name: string, input)
	local def = actions[name]; if not def then return end
	def.currentGamepad = input
	bindToCAS(name)
end

function Actions.reset(name: string)
	local def = actions[name]; if not def then return end
	def.current = def.default
	def.currentGamepad = def.gamepad
	bindToCAS(name)
end

function Actions.bind(name: string, fn: (state: string) -> ())
	if not actions[name] then warn("[Actions] bind to undeclared action: " .. name) end
	nextCbId += 1
	local id = nextCbId
	callbacks[name] = callbacks[name] or {}
	callbacks[name][id] = fn
	return {
		Destroy = function()
			if callbacks[name] then callbacks[name][id] = nil end
		end,
	}
end

function Actions.isDown(name: string): boolean
	local def = actions[name]
	return def ~= nil and def.down == true
end

function Actions.binding(name: string)
	local def = actions[name]; if not def then return nil end
	return { keyboard = def.current, gamepad = def.currentGamepad, touch = def.touch }
end

function Actions.snapshot()
	local out = {}
	for name, def in pairs(actions) do
		out[name] = { keyboard = def.current, gamepad = def.currentGamepad }
	end
	return out
end

function Actions.restore(snap)
	if type(snap) ~= "table" then return end
	for name, b in pairs(snap) do
		if actions[name] then
			if b.keyboard then actions[name].current = b.keyboard end
			if b.gamepad then actions[name].currentGamepad = b.gamepad end
			bindToCAS(name)
		end
	end
end

function Actions.list(): { string }
	local out = {}
	for name in pairs(actions) do table.insert(out, name) end
	return out
end

return Actions
