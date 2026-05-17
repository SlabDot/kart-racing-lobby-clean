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

local Config    = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))
local Remotes   = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))
local LootTable = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("LootTable"))

local PickupService = {}

local context = {}      -- { podiumForPlayer, getPlayerState, pushSnapshot }
local liveOrbs = {}     -- [podiumIndex] = { orb, orb, ... }

-- Server-side registry of orbs keyed by stable OrbId attribute. The client
-- detects proximity locally (its Little Legend is client-driven anchored;
-- the server never sees it walk) and fires PickupOrb(orbId). We resolve
-- here and apply the outcome with full server authority.
local orbsById = {}     -- [orbId] = { orb, podium, tier, outcome }
local nextOrbId = 0
local function newOrbId()
	nextOrbId = nextOrbId + 1
	return nextOrbId
end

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
	-- Crystal look: wedge shape + neon inner glow + point light
	local model = Instance.new("Model")
	model.Name = "LootOrb_" .. tier.name

	-- Outer crystal shard (wedge, slightly transparent)
	local s = tier.size
	local crystal = Instance.new("Part")
	crystal.Name = "Crystal"
	crystal.Anchored = true
	crystal.CanCollide = false
	crystal.CanQuery  = false
	crystal.CanTouch  = true
	crystal.Shape = Enum.PartType.Ball
	crystal.Size = Vector3.new(s * 0.9, s * 1.3, s * 0.9)
	crystal.Material = Enum.Material.Glass
	crystal.Color = tier.color
	crystal.Transparency = 0.35
	crystal.CastShadow = false
	crystal.CFrame = CFrame.new(worldPos) * CFrame.Angles(0, math.rad(45), 0)
	crystal.Parent = model
	model.PrimaryPart = crystal

	-- Inner neon core
	local core = Instance.new("Part")
	core.Name = "Core"
	core.Anchored = true
	core.CanCollide = false
	core.CanQuery  = false
	core.CanTouch  = false
	core.Shape = Enum.PartType.Ball
	core.Size = Vector3.new(s * 0.45, s * 0.45, s * 0.45)
	core.Material = Enum.Material.Neon
	core.Color = tier.color
	core.Transparency = 0
	core.CastShadow = false
	core.CFrame = CFrame.new(worldPos)
	core.Parent = model

	-- Point light for ambient glow
	local light = Instance.new("PointLight")
	light.Brightness = 2
	light.Range = 10
	light.Color = tier.color
	light.Parent = core

	-- Spinning + bobbing tween on the outer crystal
	local topPos    = CFrame.new(worldPos + Vector3.new(0, 0.6, 0)) * CFrame.Angles(0, math.rad(45 + 180), 0)
	local bottomPos = CFrame.new(worldPos) * CFrame.Angles(0, math.rad(45), 0)
	local bob = TweenService:Create(crystal,
		TweenInfo.new(1.1, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
		{ CFrame = topPos })
	local bobCore = TweenService:Create(core,
		TweenInfo.new(1.1, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
		{ CFrame = CFrame.new(worldPos + Vector3.new(0, 0.6, 0)) })
	bob:Play()
	bobCore:Play()

	return model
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

-- Apply an orb's outcome to a player. Returns (ok, errorMsg). Pulled out
-- of the (now-disabled) Touched handler so the client-driven proximity
-- pickup path can call it with the same semantics.
local function applyPickup(podium, tier, outcome, orb, owner)
	if not orb or not orb.Parent then return false, "gone" end
	if not owner then return false, "no_owner" end
	local state = context.getPlayerState and context.getPlayerState(owner)
	if not state then return false, "no_state" end

	local grantCtx = {
		player = owner,
		podium = podium,
		spawnChampion = context.spawnChampion
			and function(cost) return context.spawnChampion(owner, cost) end
			or nil,
		offerAnvil = context.offerAnvil,
	}

	local ok = outcome.grant(state, grantCtx)
	local touchPart = orb:IsA("Model") and orb.PrimaryPart or orb
	local pos = touchPart and touchPart.Position or orb:GetPivot().Position
	if not ok then
		floatPopup(podium.effectsFolder or podium.model, pos,
			"INVENTORY FULL", Color3.fromRGB(230, 90, 90))
		return false, "bench_full"
	end

	if context.pushSnapshot then context.pushSnapshot(owner) end
	floatPopup(podium.effectsFolder or podium.model, pos,
		outcome.popup(), outcome.popupColor)

	-- Pop the registry entry + destroy the model. Both paths (client
	-- proximity remote, programmatic ClearRoundLoot) call destroyOrb.
	return true
end

-- Strip the orb from registries and destroy. Idempotent.
local function destroyOrb(orb)
	if not orb then return end
	local id = orb:GetAttribute("OrbId")
	if id then orbsById[id] = nil end
	if orb.Parent then orb:Destroy() end
end

local function registerOrb(podium, tier, outcome, orb)
	local id = newOrbId()
	orb:SetAttribute("OrbId", id)
	orb:SetAttribute("OwnerSlot", podium.index)
	-- A pickup radius the client uses for proximity detection; tunable per
	-- tier later if needed.
	orb:SetAttribute("PickupRadius", 4.5)
	orbsById[id] = {
		orb = orb, podium = podium, tier = tier, outcome = outcome,
	}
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

	-- Tier list resolution: callers (RoundManager) pre-roll a shared list so
	-- every player gets the same tier sequence (TFT 14.5+ fairness). If no
	-- list was provided, fall back to a local roll (legacy/ad-hoc callers).
	local tierDefs = {}
	if opts.tiers then
		for _, name in ipairs(opts.tiers) do
			local def = LootTable.TierByName(name)
			if def then table.insert(tierDefs, def) end
		end
	else
		local count = opts.count or LootTable.RollOrbCount(stage)
		for _ = 1, count do
			local tier = LootTable.RollTier(stage)
			if tier then table.insert(tierDefs, tier) end
		end
	end

	liveOrbs[podium.index] = liveOrbs[podium.index] or {}
	local parent = podium.effectsFolder or podium.model

	for _, tier in ipairs(tierDefs) do
		-- Contents (outcome) roll PER PLAYER even with synchronized tiers —
		-- two players can both have Silver orbs but different rolls inside.
		local outcomeKey = LootTable.RollOutcomeKey(tier, stage)
		if outcomeKey then
			local outcome = LootTable.Resolve(outcomeKey)
			if outcome then
				local pos = enemyZoneSpawnPoint(podium)
				local orb = buildOrb(tier, pos)
				registerOrb(podium, tier, outcome, orb)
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
		destroyOrb(orb)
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
	-- Open an Item/Component Anvil picker for the player.
	-- Signature: offerAnvil(player, kind) -> anvilId | nil.
	context.offerAnvil      = opts.offerAnvil

	-- Client-driven pickup. The Little Legend prefab is anchored and the
	-- client writes its CFrame locally (PlayerWalk) — the server never
	-- observes the walk, so a server-side Touched on the orb won't fire.
	-- Instead the client polls proximity and fires PickupOrb(orbId); we
	-- validate ownership here.
	Remotes.Get("PickupOrb").OnServerEvent:Connect(function(player, orbId)
		if type(orbId) ~= "number" then return end
		local entry = orbsById[orbId]
		if not entry or not entry.orb or not entry.orb.Parent then return end
		-- Ownership: the orb is tagged with the owning slot at spawn; only
		-- that slot's player may claim it. Stops a peer from racing into
		-- someone else's loot.
		local pod = context.podiumForPlayer and context.podiumForPlayer(player)
		if not pod or pod.index ~= entry.podium.index then return end
		local ok = applyPickup(entry.podium, entry.tier, entry.outcome, entry.orb, player)
		if ok then
			-- Remove from the per-podium live list too so ClearRoundLoot
			-- doesn't try to re-destroy it.
			local list = liveOrbs[entry.podium.index]
			if list then
				for i, o in ipairs(list) do
					if o == entry.orb then table.remove(list, i); break end
				end
			end
			destroyOrb(entry.orb)
		end
	end)
end

return PickupService
