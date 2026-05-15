--[[
	Round-loop state machine.

	Phases cycle: Planning -> Combat -> PostCombat -> Planning ...

	  Planning   : players shop / move units (timed)
	  Combat     : board locked, result decided (placeholder: random win/loss)
	  PostCombat : damage is applied to the loser, income + XP are paid out
	  next round increments (stage, round); stage advances every N rounds.

	Time base: we use `workspace:GetServerTimeNow()` (not os.clock) because the
	same call exists on the client and is synchronized — clients can subtract
	their local GetServerTimeNow from phaseEndsAt to get an accurate countdown
	without an extra round-trip.
--]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Config = require(ReplicatedStorage:WaitForChild("Config"))
local ShopConfig = require(ReplicatedStorage:WaitForChild("ShopConfig"))
local Remotes = require(ReplicatedStorage:WaitForChild("Remotes"))
local RoundFormat = require(ReplicatedStorage:WaitForChild("RoundFormat"))
local PlayerState = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))

local LeaderboardChanged = Remotes.Get("LeaderboardChanged")

local RoundManager = {}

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

local function broadcastLeaderboard()
	local snapshot = {}
	for _, player in ipairs(Players:GetPlayers()) do
		local state = PlayerState.Get(player)
		if state then
			snapshot[state.slot] = {
				name = player.DisplayName,
				userId = player.UserId,
				level = state.level,
				health = state.health,
				eliminated = state.eliminated == true,
			}
		end
	end
	LeaderboardChanged:FireAllClients(snapshot)
end

function RoundManager.BroadcastLeaderboard()
	broadcastLeaderboard()
end

local function broadcastPhase()
	local Arena       = require(ServerScriptService:WaitForChild("World"):WaitForChild("Arena"))
	local ShopService = require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopService"))
	local roundDef = RoundFormat.GetRound(current.stage, current.round)
	for _, player in ipairs(Players:GetPlayers()) do
		local state = PlayerState.Get(player)
		if state then
			state.phase = current.phase
			state.stage = current.stage
			state.round = current.round
			state.phaseEndsAt = current.endsAt
			state.roundLabel = roundDef and roundDef.label or nil
			state.roundKind  = roundDef and roundDef.kind or nil
			PlayerState.PushSnapshot(player)

			-- Floor sign + avatar HP bar mirror the same state.
			local podium = ShopService.PodiumFor(player)
			if podium then
				Arena.SetRoundLabel(podium, current.stage, current.round)
				Arena.SetAvatar(podium, {
					hp    = state.health,
					maxHp = Config.Economy.StartingHealth,
				})
			end
		end
	end
	broadcastLeaderboard()
end

local function setPhase(name, duration)
	current.phase = name
	current.endsAt = serverNow() + duration
	broadcastPhase()
end

local function markEliminated(player, state)
	if state.eliminated then return end
	state.eliminated = true
	state.lastResult = "loss"
	print(("[Round] %s eliminated at stage %d-%d"):format(player.Name, current.stage, current.round))
	-- Hand off cleanup to ShopService (returns units to pool, destroys models).
	-- Lazy-required to avoid a load-order cycle.
	require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopService")).OnPlayerLeaving(player)
end

-- Apply damage + streak based on combat sim results.
local function applyCombatResults(results)
	local Arena       = require(ServerScriptService:WaitForChild("World"):WaitForChild("Arena"))
	local ShopService = require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopService"))
	for player, result in pairs(results) do
		local state = PlayerState.Get(player)
		if not state or state.eliminated then continue end
		local won = result.won
		state.lastResult = won and "win" or "loss"
		local podium = ShopService.PodiumFor(player)

		if won then
			state.streak = math.max((state.streak or 0) + 1, 1)
			if podium then
				Arena.ShowWinPopup(podium)
				-- TFT-style: drop loot orbs on the back of the board (where the
				-- enemy team stood). Player walks the Little Legend over to grab
				-- them before next combat starts; uncollected orbs are cleared
				-- at the next StartCombat. Tier draw is stage-gated by
				-- LootTable.TierWeightsByStage (no Gold/Prismatic in Stage 1).
				local PickupService = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PickupService"))
				PickupService.SpawnRoundLoot(podium, { stage = current.stage })
			end
		else
			state.streak = math.min((state.streak or 0) - 1, -1)
			-- Damage = base + per-surviving-enemy + small stage scaling.
			local dmg = Config.Round.DamageBase
				+ Config.Round.DamagePerUnit * (result.enemyAlive or 0)
				+ math.floor((current.stage or 1) * 0.5)
			state.health = math.max(0, state.health - dmg)
			if podium and dmg > 0 then
				Arena.ShowDamagePopup(podium, dmg)
			end
			if state.health <= 0 then
				markEliminated(player, state)
			end
		end

		-- Refresh the avatar HP bar to reflect the new health.
		if podium then
			Arena.SetAvatar(podium, {
				hp    = state.health,
				maxHp = Config.Economy.StartingHealth,
			})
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
		local interest = math.min(math.floor(state.gold / 10) * eco.InterestPerTen, eco.InterestMax)
		local streakAbs = math.abs(state.streak or 0)
		local streakGold = eco.StreakBonus[streakAbs] or 0
		if streakAbs >= 5 then streakGold = eco.StreakBonus[5] end
		local winBonus = state.lastResult == "win" and 1 or 0

		state.gold = state.gold + base + interest + streakGold + winBonus
		state.xp = state.xp + eco.XPPerRound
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
	current.round = current.round + 1
	if current.round > RoundFormat.RoundsInStage(current.stage) then
		current.round = 1
		current.stage = current.stage + 1
	end
