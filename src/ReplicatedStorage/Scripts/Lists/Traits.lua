--[[
	Trait definitions.

	Schema:
	  category    = 'origin' | 'class' | 'singleton'
	  tiers       = ascending unique-champion counts to activate each tier
	  description = one-line flavor / what the trait conceptually does
	  tierEffects = array of strings (same length as tiers) — the actual
	                in-game number for each breakpoint. These mirror the
	                values applied in TraitResolver.BONUSES so the tooltip
	                says what the engine does.
	  color       = UI accent

	If you change a value in TraitResolver.BONUSES, update tierEffects here.
--]]

local TierColors = {
	[0] = Color3.fromRGB(120, 130, 150),
	[1] = Color3.fromRGB(184, 115,  51),
	[2] = Color3.fromRGB(192, 192, 200),
	[3] = Color3.fromRGB(255, 196,  64),
	[4] = Color3.fromRGB(220, 130, 240),
}

local Origins = {
	Anima = {
		category = "origin",
		tiers = { 3, 6 },
		description = "Anima units channel raw tech, gaining bonus Health and Attack Damage.",
		tierEffects = {
			"+10% Health and Attack Damage to Animas",
			"+20% Health and Attack Damage to Animas",
		},
		color = Color3.fromRGB(255, 180, 100),
	},
	Arbiter = {
		category = "origin",
		tiers = { 2, 3 },
		description = "Arbiters carry divine law — crit and armor penetration scale with the trait.",
		tierEffects = {
			"+12% Crit Chance, +8% Armor Pen to Arbiters",
			"+20% Crit Chance, +15% Armor Pen, +30% Crit Damage to Arbiters",
		},
		color = Color3.fromRGB(255, 200, 100),
	},
	["Dark Star"] = {
		category = "origin",
		tiers = { 2, 4, 6, 9 },
		description = "Dark Stars execute low-health enemies through their event horizon.",
		tierEffects = {
			"+8% execute threshold for Dark Stars",
			"+12% execute threshold for Dark Stars",
			"+18% execute threshold; team +8% Armor Pen",
			"+25% execute threshold; team +12% Armor Pen",
		},
		color = Color3.fromRGB(180,  80, 220),
	},
	Mecha = {
		category = "origin",
		tiers = { 3, 4, 6 },
		description = "Mechas transform mid-fight, gaining a flat boost to Health and Attack Damage.",
		tierEffects = {
			"+25% Health and AD to Mechas",
			"+45% Health and AD to Mechas",
			"+65% Health and AD to Mechas",
		},
		color = Color3.fromRGB(170, 170, 200),
	},
	Meeple = {
		category = "origin",
		tiers = { 3, 5, 7, 10 },
		description = "Meeple summon Meeps that boost their Health and starting mana.",
		tierEffects = {
			"+100 Health to Meeple",
			"+400 Health to Meeple",
			"+400 Health, +20 starting Mana to Meeple",
			"+800 Health, +30 starting Mana to Meeple",
		},
		color = Color3.fromRGB(180, 220, 120),
	},
	["N.O.V.A."] = {
		category = "origin",
		tiers = { 2, 5 },
		description = "N.O.V.A. units broadcast a power surge to the whole team.",
		tierEffects = {
			"+10% Attack Speed to your whole team",
			"+20% Attack Speed to your whole team",
		},
		color = Color3.fromRGB( 90, 220, 255),
	},
	Primordian = {
		category = "origin",
		tiers = { 2, 3 },
		description = "Primordians grow more bestial, gaining bonus Attack Damage.",
		tierEffects = {
			"+10% Attack Damage to Primordians",
			"+20% Attack Damage to Primordians",
		},
		color = Color3.fromRGB(110, 200, 110),
	},
	Psionic = {
		category = "origin",
		tiers = { 2, 4 },
		description = "Psionics start fights with bonus mana and natural magic resist.",
		tierEffects = {
			"+20 starting Mana, +10 Magic Resist to Psionics",
			"+40 starting Mana, +20 Magic Resist, +3 Mana on hit to Psionics",
		},
		color = Color3.fromRGB(180, 140, 255),
	},
	["Space Groove"] = {
		category = "origin",
		tiers = { 1, 3, 5, 7, 10 },
		description = "Groovians enter the Groove, ramping Attack Speed and regenerating Health.",
		tierEffects = {
			"+5% Attack Speed to Groovians",
			"+10% Attack Speed, +2% HP Regen to Groovians",
			"+15% Attack Speed, +3% HP Regen to Groovians",
			"+22% Attack Speed, +4% HP Regen to Groovians",
			"+30% Attack Speed, +6% HP Regen to Groovians",
		},
		color = Color3.fromRGB(255, 120, 200),
	},
	Stargazer = {
		category = "origin",
		tiers = { 3, 4, 5, 6 },
		description = "Stargazers chart the heavens, gaining Health and Attack Damage.",
		tierEffects = {
			"+5% Health to Stargazers",
			"+10% Health and AD to Stargazers",
			"+15% Health and AD to Stargazers",
			"+22% Health and AD to Stargazers",
		},
		color = Color3.fromRGB(160, 200, 255),
	},
	Timebreaker = {
		category = "origin",
		tiers = { 2, 3, 4 },
		description = "Timebreakers warp the tempo of combat, accelerating attacks team-wide.",
		tierEffects = {
			"+15% Attack Speed to your team",
			"+15% Attack Speed to your team",
			"+15% to team; Timebreakers gain an additional +50%",
		},
		color = Color3.fromRGB(220, 220, 100),
	},
}

