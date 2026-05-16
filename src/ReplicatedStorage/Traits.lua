--[[
	Trait definitions — TFT Set 17 (Space Gods).
	Breakpoints + descriptions generated from Riot Community Dragon.

	Schema:
	  category    = 'origin' | 'class' | 'singleton'
	  tiers       = ascending unique-champion counts to activate each tier
	  description = top-level trait text
	  color       = UI accent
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
		description = "After losing a player combat, gain X Tech, plus additional Tech equal to X times the length of your loss streak. Additionally, gain X Tech per Anima takedown. Each time Animas get X Tech, they prototype new Anima Weapons. You can take th...",
		color = Color3.fromRGB(255, 180, 100),
	},
	Arbiter = {
		category = "origin",
		tiers = { 2, 3 },
		description = "Scribe a unique divine law, allowing you to choose an effect to apply to Arbiters when a chosen cause occurs. (X) Choose a cause and effect for your law (X) Effects are stronger.",
		color = Color3.fromRGB(255, 200, 100),
	},
	["Dark Star"] = {
		category = "origin",
		tiers = { 2, 4, 6, 9 },
		description = "(X) Dark Stars create a black hole that consumes enemies at X% X% max health. (X) AND they gain X% . (X) AND the strongest Dark Star unit goes supermassive, gaining X% effectiveness from Dark Star, and creates 2 minor Black Holes. (X) Al...",
		color = Color3.fromRGB(180,  80, 220),
	},
	Mecha = {
		category = "origin",
		tiers = { 3, 4, 6 },
		description = "Innate: Mecha units can transform into their Ultimate form, upgrading their ability and gaining X% Health. Transformed Mechas take up two team slots and count twice for the Mecha trait. (X) Energy Cells: Mechas gain X%&nbsp;. (X) Overclo...",
		color = Color3.fromRGB(170, 170, 200),
	},
	Meeple = {
		category = "origin",
		tiers = { 3, 5, 7, 10 },
		description = "Meeple attract Meeps that empower Meeple abilities in meepy ways. They also gain bonus Health. (X) X , X (X) X , X (X) X , X . Create a Cloning Slot on your bench. Gain gold and a 1-star copy of the champion placed there when cloning com...",
		color = Color3.fromRGB(180, 220, 120),
	},
	["N.O.V.A."] = {
		category = "origin",
		tiers = { 2, 5 },
		description = "(X) X seconds into combat, N.O.V.A. grant a power surge to allies based on champions. (X) Gain a Striker selector. The chosen N.O.V.A. activates their Strike during the power surge. Aatrox: Ally Damage X% Shred and Sunders enemies Aatrox...",
		color = Color3.fromRGB( 90, 220, 255),
	},
	Primordian = {
		category = "origin",
		tiers = { 2, 3 },
		description = "(X) Dealing damage spawns Swarmlings based on unique Primordian star level. (X) Spawn X% more Swarmlings! After each player combat, gain a random 1 or 2-cost champion. X% of damage taken contributes to damage dealt.",
		color = Color3.fromRGB(110, 200, 110),
	},
	Psionic = {
		category = "origin",
		tiers = { 2, 4 },
		description = "Gain Psionic items that can be equipped to any ally. (X) Gain the X (X) Gain the X, Psionic items gain extra effects on Psionic units",
		color = Color3.fromRGB(180, 140, 255),
	},
	["Space Groove"] = {
		category = "origin",
		tiers = { 1, 3, 5, 7, 10 },
		description = "(X) Groovians can enter . While in it, they gain Attack Speed and max Health Regen, increased per Groovian on your team. (X) All Groovians start combat in for X seconds. (X) Each second spent in grants X% stacking Attack Damage and Abili...",
		color = Color3.fromRGB(255, 120, 200),
	},
	Stargazer = {
		category = "origin",
		tiers = { 3, 4, 5, 6 },
		description = "Stargazers chart a different constellation every game. This game: The Boar . Gain gold after winning player combat. Allies in empowered hexes gain X% Health, Attack Damage, and Ability Power. Stargazers gain more. (Gold Earned: X) (X) X ...",
		color = Color3.fromRGB(160, 200, 255),
	},
	Timebreaker = {
		category = "origin",
		tiers = { 2, 3, 4 },
		description = "(X) Allies gain X% Attack Speed. (X) AND When you lose, gain free rerolls. When you win, store XP in a Temporal Core (scales with stage). (X) AND Timebreakers gain an additional X% Attack Speed Rerolls on Loss: X XP on Win: X",
		color = Color3.fromRGB(220, 220, 100),
	},
}

