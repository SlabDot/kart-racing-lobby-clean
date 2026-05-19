-- Stand prompts (Place/Pickup/Collect/Upgrade), income tick, persistence sync,
-- lucky-block unbox flow. One Maid per stand → clean disconnect on plot release.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local BrainrotConfig = require(ReplicatedStorage.Shared.Config.BrainrotConfig)
local EconomyConfig = require(ReplicatedStorage.Shared.Config.EconomyConfig)
local Maid = require(ReplicatedStorage.Shared.Util.Maid)
local Format = require(ReplicatedStorage.Shared.Util.Format)
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local Assets = require(game.ServerScriptService.Lib.Assets)

local PlotPersistence = require(script.Parent.PlotPersistence)
local LuckyBlock = require(script.Parent.Parent.Brainrot.LuckyBlock)

local PlotStands = {}

local templates
local privateEffectEvent = Remotes.PrivateEffectEvent
local upgradeStandEvent = Remotes.UpgradeStand

type Station = {
	plot: Model,
	stand: Instance,
	owner: Player,
	income: number,
	cash: number,
	debounce: boolean,
	earningsLabel: TextLabel?,
	placedItemName: string?,
	sourceFolder: string?,
	baseIncome: number?,
	upgradeLevel: number,
	maid: any,
}

local stations = {}  -- keyed by stand instance
local playerStations = {}

local function getTrueDistanceToFeet(item: Instance): number
	if item:IsA("BasePart") then return item.Size.Y / 2 end
	local dummy = item:Clone()
	for _, p in ipairs(dummy:GetDescendants()) do
		if p:IsA("BasePart") and p.Transparency >= 1 then p:Destroy() end
	end
	local cf, sz = dummy:GetBoundingBox()
	if sz == Vector3.zero then cf, sz = item:GetBoundingBox() end
	local d = dummy:GetPivot().Position.Y - (cf.Position.Y - (sz.Y / 2))
	dummy:Destroy()
	return d
end

local function updateUpgradeGui(stand: Instance, level: number, price: number, isMaxed: boolean)
	local upgradePart = stand:FindFirstChild("Upgrade")
	local sg = upgradePart and upgradePart:FindFirstChild("SurfaceGui")
	if not sg then return end
	sg.Enabled = true
	local frame = sg:FindFirstChild("Upgrade")
	if not frame then return end
	local lv = frame:FindFirstChild("Levels")
	if lv then
		local cu = lv:FindFirstChild("CurrentLevel")
		local nx = lv:FindFirstChild("NextLevel")
		if cu and cu:IsA("TextLabel") then cu.Text = "LVL " .. level end
		if nx and nx:IsA("TextLabel") then nx.Text = isMaxed and "LVL MAX" or "LVL " .. (level + 1) end
	end
	local pr = frame:FindFirstChild("Price")
	if pr and pr:IsA("TextLabel") then
		pr.Text = isMaxed and "MAXED" or ("$" .. Format.Number(price))
	end
end

local function hideUpgradeGui(stand: Instance)
	local upgradePart = stand:FindFirstChild("Upgrade")
	local sg = upgradePart and upgradePart:FindFirstChild("SurfaceGui")
	if sg then sg.Enabled = false end
end

local function syncStationToPersistence(station: Station)
	local uid = station.owner.UserId
	if station.placedItemName and station.sourceFolder and station.baseIncome then
		PlotPersistence.SetStand(uid, station.stand.Name, {
			toolName = station.placedItemName,
			sourceFolder = station.sourceFolder,
			baseIncome = station.baseIncome,
			upgradeLevel = station.upgradeLevel,
			cash = station.cash,
		})
	else
		PlotPersistence.SetStand(uid, station.stand.Name, nil)
	end
end