local Classes = {
	Bastion = {
		category = "class",
		tiers = { 2, 4, 6 },
		description = "Bastions are walls of metal, gaining heavy Armor and Magic Resist.",
		tierEffects = {
			"+20 Armor & MR to Bastions",
			"+35 Armor & MR to Bastions",
			"+55 Armor & MR to Bastions, +20 to non-Bastions",
		},
		color = Color3.fromRGB(180, 200, 220),
	},
	Brawler = {
		category = "class",
		tiers = { 2, 4, 6 },
		description = "Brawlers have massive Health pools.",
		tierEffects = {
			"+25% Health to Brawlers",
			"+45% Health to Brawlers",
			"+65% Health to Brawlers",
		},
		color = Color3.fromRGB(220, 120,  80),
	},
	Challenger = {
		category = "class",
		tiers = { 2, 3, 4, 5 },
		description = "Challengers dash to a new target on kill and rush down the enemy line.",
		tierEffects = {
			"+15% Attack Speed to your team; Challengers gain +20% AS for 4s on kill",
			"+25% Attack Speed; on-kill bonus rises to +30%",
			"+35% Attack Speed; on-kill bonus rises to +40%",
			"+45% Attack Speed; on-kill bonus rises to +50%",
		},
		color = Color3.fromRGB(220,  90, 100),
	},
	Conduit = {
		category = "class",
		tiers = { 2, 3, 4, 5 },
		description = "Conduits channel extra mana on combat start and on hit.",
		tierEffects = {
			"+15 starting Mana to Conduits",
			"+25 starting Mana to Conduits",
			"+40 starting Mana and +3 Mana per hit to Conduits",
			"+40 starting Mana and +3 Mana per hit to Conduits",
		},
		color = Color3.fromRGB(255, 230, 120),
	},
	Fateweaver = {
		category = "class",
		tiers = { 2, 4 },
		description = "Fateweavers tilt the dice — extra crit and team-wide crit damage.",
		tierEffects = {
			"+10% Crit Chance to Fateweavers",
			"+20% Crit Chance and +25% Crit Damage to your team",
		},
		color = Color3.fromRGB(180, 220, 255),
	},
	Marauder = {
		category = "class",
		tiers = { 2, 4, 6 },
		description = "Marauders convert damage dealt into healing and shield overflow.",
		tierEffects = {
			"+8% Omnivamp, +10% AD to Marauders; overheal becomes Shield",
			"+15% Omnivamp, +20% AD to Marauders; overheal becomes Shield",
			"+22% Omnivamp, +30% AD to Marauders; overheal becomes Shield",
		},
		color = Color3.fromRGB(200, 100,  90),
	},
	Replicator = {
		category = "class",
		tiers = { 2, 4 },
		description = "Replicators cast their ability a second time at reduced strength.",
		tierEffects = {
			"Replicator abilities recast at 25% strength",
			"Replicator abilities recast at 50% strength",
		},
		color = Color3.fromRGB(220, 220, 220),
	},
	Rogue = {
		category = "class",
		tiers = { 2, 3, 4, 5 },
		description = "Rogues hit harder and shrug off crowd control.",
		tierEffects = {
			"+15% Attack Damage to Rogues",
			"+30% Attack Damage and CC Immunity to Rogues",
			"+45% Attack Damage and CC Immunity to Rogues",
			"+60% Attack Damage, CC Immunity, +15% Dodge to Rogues",
		},
		color = Color3.fromRGB(140,  90, 200),
	},
	Shepherd = {
		category = "class",
		tiers = { 3, 5, 7 },
		description = "Shepherds bond with the stars, regenerating Health over the fight.",
		tierEffects = {
			"+5% HP Regen to Shepherds",
			"+8% HP Regen to Shepherds",
			"+12% HP Regen to Shepherds",
		},
		color = Color3.fromRGB(140, 220, 200),
	},
	Sniper = {
		category = "class",
		tiers = { 2, 3, 4 },
		description = "Snipers deal more damage the farther their target is.",
		tierEffects = {
			"+15% damage per hex of distance",
			"+25% damage per hex of distance",
			"+35% damage per hex of distance",
		},
		color = Color3.fromRGB(140, 220, 140),
	},
	Vanguard = {
		category = "class",
		tiers = { 2, 4, 6 },
		description = "Vanguards open combat with a shield from their own Health pool.",
		tierEffects = {
			"15% max Health Shield to Vanguards",
			"25% max Health Shield to Vanguards",
			"40% max Health Shield and +10% Armor while shielded",
		},
		color = Color3.fromRGB(160, 200, 255),
	},
	Voyager = {
		category = "class",
		tiers = { 2, 3, 4, 5, 6 },
		description = "Voyagers anchor the team, accelerating allies' Attack Speed.",
		tierEffects = {
			"+8% Attack Speed to Voyagers",
			"+15% Attack Speed to Voyagers",
			"+20% Attack Speed to Voyagers",
			"+28% Attack Speed to Voyagers",
			"+38% Attack Speed to Voyagers",
		},
		color = Color3.fromRGB(120, 180, 240),
	},
}

