--[[
	SpaceGodService — runs a Space God round (replaces carousel at every
	X-4). Rolls 2 distinct gods globally, then for each player rolls one
	offer per god from that god's stage-X pool. Player picks one of the
	two cards in the pick window; bots auto-pick.

	Data is in `ReplicatedStorage/SpaceGods.lua` (god roster + per-stage
	offer pools). This module owns the appliers — given an `(player, offer)`
	pair, mutate the player's state. New offer kinds are added by extending
	`APPLIERS` here.

	See `docs/tft/space-gods.md` for the design / mechanics.
--]]

local Players             = game:GetService("Players")
local ReplicatedStorage   = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local Workspace           = game:GetService("Workspace")

local Config      = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))
local Remotes     = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))
local ShopConfig  = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("ShopConfig"))
local SpaceGods   = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("SpaceGods"))

local PlayerState = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))
local BotManager  = require(ServerScriptService:WaitForChild("Player"):WaitForChild("Bot"):WaitForChild("BotManager"))
local Arena       = require(ServerScriptService:WaitForChild("World"):WaitForChild("Arena"))

local SpaceGodOffer        = Remotes.Get("SpaceGodOffer")
local SpaceGodPick         = Remotes.Get("SpaceGodPick")
local SpaceGodTeleportIn   = Remotes.Get("SpaceGodTeleportIn")
local SpaceGodTeleportOut  = Remotes.Get("SpaceGodTeleportOut")

local GodStage = require(ServerScriptService:WaitForChild("World"):WaitForChild("GodStage"))

local SpaceGodService = {}

-- Injected by Main.server.lua via Init(). Lets the service mutate world
-- state without coupling to ShopService / ItemService directly.
local context = {}

function SpaceGodService.Init(opts)
	context = opts or {}
end

-- ─── Appliers ──────────────────────────────────────────────────────────
-- Each applier mutates `state` (and optionally calls into the context
-- callbacks for player-only side effects: spawning units, dropping
-- components). Return value is ignored — applier success is implicit.

local function levelUpFromXP(state)
	while state.level < ShopConfig.MaxLevel do
		local need = ShopConfig.XpToNext[state.level]
		if state.xp >= need then
			state.xp = state.xp - need
			state.level = state.level + 1
		else
			break
		end
	end
	if state.level >= ShopConfig.MaxLevel then state.xp = 0 end
end

local APPLIERS = {}

APPLIERS.gold = function(player, state, offer)
	state.gold = (state.gold or 0) + (offer.amount or 0)
end

APPLIERS.xp = function(player, state, offer)
	state.xp = (state.xp or 0) + (offer.amount or 0)
	levelUpFromXP(state)
end

APPLIERS.level_up = function(player, state, offer)
	local n = offer.amount or 1
	for _ = 1, n do
		if state.level < ShopConfig.MaxLevel then state.level = state.level + 1 end
	end
	if state.level >= ShopConfig.MaxLevel then state.xp = 0 end
end

APPLIERS.heal = function(player, state, offer)
	local cap = Config.Economy.StartingHealth
	state.health = math.min(cap, (state.health or 0) + (offer.amount or 0))
end

APPLIERS.champion_of_cost = function(player, state, offer)
	-- Bots have no shop / bench, so skip the actual spawn for them. The
	-- "fairness" loss is tiny (bots' boards are AI-generated each PvP
	-- round anyway, not built from the bench).
	if BotManager.IsBot(player) then return end
	local ok = context.grantChampionOfCost
		and context.grantChampionOfCost(player, offer.cost or 1)
	if not ok then
		-- Bench full / pool empty — give compensating gold so the player
		-- isn't robbed by their pick, and surface a toast via the generic
		-- reject channel so they know why no champion landed.
		local fallback = (offer.cost or 1) * 4
		state.gold = (state.gold or 0) + fallback
		Remotes.Get("MoveRejected"):FireClient(player, {
			reason = "bench_full",
			extra  = { fallbackGold = fallback, source = "spacegod" },
		})
	end
end

APPLIERS.component = function(player, state, offer)
	if BotManager.IsBot(player) then return end
	if context.grantComponents then
		context.grantComponents(player, offer.count or 1)
	end
end

