-- World brainrot spawning: tier-locked per stage, mutation + lucky-block rolls,
-- raycast-grounded placement, ice-shell wrap, despawn + auto-respawn, secret engine.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")

local BrainrotConfig = require(ReplicatedStorage.Shared.Config.BrainrotConfig)
local EconomyConfig = require(ReplicatedStorage.Shared.Config.EconomyConfig)
local PlotConfig = require(ReplicatedStorage.Shared.Config.PlotConfig)
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local Assets = require(game.ServerScriptService.Lib.Assets)
local IceShell = require(script.Parent.IceShell)

local BrainrotSpawner = {}

local drillFullEvent = Remotes.DrillFullEvent
local secretEvent = Remotes.SecretSpawnedEvent

local spawnedFolder

local function ensureSpawnedFolder(): Folder
	local f = workspace:FindFirstChild("SpawnedBrainrots")
	if not f then
		f = Instance.new("Folder")
		f.Name = "SpawnedBrainrots"
		f.Parent = workspace
	end
	return f
end

-- Live template-root lookup. Caching at Init is unsafe because ServerStorage
-- can still be streaming brainrots in past the WaitForBrainrots window — a
-- rejoining player would then race and silently miss restores ("invisible"
-- brainrots).
local function getTemplates()
	return Assets.Brainrots()
end

function BrainrotSpawner.Init()
	task.spawn(Assets.WaitForBrainrots, 30)
	spawnedFolder = ensureSpawnedFolder()
end

local function getTrueDistanceToFeet(item: Instance): number
	if item:IsA("BasePart") then return item.Size.Y / 2 end
	local dummy = item:Clone()
	for _, part in ipairs(dummy:GetDescendants()) do
		if part:IsA("BasePart") and part.Transparency >= 1 then part:Destroy() end
	end
	local trueCFrame, trueSize = dummy:GetBoundingBox()
	if trueSize == Vector3.zero then trueCFrame, trueSize = item:GetBoundingBox() end
	local distance = dummy:GetPivot().Position.Y - (trueCFrame.Position.Y - (trueSize.Y / 2))
	dummy:Destroy()
	return distance
end

local function pickMutationFolder(rarityPrefix: string): Folder?
	local templates = getTemplates()
	if not templates then return nil end
	local roll = math.random() * 100
	for _, mut in ipairs(BrainrotConfig.Mutations) do
		if roll <= mut.threshold then
			local f = templates:FindFirstChild(rarityPrefix .. " " .. mut.name)
			if f then return f end
		end
	end
	return templates:FindFirstChild(rarityPrefix)
end

local function raycastToGround(x: number, z: number, baseY: number, ignore: { Instance }): RaycastResult?
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	local result = workspace:Raycast(Vector3.new(x, baseY + 200, z), Vector3.new(0, -400, 0), params)
	while result and result.Instance.Transparency >= 1 do
		table.insert(ignore, result.Instance)
		if result.Instance.Parent and result.Instance.Parent:FindFirstChild("Humanoid") then
			table.insert(ignore, result.Instance.Parent)
		end
		params.FilterDescendantsInstances = ignore
		result = workspace:Raycast(Vector3.new(x, baseY + 200, z), Vector3.new(0, -400, 0), params)
	end
	return result
end

local function applyScale(item: Instance, scaleFactor: number)
	if item:IsA("Model") then
		item:ScaleTo(item:GetScale() * scaleFactor)
	elseif item:IsA("BasePart") then
		item.Size = item.Size * scaleFactor
	end
end

local function anchorAll(item: Instance, anchored: boolean)
	if item:IsA("BasePart") then
		item.CanCollide = false
		item.Anchored = anchored
	end
	for _, desc in ipairs(item:GetDescendants()) do
		if desc:IsA("BasePart") then
			desc.CanCollide = false
			desc.Anchored = anchored
		end
	end
end