end

local function livingCount()
	local n = 0
	for _, player in ipairs(Players:GetPlayers()) do
		if isAlive(PlayerState.Get(player)) then n = n + 1 end
	end
	return n
end

function RoundManager.Start()
	if running then return end
	running = true
	local CombatService = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("CombatService"))
	local CombatSim = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("CombatSim"))
	local RoundRewards = require(ServerScriptService:WaitForChild("Round"):WaitForChild("RoundRewards"))
	local Matchmaker = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Matchmaker"))
	local MatchLifecycle = require(ServerScriptService:WaitForChild("Round"):WaitForChild("MatchLifecycle"))
	Matchmaker.Reset()
	task.spawn(function()
		setPhase("planning", Config.Round.PlanningSeconds)
		while true do
			task.wait(Config.Round.PlanningSeconds)

			-- The whole round is driven by its declarative entry from
			-- RoundFormat — no `if round == 1` branches in here.
			local roundDef = RoundFormat.GetRound(current.stage, current.round)

			-- Combat phase: spawn enemies for this round's content (PvE
			-- creeps or PvP ghost army), kick off per-player sims, wait the
			-- combat window, apply damage + restore visuals, despawn enemies.
			setPhase("combat", Config.Round.CombatSeconds)
			-- Clear any loot orbs that weren't picked up during planning. In
			-- TFT you have only the planning window to grab them; combat
			-- starting wipes the slate.
			do
				local PickupService = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PickupService"))
				local ShopService   = require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopService"))
				for _, player in ipairs(Players:GetPlayers()) do
					local pod = ShopService.PodiumFor(player)
					if pod then PickupService.ClearRoundLoot(pod) end
				end
			end
			CombatService.StartCombat(roundDef)

			local results = {}
			local simDuration = math.max(0.5, Config.Round.CombatSeconds - 0.3)
			for _, player in ipairs(Players:GetPlayers()) do
				local state = PlayerState.Get(player)
				if isAlive(state) then
					local enemies = CombatService.GetEnemiesFor(player) or {}
					task.spawn(function()
						results[player] = CombatSim.RunFor(player, state, enemies, simDuration)
					end)
				end
			end

			task.wait(Config.Round.CombatSeconds)

			applyCombatResults(results)
			for _, player in ipairs(Players:GetPlayers()) do
				CombatSim.RestoreVisuals(player)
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

			setPhase("postcombat", Config.Round.PostCombatSeconds)
			awardIncome()
			broadcastPhase()
			task.wait(Config.Round.PostCombatSeconds)
			advanceStage()
			setPhase("planning", Config.Round.PlanningSeconds)

			-- Game-over check. "Last player standing wins" only makes sense
			-- when there are at least 2 players in the server — otherwise
			-- (solo Studio test, dev session) we'd terminate the loop after
			-- round 1 and nothing would ever play again. Solo keeps looping
			-- until the lone player is actually eliminated.
			local connected = #Players:GetPlayers()
			local alive = livingCount()
			if (connected >= 2 and alive <= 1) or alive == 0 then
				print(("[Round] Game over — %d alive / %d connected."):format(alive, connected))
				MatchLifecycle.MarkEnded()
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

return RoundManager
