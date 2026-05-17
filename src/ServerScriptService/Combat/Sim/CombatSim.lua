--[[
	CombatSim — combat tick loop + combatant construction.

	Most combat logic now lives in sibling modules. This file's job is to
	build the combatant list at combat start, run the 10 Hz tick, and
	teleport the player's units back to their planning slots when combat
	ends.

	  CombatHex       — hex distance / neighbours
	  CombatStats     — stat composition, time, item stats
	  CombatBars      — HP / mana bar refs and updates
	  CombatVfx       — beams, AoE bursts, model flashes, kill visual,
	                    plus FaceTarget / MoveToHex positioning
	  CombatDamage    — damage routing (auto / ability / stun)
	  CombatTargeting — ability target picking
	  CombatEffects   — ability effect handlers + Cast

	Tick model (10 Hz):
	  1. Decay timed state (shields, buffs, stuns, DOTs — DOTs apply damage).
	  2. Cast ability if mana >= maxMana (and the unit has an ability).
	  3. Pick/refresh target.
	  4. If in range: attack on cooldown — autos gain +10 mana, ranged
	     spawns a beam, melee flashes white.
	  5. Else: step 1 hex/sec toward target.

	Stats are looked up via CombatStats.GetStat(c, "ad"|"as") which composes
	base + active timed buffs.
--]]

local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Champions    = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local Creeps       = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Creeps"))
local Hex          = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Hex"))
local Items        = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Items"))
local UnitOverhead = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("UnitOverhead"))

local PlayerState = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))
local UnitAnim    = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("UnitAnim"))

local CombatBars      = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatBars"))
local CombatDamage    = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatDamage"))
local CombatEffects   = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatEffects"))
local CombatHex       = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatHex"))
local CombatStats     = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatStats"))
local CombatTargeting = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatTargeting"))
local CombatVfx       = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatVfx"))
local TraitResolver   = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitResolver"))
local TraitHooks      = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))
-- Required for its side effect (registers handlers with TraitHooks).
require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitEffects"))
local AugmentService  = require(ServerScriptService:WaitForChild("Round"):WaitForChild("Services"):WaitForChild("AugmentService"))
local GunGoddessService = require(ServerScriptService:WaitForChild("Round"):WaitForChild("Services"):WaitForChild("GunGoddessService"))
local ArbiterService    = require(ServerScriptService:WaitForChild("Round"):WaitForChild("Services"):WaitForChild("ArbiterService"))
local NovaStrikerService = require(ServerScriptService:WaitForChild("Round"):WaitForChild("Services"):WaitForChild("NovaStrikerService"))

local CombatSim = {}

local context = {}
function CombatSim.Init(opts)
	context.podiumForPlayer = opts.podiumForPlayer
	context.unitsByUid = opts.unitsByUid
end

-- ─── Combatant construction ────────────────────────────────────────────────

