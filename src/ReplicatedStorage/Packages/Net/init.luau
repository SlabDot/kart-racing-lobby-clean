--!nonstrict
-- Net: namespaced remote registry. Define remotes in one table; server creates
-- them under ReplicatedStorage.Remotes.<namespace>, client lazily resolves with
-- WaitForChild + clear errors. No raw :WaitForChild("MyRemote") elsewhere.
--
-- Usage (shared module):
--   local Net = require(ReplicatedStorage.Packages.Net)
--   local Remotes = Net.Define("Shop", {
--     Buy        = "RE",  -- RemoteEvent
--     GetCatalog = "RF",  -- RemoteFunction
--     PriceFor   = "BF",  -- BindableFunction (server-internal)
--     Bus        = "BE",  -- BindableEvent (server-internal)
--   })
--   Remotes.Buy:FireServer(itemId)
--   Remotes.GetCatalog.OnServerInvoke = function(p) ... end

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Net = {}

local ROOT_NAME = "Remotes"
local IS_SERVER = RunService:IsServer()

local CLASS = {
	RE = "RemoteEvent",
	RF = "RemoteFunction",
	UR = "UnreliableRemoteEvent",
	BE = "BindableEvent",
	BF = "BindableFunction",
}

local function rootFolder(): Folder
	local existing = ReplicatedStorage:FindFirstChild(ROOT_NAME)
	if existing then return existing end
	if IS_SERVER then
		local f = Instance.new("Folder")
		f.Name = ROOT_NAME
		f.Parent = ReplicatedStorage
		return f
	end
	return ReplicatedStorage:WaitForChild(ROOT_NAME, 10) or error("[Net] Remotes folder never appeared on client")
end

local function nsFolder(ns: string): Folder
	local root = rootFolder()
	local existing = root:FindFirstChild(ns)
	if existing then return existing end
	if IS_SERVER then
		local f = Instance.new("Folder")
		f.Name = ns
		f.Parent = root
		return f
	end
	return root:WaitForChild(ns, 10) or error(string.format("[Net] namespace %q never appeared on client", ns))
end

function Net.Define(namespace: string, defs: { [string]: string })
	assert(type(namespace) == "string" and namespace ~= "", "[Net.Define] namespace required")
	local folder = nsFolder(namespace)

	if IS_SERVER then
		for name, kind in pairs(defs) do
			local class = CLASS[kind] or error(string.format("[Net] unknown kind %q for %q (use RE/RF/UR/BE/BF)", kind, name))
			if not folder:FindFirstChild(name) then
				local inst = Instance.new(class)
				inst.Name = name
				inst.Parent = folder
			end
		end
	end

	-- Lazy proxy: accessing Remotes.Foo waits-for-child once and caches.
	local cache = {}
	return setmetatable({}, {
		__index = function(_, name)
			if cache[name] then return cache[name] end
			local kind = defs[name]
			if not kind then
				error(string.format("[Net] %q is not defined in namespace %q", name, namespace), 2)
			end
			local inst = folder:WaitForChild(name, 10)
			if not inst then
				error(string.format("[Net] timed out waiting for %s.%s", namespace, name), 2)
			end
			cache[name] = inst
			return inst
		end,
	})
end

return Net
