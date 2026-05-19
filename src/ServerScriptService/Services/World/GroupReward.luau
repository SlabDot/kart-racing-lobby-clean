-- Free "67" reward for group members + legacy-tool income clamp (old saves
-- carry an overpowered BaseIncome that's nerfed here).

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local DataStoreService = game:GetService("DataStoreService")
local DataUtil = require(game.ServerScriptService.Lib.DataUtil)
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local Assets = require(game.ServerScriptService.Lib.Assets)
local PlotRegistry = require(script.Parent.Parent.Plot.PlotRegistry)

local GroupReward = {}

local GROUP_ID = 4871238
local REWARD_NAME = "67"
local REWARD_INCOME = 2500  -- between Rare (1000) and Epic (5500) - kept low so it doesn't trivialize early progression
local SOURCE_FOLDER = "Exclusive Rainbow"

local claimedStore = DataStoreService:GetDataStore("GroupRewardsClaimed_V3")
local exclusiveFolder
local rewardEvent

local function isLegacyRewardTool(inst)
	if not inst:IsA("Tool") then return false end
	if inst.Name ~= REWARD_NAME then return false end
	return inst:GetAttribute("SourceFolder") == SOURCE_FOLDER
end

local function clampTool(tool)
	if not isLegacyRewardTool(tool) then return end
	local current = tool:GetAttribute("BaseIncome")
	if current and current > REWARD_INCOME then
		tool:SetAttribute("BaseIncome", REWARD_INCOME)
	end
end

local function clampContainer(container)
	if not container then return end
	for _, child in ipairs(container:GetChildren()) do clampTool(child) end
	container.ChildAdded:Connect(clampTool)
end

local function wirePlayer(player)
	clampContainer(player:FindFirstChild("Backpack") or player:WaitForChild("Backpack", 5))
	clampContainer(player:FindFirstChild("StarterGear") or player:WaitForChild("StarterGear", 5))
	player.CharacterAdded:Connect(function(char) clampContainer(char) end)
	if player.Character then clampContainer(player.Character) end
end

local function hideGroupRewardOnPlot(userId)
	local plot = PlotRegistry.GetPlot(userId)
	if not plot then return end
	local target = plot:FindFirstChild("GroupReward") or plot:FindFirstChild("GroupExhibitionModel")
	if not target then return end
	target:SetAttribute("Claimed", true)
	for _, desc in ipairs(target:GetDescendants()) do
		if desc:IsA("BasePart") or desc:IsA("MeshPart") or desc:IsA("UnionOperation") then
			desc.Transparency = 1
			desc.CanCollide = false
		elseif desc:IsA("ProximityPrompt") or desc:IsA("BillboardGui") or desc:IsA("SurfaceGui") then
			desc.Enabled = false
		end
	end
end

local function buildRewardTool(template)
	local tool = Instance.new("Tool")
	tool.Name = REWARD_NAME
	tool:SetAttribute("SourceFolder", SOURCE_FOLDER)
	tool:SetAttribute("BaseIncome", REWARD_INCOME)

	local clone = template:Clone()
	if clone:IsA("Model") then clone:ScaleTo(clone:GetScale() * 0.3)
	elseif clone:IsA("BasePart") then clone.Size = clone.Size * 0.3 end

	local oldUI = clone:FindFirstChild("StatsUI", true)
	if oldUI then oldUI:Destroy() end

	local isRaw = clone:IsA("BasePart")
	local handle = isRaw and clone or (clone:FindFirstChild("Handle") or clone:FindFirstChild("Mesh") or clone.PrimaryPart or clone:FindFirstChildWhichIsA("BasePart"))
	if handle then
		handle.Name = "Handle"
		handle.CanCollide = false
		handle.Anchored = false
		for _, w in ipairs(handle:GetChildren()) do
			if w:IsA("WeldConstraint") then w:Destroy() end
		end
	end
	if isRaw then
		clone.Parent = tool
	else
		for _, child in ipairs(clone:GetChildren()) do child.Parent = tool end
		clone:Destroy()
	end

	local anim = Assets.GetCarryAnimation()
	if anim then anim:Clone().Parent = tool end
	return tool
end

local function onClaim(player)
	if not rewardEvent then return end
	local backpack = player:FindFirstChild("Backpack")
	local starterGear = player:FindFirstChild("StarterGear")
	if not (backpack and starterGear) then return end

	if not player:IsInGroup(GROUP_ID) then
		rewardEvent:FireClient(player, false, "You must join the group first!")
		return
	end

	local claimed, ok = DataUtil.safeGet(claimedStore, tostring(player.UserId))
	if ok and claimed then
		rewardEvent:FireClient(player, false, "You have already claimed this item!")
		return
	end

	local template = exclusiveFolder and exclusiveFolder:FindFirstChild(REWARD_NAME)
	if not template then
		rewardEvent:FireClient(player, false, "Error: Item missing in storage!")
		return
	end

	DataUtil.safeSet(claimedStore, tostring(player.UserId), true)
	hideGroupRewardOnPlot(player.UserId)

	local tool = buildRewardTool(template)
	tool.Parent = backpack
	tool:Clone().Parent = starterGear
	rewardEvent:FireClient(player, true, "Claimed the " .. REWARD_NAME .. "!")
end

function GroupReward.Init()
	exclusiveFolder = Assets.GetBrainrotFolder(SOURCE_FOLDER)
	rewardEvent = Remotes.GroupRewardEvent
end

function GroupReward.Start()
	Players.PlayerAdded:Connect(wirePlayer)
	for _, p in ipairs(Players:GetPlayers()) do task.spawn(wirePlayer, p) end

	if rewardEvent then rewardEvent.OnServerEvent:Connect(onClaim) end
end

return GroupReward