local function placeBrainrot(station: Station, toolName: string, sourceFolder: string, baseIncome: number, level: number)
	if not templates then return false end

	local folder = templates:FindFirstChild(sourceFolder) or templates:FindFirstChild("Common")
	if not folder then return false end
	local template = folder:FindFirstChild(toolName)
	if not template then return false end

	local stand = station.stand
	local standPad = stand:FindFirstChild("Stand")
	local upgradePart = stand:FindFirstChild("Upgrade")
	local placePart = stand:FindFirstChild("Place")
	local placePrompt = placePart and placePart:FindFirstChildWhichIsA("ProximityPrompt", true)
	if not (standPad and placePrompt) then return false end

	placePrompt.Enabled = false

	station.placedItemName = toolName
	station.sourceFolder = sourceFolder
	station.baseIncome = baseIncome
	station.upgradeLevel = level

	local mutMult = BrainrotConfig.GetMutationMultiplier(sourceFolder)
	station.income = EconomyConfig.GetUpgradedIncome(baseIncome, mutMult, level)

	updateUpgradeGui(stand, level, EconomyConfig.GetUpgradePrice(baseIncome, level), level >= EconomyConfig.MaxUpgradeLevel)

	local display = template:Clone()
	display.Name = toolName
	display:SetAttribute("SourceFolder", sourceFolder)
	display:SetAttribute("BaseIncome", baseIncome)
	display:SetAttribute("UpgradeLevel", level)

	local scaleF = BrainrotConfig.StandScalePercent / 100
	if display:IsA("Model") then display:ScaleTo(display:GetScale() * scaleF)
	elseif display:IsA("BasePart") then display.Size = display.Size * scaleF end

	for _, d in ipairs(display:GetDescendants()) do
		if d:IsA("BasePart") then d.Anchored, d.CanCollide, d.CanTouch = true, false, false end
	end

	display.Parent = stand
	local distance = getTrueDistanceToFeet(display)
	local yOffset = (standPad.Size.Y / 2) + distance
	display:PivotTo(standPad.CFrame * CFrame.new(0, yOffset, 0))

	-- Idle anim
	local ctrl = display:FindFirstChildWhichIsA("AnimationController", true) or display:FindFirstChildWhichIsA("Humanoid", true)
	if ctrl then
		local animator = ctrl:FindFirstChildOfClass("Animator") or Instance.new("Animator", ctrl)
		local anim = display:FindFirstChildWhichIsA("Animation", true)
		if anim then animator:LoadAnimation(anim):Play() end
	end

	-- Pickup prompt
	local pickupHost = display.PrimaryPart or display:FindFirstChildWhichIsA("BasePart")
	if pickupHost then
		local pickup = Instance.new("ProximityPrompt")
		pickup.ActionText = "Pick Up"
		pickup.Parent = pickupHost

		station.maid:Give(pickup.Triggered:Connect(function(picker: Player)
			if picker ~= station.owner then return end
			hideUpgradeGui(stand)

			local pristine: any = template:Clone()
			pristine:ScaleTo(pristine:GetScale() * 0.3)
			local handle = pristine:FindFirstChild("Handle") or pristine:FindFirstChild("Mesh") or pristine.PrimaryPart or pristine:FindFirstChildWhichIsA("BasePart")
			if handle then handle.Name = "Handle"; handle.CanCollide = false; handle.Anchored = false end

			local tool = Instance.new("Tool")
			tool.Name = toolName
			tool:SetAttribute("SourceFolder", sourceFolder)
			tool:SetAttribute("BaseIncome", baseIncome)
			tool:SetAttribute("UpgradeLevel", station.upgradeLevel)

			for _, child in ipairs(pristine:GetChildren()) do child.Parent = tool end
			pristine:Destroy()

			local animScript = Assets.GetCarryAnimation()
			if animScript then animScript:Clone().Parent = tool end

			tool.Parent = picker.Backpack
			display:Destroy()

			-- Clear station
			station.income = 0
			station.placedItemName = nil
			station.sourceFolder = nil
			station.baseIncome = nil
			station.upgradeLevel = 1
			syncStationToPersistence(station)

			placePrompt.Enabled = true
		end))
	end

	syncStationToPersistence(station)
	return true
end