local Singletons = {
	Bulwark = {
		category = "singleton",
		tiers = { 1 },
		description = "Shen anchors the line — the whole team gains a max-Health shield.",
		tierEffects = {
			"10% max Health Shield to your team",
		},
		color = Color3.fromRGB(200, 200, 200),
	},
	Commander = {
		category = "singleton",
		tiers = { 1 },
		description = "Sona conducts the team, sharing offensive stats and starting with bonus mana.",
		tierEffects = {
			"+15% AS, +10% AD to your team; Sona starts with +25 Mana",
		},
		color = Color3.fromRGB(200, 200, 200),
	},
	["Dark Lady"] = {
		category = "singleton",
		tiers = { 1 },
		description = "Morgana's darkness wards the team against magic.",
		tierEffects = {
			"+12% Ward and +8% Armor to your team; Morgana gains +20% Ward",
		},
		color = Color3.fromRGB(200, 200, 200),
	},
	["Divine Duelist"] = {
		category = "singleton",
		tiers = { 1 },
		description = "Fiora's strikes pierce armor — part of her damage is dealt as true damage.",
		tierEffects = {
			"+20% of Fiora's damage is dealt as True damage",
		},
		color = Color3.fromRGB(200, 200, 200),
	},
	Doomer = {
		category = "singleton",
		tiers = { 1 },
		description = "Vex's doom marks enemies for execution — she carves through their armor.",
		tierEffects = {
			"+8% Armor Penetration to Vex",
		},
		color = Color3.fromRGB(200, 200, 200),
	},
	Eradicator = {
		category = "singleton",
		tiers = { 1 },
		description = "Jhin's presence erodes the enemy team's defenses.",
		tierEffects = {
			"Enemies have 30% less Armor and Magic Resist",
		},
		color = Color3.fromRGB(200, 200, 200),
	},
	["Factory New"] = {
		category = "singleton",
		tiers = { 1 },
		description = "Graves keeps refining his loadout, gaining Attack Damage and crit.",
		tierEffects = {
			"+35% Attack Damage and +10% Crit Chance to Graves",
		},
		color = Color3.fromRGB(200, 200, 200),
	},
	["Galaxy Hunter"] = {
		category = "singleton",
		tiers = { 1 },
		description = "Zed feeds off his clones — every active clone amps his damage.",
		tierEffects = {
			"+40% Attack Damage to Zed while at least one clone is alive",
		},
		color = Color3.fromRGB(200, 200, 200),
	},
	["Gun Goddess"] = {
		category = "singleton",
		tiers = { 1 },
		description = "Miss Fortune unloads with brutal precision.",
		tierEffects = {
			"+20% Attack Damage, +15% Crit Chance, +15% Armor Pen to Miss Fortune",
		},
		color = Color3.fromRGB(200, 200, 200),
	},
	Oracle = {
		category = "singleton",
		tiers = { 1 },
		description = "Tahm Kench gorges himself — sustained healing and a hefty mana pool.",
		tierEffects = {
			"+4% max-HP Regen and +20 starting Mana to Tahm Kench",
		},
		color = Color3.fromRGB(200, 200, 200),
	},
	["Party Animal"] = {
		category = "singleton",
		tiers = { 1 },
		description = "Blitzcrank bounces back — drop below 30% HP and he goes untargetable while healing.",
		tierEffects = {
			"+3% Regen; once per fight below 30% HP, Blitzcrank becomes untargetable and heals 4% max HP/s for 3s",
		},
		color = Color3.fromRGB(255, 100, 180),
	},
	Redeemer = {
		category = "singleton",
		tiers = { 1 },
		description = "Karma scales with the diversity of your roster — every other active trait empowers the team.",
		tierEffects = {
			"+3% Attack Speed and +2% Armor per other active trait, to your whole team",
		},
		color = Color3.fromRGB(200, 200, 200),
	},
}

local Definitions = {}
for k, v in pairs(Origins)    do Definitions[k] = v end
for k, v in pairs(Classes)    do Definitions[k] = v end
for k, v in pairs(Singletons) do Definitions[k] = v end

local Traits = {}
Traits.TierColors  = TierColors
Traits.Definitions = Definitions
Traits.Origins     = Origins
Traits.Classes     = Classes
Traits.Singletons  = Singletons

function Traits.Get(name)
	return Definitions[name]
end

function Traits.TierFor(name, count)
	local def = Definitions[name]
	if not def or count <= 0 then return 0, nil end
	local tier = 0
	for i, threshold in ipairs(def.tiers) do
		if count >= threshold then
			tier = i
		else
			return tier, threshold
		end
	end
	return tier, nil
end

return Traits
