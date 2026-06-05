--!strict
--@title: Abilities.Util.Scope
--[[
	Lightweight resource tracker for ability OnActivated bodies. One Scope per
	activation: hand it every spawned Instance / RBXScriptConnection / cleanup fn,
	then call :Clean() once (end or early abort) to dispose them all in reverse.
	Mainly catches leaked Heartbeat connections and folds an effect up cleanly when
	the activator's kart dies mid-effect.

	Items added after :Clean has run are disposed immediately (safe to call helpers
	that may complete after the scope is gone).
]]

local Scope = {}
Scope.__index = Scope

export type Scope = typeof(setmetatable({} :: {
	items: { any },
	dead: boolean,
}, Scope))

function Scope.new(): Scope
	return setmetatable({ items = {}, dead = false }, Scope) :: any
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
	for i = #self.items, 1, -1 do
		disposeOne(self.items[i])
	end
	self.items = {}
end

-- Schedule :Clean after `seconds`. Returns the scope for chaining.
function Scope.CleanAfter(self: Scope, seconds: number): Scope
	task.delay(seconds, function()
		self:Clean()
	end)
	return self
end

return Scope
