--[[
	Round-loop state machine.

	Phases cycle: Planning → (Combat | Carousel) → Planning …

	  Planning   : players shop / equip / re-arrange (timed). The first
	               `Config.Round.PostCombatSeconds` of every planning window
	               doubles as the "result viewing" beat that used to be its
	               own PostCombat phase — income/XP are paid right when this
	               planning starts, the result banner flashes, and players
	               can already swap and place units while reading it.
	  Combat     : CombatService spawns enemies; per-player CombatSim runs in
	               parallel; on tally, applyCombatResults damages losers and
	               drops loot for winners. Skipped for carousel rounds.
	  Carousel   : CarouselService.Run replaces combat for `kind = "carousel"`
	               round defs — augment / item pick window, no damage.

	Round content (PvE / PvP / carousel, enemies, rewards, label) is data —
	see `ReplicatedStorage/RoundFormat.lua`. RoundManager never branches on
	stage or round numbers; it dispatches on `roundDef.kind` only.

	Time base: `workspace:GetServerTimeNow()` (not os.clock) — the same call
	exists on the client and is synchronized, so clients can compute the
	countdown without a round-trip.
--]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Config = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))
local ShopConfig = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("ShopConfig"))
local Remotes = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))
local Logger  = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Logger"))
local roundLog = Logger.scope("Round")
local RoundFormat = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("RoundFormat"))
local PlayerState = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))

-- Hoisted server-module requires. None of these participate in a cycle
-- with RoundManager, so they're safe at module top. Only ShopService
-- stays lazy (true load-order cycle: ShopService → RoundManager →
-- ShopService) — flagged at its call sites below.
local CombatService   = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatService"))
local CombatSim       = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatSim"))
local Matchmaker      = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Match"):WaitForChild("Matchmaker"))
local MatchLifecycle  = require(ServerScriptService:WaitForChild("Round"):WaitForChild("MatchLifecycle"))
local RoundRewards    = require(ServerScriptService:WaitForChild("Round"):WaitForChild("RoundRewards"))
local CarouselService = require(ServerScriptService:WaitForChild("Round"):WaitForChild("Services"):WaitForChild("CarouselService"))
local AugmentService  = require(ServerScriptService:WaitForChild("Round"):WaitForChild("Services"):WaitForChild("AugmentService"))
local SpaceGodService = require(ServerScriptService:WaitForChild("Round"):WaitForChild("Services"):WaitForChild("SpaceGodService"))
local RoundTraitEffects = require(ServerScriptService:WaitForChild("Round"):WaitForChild("RoundTraitEffects"))
local GunGoddessService = require(ServerScriptService:WaitForChild("Round"):WaitForChild("Services"):WaitForChild("GunGoddessService"))
local ArbiterService    = require(ServerScriptService:WaitForChild("Round"):WaitForChild("Services"):WaitForChild("ArbiterService"))
local NovaStrikerService = require(ServerScriptService:WaitForChild("Round"):WaitForChild("Services"):WaitForChild("NovaStrikerService"))

-- Pick remote listeners for the two trait pickers whose services don't
-- self-wire (Gun Goddess does its own connection at module load).
Remotes.Get("ArbiterPick").OnServerEvent:Connect(function(player, choiceIndex)
	ArbiterService.OnPick(player, choiceIndex)
end)
Remotes.Get("NovaStrikerPick").OnServerEvent:Connect(function(player, choiceIndex)
	NovaStrikerService.OnPick(player, choiceIndex)
end)
local PatronService   = require(ServerScriptService:WaitForChild("Round"):WaitForChild("Services"):WaitForChild("PatronService"))
local Arena           = require(ServerScriptService:WaitForChild("World"):WaitForChild("Arena"))
local PickupService   = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PickupService"))
local BotManager      = require(ServerScriptService:WaitForChild("Player"):WaitForChild("Bot"):WaitForChild("BotManager"))
local PlayerProfile   = require(ServerScriptService:WaitForChild("Player"):WaitForChild("Profile"):WaitForChild("PlayerProfile"))
local ProfileRewards  = require(ServerScriptService:WaitForChild("Player"):WaitForChild("Profile"):WaitForChild("ProfileRewards"))

local LeaderboardChanged = Remotes.Get("LeaderboardChanged")
local MatchEnded         = Remotes.Get("MatchEnded")
local RoundIntro         = Remotes.Get("RoundIntro")

