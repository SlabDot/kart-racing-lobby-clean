--[[
	Champion definitions — TFT Set 17 (Space Gods), full 60-champion roster.
	Data generated from Riot Community Dragon (raw.communitydragon.org).

	Each champion is a single declarative entry. Schema:
	  id, name, cost
	  hp, ad, as, range, armor, mr  -- base stats at 1-star
	  color                          -- placeholder body color
	  traits                         -- list of trait tags (mapped in Traits.lua)
	  ability                        -- declarative spell

	Star scaling: HP + AD multiply by ×1.0 / ×1.8 / ×3.24. AS, range, armor,
	MR, mana do not scale.
--]]

local Champions = {}

Champions.List = {
	-------------------------------------------------------------------------
	-- Cost 1 (14 champions)
	-------------------------------------------------------------------------
	{
		id = "aatrox", name = "Aatrox", cost = 1,
		hp = 700, ad = 50, as = 0.60, range = 1,
		armor = 45, mr = 45,
		color = Color3.fromRGB(180, 180, 180),
		animStyle = "tank",
		traits = { "N.O.V.A.", "Bastion" },
		ability = {
			name = "Stellar Slash",
			description = "Heal X&nbsp;(), then deal X&nbsp;() physical damage to the current target.N.O.V.A. Strike: Cleave the battlefield, briefly knocking up all enemies and dealing X&nbsp;() physical damage.",
			startingMana = 30, manaCost = 90, targeting = "current_target",
			effects = {
				{ type = "heal", targeting = "self", amount = { 300, 375, 575 } },
				{ type = "damage", amount = { 80, 120, 180 } },
			},
		},
	},
	{
		id = "briar", name = "Briar", cost = 1,
		hp = 650, ad = 35, as = 0.75, range = 1,
		armor = 35, mr = 35,
		color = Color3.fromRGB(180, 180, 180),
		animStyle = "assassin",
		traits = { "Anima", "Primordian", "Rogue" },
		ability = {
			name = "Fish Frenzy",
			description = "Passive: For every X% missing Health, gain X% () Attack SpeedActive: Deal X&nbsp;() physical damage to the target, increased by @PercentBonusDamage*100@% if they're a tank.",
			startingMana = 0, manaCost = 40, targeting = "self",
			effects = {
				{ type = "buff", stat = "as", multiplier = { 1.4, 1.6, 2.0 }, duration = 5 },
				{ type = "heal", targeting = "self", amount = { 100, 180, 300 } },
			},
		},
	},
	{
		id = "caitlyn", name = "Caitlyn", cost = 1,
		hp = 500, ad = 65, as = 0.55, range = 4,
		armor = 15, mr = 15,
		color = Color3.fromRGB(180, 180, 180),
		animStyle = "mage",
		traits = { "N.O.V.A.", "Fateweaver" },
		ability = {
			name = "Aim For The Head",
			description = "Fire an empowered Headshot at the current target dealing heavy physical damage. N.O.V.A. Strike: mark all enemies to increase damage taken; execute the first time a marked target drops below 25% HP.",
			startingMana = 0, manaCost = 0, targeting = "current_target",
			effects = {
				{ type = "execute", amount = { 170, 255, 510 }, threshold = 0.25, color = "attack" },
			},
		},
	},
	{
		id = "chogath", name = "Cho'Gath", cost = 1,
		hp = 700, ad = 45, as = 0.60, range = 1,
		armor = 40, mr = 40,
		color = Color3.fromRGB(180, 180, 180),
		animStyle = "tank",
		traits = { "Dark Star", "Brawler" },
		ability = {
			name = "Accretion",
			description = "Deal X&nbsp;()&nbsp; magic damage to the lowest Health enemy in range and permanently gain X&nbsp;maximum Health. If this kills them, permanently gain X&nbsp;maximum Health instead.(Current Bonus: +@TFTUnitProperty.:TFT17_ChoGathBonusHealth@ Health)",
			startingMana = 30, manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 1, amount = { 150, 240, 380 } },
				{ type = "aoe_stun", center = "target", radius = 1, duration = 1.0 },
				{ type = "heal", targeting = "self", amount = { 80, 140, 220 } },
			},
		},
	},
	{
		id = "ezreal", name = "Ezreal", cost = 1,
		hp = 450, ad = 40, as = 0.70, range = 6,
		armor = 15, mr = 15,
		color = Color3.fromRGB(180, 180, 180),
		animStyle = "mage",
		traits = { "Timebreaker", "Sniper" },
		ability = {
			name = "Temporal Shot",
			description = "Fire a blast at the current target dealing physical damage. Chains to 1 nearby enemy for reduced damage.",
			startingMana = 0, manaCost = 30, targeting = "current_target",
			effects = {
				{ type = "chain_damage", initial = { 160, 240, 365 }, jumps = 1, falloff = 0.6, color = "spell" },
			},
		},
	},
	{
		id = "leona", name = "Leona", cost = 1,
		hp = 700, ad = 50, as = 0.60, range = 1,
		armor = 40, mr = 40,
		color = Color3.fromRGB(180, 180, 180),
		animStyle = "tank",
		traits = { "Arbiter", "Vanguard" },
		ability = {
			name = "Shield of Daybreak",
			description = "Gain X () Shield for X seconds. Bash the current target, dealing X () magic damage and stunning them for X seconds.",
			startingMana = 50, manaCost = 110, targeting = "self",
			effects = {
				{ type = "shield", amount = { 420, 480, 620 }, duration = 5 },
				{ type = "stun", targeting = "current_target", duration = 1.5 },
			},
		},
	},
	{
		id = "lissandra", name = "Lissandra", cost = 1,
		hp = 450, ad = 30, as = 0.70, range = 4,
		armor = 15, mr = 15,
		color = Color3.fromRGB(180, 180, 180),
		animStyle = "mage",
		traits = { "Dark Star", "Shepherd", "Replicator" },
		ability = {
			name = "Dark Matter",
			description = "Hurl a shard towards the current target, dealing X&nbsp;() magic damage to the first target it hits. After hitting its initial target or at its final destination, the dagger explodes dealing X&nbsp;() magic damage to nearby targets.",
			startingMana = 0, manaCost = 30, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 250, 375, 600 }, color = "spell" },
				{ type = "stun", duration = 1.5 },
			},
		},
	},
	{
		id = "nasus", name = "Nasus", cost = 1,
		hp = 700, ad = 40, as = 0.65, range = 1,
		armor = 45, mr = 45,
		color = Color3.fromRGB(180, 180, 180),
		animStyle = "tank",
		traits = { "Space Groove", "Vanguard" },
		ability = {
			name = "Groovin' Susan",
			description = "Transform for X seconds, temporarily gaining X max Health, entering {{TFT17_SpaceGroove_TheGroove}}, and dealing X&nbsp;() magic damage to adjacent enemies each second.",
			startingMana = 60, manaCost = 120, targeting = "current_target",
			effects = {
				{ type = "buff", stat = "ad", multiplier = { 1.4, 1.6, 2.0 }, duration = 8 },
			},
		},
	},
	{
		id = "poppy", name = "Poppy", cost = 1,
		hp = 700, ad = 60, as = 0.65, range = 1,
		armor = 45, mr = 45,
		color = Color3.fromRGB(180, 180, 180),
		animStyle = "tank",
		traits = { "Meeple", "Bastion" },
		ability = {
			name = "Huddle Up!",
			description = "Gain X () Shield for X seconds. For the duration, allies within two hexes gain X () Armor and Magic Resistance.Meep Bonus: Meeps grant X () Shield to the nearest X () allies for X seconds.",
			startingMana = 30, manaCost = 100, targeting = "current_target",
			effects = {
				{ type = "shield", amount = { 400, 475, 575 }, duration = 5 },
				{ type = "damage", targeting = "current_target", amount = { 120, 200, 320 } },
			},
		},
	},
	{
		id = "reksai", name = "Rek'Sai", cost = 1,
		hp = 700, ad = 50, as = 0.60, range = 1,
		armor = 45, mr = 45,
		color = Color3.fromRGB(180, 180, 180),
		animStyle = "tank",
		traits = { "Primordian", "Brawler" },
		ability = {
			name = "Upheaval",
			description = "Heal X&nbsp;(), then briefly knock up adjacent enemies and deal X&nbsp;()&nbsp;magic damage.",
			startingMana = 40, manaCost = 100, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 80, 120, 180 } },
				{ type = "heal", targeting = "self", amount = { 120, 200, 320 } },
			},
		},
	},
	{
		id = "talon", name = "Talon", cost = 1,
		hp = 650, ad = 35, as = 0.75, range = 1,
		armor = 35, mr = 35,
		color = Color3.fromRGB(180, 180, 180),
		animStyle = "assassin",
		traits = { "Stargazer", "Rogue" },
		ability = {
			name = "Diviner's Judgment",
			description = "Stab the target, causing them to bleed for X () physical damage over X seconds. After the attack, leap to the highest percent Health enemy within X hexes.",
			startingMana = 0, manaCost = 30, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "damage", amount = { 430, 645, 1000 } },
			},
		},
	},
	{
		id = "teemo", name = "Teemo", cost = 1,
		hp = 450, ad = 15, as = 0.70, range = 4,
		armor = 15, mr = 15,
		color = Color3.fromRGB(180, 180, 180),
		animStyle = "mage",
		traits = { "Space Groove", "Shepherd" },
		ability = {
			name = "Double Time",
			description = "Passive: Attacks deal X () bonus magic damage and an additional X () stacking magic damage over X seconds. While an enemy has X or more stacks, Teemo is in {{TFT17_SpaceGroove_TheGroove}}.Active: Gain @AttackSpeed*100@% Attack Speed for X attacks.",
			startingMana = 0, manaCost = 50, targeting = "current_target",
			effects = {
				{ type = "dot", totalAmount = { 200, 320, 500 }, duration = 4 },
				{ type = "buff", targeting = "self", stat = "as", multiplier = { 1.3, 1.5, 1.8 }, duration = 4 },
			},
		},
	},
	{
		id = "twistedfate", name = "Twisted Fate", cost = 1,
		hp = 500, ad = 30, as = 0.70, range = 4,
		armor = 15, mr = 15,
		color = Color3.fromRGB(180, 180, 180),
		animStyle = "mage",
		traits = { "Stargazer", "Fateweaver" },
		ability = {
			name = "Fate's Gambit",
			description = "Draw a card with a value between 1 and 9 by Lucky chance, then throw it at the target. Based on the card drawn, deal between X&nbsp;() and X&nbsp;() magic damage. Overkill damage bounces to the nearest enemy. 3-Star Bonus: If a 9 is thrown, generate 1 gold....",
			startingMana = 0, manaCost = 50, targeting = "current_target",
			effects = {
				{ type = "chain_damage", initial = { 180, 270, 405 }, jumps = 2, falloff = 0.8 },
			},
		},
	},
	{
		id = "veigar", name = "Veigar", cost = 1,
		hp = 500, ad = 30, as = 0.70, range = 4,
		armor = 15, mr = 15,
		color = Color3.fromRGB(180, 180, 180),
		animStyle = "mage",
		traits = { "Meeple", "Replicator" },
		ability = {
			name = "Meepteor Shower",
			description = "Call down a Meepteor on the target that deals X&nbsp;() magic damage.Meep Bonus: An additional X&nbsp;() mini Meepteor are called down on nearby targets dealing X&nbsp;() magic damage each.",
			startingMana = 10, manaCost = 50, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 1, amount = { 310, 465, 700 }, color = "spell" },
				{ type = "aoe_stun", center = "target", radius = 1, duration = 1.5 },
			},
		},
	},
	-------------------------------------------------------------------------
	-- Cost 2 (13 champions)
	-------------------------------------------------------------------------
	{
		id = "akali", name = "Akali", cost = 2,
		hp = 750, ad = 45, as = 0.80, range = 1,
		armor = 45, mr = 45,
		color = Color3.fromRGB(140, 200, 140),
		animStyle = "assassin",
		traits = { "N.O.V.A.", "Marauder" },
		ability = {
			name = "Star Strike",
			description = "Reposition next to the target to strike the most enemies. Then throw X piercing kunai, each dealing X&nbsp;() physical damage to the first enemy hit, reduced to X&nbsp;() for each subsequent target. Kunai remove X Armor, X if they crit.N.O.V.A. Strike: Slic...",
			startingMana = 0, manaCost = 30, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "damage", amount = { 37, 56, 84 } },
			},
		},
	},
	{
		id = "belveth", name = "Bel'Veth", cost = 2,
		hp = 750, ad = 47, as = 0.75, range = 2,
		armor = 45, mr = 45,
		color = Color3.fromRGB(140, 200, 140),
		animStyle = "assassin",
		traits = { "Primordian", "Challenger", "Marauder" },
		ability = {
			name = "Tidal Slashes",
			description = "Unleash a flurry of X () slashes at the current target over X seconds, dealing X () physical damage each.",
			startingMana = 0, manaCost = 50, targeting = "current_target",
			effects = {
				{ type = "buff", stat = "as", multiplier = { 1.4, 1.7, 2.1 }, duration = 6 },
				{ type = "heal", amount = { 150, 240, 380 } },
			},
		},
	},
	{
		id = "gnar", name = "Gnar", cost = 2,
		hp = 550, ad = 50, as = 0.70, range = 6,
		armor = 20, mr = 20,
		color = Color3.fromRGB(140, 200, 140),
		animStyle = "ranged",
		traits = { "Meeple", "Sniper" },
		ability = {
			name = "Slingshot Maneuver",
			description = "Passive: Every 5th attack, launch a returning boomerang at the target that travels two hexes past the first enemy it hits. It deals X&nbsp;() physical damage, reduced by @DamageReductionPerHit*100@% per hit.Meep Bonus: X () Meeps attack alongside Gnar, deal...",
			startingMana = 0, manaCost = 5, targeting = "current_target",
			effects = {
				{ type = "chain_damage", initial = { 225, 340, 560 }, jumps = 2, falloff = 1.0 },
			},
		},
	},
	{
		id = "gragas", name = "Gragas", cost = 2,
		hp = 950, ad = 50, as = 0.60, range = 1,
		armor = 45, mr = 45,
		color = Color3.fromRGB(140, 200, 140),
		animStyle = "tank",
		traits = { "Psionic", "Brawler" },
		ability = {
			name = "Chemical Rage",
			description = "Heal X () over X seconds. Then, deal X () magic damage to target and enemies adjacent to them and @ASSlow*100@% Chill them for X seconds.{{TFT_Keyword_Chill}}",
			startingMana = 30, manaCost = 80, targeting = "self",
			effects = {
				{ type = "aoe_damage", center = "self", radius = 1, amount = { 200, 300, 450 } },
				{ type = "aoe_stun", center = "self", radius = 1, duration = 1.0 },
			},
		},
	},
	{
		id = "gwen", name = "Gwen", cost = 2,
		hp = 750, ad = 50, as = 0.85, range = 2,
		armor = 45, mr = 45,
		color = Color3.fromRGB(140, 200, 140),
		animStyle = "tank",
		traits = { "Space Groove", "Rogue" },
		ability = {
			name = "Dance n' Dice",
			description = "Passive: Attacks deal magic damage. Gwen is in {{TFT17_SpaceGroove_TheGroove}} while targeting an enemy below @GrooveThreshold*100@% Health.Active: Dash to a nearby hex to snip the lowest percent Health enemy, dealing X () magic damage to the target and X (...",
			startingMana = 0, manaCost = 30, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 145, 220, 380 } },
				{ type = "buff", targeting = "self", stat = "as", multiplier = 1.3, duration = 3 },
			},
		},
	},
	{
		id = "jax", name = "Jax", cost = 2,
		hp = 950, ad = 50, as = 0.65, range = 1,
		armor = 45, mr = 45,
		color = Color3.fromRGB(140, 200, 140),
		animStyle = "assassin",
		traits = { "Stargazer", "Bastion" },
		ability = {
			name = "Counter Star-ike",
			description = "Enter a defensive stance for X seconds, reducing incoming damage by X&nbsp;() and gaining X&nbsp;() Shield. When the stance ends, strike all nearby enemies, dealing X&nbsp;() magic damage and Stunning them for X second(s).",
			startingMana = 20, manaCost = 80, targeting = "current_target",
			effects = {
				{ type = "shield", amount = { 400, 450, 500 }, duration = 5 },
				{ type = "aoe_damage", center = "self", radius = 1, amount = { 180, 280, 450 } },
			},
		},
	},
	{
		id = "jinx", name = "Jinx", cost = 2,
		hp = 550, ad = 55, as = 0.75, range = 4,
		armor = 20, mr = 20,
		color = Color3.fromRGB(140, 200, 140),
		animStyle = "ranged",
		traits = { "Anima", "Challenger" },
		ability = {
			name = "Explosive Attitude",
			description = "Fire a barrage of X&nbsp;() rockets in a cone, each dealing X&nbsp;() physical damage to the first target hit.",
			startingMana = 20, manaCost = 80, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 29, 44, 70 } },
				{ type = "buff", targeting = "self", stat = "as", multiplier = 1.4, duration = 4 },
			},
		},
	},
	{
		id = "ivernminion", name = "Meepsie", cost = 2,
		hp = 950, ad = 65, as = 0.55, range = 1,
		armor = 45, mr = 45,
		color = Color3.fromRGB(140, 200, 140),
		animStyle = "melee",
		traits = { "Meeple", "Shepherd", "Voyager" },
		ability = {
			name = "Meep Impact",
			description = "Heal self, then slam the target for magic damage and knock up nearby enemies. Creates meepwaves dealing damage in the target's row.",
			startingMana = 50, manaCost = 100, targeting = "current_target",
			effects = {
				{ type = "heal", targeting = "self", amount = { 200, 350, 550 } },
				{ type = "aoe_damage", center = "target", radius = 1, amount = { 160, 240, 360 }, color = "spell" },
				{ type = "aoe_stun", center = "target", radius = 1, duration = 0.8 },
			},
		},
	},
	{
		id = "milio", name = "Milio", cost = 2,
		hp = 550, ad = 30, as = 0.70, range = 4,
		armor = 20, mr = 20,
		color = Color3.fromRGB(140, 200, 140),
		animStyle = "mage",
		traits = { "Timebreaker", "Fateweaver" },
		ability = {
			name = "Mega Time Kick",
			description = "Kick a ball at the current target that deals X&nbsp;() magic damage. On impact, the ball has a 100%&nbsp;Lucky chance to bounce to a new target dealing X&nbsp;() magic damage. These bounces can trigger additional bounces, but the odds halve with each bounce...",
			startingMana = 0, manaCost = 30, targeting = "current_target",
			effects = {
				{ type = "heal", amount = { 200, 320, 500 } },
				{ type = "buff", stat = "as", multiplier = 1.4, duration = 5 },
			},
		},
	},
	{
		id = "mordekaiser", name = "Mordekaiser", cost = 2,
		hp = 950, ad = 40, as = 0.60, range = 1,
		armor = 45, mr = 45,
		color = Color3.fromRGB(140, 200, 140),
		animStyle = "tank",
		traits = { "Dark Star", "Conduit", "Vanguard" },
		ability = {
			name = "Indestructible",
			description = "Gain X&nbsp;() Shield. Each second for the next XX seconds, gain X&nbsp;() more Shield and deal X&nbsp;() magic damage to adjacent enemies. When this ability ends, consume the remaining Shield and heal for @HealRefund*100@% of its value.",
			startingMana = 40, manaCost = 100, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "self", radius = 1, amount = { 45, 70, 100 }, color = "spell" },
			},
		},
	},
	{
		id = "pantheon", name = "Pantheon", cost = 2,
		hp = 900, ad = 50, as = 0.60, range = 1,
		armor = 45, mr = 45,
		color = Color3.fromRGB(140, 200, 140),
		animStyle = "melee",
		traits = { "Timebreaker", "Brawler", "Replicator" },
		ability = {
			name = "Advanced Defences",
			description = "Gain X&nbsp;() Shield and @Durability*100@% Durability for X seconds. Over the duration, deal X&nbsp;() physical damage each second to enemies in a cone.",
			startingMana = 20, manaCost = 80, targeting = "self",
			effects = {
				{ type = "chain_damage", initial = { 30, 45, 70 }, jumps = 1, falloff = 0.6 },
			},
		},
	},
	{
		id = "pyke", name = "Pyke", cost = 2,
		hp = 700, ad = 45, as = 0.80, range = 1,
		armor = 45, mr = 45,
		color = Color3.fromRGB(140, 200, 140),
		animStyle = "assassin",
		traits = { "Psionic", "Voyager" },
		ability = {
			name = "Marked for Death",
			description = "Reposition up to one hex to throw a harpoon at the furthest enemy. The harpoon pulls the first enemy hit one hex forward and deals X () physical damage. Then, teleport behind them and cleave, dealing X () physical damage to them and X () physical damage to ...",
			startingMana = 0, manaCost = 40, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "execute", amount = { 60, 90, 135 }, threshold = 0.20 },
			},
		},
	},
	{
		id = "zoe", name = "Zoe", cost = 2,
		hp = 550, ad = 30, as = 0.70, range = 4,
		armor = 20, mr = 20,
		color = Color3.fromRGB(140, 200, 140),
		animStyle = "mage",
		traits = { "Arbiter", "Conduit" },
		ability = {
			name = "Paddle Star",
			description = "Fire a paddle star that deals magic damage to the target then chains to a distant enemy, repeating the damage at increased speed.",
			startingMana = 0, manaCost = 50, targeting = "current_target",
			effects = {
				{ type = "chain_damage", initial = { 68, 102, 153 }, jumps = 2, falloff = 0.85, color = "spell" },
			},
		},
	},
	-------------------------------------------------------------------------
	-- Cost 3 (13 champions)
	-------------------------------------------------------------------------
	{
		id = "aurora", name = "Aurora", cost = 3,
		hp = 700, ad = 30, as = 0.80, range = 4,
		armor = 25, mr = 25,
		color = Color3.fromRGB(120, 160, 220),
		animStyle = "mage",
		traits = { "Anima", "Voyager" },
		ability = {
			name = "Hopped-Up Hacks",
			description = "Open a X hex rift containing the target, Hacking enemies within for X seconds and dealing X&nbsp;() magic damage to each, plus X&nbsp;() magic damage split between all enemies hit.Hacked enemies store @HexPercent*100@% of all damage they take. When the Hack...",
			startingMana = 20, manaCost = 80, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 1, amount = { 80, 120, 190 }, color = "spell" },
				{ type = "aoe_stun", center = "target", radius = 1, duration = 1.0 },
			},
		},
	},
	{
		id = "diana", name = "Diana", cost = 3,
		hp = 850, ad = 0, as = 0.80, range = 1,
		armor = 50, mr = 50,
		color = Color3.fromRGB(120, 160, 220),
		animStyle = "assassin",
		traits = { "Arbiter", "Challenger" },
		ability = {
			name = "Pale Cascade",
			description = "Passive: Attacks deal X () bonus magic damage.Active: Gain X () Shield and summon 3 encircling orbs for X seconds. Orbs deal X&nbsp;() magic damage to enemies they pass through, and rotate faster based on Attack Speed.",
			startingMana = 0, manaCost = 50, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "aoe_damage", center = "self", radius = 1, amount = { 250, 400, 650 } },
			},
		},
	},
	{
		id = "fizz", name = "Fizz", cost = 3,
		hp = 850, ad = 30, as = 0.85, range = 1,
		armor = 55, mr = 55,
		color = Color3.fromRGB(120, 160, 220),
		animStyle = "assassin",
		traits = { "Meeple", "Rogue" },
		ability = {
			name = "Meep Bait",
			description = "Dash through the current target, dealing X&nbsp;() magic damage. Every third cast also summons a Mega Meep after a delay, briefly knocking the target up and dealing X&nbsp;() magic damage. Adjacent enemies take @SecondaryDamage*100@% damage.Meep Bonus: Add ...",
			startingMana = 0, manaCost = 20, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "aoe_damage", center = "target", radius = 1, amount = { 120, 180, 290 } },
			},
		},
	},
	{
		id = "illaoi", name = "Illaoi", cost = 3,
		hp = 1100, ad = 50, as = 0.65, range = 1,
		armor = 50, mr = 50,
		color = Color3.fromRGB(120, 160, 220),
		animStyle = "tank",
		traits = { "Anima", "Vanguard", "Shepherd" },
		ability = {
			name = "Test of Spirit",
			description = "Gain X&nbsp;() Shield for X seconds. Over the duration, drain X&nbsp;() Health from the nearest X enemies. Then slam down, dealing X&nbsp;() magic damage to all enemies within 2&nbsp;hexes.",
			startingMana = 40, manaCost = 100, targeting = "current_target",
			effects = {
				{ type = "shield", amount = { 450, 525, 650 }, duration = 6 },
				{ type = "damage", targeting = "current_target", amount = { 80, 120, 180 } },
			},
		},
	},
	{
		id = "kaisa", name = "Kai'Sa", cost = 3,
		hp = 650, ad = 45, as = 0.80, range = 4,
		armor = 25, mr = 25,
		color = Color3.fromRGB(120, 160, 220),
		animStyle = "assassin",
		traits = { "Dark Star", "Rogue" },
		ability = {
			name = "Bullet Cluster",
			description = "Passive: On takedown, gain X mana.Active: Fire X missiles in a X-hex radius around the current target, dealing X () physical damage each.",
			startingMana = 0, manaCost = 50, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "damage", amount = { 30, 45, 72 } },
			},
		},
	},
	{
		id = "lulu", name = "Lulu", cost = 3,
		hp = 650, ad = 30, as = 0.75, range = 4,
		armor = 25, mr = 25,
		color = Color3.fromRGB(120, 160, 220),
		animStyle = "tank",
		traits = { "Stargazer", "Replicator" },
		ability = {
			name = "It's Raining Stars",
			description = "Passive: Gain a different secondary effect each game based on the Stargazer constellation.Active: Call down something from the sky, dealing X&nbsp;() magic damage to X nearby enemies and do some special effect based on this game's Stargazer Constellation.",
			startingMana = 0, manaCost = 55, targeting = "current_target",
			effects = {
				{ type = "heal", amount = { 300, 480, 750 } },
				{ type = "shield", amount = { 200, 320, 500 }, duration = 5 },
			},
		},
	},
	{
		id = "maokai", name = "Maokai", cost = 3,
		hp = 1100, ad = 60, as = 0.60, range = 1,
		armor = 40, mr = 40,
		color = Color3.fromRGB(120, 160, 220),
		animStyle = "tank",
		traits = { "N.O.V.A.", "Brawler" },
		ability = {
			name = "Grasp of Convergence",
			description = "Passive: Gain @PassiveRatio*100@% more max Health from all sources.Active: Converge an X-shape of vines on the target, dealing X () magic damage to each enemy hit and Stunning them for X seconds. N.O.V.A. Strike: Send forth a wave of dragons that stun all e...",
			startingMana = 30, manaCost = 100, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "self", radius = 1, amount = { 100, 150, 225 } },
				{ type = "heal", amount = { 250, 400, 650 } },
			},
		},
	},
	{
		id = "missfortune", name = "Miss Fortune", cost = 3,
		hp = 650, ad = 50, as = 0.75, range = 6,
		armor = 30, mr = 30,
		color = Color3.fromRGB(120, 160, 220),
		animStyle = "ranged",
		traits = { "Gun Goddess" },
		ability = {
			name = "Gun Goddess Arsenal",
			description = "Field Miss Fortune to choose whether she activates Conduit Mode, Challenger Mode, or Replicator Mode. The chosen mode determines her ability and her trait.",
			startingMana = 0, manaCost = 100, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 2, amount = { 350, 525, 840 } },
				{ type = "buff", targeting = "self", stat = "as", multiplier = { 1.4, 1.6, 2.0 }, duration = 5 },
				{ type = "aoe_stun", center = "target", radius = 1, duration = 1.0 },
			},
		},
	},
	{
		id = "ornn", name = "Ornn", cost = 3,
		hp = 850, ad = 50, as = 0.65, range = 1,
		armor = 40, mr = 40,
		color = Color3.fromRGB(120, 160, 220),
		animStyle = "tank",
		traits = { "Space Groove", "Bastion" },
		ability = {
			name = "Disco Inferno",
			description = "Passive: On combat start, forge a temporary completed item. If 3 items are already equipped, a random completed item becomes Radiant this combat instead.Active: Gain X () Shield for X seconds, then breath fire in a cone dealing X () magic damage. After any ...",
			startingMana = 40, manaCost = 100, targeting = "current_target",
			effects = {
				{ type = "shield", targeting = "self", amount = { 300, 450, 700 }, duration = 999 },
				{ type = "aoe_damage", center = "target", radius = 1, amount = { 180, 270, 430 } },
				{ type = "aoe_stun", center = "target", radius = 1, duration = 1.2 },
			},
		},
	},
	{
		id = "rhaast", name = "Rhaast", cost = 3,
		hp = 1200, ad = 60, as = 0.65, range = 1,
		armor = 60, mr = 60,
		color = Color3.fromRGB(120, 160, 220),
		animStyle = "tank",
		traits = { "Redeemer" },
		ability = {
			name = "Divine Scythe",
			description = "Gain @Durability*100@% Durability for X seconds, healing X&nbsp;() over the duration. Afterwards, slash forward in a line, dealing X&nbsp;() physical damage to enemies hit and knocking them up for X second.",
			startingMana = 30, manaCost = 90, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 120, 180, 300 } },
				{ type = "heal", targeting = "self", amount = { 500, 550, 650 } },
			},
		},
	},
	{
		id = "samira", name = "Samira", cost = 3,
		hp = 650, ad = 50, as = 0.75, range = 6,
		armor = 25, mr = 25,
		color = Color3.fromRGB(120, 160, 220),
		animStyle = "ranged",
		traits = { "Space Groove", "Sniper" },
		ability = {
			name = "Jump and Jive",
			description = "Passive: Whenever an enemy is knocked up, shoot them, dealing X () physical damage and entering {{TFT17_SpaceGroove_TheGroove}} for X seconds.Active: Unleash a volley of bullets at the target, dealing X () physical damage and knocking up for X seconds.",
			startingMana = 0, manaCost = 60, targeting = "current_target",
			effects = {
				{ type = "chain_damage", initial = { 375, 560, 900 }, jumps = 2, falloff = 0.8 },
				{ type = "buff", targeting = "self", stat = "as", multiplier = 1.5, duration = 4 },
			},
		},
	},
	{
		id = "urgot", name = "Urgot", cost = 3,
		hp = 600, ad = 60, as = 0.80, range = 2,
		armor = 45, mr = 45,
		color = Color3.fromRGB(120, 160, 220),
		animStyle = "assassin",
		traits = { "Mecha", "Brawler", "Marauder" },
		ability = {
			name = "Unstoppable Dreadnought",
			description = "Passive - Proximity Blast: Whenever an enemy enters a X () hex radius, fire a blast in a cone towards the closest adjacent hex that deals X&nbsp;() physical damage with @FalloffPerHex*100@% falloff per hex. Each adjacent hex has a X second cooldown, and sta...",
			startingMana = 0, manaCost = 50, targeting = "current_target",
			effects = {
				{ type = "execute", amount = { 85, 125, 200 }, threshold = 0.25 },
			},
		},
	},
	{
		id = "viktor", name = "Viktor", cost = 3,
		hp = 650, ad = 30, as = 0.80, range = 4,
		armor = 25, mr = 25,
		color = Color3.fromRGB(120, 160, 220),
		animStyle = "mage",
		traits = { "Psionic", "Conduit" },
		ability = {
			name = "Psionic Storm",
			description = "Channel a one-hex psionic storm that follows enemies for XX seconds. Each second, it grows larger and deals X&nbsp;() magic damage to enemies within, reduced by @FalloffPerHex*100@% per hex from the epicenter.",
			startingMana = 20, manaCost = 80, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 1, amount = { 185, 275, 475 }, color = "spell" },
			},
		},
	},
	-------------------------------------------------------------------------
	-- Cost 4 (14 champions)
	-------------------------------------------------------------------------
	{
		id = "aurelionsol", name = "Aurelion Sol", cost = 4,
		hp = 850, ad = 30, as = 0.75, range = 6,
		armor = 30, mr = 30,
		color = Color3.fromRGB(220, 130, 220),
		animStyle = "mage",
		traits = { "Mecha", "Conduit" },
		ability = {
			name = "Deathbeam",
			description = "Channel a deathbeam in a line towards the current target for XX seconds. It deals X&nbsp;() magic damage per second, reduced by @DamageReductionPerTarget*100@% per enemy it passes through. Deathbeam ignores @MagicPen*100@% of the enemy's Magic Resist.",
			startingMana = 15, manaCost = 75, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 2, amount = { 320, 480, 2000 }, color = "spell" },
			},
		},
	},
	{
		id = "corki", name = "Corki", cost = 4,
		hp = 850, ad = 45, as = 0.80, range = 4,
		armor = 30, mr = 30,
		color = Color3.fromRGB(220, 130, 220),
		animStyle = "mage",
		traits = { "Meeple", "Fateweaver" },
		ability = {
			name = "Asteroid Blaster",
			description = "Strafe to a nearby position, unleashing X missiles split between the target and all enemies within two hexes. Missiles deal X&nbsp;() physical damage with a X% Lucky chance of firing a mega missile that deals X&nbsp;() instead.Meep Bonus: Every X () seconds...",
			startingMana = 0, manaCost = 60, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 1, amount = { 4, 4, 4 } },
			},
		},
	},
	{
		id = "karma", name = "Karma", cost = 4,
		hp = 850, ad = 40, as = 0.80, range = 4,
		armor = 30, mr = 30,
		color = Color3.fromRGB(220, 130, 220),
		animStyle = "mage",
		traits = { "Dark Star", "Voyager" },
		ability = {
			name = "Singularity",
			description = "Gather the force of a black hole, dealing X&nbsp;() magic damage split between the target and the X closest enemies to them. The target takes an additional X&nbsp;() magic damage.",
			startingMana = 10, manaCost = 55, targeting = "current_target",
			effects = {
				{ type = "chain_damage", initial = { 570, 855, 5000 }, jumps = 2, falloff = 0.8 },
				{ type = "shield", targeting = "lowest_hp_ally", amount = { 200, 320, 500 }, duration = 5 },
			},
		},
	},
	{
		id = "kindred", name = "Kindred", cost = 4,
		hp = 850, ad = 55, as = 0.80, range = 6,
		armor = 30, mr = 30,
		color = Color3.fromRGB(220, 130, 220),
		animStyle = "ranged",
		traits = { "N.O.V.A.", "Challenger" },
		ability = {
			name = "Cosmic Pursuit",
			description = "Passive: Attacks and Abilities mark the target. When an enemy reaches X marks, Wolf consumes the marks, dealing X () physical damage. Active: Jump up to X hex away and fire arrows at the nearest X targets, each dealing X&nbsp;() physical damage. N.O.V.A. St...",
			startingMana = 0, manaCost = 40, targeting = "current_target",
			effects = {
				{ type = "execute", amount = { 75, 115, 600 }, threshold = 0.20 },
			},
		},
	},
	{
		id = "leblanc", name = "LeBlanc", cost = 4,
		hp = 850, ad = 0, as = 0.80, range = 4,
		armor = 30, mr = 30,
		color = Color3.fromRGB(220, 130, 220),
		animStyle = "mage",
		traits = { "Arbiter", "Shepherd" },
		ability = {
			name = "Fracture Reality",
			description = "Passive: Attacks deal X&nbsp;() magic damage instead.Active: Summon X clones that attack alongside for X attacks, dealing @CloneDamageMultiplier*100@% damage. For their final attack, clones fire a bolt that deals X&nbsp;() magic damage.",
			startingMana = 0, manaCost = 40, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 62, 93, 250 }, color = "spell" },
				{ type = "buff", targeting = "self", stat = "as", multiplier = { 1.5, 1.8, 2.2 }, duration = 3 },
				{ type = "stun", duration = 1.2 },
			},
		},
	},
	{
		id = "masteryi", name = "Master Yi", cost = 4,
		hp = 1100, ad = 60, as = 0.85, range = 1,
		armor = 65, mr = 65,
		color = Color3.fromRGB(220, 130, 220),
		animStyle = "melee",
		traits = { "Psionic", "Marauder" },
		ability = {
			name = "Psi Strikes",
			description = "Passive: Every third attack is a doubleslash that deals X () bonus physical damage.Active: After brief meditation, enter a Psi-State for X seconds, gaining @Omnivamp*100@% Omnivamp, @AttackSpeed*100@% Attack Speed, and increased movement speed. Twice a seco...",
			startingMana = 30, manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "buff", stat = "as", multiplier = { 1.6, 1.9, 2.4 }, duration = 5 },
				{ type = "buff", stat = "ad", multiplier = { 1.3, 1.5, 1.8 }, duration = 5 },
			},
		},
	},
	{
		id = "morgana", name = "Morgana", cost = 4,
		hp = 1300, ad = 60, as = 0.65, range = 2,
		armor = 70, mr = 70,
		color = Color3.fromRGB(220, 130, 220),
		animStyle = "mage",
		traits = { "Dark Lady" },
		ability = {
			name = "Dark Form",
			description = "Transform for X&nbsp;seconds, gaining X&nbsp;() Health and tethering to nearby champions. Over the duration, deal X&nbsp;() magic damage to the closest X enemies and restore X&nbsp;() health to the closest X injured allies.",
			startingMana = 30, manaCost = 90, targeting = "self",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 2, amount = { 100, 150, 3000 }, color = "spell" },
				{ type = "aoe_stun", center = "target", radius = 1, duration = 1.5 },
			},
		},
	},
	{
		id = "nami", name = "Nami", cost = 4,
		hp = 850, ad = 40, as = 0.80, range = 4,
		armor = 30, mr = 30,
		color = Color3.fromRGB(220, 130, 220),
		animStyle = "mage",
		traits = { "Space Groove", "Replicator" },
		ability = {
			name = "Bubble Pop",
			description = "Toss a disco bubble at the target that deals X&nbsp;() split between enemies in a one hex radius. The explosion sends X globs towards nearby enemies that deal X&nbsp;() magic damage. On cast, Nami enters {{TFT17_SpaceGroove_TheGroove}} for X seconds.",
			startingMana = 25, manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "chain_damage", initial = { 440, 660, 5000 }, jumps = 3, falloff = 0.7 },
				{ type = "heal", targeting = "lowest_hp_ally", amount = { 250, 400, 650 } },
			},
		},
	},
	{
		id = "nunu", name = "Nunu & Willump", cost = 4,
		hp = 1300, ad = 60, as = 0.65, range = 1,
		armor = 60, mr = 60,
		color = Color3.fromRGB(220, 130, 220),
		animStyle = "tank",
		traits = { "Stargazer", "Vanguard" },
		ability = {
			name = "Calamity",
			description = "Gain X&nbsp;() Shield for X seconds. Summon an astrolabe to crash down on a nearby hex, dealing X&nbsp;() magic damage to enemies within 2 hexes. Then, push the astrolabe towards the end of the board, dealing X&nbsp;() magic damage. All enemies hit by the a...",
			startingMana = 40, manaCost = 145, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "aoe_damage", center = "target", radius = 1, amount = { 120, 180, 2000 } },
				{ type = "aoe_stun", center = "target", radius = 1, duration = 1.5 },
			},
		},
	},
	{
		id = "rammus", name = "Rammus", cost = 4,
		hp = 1300, ad = 60, as = 0.65, range = 1,
		armor = 60, mr = 60,
		color = Color3.fromRGB(220, 130, 220),
		animStyle = "tank",
		traits = { "Meeple", "Bastion" },
		ability = {
			name = "Gravitational Spin",
			description = "Gain X&nbsp;() shield for X seconds. Then, strike enemies in a three hex line, dealing X () magic damage.Meep Bonus: Reduce the damage of incoming attacks by X (). After being attacked X times, deal X&nbsp;() magic damage in a two hex radius.",
			startingMana = 20, manaCost = 90, targeting = "current_target",
			effects = {
				{ type = "shield", amount = { 675, 825, 2000 }, duration = 6 },
				{ type = "aoe_damage", center = "self", radius = 1, amount = { 50, 75, 700 } },
			},
		},
	},
	{
		id = "riven", name = "Riven", cost = 4,
		hp = 1100, ad = 0, as = 0.85, range = 1,
		armor = 60, mr = 60,
		color = Color3.fromRGB(220, 130, 220),
		animStyle = "assassin",
		traits = { "Timebreaker", "Rogue" },
		ability = {
			name = "Time Warp",
			description = "Passive: This Ability adapts to Attack Damage or Ability Power, whichever is higher. Attacks deal X&nbsp;() magicX&nbsp;() physical damage.Active: Dash to a nearby hex, gaining X&nbsp;Shield for X seconds and slashing adjacent enemies for X&nbsp;() magicX&n...",
			startingMana = 0, manaCost = 20, targeting = "current_target",
			effects = {
				{ type = "buff", targeting = "self", stat = "ad", multiplier = 1.4, duration = 5 },
				{ type = "dash" },
				{ type = "damage", amount = { 90, 135, 1000 } },
			},
		},
	},
	{
		id = "tahmkench", name = "Tahm Kench", cost = 4,
		hp = 1300, ad = 75, as = 0.50, range = 1,
		armor = 60, mr = 60,
		color = Color3.fromRGB(220, 130, 220),
		animStyle = "tank",
		traits = { "Oracle", "Brawler" },
		ability = {
			name = "Tounge Lash",
			description = "Passive: Once per combat after dropping below @HPThreshold*100@% Health, gain Shield for X seconds equal to @PercentHealingToShield*100@% of healing received this combat.Active: Heal X&nbsp;(), then tongue lash all enemies within two hexes dealing X&nbsp;()...",
			startingMana = 50, manaCost = 110, targeting = "current_target",
			effects = {
				{ type = "stun", duration = 2.0 },
				{ type = "damage", amount = { 400, 640, 1000 } },
			},
		},
	},
	{
		id = "galio", name = "The Mighty Mech", cost = 4,
		hp = 1300, ad = 70, as = 0.65, range = 1,
		armor = 60, mr = 60,
		color = Color3.fromRGB(220, 130, 220),
		animStyle = "tank",
		traits = { "Mecha", "Voyager" },
		ability = {
			name = "Gravity Matrix",
			description = "Shield self and heal over the duration. When the stance ends, release a shockwave dealing physical damage and stunning all nearby enemies.",
			startingMana = 40, manaCost = 100, targeting = "self",
			effects = {
				{ type = "shield", amount = { 400, 650, 1000 }, duration = 4 },
				{ type = "heal", targeting = "self", amount = { 900, 1300, 3000 } },
				{ type = "aoe_damage", center = "self", radius = 2, amount = { 300, 500, 800 } },
				{ type = "aoe_stun", center = "self", radius = 2, duration = 1.5 },
			},
		},
	},
	{
		id = "xayah", name = "Xayah", cost = 4,
		hp = 850, ad = 50, as = 0.75, range = 6,
		armor = 30, mr = 30,
		color = Color3.fromRGB(220, 130, 220),
		animStyle = "ranged",
		traits = { "Stargazer", "Sniper" },
		ability = {
			name = "Stellar Ricochet",
			description = "Passive: Attacks bounce to strike X times, dealing @PassivePercentReducedDamage*100@% reduced damage per target hit and leaving a Feather behind the final target.Active: Gain @AttackSpeed*100@% Attack Speed for the next X attacks. At the end, recall all Fea...",
			startingMana = 0, manaCost = 50, targeting = "current_target",
			effects = {
				{ type = "chain_damage", initial = { 220, 330, 528 }, jumps = 3, falloff = 0.8 },
				{ type = "buff", targeting = "self", stat = "as", multiplier = { 1.4, 1.6, 2.0 }, duration = 4 },
			},
		},
	},
	-------------------------------------------------------------------------
	-- Cost 5 (9 champions)
	-------------------------------------------------------------------------
	{
		id = "bard", name = "Bard", cost = 5,
		hp = 900, ad = 30, as = 0.85, range = 4,
		armor = 40, mr = 40,
		color = Color3.fromRGB(255, 200,  80),
		animStyle = "mage",
		traits = { "Meeple", "Conduit" },
		ability = {
			name = "Ultra Friendly Object",
			description = "Summon a flying saucer over the current target that lasts XX seconds. Each second it deals X&nbsp;()&nbsp;magic damage to the target, plus X&nbsp;()&nbsp;magic damage split between all enemies within X&nbsp;hex. The saucer deals @TankDamageIncrease*100@% in...",
			startingMana = 0, manaCost = 65, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 2, amount = { 500, 800, 1250 }, color = "spell" },
				{ type = "aoe_stun", center = "target", radius = 2, duration = 2.0 },
			},
		},
	},
	{
		id = "blitzcrank", name = "Blitzcrank", cost = 5,
		hp = 1000, ad = 50, as = 0.90, range = 1,
		armor = 50, mr = 50,
		color = Color3.fromRGB(255, 200,  80),
		animStyle = "tank",
		traits = { "Party Animal", "Space Groove", "Vanguard" },
		ability = {
			name = "Party Crasher",
			description = "Passive: Every X seconds, call down a bolt on the highest Health nearby enemy that deals X&nbsp;() magic damage.Active: Summon a disco ball at the largest clump of enemies, then knock up the current target into it, dealing X&nbsp;() magic damage. They crash...",
			startingMana = 20, manaCost = 100, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "damage", amount = { 500, 800, 1250 } },
				{ type = "stun", duration = 2.0 },
			},
		},
	},
	{
		id = "fiora", name = "Fiora", cost = 5,
		hp = 1200, ad = 80, as = 0.90, range = 1,
		armor = 65, mr = 65,
		color = Color3.fromRGB(255, 200,  80),
		animStyle = "assassin",
		traits = { "Divine Duelist", "Anima", "Marauder" },
		ability = {
			name = "Perfect Bladework",
			description = "Passive: Every X attacks, reveal a Vital on the target. If a Vital exists, dash to attack it dealing X&nbsp;() bonus true damage and heal for @PercentHealing*100@% of the damage dealt.Active: Reveal X Vitals on the target and quickly attack them all. If the...",
			startingMana = 0, manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "buff", stat = "as", multiplier = { 1.6, 2.0, 2.5 }, duration = 6 },
				{ type = "buff", stat = "ad", multiplier = { 1.3, 1.5, 1.8 }, duration = 6 },
			},
		},
	},
	{
		id = "graves", name = "Graves", cost = 5,
		hp = 900, ad = 60, as = 0.70, range = 4,
		armor = 40, mr = 40,
		color = Color3.fromRGB(255, 200,  80),
		animStyle = "ranged",
		traits = { "Factory New" },
		ability = {
			name = "Collateral Damage",
			description = "Passive: Attacks fire X projectiles in a cone that deal X () physical damage each.Active: Fire an explosive shell that deals X () physical damage to the target, and X&nbsp;() physical damage to adjacent enemies.",
			startingMana = 0, manaCost = 60, targeting = "current_target",
			effects = {
				{ type = "cone_damage", radius = 2, amount = { 550, 850, 1300 } },
				{ type = "aoe_damage", center = "target", radius = 1, amount = { 200, 320, 500 } },
			},
		},
	},
	{
		id = "jhin", name = "Jhin", cost = 5,
		hp = 900, ad = 80, as = 0.90, range = 6,
		armor = 40, mr = 40,
		color = Color3.fromRGB(255, 200,  80),
		animStyle = "ranged",
		traits = { "Dark Star", "Eradicator", "Sniper" },
		ability = {
			name = "Space Opera",
			description = "Passive: Jhin has a fixed attack speed of X and converts every @PercentBonusASToConvert*100@% of bonus Attack Speed into X bonus Attack Damage.Active: Summon X spectral hands that fire alongside Jhin for the next X attacks. Each hand deals X&nbsp;() physica...",
			startingMana = 0, manaCost = 44, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 400, 640, 1000 } },
				{ type = "execute", amount = { 350, 560, 875 }, threshold = 0.20, color = "attack" },
			},
		},
	},
	{
		id = "shen", name = "Shen", cost = 5,
		hp = 1300, ad = 50, as = 0.90, range = 1,
		armor = 65, mr = 65,
		color = Color3.fromRGB(255, 200,  80),
		animStyle = "tank",
		traits = { "Bulwark", "Bastion" },
		ability = {
			name = "Reality Tear",
			description = "Passive: On cast, attacks gain X&nbsp;() stacking bonus magic damage. Starting from the third cast, gain true damage instead.Active: Gain X&nbsp;() Shield for X seconds, then slice open a rift on the largest group of champions dealing the Passive's bonus da...",
			startingMana = 10, manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "shield", amount = { 500, 800, 1250 }, duration = 6 },
				{ type = "shield", targeting = "lowest_hp_ally", amount = { 300, 480, 750 }, duration = 6 },
				{ type = "aoe_stun", center = "self", radius = 1, duration = 1.5 },
			},
		},
	},
	{
		id = "sona", name = "Sona", cost = 5,
		hp = 900, ad = 35, as = 0.90, range = 4,
		armor = 40, mr = 40,
		color = Color3.fromRGB(255, 200,  80),
		animStyle = "mage",
		traits = { "Commander", "Psionic", "Shepherd" },
		ability = {
			name = "Psionic Crush",
			description = "Hurl a chunk of magnetic debris at the nearest target without one, dealing X&nbsp;() magic damage and sticking it to them. If an enemy with debris dies, it passes to the nearest enemy without one.Every X casts, instead rip off all debris dealing X&nbsp;() m...",
			startingMana = 0, manaCost = 25, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 2, amount = { 500, 800, 1250 }, color = "spell" },
				{ type = "aoe_stun", center = "target", radius = 2, duration = 1.5 },
			},
		},
	},
	{
		id = "vex", name = "Vex", cost = 5,
		hp = 900, ad = 15, as = 0.80, range = 6,
		armor = 40, mr = 40,
		color = Color3.fromRGB(255, 200,  80),
		animStyle = "mage",
		traits = { "Doomer" },
		ability = {
			name = "Lend Me a Hand, Shadow!",
			description = "Passive: Every time Vex attacks, Shadow strikes a nearby enemy, dealing X&nbsp;() magic damage. Whenever an enemy is struck X times by Shadow, Shadow strikes them again.Active: Shadow launches X empowered strikes, dealing X&nbsp;() magic damage instead.",
			startingMana = 0, manaCost = 60, targeting = "current_target",
			effects = {
				{ type = "chain_damage", initial = { 500, 800, 1250 }, jumps = 2, falloff = 0.7, color = "spell" },
			},
		},
	},
	{
		id = "zed", name = "Zed", cost = 5,
		hp = 1300, ad = 85, as = 0.85, range = 1,
		armor = 60, mr = 60,
		color = Color3.fromRGB(255, 200,  80),
		animStyle = "assassin",
		traits = { "Galaxy Hunter" },
		ability = {
			name = "Quantum Clone",
			description = "Create a clone behind the target with @HPPenalty*100@% reduced max Health and X increased Mana cost. The clone inherits its creator's items, stats, and current Health, and can cast Quantum Clone.",
			startingMana = 50, manaCost = 100, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "buff", targeting = "self", stat = "ad", multiplier = { 1.3, 1.5, 1.8 }, duration = 5 },
				{ type = "execute", amount = { 500, 800, 1250 }, threshold = 0.30 },
			},
		},
	},
}

Champions.ById = {}
Champions.ByCost = { {}, {}, {}, {}, {} }
for _, c in ipairs(Champions.List) do
	Champions.ById[c.id] = c
	table.insert(Champions.ByCost[c.cost], c)
end

function Champions.Get(id)
	return Champions.ById[id]
end

local STAR_MULT = { [1] = 1.0, [2] = 1.8, [3] = 3.24 }

function Champions.CombatStats(id, star)
	local def = Champions.Get(id)
	if not def then return nil end
	local m = STAR_MULT[star or 1] or 1.0
	return {
		hp    = math.floor(def.hp * m),
		ad    = math.floor(def.ad * m),
		as    = def.as,
		range = def.range,
		armor = def.armor,
		mr    = def.mr,
	}
end

return Champions