local Classes = {
	Bastion = {
		category = "class",
		tiers = { 2, 4, 6 },
		description = "Your team gains X Armor and Magic Resist. Bastions gain more, and the value doubles in the first X seconds of combat. (X) X (X) X (X) X ; Non-Bastions gain an additional X .",
		color = Color3.fromRGB(180, 200, 220),
	},
	Brawler = {
		category = "class",
		tiers = { 2, 4, 6 },
		description = "Your team gains X% Health. Brawlers gain more. (X) +X% maximum Health",
		color = Color3.fromRGB(220, 120,  80),
	},
	Challenger = {
		category = "class",
		tiers = { 2, 3, 4, 5 },
		description = "Your team gains X% Attack Speed. Challengers gain bonus Attack Speed. When their target dies, Challengers dash to a new target and increase their Attack Speed bonus by X% for X seconds. (X) X%&nbsp; (X) X%&nbsp; (X) X%&nbsp; (X) X%&nbsp;",
		color = Color3.fromRGB(220,  90, 100),
	},
	Conduit = {
		category = "class",
		tiers = { 2, 3, 4, 5 },
		description = "Innate: Conduits gain X% additional Mana from all sources. Your team gains Mana Regen, increased for Conduits. (X) X | X",
		color = Color3.fromRGB(255, 230, 120),
	},
	Fateweaver = {
		category = "class",
		tiers = { 2, 4 },
		description = "Innate: Fateweavers have Precision . (X) Chance effects on abilities are Lucky . (X) Gain X% Crit Chance and X%&nbsp;Crit Damage. Critical strikes are also Lucky . Lucky: Check twice and take the better outcome.",
		color = Color3.fromRGB(180, 220, 255),
	},
	Marauder = {
		category = "class",
		tiers = { 2, 4, 6 },
		description = "Your team gains X% Omnivamp. Marauders gain more Omnivamp, Attack Damage, and their Omnivamp overhealing is converted into Shield (up to X% max Health.) (X) X% , X% (X) X% , X% (X) X% , X% .",
		color = Color3.fromRGB(200, 100,  90),
	},
	Replicator = {
		category = "class",
		tiers = { 2, 4 },
		description = "Replicator abilities occur a second time at reduced effectiveness. (X) X% strength",
		color = Color3.fromRGB(220, 220, 220),
	},
	Rogue = {
		category = "class",
		tiers = { 2, 3, 4, 5 },
		description = "Rogues gain Attack Damage and Ability Power. The first time they fall below X% health, they slip into shadows. Enemies targeting them are redirected to a nearby unit, preferring Tanks. (X) X% (X) X% (X) X% (X) X%",
		color = Color3.fromRGB(140,  90, 200),
	},
	Shepherd = {
		category = "class",
		tiers = { 3, 5, 7 },
		description = "Shepherds summon the Bond of the Stars to aid them in battle. (X) Summon Bia (X) Summon Bayin (X) Bia and Bayin's bond grows deeper Bia and Bayin's power are increased by the total star level of all Shepherds.",
		color = Color3.fromRGB(140, 220, 200),
	},
	Sniper = {
		category = "class",
		tiers = { 2, 3, 4 },
		description = "Snipers gain Damage Amp, increased against targets farther away. (X) X%&nbsp;; +X%&nbsp; per hex (X) X%&nbsp;; +X%&nbsp; per hex (X) X%&nbsp;; +X%&nbsp; per hex",
		color = Color3.fromRGB(140, 220, 140),
	},
	Vanguard = {
		category = "class",
		tiers = { 2, 4, 6 },
		description = "Vanguards gain X% Durability while Shielded. Combat start and X%&nbsp;Health: Gain a max Health Shield for X&nbsp;seconds. (X) X% max Health (X) X% max Health (X) X% max Health; X%&nbsp; while Shielded",
		color = Color3.fromRGB(160, 200, 255),
	},
	Voyager = {
		category = "class",
		tiers = { 2, 3, 4, 5, 6 },
		description = "Combat Start: Your Tanks gain a Shield for X seconds. Your other allies gain Damage Amp. Voyagers gain double. (X) X Shield; X%",
		color = Color3.fromRGB(120, 180, 240),
	},
}

