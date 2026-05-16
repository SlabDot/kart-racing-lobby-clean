--[[
	AugmentService — augment pick flow + modular kind-based applier system.

	Called by RoundManager when roundDef.kind == "augment". Rolls 3 choices
	of the correct rarity (silver → gold → prismatic across the 3 pick rounds),
	sends them to every alive player via AugmentOffer, waits for picks or
	deadline, then dispatches into the KIND_APPLIERS table.

	═══════════════════════════════════════════════════════════
	  MODULAR DESIGN — adding a new augment needs NO code here.
	═══════════════════════════════════════════════════════════
	  1. Add a def in ReplicatedStorage/Augments.lua with the right `kind`
	     field (and any params the kind needs, e.g. `gold = 15`).
	  2. If the `kind` is already in KIND_APPLIERS below → done.
	  3. If it's a brand-new kind → add one entry to KIND_APPLIERS.

	KIND_APPLIERS signature:
	  function(player, state, def)
	    player  — Roblox Player object
	    state   — PlayerState table (mutable)
	    def     — the augment def from Augments.Defs (for params like def.gold)

	Persistent augment bonuses (stat_ad, gold_per_round, etc.) are stored on
	PlayerState fields that are read by RoundManager / CombatSim at the right
	moment:
	  state.augmentAdBonus   → CombatSim multiplies unit AD at combat start
	  state.augmentAsBonus   → CombatSim multiplies unit AS
	  state.augmentHpBonus   → CombatSim multiplies unit HP
	  state.augmentArmorBonus→ CombatSim adds to armor reduction
	  state.augmentMrBonus   → CombatSim adds to MR reduction
	  state.bonusGoldPerRound → RoundManager adds each round
	  state.freeRerolls       → ShopService consumes before charging 2g
	  state.refreshCostReduction → ShopService subtracts from refresh cost
	  state.extraOrbPerPve    → PickupService spawns extra orbs on PvE wins

	Init must be called once with:
	  pushSnapshot        (player) → nil
	  grantComponent      (player, id|nil) → nil  (nil = random)
	  grantChampionOfCost (player, cost)   → nil
	  grantChampionById   (player, id)     → nil
	  grantCompletedItem  (player)         → nil
--]]

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local Workspace         = game:GetService("Workspace")

local Augments   = require(ReplicatedStorage:WaitForChild("Augments"))
local Config     = require(ReplicatedStorage:WaitForChild("Config"))
local Remotes    = require(ReplicatedStorage:WaitForChild("Remotes"))
local ShopConfig = require(ReplicatedStorage:WaitForChild("ShopConfig"))
local PlayerState = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))

local AugmentOffer = Remotes.Get("AugmentOffer")
local AugmentPick  = Remotes.Get("AugmentPick")

local AugmentService = {}

local ctx      = {}
local pickCount = 0

-- ─── Helpers ─────────────────────────────────────────────────────────────

local function levelUpFromXP(state)
	while state.level < ShopConfig.MaxLevel do
		local need = ShopConfig.XpToNext[state.level]
		if need and state.xp >= need then
			state.xp   = state.xp - need
			state.level = state.level + 1
		else break end
	end
end

local function alivePlayers()
	local out = {}
	for _, p in ipairs(Players:GetPlayers()) do
		local s = PlayerState.Get(p)
		if s and not s.eliminated and s.health > 0 then
			table.insert(out, p)
		end
	end
	return out
end

-- ─── Kind appliers ───────────────────────────────────────────────────────
-- Each function receives (player, state, def). def holds all params from
-- the augment's data entry. Only mutate `state`; call ctx.* for grants.

local KIND_APPLIERS = {}

-- Economy
KIND_APPLIERS.gold = function(player, state, def)
	state.gold = state.gold + (def.gold or 10)
end

KIND_APPLIERS.gold_xp = function(player, state, def)
	state.gold = state.gold + (def.gold or 5)
	state.xp   = state.xp   + (def.xp   or 4)
	levelUpFromXP(state)
end

KIND_APPLIERS.gold_items = function(player, state, def)
	state.gold = state.gold + (def.gold or 5)
	local n = def.items or 1
	for _ = 1, n do
		if ctx.grantComponent then ctx.grantComponent(player, nil) end
	end
end

KIND_APPLIERS.gold_per_round = function(player, state, def)
	state.bonusGoldPerRound = (state.bonusGoldPerRound or 0) + (def.gold or 2)
end