local function handleLuckyBlockTool(station: Station, tool: Tool)
	local luckyRarity = tool:GetAttribute("LuckyBlockRarity") or "Common"
	tool:Destroy()
	local stand = station.stand
	local standPad = stand:FindFirstChild("Stand")
	if not standPad then return end

	local placePart = stand:FindFirstChild("Place")
	local placePrompt = placePart and placePart:FindFirstChildWhichIsA("ProximityPrompt", true)
	if placePrompt then placePrompt.Enabled = false end

	task.spawn(function()
		local winner, targetFolder, _, baseIncome = LuckyBlock.Unbox(station.owner, luckyRarity, standPad)
		if winner and targetFolder and baseIncome then
			placeBrainrot(station, winner, targetFolder, baseIncome, 1)
			privateEffectEvent:FireClient(station.owner, "Place")
		else
			if placePrompt then placePrompt.Enabled = true end
		end
	end)
end

local function setupStand(plot: Model, stand: Instance, owner: Player)
	local placePart = stand:FindFirstChild("Place")
	local placePrompt = placePart and placePart:FindFirstChildWhichIsA("ProximityPrompt", true)
	local collectPart = stand:FindFirstChild("Collect")
	local standPad = stand:FindFirstChild("Stand")
	if not (placePrompt and collectPart and standPad) then return end

	placePrompt.Enabled = true
	placePrompt.RequiresLineOfSight = false
	hideUpgradeGui(stand)

	local collectSg = collectPart:FindFirstChild("SurfaceGui")
	local earningsLabel = collectSg and collectSg:FindFirstChild("Earnings")
	if earningsLabel and earningsLabel:IsA("TextLabel") then earningsLabel.Text = "$0" end

	local station: Station = {
		plot = plot, stand = stand, owner = owner,
		income = 0, cash = 0, debounce = false,
		earningsLabel = earningsLabel and earningsLabel:IsA("TextLabel") and earningsLabel or nil,
		placedItemName = nil, sourceFolder = nil, baseIncome = nil, upgradeLevel = 1,
		maid = Maid.new(),
	}
	stations[stand] = station
	local list = playerStations[owner.UserId]
	if not list then list = {}; playerStations[owner.UserId] = list end
	table.insert(list, station)

	-- Place
	station.maid:Give(placePrompt.Triggered:Connect(function(player: Player)
		if player ~= owner then return end
		local char = player.Character
		if not char then return end
		local tool = char:FindFirstChildOfClass("Tool")
		if not tool or tool:GetAttribute("Placing") then return end
		tool:SetAttribute("Placing", true)

		if tool:GetAttribute("IsLuckyBlock") then
			handleLuckyBlockTool(station, tool)
			return
		end

		local folderName = tool:GetAttribute("SourceFolder") or "Common"
		local baseIncome = tool:GetAttribute("BaseIncome") or BrainrotConfig.GetIncome(tool.Name, folderName)
		local savedLevel = tool:GetAttribute("UpgradeLevel") or 1

		if placeBrainrot(station, tool.Name, folderName, baseIncome, savedLevel) then
			privateEffectEvent:FireClient(player, "Place")
			tool:Destroy()
		else
			tool:SetAttribute("Placing", nil)
		end
	end))

	-- Collect
	station.maid:Give(collectPart.Touched:Connect(function(hit: BasePart)
		if station.debounce then return end
		local player = Players:GetPlayerFromCharacter(hit.Parent)
		if not (player and player == owner and station.cash > 0) then return end
		station.debounce = true
		privateEffectEvent:FireClient(player, "Cash")
		local stats = player:FindFirstChild("leaderstats")
		local cashStat = stats and stats:FindFirstChild("Cash")
		if cashStat then cashStat.Value += station.cash end
		station.cash = 0
		if station.earningsLabel then station.earningsLabel.Text = "$0" end
		syncStationToPersistence(station)
		task.wait(1)
		station.debounce = false
	end))

	-- Cleanup on plot release: reset visuals
	station.maid:Give(function()
		hideUpgradeGui(stand)
		if placePrompt then placePrompt.Enabled = false end
		if station.earningsLabel then station.earningsLabel.Text = "$0" end
		-- Clear any placed display models (those with SourceFolder attribute)
		for _, child in ipairs(stand:GetChildren()) do
			if child:GetAttribute("SourceFolder") then child:Destroy() end
		end
	end)

	-- Restore from persistence. Seed cash BEFORE placeBrainrot so the sync inside
	-- placeBrainrot writes the real cash, not 0.
	local saved = PlotPersistence.GetStand(owner.UserId, stand.Name)
	if saved then
		station.cash = saved.cash or 0
		placeBrainrot(station, saved.toolName, saved.sourceFolder, saved.baseIncome, saved.upgradeLevel)
		if station.earningsLabel then station.earningsLabel.Text = "$" .. Format.Number(station.cash) end
	end
