--!strict
--@title: BotConfig
--[[@description:
	Data for the race AI: the identity pool a bot is rolled from, and the skill tiers that decide how
	one drives. A tier's driving numbers are RELATIVE to the kart's own stats, so retuning a kart
	retunes the field with it. Weights are relative, not percentages.
]]

export type Tier = {
	id: string,
	weight: number,
	-- Position on the 0..1 scale the adaptive roll draws against, not a difficulty multiplier.
	level: number,
	-- Fraction of the kart's sustained ceiling asked for on a straight; 1.0 on every tier by design
	-- (nobody is worse at holding a throttle) -- the governor's form is the only thing that lowers it.
	pace: number,
	-- Fraction of the kart's yaw authority spent in a corner; over 1 carries too much and scrubs exit.
	corner: number,
	steerGain: number,
	-- Seconds of steering lag. The biggest "is this a bot" tell: 0 reads as a rail.
	reaction: number,
	-- Studs it wanders off the road centre, resampled every few seconds.
	lineOffset: number,
	-- Per-second chance of a small mistake (a late lift or a wide entry, held ~0.6s).
	mistakeRate: number,
	-- Window after GO before the brake comes off. Sized against a human reacting to the lights
	-- (~0.25s): under that the whole field is simply gone before the player has moved.
	launchDelay: NumberRange,
	-- Multiplier on every wait between this bot's casts; where the tiers differ most in practice.
	castScale: number,
}

local BotConfig = {}

-- `level` is spaced so the top is REACHABLE: an ace tops out at 0.86, 1.0 is kept for `elite`.
BotConfig.Tiers = {
	{
		id = "rookie", weight = 2, level = 0.10,
		pace = 1.0, corner = 0.86, steerGain = 2.1, reaction = 0.24,
		lineOffset = 6.5, mistakeRate = 0.06,
		launchDelay = NumberRange.new(0.38, 0.9), castScale = 1.2,
	},
	{
		id = "casual", weight = 3, level = 0.38,
		pace = 1.0, corner = 0.96, steerGain = 2.5, reaction = 0.165,
		lineOffset = 4.5, mistakeRate = 0.028,
		launchDelay = NumberRange.new(0.3, 0.66), castScale = 1.05,
	},
	{
		id = "solid", weight = 3, level = 0.64,
		pace = 1.0, corner = 1.02, steerGain = 2.9, reaction = 0.11,
		lineOffset = 3.5, mistakeRate = 0.016,
		launchDelay = NumberRange.new(0.22, 0.48), castScale = 0.92,
	},
	{
		id = "ace", weight = 3, level = 0.86,
		pace = 1.0, corner = 1.03, steerGain = 3.2, reaction = 0.085,
		lineOffset = 2.4, mistakeRate = 0.012,
		launchDelay = NumberRange.new(0.17, 0.34), castScale = 0.82,
	},
	-- The extra comes out of the corner solve, not pace: `corner` stays under the kart's own
	-- LowSpeedYawRate and BotPilot's FORM_CORNER_CEIL.
	{
		id = "elite", weight = 2, level = 1.0,
		pace = 1.0, corner = 1.05, steerGain = 3.5, reaction = 0.062,
		lineOffset = 1.6, mistakeRate = 0.006,
		launchDelay = NumberRange.new(0.14, 0.27), castScale = 0.72,
	},
} :: { Tier }

