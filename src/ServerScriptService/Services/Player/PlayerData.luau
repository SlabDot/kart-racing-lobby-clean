-- Core player save: leaderstats, Upgrades, OwnedDrills, inventory restore,
-- offline earnings calculation, BindToClose flush.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local DataStoreService = game:GetService("DataStoreService")

local BrainrotConfig = require(ReplicatedStorage.Shared.Config.BrainrotConfig)
local EconomyConfig = require(ReplicatedStorage.Shared.Config.EconomyConfig)
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local DataUtil = require(game.ServerScriptService.Lib.DataUtil)
local Assets = require(game.ServerScriptService.Lib.Assets)

local PlayerData = {}

local PlayerDataStore = DataStoreService:GetDataStore("GameSave_v2")
local PlotDataStore = DataStoreService:GetDataStore("PlotBrainrotData_V1")
local isSaving = {}

local offlineEvent = Remotes.OfflineEarningsEvent

local DRILL_MULTIPLIERS = EconomyConfig.DrillMultipliers

local function makeFolders(player)
	local upgrades = Instance.new("Folder"); upgrades.Name = "Upgrades"; upgrades.Parent = player
	local stats = Instance.new("Folder"); stats.Name = "leaderstats"; stats.Parent = player
	local owned = Instance.new("Folder"); owned.Name = "OwnedDrills"; owned.Parent = player
	return upgrades, stats, owned
end

local function makeStatValue(parent, className, name, value)
	local v = Instance.new(className)
	v.Name = name
	v.Value = value
	v.Parent = parent
	return v
end

local function calculateOfflineEarnings(plotData, secondsOffline)
	if type(plotData) ~= "table" or secondsOffline <= 60 then return 0 end

	-- Schema-agnostic walk: handle both V1 flat map and V2 { stands = {...} } shape.
	local stands = plotData.stands
	if type(stands) ~= "table" then stands = plotData end

	local totalIncomePerSec = 0
	for _, record in pairs(stands) do
		if type(record) == "table" and record.baseIncome then
			local mult = BrainrotConfig.GetMutationMultiplier(record.sourceFolder or "Common")
			totalIncomePerSec += EconomyConfig.GetUpgradedIncome(record.baseIncome, mult, record.upgradeLevel or 1)
		end
	end

	if totalIncomePerSec <= 0 then return 0 end
	local validSeconds = math.min(secondsOffline, 43200) -- cap at 12h
	return math.floor(totalIncomePerSec * validSeconds * 0.08)
end

local function restoreInventory(player, data)
	local backpack = player:WaitForChild("Backpack")
	local templates = Assets.WaitForBrainrots(10)
	if not (templates and type(data) == "table" and data.Inventory) then return end

	for _, item in ipairs(data.Inventory) do
		local folder = templates:FindFirstChild(item.Folder) or templates:FindFirstChild("Common")
		local pristine = folder and folder:FindFirstChild(item.Name)
		if not pristine then continue end

		local newTool = Instance.new("Tool")
		newTool.Name = item.Name
		newTool.ToolTip = "Brainrot"
		newTool:SetAttribute("SourceFolder", item.Folder)
		newTool:SetAttribute("UpgradeLevel", item.Level or 1)
		if item.Income then newTool:SetAttribute("BaseIncome", item.Income) end

		local model = pristine:Clone()
		if model:IsA("Model") then model:ScaleTo(model:GetScale() * 0.3)
		elseif model:IsA("BasePart") then model.Size = model.Size * 0.3 end

		local oldUI = model:FindFirstChild("StatsUI", true)
		if oldUI then oldUI:Destroy() end

		local isRawPart = model:IsA("BasePart")
		local handle = isRawPart and model or (model:FindFirstChild("Handle") or model:FindFirstChild("Mesh") or model.PrimaryPart or model:FindFirstChildWhichIsA("BasePart"))
		if handle then
			handle.Name = "Handle"
			handle.CanCollide = false
			handle.Anchored = false
			for _, v in ipairs(handle:GetChildren()) do
				if v:IsA("WeldConstraint") then v:Destroy() end
			end
		end

		if isRawPart then
			model.Parent = newTool
		else
			for _, child in ipairs(model:GetChildren()) do child.Parent = newTool end
			model:Destroy()
		end

		local anim = Assets.GetCarryAnimation()
		if anim then anim:Clone().Parent = newTool end
		newTool.Parent = backpack
	end
end