local function playIdleAnim(item: Instance)
	local idle = item:FindFirstChild("Idle", true)
	if not (idle and idle:IsA("Animation")) then return end
	local controller = item:FindFirstChildWhichIsA("AnimationController", true) or item:FindFirstChildWhichIsA("Humanoid", true)
	if not controller then
		controller = Instance.new("AnimationController")
		controller.Parent = item
	end
	local animator = controller:FindFirstChildOfClass("Animator")
	if not animator then
		animator = Instance.new("Animator")
		animator.Parent = controller
	end
	local track = animator:LoadAnimation(idle)
	track.Looped = true
	track:Play()
end

local function buildPrompt(item: Instance, mainPart: BasePart?): (BasePart, ProximityPrompt)
	local anchor = Instance.new("Part")
	anchor.Name = "PromptAntenna"
	anchor.Size = Vector3.new(1, 1, 1)
	anchor.Transparency = 1
	anchor.CanCollide = false
	if mainPart then
		anchor.CFrame = mainPart.CFrame * CFrame.new(0, -2, 0)
	else
		anchor.CFrame = item:GetPivot() * CFrame.new(0, -2, 0)
	end
	anchor.Parent = item

	if mainPart then
		local weld = Instance.new("WeldConstraint")
		weld.Part0 = mainPart
		weld.Part1 = anchor
		weld.Parent = anchor
	end
	anchor.Anchored = false

	local prompt = Instance.new("ProximityPrompt")
	prompt.ActionText = "Store in Drill"
	prompt.ObjectText = item.Name
	prompt.HoldDuration = 0.5
	prompt.MaxActivationDistance = 20
	prompt.RequiresLineOfSight = false
	prompt.Parent = anchor

	return anchor, prompt
end

local function findPlayerDrill(player: Player): Model?
	local vehiclesFolder = workspace:FindFirstChild("SpawnedVehicles")
	local searchTargets = vehiclesFolder and vehiclesFolder:GetChildren() or workspace:GetChildren()
	for _, obj in ipairs(searchTargets) do
		if obj:IsA("Model") and obj:GetAttribute("Owner") == player.UserId
			and string.find(string.lower(obj.Name), "drill") then
			return obj
		end
	end
	return nil
end

local function popupOnClient(player: Player, name: string)
	local gui = player:FindFirstChild("PlayerGui")
	if not gui then return end
	local template = ReplicatedStorage:FindFirstChild("PickupPopupGui")
	if not template then return end
	local popup = template:Clone()
	local label = popup:FindFirstChild("ItemNameText", true)
	if label and label:IsA("TextLabel") then
		label.Text = "+ " .. name
		label.Rotation = -8
		TweenService:Create(label,
			TweenInfo.new(0.06, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, 3, true),
			{ Rotation = 8 }):Play()
		task.delay(0.4, function() if label then label.Rotation = 0 end end)
	end
	local sfx = popup:FindFirstChild("PickupSound", true)
	if sfx and sfx:IsA("Sound") then sfx:Play() end
	popup.Parent = gui
	Debris:AddItem(popup, 2)
end

-- Forward decl
local spawnSingle: (biomeCenter: Vector3, stage: number, x: number?, z: number?, forceRarity: string?) -> ()

local function bindPromptToDrill(item: Model | BasePart, prompt: ProximityPrompt, mainPart: BasePart?, distanceToFeet: number)
	prompt.Triggered:Connect(function(player)
		local drill = findPlayerDrill(player)
		if not drill then return end
		local dropzone = drill:FindFirstChild("Dropzone", true)
		if not (dropzone and dropzone:IsA("BasePart")) then return end

		local count = 0
		for _, stored in ipairs(dropzone:GetChildren()) do
			if stored:GetAttribute("SourceFolder") then count += 1 end
		end

		local leaderstats = player:FindFirstChild("leaderstats")
		local rebirthsValue = leaderstats and leaderstats:FindFirstChild("Rebirths")
		local rebirths = (rebirthsValue and rebirthsValue.Value) or 0
		local capacity = EconomyConfig.GetDrillCapacity(rebirths)
		if count >= capacity then
			drillFullEvent:FireClient(player)
			return
		end

		prompt.Enabled = false
		item.Parent = dropzone
		popupOnClient(player, item.Name)

		if mainPart then
			for _, p in ipairs(item:GetDescendants()) do
				if p:IsA("BasePart") and p ~= mainPart then
					local w = Instance.new("WeldConstraint")
					w.Part0 = mainPart; w.Part1 = p; w.Parent = mainPart
				end
			end
		end

		anchorAll(item, false)

		local rX = (math.random() - 0.5) * (dropzone.Size.X * 0.8)
		local rZ = (math.random() - 0.5) * (dropzone.Size.Z * 0.8)
		local dY = (dropzone.Size.Y / 2) + distanceToFeet
		item:PivotTo(dropzone.CFrame * CFrame.new(rX, dY, rZ))

		if mainPart then
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = dropzone; weld.Part1 = mainPart; weld.Parent = mainPart
		end
	end)