local function makeCombatant(side, col, row, stats, model, def, star, items)
	local hpFill, manaFill, hpGhost = CombatBars.Attach(model, side)
	local ability = def and def.ability or nil
	local agg = items and Items.AggregateStats(items) or {}
	local maxMana = ability and (ability.manaCost or 100) or 0
	local startingShield = agg.shieldOnStart or 0
	local c
	-- Active destroy-hook: if the model is destroyed mid-combat (sold,
	-- replaced via combine, etc.) flip `dead` immediately instead of
	-- waiting for the next tick's model.Parent poll. Closes the race
	-- window where a sold combatant deals one more tick of damage.
	local destroyConn
	destroyConn = model.Destroying:Connect(function()
		if c then c.dead = true end
		if destroyConn then destroyConn:Disconnect() destroyConn = nil end
	end)
	c = {
		side = side,
		col = col, row = row,
		hp = stats.hp, maxHp = stats.hp,
		ad = stats.ad, as = math.max(0.2, stats.as), range = stats.range,
		cooldown = 0, moveCooldown = 0,
		model = model, healthFill = hpFill, healthGhost = hpGhost, manaFill = manaFill,
		dead = false, target = nil,
		def = def, star = star or 1,
		ability = ability,
		maxMana = maxMana,
		mana = math.min(maxMana, agg.startMana or 0),
		buffs = nil, dots = nil,
		shield = startingShield,
		shieldExpiresAt = (startingShield > 0) and math.huge or nil,
		stunnedUntil = nil,
		-- ─── item-derived ─────────────────────────────────────────────────
		-- Armor/MR are TFT-flat (see docs/balance/combat-math.md). Champion
		-- base value comes from stats; items add flat. Damage reduction is
		-- computed in CombatDamage as armor / (armor + 100), capped at 80%.
		armor          = math.max(0, (stats.armor or 0) + (agg.armor or 0)),
		ward           = math.max(0, (stats.mr    or 0) + (agg.ward or 0)),
		critChance     = math.min(1.0, agg.critChance or 0),
		critDmg        = agg.critDmg or 0,
		lifesteal      = agg.lifesteal or 0,
		thorns         = agg.thorns or 0,
		regen          = agg.regen or 0,
		regenAccum     = 0,
		magicAmp       = agg.magicAmp or 0,
		manaPerHit     = agg.manaPerHit or 0,
		rampPerHit     = agg.rampPerHit or 0,
		shred          = agg.shred or 0,
		armorPen       = agg.armorPen or 0,
		armorDebuff    = 0,
		dodgeChance    = agg.dodgeChance or 0,
		maxHpDmg       = agg.maxHpDmg or 0,
		trueDmgPct     = math.min(1.0, agg.trueDmgPct or 0),
		execThresh     = agg.executionerThreshold or 0,
		execBonus      = agg.executionerBonus or 0,
		abilityCanCrit = agg.abilityCanCrit or false,
		doubleCast     = agg.doubleCast or false,
		ccImmune       = agg.ccImmune or false,
		ccReduce       = math.min(0.9, agg.ccReduce or 0),
		manaOnDmgTaken = agg.mana_on_dmg_taken or 0,
		manaOnCrit     = agg.mana_on_crit or 0,
		castGainAD     = agg.castGainAD or 0,
		castShield     = agg.cast_shield_amount or 0,
		healOnCast     = agg.healOnCast or 0,
		manaOnCastAlly = agg.mana_on_cast_ally or 0,
		postCastAS     = agg.postCastAS or 0,
		postCastASDur  = agg.postCastASDuration or 0,
		missingHpToAD  = agg.missingHpToAD or 0,
		-- Per-combat stat tracking (Damage / Defend / Heal). Aggregated by
		-- `tally()` into the per-player combat stats payload that drives
		-- the CombatStats side panel.
		damageDealt    = 0,
		damageTaken    = 0,
		healingDone    = 0,
	}
	return c
end

local function buildCombatants(state, enemies)
	local list = {}
	for hexKey, slot in pairs(state.board) do
		if slot then
			local c, r = Hex.FromKey(hexKey)
			local def = Champions.Get(slot.championId)
			local stats = Champions.CombatStats(slot.championId, slot.star or 1)
			local unit = context.unitsByUid[slot.uid]
			if stats and unit and unit.model then
				CombatStats.ApplyItemStats(stats, slot.items)
				table.insert(list, makeCombatant("player", c, r, stats, unit.model, def, slot.star or 1, slot.items))
			end
		end
	end
	for _, enemy in ipairs(enemies or {}) do
		local def, stats
		if enemy.isCreep then
			def = Creeps.Get(enemy.id)
			stats = Creeps.CombatStats(enemy.id, enemy.stage or 1)
		else
			def = Champions.Get(enemy.id)
			stats = Champions.CombatStats(enemy.id, enemy.star or 1)
		end
		if stats and enemy.model then
			if enemy.items then CombatStats.ApplyItemStats(stats, enemy.items) end
			table.insert(list, makeCombatant("enemy", enemy.col, enemy.row, stats, enemy.model, def, enemy.star or 1, enemy.items))
		end
	end
	-- One-shot picker effects (Gun Goddess mode, Arbiter law, N.O.V.A. Striker)
	-- tag combatants with their chosen-mode flags BEFORE trait hooks dispatch
	-- so e.g. Miss Fortune's added Challenger trait fires onKill.
	GunGoddessService.ApplyAtCombatStart(nil, state, list)
	ArbiterService.ApplyAtCombatStart(nil, state, list)
	NovaStrikerService.ApplyAtCombatStart(nil, state, list)
	-- Apply trait bonuses to all player-side combatants before the first tick.
	TraitResolver.Apply(list, state.board, state)
	-- Apply persistent augment stat bonuses (AD/AS/HP/Armor/MR multipliers).
	AugmentService.ApplyStatBonuses(list, state)

	-- Combat-start passive hooks keyed on champion identity.
	for _, c in ipairs(list) do
		-- Jhin: fixed attack speed — convert each 10% bonus AS into +3% AD.
		if c.def and c.def.id == "jhin" then
			local bonusAs = math.max(0, c.as - 0.90)  -- base Jhin AS is 0.90
			local adBonus = math.floor(c.ad * (bonusAs / 0.10) * 0.03)
			c.ad = c.ad + adBonus
			c.as = 0.90  -- lock to fixed AS
		end

		-- Cho'Gath: flag for kill-based HP growth.
		if c.def and c.def.id == "chogath" then
			c.choGathGrowth = true
			c.choGathBonus = ({ [1] = 80, [2] = 140, [3] = 220 })[c.star] or 80
		end

		-- Blitzcrank Party Animal: flag handled in tick.
		if c.partyAnimal then
			c.partyAnimalTriggered = false
		end
	end

	-- Space Groove: fire a GrooveAura shimmer on combat start for all active Groovians.
	for _, c in ipairs(list) do
		if c.side == "player" and c.def and c.def.traits then
			for _, t in ipairs(c.def.traits) do
				if t == "Space Groove" then
					task.delay(0.5, function()
						if not c.dead then CombatVfx.GrooveAura(c) end
					end)
					break
				end
			end
		end
	end

	return list