APPLIERS.completed_item = function(player, state, offer)
	if BotManager.IsBot(player) then return end
	if context.grantCompletedItem then
		local n = offer.count or 1
		for _ = 1, n do context.grantCompletedItem(player) end
	end
end

APPLIERS.mystery_buff = function(player, state, offer)
	-- Themed mini-bundle. Selene's stand-in for what would be an augment
	-- pick in a richer flow.
	state.gold = (state.gold or 0) + 15
	if not BotManager.IsBot(player) and context.grantComponents then
		context.grantComponents(player, 1)
	end
end

APPLIERS.interest_boost = function(player, state, offer)
	-- Until the round-loop reads a real interestCapBonus, fold the
	-- intended buff into bonus gold equal to the boosted ceiling × 2
	-- (rough estimate of N rounds of interest). Documented in space-gods.md.
	local amt = (offer.amount or 1) * 2 * (offer.duration or 1)
	state.gold = (state.gold or 0) + amt
end

-- ─── Round runtime ─────────────────────────────────────────────────────

local function alivePlayers()
	local out = {}
	for _, player in ipairs(Players:GetPlayers()) do
		local s = PlayerState.Get(player)
		if s and not s.eliminated and (s.health or 0) > 0 then
			table.insert(out, player)
		end
	end
	return out
end

local function aliveBots()
	local out = {}
	for _, bot in ipairs(BotManager.All()) do
		local s = PlayerState.Get(bot)
		if s and not s.eliminated and (s.health or 0) > 0 then
			table.insert(out, bot)
		end
	end
	return out
end

local function colorTuple(rgb)
	rgb = rgb or { 255, 255, 255 }
	return { rgb[1] / 255, rgb[2] / 255, rgb[3] / 255 }
end

-- Build the client-safe payload for a god's offer card.
local function cardFor(godId, offer)
	local god = SpaceGods.Get(godId)
	if not god or not offer then return nil end
	return {
		godId   = godId,
		godName = god.name,
		title   = god.title,
		color   = colorTuple(god.color),
		icon    = god.icon,
		kind    = offer.kind,
		label   = offer.label,
	}
end

local function applyOffer(player, offer, godId)
	if not offer then return end
	local state = PlayerState.Get(player)
	if not state or state.eliminated then return end
	local fn = APPLIERS[offer.kind]
	if fn then fn(player, state, offer) end

	-- Carousel-faithful bonus: in TFT every carousel champion HOLDS a
	-- component, so every pick implicitly grants 1 component on top of the
	-- chosen reward. Stages 1-4 carousels are "champion + component";
	-- Stage 5 switches to completed items so we skip the auto-grant.
	if (state.stage or 1) <= 4 and context.grantComponents then
		context.grantComponents(player, 1)
	end

	-- Bump affinity for the source god so the Stage-5 awakening can pick
	-- a winner. godId may be nil for legacy callers; in that case skip.
	if godId then
		state.godAffinity = state.godAffinity or {}
		state.godAffinity[godId] = (state.godAffinity[godId] or 0) + 1
	end
	if context.pushSnapshot and not BotManager.IsBot(player) then
		context.pushSnapshot(player)
	end
end

-- Bots: pick the card that fits their archetype. Greedy: any econ → all
-- bots prefer gold/xp/level, then champion, then component. Mostly we
-- just want them to PICK so the round flows; balance can come later.
local function botPickIndex(_bot, offers)
	local prefs = { gold = 5, xp = 4, level_up = 4, champion_of_cost = 3, completed_item = 3,
	                component = 2, heal = 2, mystery_buff = 2, interest_boost = 2 }
	local best, bestScore = 1, -1
	for i, o in ipairs(offers) do
		local s = prefs[o.kind] or 1
		if s > bestScore then best, bestScore = i, s end
	end
	return best
end

