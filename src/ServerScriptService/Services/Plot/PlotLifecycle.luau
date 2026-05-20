-- Player lifecycle: claim a plot on join, restore brainrots from persistence,
-- attach sign + stands, route respawns to the plot's spawn part.
-- Owns BindToClose so unclaimed cash never gets lost on shutdown.
--
-- IMPORTANT: we disable Players.CharacterAutoLoads. The character is loaded
-- explicitly after the plot is assigned, so the player never spawns at the
-- default workspace location (which on this map sits in the void). On respawn,
-- player.RespawnLocation is set to the plot's SpawnLocation so resets land
-- back on the plot.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local DataStoreService = game:GetService("DataStoreService")

local DataUtil = require(game.ServerScriptService.Lib.DataUtil)
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local PlotRegistry = require(script.Parent.PlotRegistry)
local PlotPersistence = require(script.Parent.PlotPersistence)
local PlotSign = require(script.Parent.PlotSign)
local PlotStands = require(script.Parent.PlotStands)

local PlotLifecycle = {}

-- Disable auto-spawn IMMEDIATELY on module load. If we wait until Init, a
-- player joining during the WaitForChild("Plots") delay would auto-spawn at
-- the default workspace position — which on this map is in the void.
Players.CharacterAutoLoads = false

local LOG_PREFIX = "[PlotLifecycle]"
local function log(...) print(LOG_PREFIX, ...) end
local function logWarn(...) warn(LOG_PREFIX, ...) end

local plotsFolder
local claimedStore = DataStoreService:GetDataStore("GroupRewardsClaimed_V3")

-- Tracks whether we've already arranged a player's plot. Guards against
-- double-spawning if PlayerAdded fires twice or Studio quirks deliver a stale
-- character before LoadCharacter completes.
local playerHandled = {}

local function initializePlots()
	if not plotsFolder then return end
	for _, plot in pairs(plotsFolder:GetChildren()) do
		if not plot:IsA("Model") then continue end
		for _, desc in ipairs(plot:GetDescendants()) do
			if desc:IsA("BasePart") or desc:IsA("UnionOperation") or desc:IsA("MeshPart") then
				desc.Anchored = true
			end
		end
		local sign = plot:FindFirstChild("Sign")
		if sign then
			for _, side in ipairs({ "Part", "Union" }) do
				local part = sign:FindFirstChild(side)
				local gui = part and part:FindFirstChild("BillboardGui")
				if gui then
					gui.Enabled = false
				end
			end
		end
		for i = 1, 20 do
			local stand = plot:FindFirstChild("Stand" .. i)
			if stand then
				local placeFolder = stand:FindFirstChild("Place")
				local prompt = placeFolder and placeFolder:FindFirstChild("Place")
				if prompt and prompt:IsA("ProximityPrompt") then prompt.Enabled = false end
			end
		end
	end
end

local function setupSpawnLocation(plot: Model, player: Player): BasePart?
	local plotNum = plot.Name:match("%d+")
	local spawnPart = plotNum and plot:FindFirstChild("Spawn" .. plotNum)
	if not spawnPart then
		logWarn(string.format("no Spawn%s in %s for %s", tostring(plotNum), plot.Name, player.Name))
		return nil
	end
	local existing = plot:FindFirstChild(player.Name .. "_SpawnLocation")
	if existing then existing:Destroy() end

	local sp = Instance.new("SpawnLocation")
	sp.Name = player.Name .. "_SpawnLocation"
	sp.Anchored = true
	sp.CanCollide = false
	sp.Transparency = 1
	sp.Size = Vector3.new(6, 1, 6)
	sp.CFrame = spawnPart.CFrame
	sp.Enabled = false
	sp.Neutral = true
	sp.Duration = 0
	sp.Parent = plot
	player.RespawnLocation = sp
	return spawnPart
end

local function hideGroupRewardIfClaimed(plot: Model, userId: number)
	task.spawn(function()
		local hasClaimed, ok = DataUtil.safeGet(claimedStore, tostring(userId))
		if not (ok and hasClaimed) then return end
		local reward = plot:FindFirstChild("GroupReward") or plot:FindFirstChild("GroupExhibitionModel")
		if not reward then return end
		reward:SetAttribute("Claimed", true)
		for _, desc in ipairs(reward:GetDescendants()) do
			if desc:IsA("BasePart") or desc:IsA("MeshPart") or desc:IsA("UnionOperation") then
				desc.Transparency = 1
				desc.CanCollide = false
			elseif desc:IsA("ProximityPrompt") or desc:IsA("BillboardGui") or desc:IsA("SurfaceGui") then
				desc.Enabled = false
			end
		end
	end)
end

local function snapCharacterToSpawn(character: Model, spawnPart: BasePart)
	local hrp = character:WaitForChild("HumanoidRootPart", 5)
	if not hrp then return end
	-- Three quick retries so a freshly-spawned ragdoll can't fall through the
	-- floor or get mid-loaded into the wrong place.
	for _ = 1, 3 do
		-- Character may have been destroyed (death, leave) between iterations.
		if not hrp.Parent or not spawnPart.Parent then return end
		hrp.CFrame = spawnPart.CFrame + Vector3.new(0, 5, 0)
		hrp.AssemblyLinearVelocity = Vector3.zero
		task.wait(0.05)
	end
