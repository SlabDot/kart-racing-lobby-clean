-- Pay-to-steal mechanic. Two paths into Execute:
--   • Targeted: PlotStands.luau stamps a pending target (specific brainrot on
--     a specific stand) before firing OpenStealPrompt to open the Robux UI.
--     On purchase, Execute consumes that target.
--   • Random fallback: if no target is pending when the receipt fires (e.g.
--     player bought a Steal Tier directly from the Robux shop UI), Execute
--     scans all other plots and picks a random eligible brainrot.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local BrainrotConfig = require(ReplicatedStorage.Shared.Config.BrainrotConfig)
local PlotRegistry = require(script.Parent.Parent.Plot.PlotRegistry)
local Assets = require(game.ServerScriptService.Lib.Assets)

local StealBrainrot = {}

-- Tier → highest rarity (inclusive) the buyer can steal.
local TIER_MAX_RARITY_INDEX = {
	[1] = 1,   -- Common
	[2] = 3,   -- up to Epic
	[3] = 5,   -- up to Mythic
	[4] = 7,   -- up to Celestial
	[5] = 10,  -- up to Primordial (anything)
}

-- Tier → Robux product ID (the inverse of STEAL_TIER_PRODUCTS in ProductHandler).
StealBrainrot.TIER_PRODUCT_IDS = {
	[1] = 3595394514,  -- 19R
	[2] = 3595394559,  -- 59R
	[3] = 3595394612,  -- 99R
	[4] = 3595394678,  -- 299R
	[5] = 3595395445,  -- 399R
}

local RARITY_INDEX = {}
for i, name in ipairs(BrainrotConfig.StageRarity) do
	RARITY_INDEX[name] = i
end
-- "Secret" isn't a spawn stage (not in StageRarity) but it exists as a
-- brainrot folder. Treat it as above-Primordial (highest tier).
RARITY_INDEX["Secret"] = 11

