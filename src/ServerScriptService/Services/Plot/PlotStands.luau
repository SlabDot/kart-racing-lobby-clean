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
local StealBrainrot = require(script.Parent.Parent.Economy.StealBrainrot)

local PlotStands = {}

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

-- Search every rarity folder for a template by name. Used as a recovery
-- path when the saved sourceFolder doesn't match where the template actually
-- lives — falling back blindly to "Common" was producing the wrong visual
-- whenever a Common brainrot happened to share a name with one from another
-- rarity.
local function findTemplateAnywhere(toolName: string): (Instance?, string?)
	local brainrots = Assets.Brainrots()
	if not brainrots then return nil, nil end
	for _, folder in ipairs(brainrots:GetChildren()) do
		if folder:IsA("Folder") then
			local tpl = folder:FindFirstChild(toolName)
			if tpl then return tpl, folder.Name end
		end
	end
	return nil, nil
end

local function placeBrainrot(station: Station, toolName: string, sourceFolder: string, baseIncome: number, level: number)
	-- Look up the template live each call. Caching the Brainrots folder at Init
	-- time is fragile: if ServerStorage hasn't finished streaming the templates
	-- within the 10s wait, the cached reference is nil/stale and every restore
	-- silently no-ops — which manifests as "invisible" brainrots on rejoin.
	local folder = Assets.GetBrainrotFolder(sourceFolder)
	local template = folder and folder:FindFirstChild(toolName)

	if not template then
		-- Cross-folder recovery. Logs what we were looking for so the user
		-- can see when the persisted sourceFolder is stale/wrong vs. when
		-- the brainrot has actually been renamed or moved.
		local found, foundFolder = findTemplateAnywhere(toolName)
		if found then
			warn(string.format("[PlotStands] template '%s' not in '%s' — recovered from '%s' (uid=%d, stand=%s)",
				toolName, tostring(sourceFolder), foundFolder, station.owner.UserId, station.stand.Name))
			template = found
			sourceFolder = foundFolder  -- update so subsequent persistence saves the corrected folder
		end
	end

	if not template then
		warn(string.format("[PlotStands] place FAILED for %s (sourceFolder=%s, uid=%d, stand=%s) — template not found anywhere",
			toolName, tostring(sourceFolder), station.owner.UserId, station.stand.Name))
		return false
	end

	print(string.format("[PlotStands] placing %s on %s (sourceFolder=%s, income=%d, level=%d, uid=%d)",
		toolName, station.stand.Name, sourceFolder, baseIncome, level, station.owner.UserId))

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

	-- Anchor the root too — GetDescendants doesn't include `display` itself,
	-- so single-BasePart templates would otherwise stay unanchored and fall
	-- between parenting and PivotTo.
	if display:IsA("BasePart") then
		display.Anchored, display.CanCollide, display.CanTouch = true, false, false
	end
	for _, d in ipairs(display:GetDescendants()) do
		if d:IsA("BasePart") then d.Anchored, d.CanCollide, d.CanTouch = true, false, false end
	end

	-- Pivot BEFORE parenting so the brainrot never replicates at the template's
	-- original (far-away) CFrame, even for a frame.
	local distance = getTrueDistanceToFeet(display)
	local yOffset = (standPad.Size.Y / 2) + distance
	display:PivotTo(standPad.CFrame * CFrame.new(0, yOffset, 0))
	display.Parent = stand

	-- Idle anim
	local ctrl = display:FindFirstChildWhichIsA("AnimationController", true) or display:FindFirstChildWhichIsA("Humanoid", true)
	if ctrl then
		local animator = ctrl:FindFirstChildOfClass("Animator") or Instance.new("Animator", ctrl)
		local anim = display:FindFirstChildWhichIsA("Animation", true)
		if anim then animator:LoadAnimation(anim):Play() end
	end

	-- Pickup / steal prompt. Single ProximityPrompt server-side; the client
	-- module Modules/UI/PromptText.luau swaps ActionText based on whether the
	-- local player is the owner (via the OwnerId attribute we set below).
	local pickupHost = display.PrimaryPart or display:FindFirstChildWhichIsA("BasePart")
	if pickupHost then
		local pickup = Instance.new("ProximityPrompt")
		pickup.ActionText = "Pick Up"  -- client overrides to "Steal" for non-owners
		pickup.ObjectText = toolName
		pickup.HoldDuration = 0          -- bumped to 1.5s by client for non-owners
		pickup.MaxActivationDistance = 10
		pickup:SetAttribute("OwnerId", station.owner.UserId)
		pickup:SetAttribute("PromptKind", "PlotStand")
		pickup.Parent = pickupHost

		-- Extracted so both pickup (owner) and steal (non-owner) reuse the
		-- exact same transfer flow — only the destination Backpack differs.
		local function performTake(picker: Player)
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

			station.income = 0
			station.placedItemName = nil
			station.sourceFolder = nil
			station.baseIncome = nil
			station.upgradeLevel = 1
			syncStationToPersistence(station)

			placePrompt.Enabled = true
		end

		station.maid:Give(pickup.Triggered:Connect(function(picker: Player)
			if picker == station.owner then
				print(string.format("[PlotStands] %s picked up own %s", picker.Name, toolName))
				performTake(picker)
				return
			end

			-- Non-owner: route through the Robux steal flow. Determine the
			-- tier from the brainrot's rarity, stamp the target, and ask the
			-- client to open the Robux prompt.
			local tier = StealBrainrot.RarityToTier(sourceFolder)
			if not tier then
				warn(string.format("[PlotStands] cannot steal %s — unknown rarity '%s'",
					toolName, tostring(sourceFolder)))
				return
			end
			local productId = StealBrainrot.TIER_PRODUCT_IDS[tier]
			if not productId then return end

			StealBrainrot.SetTarget(picker, {
				stand = stand,
				display = display,
				toolName = toolName,
				sourceFolder = sourceFolder,
				baseIncome = baseIncome,
				upgradeLevel = station.upgradeLevel,
				victimUserId = station.owner.UserId,
			})
			print(string.format("[PlotStands] %s wants to steal %s (%s) from %s — prompting tier %d (productId=%d)",
				picker.Name, toolName, sourceFolder, station.owner.Name, tier, productId))
			Remotes.OpenStealPrompt:FireClient(picker, productId)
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
	-- Tag for the client-side visibility filter — only the plot owner should
	-- see the "Place" prompt; non-owners get it disabled locally.
	placePrompt:SetAttribute("OwnerId", owner.UserId)
	placePrompt:SetAttribute("PromptKind", "PlotStandPlace")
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
	-- placeBrainrot writes the real cash, not 0. Retry until templates are
	-- available — on rejoin we may race ServerStorage streaming, and giving up
	-- silently leaves the stand empty until the player picks/places again.
	local saved = PlotPersistence.GetStand(owner.UserId, stand.Name)
	if saved then
		station.cash = saved.cash or 0
		if station.earningsLabel then station.earningsLabel.Text = "$" .. Format.Number(station.cash) end
		task.spawn(function()
			local attempts = 0
			while stations[stand] == station and not station.placedItemName do
				if placeBrainrot(station, saved.toolName, saved.sourceFolder, saved.baseIncome, saved.upgradeLevel) then
					return
				end
				attempts += 1
				if attempts > 60 then
					warn(string.format("[PlotStands] gave up restoring %s/%s for uid=%d after %d attempts",
						saved.sourceFolder, saved.toolName, owner.UserId, attempts))
					return
				end
				task.wait(1)
			end
		end)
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
	-- Kick off the wait so Assets logs a warning early if templates are missing,
	-- but don't store the result — placeBrainrot does a live lookup each call.
	task.spawn(Assets.WaitForBrainrots, 30)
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

function PlotStands.DetachPlayer(userId: number, skipSave: boolean?)
	local list = playerStations[userId]
	if not list then return end
	for _, station in ipairs(list) do
		if not skipSave then syncStationToPersistence(station) end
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