end

-- Run once per player (first join). Loads profile, claims a plot, sets up the
-- sign + stands, sets RespawnLocation, then either teleports the existing
-- character (if Studio auto-spawned one before we could disable autoload) or
-- explicitly loads a new character at the plot.
local function setupNewPlayer(player: Player)
	if playerHandled[player.UserId] then
		log("setupNewPlayer skipped (already handled): " .. player.Name)
		return
	end
	playerHandled[player.UserId] = true
	log(string.format("setupNewPlayer begin: %s (uid=%d, hasCharacter=%s)",
		player.Name, player.UserId, tostring(player.Character ~= nil)))

	local t0 = os.clock()
	PlotPersistence.Load(player.UserId)
	local profile = PlotPersistence.Get(player.UserId)
	local standCount = 0
	if profile then
		for _ in pairs(profile.stands) do standCount += 1 end
	end
	log(string.format("profile loaded for %s in %.2fs (%d saved stands)",
		player.Name, os.clock() - t0, standCount))

	local plot = PlotRegistry.Assign(player)
	if not plot then
		logWarn("no plot available for " .. player.Name .. " — loading character at default spawn")
		if not player.Character then player:LoadCharacter() end
		return
	end
	log(string.format("assigned plot %s to %s", plot.Name, player.Name))

	-- Each of these can throw on weird Studio data (missing sign children, a
	-- malformed stand, etc.). Wrap independently so one bad subsystem doesn't
	-- prevent setupSpawnLocation from running and pinning the RespawnLocation.
	local okSign, errSign = pcall(PlotSign.Attach, plot, player)
	if not okSign then logWarn("PlotSign.Attach failed for " .. player.Name .. ": " .. tostring(errSign)) end

	local okStands, errStands = pcall(PlotStands.AttachPlot, player, plot)
	if not okStands then logWarn("PlotStands.AttachPlot failed for " .. player.Name .. ": " .. tostring(errStands)) end

	pcall(hideGroupRewardIfClaimed, plot, player.UserId)

	local spawnPart = setupSpawnLocation(plot, player)
	if not spawnPart then
		logWarn("spawn part missing for " .. plot.Name .. " — loading character at default spawn")
		if not player.Character then player:LoadCharacter() end
		return
	end

	-- Proactively push the spawn position to the client so PlotVisibility can
	-- reveal the player's own plot without waiting for the client to ask. The
	-- client also still sends a FireServer request as a fallback — receiving
	-- both is idempotent on the client side.
	pcall(function() Remotes.GetPlotSpawn:FireClient(player, spawnPart.Position) end)

	-- Always force a clean LoadCharacter. If a character was auto-spawned in
	-- the void during the brief window before we set CharacterAutoLoads=false,
	-- teleporting it via snapCharacterToSpawn races with fall damage / void
	-- contact death. LoadCharacter destroys any existing character and respawns
	-- at RespawnLocation (sp set above), which we then double-confirm with snap.
	local snapConn
	snapConn = player.CharacterAdded:Connect(function(character)
		if snapConn then snapConn:Disconnect(); snapConn = nil end
		log(string.format("character spawned for %s — snapping to %s", player.Name, plot.Name))
		snapCharacterToSpawn(character, spawnPart)
	end)
	player:LoadCharacter()
	log(string.format("character load requested for %s on %s", player.Name, plot.Name))
end

-- For respawns: the plot already exists, just snap the new character to it.
local function onCharacterRespawn(player: Player, character: Model)
	local plot = PlotRegistry.GetPlot(player.UserId)
	if not plot then
		logWarn("respawn for " .. player.Name .. " but no plot — leaving character at default")
		return
	end
	local plotNum = plot.Name:match("%d+")
	local spawnPart = plotNum and plot:FindFirstChild("Spawn" .. plotNum)
	if not spawnPart then
		logWarn("respawn for " .. player.Name .. ": Spawn" .. tostring(plotNum) .. " missing")
		return
	end
	snapCharacterToSpawn(character, spawnPart)
end