KIND_APPLIERS.xp = function(player, state, def)
	state.xp = state.xp + (def.xp or 8)
	levelUpFromXP(state)
end

KIND_APPLIERS.going_long = function(player, state, def)
	state.noInterest       = true
	state.gold             = state.gold + (def.gold or 13)
	state.bonusXpPerRound  = (state.bonusXpPerRound or 0) + (def.xp_per_round or 4)
end

KIND_APPLIERS.interest_boost = function(player, state, def)
	state.interestCapBoost  = (state.interestCapBoost  or 0) + (def.amount   or 1)
	state.interestBoostRounds = (state.interestBoostRounds or 0) + (def.duration or 3)
end

-- Items
KIND_APPLIERS.components = function(player, state, def)
	local n = def.count or 2
	for _ = 1, n do
		if ctx.grantComponent then ctx.grantComponent(player, nil) end
	end
end

KIND_APPLIERS.completed_items = function(player, state, def)
	local n = def.count or 1
	for _ = 1, n do
		if ctx.grantCompletedItem then ctx.grantCompletedItem(player) end
	end
end

KIND_APPLIERS.anvil = function(player, state, def)
	-- Show item anvil (completed item pick) — grant a random completed item
	if ctx.grantCompletedItem then ctx.grantCompletedItem(player) end
end

KIND_APPLIERS.radiant_item = function(player, state, def)
	-- Radiant = powered-up completed item; grant a completed item as fallback
	if ctx.grantCompletedItem then ctx.grantCompletedItem(player) end
end

KIND_APPLIERS.trait_emblem = function(player, state, def)
	-- Trait emblem = give a component (closest approximation for now)
	if ctx.grantComponent then ctx.grantComponent(player, nil) end
end

KIND_APPLIERS.duplicator = function(player, state, def)
	-- Champion duplicator: 2g or grant a same-tier champion
	state.gold = state.gold + 4
end

-- Champions
KIND_APPLIERS.champion_draft = function(player, state, def)
	local cost = def.cost or 3
	if ctx.grantChampionOfCost then ctx.grantChampionOfCost(player, cost) end
end

-- Leveling
KIND_APPLIERS.level_up = function(player, state, def)
	local n = def.levels or 1
	for _ = 1, n do
		if state.level < ShopConfig.MaxLevel then
			state.level = state.level + 1
		end
	end
	state.xp = 0
end

-- Health
KIND_APPLIERS.heal = function(player, state, def)
	state.health = math.min(Config.Economy.StartingHealth,
		state.health + (def.amount or 20))
end

KIND_APPLIERS.full_heal = function(player, state, def)
	state.health = Config.Economy.StartingHealth
end

-- Reroll economy
KIND_APPLIERS.free_rerolls = function(player, state, def)
	state.freeRerolls = (state.freeRerolls or 0) + (def.count or 3)
end

KIND_APPLIERS.reroll_discount = function(player, state, def)
	state.refreshCostReduction = (state.refreshCostReduction or 0)
		+ (def.discount or 1)
end

-- Persistent stat bonuses (applied to all units at combat start by CombatSim)
KIND_APPLIERS.stat_ad = function(player, state, def)
	state.augmentAdBonus = (state.augmentAdBonus or 0) + (def.pct or 0.10)
end

KIND_APPLIERS.stat_as = function(player, state, def)
	state.augmentAsBonus = (state.augmentAsBonus or 0) + (def.pct or 0.10)
end

KIND_APPLIERS.stat_hp = function(player, state, def)
	state.augmentHpBonus = (state.augmentHpBonus or 0) + (def.pct or 0.10)
end

KIND_APPLIERS.stat_armor = function(player, state, def)
	state.augmentArmorBonus = (state.augmentArmorBonus or 0) + (def.pct or 0.08)
end

KIND_APPLIERS.stat_mr = function(player, state, def)
	state.augmentMrBonus = (state.augmentMrBonus or 0) + (def.pct or 0.08)
end

-- Loot
KIND_APPLIERS.extra_orb = function(player, state, def)
	state.extraOrbPerPve = (state.extraOrbPerPve or 0) + (def.count or 1)
end

-- Fallback for complex/unique augments we can't fully simulate yet
-- Give a small stat boost so the pick isn't a waste
KIND_APPLIERS.generic_combat = function(player, state, def)
	state.augmentAdBonus = (state.augmentAdBonus or 0) + 0.06
	state.augmentHpBonus = (state.augmentHpBonus or 0) + 0.06
end

