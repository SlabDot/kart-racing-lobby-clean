--[[
	Champion definitions — Anime Crossover Roster (38 characters).
	Universes represented: Naruto, One Piece, One Punch Man, Jujutsu Kaisen,
	Dragon Ball Z, Tokyo Ghoul, JoJo's Bizarre Adventure, Code Geass.

	Schema:
	  id, name, cost
	  hp, ad, as, range, armor, mr  -- base stats at 1-star
	  color                          -- placeholder body color
	  icon                           -- single-glyph UI symbol
	  animStyle                      -- tank / assassin / mage / ranged / melee
	  traits                         -- list of trait tags (mapped in Traits.lua)
	  ability                        -- declarative spell

	Star scaling: HP + AD multiply by ×1.0 / ×1.8 / ×3.24. AS, range, armor,
	MR, mana do not scale.
--]]

local Champions = {}

Champions.List = {
	-------------------------------------------------------------------------
	-- Cost 1 (8 characters)
	-------------------------------------------------------------------------
	{
		id = "buggy", name = "Emperor Buggy", cost = 1,
		hp = 450, ad = 30, as = 0.70, range = 4,
		armor = 15, mr = 15,
		color = Color3.fromRGB(220, 80, 120),
		icon = "🤡", animStyle = "ranged",
		traits = { "Primordian", "Sniper" },
		ability = {
			name = "Chop-Chop Cannon",
			description = "Detach his torso and fire a Buggy-Ball from a floating hand, dealing magic damage to the target and a smaller splash to nearby enemies.",
			startingMana = 0, manaCost = 40, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 180, 270, 410 }, color = "spell" },
				{ type = "aoe_damage", center = "target", radius = 1, amount = { 60, 90, 140 } },
			},
		},
	},
	{
		id = "vaccineman", name = "Vaccine Man", cost = 1,
		hp = 550, ad = 25, as = 0.70, range = 4,
		armor = 20, mr = 20,
		color = Color3.fromRGB(140, 220, 100),
		icon = "☣", animStyle = "mage",
		traits = { "Mecha", "Brawler" },
		ability = {
			name = "Earth Purge",
			description = "Channel humanity's pollution and unleash a corrosive wave on the target zone, dealing magic damage over time to enemies inside.",
			startingMana = 20, manaCost = 60, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 1, amount = { 150, 225, 340 }, color = "spell" },
				{ type = "dot", totalAmount = { 120, 200, 320 }, duration = 4 },
			},
		},
	},
	{
		id = "ginyu", name = "Captain Ginyu", cost = 1,
		hp = 650, ad = 45, as = 0.70, range = 1,
		armor = 35, mr = 35,
		color = Color3.fromRGB(180, 80, 180),
		icon = "🦏", animStyle = "melee",
		traits = { "N.O.V.A.", "Marauder" },
		ability = {
			name = "Body Change",
			description = "Strike a pose, then fire a beam that swaps the target's HP percentages with Ginyu's, capped at 50% of his max.",
			startingMana = 30, manaCost = 80, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 200, 300, 460 } },
				{ type = "heal", targeting = "self", amount = { 200, 320, 500 } },
			},
		},
	},
	{
		id = "polnareff", name = "Jean Pierre Polnareff", cost = 1,
		hp = 650, ad = 50, as = 0.80, range = 1,
		armor = 35, mr = 35,
		color = Color3.fromRGB(220, 200, 220),
		icon = "🤺", animStyle = "assassin",
		traits = { "Stargazer", "Rogue" },
		ability = {
			name = "Silver Chariot Rapier",
			description = "Silver Chariot unleashes a flurry of rapier thrusts that pierce armor and stack bleed on the target.",
			startingMana = 0, manaCost = 30, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 220, 330, 500 }, color = "attack" },
				{ type = "dot", totalAmount = { 100, 160, 250 }, duration = 4 },
			},
		},
	},
	{
		id = "gaara", name = "Gaara of the Sand", cost = 1,
		hp = 700, ad = 30, as = 0.60, range = 3,
		armor = 45, mr = 45,
		color = Color3.fromRGB(220, 190, 120),
		icon = "🏜", animStyle = "tank",
		traits = { "Anima", "Bastion" },
		ability = {
			name = "Sand Coffin",
			description = "Trap the target inside a shell of sand, stunning them and crushing for magic damage. Gain a shield from the absolute defense.",
			startingMana = 30, manaCost = 90, targeting = "current_target",
			effects = {
				{ type = "shield", targeting = "self", amount = { 350, 425, 575 }, duration = 5 },
				{ type = "damage", amount = { 180, 270, 410 }, color = "spell" },
				{ type = "stun", duration = 1.5 },
			},
		},
	},
	{
		id = "kakashi", name = "Kakashi Hatake", cost = 1,
		hp = 600, ad = 50, as = 0.75, range = 1,
		armor = 30, mr = 30,
		color = Color3.fromRGB(120, 140, 180),
		icon = "⚡", animStyle = "assassin",
		traits = { "Anima", "Rogue" },
		ability = {
			name = "Lightning Blade",
			description = "Channel a Chidori variant — dash through the target dealing massive physical damage that ignores some armor.",
			startingMana = 0, manaCost = 40, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "damage", amount = { 280, 420, 640 }, color = "attack" },
			},
		},
	},
	{
		id = "ace", name = "Portgas D. Ace", cost = 1,
		hp = 550, ad = 35, as = 0.70, range = 3,
		armor = 20, mr = 20,
		color = Color3.fromRGB(255, 120, 60),
		icon = "🔥", animStyle = "mage",
		traits = { "Primordian", "Conduit" },
		ability = {
			name = "Fire Fist",
			description = "Mera Mera no Mi — extend a flame-coated fist that scorches in a line, dealing magic damage and burning for additional damage over time.",
			startingMana = 10, manaCost = 50, targeting = "current_target",
			effects = {
				{ type = "cone_damage", radius = 3, amount = { 220, 330, 500 } },
				{ type = "dot", totalAmount = { 150, 240, 380 }, duration = 4 },
			},
		},
	},
	{
		id = "boa", name = "Boa Hancock", cost = 1,
		hp = 500, ad = 40, as = 0.75, range = 3,
		armor = 20, mr = 20,
		color = Color3.fromRGB(220, 80, 140),
		icon = "💋", animStyle = "mage",
		traits = { "Primordian", "Fateweaver" },
		ability = {
			name = "Mero Mero Mellow",
			description = "Blow a kiss in the shape of a heart toward the target. Enemies struck are petrified for a moment and take true damage from the shame.",
			startingMana = 20, manaCost = 60, targeting = "current_target",
			effects = {
				{ type = "stun", duration = 2.0 },
				{ type = "damage", amount = { 160, 240, 380 }, color = "spell" },
			},
		},
	},

	-------------------------------------------------------------------------
	-- Cost 2 (13 characters)
	-------------------------------------------------------------------------
	{
		id = "tanjiro", name = "Tanjiro Kamado", cost = 2,
		hp = 800, ad = 55, as = 0.75, range = 1,
		armor = 45, mr = 45,
		color = Color3.fromRGB(50, 130, 200),
		icon = "💧", animStyle = "melee",
		traits = { "N.O.V.A.", "Vanguard" },
		ability = {
			name = "Water Breathing: Tenth Form",
			description = "Unleash Constant Flux — a swirling water dragon spirals around Tanjiro, dealing magic damage to all adjacent enemies and healing him for part of the damage dealt.",
			startingMana = 30, manaCost = 80, targeting = "self",
			effects = {
				{ type = "aoe_damage", center = "self", radius = 1, amount = { 220, 330, 500 }, color = "spell" },
				{ type = "heal", targeting = "self", amount = { 250, 400, 650 } },
			},
		},
	},
	{
		id = "zenitsu", name = "Zenitsu Agatsuma", cost = 2,
		hp = 600, ad = 65, as = 0.85, range = 1,
		armor = 30, mr = 30,
		color = Color3.fromRGB(255, 230, 80),
		icon = "⚡", animStyle = "assassin",
		traits = { "Stargazer", "Rogue" },
		ability = {
			name = "Thunder Breathing: First Form",
			description = "Thunderclap and Flash — blink to the target in a streak of lightning, dealing massive physical damage in a single decisive strike.",
			startingMana = 0, manaCost = 30, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "damage", amount = { 480, 720, 1100 }, color = "attack" },
			},
		},
	},
	{
		id = "inosuke", name = "Inosuke Hashibira", cost = 2,
		hp = 850, ad = 60, as = 0.85, range = 1,
		armor = 40, mr = 40,
		color = Color3.fromRGB(120, 100, 80),
		icon = "🐗", animStyle = "melee",
		traits = { "Primordian", "Brawler" },
		ability = {
			name = "Beast Breathing: Fang Slice",
			description = "Unleash a frenzy of dual-sword slashes around himself, dealing physical damage to all adjacent enemies and gaining a burst of attack speed.",
			startingMana = 30, manaCost = 70, targeting = "self",
			effects = {
				{ type = "aoe_damage", center = "self", radius = 1, amount = { 240, 360, 560 } },
				{ type = "buff", targeting = "self", stat = "as", multiplier = { 1.6, 1.9, 2.4 }, duration = 5 },
			},
		},
	},
	{
		id = "nezuko", name = "Nezuko Kamado", cost = 2,
		hp = 750, ad = 55, as = 0.80, range = 1,
		armor = 40, mr = 40,
		color = Color3.fromRGB(255, 120, 180),
		icon = "🎋", animStyle = "assassin",
		traits = { "Primordian", "Marauder" },
		ability = {
			name = "Blood Demon Art: Exploding Blood",
			description = "Ignite her demon blood across the battlefield — pink flames erupt around the target, dealing magic damage to enemies and only enemies, healing Nezuko for a portion.",
			startingMana = 20, manaCost = 60, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 1, amount = { 280, 420, 640 }, color = "spell" },
				{ type = "heal", targeting = "self", amount = { 200, 320, 500 } },
				{ type = "dot", totalAmount = { 150, 240, 380 }, duration = 4 },
			},
		},
	},
	{
		id = "yuji", name = "Yuji Itadori", cost = 2,
		hp = 850, ad = 55, as = 0.85, range = 1,
		armor = 45, mr = 45,
		color = Color3.fromRGB(255, 120, 120),
		icon = "✨", animStyle = "melee",
		traits = { "Psionic", "Brawler" },
		ability = {
			name = "Divergent Fist",
			description = "Strike with a delayed cursed-energy aftershock — first the punch, then a Black Flash impact a moment later for bonus physical damage.",
			startingMana = 0, manaCost = 50, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 280, 420, 640 } },
				{ type = "damage", amount = { 220, 330, 500 }, color = "attack" },
			},
		},
	},
	{
		id = "genos", name = "Genos", cost = 2,
		hp = 700, ad = 45, as = 0.85, range = 4,
		armor = 35, mr = 35,
		color = Color3.fromRGB(220, 200, 80),
		icon = "🤖", animStyle = "ranged",
		traits = { "Mecha", "Conduit" },
		ability = {
			name = "Incinerate",
			description = "Vent both arm cannons and unleash a torrent of flame in a cone, dealing heavy magic damage to every enemy hit.",
			startingMana = 20, manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "cone_damage", radius = 3, amount = { 320, 480, 750 } },
				{ type = "buff", targeting = "self", stat = "as", multiplier = 1.4, duration = 4 },
			},
		},
	},
	{
		id = "doflamingo", name = "Donquixote Doflamingo", cost = 2,
		hp = 750, ad = 50, as = 0.75, range = 3,
		armor = 40, mr = 40,
		color = Color3.fromRGB(255, 100, 180),
		icon = "🎀", animStyle = "mage",
		traits = { "Primordian", "Marauder" },
		ability = {
			name = "Parasite Strings",
			description = "Hijack the enemy frontline with puppet strings — the target is stunned and forced to attack their nearest ally for magic damage.",
			startingMana = 20, manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "stun", duration = 1.5 },
				{ type = "chain_damage", initial = { 220, 330, 500 }, jumps = 2, falloff = 0.7, color = "spell" },
			},
		},
	},
	{
		id = "mahito", name = "Mahito", cost = 2,
		hp = 700, ad = 50, as = 0.80, range = 1,
		armor = 40, mr = 40,
		color = Color3.fromRGB(140, 100, 180),
		icon = "🩹", animStyle = "assassin",
		traits = { "Psionic", "Rogue" },
		ability = {
			name = "Idle Transfiguration",
			description = "Touch the target's soul, dealing true magic damage that bypasses armor and shields. Mahito heals for a portion of the damage.",
			startingMana = 0, manaCost = 50, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 260, 390, 600 }, color = "spell" },
				{ type = "heal", targeting = "self", amount = { 180, 280, 450 } },
			},
		},
	},
	{
		id = "jotaro", name = "Jotaro Kujo", cost = 2,
		hp = 900, ad = 55, as = 0.85, range = 1,
		armor = 45, mr = 45,
		color = Color3.fromRGB(80, 80, 120),
		icon = "🎩", animStyle = "melee",
		traits = { "Stargazer", "Brawler" },
		ability = {
			name = "Star Platinum: ORA ORA",
			description = "Star Platinum unleashes a barrage of punches at the target — a flurry of physical hits that ignore some armor.",
			startingMana = 20, manaCost = 60, targeting = "current_target",
			effects = {
				{ type = "buff", targeting = "self", stat = "as", multiplier = { 1.8, 2.2, 2.8 }, duration = 4 },
				{ type = "damage", amount = { 80, 120, 180 }, color = "attack" },
			},
		},
	},
	{
		id = "obito", name = "Obito Uchiha", cost = 2,
		hp = 700, ad = 45, as = 0.80, range = 2,
		armor = 40, mr = 40,
		color = Color3.fromRGB(160, 120, 200),
		icon = "🌪", animStyle = "assassin",
		traits = { "Anima", "Marauder" },
		ability = {
			name = "Kamui",
			description = "Phase to the Kamui dimension and re-emerge behind the target. Strike with intangible precision, dealing massive damage that cannot be blocked.",
			startingMana = 10, manaCost = 60, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "damage", amount = { 320, 480, 750 }, color = "spell" },
				{ type = "execute", amount = { 200, 320, 500 }, threshold = 0.20, color = "spell" },
			},
		},
	},
	{
		id = "yamato", name = "Yamato", cost = 2,
		hp = 1000, ad = 55, as = 0.70, range = 1,
		armor = 55, mr = 55,
		color = Color3.fromRGB(180, 220, 255),
		icon = "🐉", animStyle = "tank",
		traits = { "Primordian", "Bastion" },
		ability = {
			name = "Raimei Hakke",
			description = "Channel ice-oni lightning into the kanabō and slam down — dealing physical damage and stunning enemies in a wide arc.",
			startingMana = 30, manaCost = 80, targeting = "current_target",
			effects = {
				{ type = "cone_damage", radius = 2, amount = { 260, 390, 600 } },
				{ type = "aoe_stun", center = "target", radius = 2, duration = 1.5 },
			},
		},
	},
	{
		id = "giorno", name = "Giorno Giovanna", cost = 2,
		hp = 700, ad = 30, as = 0.80, range = 3,
		armor = 35, mr = 35,
		color = Color3.fromRGB(255, 220, 140),
		icon = "🌹", animStyle = "mage",
		traits = { "Stargazer", "Shepherd" },
		ability = {
			name = "Gold Experience: Life Shot",
			description = "Inject a target ally with Gold Experience — heal them and grant a burst of attack speed. If used on an enemy, life springs from their wounds for magic damage.",
			startingMana = 10, manaCost = 50, targeting = "lowest_hp_ally",
			effects = {
				{ type = "heal", targeting = "lowest_hp_ally", amount = { 300, 480, 750 } },
				{ type = "damage", amount = { 180, 270, 410 }, color = "spell" },
			},
		},
	},
	{
		id = "zoro", name = "Roronoa Zoro", cost = 2,
		hp = 900, ad = 60, as = 0.80, range = 1,
		armor = 50, mr = 50,
		color = Color3.fromRGB(40, 120, 60),
		icon = "⚔", animStyle = "melee",
		traits = { "Primordian", "Challenger" },
		ability = {
			name = "Three Sword Style: Oni Giri",
			description = "Cross his three blades and unleash a triple slash on the target — heavy physical damage with bleed.",
			startingMana = 20, manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 300, 450, 700 } },
				{ type = "dot", totalAmount = { 200, 320, 500 }, duration = 4 },
			},
		},
	},

	-------------------------------------------------------------------------
	-- Cost 3 (10 characters)
	-------------------------------------------------------------------------
	{
		id = "shinobu", name = "Shinobu Kocho", cost = 3,
		hp = 750, ad = 35, as = 0.95, range = 2,
		armor = 35, mr = 45,
		color = Color3.fromRGB(180, 140, 220),
		icon = "🦋", animStyle = "assassin",
		traits = { "Stargazer", "Sniper" },
		ability = {
			name = "Insect Breathing: Butterfly Dance",
			description = "Dance across the battlefield with poison-tipped stings — chain rapid stabs between enemies, leaving a wisteria poison that ticks for true magic damage.",
			startingMana = 10, manaCost = 50, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "chain_damage", initial = { 240, 360, 560 }, jumps = 3, falloff = 0.85, color = "attack" },
				{ type = "dot", totalAmount = { 300, 480, 750 }, duration = 5 },
			},
		},
	},
	{
		id = "itachi", name = "Itachi Uchiha", cost = 3,
		hp = 800, ad = 35, as = 0.80, range = 4,
		armor = 40, mr = 40,
		color = Color3.fromRGB(60, 60, 100),
		icon = "👁", animStyle = "mage",
		traits = { "Anima", "Stargazer" },
		ability = {
			name = "Amaterasu",
			description = "Ignite the target with the black flames of Amaterasu — burns for unstoppable magic damage over time that cannot be cleansed.",
			startingMana = 20, manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 250, 375, 600 }, color = "spell" },
				{ type = "dot", totalAmount = { 400, 640, 1000 }, duration = 5 },
			},
		},
	},
	{
		id = "naruto", name = "Naruto Uzumaki", cost = 3,
		hp = 950, ad = 55, as = 0.75, range = 1,
		armor = 50, mr = 50,
		color = Color3.fromRGB(255, 200, 80),
		icon = "🍥", animStyle = "melee",
		traits = { "Anima", "Brawler" },
		ability = {
			name = "Rasengan",
			description = "Sage-mode dash with a spinning ball of chakra — slam the target for massive physical damage and stun. Shadow clones strike adjacent enemies.",
			startingMana = 20, manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "damage", amount = { 350, 525, 800 } },
				{ type = "aoe_damage", center = "target", radius = 1, amount = { 150, 225, 340 } },
				{ type = "stun", duration = 1.2 },
			},
		},
	},
	{
		id = "luffy", name = "Monkey D. Luffy", cost = 3,
		hp = 1050, ad = 60, as = 0.75, range = 1,
		armor = 50, mr = 50,
		color = Color3.fromRGB(220, 60, 60),
		icon = "🏴‍☠", animStyle = "melee",
		traits = { "Primordian", "Challenger" },
		ability = {
			name = "Gum-Gum Red Hawk",
			description = "Wreath a Haki-armored fist in flame and stretch it across the field — colossal damage to the target plus a burn DoT.",
			startingMana = 20, manaCost = 80, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 450, 675, 1050 } },
				{ type = "dot", totalAmount = { 200, 320, 500 }, duration = 4 },
				{ type = "stun", duration = 1.0 },
			},
		},
	},
	{
		id = "sasuke", name = "Sasuke Uchiha", cost = 3,
		hp = 850, ad = 55, as = 0.85, range = 1,
		armor = 45, mr = 45,
		color = Color3.fromRGB(100, 80, 160),
		icon = "🌀", animStyle = "assassin",
		traits = { "Anima", "Rogue" },
		ability = {
			name = "Chidori",
			description = "Form a thousand chirping birds in his palm and lightning-dash through the target — armor-piercing physical damage with bonus attack speed after.",
			startingMana = 0, manaCost = 50, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "damage", amount = { 380, 570, 870 }, color = "attack" },
				{ type = "buff", targeting = "self", stat = "as", multiplier = 1.4, duration = 4 },
			},
		},
	},
	{
		id = "kaneki", name = "Ken Kaneki", cost = 3,
		hp = 950, ad = 60, as = 0.80, range = 2,
		armor = 45, mr = 45,
		color = Color3.fromRGB(220, 220, 240),
		icon = "🩸", animStyle = "assassin",
		traits = { "Dark Star", "Marauder" },
		ability = {
			name = "Kagune Centipede",
			description = "Erupt with kagune tendrils that lash every adjacent enemy. Kaneki heals from damage dealt and executes low-health targets.",
			startingMana = 20, manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "self", radius = 1, amount = { 280, 420, 640 } },
				{ type = "heal", targeting = "self", amount = { 250, 400, 650 } },
				{ type = "execute", amount = { 200, 320, 500 }, threshold = 0.20 },
			},
		},
	},
	{
		id = "frieza", name = "Lord Frieza", cost = 3,
		hp = 850, ad = 40, as = 0.80, range = 6,
		armor = 35, mr = 35,
		color = Color3.fromRGB(220, 100, 180),
		icon = "👽", animStyle = "ranged",
		traits = { "N.O.V.A.", "Sniper" },
		ability = {
			name = "Death Beam",
			description = "Fire a piercing ki-beam from his fingertip — laser-precise magic damage to the target and any enemy behind them.",
			startingMana = 10, manaCost = 50, targeting = "current_target",
			effects = {
				{ type = "cone_damage", radius = 4, amount = { 420, 630, 980 } },
				{ type = "execute", amount = { 200, 320, 500 }, threshold = 0.20, color = "spell" },
			},
		},
	},
	{
		id = "diavolo", name = "Diavolo", cost = 3,
		hp = 900, ad = 55, as = 0.85, range = 1,
		armor = 50, mr = 50,
		color = Color3.fromRGB(255, 80, 120),
		icon = "👑", animStyle = "assassin",
		traits = { "Stargazer", "Rogue" },
		ability = {
			name = "King Crimson: Time Erase",
			description = "Erase the next second from existence — Diavolo becomes untargetable, then reappears behind the target for a guaranteed crit strike.",
			startingMana = 30, manaCost = 80, targeting = "current_target",
			effects = {
				{ type = "shield", targeting = "self", amount = { 500, 800, 1250 }, duration = 1.5 },
				{ type = "dash" },
				{ type = "damage", amount = { 500, 750, 1200 }, color = "attack" },
			},
		},
	},
	{
		id = "truemahito", name = "True Mahito", cost = 3,
		hp = 950, ad = 40, as = 0.80, range = 3,
		armor = 50, mr = 50,
		color = Color3.fromRGB(180, 80, 220),
		icon = "👁‍🗨", animStyle = "mage",
		traits = { "Psionic", "Conduit" },
		ability = {
			name = "Polymorphic Soul Isomer",
			description = "Awakened domain expansion — reshape the souls of every enemy in two hexes, dealing massive true magic damage and stunning them.",
			startingMana = 30, manaCost = 90, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 2, amount = { 450, 675, 1050 }, color = "spell" },
				{ type = "aoe_stun", center = "target", radius = 2, duration = 1.5 },
			},
		},
	},
	{
		id = "lelouch", name = "Lelouch vi Britannia", cost = 3,
		hp = 600, ad = 25, as = 0.70, range = 5,
		armor = 30, mr = 50,
		color = Color3.fromRGB(120, 60, 180),
		icon = "♛", animStyle = "mage",
		traits = { "Arbiter", "Shepherd" },
		ability = {
			name = "Geass: Obey",
			description = "Lock eyes with the largest cluster of enemies and command them to stand down. Targets are stunned and take amplified damage from allies for the duration.",
			startingMana = 20, manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "aoe_stun", center = "target", radius = 2, duration = 2.0 },
				{ type = "buff", targeting = "self", stat = "ad", multiplier = 1.4, duration = 6 },
				{ type = "aoe_damage", center = "target", radius = 2, amount = { 220, 330, 500 }, color = "spell" },
			},
		},
	},

	-------------------------------------------------------------------------
	-- Cost 4 (8 characters)
	-------------------------------------------------------------------------
	{
		id = "akaza", name = "Akaza, Upper Moon Three", cost = 4,
		hp = 1200, ad = 75, as = 0.90, range = 1,
		armor = 60, mr = 60,
		color = Color3.fromRGB(220, 100, 140),
		icon = "👹", animStyle = "assassin",
		traits = { "Primordian", "Challenger" },
		ability = {
			name = "Destructive Death: Compass Needle",
			description = "Read the target's fighting spirit, then unleash a barrage of shockwave punches that home in regardless of position — massive physical damage and regenerates as he fights.",
			startingMana = 20, manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "chain_damage", initial = { 380, 570, 870 }, jumps = 3, falloff = 0.85, color = "attack" },
				{ type = "heal", targeting = "self", amount = { 350, 525, 850 } },
			},
		},
	},
	{
		id = "madara", name = "Madara Uchiha", cost = 4,
		hp = 1100, ad = 65, as = 0.80, range = 2,
		armor = 55, mr = 55,
		color = Color3.fromRGB(80, 60, 140),
		icon = "🪭", animStyle = "melee",
		traits = { "Anima", "Marauder" },
		ability = {
			name = "Susanoo: Yasaka Magatama",
			description = "Manifest the Perfect Susanoo and hurl three flaming magatama in a sweeping arc — devastating magic damage to all enemies in a cone.",
			startingMana = 20, manaCost = 90, targeting = "current_target",
			effects = {
				{ type = "shield", targeting = "self", amount = { 600, 900, 1500 }, duration = 6 },
				{ type = "cone_damage", radius = 4, amount = { 500, 750, 1200 } },
			},
		},
	},
	{
		id = "kaido", name = "Kaido of the Beasts", cost = 4,
		hp = 1500, ad = 75, as = 0.65, range = 1,
		armor = 70, mr = 70,
		color = Color3.fromRGB(120, 220, 220),
		icon = "🐲", animStyle = "tank",
		traits = { "Primordian", "Bastion", "Brawler" },
		ability = {
			name = "Thunder Bagua",
			description = "Coat his kanabō in Haoshoku Haki and unleash an eight-trigram thunder strike — physical damage in a wide cone with a stunning shockwave.",
			startingMana = 40, manaCost = 110, targeting = "current_target",
			effects = {
				{ type = "cone_damage", radius = 3, amount = { 500, 750, 1200 } },
				{ type = "aoe_stun", center = "target", radius = 2, duration = 1.8 },
				{ type = "buff", targeting = "self", stat = "ad", multiplier = 1.3, duration = 6 },
			},
		},
	},
	{
		id = "shanks", name = "Red-Haired Shanks", cost = 4,
		hp = 1100, ad = 80, as = 0.85, range = 1,
		armor = 55, mr = 55,
		color = Color3.fromRGB(220, 80, 80),
		icon = "🗡", animStyle = "melee",
		traits = { "Primordian", "Voyager" },
		ability = {
			name = "Divine Departure",
			description = "Draw Gryphon and unleash a single Haki-charged slash that splits the sky — true damage to the target line, executes the wounded.",
			startingMana = 20, manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "cone_damage", radius = 5, amount = { 600, 900, 1500 } },
				{ type = "execute", amount = { 400, 640, 1000 }, threshold = 0.30, color = "attack" },
			},
		},
	},
	{
		id = "boros", name = "Lord Boros", cost = 4,
		hp = 1200, ad = 50, as = 0.85, range = 5,
		armor = 50, mr = 50,
		color = Color3.fromRGB(255, 140, 100),
		icon = "👹", animStyle = "mage",
		traits = { "Mecha", "Eradicator" },
		ability = {
			name = "Collapsing Star Roaring Cannon",
			description = "Release stored energy as a planet-cracking beam from his chest — colossal magic damage that pierces every enemy in a long line.",
			startingMana = 40, manaCost = 100, targeting = "current_target",
			effects = {
				{ type = "cone_damage", radius = 6, amount = { 800, 1200, 2000 } },
				{ type = "aoe_stun", center = "target", radius = 1, duration = 1.5 },
			},
		},
	},
	{
		id = "cosmicgarou", name = "Cosmic Fear Garou", cost = 4,
		hp = 1200, ad = 75, as = 0.95, range = 1,
		armor = 60, mr = 60,
		color = Color3.fromRGB(60, 60, 100),
		icon = "🌌", animStyle = "assassin",
		traits = { "Mecha", "Challenger" },
		ability = {
			name = "God Reflection",
			description = "Copy the most recent enemy ability and weave it into a combo of warped martial strikes — chains physical damage between enemies.",
			startingMana = 0, manaCost = 50, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "chain_damage", initial = { 420, 630, 980 }, jumps = 4, falloff = 0.85, color = "attack" },
				{ type = "buff", targeting = "self", stat = "as", multiplier = { 1.6, 2.0, 2.5 }, duration = 5 },
			},
		},
	},
	{
		id = "dio", name = "DIO", cost = 4,
		hp = 1050, ad = 70, as = 0.85, range = 1,
		armor = 55, mr = 55,
		color = Color3.fromRGB(220, 200, 100),
		icon = "🧛", animStyle = "assassin",
		traits = { "Stargazer", "Marauder" },
		ability = {
			name = "The World: Time Stop",
			description = "ZA WARUDO — freeze every enemy for two seconds, then ORA them with The World's barrage of fists for massive physical damage.",
			startingMana = 30, manaCost = 90, targeting = "current_target",
			effects = {
				{ type = "aoe_stun", center = "self", radius = 5, duration = 2.0 },
				{ type = "damage", amount = { 600, 900, 1500 }, color = "attack" },
				{ type = "heal", targeting = "self", amount = { 300, 480, 750 } },
			},
		},
	},
	{
		id = "perfectcell", name = "Perfect Cell", cost = 4,
		hp = 1300, ad = 60, as = 0.80, range = 4,
		armor = 60, mr = 60,
		color = Color3.fromRGB(120, 200, 140),
		icon = "🐛", animStyle = "mage",
		traits = { "N.O.V.A.", "Replicator" },
		ability = {
			name = "Solar Kamehameha",
			description = "Cup hands and channel solar-class ki — fire a colossal beam that obliterates everything in a line and detonates on impact.",
			startingMana = 30, manaCost = 90, targeting = "current_target",
			effects = {
				{ type = "cone_damage", radius = 5, amount = { 650, 975, 1600 } },
				{ type = "aoe_damage", center = "target", radius = 2, amount = { 350, 525, 850 }, color = "spell" },
			},
		},
	},

	-------------------------------------------------------------------------
	-- Cost 5 (6 characters)
	-------------------------------------------------------------------------
	{
		id = "escanor", name = "Escanor, The One", cost = 5,
		hp = 1400, ad = 100, as = 0.85, range = 1,
		armor = 65, mr = 65,
		color = Color3.fromRGB(255, 200, 80),
		icon = "☀", animStyle = "melee",
		traits = { "N.O.V.A.", "Bastion", "Marauder" },
		ability = {
			name = "Cruel Sun",
			description = "Ascend to The One at high noon — for a brief moment Escanor's strength is infinite. Slam Rhitta down for catastrophic physical damage in a wide cone and grant a god-tier shield.",
			startingMana = 40, manaCost = 100, targeting = "current_target",
			effects = {
				{ type = "buff", targeting = "self", stat = "ad", multiplier = { 1.8, 2.2, 2.8 }, duration = 6 },
				{ type = "shield", targeting = "self", amount = { 600, 950, 1500 }, duration = 6 },
				{ type = "cone_damage", radius = 4, amount = { 800, 1200, 2000 } },
				{ type = "execute", amount = { 500, 800, 1250 }, threshold = 0.30, color = "attack" },
			},
		},
	},
	{
		id = "goku", name = "Son Goku (Ultra Instinct)", cost = 5,
		hp = 1200, ad = 60, as = 0.90, range = 4,
		armor = 55, mr = 55,
		color = Color3.fromRGB(180, 220, 255),
		icon = "☀", animStyle = "mage",
		traits = { "N.O.V.A.", "Eradicator", "Sniper" },
		ability = {
			name = "Mastered UI Kamehameha",
			description = "Enter Mastered Ultra Instinct, dodging the first incoming attack, then release a turquoise beam — colossal magic damage that ignores most resistances.",
			startingMana = 20, manaCost = 90, targeting = "current_target",
			effects = {
				{ type = "buff", targeting = "self", stat = "as", multiplier = { 1.6, 2.0, 2.5 }, duration = 6 },
				{ type = "cone_damage", radius = 6, amount = { 900, 1400, 2200 } },
				{ type = "execute", amount = { 500, 800, 1250 }, threshold = 0.25, color = "spell" },
			},
		},
	},
	{
		id = "saitama", name = "Saitama", cost = 5,
		hp = 1500, ad = 95, as = 0.90, range = 1,
		armor = 70, mr = 70,
		color = Color3.fromRGB(255, 230, 100),
		icon = "👊", animStyle = "melee",
		traits = { "Bulwark", "Bastion" },
		ability = {
			name = "Serious Punch",
			description = "Wind up casually, then throw a Serious Punch — the shockwave alone obliterates the target and shreds everything behind them. Anything low Health is one-shot.",
			startingMana = 50, manaCost = 110, targeting = "current_target",
			effects = {
				{ type = "dash" },
				{ type = "damage", amount = { 1200, 1800, 3000 }, color = "attack" },
				{ type = "cone_damage", radius = 5, amount = { 500, 800, 1300 } },
				{ type = "execute", amount = { 700, 1100, 1700 }, threshold = 0.40, color = "attack" },
			},
		},
	},
	{
		id = "gojo", name = "Satoru Gojo", cost = 5,
		hp = 1200, ad = 35, as = 0.95, range = 5,
		armor = 55, mr = 55,
		color = Color3.fromRGB(140, 200, 255),
		icon = "🔮", animStyle = "mage",
		traits = { "Galaxy Hunter" },
		ability = {
			name = "Hollow Purple",
			description = "Fuse Limitless Blue and Red into a singularity of imaginary mass — annihilate everything in a wide line and execute the wounded.",
			startingMana = 40, manaCost = 100, targeting = "current_target",
			effects = {
				{ type = "cone_damage", radius = 6, amount = { 1000, 1500, 2400 } },
				{ type = "execute", amount = { 600, 950, 1500 }, threshold = 0.35, color = "spell" },
				{ type = "aoe_stun", center = "target", radius = 2, duration = 1.5 },
			},
		},
	},
	{
		id = "beerus", name = "Beerus, God of Destruction", cost = 5,
		hp = 1300, ad = 50, as = 0.85, range = 4,
		armor = 60, mr = 60,
		color = Color3.fromRGB(180, 100, 220),
		icon = "😼", animStyle = "mage",
		traits = { "N.O.V.A.", "Eradicator" },
		ability = {
			name = "Hakai",
			description = "Extend a single fingertip — particles of destruction erupt around the largest cluster of enemies, dealing true damage and erasing low-Health targets.",
			startingMana = 30, manaCost = 90, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 3, amount = { 800, 1200, 2000 }, color = "spell" },
				{ type = "execute", amount = { 500, 800, 1250 }, threshold = 0.30, color = "spell" },
			},
		},
	},
	{
		id = "zeno", name = "Grand Zeno", cost = 5,
		hp = 1000, ad = 20, as = 0.70, range = 6,
		armor = 50, mr = 100,
		color = Color3.fromRGB(220, 100, 220),
		icon = "👶", animStyle = "mage",
		traits = { "Dark Lady" },
		ability = {
			name = "Erase Existence",
			description = "Casually wave a hand and erase a section of the battlefield from existence — instantly executes every enemy below 50% HP in a wide area.",
			startingMana = 50, manaCost = 120, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 3, amount = { 700, 1100, 1800 }, color = "spell" },
				{ type = "execute", amount = { 1000, 1500, 2500 }, threshold = 0.50, color = "spell" },
				{ type = "aoe_stun", center = "target", radius = 3, duration = 2.0 },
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