-- One run = one space god round. Blocks the caller until every alive
-- player has picked OR the deadline fires.
function SpaceGodService.Run(durationSeconds)
	durationSeconds = durationSeconds or 14
	local players = alivePlayers()
	local bots    = aliveBots()
	if #players == 0 and #bots == 0 then return end

	-- Stage is read off the first alive entity's state — all alive entities
	-- share a stage in normal play.
	local sample = players[1] or bots[1]
	local stage = (PlayerState.Get(sample) and PlayerState.Get(sample).stage) or 1

	-- Roll the two gods ONCE for the whole round (shared globally). Per-player
	-- offer rolling happens below.
	-- At stage 1 (1-1) we mimic the TFT opening carousel: both gods must
	-- have a champion-grant offer, and we always pick the champion option
	-- so the player leaves 1-1 with a starting unit guaranteed.
	local isOpeningCarousel = (stage == 1)
	local gods = SpaceGods.RollGods(2, math.random, {
		stage = stage,
		requireChampion = isOpeningCarousel,
	})
	if #gods < 2 then
		-- Roster too small — bail out gracefully. Caller's setPhase still
		-- consumes the time budget; players just see nothing this round.
		print("[SPACEGOD] roster too small (<2 gods); skipping round")
		return
	end

	-- Per-player rolls — each player gets their own offer from each god's
	-- stage-X pool. Opening carousel forces both offers to be champion grants.
	local rollOpts = { preferChampion = isOpeningCarousel }
	local rollsByPlayer = {}    -- [player/bot] = { [1] = offerA, [2] = offerB }
	local function rollFor(participant)
		local pa = SpaceGods.RollOffer(gods[1], stage, math.random, rollOpts)
		local pb = SpaceGods.RollOffer(gods[2], stage, math.random, rollOpts)
		rollsByPlayer[participant] = { pa, pb }
	end
	for _, p in ipairs(players) do rollFor(p) end
	for _, b in ipairs(bots)    do rollFor(b) end

	local endsAt = Workspace:GetServerTimeNow() + durationSeconds

	-- Light up the central god altars so the moment registers in-world.
	-- Per-player offers differ; the altars show the FIRST alive
	-- participant's roll as a representative label (matches the doc's
	-- "everyone sees the same two gods" framing).
	local sampleRolls = rollsByPlayer[players[1] or bots[1]]
	local function altarEntry(godId, offer)
		local g = SpaceGods.Get(godId)
		if not g then return nil end
		return {
			godId       = godId,
			godName     = g.name,
			title       = g.title,
			color       = colorTuple(g.color),
			icon        = g.icon,
			offerLabel  = offer and offer.label or "",
		}
	end
	Arena.ShowGods({
		altarEntry(gods[1], sampleRolls and sampleRolls[1]),
		altarEntry(gods[2], sampleRolls and sampleRolls[2]),
	})

	-- Whisk every human player onto the shared voting platform. The client
	-- snaps its Little Legend to the assigned spawn anchor and unlocks the
	-- platform as a walkable surface for the round. Each player's slot maps
	-- 1:1 to a spawn position so two players never overlap.
	for _, player in ipairs(players) do
		local state = PlayerState.Get(player)
		local slot = state and state.slot
		local spawnPos = slot and GodStage.GetSpawnPosition(slot)
		if spawnPos then
			SpaceGodTeleportIn:FireClient(player, { position = spawnPos })
		end
	end

	-- Server pivots bot prefabs onto the platform too (no client to drive
	-- them) and starts a random wander so they don't look like statues.
	for _, bot in ipairs(bots) do
		local state = PlayerState.Get(bot)
		local slot = state and state.slot
		local spawnPos = slot and GodStage.GetSpawnPosition(slot)
		if spawnPos then
			local toCentre = Vector3.new(-spawnPos.X, 0, -spawnPos.Z)
			if toCentre.Magnitude < 1e-3 then toCentre = Vector3.new(0, 0, 1) end
			Arena.PivotSeatedTo(bot, spawnPos, toCentre.Unit)
			Arena.StartWander(bot, {
				centre = Vector3.new(0, spawnPos.Y, 0),
				radius = 35,
				speed  = 12 + math.random() * 8,
			})
		end
	end

	-- Fire the offer to every alive player.
	for _, player in ipairs(players) do
		local rolls = rollsByPlayer[player]
		SpaceGodOffer:FireClient(player, {
			phase    = "open",
			stage    = stage,
			endsAt   = endsAt,
			cards    = { cardFor(gods[1], rolls[1]), cardFor(gods[2], rolls[2]) },
		})
	end

	-- Track who picked.
	local pickedBy = {}     -- [participant] = 1|2
	local pendingN = #players + #bots

	local allDone = Instance.new("BindableEvent")
	local conn
	conn = SpaceGodPick.OnServerEvent:Connect(function(player, cardIndex)
		if pickedBy[player] then return end
		if cardIndex ~= 1 and cardIndex ~= 2 then return end
		local rolls = rollsByPlayer[player]
		if not rolls then return end
		local offer = rolls[cardIndex]
		applyOffer(player, offer, gods[cardIndex])
		pickedBy[player] = cardIndex
		SpaceGodOffer:FireClient(player, { phase = "close", pickedIndex = cardIndex })
		pendingN = pendingN - 1
		if pendingN <= 0 then allDone:Fire() end
	end)

	-- Bot picks fire after a short stagger so the round doesn't end
	-- instantly — gives the human player time to read their cards. The
	-- `active` flag lets us exit cleanly if the deadline fires first
	-- (otherwise we'd try to Fire a destroyed BindableEvent).
	local active = true
	task.spawn(function()
		for _, bot in ipairs(bots) do
			task.wait(0.8 + math.random() * 1.2)
			if not active then return end
			if pickedBy[bot] then continue end
			local rolls = rollsByPlayer[bot]
			if not rolls then continue end
			local idx = botPickIndex(bot, rolls)
			applyOffer(bot, rolls[idx], gods[idx])
			pickedBy[bot] = idx
			pendingN = pendingN - 1
			if pendingN <= 0 and active then allDone:Fire() end
		end
	end)

	-- Deadline.
	task.spawn(function()
		local left = endsAt - Workspace:GetServerTimeNow()
		if left > 0 then task.wait(left) end
		allDone:Fire()
	end)

	allDone.Event:Wait()
	active = false
	if conn then conn:Disconnect() end

	-- Auto-pick (first card) for any human who timed out.
	for _, player in ipairs(players) do
		if not pickedBy[player] then
			local rolls = rollsByPlayer[player]
			if rolls then
				applyOffer(player, rolls[1], gods[1])
				pickedBy[player] = 1
				SpaceGodOffer:FireClient(player, { phase = "close", pickedIndex = 1, autoPicked = true })
			end
		end
	end

	allDone:Destroy()

	-- Send every human back to their podium before dimming the altars so the
	-- transition reads as "round over → return home". Bots pivot server-side.
	for _, player in ipairs(players) do
		SpaceGodTeleportOut:FireClient(player, {})
	end
	for _, bot in ipairs(bots) do
		Arena.StopWander(bot)
		Arena.PivotSeatedHome(bot)
	end

	-- Dim the altars; round is over.
	Arena.HideGods()
end

-- ─── God Boons (Set 17 alignment payoff) ───────────────────────────────
-- Pick offerings from the SAME god ≥ 2 times by Stage 4 → a permanent
-- God Boon awakens at Stage 5. RoundManager calls TryAwakenBoon when the
-- stage crosses to 5; awardIncome calls ApplyBoonPerRound each round.

-- Run-once effects when the boon first awakens.
local BOON_ON_AWAKEN = {}

BOON_ON_AWAKEN.interest_cap_perm = function(_player, state, boon)
	state.interestCapPerm = (state.interestCapPerm or 0) + (boon.amount or 0)
end

BOON_ON_AWAKEN.late_game_burst = function(_player, state, boon)
	-- One-shot: grant N levels right at awakening (effectively the player's
	-- "abyss surge"). Capped at MaxLevel like other level grants.
	local n = boon.levels or 1
	for _ = 1, n do
		if state.level < ShopConfig.MaxLevel then state.level = state.level + 1 end
	end
end

-- Per-round effects, called from RoundManager.awardIncome.
local BOON_ON_ROUND = {}

BOON_ON_ROUND.xp_per_round = function(_player, state, boon)
	state.xp = (state.xp or 0) + (boon.amount or 0)
end

BOON_ON_ROUND.gold_per_round = function(_player, state, boon)
	state.gold = (state.gold or 0) + (boon.amount or 0)
end

BOON_ON_ROUND.heal_and_gold_per_round = function(_player, state, boon)
	local cap = Config.Economy.StartingHealth
	state.health = math.min(cap, (state.health or 0) + (boon.heal or 0))
	state.gold   = (state.gold or 0) + (boon.gold or 0)
end

BOON_ON_ROUND.gold_on_loss = function(_player, state, boon)
	if state.lastResult == "loss" then
		state.gold = (state.gold or 0) + (boon.amount or 0)
	end
end

BOON_ON_ROUND.component_every_rounds = function(player, state, boon)
	state._componentBoonTick = (state._componentBoonTick or 0) + 1
	if state._componentBoonTick >= (boon.every or 2) then
		state._componentBoonTick = 0
		if context.grantComponents and not BotManager.IsBot(player) then
			context.grantComponents(player, 1)
		end
	end
end

BOON_ON_ROUND.mystery_per_round = function(player, state, boon)
	if math.random() >= (boon.chance or 0.4) then return end
	-- Same shape as the mystery_buff offer applier: small gold + a component.
	state.gold = (state.gold or 0) + 8
	if context.grantComponents and not BotManager.IsBot(player) then
		context.grantComponents(player, 1)
	end
end

-- Pick the god the player has aligned with (most-picked, must be ≥ 2).
-- Ties broken alphabetically for determinism. Returns nil if no alignment.
local function pickAlignedGod(state)
	local affinity = state.godAffinity or {}
	local bestId, bestCount = nil, 1
	-- Stable iteration: collect + sort ids before scanning.
	local ids = {}
	for id in pairs(affinity) do table.insert(ids, id) end
	table.sort(ids)
	for _, id in ipairs(ids) do
		if affinity[id] > bestCount then
			bestId, bestCount = id, affinity[id]
		end
	end
	return bestId       -- may be nil if no god has ≥ 2
end

-- Called when the round loop crosses into Stage 5. Resolves alignment for
-- every alive player, sets state.activeBoon, fires on-awaken effects, and
-- broadcasts to clients via the existing StateChanged snapshot.
local BoonAwakened = Remotes.Get("BoonAwakened")

local function colorTupleForGod(def)
	local rgb = def and def.color or { 255, 255, 255 }
	return { rgb[1] / 255, rgb[2] / 255, rgb[3] / 255 }
end

function SpaceGodService.TryAwakenBoons()
	for _, player in ipairs(Players:GetPlayers()) do
		local state = PlayerState.Get(player)
		if state and not state.eliminated and not state.activeBoon then
			local godId = pickAlignedGod(state)
			if godId then
				local def = SpaceGods.Get(godId)
				local boon = def and def.boon
				if boon then
					state.activeBoon = godId
					local onAwaken = BOON_ON_AWAKEN[boon.kind]
					if onAwaken then onAwaken(player, state, boon) end
					if context.pushSnapshot and not BotManager.IsBot(player) then
						context.pushSnapshot(player)
					end
					-- Fire the dramatic moment to this player only — boons
					-- are per-player, so a fullscreen banner here makes sense.
					BoonAwakened:FireClient(player, {
						godId    = godId,
						godName  = def.name,
						title    = def.title,
						color    = colorTupleForGod(def),
						icon     = def.icon,
						boonDesc = boon.desc,
					})
				end
			end
		end
	end
	-- Bots too (no snapshot push needed — they have no client).
	for _, bot in ipairs(BotManager.All()) do
		local state = PlayerState.Get(bot)
		if state and not state.eliminated and not state.activeBoon then
			local godId = pickAlignedGod(state)
			if godId then
				local def = SpaceGods.Get(godId)
				local boon = def and def.boon
				if boon then
					state.activeBoon = godId
					local onAwaken = BOON_ON_AWAKEN[boon.kind]
					if onAwaken then onAwaken(bot, state, boon) end
				end
			end
		end
	end
end

-- Called from RoundManager.awardIncome for each alive player. No-op if
-- the player has no active boon.
function SpaceGodService.ApplyBoonPerRound(player, state)
	if not state.activeBoon then return end
	local def = SpaceGods.Get(state.activeBoon)
	if not def or not def.boon then return end
	local fn = BOON_ON_ROUND[def.boon.kind]
	if fn then fn(player, state, def.boon) end
end

return SpaceGodService
