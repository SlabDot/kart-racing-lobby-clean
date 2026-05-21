--!nonstrict
-- Boot: drives a two-phase Init/Start lifecycle across a list of ModuleScripts.
-- Each phase fans out via task.spawn so a slow sibling never blocks. A watchdog
-- logs which modules are still outstanding if a phase doesn't drain.
--
-- Consumer:
--   local Boot = require(ReplicatedStorage.Packages.Infra.Boot)
--   Boot.run({
--     root    = ServerScriptService,                  -- Instance to traverse
--     modules = { "Services/World/Environment",       -- string paths under root
--                 "Services/Player/PlayerData", ... },
--     phases  = { "Init", "Start" },                  -- default: { "Init", "Start" }
--     timeout = 20,                                   -- per-phase watchdog seconds
--     log     = print,                                -- optional logger fn(msg)
--     onError = function(modulePath, phase, err) end, -- optional
--   })

local Boot = {}

local function resolve(root: Instance, path: string): ModuleScript?
	local node: Instance? = root
	for part in string.gmatch(path, "[^/]+") do
		if not node then return nil end
		node = node:FindFirstChild(part) or node:WaitForChild(part, 5)
	end
	if node and node:IsA("ModuleScript") then return node end
	return nil
end

function Boot.run(cfg)
	assert(typeof(cfg.root) == "Instance", "Boot.run: cfg.root must be an Instance")
	assert(type(cfg.modules) == "table", "Boot.run: cfg.modules must be a table of paths")
	local phases = cfg.phases or { "Init", "Start" }
	local timeout = cfg.timeout or 20
	local log = cfg.log or print
	local onError = cfg.onError or function(p, ph, e) warn(string.format("[Boot] %s.%s threw: %s", p, ph, tostring(e))) end

	-- Resolve and require everything up front so a missing module fails loudly.
	local loaded = {}
	for _, path in ipairs(cfg.modules) do
		local ms = resolve(cfg.root, path)
		if not ms then
			warn(string.format("[Boot] missing module: %s", path))
			continue
		end
		local ok, mod = pcall(require, ms)
		if not ok then
			warn(string.format("[Boot] require failed for %s: %s", path, tostring(mod)))
			continue
		end
		table.insert(loaded, { path = path, mod = mod })
	end

	for _, phase in ipairs(phases) do
		local outstanding = {}
		for _, entry in ipairs(loaded) do outstanding[entry.path] = true end

		for _, entry in ipairs(loaded) do
			local fn = entry.mod[phase]
			if type(fn) ~= "function" then
				outstanding[entry.path] = nil
				continue
			end
			task.spawn(function()
				local ok, err = pcall(fn, entry.mod)
				outstanding[entry.path] = nil
				if not ok then onError(entry.path, phase, err) end
			end)
		end

		local deadline = os.clock() + timeout
		while next(outstanding) and os.clock() < deadline do
			task.wait(0.05)
		end
		if next(outstanding) then
			local stuck = {}
			for k in pairs(outstanding) do table.insert(stuck, k) end
			log(string.format("[Boot] phase %s exceeded %.0fs; still pending: %s",
				phase, timeout, table.concat(stuck, ", ")))
		end
	end
end

return Boot
