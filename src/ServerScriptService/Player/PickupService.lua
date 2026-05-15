--[[
	PickupService — spawns and resolves loot orbs.

	This module is the *runtime* of the loot system: it spawns the visual
	orb, owns the Touched handler, applies the outcome, and plays the
	popup. The data (which tiers exist, what they drop, when they appear)
	lives in ReplicatedStorage/LootData.lua — that's the file to edit when
	tuning loot. The interpreter sits in ServerScriptService/LootTable.lua.

	Lifecycle (driven by RoundManager):
	  SpawnRoundLoot(podium, opts)  — after a combat win
	  ClearRoundLoot(podium)        — at the start of the next combat

	opts:
	  stage  number — passed through to LootTable.RollTier (gates tiers).
	  count  number — how many orbs to drop. Default 2-3.

	A pickup whose grant() returns false (e.g. component on a full bench)
	stays on the board; the player can come back after freeing space.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService      = game:GetService("TweenService")
local Players           = game:GetService("Players")
local ServerScriptService = game:GetService("ServerScriptService")

local Config    = require(ReplicatedStorage:WaitForChild("Config"))
local LootTable = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("LootTable"))

local PickupService = {}

local context = {}      -- { podiumForPlayer, getPlayerState, pushSnapshot }
local liveOrbs = {}     -- [podiumIndex] = { orb, orb, ... }

-- ─── Visuals ─────────────────────────────────────────────────────────────

local function floatPopup(parent, worldPos, text, color)
	local anchor = Instance.new("Part")
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.Transparency = 1
	anchor.Size = Vector3.new(0.2, 0.2, 0.2)
	anchor.CFrame = CFrame.new(worldPos)
	anchor.Parent = parent

	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(180, 36)
	bb.StudsOffset = Vector3.new(0, 1.5, 0)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Parent = anchor

	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Text = text
	label.Font = Enum.Font.GothamBold
	label.TextSize = 24
	label.TextColor3 = color
	label.TextStrokeTransparency = 0.2
	label.Parent = bb

	local rise = TweenService:Create(bb,
		TweenInfo.new(1.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ StudsOffset = Vector3.new(0, 5, 0) })
	local fade = TweenService:Create(label,
		TweenInfo.new(1.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ TextTransparency = 1, TextStrokeTransparency = 1 })
	rise:Play()
	fade:Play()
	task.delay(1.2, function() if anchor.Parent then anchor:Destroy() end end)
end

local function buildOrb(tier, worldPos)
	local part = Instance.new("Part")
	part.Name = "LootOrb_" .. tier.name
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = true
	part.Shape = Enum.PartType.Ball
	part.Size = Vector3.new(tier.size, tier.size, tier.size)
	part.Material = Enum.Material.Neon
	part.Color = tier.color
	part.Transparency = 0.1
	part.CFrame = CFrame.new(worldPos)

	-- Bobbing tween — same animation regardless of tier; only size + color
	-- differ between orbs. Reads at a glance.
	local bob = TweenService:Create(part,
		TweenInfo.new(0.9, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
		{ CFrame = CFrame.new(worldPos + Vector3.new(0, 0.5, 0)) })
	bob:Play()

	return part
end

-- ─── Touched ─────────────────────────────────────────────────────────────

local function ownerSlotOfToucher(toucher)
	local node = toucher
	while node do
		if node.GetAttribute then
			local slot = node:GetAttribute("OwnerSlot")
			if slot then return slot end
		end
		node = node.Parent
	end
	return nil
end

local function ownerForSlot(slotIndex)
	for _, player in ipairs(Players:GetPlayers()) do
		local pod = context.podiumForPlayer and context.podiumForPlayer(player)
		if pod and pod.index == slotIndex then return player end
	end
	return nil
end

local function wireOrb(podium, tier, outcome, orb)
	local connection
	connection = orb.Touched:Connect(function(other)
		if not orb.Parent then return end
		if ownerSlotOfToucher(other) ~= podium.index then return end

		local owner = ownerForSlot(podium.index)
		if not owner then return end
		local state = context.getPlayerState and context.getPlayerState(owner)
		if not state then return end

		-- Build a per-pickup context with the callbacks that champion /
		-- completedItem grants need. Bound to this owner so the grant
		-- function doesn't have to know about player/podium plumbing.
		local grantCtx = {
			player = owner,
			podium = podium,
			spawnChampion = context.spawnChampion
				and function(cost) return context.spawnChampion(owner, cost) end
				or nil,
		}

		local ok = outcome.grant(state, grantCtx)
		if not ok then
			-- Couldn't apply (bench full, etc.). Surface a one-shot popup so
			-- the player knows why; keep the orb so they can come back later.
			floatPopup(podium.effectsFolder or podium.model, orb.Position,
				"INVENTORY FULL", Color3.fromRGB(230, 90, 90))
			return
		end

		if context.pushSnapshot then context.pushSnapshot(owner) end
		floatPopup(podium.effectsFolder or podium.model, orb.Position,
			outcome.popup(), outcome.popupColor)

		connection:Disconnect()
		orb:Destroy()
	end)
end

-- ─── Spawn position ──────────────────────────────────────────────────────

-- TFT: orbs drop in the enemy zone (back rows). We mirror that on each
-- podium's hex board.
local function enemyZoneSpawnPoint(podium)
	local cf = podium.boardCFrame
	if not cf then return Vector3.new() end
	local hexW = Config.Board.HexSize * math.sqrt(3)
	local halfX = (Config.Board.Cols * hexW) / 2 - 2
	local enemyRows = Config.Board.PlayerRowStart
	local rowHeight = Config.Board.HexSize * 1.5
	local zBack  = -((Config.Board.Rows - 1) / 2) * rowHeight
	local zFront = zBack + (enemyRows - 1) * rowHeight
	local localX = (math.random() - 0.5) * 2 * halfX
	local localZ = zBack + math.random() * math.max(0, zFront - zBack)
	return (cf * CFrame.new(localX, 2.5, localZ)).Position
end

-- ─── Public ──────────────────────────────────────────────────────────────

function PickupService.SpawnRoundLoot(podium, opts)
	if not podium or not podium.model then return end
	opts = opts or {}
	local stage = opts.stage or 1
	-- Count is data-driven now: LootData.OrbCountByStage decides how many
	-- orbs a stage drops. Explicit `opts.count` still wins for ad-hoc calls.
	local count = opts.count or LootTable.RollOrbCount(stage)

	liveOrbs[podium.index] = liveOrbs[podium.index] or {}
	local parent = podium.effectsFolder or podium.model

	for _ = 1, count do
		local tier       = LootTable.RollTier(stage)
		local outcomeKey = LootTable.RollOutcomeKey(tier, stage)
		if outcomeKey then
			local outcome = LootTable.Resolve(outcomeKey)
			if outcome then
				local pos = enemyZoneSpawnPoint(podium)
				local orb = buildOrb(tier, pos)
				wireOrb(podium, tier, outcome, orb)
				orb.Parent = parent
				table.insert(liveOrbs[podium.index], orb)
			end
		end
	end
end

function PickupService.ClearRoundLoot(podium)
	if not podium then return end
	local list = liveOrbs[podium.index]
	if not list then return end
	for _, orb in ipairs(list) do
		if orb and orb.Parent then orb:Destroy() end
	end
	liveOrbs[podium.index] = nil
end

function PickupService.Init(opts)
	context.podiumForPlayer = opts.podiumForPlayer
	context.getPlayerState  = opts.getPlayerState
	context.pushSnapshot    = opts.pushSnapshot
	-- Optional callbacks the runtime invokes for `champion` outcomes.
	-- Signature: spawnChampion(player, cost) -> boolean.
	context.spawnChampion   = opts.spawnChampion
end

return PickupService