-- A friend's name and face on an AI kart can read as "they're here"; false = random accounts only.
BotConfig.UseFriends = true
-- Leaderboard accounts are scanned first: they certainly play THIS game. Friends fill behind them.
BotConfig.UseLeaderboard = true
BotConfig.UseRandomAccounts = true
-- A real avatar replicates far more parts per kart than the authored rig; turn off if a grid costs too much.
BotConfig.UseRealAvatars = true
-- Sized per server kind, picked once at load (PrivateServerId is fixed for a server's life): a hub runs
-- several matches for hours and wants deep cover, a private/match server runs one grid.
-- warmAvatars = how many hold a BUILT rig; the rest keep only a HumanoidDescription until a refill pass.
-- randomTries bounds web calls per pass, not successes. staffFloor tops up from RoleConfig.Staff (0 = off).
BotConfig.IdentityPools = {
	hub = { size = 48, warmAvatars = 10, randomTries = 24, staffFloor = 4 },
	private = { size = 12, warmAvatars = 4, randomTries = 8, staffFloor = 4 },
}
BotConfig.IdentityFetchGap = 0.15 -- seconds between id lookups, so a refill can't trip the throttle

-- Owner cameos: the one place a bot is allowed a skin. userIds are RoleConfig's Owner rows, skins are
-- KartSkinConfig entries; a missing template falls back to a plain kart silently. 0 = off.
BotConfig.OwnerChance = 0.01
BotConfig.Owners = {
	{ userId = 4859807019, kartId = "Kart6", skin = "Kart6_ArminSupercar" }, -- Armin
	{ userId = 240209010, kartId = "Kart4", skin = "Kart4_BananaDenis" }, -- denis
	{ userId = 5662903226, kartId = "Kart6", skin = "Kart6_ShadowDrifter" }, -- sunder
}

-- Composed as <Word><Word><digits> rather than a fixed list, which repeats within one session.
BotConfig.NameFirst = {
	"Turbo", "Neon", "Frost", "Blaze", "Shadow", "Rapid", "Volt", "Nitro", "Crimson", "Astro",
	"Pixel", "Chill", "Rusty", "Silent", "Lucky", "Mega", "Iron", "Solar", "Toxic", "Zippy",
	"Cosmic", "Drift", "Ghost", "Hyper", "Jelly", "Midnight", "Noodle", "Onyx", "Pepper", "Quartz",
	"Rocket", "Sneaky", "Thunder", "Velvet", "Wobbly", "Zesty", "Bouncy", "Crispy", "Dizzy", "Fuzzy",
}

BotConfig.NameSecond = {
	"Racer", "Wolf", "Falcon", "Tiger", "Panda", "Rider", "Shark", "Comet", "Dragon", "Hawk",
	"Otter", "Panther", "Raven", "Sprint", "Storm", "Turtle", "Viper", "Wizard", "Yeti", "Bandit",
	"Chief", "Duck", "Engine", "Fox", "Gremlin", "Hero", "Jet", "Knight", "Llama", "Moose",
	"Ninja", "Pilot", "Rebel", "Sloth", "Toast", "Wave", "Bagel", "Cactus", "Donut", "Muffin",
}

BotConfig.NameSuffixes = { "", "", "", "_", "XD", "YT", "RBLX", "Gaming", "Plays" }

-- The kart a new player starts on, so the grid reads as players not a showcase. Empty = roll one of the 8.
BotConfig.KartId = "Kart5"

BotConfig.SkinChance = 0
BotConfig.DisplayNameChance = 0.55

-- Off deliberately: cosmetics are what a player owns, not what the field wears. Raising it drives the
-- whole skin chain off one kart attribute (`Skin_<abilityId>`) -- prop, projectile, splat, feed verb.
BotConfig.AbilitySkinChance = 0

-- Only three rigs exist (Assets.Rigs.RocketGunners); a per-bot tone is what stops a grid being one person.
BotConfig.SkinTones = {
	Color3.fromRGB(234, 184, 146),
	Color3.fromRGB(215, 155, 118),
	Color3.fromRGB(172, 125, 94),
	Color3.fromRGB(129, 90, 63),
	Color3.fromRGB(90, 62, 44),
	Color3.fromRGB(245, 205, 176),
	Color3.fromRGB(204, 142, 105),
	Color3.fromRGB(255, 204, 153),
}

-- Rolled over the rig's authored Shirt/Pants. Empty by design: a wrong asset id renders as a blank
-- texture, never a warning.
BotConfig.Outfits = {} :: { { shirt: string?, pants: string? } }

-- Bots never drift, so the drift bonus a player carries is handed back as a flat top-speed term sized
-- off the kart's own drift numbers at this tier (0 = the flat bonus alone, ~+4). Negative = none.
-- Kept small on purpose: a permanent speed edge is what made the field feel unfair, not the driving.
BotConfig.DriftMatchTier = 0

-- Share of the race, off the leader's laps / LapGoal, over which the bot CHASE and player catch-up ease to
-- neutral, so the last stretch is decided by driving. A bot ahead keeps easing off, or the finish is its breakaway.
BotConfig.LateRaceFadeShare = 0.2

-- Form units/s a governed bot sheds CHASE form (above 1) once it stops being behind; at the profile's own
-- slew a 1.8 chase carried the bot ~70 studs past the player before it let go.
BotConfig.ChaseReleaseSlew = 1.6

-- Floor between casts (the ability's own BaseCooldown wins when longer), opening grace after GO, and
-- the jitter that stops a grid firing on one beat. All scaled per bot by its tier's `castScale`.
BotConfig.CastFloor = 1.8
BotConfig.CastGrace = 3.5
BotConfig.CastJitter = NumberRange.new(0, 2.5)

-- Bots pay MORE than an ability's own cooldown. A player picks a moment; a bot fires the tick it can,
-- so the same number reads as spam from the receiving end -- worst in a 1v1, where every cast is aimed
-- at the only other kart. Per-ability entries multiply on top of the global one.
BotConfig.CastCooldownScale = 1.5
BotConfig.CastCooldownPerAbility = {
	SlimeThrow = 1.9,
} :: { [string]: number }

-- Rolled ONCE PER BOT and applied to every wait it takes, so it is a personality rather than noise.
-- CastJitter cannot do this job: it is added after a cast, so the opening volley (GO + CastGrace) is
-- the same instant for every bot on the layer.
BotConfig.CastStagger = NumberRange.new(0, 7)
-- Within one bot's rack, slot N waits this much longer than slot N-1.
BotConfig.RackStagger = 2.5
-- Only a CEILING on how far a bot looks; each ability is still held to its own `Range` in BotDriver's
-- rack, because a bot force-casts at a named victim and so skips CanActivate's range check.
BotConfig.TargetRange = 260

-- Rivals fight back: near a rival (a human preferred) a bot casts sooner, aims its offence at them and
-- raises a defence when one closes from behind. Scaled by tier level, so a rookie stays tame.
BotConfig.Rivalry = {
	Enabled = true,
	NearStuds = 140,
	ThreatStuds = 45,
	-- Wait between casts and ability cooldown near a rival, at full aggression (an elite).
	NearCastScale = 0.55,
	NearCooldownScale = 0.8,
	-- Share of that aggression a level-0 tier still gets.
	MinAggression = 0.25,
	RetrySeconds = 0.4,
	-- A bot target is scored this much further away than a human at the same distance.
	BotTargetPenalty = 2.0,
	-- Share of the slipstream tow + slingshot a bot gets; the player keeps all of it, so the player closes faster.
	DraftScale = 0.85,
	Defensive = { Shield = true, Jump = true, BalloonBoost = true } :: { [string]: boolean },
}

-- A bot whose form says it is chasing (behind its station) spends these to close; otherwise they are held for it.
BotConfig.ChaseCast = {
	MinForm = 1.2,
	Abilities = { NitroBoost = true } :: { [string]: boolean },
}

-- Candidate lists, one per role, intersected with the live player roster -- a disabled, admin-only or
-- misspelled id is dropped, and a role left with nothing simply doesn't fill its slot. One per role
-- rather than three from a bag, which routinely dealt a bot three defensive or three offensive picks.
BotConfig.Kits = {
	boost = { "NitroBoost" },
	assist = { "Shield", "Jump", "BalloonBoost" },
	-- The slot that teaches the game has a roster: spectacle over efficiency. BlackHole: see KitDeny.
	fun = { "DiscoFever", "UFO", "Magnetizer", "SlimeThrow" },
} :: { [string]: { string } }

-- Never rolled, whatever a kit says: BlackHole holds the kart it catches, and a field that can each do
-- it turns a race into a series of pauses.
BotConfig.KitDeny = { "BlackHole" }

-- These rarities only reach a bot once EVERY human in the match holds `UnlockRank`, so new players never meet a UFO.
BotConfig.StrongKit = {
	Rarities = { Legendary = true, Mythic = true, Admin = true } :: { [string]: boolean },
	UnlockRank = "GoldI",
}

-- Roles filled, in order. Slot 1 is the one a spectator's row shows first.
BotConfig.KitRoles = { "boost", "assist", "fun" }

-- Read off the ability's rarity, which AbilityShopConfig derives from its price -- pricing an ability
-- tiers it here too. Same 0..1 scale as a Tier's `level`.
BotConfig.KitLevels = {
	Common = 0.10,
	Rare = 0.35,
	Epic = 0.60,
	Legendary = 0.85,
	Mythic = 1.00,
	Admin = 1.00,
} :: { [string]: number }

BotConfig.Kit = {
	-- Unrated abilities (no price, no override) sit mid-roster rather than at either end.
	DefaultLevel = 0.50,
	-- How far above its own level a bot may still reach; past this the weight falls off fast, not to zero.
	Reach = 0.30,
	Floor = 0.08,
}

-- Pacing profiles keyed by MatchModes id (`default` when a mode has no row); see BotGovernor. Every
-- number is a GAP IN LAPS (~0.05 laps is a long straight), the unit standings come in.
export type Profile = {
	-- Tiers this mode may roll. Empty = all of them.
	tiers: { string },
	-- Abilities this mode's bots may carry. Empty = the whole player roster.
	abilities: { string },
	-- Gap error inside which a bot just races its own pace.
	deadzone: number,
	-- Gap error at which the governor is at full strength when the bot is AHEAD (easing off).
	full: number,
	-- ...and when BEHIND. Separate: easing must be gradual or it reads as braking, while a dropped bot
	-- has to be visibly chasing almost at once.
	fullBehind: number,
	-- Scale on a bot's driving. Below 1 it eases off AND gets sloppier (applyForm); above 1 it presses.
	minForm: number,
	maxForm: number,
	-- Form units per second; the change must never be felt, only its result.
	slew: number,
	-- Where each bot wants to sit relative to the reference human, in laps.
	allyGap: number,
	enemyGap: number,
	-- Per-bot scatter on the target, so the field doesn't ease off in one visible block.
	jitter: number,
	-- Rubber-band assist (Round/Catchup units) granted at maxForm, scaled to nothing at form 1: form
	-- alone raises only what a flat-out bot ASKS for. Governed bots take this INSTEAD of Catchup's own
	-- band -- two bands on one kart surge.
	chaseBonus: number,
	chaseAccel: number,
	-- Share of the chase (form above 1 and its assist) a bot on the reference human's own side gets. nil = 1.
	allyChaseScale: number?,
	-- Fixed steps between corner solves; 1 = every tick. Deliberately no per-mode pose RATE: two rate
	-- limiters in series beat against each other, so PoseBatcher's `Kart_PoseHz` owns the wire alone.
	bendEvery: number,
	-- Scale on every bot's racecraft aggression (BotConfig.Racecraft); 0 races clean. nil = 1.
	racecraft: number?,
	-- Strike attempts on each enemy human per race (nil = Racecraft.StrikeBudget), a scale on strike
	-- aggression (nil = 1), and false = swipes only, never a boosted ram.
	strikeBudget: number?,
	strikeScale: number?,
	strikeRam: boolean?,
	-- Cap on an ability's own cooldown for this mode's bots, seconds. nil = no cap.
	castCooldownCap: number?,
	-- false opts this mode's bots out of BotConfig.Rivalry.
	rivalry: boolean?,
	-- false keeps this mode's bands at full strength to the flag (BotConfig.LateRaceFadeShare). nil = fade.
	lateFade: boolean?,
	-- false opts this mode out of BotConfig.Pressure (the chase lifting when a player pulls away).
	pressure: boolean?,
	-- Fixed roster in spawn order, so a mode being TUNED is the same race twice. Empty = roll everything.
	-- Identity is never pinned. `abilities` pins the whole rack (boost/assist/fun); `ability` is the
	-- older one-ability form, still honoured as a rack of one.
	roster: { { kartId: string?, tier: string?, ability: string?, abilities: { string }? } },
	-- Sudden death only: these fields replace the profile's for as long as overtime is live
	-- (BotDriver.concede, raised by Match). nil = race overtime exactly as the rest of the race.
	overtime: Concession?,
}

-- `hold` lands at the banner and is the invisible half (stop GAINING); `concede` actually sheds pace and
-- is blended across startAt..fullAt, so it arrives on the run to the line. `concede` blends from what
-- `hold` left, not from the raw profile.
export type ConcessionFields = {
	allyGap: number?,
	enemyGap: number?,
	full: number?,
	minForm: number?,
	maxForm: number?,
	slew: number?,
}

export type Concession = {
	hold: ConcessionFields?,
	concede: ConcessionFields?,
	startAt: number?,
	fullAt: number?,
}

BotConfig.Profiles = {
	-- The tutorial mode: the most tightly governed field in the game, and it gets genuinely worse as it
	-- eases (applyForm) rather than merely slower, so a beginner is never lapped by a perfect car.
	beginners = {
		tiers = { "casual", "solid" },
		-- Unused: the roster pins every rack. Left empty so a roster entry without a kit still rolls one.
		abilities = {},
		-- On a ~3900 stud lap: 39 studs of free racing either side, full chase by 98 behind, full
		-- ease-off by 197 ahead. Narrower and the band shows.
		deadzone = 0.01,
		full = 0.05,
		fullBehind = 0.025,
		-- No lower: at 0.40 the field crawled at 55 studs/s off a 138 base and read as broken, not beatable.
		minForm = 0.62,
		-- Above 1 so a dropped bot closes, but gently: at 1.6 with a 45 chase an opponent the player had
		-- passed came flying back by, which reads as a cheating AI rather than a person catching up.
		maxForm = 1.3,
		-- Flat-out to easing in ~2s: quick enough to track a player who just crashed without being seen to.
		slew = 0.55,
		-- Partner ~20 studs up as a line, opponents ~16 back: close enough that neither side runs away.
		allyGap = 0.005,
		enemyGap = -0.004,
		jitter = 0.008,
		chaseBonus = 30,
		chaseAccel = 0.7,
		-- The partner drifts back up rather than chasing: a teammate storming past is not a racing line.
		allyChaseScale = 0.5,
		-- A corner does not change shape in 16ms; 1 bought a node-chain walk per bot per tick and no
		-- sharper a line (the steering that consumes the answer runs every tick either way).
		bendEvery = 2,
		-- A first race is taught, not contested: no blocking, no passing moves, no shoves.
		racecraft = 0,
		-- ...except a gentle swipe or two, so a first race still shows what a hit costs. No boosted rams.
		strikeBudget = 0,
		strikeScale = 0.5,
		strikeRam = false,
		-- Bots still only fire when the player's shield is up (TutorialService.applyWithheld), so a short
		-- cap raises the number of teachable moments, not the difficulty.
		castCooldownCap = 8,
		-- The lessons script who casts at whom; a bot hunting the player would talk over them.
		rivalry = false,
		-- The lesson script and its overtime concession own the finish.
		lateFade = false,
		-- A first-timer pulling away is the result we want, not a rating to correct.
		pressure = false,
		-- The field concedes the sudden-death lap: a first-timer must win and know why. Everything below
		-- is a target, never a rule -- crash on the lap and you still lose it.
		overtime = {
			-- Stage 1, at the banner: stops bots GAINING, with nothing to see. Without it the partner spends
			-- the first half of the window at form 1.20 driving away (measured 182 studs up at 0.45/0.8).
			hold = {
				-- Level, not behind: being driven to is the visible part; keeping station is not.
				allyGap = 0.0,
				-- No chasing to the flag -- a 30s lap is plenty to take a conceded win back at the line.
				-- enemyGap untouched: opponents already sit behind, and moving them here would be visible.
				maxForm = 1.0,
			},
			-- Stage 2, blended over startAt..fullAt, so the visible half lands on the drag to the flag.
			concede = {
				allyGap = -0.05, -- ~195 studs back on a 3900 stud lap: clearly beaten, still in the mirror
				enemyGap = -0.06,
				-- Must stay WIDER than the target: at the mode's 0.05 a bot merely level with the player was
				-- already saturated, so the whole field hit the floor on the same instant and read as freezing.
				full = 0.12,
				-- A floor only a bot a long way clear reaches. ~83 studs/s off a 138 base; the old 0.25 was
				-- 35 studs/s, which on a race track reads as a wreck.
				minForm = 0.6,
				-- Slower than the mode's 0.55: a field that sheds speed inside a second reads as a switch.
				slew = 0.3,
			},
			-- Fractions of the overtime window. Nothing visible happens before startAt.
			startAt = 0.45,
			fullAt = 0.8,
		},
		-- Spawn order is pad order; TutorialConfig.BotTeamIds assigns sides ([1] partner on T1, [2][3]
		-- opposition on T2). Karts must all differ from each other AND from TutorialConfig.KartId, or
		-- they fall through to BotConfig.KartId -- the very kart the tutorial forces on the player. They
		-- are the cheap end on purpose; see TutorialConfig.HiddenKarts.
		roster = {
			-- TRAP: BEWARE drops an 18-stud wall BEHIND the caster with no ally filter, and the governor
			-- holds this partner just AHEAD of the player, so the wall lands in their path.
			{ tier = "solid", kartId = "Kart1", -- Toy Car, 200 Volts
				abilities = { "NitroBoost", "Jump", "BEWARE" } },
			-- [2] owns the magnet the shield lesson force-casts, so the cast reads as less scripted.
			-- The opponents are mid-field people, not the top tiers: elite/ace drive a rail-tight line with
			-- near-zero mistakes and read as a bot (or as unbeatable) to someone on their first race.
			{ tier = "solid", kartId = "Kart3", -- Golf Kart, 700 Volts
				abilities = { "NitroBoost", "Shield", "Magnetizer" } },
			{ tier = "casual", kartId = "Kart7", -- Truck, 400 Volts
				abilities = { "NitroBoost", "BalloonBoost", "SlimeThrow" } },
		},
	},
	-- Everything else. Asymmetric: pressing engages sooner and harder than easing, because a dropped bot
	-- must be visibly chasing. Comment figures are the ~3900 stud Desert lap; every number is in LAPS.
	default = {
		tiers = {},
		abilities = {},
		-- ~12 studs of free racing either side: inside it the pack is decided by driving, not the band.
		deadzone = 0.003,
		-- Full ease-off by ~70 studs clear. At 117 a bot that got a clean start was still at most of its
		-- pace while already out of sight, and kept extending.
		full = 0.018,
		-- Full chase ~47 studs back, so a dropped bot rejoins the pack before it's out of sight.
		fullBehind = 0.012,
		-- BotPilot.applyForm spends this across corner speed, line and mistakes, not top speed alone --
		-- a bot that only lost speed on the straight then nailed the apex reads as scripted.
		minForm = 0.66,
		-- A chase that closes over a straight, never one that rockets past and is gone.
		maxForm = 1.4,
		-- Full swing in ~1.7s. Faster and the band is a surge you can watch.
		slew = 0.35,
		-- Teammates ~16 studs back, opponents ~8 up: at 0/0 the partners the player drafts sat in the deadzone
		-- ahead all race and the opponents were left behind, so there was nobody to fight.
		allyGap = -0.004,
		enemyGap = 0.002,
		-- Each bot's own fixed scatter, ~+/-12 studs: never a clump, never out of reach.
		jitter = 0.003,
		chaseBonus = 45,
		chaseAccel = 1.1,
		-- A dropped opponent closes firmly; a teammate behind only drifts back up.
		allyChaseScale = 0.5,
		bendEvery = 4,
		racecraft = 1,
		-- Live cooldowns are balanced for a player choosing their moment; a bot on a 35s Magnetizer uses
		-- it twice a race. Still slower than the floor between two casts, and castScale moves it again.
		castCooldownCap = 16,
		roster = {},
	},
} :: { [string]: Profile }

-- The tier roll happens before the lights and cannot be revisited, so this watches how fast the best
-- human is pulling away from the best bot and lifts the CHASE SIDE ONLY -- never minForm or the
-- ease-off, and it all decays once the gap stops growing.
BotConfig.Pressure = {
	Enabled = true,
	-- Laps/s of gap being gained before this reads as pace; 0.003 is ~12 studs/s of real advantage.
	GainPerSec = 0.003,
	-- Falls slower than it rises: a quick player is still quick through the one corner they fluffed.
	RiseSeconds = 3.5,
	FallSeconds = 14,
	-- The ceiling full pressure turns the chase into, not the norm.
	MaxForm = 1.6,
	FullBehind = 0.018,
	-- Held under KartRegistry.plausibleTopSpeed -- past it the anti-cheat refuses the bot's own lap progress.
	ChaseBonus = 60,
	ChaseAccel = 1.3,
}

-- One 0..1 rating per player, moved by where they finish (Round/Bots/BotSkill). It picks WHO IS ON THE
-- GRID and nothing else: a bot chosen to fit the player still drives its own honest tier all race.
BotConfig.Skill = {
	-- Low on purpose: this is the rating a player's FIRST matchmade grid is drawn around, and a
	-- newcomer meeting `solid` reads as a game that does not want them.
	Default = 0.34,
	-- Fraction of the gap to a race's result. ~7 races to cross half the scale.
	Learn = 0.18,
	-- Width of the draw, in Tier.level units: never three copies of one tier, never an `ace` for a beginner.
	Spread = 0.28,
	-- Weight a tier keeps however far it sits from the rating, so the field still has some shape.
	Floor = 0.15,
	Min = 0.05,
	Max = 1.0,
	-- A streak accelerates the CLIMB rather than adding to a result (a win already scores 1.0). Losing
	-- always falls at the base Learn.
	StreakFrom = 3, -- wins in a row before the rating starts climbing faster
	StreakLearn = 0.12, -- added to Learn per win past StreakFrom
	LearnMax = 0.45, -- ceiling: even a long streak takes several races to reach `elite`
	-- The same streak read again as a direct lift on THIS race's draw; never written down, and it
	-- evaporates the moment the streak breaks.
	StreakBumpFrom = 3,
	StreakBump = 0.05,
	StreakBumpMax = 0.15,
	-- Only ever upward: a randomly easy race is a race nobody remembers. Kept low because a spiked
	-- grid lands on a beginner as often as on anyone, and early on it is indistinguishable from a bug.
	SpikeChance = 0.12,
	SpikeBoost = NumberRange.new(0.10, 0.22),
}

function BotConfig.profileFor(modeId: string?): Profile
	local row = if modeId then BotConfig.Profiles[modeId] else nil
	return row or BotConfig.Profiles.default
end

-- Every bot solves the SAME racing line, so each owns a lane for the race (a ladder either side of
-- centre in spawn order) and its wander rides on top; `lineOffset` alone cannot separate them because
-- it is rolled around the same centre. Avoid* is the second half: two bots at different speeds still
-- meet, so one that finds a neighbour in its box slides its aim point around.
BotConfig.Lanes = {
	-- Max must stay inside the narrowest road on the roster or a bot lanes itself into the scenery.
	Step = 5.0,
	Max = 11.0,
	-- What is left of a tier's own lineOffset once it has a lane: texture, not the separation itself.
	Wander = 0.45,
	-- The box a bot looks in: this far ahead, this far back, this far to either side.
	AvoidLead = 22,
	AvoidBack = 5,
	AvoidWidth = 7.5,
	-- Studs of lateral aim shift one neighbour at zero range is worth, and the ceiling on the total.
	AvoidPush = 6.0,
	AvoidMax = 12.0,
	-- Studs/s the avoidance term may move; snapping it reads as a twitch.
	AvoidSlew = 22,
}

-- RACECRAFT (BotPilot): bots defend, attack and lean on rivals. Every behaviour scales with a bot's
-- aggression: its tier's `level` above LevelFloor (a rookie races clean) times the profile's `racecraft`.
BotConfig.Racecraft = {
	Enabled = true,
	LevelFloor = 0.2,
	-- A rival that is itself a bot counts this much: the fight is with the player, not an AI pile-up.
	BotRivalScale = 0.4,
	-- A corner tighter than this ahead: take the corner, not the block.
	CalmRadius = 80,
	-- DEFEND: a rival this far behind, closing at least this fast, gets its line shadowed.
	DefendRange = 45,
	DefendMinClosing = 2,
	DefendReaction = 0.35,
	DefendMaxShift = 7,
	-- One defensive move per this long: blocking once is racing, weaving is not.
	DefendCommitSeconds = 1.6,
	-- ATTACK: a rival ahead inside AttackRange x AttackWidth is followed in its wake, then passed from AttackPullOut.
	AttackRange = 60,
	AttackWidth = 9,
	AttackPullOut = 22,
	AttackClearance = 7,
	AttackMaxShift = 10,
	AttackCommitSeconds = 2.2,
	-- SHOVE: alongside (ShoveOverlap ahead/behind, ShoveMinGap..ShoveMaxGap across), a burst of line at the rival.
	ShoveOverlap = 6,
	ShoveMinGap = 3.5,
	ShoveMaxGap = 9,
	ShoveChance = 0.35, -- per second, at aggression 1
	ShoveSeconds = 0.45,
	ShoveOvershoot = 2.5,
	ShoveMinSpeed = 45,
	-- Studs/s the racecraft line may move; a shove moves faster so it lands as contact.
	Slew = 9,
	ShoveSlew = 26,
	-- STRIKE: a real hit on an enemy HUMAN, rationed per human per race. A swipe throws the line through a
	-- kart alongside (StrikeOverlap fore/aft, ShoveMinGap..StrikeSideGap across); a ram lines up on one ahead
	-- (inside StrikeRange x StrikeWidth) and fires a held RamAbilities boost into it.
	StrikeMinAggression = 0.3,
	StrikeBudget = 5,
	StrikeChance = 0.6, -- per second, at strike aggression 1
	StrikeGrace = 10,
	StrikeCooldown = 9,
	-- Between any two bots' strikes on the same human: never a dogpile.
	StrikeHumanGap = 14,
	StrikeMinSpeed = 100,
	StrikeOverlap = 8,
	StrikeSideGap = 14,
	StrikeOvershoot = 5,
	StrikeSeconds = 0.6,
	StrikeRange = 40,
	StrikeWidth = 5,
	StrikeRamSeconds = 1.4,
	StrikeSlew = 48,
	RamAbilities = { NitroBoost = true } :: { [string]: boolean },
}

-- SOLID hazards (Boulder), which the lane system above cannot see: it only knows about karts, so on
-- a hard map every bot solved the same line into the same rock. See BotHazards.
BotConfig.Hazards = {
	-- Studs of road ahead the line is checked against, ~1s of travel at racing pace.
	Lookahead = 130,
	-- Studs either side of a rock the line must leave, on top of its own radius.
	Clearance = 7.0,
	-- Ceiling on one dodge, and on where a dodge may leave the bot relative to the road centre. Max is
	-- wider than Lanes.Max because a rock parked on the racing line has to be worth leaving the lane
	-- for -- but never wider than the road.
	Shift = 16.0,
	Max = 16.0,
	-- Studs/s the dodge may move, and how far a bot may be from the road centre for it to count as
	-- scenery rather than a hazard on the line.
	Slew = 26,
	MaxFromRoad = 90,
	-- After backing off something it wedged on, a bot holds this much line away from it for this long
	-- -- reversing clears a wall, but the aim that put it there drives it straight back onto a rock.
	Shy = 9.0,
	ShySeconds = 2.5,
}

-- Slime's bite on a human is the screen splat, which a pilot never sees, so a slimed bot is blinded here.
BotConfig.Slimed = {
	ReactionSeconds = 0.3, -- steering is only re-read this often, so corners come late and wide
	SpeedShare = 0.7, -- lifts to this share of its own BaseTopSpeed
}

-- Only ever the BOT's side of a contact: a player's client resolves its own bumps against bot karts
-- either way (RemoteContactProvider). "off" also skips the per-tick contact capture entirely.
-- "players" = no AI pile-ups on lap one; "bots" = bots shove each other only; "all" = everything.
BotConfig.BotContact = "all" :: "off" | "players" | "bots" | "all"

local function skillWeight(tier: Tier, skill: number?): number
	if not skill then
		return 1
	end
	local d = (tier.level - skill) / math.max(BotConfig.Skill.Spread, 1e-3)
	return math.max(math.exp(-d * d), BotConfig.Skill.Floor)
end

-- `pool` empty/nil = every tier. `skill` nil = a flat roll, which is what a bot-only sim and the pinned
-- rosters want; otherwise weights are drawn around that 0..1 rating.
function BotConfig.rollTier(pool: { string }?, skill: number?): Tier
	local allowed: { Tier } = {}
	for _, t in BotConfig.Tiers do
		if not pool or #pool == 0 or table.find(pool, t.id) then
			table.insert(allowed, t)
		end
	end
	if #allowed == 0 then
		allowed = BotConfig.Tiers
	end
	local total = 0
	for _, t in allowed do
		total += t.weight * skillWeight(t, skill)
	end
	local roll = math.random() * total
	for _, t in allowed do
		roll -= t.weight * skillWeight(t, skill)
		if roll <= 0 then
			return t
		end
	end
	return allowed[#allowed]
end

function BotConfig.tierById(id: string): Tier?
	for _, t in BotConfig.Tiers do
		if t.id == id then
			return t
		end
	end
	return nil
end

return BotConfig