end

-- ─── Movement ──────────────────────────────────────────────────────────────

local function stepTowardTarget(c, target, combatants, podium)
	local occupied = {}
	for _, other in ipairs(combatants) do
		if not other.dead and other ~= c then
			occupied[other.col .. "," .. other.row] = true
		end
	end
	local best, bestDist
	for _, n in ipairs(CombatHex.Neighbors(c.col, c.row)) do
		local nc, nr = n[1], n[2]
		if Hex.InBounds(nc, nr) and not occupied[nc .. "," .. nr] then
			local d = CombatHex.Distance({col = nc, row = nr}, target)
			if not bestDist or d < bestDist then best, bestDist = {nc, nr}, d end
		end
	end
	if best then
		CombatVfx.MoveToHex(c, best[1], best[2], podium)
		return true
	end
	return false
end

-- ─── Tick ──────────────────────────────────────────────────────────────────

local function tickCombat(combatants, podium, dt)
	local t = CombatStats.Now()

	TraitHooks.FireTick(combatants, dt)

	for _, c in ipairs(combatants) do
		-- A unit that's been Destroyed (e.g. sold mid-combat) leaves a
		-- dangling combatant. Mark it dead so it stops fighting as a
		-- phantom — keeps damage from applying to a model that no
		-- longer exists.
		if not c.dead and c.model and not c.model.Parent then
			c.dead = true
		end
		if c.dead then continue end

		-- Party Animal (Blitzcrank): trigger at-30%-HP once per combat —
		-- checked once per tick, outside all nested blocks.
		if not c.partyAnimalTriggered and c.partyAnimal and c.maxHp > 0
			and (c.hp / c.maxHp) < 0.30 then
			c.partyAnimalTriggered = true
			CombatVfx.PartyAnimalTrigger(c)
			c.stunnedUntil = CombatStats.Now() + 0.1  -- brief untargetable gap
			-- Heal 4% max HP per second for 3 seconds via a temporary high-regen buff.
			c.regen = (c.regen or 0) + 0.04
			task.delay(3, function()
				if not c.dead then
					c.regen = math.max(0, (c.regen or 0) - 0.04)
					c.partyAnimal = false  -- only triggers once
				end
			end)
		end

		-- 1) DOT damage (may kill).
		if c.dots then
			for i = #c.dots, 1, -1 do
				local dot = c.dots[i]
				if t >= dot.expiresAt then
					table.remove(c.dots, i)
				else
					CombatDamage.Apply(c, dot.dps * dt, nil)
					if c.dead then break end
				end
			end
		end
		if c.dead then continue end

		-- 2) Decay timed states (buffs, shields).
		CombatStats.CleanupTimed(c)

		-- 3) Stunned units skip the rest of the tick.
		if CombatStats.IsStunned(c) then continue end

		c.cooldown     = math.max(0, c.cooldown - dt)
		c.moveCooldown = math.max(0, c.moveCooldown - dt)

		-- Item: per-second HP regen as a fraction of max HP.
		if c.regen and c.regen > 0 then
			c.regenAccum = (c.regenAccum or 0) + dt
			if c.regenAccum >= 1.0 then
				c.regenAccum = c.regenAccum - 1.0
				c.hp = math.min(c.maxHp, c.hp + c.maxHp * c.regen)
				CombatBars.UpdateHp(c)
			end
		end

		-- 4) Ability cast when mana is full.
		if c.maxMana > 0 and c.mana >= c.maxMana then
			TraitHooks.FireCastStart(c, c.target, combatants, podium)
			CombatVfx.PlayCast(c)
			CombatEffects.Cast(c, combatants, podium)
			TraitHooks.FireCastEnd(c, c.target, combatants, podium)
			-- Item: ability fires twice (doubleCast item stat).
			if c.doubleCast and not c.dead then
				task.delay(0.35, function()
					if not c.dead then CombatEffects.Cast(c, combatants, podium) end
				end)
			end
			-- Replicator trait: ability fires a second time at reduced strength.
			if c.replicatorStrength and c.replicatorStrength > 0 and not c.dead then
				local strength = c.replicatorStrength
				task.delay(0.5, function()
					if c.dead then return end
					-- Scale amounts down via a temporary buff
					c._replicatorScale = strength
					CombatEffects.Cast(c, combatants, podium)
					c._replicatorScale = nil
				end)
			end
			-- Item: cast ramp (permanent AD bump) + cast shield (refresh).
			if c.castGainAD and c.castGainAD > 0 then
				c.ad = c.ad + c.castGainAD
			end
			if c.castShield and c.castShield > 0 then
				c.shield = (c.shield or 0) + c.castShield
				c.shieldExpiresAt = math.huge
			end
			-- Item: temporary AS buff after cast.
			if c.postCastAS and c.postCastAS > 0 and c.postCastASDur and c.postCastASDur > 0 then
				c.buffs = c.buffs or {}
				table.insert(c.buffs, {
					stat = "as",
					multiplier = 1 + c.postCastAS,
					expiresAt = t + c.postCastASDur,
				})
			end
			-- Item: heal lowest-HP ally on cast.
			if c.healOnCast and c.healOnCast > 0 then
				local ally = CombatTargeting.Extreme(combatants, c, true, true, true)
				if ally then
					ally.hp = math.min(ally.maxHp, ally.hp + c.healOnCast)
					CombatBars.UpdateHp(ally)
				end
			end
			-- Item: share mana with allies on cast.
			if c.manaOnCastAlly and c.manaOnCastAlly > 0 then
				for _, ally in ipairs(combatants) do
					if not ally.dead and ally ~= c and ally.side == c.side and ally.maxMana > 0 then
						ally.mana = math.min(ally.maxMana, (ally.mana or 0) + c.manaOnCastAlly)
						CombatBars.UpdateMana(ally)
					end
				end
			end
			c.mana = 0
			CombatBars.UpdateMana(c)
			c.cooldown = math.max(c.cooldown, 0.5)
		end

		-- 5) Target refresh.
		if not c.target or c.target.dead then
			c.target = CombatTargeting.ClosestEnemy(combatants, c)
			if c.target then CombatVfx.FaceTarget(c, c.target, podium) end
		end
		if not c.target then continue end

		local dist = CombatHex.Distance(c, c.target)
		local range = c.range
		if dist <= range then
			CombatVfx.FaceTarget(c, c.target, podium)
			if c.cooldown <= 0 then
				local as = CombatStats.GetStat(c, "as")
				c.cooldown = 1 / math.max(0.2, as)

				-- Dodge: target avoids the auto-attack entirely.
				if c.target.dodgeChance and c.target.dodgeChance > 0
					and math.random() < c.target.dodgeChance then
					if range > 1 then CombatVfx.Beam(c, c.target, "attack") else CombatVfx.FlashAttack(c) end
				else
					-- Roll crit.
					local isCrit = c.critChance > 0 and math.random() < c.critChance
					local critMul = isCrit and (1.5 + (c.critDmg or 0)) or 1.0

					local baseDmg = CombatStats.GetStat(c, "ad") * critMul

					-- Sniper trait: +X% damage per hex between attacker and target.
					if c.sniperTier and c.sniperTier > 0 and c.target then
						local hexDist = CombatHex.Distance(c, c.target)
						local ampPerHex = c.sniperTier == 1 and 0.15
						              or  c.sniperTier == 2 and 0.25
						              or  0.35
						baseDmg = baseDmg * (1 + ampPerHex * math.max(0, hexDist - 1))
					end

					-- Executioner: bonus damage to low-HP targets.
					if c.execThresh > 0 and c.target.maxHp > 0
						and (c.target.hp / c.target.maxHp) <= c.execThresh then
						baseDmg = baseDmg * (1 + c.execBonus)
					end

					-- Split into true / physical portions.
					local wasAlive = not c.target.dead
					-- Stash crit flag so CombatDamage's hit-SFX can branch to
					-- the punchier "crit" sound. Cleared right after the
					-- attack lands so it doesn't leak into the next swing.
					c._lastCrit = isCrit
					local truePart = baseDmg * (c.trueDmgPct or 0)
					local physPart = baseDmg - truePart
					if physPart > 0 then CombatDamage.Apply(c.target, physPart, c, "physical") end
					if truePart > 0 then CombatDamage.Apply(c.target, truePart, c, "true")     end
					c._lastCrit = nil

					TraitHooks.FireAttackHit(c, c.target, baseDmg, isCrit, combatants)
					if wasAlive and c.target.dead then
						TraitHooks.FireKill(c, c.target, combatants)
					end

					-- Cho'Gath: gain HP on kill.
					if c.choGathGrowth and wasAlive and c.target and c.target.dead then
						c.hp    = math.min(c.hp + c.choGathBonus, c.maxHp + c.choGathBonus)
						c.maxHp = c.maxHp + c.choGathBonus
						CombatBars.UpdateHp(c)
					end

					-- Dark Star: pulse VFX on the killed target.
					if wasAlive and c.target and c.target.dead and c.def and c.def.traits then
						for _, t in ipairs(c.def.traits) do
							if t == "Dark Star" then
								CombatVfx.DarkStarPulse(c.target)
								break
							end
						end
					end

					-- Whisper/max-HP damage rider (true damage % of target max HP).
					if c.maxHpDmg and c.maxHpDmg > 0 then
						CombatDamage.Apply(c.target, c.target.maxHp * c.maxHpDmg, c, "true")
					end

					-- Apply target armor shred (permanent for this combat).
					if c.shred and c.shred > 0 and c.target then
						c.target.armorDebuff = (c.target.armorDebuff or 0) + c.shred
					end

					-- Mana on hit + on crit.
					if c.maxMana > 0 then
						c.mana = math.min(c.maxMana, c.mana + 10 + (c.manaPerHit or 0))
						if isCrit and c.manaOnCrit > 0 then
							c.mana = math.min(c.maxMana, c.mana + c.manaOnCrit)
						end
						CombatBars.UpdateMana(c)
					end

					-- Ramp: gain permanent AD for the rest of this combat.
					if c.rampPerHit and c.rampPerHit > 0 then
						c.ad = c.ad + c.rampPerHit
					end

					if range > 1 then
						CombatVfx.Beam(c, c.target, "attack")
					else
						CombatVfx.FlashAttack(c)
					end
					UnitAnim.Play(c.model, "attack")
				end
			end
		else
			if c.moveCooldown <= 0 then
				if stepTowardTarget(c, c.target, combatants, podium) then
					c.moveCooldown = 1.0
				end
			end
		end
	end