local function onPlayerAdded(player: Player)
	log("PlayerAdded: " .. player.Name)
	-- Every CharacterAdded after the first is a respawn; setupNewPlayer
	-- handles the first one via its own one-shot connection.
	player.CharacterAdded:Connect(function(character)
		if playerHandled[player.UserId] then
			onCharacterRespawn(player, character)
		end
		-- Because CharacterAutoLoads is false, Roblox won't respawn this
		-- character on death — we must do it ourselves or the player becomes
		-- a permanent ghost.
		local humanoid = character:WaitForChild("Humanoid", 5)
		if humanoid then
			humanoid.Died:Connect(function()
				task.wait(Players.RespawnTime)
				if player.Parent ~= Players then return end
				-- Defensive: rebuild RespawnLocation if it was destroyed
				-- (admin command, plot modified, etc.). Otherwise LoadCharacter
				-- falls back to workspace default which on this map = void →
				-- infinite death loop.
				local rl = player.RespawnLocation
				if rl == nil or rl.Parent == nil then
					local plot = PlotRegistry.GetPlot(player.UserId)
					if plot then
						pcall(setupSpawnLocation, plot, player)
					end
				end
				player:LoadCharacter()
			end)
		end
	end)
	task.spawn(function()
		local ok, err = pcall(setupNewPlayer, player)
		if not ok then logWarn("setupNewPlayer failed for " .. player.Name .. ": " .. tostring(err)) end
		-- Safety net: with CharacterAutoLoads=false, any mid-setup error before
		-- the explicit LoadCharacter would leave the player as a permanent
		-- ghost. If after a couple of seconds they still have no character,
		-- spawn them — but route to the plot's spawn part if one was assigned,
		-- so the recovery doesn't dump them in the void at workspace origin.
		task.wait(2)
		if player.Parent == Players and not player.Character then
			local plot = PlotRegistry.GetPlot(player.UserId)
			local plotNum = plot and plot.Name:match("%d+")
			local spawnPart = plotNum and plot:FindFirstChild("Spawn" .. plotNum)
			logWarn(string.format(
				"safety LoadCharacter for %s — plot=%s spawnPart=%s RespawnLocation=%s",
				player.Name,
				plot and plot.Name or "nil",
				spawnPart and "found" or "missing",
				player.RespawnLocation and player.RespawnLocation:GetFullName() or "nil"
			))
			-- If a plot was assigned but its RespawnLocation never got hooked
			-- up (setupSpawnLocation didn't run / errored), do it now so
			-- LoadCharacter doesn't fall back to workspace default.
			if plot and spawnPart and not player.RespawnLocation then
				pcall(setupSpawnLocation, plot, player)
			end
			-- One-shot snap on the resulting CharacterAdded so even if
			-- RespawnLocation is still wrong, we yank the character to the
			-- right place the moment it appears.
			if spawnPart then
				local snapConn
				snapConn = player.CharacterAdded:Connect(function(character)
					if snapConn then snapConn:Disconnect(); snapConn = nil end
					snapCharacterToSpawn(character, spawnPart)
				end)
			end
			pcall(function() player:LoadCharacter() end)
		end
	end)
end

local function onPlayerRemoving(player: Player)
	log("PlayerRemoving: " .. player.Name)
	local skipSave = player:GetAttribute("AdminSkipSave") == true
	local plot = PlotRegistry.GetPlot(player.UserId)
	PlotStands.DetachPlayer(player.UserId, skipSave)
	if plot then
		PlotSign.Detach(plot)
		local sp = plot:FindFirstChild(player.Name .. "_SpawnLocation")
		if sp then sp:Destroy() end
		player.RespawnLocation = nil
		PlotRegistry.Release(player)
	end
	if not skipSave then
		PlotPersistence.Save(player.UserId)
	else
		log("AdminSkipSave set — discarding plot state instead of saving: " .. player.Name)
	end
	PlotPersistence.Unload(player.UserId)
	playerHandled[player.UserId] = nil
end

function PlotLifecycle.Init()
	plotsFolder = workspace:WaitForChild("Plots", 15)
	if not plotsFolder then
		logWarn("workspace.Plots not found within 15s — plot system disabled this session")
		return
	end
	PlotRegistry.Init(plotsFolder)

	-- (CharacterAutoLoads was already disabled at module load — see top of file.)

	local plotAssignedClient = Remotes.PlotAssignedClient
	PlotRegistry.Assigned:Connect(function(player: Player, plot: Model)
		plotAssignedClient:FireClient(player, plot.Name)
	end)

	local getPlotSpawn = Remotes.GetPlotSpawn
	getPlotSpawn.OnServerEvent:Connect(function(player: Player)
		local plot = PlotRegistry.GetPlot(player.UserId)
		if plot then
			local num = plot.Name:match("%d+")
			local part = num and plot:FindFirstChild("Spawn" .. num)
			if part and part:IsA("BasePart") then
				getPlotSpawn:FireClient(player, part.Position)
				return
			end
		end
		getPlotSpawn:FireClient(player, nil)
	end)

	initializePlots()
end

function PlotLifecycle.Start()
	Players.PlayerAdded:Connect(onPlayerAdded)
	for _, player in ipairs(Players:GetPlayers()) do
		log("catching up already-joined player: " .. player.Name)
		onPlayerAdded(player)
	end

	Players.PlayerRemoving:Connect(onPlayerRemoving)

	game:BindToClose(function()
		log("BindToClose: flushing plots for all players")
		DataUtil.flushAll(Players:GetPlayers(), function(player: Player)
			PlotStands.FlushPlayer(player.UserId)
			PlotPersistence.Save(player.UserId)
		end)
	end)
end

return PlotLifecycle