local Singletons = {
	Bulwark = {
		category = "singleton",
		tiers = { 1 },
		description = "Summon a placeable relic. At the start of combat, it grants adjacent allies a X% max Health shield and X% Attack Speed.",
		color = Color3.fromRGB(200, 200, 200),
	},
	Commander = {
		category = "singleton",
		tiers = { 1 },
		description = "(X) Sona gives you a random Command Mod every X rounds which allows you to alter the way an ally behaves during combat. Command Mods last X player combats even if they are not equipped.",
		color = Color3.fromRGB(200, 200, 200),
	},
	["Dark Lady"] = {
		category = "singleton",
		tiers = { 1 },
		description = "Your team gains X% Durability, increased to X% when Morgana is in her Dark Form.",
		color = Color3.fromRGB(200, 200, 200),
	},
	["Divine Duelist"] = {
		category = "singleton",
		tiers = { 1 },
		description = "Your Tactician heals for X% of player damage dealt from winning. Fiora always wins a one on one duel.",
		color = Color3.fromRGB(200, 200, 200),
	},
	Doomer = {
		category = "singleton",
		tiers = { 1 },
		description = "Combat Start: Mark all enemies with Doom. The first time enemies are damaged each combat, their Doom is consumed, stealing X% Attack Damage and Ability Power from them and granting it to your strongest Vex.",
		color = Color3.fromRGB(200, 200, 200),
	},
	Eradicator = {
		category = "singleton",
		tiers = { 1 },
		description = "Enemies have X% less Armor and Magic Resist.",
		color = Color3.fromRGB(200, 200, 200),
	},
	["Factory New"] = {
		category = "singleton",
		tiers = { 1 },
		description = "After participating in combat, open an armory to purchase a permanent upgrade for your strongest Graves. Every X upgrades, future upgrades will take an additional round. Next Upgrade: X Rounds.",
		color = Color3.fromRGB(200, 200, 200),
	},
	["Galaxy Hunter"] = {
		category = "singleton",
		tiers = { 1 },
		description = "Zed is obtained from the Invader Zed augment. While at least one clone is alive, Zed gains X% bonus Attack Damage.",
		color = Color3.fromRGB(200, 200, 200),
	},
	["Gun Goddess"] = {
		category = "singleton",
		tiers = { 1 },
		description = "When you field Miss Fortune, choose between Conduit Mode, Challenger Mode, and Replicator Mode. Miss Fortune has a unique ability based on her mode and gains the associated trait.",
		color = Color3.fromRGB(200, 200, 200),
	},
	Oracle = {
		category = "singleton",
		tiers = { 1 },
		description = "Every X rounds, Tahm Kench grants a reward! Rounds Remaining: X Last Reward: X",
		color = Color3.fromRGB(200, 200, 200),
	},
	["Party Animal"] = {
		category = "singleton",
		tiers = { 1 },
		description = "Once per combat, after falling below X% percent Health, become untargetable and repair X% max Health per second. Upon reaching full Health, or when no other allies remain, return to combat. If fully healed, for the rest of combat Blitzcr...",
		color = Color3.fromRGB(255, 100, 180),
	},
	Redeemer = {
		category = "singleton",
		tiers = { 1 },
		description = "(X) For each non-unique trait you have active, your team gains X%/X%/X% Attack Speed, and X/X/X Armor and Magic Resist. Teamwide Attack Speed: X% Teamwide Resists: X",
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