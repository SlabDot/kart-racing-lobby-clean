-- Plot floor upgrades (Floor1 → Floor3, 24 total). Saves bought index per user,
-- restores on rejoin, clears the cloned models when player releases the plot.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local DataStoreService = game:GetService("DataStoreService")
local ServerScriptService = game:GetService("ServerScriptService")

local DataUtil = require(game.ServerScriptService.Lib.DataUtil)
local Format = require(ReplicatedStorage.Shared.Util.Format)
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local PlotRegistry = require(script.Parent.Parent.Plot.PlotRegistry)

local PlotUpgrade = {}

local BASE_PRICE = 500000
local PRICE_MULT = 2.5
local SAVE_DEBOUNCE_SECONDS = 3

local upgradeStore = DataStoreService:GetDataStore("PlotUpgradeData")

local plotsFolder
local plotUpgradesFolder

local buyEvent
local successEvent
local dataFunc

local plotUpgradeIndex = {}
local pendingSave = {}
local purchaseLock = {}

local UPGRADE_ORDER = {}
table.insert(UPGRADE_ORDER, { floor = "Floor1", name = "Upgrade1" })
for i = 1, 10 do table.insert(UPGRADE_ORDER, { floor = "Floor2", name = "Stand" .. i }) end
table.insert(UPGRADE_ORDER, { floor = "Floor2", name = "UpgradeLast" })
for i = 1, 10 do table.insert(UPGRADE_ORDER, { floor = "Floor3", name = "Stand" .. i }) end
table.insert(UPGRADE_ORDER, { floor = "Floor3", name = "UpgradeLast" })

local function getIndex(plotName)
	return plotUpgradeIndex[plotName] or 1
end

local function getUpgradePrice(idx)
	return math.floor(BASE_PRICE * (PRICE_MULT ^ (idx - 1)))
end

local function loadUpgradeIndex(userId)
	local data, ok = DataUtil.safeGet(upgradeStore, "PlotUpgrade_" .. userId)
	return (ok and type(data) == "number") and data or 1
end

local function saveUpgradeIndex(userId, idx)
	DataUtil.safeSet(upgradeStore, "PlotUpgrade_" .. userId, idx)
end

local function scheduleSave(userId, idx)
	if pendingSave[userId] then task.cancel(pendingSave[userId]) end
	pendingSave[userId] = task.delay(SAVE_DEBOUNCE_SECONDS, function()
		pendingSave[userId] = nil
		saveUpgradeIndex(userId, idx)
	end)
end

local function cloneNameFor(info)
	if info.floor == "Floor1" then return info.name end
	return info.floor .. "_" .. info.name
end

local function applyUpgrade(plotName, info)
	if not plotUpgradesFolder then return end
	local plotTemplates = plotUpgradesFolder:FindFirstChild(plotName)
	if not plotTemplates then
		warn("[PlotUpgrade] no template folder for " .. plotName); return
	end
	local floorFolder = plotTemplates:FindFirstChild(info.floor)
	local upgradeModel = floorFolder and floorFolder:FindFirstChild(info.name)
	if not upgradeModel then
		warn(string.format("[PlotUpgrade] missing model %s/%s", info.floor, info.name)); return
	end

	local cloneName = cloneNameFor(info)
	local plot = plotsFolder and plotsFolder:FindFirstChild(plotName)
	if not plot or plot:FindFirstChild(cloneName) then return end

	local clone = upgradeModel:Clone()
	clone.Name = cloneName
	clone.Parent = plot
end

local function restoreUpgrades(plotName, savedIndex)
	for i = 1, savedIndex - 1 do
		if UPGRADE_ORDER[i] then applyUpgrade(plotName, UPGRADE_ORDER[i]) end
	end
end

local function clearPlotUpgrades(plotName)
	if not plotsFolder then return end
	local plot = plotsFolder:FindFirstChild(plotName)
	if not plot then return end
	for _, info in ipairs(UPGRADE_ORDER) do
		local model = plot:FindFirstChild(cloneNameFor(info))
		if model then model:Destroy() end
	end
end

local function getSignGui(plot)
	local sign = plot:FindFirstChild("Sign")
	local union = sign and sign:FindFirstChild("Union")
	return union and union:FindFirstChild("SurfaceGui")
end

local function updateSignGui(plot)
	local sg = getSignGui(plot)
	if not sg then return end
	local upgradeFrame = sg:FindFirstChild("Upgrade")
	if not upgradeFrame then return end
	local levelsFrame = upgradeFrame:FindFirstChild("Levels")
	local priceLabel = upgradeFrame:FindFirstChild("Price")
	local currentLabel = levelsFrame and levelsFrame:FindFirstChild("CurrentLevel")
	local nextLabel = levelsFrame and levelsFrame:FindFirstChild("NextLevel")

	local idx = getIndex(plot.Name)
	local total = #UPGRADE_ORDER
	if idx > total then
		if currentLabel then currentLabel.Text = "LVL " .. total; currentLabel.Visible = true end
		if nextLabel then nextLabel.Text = "LVL MAX"; nextLabel.Visible = true end
		if priceLabel then priceLabel.Text = "MAX"; priceLabel.Visible = true end
		return
	end
	if currentLabel then currentLabel.Text = "LVL " .. (idx - 1); currentLabel.Visible = true end
	if nextLabel then nextLabel.Text = "LVL " .. idx; nextLabel.Visible = true end
	if priceLabel then priceLabel.Text = "$" .. Format.Number(getUpgradePrice(idx)); priceLabel.Visible = true end