local function onPlayerAdded(player)
	local upgrades, stats, owned = makeFolders(player)

	local money = makeStatValue(stats, "NumberValue", "Cash", 0)
	local rebirths = makeStatValue(stats, "IntValue", "Rebirths", 0)
	local level = makeStatValue(upgrades, "IntValue", "BaseLevel", 1)
	local drillSpeed = makeStatValue(upgrades, "NumberValue", "DrillSpeed", 15)
	local strengthLevel = makeStatValue(upgrades, "IntValue", "StrengthLevel", 1)
	local equippedDrill = makeStatValue(player, "StringValue", "EquippedDrill", "DrillVehicle_BasicBit")
	local drillMultiplier = makeStatValue(upgrades, "NumberValue", "DrillMultiplier", 1)

	local saved, ok = DataUtil.safeGet(PlayerDataStore, tostring(player.UserId))
	local offlineCashEarned = 0

	if ok and type(saved) == "table" then
		money.Value = saved.Cash or saved.Money or 0
		rebirths.Value = saved.Rebirths or 0
		level.Value = saved.BaseLevel or 1
		drillSpeed.Value = saved.DrillSpeed or 15
		strengthLevel.Value = saved.StrengthLevel or 1
		equippedDrill.Value = saved.EquippedDrill or "DrillVehicle_BasicBit"
		drillMultiplier.Value = DRILL_MULTIPLIERS[equippedDrill.Value] or 1

		for _, drillName in ipairs(saved.OwnedDrills or { "DrillVehicle_BasicBit" }) do
			local v = Instance.new("BoolValue"); v.Name = drillName; v.Parent = owned
		end

		if saved.LastSaveTime then
			local plotData, plotOk = DataUtil.safeGet(PlotDataStore, "Player_" .. player.UserId)
			if plotOk and plotData then
				offlineCashEarned = calculateOfflineEarnings(plotData, os.time() - saved.LastSaveTime)
				if offlineCashEarned > 0 then
					money.Value += offlineCashEarned
				end
			end
		end
	else
		money.Value = 10000
		local v = Instance.new("BoolValue"); v.Name = "DrillVehicle_BasicBit"; v.Parent = owned
	end

	player:SetAttribute("MoneyReady", true)

	task.spawn(function() restoreInventory(player, saved) end)

	if offlineCashEarned > 0 then
		task.delay(4, function()
			if player.Parent then offlineEvent:FireClient(player, offlineCashEarned) end
		end)
	end
end

local function savePlayerData(player)
	if isSaving[player.UserId] then return end
	isSaving[player.UserId] = true

	local upgrades = player:FindFirstChild("Upgrades")
	local stats = player:FindFirstChild("leaderstats")
	local owned = player:FindFirstChild("OwnedDrills")
	local equipped = player:FindFirstChild("EquippedDrill")
	if not (upgrades and stats and owned and equipped) then
		isSaving[player.UserId] = false
		return
	end

	local dataToSave = {
		Cash = stats.Cash.Value,
		Rebirths = stats.Rebirths.Value,
		BaseLevel = upgrades.BaseLevel.Value,
		DrillSpeed = upgrades.DrillSpeed.Value,
		StrengthLevel = upgrades.StrengthLevel.Value,
		EquippedDrill = equipped.Value,
		OwnedDrills = {},
		Inventory = {},
		LastSaveTime = os.time(),
	}

	for _, drill in ipairs(owned:GetChildren()) do
		table.insert(dataToSave.OwnedDrills, drill.Name)
	end

	local function saveTools(container)
		if not container then return end
		for _, item in ipairs(container:GetChildren()) do
			if item:IsA("Tool") and item:GetAttribute("SourceFolder") then
				table.insert(dataToSave.Inventory, {
					Name = item.Name,
					Folder = item:GetAttribute("SourceFolder"),
					Income = item:GetAttribute("BaseIncome"),
					Level = item:GetAttribute("UpgradeLevel") or 1,
				})
			end
		end
	end

	saveTools(player:FindFirstChild("Backpack"))
	if player.Character then saveTools(player.Character) end

	DataUtil.safeSet(PlayerDataStore, tostring(player.UserId), dataToSave)
	isSaving[player.UserId] = false
end

function PlayerData.Init() end

function PlayerData.Start()
	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(savePlayerData)
	for _, p in ipairs(Players:GetPlayers()) do task.spawn(onPlayerAdded, p) end

	game:BindToClose(function()
		DataUtil.flushAll(Players:GetPlayers(), savePlayerData)
	end)
end

return PlayerData
