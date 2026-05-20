-- Single client entry point. Requires every module up front, then runs
-- :Init() on all of them concurrently, waits for that phase to finish, then
-- runs :Start() concurrently. A slow init (one that yields on
-- :WaitForChild for a server-created remote) no longer holds up siblings.

local Players = game:GetService("Players")
local player = Players.LocalPlayer
if not player then
	player = Players.PlayerAdded:Wait()
end

local MODULES = {
	-- Effects first: ice field generation seeds the world before UI builds.
	"Modules/Effects/IceField",
	"Modules/Effects/BiomeRender",
	"Modules/Effects/RainbowMaterial",
	"Modules/Effects/ExpressivePrompts",
	"Modules/Effects/MenuEffects",

	-- Audio
	"Modules/Audio/Music",
	"Modules/Audio/DrillSound",

	-- UI
	"Modules/UI/UIScaler",
	"Modules/UI/VipChatTags",
	"Modules/UI/UnboxNotification",
	"Modules/UI/UpgradeUIWirer",
	"Modules/UI/DailyReward",
	"Modules/UI/ModalManager",
	"Modules/UI/PromptText",
	"Modules/UI/Toast",
	"Modules/UI/DrillHudHide",

	-- Plot
	"Modules/Plot/PlotUpgrade",
	"Modules/Plot/PlotVisibility",

	-- Player
	"Modules/Player/Gift",
	"Modules/Player/Sell",
	"Modules/Player/Tutorial",
	"Modules/Player/DrillInput",
	"Modules/Player/DrillPhysics",

	-- Admin
	"Modules/Admin/Spectate",
	"Modules/Admin/AdminFly",
}

local function resolve(path)
	local node = script.Parent.Parent  -- = StarterPlayerScripts
	for segment in path:gmatch("[^/]+") do
		node = node:WaitForChild(segment)
	end
	return node
end

local modules = {}
for _, path in ipairs(MODULES) do
	local ok, mod = pcall(require, resolve(path))
	if ok then
		modules[path] = mod
	else
		warn("[ClientBoot] failed to require " .. path .. ": " .. tostring(mod))
	end
end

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

	for _, path in ipairs(MODULES) do
		local mod = modules[path]
		if mod and type(mod[method]) == "function" then
			pending += 1
			outstanding[path] = true
			task.spawn(function()
				local ok, err = pcall(mod[method])
				if not ok then
					warn("[ClientBoot] " .. path .. ":" .. method .. "() failed: " .. tostring(err))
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
					"[ClientBoot] %s phase timed out after %ds — stuck modules: %s",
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

print("[ClientBoot] All client modules initialized.")
