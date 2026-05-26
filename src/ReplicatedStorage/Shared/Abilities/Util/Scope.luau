--!strict
--@title: Abilities.Util.Scope
--[[
	Lightweight resource tracker for ability OnActivated bodies. One
	Scope per activation: every spawned Instance, RBXScriptConnection,
	and cleanup function gets handed to it; calling :Clean() once at
	the end (or on early abort) disposes them all in reverse order.

	Why every ability needs it:
	  * Heartbeat connections leak otherwise — even after the visual
	    is gone, the closure keeps firing every frame.
	  * Tweens and Sounds parented to a Part get cleaned by Debris on
	    the Part, but free-standing TweenService:Create results need
	    Tween:Cancel/Destroy if the ability aborts.
	  * When the activator's kart is destroyed mid-effect (death /
	    respawn), the ability should fold up cleanly instead of erroring
	    every Heartbeat against a nil parent.

	Pattern:
		local Scope = require(script.Parent.Util:WaitForChild("Scope"))
		...
		local s = Scope.new()
		s:Add(somePart)
		s:Connect(RunService.Heartbeat, function() ... end)
		s:Add(function() print("custom cleanup") end)
		task.delay(DURATION, function() s:Clean() end)

	Items added after :Clean has run are disposed immediately (safe to
	call helpers that may complete after the scope is gone).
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

-- Add an Instance, RBXScriptConnection, or function to the scope. The
-- input is returned so calls can be chained inline:
--   local part = s:Add(Instance.new("Part"))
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
