--[[
	TraitBonuses — shared bonus data, used by both the server (combat
	mutation in TraitResolver.Apply) and the client (preview merge in
	StatsPanel).

	The BONUSES table is verbatim from what TraitResolver historically
	owned; it mutates a "combatant-shaped" table in-place. ComputeAgg
	wraps that into a pure delta query: feed it a champion's base stats
	and the current board, get back a stat-delta table that can be
	merged into the existing item-aggregate.

	If you change a value here, also update the human-readable
	`tierEffects` strings in `ReplicatedStorage/Traits.lua` so the
	hover tooltip stays in sync.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Lists     = ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists")
local Champions = require(Lists:WaitForChild("Champions"))
local Traits    = require(Lists:WaitForChild("Traits"))

local TraitBonuses = {}

-- ─── Bonus mutators ────────────────────────────────────────────────────────
-- Each entry: [traitName] = { [tier] = fn(combatant, isMember) }
-- The function mutates the combatant's stat fields directly. The combatant
-- table only needs the stat fields the function touches.

local BONUSES = {

	-- ── Classes ──────────────────────────────────────────────────────────

	Bastion = {
		-- Tier 1 = 2 units: +20 Armor & MR to Bastions
		-- Tier 2 = 4 units: +35 Armor & MR to Bastions
		-- Tier 3 = 6 units: +55 Armor & MR to Bastions; non-Bastions get +20
		-- Armor / MR are flat TFT-style integers — see docs/balance/combat-math.md.
		[1] = function(c, isMember)
			if isMember then
				c.armor = c.armor + 20
				c.ward  = c.ward  + 20
			end
		end,
		[2] = function(c, isMember)
			if isMember then
				c.armor = c.armor + 35
				c.ward  = c.ward  + 35
			end
		end,
		[3] = function(c, isMember)
			if isMember then
				c.armor = c.armor + 55
				c.ward  = c.ward  + 55
			else
				c.armor = c.armor + 20
				c.ward  = c.ward  + 20
			end
		end,
	},

	Brawler = {
		-- TFT Brawler buffs members only. No bonus to non-Brawlers.
		-- Tier 1 = 2: +25% HP
		-- Tier 2 = 4: +45% HP
		-- Tier 3 = 6: +65% HP
		[1] = function(c, isMember)
			if not isMember then return end
			c.hp    = math.floor(c.hp    * 1.25)
			c.maxHp = math.floor(c.maxHp * 1.25)
		end,
		[2] = function(c, isMember)
			if not isMember then return end
			c.hp    = math.floor(c.hp    * 1.45)
			c.maxHp = math.floor(c.maxHp * 1.45)
		end,
		[3] = function(c, isMember)
			if not isMember then return end
			c.hp    = math.floor(c.hp    * 1.65)
			c.maxHp = math.floor(c.maxHp * 1.65)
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
			c.armor = c.armor + 15  -- durability-while-shielded approximation (flat armor)
			c.ward  = c.ward  + 15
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
		-- Tier 4 = 5: +45% AS to all
		[1] = function(c, _)
			c.as = c.as * 1.15
		end,
		[2] = function(c, _)
			c.as = c.as * 1.25
		end,
		[3] = function(c, _)
			c.as = c.as * 1.35
		end,
		[4] = function(c, _)
			c.as = c.as * 1.45
		end,
	},

	Marauder = {
		-- Omnivamp: % of damage dealt heals the attacker.
		-- Tier 1 = 2: members +8% omnivamp, +10% AD
		-- Tier 2 = 4: members +15% omnivamp, +20% AD
		-- Tier 3 = 6: members +22% omnivamp, +30% AD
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
		[3] = function(c, isMember)
			if not isMember then return end
			c.lifesteal = (c.lifesteal or 0) + 0.22
			c.ad = math.floor(c.ad * 1.30)
		end,
	},

	Rogue = {
		-- Rogues gain AD + AP. Approximated as AD bonus.
		-- Tier 1 = 2: +15% AD; first drop below 40% HP → brief CC immunity
		-- Tier 2 = 3: +30% AD; ccImmune
		-- Tier 3 = 4: +45% AD; ccImmune
		-- Tier 4 = 5: +60% AD; ccImmune, +0.15 dodgeChance
		[1] = function(c, isMember)
			if not isMember then return end
			c.ad = math.floor(c.ad * 1.15)
		end,
		[2] = function(c, isMember)
			if not isMember then return end
			c.ad = math.floor(c.ad * 1.30)
			c.ccImmune = true
		end,
		[3] = function(c, isMember)
			if not isMember then return end
			c.ad = math.floor(c.ad * 1.45)
			c.ccImmune = true
		end,
		[4] = function(c, isMember)
			if not isMember then return end
			c.ad = math.floor(c.ad * 1.60)
			c.ccImmune = true
			c.dodgeChance = math.min(1.0, (c.dodgeChance or 0) + 0.15)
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
		-- Summons allies (Bia/Bayin) handled in TraitEffects/Shepherd.lua.
		-- Stat-side: bonus % max-HP regen per second for Shepherd members.
		-- Tier 1 = 3 units: +5%/s, Tier 2 = 5: +8%/s, Tier 3 = 7: +12%/s.
		[1] = function(c, isMember)
			if isMember then c.regen = (c.regen or 0) + 0.05 end
		end,
		[2] = function(c, isMember)
			if isMember then c.regen = (c.regen or 0) + 0.08 end
		end,
		[3] = function(c, isMember)
			if isMember then c.regen = (c.regen or 0) + 0.12 end
		end,
	},

	Voyager = {
		-- Flexible support — approximated as small AP/AS boost.
		-- Tier 1 = 2: *1.08 AS
		-- Tier 2 = 3: *1.15 AS
		-- Tier 3 = 4: *1.20 AS
		-- Tier 4 = 5: *1.28 AS
		-- Tier 5 = 6: *1.38 AS
		[1] = function(c, isMember)
			if isMember then c.as = c.as * 1.08 end
		end,
		[2] = function(c, isMember)
			if isMember then c.as = c.as * 1.15 end
		end,
		[3] = function(c, isMember)
			if isMember then c.as = c.as * 1.20 end
		end,
		[4] = function(c, isMember)
			if isMember then c.as = c.as * 1.28 end
		end,
		[5] = function(c, isMember)
			if isMember then c.as = c.as * 1.38 end
		end,
	},

	-- ── Origins ──────────────────────────────────────────────────────────

	Arbiter = {
		-- Tier 1 = 2: members +12% crit chance, +8% armorPen
		-- Tier 2 = 3: members +20% crit chance, +15% armorPen, +0.3 critDmg
		[1] = function(c, isMember)
			if not isMember then return end
			c.critChance = math.min(1.0, (c.critChance or 0) + 0.12)
			c.armorPen   = (c.armorPen or 0) + 0.08
		end,
		[2] = function(c, isMember)
			if not isMember then return end
			c.critChance = math.min(1.0, (c.critChance or 0) + 0.20)
			c.armorPen   = (c.armorPen or 0) + 0.15
			c.critDmg    = (c.critDmg or 0) + 0.30
		end,
	},

	Psionic = {
		-- Tier 1 = 2: members +20 starting mana, +10 MR
		-- Tier 2 = 4: members +40 starting mana, +20 MR, +3 manaPerHit
		-- MR is flat (TFT scale); see docs/balance/combat-math.md.
		[1] = function(c, isMember)
			if not isMember then return end
			c.mana = math.min(c.maxMana, (c.mana or 0) + 20)
			c.ward = (c.ward or 0) + 10
		end,
		[2] = function(c, isMember)
			if not isMember then return end
			c.mana = math.min(c.maxMana, (c.mana or 0) + 40)
			c.ward = (c.ward or 0) + 20
			c.manaPerHit = (c.manaPerHit or 0) + 3
		end,
	},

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
		-- Tier 1 = 2: members +0.08 execThresh
		-- Tier 2 = 4: members +0.12 execThresh
		-- Tier 3 = 6: members +0.18 execThresh, team +0.08 armorPen
		-- Tier 4 = 9: members +0.25 execThresh, team +0.12 armorPen
		[1] = function(c, isMember)
			if isMember then c.execThresh = (c.execThresh or 0) + 0.08 end
		end,
		[2] = function(c, isMember)
			if isMember then c.execThresh = (c.execThresh or 0) + 0.12 end
		end,
		[3] = function(c, isMember)
			if isMember then c.execThresh = (c.execThresh or 0) + 0.18 end
			c.armorPen = (c.armorPen or 0) + 0.08
		end,
		[4] = function(c, isMember)
			if isMember then c.execThresh = (c.execThresh or 0) + 0.25 end
			c.armorPen = (c.armorPen or 0) + 0.12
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
		-- Tier 1 = 1: *1.05 AS
		-- Tier 2 = 3: *1.10 AS + 2% regen
		-- Tier 3 = 5: *1.15 AS + 3% regen
		-- Tier 4 = 7: *1.22 AS + 4% regen
		-- Tier 5 = 10: *1.30 AS + 6% regen
		[1] = function(c, isMember)
			if isMember then c.as = c.as * 1.05 end
		end,
		[2] = function(c, isMember)
			if isMember then
				c.as = c.as * 1.10
				c.regen = (c.regen or 0) + 0.02
			end
		end,
		[3] = function(c, isMember)
			if isMember then
				c.as = c.as * 1.15
				c.regen = (c.regen or 0) + 0.03
			end
		end,
		[4] = function(c, isMember)
			if isMember then
				c.as = c.as * 1.22
				c.regen = (c.regen or 0) + 0.04
			end
		end,
		[5] = function(c, isMember)
			if isMember then
				c.as = c.as * 1.30
				c.regen = (c.regen or 0) + 0.06
			end
		end,
	},

	Meeple = {
		-- Bonus HP + Meep-empowered abilities (handled in ability casting).
		-- Tier 1 = 3: +100 HP
		-- Tier 2 = 5: +400 HP
		-- Tier 3 = 7: +400 HP, +20 starting mana
		-- Tier 4 = 10: +800 HP, +30 starting mana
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
		[4] = function(c, isMember)
			if isMember then
				c.hp = math.floor(c.hp + 800)
				c.maxHp = math.floor(c.maxHp + 800)
				c.mana = math.min(c.maxMana, (c.mana or 0) + 30)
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
		-- Tier 1 = 3: *1.05 HP
		-- Tier 2 = 4: *1.10 HP + *1.10 AD
		-- Tier 3 = 5: *1.15 HP + *1.15 AD
		-- Tier 4 = 6: *1.22 HP + *1.22 AD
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
		[3] = function(c, isMember)
			if isMember then
				c.hp = math.floor(c.hp * 1.15)
				c.maxHp = math.floor(c.maxHp * 1.15)
				c.ad = math.floor(c.ad * 1.15)
			end
		end,
		[4] = function(c, isMember)
			if isMember then
				c.hp = math.floor(c.hp * 1.22)
				c.maxHp = math.floor(c.maxHp * 1.22)
				c.ad = math.floor(c.ad * 1.22)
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
		-- Tier 1 = 3: *1.25 HP + *1.25 AD
		-- Tier 2 = 4: *1.45 HP + *1.45 AD
		-- Tier 3 = 6: *1.65 HP + *1.65 AD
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
		[3] = function(c, isMember)
			if isMember then
				c.hp = math.floor(c.hp * 1.65)
				c.maxHp = math.floor(c.maxHp * 1.65)
				c.ad = math.floor(c.ad * 1.65)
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
		-- The actual enemy armor/MR shred lives in TraitEffects.onCombatStart;
		-- we keep this entry empty so the trait still registers as "active" and
		-- propagates into activeTraits, but no stat-side approximation runs.
		[1] = function(_, _) end,
	},

	["Divine Duelist"] = {
		-- Fiora: Vitals hit for true damage. Approximated as trueDmgPct.
		[1] = function(c, isMember)
			if isMember then c.trueDmgPct = math.min(1.0, (c.trueDmgPct or 0) + 0.20) end
		end,
	},

	Commander = {
		-- Sona: all allies +15% AS, +10% AD; Sona also +25 starting mana.
		[1] = function(c, isMember)
			c.as = c.as * 1.15
			c.ad = math.floor(c.ad * 1.10)
			if isMember then
				c.mana = math.min(c.maxMana, (c.mana or 0) + 25)
			end
		end,
	},

	["Dark Lady"] = {
		-- Morgana: all allies +12 MR, +8 Armor; member gets an additional +20 MR.
		-- Flat armor/MR (TFT scale).
		[1] = function(c, isMember)
			c.ward  = (c.ward or 0) + 12
			c.armor = (c.armor or 0) + 8
			if isMember then
				c.ward = (c.ward or 0) + 20
			end
		end,
	},

	["Factory New"] = {
		-- Graves: +35% AD, +0.10 critChance (permanent upgrade approximation).
		[1] = function(c, isMember)
			if not isMember then return end
			c.ad        = math.floor(c.ad * 1.35)
			c.critChance = math.min(1.0, (c.critChance or 0) + 0.10)
		end,
	},

	["Gun Goddess"] = {
		-- Miss Fortune: +20% AD, +0.15 critChance, +0.15 armorPen (combined offensive mode).
		[1] = function(c, isMember)
			if not isMember then return end
			c.ad         = math.floor(c.ad * 1.20)
			c.critChance = math.min(1.0, (c.critChance or 0) + 0.15)
			c.armorPen   = (c.armorPen or 0) + 0.15
		end,
	},

	Oracle = {
		-- Tahm Kench: +0.04 regen (% max HP/s) + 20 starting mana.
		[1] = function(c, isMember)
			if not isMember then return end
			c.regen = (c.regen or 0) + 0.04
			c.mana  = math.min(c.maxMana, (c.mana or 0) + 20)
		end,
	},

	["Party Animal"] = {
		-- Blitzcrank: sets partyAnimal flag + +0.03 regen.
		-- The untargetable/heal-below-30%-HP mechanic is handled in CombatSim.
		[1] = function(c, isMember)
			if not isMember then return end
			c.partyAnimal = true
			c.regen = (c.regen or 0) + 0.03
		end,
	},

	-- NOTE: Redeemer is handled specially in TraitResolver.Apply below
	-- because it needs a count of other active traits at apply time.
	-- The entry here is a placeholder; the real logic is injected dynamically.
	Redeemer = {
		[1] = function(c, _) end,  -- overridden in Apply
	},
}

TraitBonuses.BONUSES = BONUSES

-- ─── Active-trait counter (mirrors TraitResolver.computeTraits) ─────────
local function computeActive(boardSlots)
	if type(boardSlots) ~= "table" then return {} end
	local traitChamps = {}
	for _, slot in pairs(boardSlots) do
		if type(slot) == "table" and slot.championId then
			local def = Champions.Get(slot.championId)
			if def and def.traits then
				for _, t in ipairs(def.traits) do
					local s = traitChamps[t] or {}
					s[slot.championId] = true
					traitChamps[t] = s
				end
			end
		end
	end
	local active = {}
	for traitName, idSet in pairs(traitChamps) do
		local count = 0
		for _ in pairs(idSet) do count = count + 1 end
		local tier = Traits.TierFor(traitName, count)
		if tier and tier > 0 then active[traitName] = tier end
	end
	return active
end

-- ─── Public: preview delta for one champion ────────────────────────────
-- Returns a stat-delta table you can merge into the item-aggregate (`agg`)
-- used by StatsPanel. Keys mirror the combatant field names so the same
-- breakdown functions just work:
--   ad, hp, maxHp, armor, ward, as, lifesteal, regen, manaPerHit,
--   critChance, critDmg, armorPen, dodgeChance, shield, trueDmgPct, mana
--
-- Multiplicative AS bonuses are folded into the additive `as` delta;
-- StatsPanel's AS breakdown adds it on top of `base.as`.
function TraitBonuses.ComputeAgg(championId, boardSlots, baseStats)
	local def = Champions.Get(championId)
	if not def then return {} end

	-- Build a fake combatant initialized from baseStats. BONUSES funcs
	-- mutate this table in-place; we read the deltas afterward.
	--
	-- NOTE on mana: `baseStats.mana` from StatsPanel.ShowForModel is the
	-- ability's max-mana cost (def.ability.manaCost), NOT the unit's current
	-- mana. The BONUSES that grant Conduit / Psionic / Meeple / Commander /
	-- Oracle their "starting mana" effect do `c.mana = min(c.maxMana, c.mana + N)`.
	-- So fake.mana starts at 0 (representing 0 starting mana) and fake.maxMana
	-- mirrors the cap. The delta is then surfaced as `agg.startMana` to match
	-- what STAT_DEFS reads for the Mana row.
	local b = baseStats or {}
	local fake = {
		def       = def,
		ad        = b.ad or 0,
		hp        = b.hp or 0,
		maxHp     = b.hp or 0,
		armor     = b.armor or 0,
		ward      = b.ward or 0,
		as        = b.as or 0,
		mana      = 0,
		maxMana   = b.mana or 100,
		shield    = 0,
		lifesteal = 0,
		regen     = 0,
		manaPerHit = 0,
		rampPerHit = 0,
		critChance = 0,
		critDmg    = 0,
		armorPen   = 0,
		dodgeChance = 0,
		trueDmgPct = 0,
		ccImmune   = false,
		execThresh = 0,
		sniperTier = 0,
		replicatorStrength = 0,
	}

	-- Snapshot baseline so we can compute deltas after BONUSES runs.
	local before = {}
	for k, v in pairs(fake) do
		if type(v) == "number" then before[k] = v end
	end

	local active = computeActive(boardSlots)
	local activeTraitCount = 0
	for _ in pairs(active) do activeTraitCount = activeTraitCount + 1 end

	local membership = {}
	for _, t in ipairs(def.traits or {}) do membership[t] = true end

	for traitName, tier in pairs(active) do
		local bonusByTier = BONUSES[traitName]
		if bonusByTier then
			local fn = bonusByTier[tier]
			if not fn then
				for t = tier, 1, -1 do
					if bonusByTier[t] then fn = bonusByTier[t]; break end
				end
			end
			if traitName == "Redeemer" then
				local others = activeTraitCount - 1
				fn = function(c, _)
					c.as    = c.as * (1 + 0.03 * others)
					c.armor = (c.armor or 0) + 4 * others  -- +4 flat armor per other trait
				end
			end
			if fn then
				fn(fake, membership[traitName] == true)
			end
		end
	end

	-- Stat-field → agg-field remap. Most fields keep their name (additive
	-- delta), but a few need a different key so the merged `agg` reads the
	-- way StatsPanel's STAT_DEFS breakdown functions expect.
	local agg = {}
	for k, v0 in pairs(before) do
		local v1 = fake[k]
		if type(v1) == "number" and v1 ~= v0 then
			if k == "as" then
				-- AS row reads agg.asMult as a multiplier on base.as.
				if v0 > 0 then
					agg.asMult = (agg.asMult or 0) + (v1 / v0 - 1)
				end
			elseif k == "mana" then
				-- Mana row reads agg.startMana for the "starting mana" indicator;
				-- base.mana is the cost ceiling and doesn't move.
				agg.startMana = (agg.startMana or 0) + (v1 - v0)
			else
				agg[k] = v1 - v0
			end
		end
	end
	return agg
end

return TraitBonuses