end

local function eachPlotStand(plot: Model, fn: (Instance) -> ())
	for i = 1, 20 do
		local s = plot:FindFirstChild("Stand" .. i)
		if s then fn(s) end
	end
	for _, child in ipairs(plot:GetChildren()) do
		if child.Name:match("^Floor%d+_Stand%d+$") then fn(child) end
	end
end

function PlotStands.Init()
	templates = Assets.WaitForBrainrots()
end

function PlotStands.AttachPlot(player: Player, plot: Model)
	eachPlotStand(plot, function(stand) setupStand(plot, stand, player) end)

	-- Watch for stands added later (PlotUpgradeServer adds Floor%d_Stand%d on upgrade)
	plot.ChildAdded:Connect(function(child)
		if child.Name:match("Stand%d+") and not stations[child] then
			task.wait(0.5)
			if PlotPersistence.Get(player.UserId) then
				setupStand(plot, child, player)
			end
		end
	end)
end

function PlotStands.FlushPlayer(userId: number)
	local list = playerStations[userId]
	if not list then return end
	for _, station in ipairs(list) do syncStationToPersistence(station) end
end

function PlotStands.DetachPlayer(userId: number)
	local list = playerStations[userId]
	if not list then return end
	for _, station in ipairs(list) do
		syncStationToPersistence(station)
		stations[station.stand] = nil
		station.maid:Destroy()
	end
	playerStations[userId] = nil
end

-- Income tick — flushes cash to label, persists periodically.
function PlotStands.Start()
	local persistTimer = 0
	task.spawn(function()
		while task.wait(EconomyConfig.IncomeTickInterval) do
			persistTimer += EconomyConfig.IncomeTickInterval
			local persistThisTick = persistTimer >= 30
			if persistThisTick then persistTimer = 0 end

			for _, station in pairs(stations) do
				if station.income > 0 and station.owner.Parent then
					local stats = station.owner:FindFirstChild("leaderstats")
					local rebirthsValue = stats and stats:FindFirstChild("Rebirths")
					local rebirths = (rebirthsValue and rebirthsValue.Value) or 0
					local mult = EconomyConfig.GetIncomeMultiplier(rebirths, station.owner:GetAttribute("IsVIP") == true)
					station.cash += math.floor(station.income * mult)
					if not station.debounce and station.earningsLabel then
						station.earningsLabel.Text = "$" .. Format.Number(station.cash)
					end
					if persistThisTick then syncStationToPersistence(station) end
				end
			end
		end
	end)

	-- Upgrade handler
	upgradeStandEvent.OnServerEvent:Connect(function(player: Player, standModel: Instance)
		local station = stations[standModel]
		if not station or station.owner ~= player or not station.placedItemName then return end
		if station.upgradeLevel >= EconomyConfig.MaxUpgradeLevel then return end

		local baseIncome = station.baseIncome
		if not baseIncome then return end
		local price = EconomyConfig.GetUpgradePrice(baseIncome, station.upgradeLevel)
		local stats = player:FindFirstChild("leaderstats")
		local cashStat = stats and stats:FindFirstChild("Cash")
		if not (cashStat and cashStat.Value >= price) then return end

		cashStat.Value -= price
		station.upgradeLevel += 1
		local mutMult = BrainrotConfig.GetMutationMultiplier(station.sourceFolder or "Common")
		station.income = EconomyConfig.GetUpgradedIncome(baseIncome, mutMult, station.upgradeLevel)

		local placed = standModel:FindFirstChild(station.placedItemName)
		if placed then placed:SetAttribute("UpgradeLevel", station.upgradeLevel) end

		updateUpgradeGui(standModel, station.upgradeLevel,
			EconomyConfig.GetUpgradePrice(baseIncome, station.upgradeLevel),
			station.upgradeLevel >= EconomyConfig.MaxUpgradeLevel)
		syncStationToPersistence(station)
	end)
end

return PlotStands