end

local function rollRarity(stage: number, forceRarity: string?): string
	if forceRarity then return forceRarity end
	return BrainrotConfig.StageRarity[stage] or "Common"
end

spawnSingle = function(biomeCenter: Vector3, stage: number, specificX: number?, specificZ: number?, forceRarity: string?)
	local templates = getTemplates()
	if not templates or not spawnedFolder then
		-- Templates not yet streamed in from ServerStorage — try again shortly.
		task.delay(1, function() spawnSingle(biomeCenter, stage, specificX, specificZ, forceRarity) end)
		return
	end

	local x = specificX or (biomeCenter.X + (math.random() - 0.5) * BrainrotConfig.SpawnZoneSize)
	local z = specificZ or (biomeCenter.Z + (math.random() - 0.5) * BrainrotConfig.SpawnZoneSize)
	local rarity = rollRarity(stage, forceRarity)

	-- Lucky block chance (skip for Secret / Meme / Primordial / forced)
	local isLucky = false
	if not forceRarity
		and rarity ~= "Secret" and rarity ~= "Meme"
		and math.random(1, 100) <= BrainrotConfig.LuckyBlockChance then
		isLucky = true
	end

	local selectedFolder
	local selectedTemplate

	if isLucky then
		local luckyRoot = templates:FindFirstChild("LuckyBlocks")
		if luckyRoot and luckyRoot:FindFirstChild(rarity) then
			selectedFolder = luckyRoot
			selectedTemplate = luckyRoot:FindFirstChild(rarity)
		else
			isLucky = false
		end
	end

	if not isLucky then
		selectedFolder = pickMutationFolder(rarity)
		if not selectedFolder then return end
		local items = selectedFolder:GetChildren()
		if #items == 0 then return end
		selectedTemplate = items[math.random(1, #items)]
	end

	if not (selectedFolder and selectedTemplate) then return end

	-- Find ground
	local ignore = { spawnedFolder, workspace:FindFirstChild("BaseAnchors") }
	for _, p in ipairs(Players:GetPlayers()) do
		if p.Character then table.insert(ignore, p.Character) end
	end
	local hit = raycastToGround(x, z, biomeCenter.Y, ignore)
	if not hit then
		task.delay(0.1, function() spawnSingle(biomeCenter, stage, specificX, specificZ, forceRarity) end)
		return
	end

	local newItem = selectedTemplate:Clone()
	newItem:SetAttribute("SourceFolder", selectedFolder.Name)
	applyScale(newItem, BrainrotConfig.WorldScalePercent / 100)

	local baseIncome = BrainrotConfig.GetIncome(selectedTemplate.Name, rarity)
	newItem:SetAttribute("BaseIncome", baseIncome)
	newItem:SetAttribute("UpgradeLevel", BrainrotConfig.RollUpgradeLevel())

	if isLucky then
		newItem:SetAttribute("IsLuckyBlock", true)
		newItem:SetAttribute("LuckyBlockRarity", rarity)
		newItem.Name = rarity .. " Lucky Block"
	end

	anchorAll(newItem, true)

	local mainPart = newItem:IsA("BasePart")
		and newItem
		or (newItem.PrimaryPart or newItem:FindFirstChildWhichIsA("BasePart", true))

	local distanceToFeet = getTrueDistanceToFeet(newItem)
	local perfectHeight = hit.Position + Vector3.new(0, distanceToFeet, 0)
	local despawnIn = math.random(BrainrotConfig.MinDespawnTime, BrainrotConfig.MaxDespawnTime)

	newItem:SetAttribute("OriginalPos", perfectHeight)
	newItem:SetAttribute("DespawnTime", os.time() + despawnIn)

	local rot = CFrame.Angles(0, math.rad(math.random(0, 360)), 0)
	newItem:PivotTo(CFrame.new(perfectHeight) * rot)

	IceShell.Wrap(newItem, stage)
	newItem.Parent = spawnedFolder

	-- Lucky-block bob
	if isLucky then
		task.spawn(function()
			local startY = perfectHeight.Y + 2
			local t = 0
			while newItem.Parent == spawnedFolder do
				t = t + RunService.Heartbeat:Wait()
				local floatY = math.sin(t * 3) * 1.5
				newItem:PivotTo(CFrame.new(perfectHeight.X, startY + floatY, perfectHeight.Z) * CFrame.Angles(0, t * 2, 0))
			end
		end)
	end

	-- Idle anim (skip on certain lucky-block variants)
	local skipAnim = isLucky and (rarity == "Common" or rarity == "Rare" or rarity == "Eternal")
	if not skipAnim then playIdleAnim(newItem) end

	-- Prompt
	local _, prompt = buildPrompt(newItem, mainPart)
	bindPromptToDrill(newItem, prompt, mainPart, distanceToFeet)

	-- Despawn + respawn handling
	local isRespawning = false
	local function scheduleRespawn(delaySec: number)
		if isRespawning then return end
		isRespawning = true
		task.delay(delaySec, function() spawnSingle(biomeCenter, stage) end)
	end

	task.delay(despawnIn, function()
		if newItem.Parent == spawnedFolder then newItem:Destroy() end
	end)

	newItem.AncestryChanged:Connect(function(_, newParent)
		if newParent ~= spawnedFolder then
			scheduleRespawn((newParent == nil) and BrainrotConfig.RespawnTime or 0)
		end
	end)
end

function BrainrotSpawner.SpawnInBiome(biomeCenter: Vector3, stage: number)
	local cols, rows = 4, 4
	local cellW = BrainrotConfig.SpawnZoneSize / cols
	local cellD = BrainrotConfig.SpawnZoneSize / rows
	local startX = biomeCenter.X - (BrainrotConfig.SpawnZoneSize / 2)
	local startZ = biomeCenter.Z - (BrainrotConfig.SpawnZoneSize / 2)

	for c = 1, cols do
		for r = 1, rows do
			local cx = startX + (c - 0.5) * cellW
			local cz = startZ + (r - 0.5) * cellD
			local x = cx + (math.random() - 0.5) * (cellW * 0.7)
			local z = cz + (math.random() - 0.5) * (cellD * 0.7)
			spawnSingle(biomeCenter, stage, x, z)
		end
	end
end

function BrainrotSpawner.StartSecretEngine()
	local s9 = PlotConfig.GetStageCenter(9)
	local s10 = PlotConfig.GetStageCenter(10)
	task.spawn(function()
		while true do
			task.wait(BrainrotConfig.SecretIntervalSeconds)
			local pickStage9 = math.random(1, 2) == 1
			local center = pickStage9 and s9 or s10
			local stage = pickStage9 and 9 or 10
			local x = center.X + (math.random() - 0.5) * BrainrotConfig.SpawnZoneSize
			local z = center.Z + (math.random() - 0.5) * BrainrotConfig.SpawnZoneSize
			local t = getTemplates()
			if t and t:FindFirstChild("Secret") then
				secretEvent:FireAllClients()
				spawnSingle(center, stage, x, z, "Secret")
				print("[BrainrotSpawner] Secret spawned (stage " .. stage .. ")")
			end
		end
	end)
end

function BrainrotSpawner.Start()
	for stage = 1, PlotConfig.StageCount do
		BrainrotSpawner.SpawnInBiome(PlotConfig.GetStageCenter(stage), stage)
	end
	BrainrotSpawner.StartSecretEngine()
end

return BrainrotSpawner