end

local function onPlotAssigned(player, plot)
	local savedIndex = loadUpgradeIndex(player.UserId)
	plotUpgradeIndex[plot.Name] = savedIndex
	if savedIndex > 1 then restoreUpgrades(plot.Name, savedIndex) end
	updateSignGui(plot)
end

local function onPlotReleased(player, plot)
	local uid = player.UserId
	local idx = plotUpgradeIndex[plot.Name]
	if pendingSave[uid] then task.cancel(pendingSave[uid]); pendingSave[uid] = nil end
	-- Admin /reset wipes the upgrade datastore directly — don't re-save here or
	-- we'd resurrect the cleared index.
	if idx and not (player:GetAttribute("AdminSkipSave") == true) then
		saveUpgradeIndex(uid, idx)
	end
	clearPlotUpgrades(plot.Name)
	plotUpgradeIndex[plot.Name] = nil
end

local function onBuy(player)
	if purchaseLock[player.UserId] then return end
	purchaseLock[player.UserId] = true

	local plot = PlotRegistry.GetPlot(player.UserId)
	if not plot then purchaseLock[player.UserId] = false; return end

	local idx = getIndex(plot.Name)
	if idx > #UPGRADE_ORDER then purchaseLock[player.UserId] = false; return end

	local price = getUpgradePrice(idx)
	local leaderstats = player:FindFirstChild("leaderstats")
	local money = leaderstats and leaderstats:FindFirstChild("Cash")
	if not money or money.Value < price then
		purchaseLock[player.UserId] = false
		return
	end

	money.Value -= price
	applyUpgrade(plot.Name, UPGRADE_ORDER[idx])
	plotUpgradeIndex[plot.Name] = idx + 1
	updateSignGui(plot)
	if successEvent then successEvent:FireClient(player, plot.Name, idx) end

	purchaseLock[player.UserId] = false
	scheduleSave(player.UserId, idx + 1)
end

function PlotUpgrade.Init()
	plotsFolder = workspace:WaitForChild("Plots", 15)
	plotUpgradesFolder = ReplicatedStorage:WaitForChild("PlotUpgrades", 15)
	if not plotsFolder then
		warn("[PlotUpgrade] workspace.Plots missing — plot upgrade disabled")
	end
	if not plotUpgradesFolder then
		warn("[PlotUpgrade] ReplicatedStorage.PlotUpgrades missing — plot upgrade disabled")
	end

	buyEvent = Remotes.BuyPlotUpgrade
	successEvent = Remotes.PlotUpgradeSuccess
	dataFunc = Remotes.GetPlotUpgradeData
end

function PlotUpgrade.Start()
	PlotRegistry.Assigned:Connect(onPlotAssigned)
	PlotRegistry.Released:Connect(onPlotReleased)

	if buyEvent then buyEvent.OnServerEvent:Connect(onBuy) end

	if dataFunc then
		dataFunc.OnServerInvoke = function(player)
			local plot = PlotRegistry.GetPlot(player.UserId)
			if not plot then return nil end
			local idx = getIndex(plot.Name)
			local total = #UPGRADE_ORDER
			if idx > total then return { done = true, plotName = plot.Name } end
			return {
				done = false,
				plotName = plot.Name,
				upgradeIndex = idx,
				total = total,
				price = getUpgradePrice(idx),
				upgradeInfo = UPGRADE_ORDER[idx],
				priceFormatted = "$" .. Format.Number(getUpgradePrice(idx)),
			}
		end
	end

	game:BindToClose(function()
		DataUtil.flushAll(Players:GetPlayers(), function(player)
			local uid = player.UserId
			if pendingSave[uid] then task.cancel(pendingSave[uid]); pendingSave[uid] = nil end
			local plot = PlotRegistry.GetPlot(uid)
			local idx = plot and plotUpgradeIndex[plot.Name]
			if idx then saveUpgradeIndex(uid, idx) end
		end)
	end)

	-- Cmdr admin bindable: set plot upgrade level by userId.
	local bindable = Instance.new("BindableFunction")
	bindable.Name = "SetPlotUpgradeLevel"
	bindable.Parent = ServerScriptService
	bindable.OnInvoke = function(userId, level)
		local total = #UPGRADE_ORDER
		local newIndex
		if level == "max" then
			newIndex = total + 1
		elseif level == "min" or level == "reset" then
			newIndex = 1
		else
			newIndex = math.clamp(math.floor(tonumber(level) or 1), 1, total + 1)
		end

		local player = Players:GetPlayerByUserId(userId)
		if not player then return false, "Player not found" end
		local plot = PlotRegistry.GetPlot(userId)
		if not plot then return false, player.Name .. " has no plot assigned" end

		local oldIndex = getIndex(plot.Name)
		clearPlotUpgrades(plot.Name)
		plotUpgradeIndex[plot.Name] = newIndex
		restoreUpgrades(plot.Name, newIndex)
		updateSignGui(plot)
		scheduleSave(userId, newIndex)

		local label = newIndex > total and "MAX" or tostring(newIndex - 1)
		local oldLabel = oldIndex > total and "MAX" or tostring(oldIndex - 1)
		return true, string.format("%s — PlotUpgrade: lvl %s → lvl %s", player.Name, oldLabel, label)
	end
end

return PlotUpgrade