-- ─── Augment bonus application to CombatSim ─────────────────────────────
-- Called by TraitResolver / CombatSim at combat start for the player's board.
-- Reads state.augmentAdBonus etc. and scales each combatant's stats.

function AugmentService.ApplyStatBonuses(combatants, state)
	if not state then return end
	local adMul  = 1 + (state.augmentAdBonus   or 0)
	local asMul  = 1 + (state.augmentAsBonus   or 0)
	local hpMul  = 1 + (state.augmentHpBonus   or 0)
	local armAdd =      state.augmentArmorBonus or 0
	local mrAdd  =      state.augmentMrBonus    or 0

	for _, c in ipairs(combatants) do
		if c.side == "player" then
			if adMul  ~= 1 then c.ad    = math.floor(c.ad    * adMul)  end
			if asMul  ~= 1 then c.as    = math.min(5.0, c.as * asMul)  end
			if hpMul  ~= 1 then
				c.hp    = math.floor(c.hp    * hpMul)
				c.maxHp = math.floor(c.maxHp * hpMul)
			end
			if armAdd ~= 0 then c.armor = math.min(0.9, (c.armor or 0) + armAdd) end
			if mrAdd  ~= 0 then c.ward  = math.min(0.9, (c.ward  or 0) + mrAdd)  end
		end
	end
end

-- ─── Offer + pick loop ───────────────────────────────────────────────────

local RARITY_BY_PICK = { "silver", "gold", "prismatic" }

local function offerPayload(choices, endsAt)
	local list = {}
	for i, id in ipairs(choices) do
		local def = Augments.Get(id)
		if def then
			list[i] = {
				id          = def.id,
				name        = def.name,
				description = def.description,
				rarity      = def.rarity,
				icon        = def.icon,
				color       = { def.color.R, def.color.G, def.color.B },
			}
		end
	end
	return { phase = "open", augments = list, endsAt = endsAt }
end

local function applyAugment(player, augmentId)
	local state = PlayerState.Get(player)
	if not state or state.eliminated then return end
	local def = Augments.Get(augmentId)
	if not def then return end
	local fn = KIND_APPLIERS[def.kind]
	if fn then
		fn(player, state, def)
	else
		warn("[AugmentService] No applier for kind: " .. tostring(def.kind))
		-- Fallback: small gold bonus
		state.gold = state.gold + 5
	end
	state.augments = state.augments or {}
	table.insert(state.augments, augmentId)
	if ctx.pushSnapshot then ctx.pushSnapshot(player) end
end

function AugmentService.Run(durationSeconds)
	durationSeconds = durationSeconds or 30
	pickCount = pickCount + 1

	local rarity = RARITY_BY_PICK[math.min(pickCount, #RARITY_BY_PICK)]
	local alive  = alivePlayers()
	if #alive == 0 then return end

	local endsAt   = Workspace:GetServerTimeNow() + durationSeconds
	local offers   = {}
	local pendingN = 0

	for _, player in ipairs(alive) do
		local choices = Augments.RollChoices(3, rarity)
		offers[player] = { choices = choices }
		pendingN = pendingN + 1
		AugmentOffer:FireClient(player, offerPayload(choices, endsAt))
	end

	local allDone = Instance.new("BindableEvent")
	local conn
	conn = AugmentPick.OnServerEvent:Connect(function(player, augmentId)
		local offer = offers[player]
		if not offer or offer.picked then return end
		if type(augmentId) ~= "string" then return end
		local legal = false
		for _, id in ipairs(offer.choices) do
			if id == augmentId then legal = true; break end
		end
		if not legal then return end
		offer.picked = augmentId
		applyAugment(player, augmentId)
		AugmentOffer:FireClient(player, { phase = "close", pickedId = augmentId })
		pendingN = pendingN - 1
		if pendingN <= 0 then allDone:Fire() end
	end)

	task.spawn(function()
		local left = endsAt - Workspace:GetServerTimeNow()
		if left > 0 then task.wait(left) end
		allDone:Fire()
	end)

	allDone.Event:Wait()
	conn:Disconnect()

	-- Auto-pick for AFK players
	for player, offer in pairs(offers) do
		if not offer.picked and offer.choices[1] then
			offer.picked = offer.choices[1]
			applyAugment(player, offer.picked)
			AugmentOffer:FireClient(player, { phase = "close", pickedId = offer.picked })
		end
	end

	allDone:Destroy()
end

function AugmentService.ResetPickCount()
	pickCount = 0
end

function AugmentService.Init(opts)
	ctx = opts or {}
end

return AugmentService