end

local function tally(combatants)
	local pa, ea, ph, eh = 0, 0, 0, 0
	-- Per-player-side stats: one row per friendly combatant.
	local stats = {}
	-- Per-enemy-survivor info: feeds the TFT damage formula
	-- (cost + star tier of each living enemy unit).
	local enemySurvivors = {}
	for _, c in ipairs(combatants) do
		if not c.dead then
			if c.side == "player" then pa, ph = pa + 1, ph + c.hp
			else
				ea, eh = ea + 1, eh + c.hp
				table.insert(enemySurvivors, {
					cost = c.def and c.def.cost or 1,
					star = c.star or 1,
				})
			end
		end
		if c.side == "player" then
			table.insert(stats, {
				championId  = c.def and c.def.id  or "?",
				name        = c.def and c.def.name or "?",
				star        = c.star or 1,
				cost        = c.def and c.def.cost or 1,
				damageDealt = math.floor(c.damageDealt or 0),
				damageTaken = math.floor(c.damageTaken or 0),
				healingDone = math.floor(c.healingDone or 0),
				dead        = c.dead and true or false,
			})
		end
	end
	local won
	if ea == 0 and pa > 0 then won = true
	elseif pa == 0 then won = false
	elseif pa > ea then won = true
	elseif ea > pa then won = false
	else won = ph > eh end
	return {
		won = won, playerAlive = pa, enemyAlive = ea,
		stats = stats, enemySurvivors = enemySurvivors,
	}
