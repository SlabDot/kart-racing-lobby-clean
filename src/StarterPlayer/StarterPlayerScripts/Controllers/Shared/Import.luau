--@title: Import
--@description: Location-independent module import by NAME. `Import("UI")` finds the module named
-- "UI" anywhere under Controllers — move or reorganize files freely, no require path changes.
-- Namespaced form reaches shared trees: `Import("Scripts/Network")`, `Import("Config/MatchmakingConfig")`.
-- Names under Controllers must be unique; a duplicate errors loudly at first use (that's the point).
-- See docs/client-boot-and-imports.md.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local SafeWait = require(script.Parent:WaitForChild("SafeWait"))

local index: { [string]: ModuleScript }? = nil
local cache: { [string]: any } = {}

local function buildIndex()
	local map = {}
	for _, d in Controllers:GetDescendants() do
		if d:IsA("ModuleScript") then
			local n = d.Name
			local existing = map[n]
			if existing and existing ~= d then
				error(string.format(
					"[Import] duplicate module name %q:\n  %s\n  %s\nModule names under Controllers must be unique for Import().",
					n, existing:GetFullName(), d:GetFullName()
				))
			end
			map[n] = d
		end
	end
	index = map
end

-- "Scripts/Network" / "Config/X/Y" -> resolve under the named ReplicatedStorage folder.
local function resolveNamespaced(spec: string): ModuleScript?
	local segments = string.split(spec, "/")
	local cur: Instance? = SafeWait.child(ReplicatedStorage, segments[1], 10)
	for i = 2, #segments do
		if not cur then
			return nil
		end
		cur = SafeWait.child(cur, segments[i], 10)
	end
	if cur and cur:IsA("ModuleScript") then
		return cur
	end
	warn(string.format("[Import] %q did not resolve to a ModuleScript", spec))
	return nil
end

local function resolve(spec: string): ModuleScript?
	if string.find(spec, "/", 1, true) then
		return resolveNamespaced(spec)
	end
	if not index then
		buildIndex()
	end
	local module = (index :: any)[spec]
	if not module then
		-- A module may have replicated after the first index build; rescan once before giving up.
		buildIndex()
		module = (index :: any)[spec]
	end
	if not module then
		error(string.format("[Import] no module named %q under Controllers", spec))
	end
	return module
end

local function get(spec: string): any
	local cached = cache[spec]
	if cached ~= nil then
		return cached
	end
	local module = resolve(spec)
	if not module then
		return nil
	end
	local result = require(module)
	cache[spec] = result
	return result
end

local Import = { get = get }

return setmetatable(Import, {
	__call = function(_, spec: string)
		return get(spec)
	end,
}) :: typeof(Import) & ((string) -> any)
