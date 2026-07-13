--@title: Import
--@description: Location-independent module import by NAME (server mirror of the client
-- Controllers/Shared/Import). `Import("MatchManager")` finds the module named "MatchManager" anywhere
-- under Services — move or reorganize service files freely, no require path changes. Namespaced form
-- reaches shared trees: `Import("Scripts/Network")`, `Import("Config/MatchmakingConfig")`. Names under
-- Services must be unique; a duplicate errors loudly at first use. See docs/client-boot-and-imports.md.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Services = script:FindFirstAncestor("Services")

local index: { [string]: ModuleScript }? = nil
local cache: { [string]: any } = {}

local function buildIndex()
	local map = {}
	for _, d in Services:GetDescendants() do
		if d:IsA("ModuleScript") and d ~= script then
			local n = d.Name
			local existing = map[n]
			if existing and existing ~= d then
				error(string.format(
					"[Import] duplicate module name %q:\n  %s\n  %s\nModule names under Services must be unique for Import().",
					n, existing:GetFullName(), d:GetFullName()
				))
			end
			map[n] = d
		end
	end
	index = map
end

-- "Scripts/Network" / "Config/X" -> resolve under the named ReplicatedStorage folder.
local function resolveNamespaced(spec: string): ModuleScript?
	local segments = string.split(spec, "/")
	local cur: Instance? = ReplicatedStorage:FindFirstChild(segments[1])
	for i = 2, #segments do
		if not cur then
			break
		end
		cur = cur:FindFirstChild(segments[i])
	end
	if cur and cur:IsA("ModuleScript") then
		return cur
	end
	error(string.format("[Import] %q did not resolve to a ModuleScript", spec))
end

local function resolve(spec: string): ModuleScript
	if string.find(spec, "/", 1, true) then
		return resolveNamespaced(spec) :: ModuleScript
	end
	if not index then
		buildIndex()
	end
	local module = (index :: any)[spec]
	if not module then
		-- Rescan once in case a module was parented after the first index build.
		buildIndex()
		module = (index :: any)[spec]
	end
	if not module then
		error(string.format("[Import] no module named %q under Services", spec))
	end
	return module
end

local function get(spec: string): any
	local cached = cache[spec]
	if cached ~= nil then
		return cached
	end
	local result = require(resolve(spec))
	cache[spec] = result
	return result
end

local Import = { get = get }

return setmetatable(Import, {
	__call = function(_, spec: string)
		return get(spec)
	end,
}) :: typeof(Import) & ((string) -> any)
