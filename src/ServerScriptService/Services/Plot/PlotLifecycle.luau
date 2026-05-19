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

	PlotSign.Attach(plot, player)
	PlotStands.AttachPlot(player, plot)
	hideGroupRewardIfClaimed(plot, player.UserId)

	local spawnPart = setupSpawnLocation(plot, player)
	if not spawnPart then
		logWarn("spawn part missing for " .. plot.Name .. " — loading character at default spawn")
		if not player.Character then player:LoadCharacter() end
		return
	end

	if player.Character then
		-- Studio auto-spawned us already; just teleport the existing character.
		log(string.format("teleporting existing character of %s to %s", player.Name, plot.Name))
		snapCharacterToSpawn(player.Character, spawnPart)
	else
		-- Bind once before LoadCharacter so the snap fires on this load too,
		-- not only on respawns.
		local snapConn
		snapConn = player.CharacterAdded:Connect(function(character)
			if snapConn then snapConn:Disconnect(); snapConn = nil end
			log(string.format("first character spawned for %s — snapping to %s", player.Name, plot.Name))
			snapCharacterToSpawn(character, spawnPart)
		end)
		player:LoadCharacter()
		log(string.format("character load requested for %s on %s", player.Name, plot.Name))
	end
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
	end)
	task.spawn(function()
		local ok, err = pcall(setupNewPlayer, player)
		if not ok then logWarn("setupNewPlayer failed for " .. player.Name .. ": " .. tostring(err)) end
	end)
end

local function onPlayerRemoving(player: Player)
	log("PlayerRemoving: " .. player.Name)
	local plot = PlotRegistry.GetPlot(player.UserId)
	PlotStands.DetachPlayer(player.UserId)
	if plot then
		PlotSign.Detach(plot)
		local sp = plot:FindFirstChild(player.Name .. "_SpawnLocation")
		if sp then sp:Destroy() end
		player.RespawnLocation = nil
		PlotRegistry.Release(player)
	end
	PlotPersistence.Save(player.UserId)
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

	-- Block default character spawning so we can land players on their plot.
	Players.CharacterAutoLoads = false
	log("CharacterAutoLoads disabled — characters load after plot assignment")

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
