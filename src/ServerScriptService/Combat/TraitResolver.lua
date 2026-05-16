--[[
	TraitResolver — computes active trait bonuses from a player's board and
	applies them to the combatant list at the start of combat.

	Flow:
	  1. Count unique champion names per trait (bench doesn't count).
	  2. Determine which tier each trait is at (using Traits.TierFor).
	  3. Apply the bonuses for each active trait to the matching combatants.

	Bonuses are applied as flat stat additions directly to the combatant
	table — same fields makeCombatant produces. This runs once before the
	first tick, so the baseline stats already include trait bonuses.

	Adding a new trait bonus = one new entry in BONUSES below.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Traits = require(ReplicatedStorage:WaitForChild("Traits"))

local TraitResolver = {}

-- ─── Bonus definitions ────────────────────────────────────────────────────
-- Each entry: [traitName] = { [tier] = fn(combatant, traitTier) }
-- The function mutates the combatant's stat fields directly.

local BONUSES = {

	-- ── Classes ──────────────────────────────────────────────────────────

	Bastion = {
		-- Tier 1 = 2 units: +16 Armor & MR (doubles in first 10s — approximated as flat)
		-- Tier 2 = 4 units: +35 Armor & MR
		-- Tier 3 = 6 units: +55 Armor & MR; non-Bastions get +20
		[1] = function(c, isMember)
			if isMember then c.armor = c.armor + 0.14 end -- ~14% DR equivalent
		end,
		[2] = function(c, isMember)
			if isMember then c.armor = c.armor + 0.26 end
		end,
		[3] = function(c, isMember)
			if isMember     then c.armor = c.armor + 0.38 end
			if not isMember then c.armor = c.armor + 0.17 end
		end,
	},

	Brawler = {
		-- All allies: +7% HP. Brawlers gain more:
		-- Tier 1 = 2: +25% HP to Brawlers, +7% to team
		-- Tier 2 = 4: +45% HP / +7%
		-- Tier 3 = 6: +65% HP / +7%
		[1] = function(c, isMember)
			local bonus = isMember and 0.25 or 0.07
			c.hp    = math.floor(c.hp    * (1 + bonus))
			c.maxHp = math.floor(c.maxHp * (1 + bonus))
		end,
		[2] = function(c, isMember)
			local bonus = isMember and 0.45 or 0.07
			c.hp    = math.floor(c.hp    * (1 + bonus))
			c.maxHp = math.floor(c.maxHp * (1 + bonus))
		end,
		[3] = function(c, isMember)
			local bonus = isMember and 0.65 or 0.07
			c.hp    = math.floor(c.hp    * (1 + bonus))
			c.maxHp = math.floor(c.maxHp * (1 + bonus))
		end,
	},

	Vanguard = {
		-- Vanguards gain a shield at combat start (% of max HP)
		-- Tier 1 = 2: 15% max HP shield
		-- Tier 2 = 4: 25% max HP shield
		-- Tier 3 = 6: 40% max HP shield; +20% Durability while shielded
		[1] = function(c, isMember)
			if not isMember then return end
			c.shield = (c.shield or 0) + math.floor(c.maxHp * 0.15)
			c.shieldExpiresAt = math.huge
		end,
		[2] = function(c, isMember)
			if not isMember then return end
			c.shield = (c.shield or 0) + math.floor(c.maxHp * 0.25)
			c.shieldExpiresAt = math.huge
		end,
		[3] = function(c, isMember)
			if not isMember then return end
			c.shield = (c.shield or 0) + math.floor(c.maxHp * 0.40)
			c.shieldExpiresAt = math.huge
			c.armor = c.armor + 0.10  -- durability-while-shielded approximation
		end,
	},

	Sniper = {
		-- Damage amp per hex between attacker and target — handled in CombatDamage.
		-- Here we just mark snipers with the tier so CombatDamage can read it.
		[1] = function(c, isMember)
			if isMember then c.sniperTier = 1 end
		end,
		[2] = function(c, isMember)
			if isMember then c.sniperTier = 2 end
		end,
		[3] = function(c, isMember)
			if isMember then c.sniperTier = 3 end
		end,
	},

	Challenger = {
		-- Team-wide AS. Challengers gain more + dash-on-kill (handled in kill logic).
		-- Tier 1 = 2: +15% AS to all
		-- Tier 2 = 3: +25% AS to all
		-- Tier 3 = 4: +35% AS to all
		[1] = function(c, _)
			c.as = c.as * 1.15
		end,
		[2] = function(c, _)
			c.as = c.as * 1.25
		end,
		[3] = function(c, _)
			c.as = c.as * 1.35
		end,
	},

	Marauder = {
		-- Omnivamp: % of damage dealt heals the attacker.
		-- Tier 1 = 2: members +8% omnivamp, +10% AD
		-- Tier 2 = 4: members +15% omnivamp, +20% AD
		[1] = function(c, isMember)
			if not isMember then return end
			c.lifesteal = (c.lifesteal or 0) + 0.08
			c.ad = math.floor(c.ad * 1.10)
		end,
		[2] = function(c, isMember)
			if not isMember then return end
			c.lifesteal = (c.lifesteal or 0) + 0.15
			c.ad = math.floor(c.ad * 1.20)
		end,
	},

	Rogue = {
		-- Rogues gain AD + AP. Approximated as AD bonus.
		-- Tier 1 = 2: +15% AD; first drop below 40% HP → brief CC immunity
		-- Tier 2 = 4: +30% AD; ccImmune
		[1] = function(c, isMember)
			if not isMember then return end
			c.ad = math.floor(c.ad * 1.15)
		end,
		[2] = function(c, isMember)
			if not isMember then return end
			c.ad = math.floor(c.ad * 1.30)
			c.ccImmune = true
		end,
	},

	Replicator = {
		-- Abilities fire twice at reduced effectiveness — mark with tier.
		-- Handled in CombatEffects.Cast.
		[1] = function(c, isMember)
			if isMember then c.replicatorStrength = 0.25 end
		end,
		[2] = function(c, isMember)
			if isMember then c.replicatorStrength = 0.50 end
		end,
	},

	Fateweaver = {
		-- Lucky = roll twice, take the better outcome. Approximated as +15% crit chance.
		-- Tier 2 adds global Crit Chance + Crit Damage.
		[1] = function(c, isMember)
			if isMember then c.critChance = math.min(1.0, (c.critChance or 0) + 0.10) end
		end,
		[2] = function(c, _)
			c.critChance = math.min(1.0, (c.critChance or 0) + 0.20)
			c.critDmg    = (c.critDmg or 0) + 0.25
		end,
	},

	Conduit = {
		-- Bonus mana gain from all sources + mana regen.
		-- Approximated as extra starting mana.
		[1] = function(c, isMember)
			if isMember then c.mana = math.min(c.maxMana, (c.mana or 0) + 15) end
		end,
		[2] = function(c, isMember)
			if isMember then c.mana = math.min(c.maxMana, (c.mana or 0) + 25) end
		end,
		[3] = function(c, isMember)
			if isMember then
				c.mana = math.min(c.maxMana, (c.mana or 0) + 40)
				c.manaPerHit = (c.manaPerHit or 0) + 3
			end
		end,
	},

	Shepherd = {
		-- Summons allies (Bia/Bayin) that help — hard to simulate exactly.
		-- Approximated as team-wide heal trigger (extra regen for Shepherds).
		[1] = function(c, isMember)
			if isMember then c.regen = (c.regen or 0) + 15 end
		end,
		[2] = function(c, isMember)
			if isMember then c.regen = (c.regen or 0) + 30 end
		end,
	},

	Voyager = {
		-- Flexible support — approximated as small AP/AS boost.
		[1] = function(c, isMember)
			if isMember then c.as = c.as * 1.08 end
		end,
		[2] = function(c, isMember)
			if isMember then c.as = c.as * 1.15 end
		end,
	},

	-- ── Origins ──────────────────────────────────────────────────────────

	["N.O.V.A."] = {
		-- Power surge 6s in (approximated as combat-start AS buff for the whole team).
		[1] = function(c, _)
			c.as = c.as * 1.10
		end,
		[2] = function(c, _)
			c.as = c.as * 1.20
		end,
	},

	["Dark Star"] = {
		-- Creates a black hole that executes low-HP enemies. Approximated as execute threshold bonus.
		[1] = function(c, isMember)
			if isMember then c.execThresh = (c.execThresh or 0) + 0.08 end
		end,
		[2] = function(c, isMember)
			if isMember then c.execThresh = (c.execThresh or 0) + 0.12 end
		end,
	},

	Anima = {
		-- Tech system (meta-progression per fight) — approximated as AD/HP bonus.
		[1] = function(c, isMember)
			if isMember then
				c.hp  = math.floor(c.hp  * 1.10)
				c.maxHp = math.floor(c.maxHp * 1.10)
				c.ad  = math.floor(c.ad  * 1.10)
			end
		end,
		[2] = function(c, isMember)
			if isMember then
				c.hp  = math.floor(c.hp  * 1.20)
				c.maxHp = math.floor(c.maxHp * 1.20)
				c.ad  = math.floor(c.ad  * 1.20)
			end
		end,
	},

	["Space Groove"] = {
		-- Groove state: stacking AS + HP regen each second.
		-- Approximated as starting AS bonus + regen.
		[1] = function(c, isMember)
			if isMember then c.as = c.as * 1.05 end
		end,
		[2] = function(c, isMember)
			if isMember then
				c.as = c.as * 1.10
				c.regen = (c.regen or 0) + 10
			end
		end,
		[3] = function(c, isMember)
			if isMember then
				c.as = c.as * 1.15
				c.regen = (c.regen or 0) + 20
			end
		end,
	},

	Meeple = {
		-- Bonus HP + Meep-empowered abilities (handled in ability casting).
		[1] = function(c, isMember)
			if isMember then
				c.hp = math.floor(c.hp + 100)
				c.maxHp = math.floor(c.maxHp + 100)
			end
		end,
		[2] = function(c, isMember)
			if isMember then
				c.hp = math.floor(c.hp + 400)
				c.maxHp = math.floor(c.maxHp + 400)
			end
		end,
		[3] = function(c, isMember)
			if isMember then
				c.hp = math.floor(c.hp + 400)
				c.maxHp = math.floor(c.maxHp + 400)
				c.mana = math.min(c.maxMana, (c.mana or 0) + 20)
			end
		end,
	},

	Primordian = {
		-- Swarmlings + 8% damage-taken-converted-to-damage.
		-- Approximated as AD boost.
		[1] = function(c, isMember)
			if isMember then c.ad = math.floor(c.ad * 1.10) end
		end,
		[2] = function(c, isMember)
			if isMember then c.ad = math.floor(c.ad * 1.20) end
		end,
	},

	Stargazer = {
		-- Empowered hexes: HP + AD + AP bonus for units in those hexes.
		-- Approximated as flat bonus for all Stargazers.
		[1] = function(c, isMember)
			if isMember then
				c.hp = math.floor(c.hp * 1.05)
				c.maxHp = math.floor(c.maxHp * 1.05)
			end
		end,
		[2] = function(c, isMember)
			if isMember then
				c.hp = math.floor(c.hp * 1.10)
				c.maxHp = math.floor(c.maxHp * 1.10)
				c.ad = math.floor(c.ad * 1.10)
			end
		end,
	},

	Timebreaker = {
		-- AS bonus for all allies.
		-- Tier 1 = 2: +15% AS all
		-- Tier 2 = 3: +15% AS all
		-- Tier 3 = 4: +15% AS all + Timebreakers gain extra +50% AS
		[1] = function(c, _)        c.as = c.as * 1.15 end,
		[2] = function(c, _)        c.as = c.as * 1.15 end,
		[3] = function(c, isMember)
			c.as = c.as * 1.15
			if isMember then c.as = c.as * 1.50 end
		end,
	},

	Mecha = {
		-- Mecha transform: +40% HP when transformed (combat-start approximation).
		[1] = function(c, isMember)
			if isMember then
				c.hp = math.floor(c.hp * 1.25)
				c.maxHp = math.floor(c.maxHp * 1.25)
				c.ad = math.floor(c.ad * 1.25)
			end
		end,
		[2] = function(c, isMember)
			if isMember then
				c.hp = math.floor(c.hp * 1.45)
				c.maxHp = math.floor(c.maxHp * 1.45)
				c.ad = math.floor(c.ad * 1.45)
			end
		end,
	},

	-- ── Singletons ───────────────────────────────────────────────────────

	Doomer = {
		-- Doom mark steals 8% AD/AP on first damage. Approximated as AD shred on first hit.
		[1] = function(c, isMember)
			if isMember then c.armorPen = (c.armorPen or 0) + 0.08 end
		end,
	},

	["Galaxy Hunter"] = {
		-- Clone gains 40% bonus AD while alive. Approximated as AD bonus.
		[1] = function(c, isMember)
			if isMember then c.ad = math.floor(c.ad * 1.40) end
		end,
	},

	Bulwark = {
		-- Shen's trait: team gains shields.
		[1] = function(c, _)
			c.shield = (c.shield or 0) + math.floor(c.maxHp * 0.10)
			c.shieldExpiresAt = math.huge
		end,
	},

	Eradicator = {
		-- Jhin: fixed AS converts AS → AD.
		[1] = function(c, isMember)
			if isMember then c.ad = math.floor(c.ad * 1.30) end
		end,
	},

	["Divine Duelist"] = {
		-- Fiora: Vitals hit for true damage. Approximated as trueDmgPct.
		[1] = function(c, isMember)
			if isMember then c.trueDmgPct = math.min(1.0, (c.trueDmgPct or 0) + 0.20) end
		end,
	},
}

-- ─── Public ───────────────────────────────────────────────────────────────

-- Counts unique champion names per trait from the player's board, then
-- returns a table of { traitName → { tier, memberIds } }.
local function computeTraits(boardSlots)
	local traitCounts = {}   -- traitName → set of champion ids
	for _, slot in pairs(boardSlots) do
		if slot then
			local def = require(ReplicatedStorage:WaitForChild("Champions")).Get(slot.championId)
			if def and def.traits then
				for _, traitName in ipairs(def.traits) do
					local s = traitCounts[traitName] or {}
					s[slot.championId] = true
					traitCounts[traitName] = s
				end
			end
		end
	end

	local active = {}
	for traitName, idSet in pairs(traitCounts) do
		local count = 0
		for _ in pairs(idSet) do count = count + 1 end
		local tier, _ = Traits.TierFor(traitName, count)
		if tier and tier > 0 then
			active[traitName] = { tier = tier, count = count }
		end
	end
	return active
end

-- Apply all active trait bonuses to every player-side combatant.
-- Call this after buildCombatants, before the first tick.
function TraitResolver.Apply(combatants, boardSlots)
	if not boardSlots then return end
	local active = computeTraits(boardSlots)

	for traitName, info in pairs(active) do
		local bonusByTier = BONUSES[traitName]
		if not bonusByTier then continue end
		local fn = bonusByTier[info.tier]
		if not fn then
			-- use highest available tier below active tier
			for t = info.tier, 1, -1 do
				if bonusByTier[t] then fn = bonusByTier[t]; break end
			end
		end
		if not fn then continue end

		for _, c in ipairs(combatants) do
			if c.side == "player" then
				local isMember = c.def and c.def.traits and
					(function()
						for _, t in ipairs(c.def.traits) do
							if t == traitName then return true end
						end
						return false
					end)()
				fn(c, isMember)
			end
		end
	end
end

return TraitResolver
