-- Single entry point. Requires every service module up front, then runs
-- :Init() on all of them concurrently, waits for that phase to finish, then
-- runs :Start() concurrently. Phase boundaries are enforced so modules that
-- look up data set up in another module's Init() (e.g. DailyReward.Start
-- waiting on the GiveLuckyBlockTool bindable) always run after that data is
-- published.

local ServerScriptService = game:GetService("ServerScriptService")
require(ServerScriptService.Lib.Assets).Init()

local SERVICES = {
	-- World (set up the level before anything tries to interact with it)
	"Services/World/Environment",

	-- Player core: leaderstats/Upgrades/OwnedDrills folders must exist before
	-- any other service tries to read them.
	"Services/Player/PlayerData",

	-- Plot core (Registry, Persistence, Sign, Stands) — Lifecycle ties them
	-- together with PlayerAdded/Removing handlers.
	"Services/Plot/PlotRegistry",
	"Services/Plot/PlotPersistence",
	"Services/Plot/PlotSign",
	"Services/Plot/PlotStands",
	"Services/Plot/PlotLifecycle",

	-- Brainrot world spawning (independent of plot persistence)
	"Services/Brainrot/IceShell",
	"Services/Brainrot/LuckyBlock",
	"Services/Brainrot/BrainrotSpawner",

	-- Economy
	"Services/Economy/ProductHandler",   -- creates GiveLuckyBlockTool bindable for DailyReward
	"Services/Economy/PlotUpgrade",
	"Services/Economy/StatsShop",
	"Services/Economy/PhysicalShop",
	"Services/Economy/AutoDrill",
	"Services/Economy/Drop",
	"Services/Economy/NPCSell",

	-- Player extras (after PlayerData + ProductHandler)
	"Services/Player/Rebirth",
	"Services/Player/KeepInventory",
	"Services/Player/Gift",
	"Services/Player/StealHeld",
	"Services/Player/Tutorial",
	"Services/Player/DailyReward",

	-- UI / World extras
	"Services/UI/UniversalBrainrotUI",
	"Services/UI/OverheadUI",
	"Services/World/GroupReward",
	"Services/World/GlobalLeaderboard",

	-- Admin tools (slash commands for resetting data, starting tutorial, etc.)
	"Services/Admin/AdminCommands",
}

local function resolve(path)
	local node = ServerScriptService
	for segment in path:gmatch("[^/]+") do
		node = node:WaitForChild(segment)
	end
	return node
end

local modules = {}
for _, path in ipairs(SERVICES) do
	local ok, mod = pcall(require, resolve(path))
	if ok then
		modules[path] = mod
	else
		warn("[Boot] failed to require " .. path .. ": " .. tostring(mod))
	end
end

-- Run all Init/Start implementations concurrently. A single slow module no
-- longer holds up siblings — and even a module that hangs forever can't
-- deadlock the phase, because we time-box the wait. Outstanding modules at
-- the timeout get logged so it's obvious which one is stuck.
local PHASE_TIMEOUT = 20

local function runPhase(method)
	local outstanding = {}
	local done = Instance.new("BindableEvent")
	local pending = 0
	local fired = false

	local function tick(path)
		outstanding[path] = nil
		pending -= 1
		if pending <= 0 and not fired then
			fired = true
			done:Fire()
		end
	end

	for _, path in ipairs(SERVICES) do
		local mod = modules[path]
		if mod and type(mod[method]) == "function" then
			pending += 1
			outstanding[path] = true
			task.spawn(function()
				local ok, err = pcall(mod[method])
				if not ok then
					warn("[Boot] " .. path .. ":" .. method .. "() failed: " .. tostring(err))
				end
				tick(path)
			end)
		end
	end

	if pending > 0 then
		task.delay(PHASE_TIMEOUT, function()
			if not fired then
				fired = true
				local stuck = {}
				for path in pairs(outstanding) do table.insert(stuck, path) end
				warn(string.format(
					"[Boot] %s phase timed out after %ds — stuck modules: %s",
					method, PHASE_TIMEOUT, table.concat(stuck, ", ")
				))
				done:Fire()
			end
		end)
		done.Event:Wait()
	end
	done:Destroy()
end

runPhase("Init")
runPhase("Start")

print("[Boot] All services initialized.")
