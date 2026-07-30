--!strict
--@title: Abilities.Util.Scope
--[[
	Lightweight resource tracker for ability OnActivated bodies. One Scope per activation:
	hand it every Instance / RBXScriptConnection / cleanup fn, then :Clean() once to
	dispose them in reverse. Catches leaked Heartbeat connections and folds an effect up
	when the kart dies mid-effect. Items added after :Clean are disposed immediately.
]]

local Scope = {}
Scope.__index = Scope

export type Scope = typeof(setmetatable({} :: {
	items: { any },
	dead: boolean,
}, Scope))

-- Every scope that hasn't been cleaned yet, so a match-end sweep can cancel the loops that are
-- still running (a projectile mid-flight, a channel mid-tick) instead of only the instances they
-- have already spawned. Weak keys: a dropped scope that never cleans doesn't retain itself.
local live: { [Scope]: true } = setmetatable({}, { __mode = "k" }) :: any

function Scope.new(): Scope
	local self = setmetatable({ items = {}, dead = false }, Scope) :: any
	live[self] = true
	return self
end

local function disposeOne(item: any)
	local ok, err = pcall(function()
		if typeof(item) == "RBXScriptConnection" then
			item:Disconnect()
		elseif typeof(item) == "Instance" then
			item:Destroy()
		elseif type(item) == "function" then
			item()
		end
	end)
	if not ok then
		warn("[Scope] item cleanup errored: " .. tostring(err))
	end
end

-- Add an Instance, RBXScriptConnection, or function. Returns the input for chaining.
function Scope.Add<T>(self: Scope, item: T): T
	if self.dead then
		disposeOne(item)
		return item
	end
	table.insert(self.items, item)
	return item
end

-- Connect a signal and register the resulting connection.
function Scope.Connect(self: Scope, signal: RBXScriptSignal, fn: (...any) -> ()): RBXScriptConnection
	local c = signal:Connect(fn)
	return self:Add(c) :: RBXScriptConnection
end

-- Dispose every tracked item in reverse insertion order. Safe to call
-- multiple times — only the first does work.
function Scope.Clean(self: Scope)
	if self.dead then return end
	self.dead = true
	live[self] = nil
	for i = #self.items, 1, -1 do
		disposeOne(self.items[i])
	end
	self.items = {}
end

-- Clean every live scope in this runtime. Match-end sweeps call it first, so no in-flight effect
-- re-spawns into the folders they are about to clear.
function Scope.cleanAll()
	local snapshot: { Scope } = {}
	for s in live do
		table.insert(snapshot, s)
	end
	for _, s in snapshot do
		s:Clean()
	end
end

-- Schedule :Clean after `seconds`. Returns the scope for chaining.
function Scope.CleanAfter(self: Scope, seconds: number): Scope
	task.delay(seconds, function()
		self:Clean()
	end)
	return self
end

return Scope