-- Lowest tier whose cap covers the given rarity. Handles three cases:
--   1. Exact match: "Common", "Primordial", "Secret"
--   2. Mutation suffix: "Common Gold" / "Primordial Diamond" → strip suffix
--      and use the base rarity index
--   3. Unknown (typo'd folder, new custom rarity): default to tier 5 so the
--      steal still goes through — punishes the unknown with the max cost
--      but never blocks the player
function StealBrainrot.RarityToTier(sourceFolder: string): number?
	local rIdx = RARITY_INDEX[sourceFolder]
	if not rIdx then
		-- Strip mutation suffix and path separators:
		--   "Primordial Diamond"      → "Primordial"
		--   "Common Gold"             → "Common"
		--   "Secret/Primodial Diamond" → "Secret"
		local prefix = string.match(sourceFolder, "^([^%s/]+)")
		if prefix then rIdx = RARITY_INDEX[prefix] end
	end
	if not rIdx then
		warn(string.format("[StealBrainrot] unknown rarity '%s' — defaulting to tier 5", sourceFolder))
		return 5
	end
	for tier = 1, 5 do
		if rIdx <= TIER_MAX_RARITY_INDEX[tier] then return tier end
	end
	return 5
end

-- ── Pending targets ─────────────────────────────────────────────────────────
-- After a non-owner triggers a steal prompt, we stash the brainrot's info so
-- the eventual Robux receipt knows exactly what to take. Times out after 60s
-- so an abandoned purchase doesn't lock the next steal attempt.

local TARGET_TTL = 60
local pendingTargets = {}  -- [userId] = { kind, ..., expiresAt }

-- kind = "stand" — display is a brainrot model parented to a plot stand
-- kind = "held"  — tool is a Tool currently in the victim's character or backpack
function StealBrainrot.SetTarget(player, info)
	pendingTargets[player.UserId] = {
		kind = info.kind or "stand",
		stand = info.stand,
		display = info.display,
		tool = info.tool,
		instance = info.instance,  -- for kind == "dropzone"
		toolName = info.toolName,
		sourceFolder = info.sourceFolder,
		baseIncome = info.baseIncome,
		upgradeLevel = info.upgradeLevel,
		victimUserId = info.victimUserId,
		expiresAt = os.clock() + TARGET_TTL,
	}
	print(string.format("[StealBrainrot] target set (%s): %s wants to steal %s (%s) from uid=%d",
		info.kind or "stand", player.Name, info.toolName, info.sourceFolder, info.victimUserId))
end

function StealBrainrot.GetTarget(player)
	local t = pendingTargets[player.UserId]
	if not t then return nil end
	if os.clock() > t.expiresAt then
		pendingTargets[player.UserId] = nil
		return nil
	end
	return t
end

function StealBrainrot.ClearTarget(player)
	pendingTargets[player.UserId] = nil
end

-- ── Tool construction ───────────────────────────────────────────────────────

local function buildToolFromTemplate(template, name, sourceFolder, baseIncome, upgradeLevel)
	local tool = Instance.new("Tool")
	tool.Name = name
	tool.ToolTip = "Stolen!"
	tool:SetAttribute("SourceFolder", sourceFolder)
	tool:SetAttribute("BaseIncome", baseIncome)
	if upgradeLevel then tool:SetAttribute("UpgradeLevel", upgradeLevel) end

	local model = template:Clone()
	if model:IsA("Model") then model:ScaleTo(model:GetScale() * 0.3)
	elseif model:IsA("BasePart") then model.Size = model.Size * 0.3 end

	local isRawPart = model:IsA("BasePart")
	local handle = isRawPart and model or (
		model:FindFirstChild("Handle")
		or model:FindFirstChild("Mesh")
		or model.PrimaryPart
		or model:FindFirstChildWhichIsA("BasePart")
	)
	if handle then
		handle.Name = "Handle"
		handle.CanCollide = false
		handle.Anchored = false
		for _, v in ipairs(handle:GetChildren()) do
			if v:IsA("WeldConstraint") then v:Destroy() end
		end
	end
	if isRawPart then
		model.Parent = tool
	else
		for _, child in ipairs(model:GetChildren()) do child.Parent = tool end
		model:Destroy()
	end

	local anim = Assets.GetCarryAnimation()
	if anim then anim:Clone().Parent = tool end
	return tool
end

-- ── Execute paths ───────────────────────────────────────────────────────────

local function grantToolToBackpack(buyer, sourceFolder, name, baseIncome, upgradeLevel)
	local folder = Assets.GetBrainrotFolder(sourceFolder)
	local template = folder and folder:FindFirstChild(name)
	if not template then
		warn(string.format("[StealBrainrot] missing template %s/%s — credit lost", sourceFolder, name))
		return false
	end
	local backpack = buyer:FindFirstChild("Backpack")
	if not backpack then return false end
	local tool = buildToolFromTemplate(template, name, sourceFolder, baseIncome, upgradeLevel)
	tool.Parent = backpack
	return true
end

local function executeTargeted(buyer, target)
	local victim = Players:GetPlayerByUserId(target.victimUserId)

	if target.kind == "held" then
		-- The original Tool itself transfers — preserves attributes (income,
		-- upgrade level, mutations) without rebuilding from template.
		if not (target.tool and target.tool.Parent) then
			warn(string.format("[StealBrainrot] held target %s expired — already used/dropped",
				target.toolName))
			return false
		end
		local backpack = buyer:FindFirstChild("Backpack")
		if not backpack then return false end
		target.tool.Parent = backpack
		print(string.format("[StealBrainrot] %s stole %s (%s) from %s (HELD)",
			buyer.Name, target.toolName, target.sourceFolder,
			victim and victim.Name or ("uid=" .. tostring(target.victimUserId))))
		return true
	end

	if target.kind == "dropzone" then
		-- A brainrot sitting in the victim's drill Dropzone. Destroy the
		-- original instance (so autoDeposit doesn't also hand it back to
		-- them) and build a fresh Tool for the buyer from the template.
		if not (target.instance and target.instance.Parent) then
			warn(string.format("[StealBrainrot] dropzone target %s expired — drill despawned/deposited",
				target.toolName))
			return false
		end
		target.instance:Destroy()
		local ok = grantToolToBackpack(buyer, target.sourceFolder, target.toolName,
			target.baseIncome, target.upgradeLevel)
		if not ok then return false end
		print(string.format("[StealBrainrot] %s stole %s (%s) from %s (DRILL DROPZONE)",
			buyer.Name, target.toolName, target.sourceFolder,
			victim and victim.Name or ("uid=" .. tostring(target.victimUserId))))
		return true
	end

	-- kind == "stand": display is still on the victim's plot
	if not (target.display and target.display.Parent) then
		warn(string.format("[StealBrainrot] stand target %s expired before purchase — refunded",
			target.toolName))
		return false
	end

	target.display:Destroy()
	local ok = grantToolToBackpack(buyer, target.sourceFolder, target.toolName,
		target.baseIncome, target.upgradeLevel)
	if not ok then return false end

	print(string.format("[StealBrainrot] %s stole %s (%s) from %s (STAND)",
		buyer.Name, target.toolName, target.sourceFolder,
		victim and victim.Name or ("uid=" .. tostring(target.victimUserId))))
	return true
end

local function executeRandom(buyer, tier)
	local maxIndex = TIER_MAX_RARITY_INDEX[tier]
	if not maxIndex then return false end

	local otherCount, plotCount, candidates = 0, 0, {}
	for _, otherPlayer in ipairs(Players:GetPlayers()) do
		if otherPlayer ~= buyer then
			otherCount += 1
			local plot = PlotRegistry.GetPlot(otherPlayer.UserId)
			if plot then
				plotCount += 1
				for _, descendant in ipairs(plot:GetDescendants()) do
					local sourceFolder = descendant:GetAttribute("SourceFolder")
					local baseIncome = descendant:GetAttribute("BaseIncome")
					local rIdx = sourceFolder and RARITY_INDEX[sourceFolder]
					if sourceFolder and baseIncome and rIdx and rIdx <= maxIndex then
						table.insert(candidates, { instance = descendant, victim = otherPlayer })
					end
				end
			end
		end
	end

	print(string.format(
		"[StealBrainrot] random scan: %d other players, %d with plots, %d eligible (maxRarity=%s)",
		otherCount, plotCount, #candidates, BrainrotConfig.StageRarity[maxIndex] or "?"
	))

	if #candidates == 0 then
		warn(string.format("[StealBrainrot] no eligible victims for %s at tier %d", buyer.Name, tier))
		return false
	end

	local pick = candidates[math.random(1, #candidates)]
	local instance = pick.instance
	local sourceFolder = instance:GetAttribute("SourceFolder")
	local baseIncome = instance:GetAttribute("BaseIncome")
	local upgradeLevel = instance:GetAttribute("UpgradeLevel")
	local name = instance.Name

	instance:Destroy()

	local ok = grantToolToBackpack(buyer, sourceFolder, name, baseIncome, upgradeLevel)
	if not ok then return false end

	print(string.format("[StealBrainrot] %s stole %s (%s) from %s (RANDOM)",
		buyer.Name, name, sourceFolder, pick.victim.Name))
	return true
end

function StealBrainrot.Execute(buyer, tier)
	print(string.format("[StealBrainrot] Execute: buyer=%s tier=%d", buyer.Name, tier))

	local target = StealBrainrot.GetTarget(buyer)
	if target then
		StealBrainrot.ClearTarget(buyer)
		return executeTargeted(buyer, target)
	end
	return executeRandom(buyer, tier)
end

function StealBrainrot.Init() end
function StealBrainrot.Start()
	-- Garbage-collect targets for players who leave mid-purchase.
	Players.PlayerRemoving:Connect(function(player)
		pendingTargets[player.UserId] = nil
	end)
end

return StealBrainrot