end

-- ─── Public API ────────────────────────────────────────────────────────────

function CombatSim.RunFor(player, state, enemies, duration)
	local podium = context.podiumForPlayer(player)
	if not podium then
		return { won = false, playerAlive = 0, enemyAlive = #(enemies or {}) }
	end
	local combatants = buildCombatants(state, enemies)
	if #combatants == 0 then
		return { won = false, playerAlive = 0, enemyAlive = 0 }
	end

	-- Back-ref so hook helpers fired from within CombatDamage (FireUnitDeath
	-- → onAllyDeath) can see the full combatant list without a global.
	for _, c in ipairs(combatants) do c._combatants = combatants end

	TraitHooks.FireCombatStart(combatants, podium)

	local dt = 0.1
	local start = Workspace:GetServerTimeNow()
	local pa, ea = 0, 0
	while Workspace:GetServerTimeNow() - start < duration do
		tickCombat(combatants, podium, dt)
		pa, ea = 0, 0
		for _, c in ipairs(combatants) do
			if not c.dead then
				if c.side == "player" then pa = pa + 1 else ea = ea + 1 end
			end
		end
		if pa == 0 or ea == 0 then break end
		task.wait(dt)
	end

	-- Decisive win → celebrate immediately on the battlefield, looping the
	-- win anim until RoundManager.RestoreVisuals clears each model's
	-- Celebrating attribute (right before it teleports them back to their
	-- planning slots). Surviving troops keep cheering for the rest of the
	-- combat window.
	if pa > 0 and ea == 0 then
		for _, c in ipairs(combatants) do
			if not c.dead and c.side == "player" and c.model then
				local m = c.model
				m:SetAttribute("Celebrating", true)
				task.spawn(function()
					while m.Parent and m:GetAttribute("Celebrating") do
						UnitAnim.Run(m, "win")
						if not m.Parent or not m:GetAttribute("Celebrating") then break end
						task.wait(0.15)
					end
				end)
			end
		end
	end

	-- Collect per-unit combat stats for the client stats panel.
	local unitStats = {}
	for _, c in ipairs(combatants) do
		if c.side == "player" and c.def then
			table.insert(unitStats, {
				championId  = c.def.id,
				star        = c.star or 1,
				damageDealt = math.floor(c.damageDealt or 0),
				damageTaken = math.floor(c.damageTaken or 0),
				healingDone = math.floor(c.healingDone or 0),
			})
		end
	end

	local result = tally(combatants)
	result.unitStats = unitStats
	return result
end

function CombatSim.RestoreVisuals(player)
	local state = PlayerState.Get(player)
	if not state then return end
	local podium = context.podiumForPlayer(player)
	if not podium then return end

	local UnitService = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("UnitService"))

	for hexKey, slot in pairs(state.board) do
		if slot then
			local unit = context.unitsByUid[slot.uid]
			if unit and unit.model then
				-- Stop any in-flight win celebration so the next PivotTo
				-- isn't fighting an animation tween on the same frame.
				unit.model:SetAttribute("Celebrating", nil)
				for _, part in ipairs(unit.model:GetDescendants()) do
					if part:IsA("BasePart") then
						part.Transparency = 0
					elseif part:IsA("Highlight") then
						part.Enabled = true
					end
				end
				-- Single call resets HP fill to full, mana to empty, and
				-- re-enables the overhead billboard for any unit that died
				-- during the combat we just finished.
				UnitOverhead.Reset(unit.model)
				UnitOverhead.SetSide(unit.model, "player")
				local c, r = Hex.FromKey(hexKey)
				UnitService.PlaceVisual(podium, unit.model, { kind = "board", col = c, row = r })
			end
		end
	end
	for i = 1, #state.bench do
		local slot = state.bench[i]
		if slot then
			local unit = context.unitsByUid[slot.uid]
			if unit and unit.model then
				for _, part in ipairs(unit.model:GetDescendants()) do
					if part:IsA("BasePart") then part.Transparency = 0 end
				end
				UnitService.PlaceVisual(podium, unit.model, { kind = "bench", index = i })
			end
		end
	end
end

return CombatSim