local RoundManager = {}

-- Tracks the order in which players were eliminated. The last alive player
-- gets placement 1; previously-eliminated players are 2, 3, … in REVERSE
-- order of their elimination (the latest survivor is 2nd, earliest out is
-- last). placementCounter counts down from the starter count.
local placementsByPlayer = {}   -- [player] = N
local nextLoserPlace = 0        -- highest unused "loser" slot (starts at #starters)

local function serverNow()
	return Workspace:GetServerTimeNow()
end

local current = {
	phase = "planning",
	endsAt = 0,
	stage = Config.Round.StartingStage[1],
	round = Config.Round.StartingStage[2],
}

local running = false

function RoundManager.GetSnapshot()
	return {
		phase = current.phase,
		stage = current.stage,
		round = current.round,
		secondsLeft = math.max(0, math.ceil(current.endsAt - serverNow())),
	}
end

local function isAlive(state)
	return state and not state.eliminated and state.health > 0
end

-- Iterate every participant (connected players + active bots). Bots have
-- the same { UserId, DisplayName, Name } shape, so callers can treat them
-- interchangeably.
local function participants()
	local out = {}
	for _, p in ipairs(Players:GetPlayers()) do out[#out + 1] = p end
	for _, b in ipairs(BotManager.All()) do out[#out + 1] = b end
	return out
end

local function broadcastLeaderboard()
	local snapshot = {}
	for _, participant in ipairs(participants()) do
		local state = PlayerState.Get(participant)
		if state then
			local podium = Arena.GetPodium(state.slot)
			snapshot[state.slot] = {
				name       = participant.DisplayName,
				userId     = participant.UserId,
				level      = state.level,
				health     = state.health,
				eliminated = state.eliminated == true,
				isBot      = BotManager.IsBot(participant),
				boardCFrame = podium and podium.boardCFrame or nil,
			}
		end
	end
	LeaderboardChanged:FireAllClients(snapshot)
end

function RoundManager.BroadcastLeaderboard()
	broadcastLeaderboard()
end

-- Count living players. Used by the finale rule below; cheap enough to
-- recompute on every broadcast.
local function aliveCount()
	local n = 0
	for _, p in ipairs(participants()) do
		if isAlive(PlayerState.Get(p)) then n = n + 1 end
	end
	return n
end

local function broadcastPhase()
	local ShopService = require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopService"))
	local roundDef  = RoundFormat.GetRound(current.stage, current.round)
	local stageName = RoundFormat.GetStageName(current.stage)

	-- Finale rule (TFT-style): when ≤ 2 players are left alive and we're
	-- about to run a PvP round, override the label to "Final Battle".
	-- The simulation is unchanged — Matchmaker still pairs the two — but
	-- the HUD reads the special label so players know it's the last
	-- fight. Carousels and PvE rounds never get the finale badge.
	local roundLabel = roundDef and roundDef.label or nil
	if roundDef and roundDef.kind == "pvp" and aliveCount() <= 2 then
		roundLabel = "Final Battle"
	end

	for _, player in ipairs(Players:GetPlayers()) do
		local state = PlayerState.Get(player)
		if state then
			state.phase = current.phase
			state.stage = current.stage
			state.round = current.round
			state.phaseEndsAt = current.endsAt
			state.roundLabel = roundLabel
			state.roundKind  = roundDef and roundDef.kind or nil
			state.stageName  = stageName
			PlayerState.PushSnapshot(player)

			-- Floor sign mirrors the round number. Overhead shows name + HP
			-- and follows the Little Legend prefab when it walks (the BB is
			-- parented to the prefab's HRP).
			local podium = ShopService.PodiumFor(player)
			if podium then
				Arena.SetRoundLabel(podium, current.stage, current.round)
				Arena.SetAvatar(podium, {
					displayName = player.DisplayName,
					hp          = state.health,
					maxHp       = Config.Economy.StartingHealth,
				})
			end
		end
	end

	-- Bots: no snapshot push (no client), but refresh their podium UI so the
	-- seated avatar shows the right name + HP.
	for _, bot in ipairs(BotManager.All()) do
		local state = PlayerState.Get(bot)
		if state and bot.podium then
			Arena.SetRoundLabel(bot.podium, current.stage, current.round)
			Arena.SetAvatar(bot.podium, {
				displayName = bot.DisplayName,
				hp          = state.health,
				maxHp       = Config.Economy.StartingHealth,
			})
		end
	end
	broadcastLeaderboard()
end

local function setPhase(name, duration)
	roundLog:event("phase", { phase = name, duration = duration, stage = current.stage, round = current.round })
	current.phase = name
	current.endsAt = serverNow() + duration
	broadcastPhase()
	-- Round-intro splash: fire once when planning begins so the client can
	-- pop a TFT-style "Stage X-Y — Label" card. Combat doesn't need its own
	-- splash; the HUD already shows the timer/label there.
	if name == "planning" then
		local def = RoundFormat.GetRound(current.stage, current.round)
		RoundIntro:FireAllClients({
			stage     = current.stage,
			round     = current.round,
			label     = def and def.label or nil,
			kind      = def and def.kind or nil,
			stageName = RoundFormat.GetStageName(current.stage),
		})
		-- Flush any combines that were deferred during combat because one of
		-- the three units was on the board fighting. Now that planning has
		-- started, board units are eligible again.
		local BoardService = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("BoardService"))
		for _, player in ipairs(Players:GetPlayers()) do
			local state = PlayerState.Get(player)
			if state and not state.eliminated then
				BoardService.CheckCombines(player)
				-- One-shot trait pickers — each service no-ops if its trigger
				-- isn't met or if it's already been offered to this player.
				GunGoddessService.CheckAndOffer(player, state)
				ArbiterService.CheckAndOffer(player, state)
				NovaStrikerService.CheckAndOffer(player, state)
			end
		end
	end
end

local function markEliminated(player, state)
	if state.eliminated then return end
	state.eliminated = true
	state.lastResult = "loss"
	-- Record placement at the moment of elimination. The first player out
	-- gets the highest number (last place); subsequent eliminations bubble
	-- up. The winner's slot (1st) is assigned at the game-over check.
	if not placementsByPlayer[player] then
		placementsByPlayer[player] = nextLoserPlace
		state.placement = nextLoserPlace
		nextLoserPlace = math.max(2, nextLoserPlace - 1)
	end
	print(("[Round] %s eliminated at stage %d-%d (place %d)"):format(
		player.Name, current.stage, current.round, placementsByPlayer[player] or -1))
	-- Bots don't go through ShopService (no shop / bench / unit instances);
	-- BotManager just unseats their avatar.
	if BotManager.IsBot(player) then
		BotManager.MarkDead(player)
	else
		-- Hand off cleanup to ShopService (returns units to pool, destroys models).
		-- Lazy-required to avoid a load-order cycle.
		require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopService")).OnPlayerLeaving(player)
	end
end

-- Pre-roll a synchronized loot plan for the round: same number + tier of
-- orbs for every winner (TFT 14.5+ fairness rule). Only the *contents*
-- (outcome rolled within a tier) vary per player; PickupService rolls those
-- per-orb when it spawns.
-- Returns the shared base tier list for a PvE round. Each player may get
-- additional orbs on top via state.extraOrbPerPve (augment bonus).
local function rollSharedOrbPlan(stage)
	local LootTable = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("LootTable"))
	local count = LootTable.RollOrbCount(stage)
	local tiers = {}
	for _ = 1, count do
		local tier = LootTable.RollTier(stage)
		if tier then table.insert(tiers, tier.name) end
	end
	return tiers
end

local function playerOrbTiers(sharedTiers, state, stage)
	local LootTable = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("LootTable"))
	local extra = state and state.extraOrbPerPve or 0
	if extra <= 0 then return sharedTiers end
	local combined = table.clone and table.clone(sharedTiers) or {table.unpack(sharedTiers)}
	for _ = 1, extra do
		local tier = LootTable.RollTier(stage)
		if tier then table.insert(combined, tier.name) end
	end
	return combined
end

-- Peek the stage/round/def the loop will move into next. Used to populate
-- the CombatResult banner's "Next: …" preview. Called from
-- applyCombatResults, which runs before advanceStage() bumps the counters,
-- so current.stage/round still point at the round we just played. Returns
-- nil for `def` when we walk off the end of the schedule (final round).
local function peekNextRound()
	local nextStage, nextRound = current.stage, current.round + 1
	if nextRound > RoundFormat.RoundsInStage(current.stage) then
		nextRound = 1
		nextStage = nextStage + 1
	end
	local def = RoundFormat.GetRound(nextStage, nextRound)
	return nextStage, nextRound, def
end

-- PvP damage from a lost combat. Stage-based + per-cost / per-star table
-- (TFT model — see docs/balance/pvp-damage.md). Falls back to enemyAlive count
-- if survivor metadata is missing (older clients of the sim).
local function pvpDamageFor(stage, result)
	local base = Config.Round.DamageByStage[stage] or Config.Round.DamageByStageDefault or 8
	local survivors = result and result.enemySurvivors
	if survivors and #survivors > 0 then
		local total = base
		for _, s in ipairs(survivors) do
			local row = Config.Round.DamagePerUnit[s.cost or 1]
			if row then total = total + (row[s.star or 1] or row[1] or 1) end
		end
		return total
	end
	-- Fallback when per-survivor info isn't present: average 1.5 dmg per
	-- surviving unit (rough mid-cost ★ tier) + base.
	return base + math.floor((result and result.enemyAlive or 0) * 1.5)
end

-- Apply damage + streak based on combat sim results.
local function applyCombatResults(results, roundDef)
	local ShopService = require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopService"))
	local CombatResultFXRemote = Remotes.Get("CombatResultFX")
	local CombatStatsRemote = Remotes.Get("CombatStatsReport")
	-- TFT rule (patch 14.5+): loot orbs drop on PvE wins only, and every
	-- player gets the same tier list. Roll once for the round.
	local isPveWin = roundDef and roundDef.kind == "pve"
	local sharedTiers = isPveWin and rollSharedOrbPlan(current.stage) or nil

	for player, result in pairs(results) do
		local state = PlayerState.Get(player)
		if not state or state.eliminated then continue end
		local won = result.won
		state.lastResult = won and "win" or "loss"
		local podium = ShopService.PodiumFor(player)

		if won then
			state.streak = math.max((state.streak or 0) + 1, 1)
			state.lossStreak = 0
			RoundTraitEffects.ApplyOnWin(player, state)
			if podium then
				Arena.ShowWinPopup(podium)
				if isPveWin and sharedTiers and #sharedTiers > 0 then
					local myTiers = playerOrbTiers(sharedTiers, state, current.stage)
					PickupService.SpawnRoundLoot(podium, {
						stage = current.stage,
						tiers = myTiers,
					})
				end
			end
		else
			state.streak = math.min((state.streak or 0) - 1, -1)
			state.lossStreak = (state.lossStreak or 0) + 1
			RoundTraitEffects.ApplyOnLoss(player, state)
			-- PvE losses don't damage the player — they only miss the round's
			-- loot drop (TFT rule, see docs/tft/rounds-stages.md). Damage and
			-- elimination are PvP-only.
			if roundDef and roundDef.kind == "pvp" then
				local dmg = pvpDamageFor(current.stage or 1, result)
				state.health = math.max(0, state.health - dmg)
				if podium and dmg > 0 then
					Arena.ShowDamagePopup(podium, dmg)
				end
				if state.health <= 0 then
					markEliminated(player, state)
				end
			end
		end

		if podium then
			Arena.SetAvatar(podium, {
				hp    = state.health,
				maxHp = Config.Economy.StartingHealth,
			})
		end

		-- Flash the rival banner + fire client VFX
		CombatService.FlashRivalBanner(player, won)
		local bannerPos = CombatService.GetRivalBannerWorldPos(player)
		local avatarPos
		if podium and podium.avatar and podium.avatar.PrimaryPart then
			avatarPos = podium.avatar.PrimaryPart.Position
		end
		if bannerPos and avatarPos then
			local dmg = (not won and roundDef and roundDef.kind == "pvp")
				and pvpDamageFor(current.stage or 1, result)
				or 0
			-- Peek next round for the "Next: …" preview line on the result
			-- banner. advanceStage() hasn't fired yet at this point, so
			-- current.stage/round are still the round we just played.
			local nextStage, nextRound, nextDef = peekNextRound()
			CombatResultFXRemote:FireClient(player, {
				won        = won,
				damage     = dmg,
				bannerPos  = bannerPos,
				avatarPos  = avatarPos,
				boardPos   = podium and podium.boardCFrame and podium.boardCFrame.Position,
				nextStage  = nextStage,
				nextRound  = nextRound,
				nextLabel  = nextDef and nextDef.label or nil,
				nextKind   = nextDef and nextDef.kind  or nil,
			})
			-- Send per-unit combat stats for the right-side stats panel.
			if result.unitStats and #result.unitStats > 0 then
				CombatStatsRemote:FireClient(player, {
					units        = result.unitStats,
					playerName   = player.DisplayName,
					playerHealth = state.health,
					userId       = player.UserId,
				})
			end
		end
	end
end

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

local function awardIncome()
	local eco = Config.Economy
	local ShopService = require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopService"))
	for _, player in ipairs(Players:GetPlayers()) do
		local state = PlayerState.Get(player)
		if not isAlive(state) then continue end

		local base = eco.IncomePerRound
		-- Augment: Going Long removes interest but gives gold/XP per round
		local interest = 0
		if not state.noInterest then
			-- interest_boost augment raises the cap temporarily; interestCapPerm
			-- is a permanent bump from the Ekko god boon.
			local interestCap = eco.InterestMax + (state.interestCapBoost or 0) + (state.interestCapPerm or 0)
			interest = math.min(math.floor(state.gold / 10) * eco.InterestPerTen, interestCap)
			-- Tick down the duration counter on the boost
			if state.interestBoostRounds and state.interestBoostRounds > 0 then
				state.interestBoostRounds = state.interestBoostRounds - 1
				if state.interestBoostRounds <= 0 then
					state.interestCapBoost = nil
					state.interestBoostRounds = nil
				end
			end
		end
		local streakAbs = math.abs(state.streak or 0)
		local streakGold = eco.StreakBonus[streakAbs] or 0
		if streakAbs >= 5 then streakGold = eco.StreakBonus[5] end
		local winBonus = state.lastResult == "win" and 1 or 0
		-- Augment: bonus gold + XP per round
		local augGold = state.bonusGoldPerRound or 0
		local augXp   = state.bonusXpPerRound   or 0

		state.gold = state.gold + base + interest + streakGold + winBonus + augGold
		state.xp   = state.xp + eco.XPPerRound + augXp
		-- God Boon (Set 17 alignment): per-round effects from the awakened
		-- god. No-op if the player has no activeBoon yet.
		SpaceGodService.ApplyBoonPerRound(player, state)
		-- Trait-driven per-round procs (Factory New stacks, Oracle gifts, etc.).
		RoundTraitEffects.ApplyPerRound(player, state)
		levelUpFromXP(state)

		-- Auto-reroll the shop unless the player has it locked. Pool returns
		-- aren't needed because Roll() doesn't decrement (a card stays in the
		-- pool until it's actually purchased).
		if not state.shopLocked then
			ShopService.Roll(player)
		end
	end
end

local function advanceStage()
	local prevStage = current.stage
	current.round = current.round + 1
	if current.round > RoundFormat.RoundsInStage(current.stage) then
		current.round = 1
		current.stage = current.stage + 1
	end
	-- God Boon awakening (Set 17 alignment payoff): the first time we
	-- cross into Stage 5+, resolve each alive player's most-picked god
	-- (count ≥ 2) and apply its permanent boon. SpaceGodService.TryAwakenBoons
	-- is idempotent — players already with an activeBoon are skipped.
	if current.stage >= 5 and prevStage < 5 then
		SpaceGodService.TryAwakenBoons()
	end
end

local function livingCount()
	local n = 0
	for _, p in ipairs(participants()) do
		if isAlive(PlayerState.Get(p)) then n = n + 1 end
	end
	return n
end

-- Apply real CombatSim results for bots — damage, streaks, and elimination.
-- Replaces the old power-score comparison; every bot now runs its own sim.
local function applyBotCombatResults(botResults, roundDef)
	for _, bot in ipairs(BotManager.All()) do
		local state = PlayerState.Get(bot)
		if not state or state.eliminated then continue end

		local result = botResults[bot]
		if not result then
			-- No sim result (bot had no enemies spawned) → bye/win.
			state.lastResult = "win"
			state.streak = math.max((state.streak or 0) + 1, 1)
			BotManager.RecordResult(bot, true)
			continue
		end

		local won = result.won
		state.lastResult = won and "win" or "loss"
		BotManager.RecordResult(bot, won)

		if won then
			state.streak = math.max((state.streak or 0) + 1, 1)
			if bot.podium then Arena.ShowWinPopup(bot.podium) end
			-- PvE wins grant loot to real players via orbs; bots get components
			-- directly since they can't walk to pick up orbs.
			if roundDef and roundDef.kind == "pve" then
				local ItemService = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("ItemService"))
				ItemService.GrantComponents(bot, 1)
			end
		else
			state.streak = math.min((state.streak or 0) - 1, -1)
			if roundDef and roundDef.kind == "pvp" then
				local dmg = pvpDamageFor(current.stage or 1, result)
				state.health = math.max(0, state.health - dmg)
				if bot.podium and dmg > 0 then
					Arena.ShowDamagePopup(bot.podium, dmg)
					Arena.SetAvatar(bot.podium, {
						hp    = state.health,
						maxHp = Config.Economy.StartingHealth,
					})
				end
				if state.health <= 0 then
					markEliminated(bot, state)
				end
			end
		end
	end
end

local function broadcastMatchEnded(winnerPlayer)
	-- Winner gets placement 1; everyone else already has theirs from
	-- markEliminated. Solo dev (no winner alive) falls through to "no
	-- winner" — still a valid broadcast for the end screen.
	local winnerSlot, winnerName
	if winnerPlayer then
		local ws = PlayerState.Get(winnerPlayer)
		if ws then
			ws.placement = 1
			placementsByPlayer[winnerPlayer] = 1
			winnerSlot = ws.slot
			winnerName = winnerPlayer.DisplayName
		end
	end
	local placements = {}
	for _, participant in ipairs(participants()) do
		local state = PlayerState.Get(participant)
		if state then
			table.insert(placements, {
				slot = state.slot,
				name = participant.DisplayName,
				userId = participant.UserId,
				isBot = BotManager.IsBot(participant),
				placement = placementsByPlayer[participant] or state.placement,
			})
		end
	end
	table.sort(placements, function(a, b)
		return (a.placement or 99) < (b.placement or 99)
	end)
	MatchEnded:FireAllClients({
		winnerSlot = winnerSlot,
		winnerName = winnerName,
		placements = placements,
	})

	-- Persist match outcome to each human's profile. Bots are skipped
	-- (no DataStore key). All counter bumps + currency + xp live behind
	-- ProfileRewards.OnMatchEnd — easy to retune the economy in one spot.
	for _, p in ipairs(placements) do
		if not p.isBot then
			local player = Players:GetPlayerByUserId(p.userId)
			if player then
				local state = PlayerState.Get(player)
				ProfileRewards.OnMatchEnd(player, {
					placement   = p.placement,
					damageDealt = state and state.matchDamageDealt or 0,
					patronId    = state and state.patron or nil,
					won         = p.placement == 1,
				})
				-- Fire-and-forget save so the result lands in DataStore even
				-- if the server dies before the next auto-save tick.
				task.spawn(function() PlayerProfile.SaveAsync(player) end)
			end
		end
	end

	MatchLifecycle.MarkEnded()
end

local function isGameOver()
	-- With bots filling slots, "connected" effectively counts the whole
	-- lobby. Game ends when ≤1 participant is still alive.
	local total = #participants()
	local alive = livingCount()
	return alive <= 1, alive, total
end

local function findSoleSurvivor()
	for _, p in ipairs(participants()) do
		if isAlive(PlayerState.Get(p)) then return p end
	end
	return nil
end

function RoundManager.Start()
	if running then return end
	running = true
	Matchmaker.Reset()
	-- Fill the lobby with bots so even a solo player gets the 8-seat feel.
	BotManager.Fill(Config.MaxPlayers, #Players:GetPlayers())
	nextLoserPlace = math.max(1, #participants())
	task.spawn(function()
		-- TFT-identical opening: no patron ritual. Game begins, players spawn,
		-- and round 1-1 (Space Gods carousel substitute) runs first thing.
		-- PatronService is left in the codebase but isn't called — re-enable
		-- here if you want the game-start patron ceremony back.

		-- TFT's 1-1 carousel runs immediately after the patron pick with no
		-- leading planning phase (player has 0g + 0 units, nothing to do in
		-- a shop). For 1-1 only we use a 3-second transition instead of the
		-- usual 30s window. Later pick rounds (2-1 augment, 2-4 carousel etc.)
		-- KEEP their full planning so the player can rearrange their board
		-- after the preceding PvP combat.
		local function leadingPlanSeconds(stage, round)
			if stage == 1 and round == 1 then
				local def = RoundFormat.GetRound(stage, round)
				if def and (RoundFormat.IsAugment(def) or RoundFormat.IsCarousel(def)
					or RoundFormat.IsSpaceGod(def)) then
					return 3
				end
			end
			return Config.Round.PlanningSeconds
		end

		setPhase("planning", leadingPlanSeconds(current.stage, current.round))
		while true do
			task.wait(leadingPlanSeconds(current.stage, current.round))

			-- The whole round is driven by its declarative entry from
			-- RoundFormat — no `if round == 1` branches in here.
			local roundDef = RoundFormat.GetRound(current.stage, current.round)

			-- Augment rounds: players pick one of 3 augment cards. No combat.
			if RoundFormat.IsAugment(roundDef) then
				setPhase("augment", 30)
				AugmentService.Run(28)
				awardIncome()
				advanceStage()
				setPhase("planning",
					Config.Round.PostCombatSeconds
					+ leadingPlanSeconds(current.stage, current.round))
				broadcastPhase()
				task.wait(Config.Round.PostCombatSeconds)
				local over = isGameOver()
				if over then
					break
				end
				broadcastPhase()
				task.wait(Config.Round.PlanningSeconds)
				continue

			-- Carousel rounds: players pick a champion + component.
			elseif RoundFormat.IsCarousel(roundDef) then
				setPhase("carousel", 14)
				CarouselService.Run(12)
				awardIncome()
				advanceStage()
				setPhase("planning",
					Config.Round.PostCombatSeconds
					+ leadingPlanSeconds(current.stage, current.round))
				broadcastPhase()
				task.wait(Config.Round.PostCombatSeconds)
				local over = isGameOver()
				if over then
					broadcastMatchEnded(findSoleSurvivor())
					return
				end
				continue

			-- Space God rounds (Set 17 X-4 beat): 2 gods, each offering one
			-- rolled reward — player picks one of the two cards.
			elseif RoundFormat.IsSpaceGod(roundDef) then
				setPhase("spacegod", 16)
				SpaceGodService.Run(14)
				awardIncome()
				advanceStage()
				setPhase("planning",
					Config.Round.PostCombatSeconds
					+ leadingPlanSeconds(current.stage, current.round))
				broadcastPhase()
				task.wait(Config.Round.PostCombatSeconds)
				local over = isGameOver()
				if over then
					broadcastMatchEnded(findSoleSurvivor())
					return
				end
				continue
			end

			-- Combat phase: spawn enemies for this round's content (PvE
			-- creeps or PvP ghost army), kick off per-player sims, wait the
			-- combat window, apply damage + restore visuals, despawn enemies.
			setPhase("combat", Config.Round.CombatSeconds)
			-- Clear any loot orbs that weren't picked up during planning. In
			-- TFT you have only the planning window to grab them; combat
			-- starting wipes the slate.
			do
				local ShopService   = require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopService"))
				for _, player in ipairs(Players:GetPlayers()) do
					local pod = ShopService.PodiumFor(player)
					if pod then PickupService.ClearRoundLoot(pod) end
				end
			end
			-- Auto-fill empty board hexes from each player's bench so a
			-- fresh level-up isn't wasted by units sitting idle. Runs
			-- before pairings are computed so the synthesised board is
			-- what the opponent sees / fights.
			do
				local BoardService = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("BoardService"))
				for _, player in ipairs(Players:GetPlayers()) do
					local state = PlayerState.Get(player)
					if isAlive(state) then
						BoardService.AutoFillBoard(player)
					end
				end
			end

			-- Refresh every alive bot's board to the current stage's AI
			-- profile BEFORE pairings are computed — opponent snapshots are
			-- read off bot state.board.
			BotManager.RefreshBoards(current.stage, current.round)
			local pvpPairings
			if roundDef.kind == "pvp" then
				pvpPairings = Matchmaker.PairAll()
			end
			CombatService.StartCombat(roundDef, pvpPairings)

			local results    = {}
			local botResults = {}
			local simDuration = math.max(0.5, Config.Round.CombatSeconds - 0.3)
			-- Run combat sims for all alive players in parallel.
			for _, player in ipairs(Players:GetPlayers()) do
				local state = PlayerState.Get(player)
				if isAlive(state) then
					local enemies = CombatService.GetEnemiesFor(player) or {}
					task.spawn(function()
						results[player] = CombatSim.RunFor(player, state, enemies, simDuration)
					end)
				end
			end
			-- Run combat sims for all alive bots in parallel with players.
			for _, bot in ipairs(BotManager.All()) do
				local state = PlayerState.Get(bot)
				if isAlive(state) then
					local enemies = CombatService.GetEnemiesFor(bot) or {}
					task.spawn(function()
						botResults[bot] = CombatSim.RunFor(bot, state, enemies, simDuration)
					end)
				end
			end

			task.wait(Config.Round.CombatSeconds)

			-- Accumulate the lifetime-damage counter on PlayerState so
			-- ProfileRewards can grant a damage bonus at match end.
			for player, res in pairs(results) do
				if res and res.stats then
					local state = PlayerState.Get(player)
					if state then
						local roundTotal = 0
						for _, s in ipairs(res.stats) do
							roundTotal = roundTotal + (s.damageDealt or 0)
						end
						state.matchDamageDealt = (state.matchDamageDealt or 0) + roundTotal
					end
				end
			end

			applyCombatResults(results, roundDef)
			applyBotCombatResults(botResults, roundDef)
			for _, player in ipairs(Players:GetPlayers()) do
				CombatSim.RestoreVisuals(player)
			end
			for _, bot in ipairs(BotManager.All()) do
				CombatSim.RestoreVisuals(bot)
			end
			CombatService.EndCombat()
			-- Win celebrations fire from CombatSim the instant the enemy team
			-- is wiped, so surviving troops cheer on the battlefield where
			-- they fought — not later in post-combat.

			-- Round-specific loot (creep components, PvE gold bonuses, etc.)
			-- comes from RoundFormat. Standard income + interest + streak +
			-- win bonus still lives in awardIncome below.
			for _, player in ipairs(Players:GetPlayers()) do
				RoundRewards.Award(player, roundDef, results[player])
			end

			awardIncome()
			advanceStage()
			setPhase("planning",
				Config.Round.PostCombatSeconds
				+ leadingPlanSeconds(current.stage, current.round))
			broadcastPhase()
			task.wait(Config.Round.PostCombatSeconds)

			-- Game-over check. "Last player standing wins" only makes sense
			-- when there are at least 2 players in the server — otherwise
			-- (solo Studio test, dev session) we'd terminate the loop after
			-- round 1 and nothing would ever play again. Solo keeps looping
			-- until the lone player is actually eliminated.
			local over, alive, connected = isGameOver()
			if over then
				print(("[Round] Game over — %d alive / %d connected."):format(alive, connected))
				broadcastMatchEnded(findSoleSurvivor())
				return
			end
		end
	end)
end

function RoundManager.PushInitialPhase(player)
	local state = PlayerState.Get(player)
	if not state then return end
	state.phase = current.phase
	state.stage = current.stage
	state.round = current.round
	state.phaseEndsAt = current.endsAt
end

function RoundManager.IsPlanning()
	return current.phase == "planning"
end

function RoundManager.CurrentPhase()
	return current.phase
end

-- ─── Dev / cheat hooks ────────────────────────────────────────────────────

-- End the current phase immediately by moving its deadline to now.
-- The round loop detects the expiry and advances naturally — no state
-- corruption. Only mutates `current.endsAt`; the caller shouldn't need to
-- know anything about phase internals.
function RoundManager.SkipPhase()
	current.endsAt = serverNow() - 0.1
end

-- Jump to a specific stage/round at the start of the next planning phase.
-- Call before SkipPhase or between rounds. Clamps to valid range.
function RoundManager.JumpTo(stage, round)
	local s = math.max(1, math.floor(stage or 1))
	local r = math.max(1, math.floor(round or 1))
	current.stage = s
	current.round = r
	current.endsAt = serverNow() - 0.1   -- also skip the current phase
end

return RoundManager
