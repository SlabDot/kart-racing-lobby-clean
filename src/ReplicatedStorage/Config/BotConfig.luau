--!strict
--@title: BotConfig
--[[@description:
	Data for the race AI: the pool a bot's identity is rolled from, and the skill tiers that decide
	how one drives. BotPersona rolls an identity, BotPilot reads a tier's numbers every step.

	A tier's driving numbers are all RELATIVE to the kart's own stats (pace is a fraction of
	BaseTopSpeed, corner is a fraction of the kart's usable yaw rate), so retuning a kart retunes the
	field with it. Weights are relative, not percentages -- add a tier by adding a row.
]]

export type Tier = {
	id: string,
	weight: number,
	-- Where this tier sits on the 0..1 skill scale the ADAPTIVE roll draws against (see BotConfig.Skill
	-- and Round/Bots/BotSkill). Not a difficulty multiplier — purely a position, so a player rated 0.7
	-- meets mostly `solid` karts. `weight` still decides the shape of the draw within reach of it.
	level: number,
	-- Fraction of the kart's SUSTAINED ceiling (base + sustain boost, or a live boost where that is
	-- higher) this bot asks for on a straight -- BotPilot.paceCeiling.
	--
	-- EVERY TIER IS 1.0, and that is the point: a straight is a held throttle, and nobody is worse at
	-- holding a throttle. A field that was slower ON THE STRAIGHT was a field the player simply drove
	-- away from, however good its corners were. What separates the tiers is everything below --
	-- corner speed, reaction, line, mistakes, launch and how fast they get their abilities back.
	-- The GOVERNOR still scales this (form < 1), which is the one thing that should ever make a bot
	-- slower in a straight line: it is a leash on a runaway, not a skill level.
	pace: number,
	-- Fraction of the kart's yaw authority it dares spend in a corner. Under 1 = leaves margin and
	-- corners slower than the kart could; over 1 = carries too much and scrubs the exit.
	corner: number,
	-- Steering P-gain on the yaw error to the aim point.
	steerGain: number,
	-- Seconds of steering lag. The single biggest "is this a bot" tell: 0 reads as a rail.
	reaction: number,
	-- Studs it wanders off the road centre, resampled every few seconds -- nobody drives a centre line.
	lineOffset: number,
	-- Per-second chance of a small mistake (a late lift or a wide entry, held ~0.6s).
	mistakeRate: number,
	-- Seconds after GO before it lets go of the brake. A launch nobody blows is a launch nobody made.
	launchDelay: NumberRange,
	-- Multiplier on every wait between this bot's casts -- the ability's own cooldown and the floor
	-- between any two. Under 1 = a driver who is on the button the moment it comes back; over 1 = one
	-- who forgets they have it. This is where the tiers differ on ABILITIES, which is most of what
	-- separates two players driving the same kart.
	castScale: number,
}

local BotConfig = {}

-- `level` is spaced so the top of the table is REACHABLE: `ace` used to sit at 0.95, which meant only
-- a near-maxed rating ever met one and the field a good player raced was mostly `solid`. An ace now
-- tops out at 0.86 and 1.0 is kept for `elite`.
BotConfig.Tiers = {
	{
		id = "rookie", weight = 2, level = 0.10,
		pace = 1.0, corner = 0.86, steerGain = 2.1, reaction = 0.24,
		lineOffset = 6.5, mistakeRate = 0.06,
		launchDelay = NumberRange.new(0.2, 0.6), castScale = 1.2,
	},
	{
		id = "casual", weight = 3, level = 0.38,
		pace = 1.0, corner = 0.96, steerGain = 2.5, reaction = 0.165,
		lineOffset = 4.5, mistakeRate = 0.028,
		launchDelay = NumberRange.new(0.1, 0.34), castScale = 1.05,
	},
	{
		id = "solid", weight = 3, level = 0.64,
		pace = 1.0, corner = 1.02, steerGain = 2.9, reaction = 0.11,
		lineOffset = 3.5, mistakeRate = 0.016,
		launchDelay = NumberRange.new(0.05, 0.18), castScale = 0.92,
	},
	{
		id = "ace", weight = 3, level = 0.86,
		pace = 1.0, corner = 1.05, steerGain = 3.2, reaction = 0.075,
		lineOffset = 2.0, mistakeRate = 0.006,
		launchDelay = NumberRange.new(0.03, 0.1), castScale = 0.82,
	},
	-- The one tier allowed past the notional ceiling. `pace` above 1 buys nothing (it is a fraction of
	-- the kart's LIVE top speed, boost included, so 1.0 is already flat out), so the extra comes out of
	-- the corner solve: 1.06 asks for 1.4 rad/s, still under the kart's own LowSpeedYawRate and the same
	-- over-drive BotPilot already tolerates on a chase (FORM_CORNER_CEIL). Bots do not drift, so this is
	-- about where an AI kart tops out against a player who does.
	{
		id = "elite", weight = 2, level = 1.0,
		pace = 1.0, corner = 1.08, steerGain = 3.5, reaction = 0.05,
		lineOffset = 1.2, mistakeRate = 0.002,
		launchDelay = NumberRange.new(0.02, 0.07), castScale = 0.72,
	},
} :: { Tier }

-- REAL IDENTITIES (BotIdentity). A bot wearing a real account's name + userId gets a real avatar
-- headshot on the scoreboard and that account's outfit on the driver — the generated names below are
-- the fallback for when the pool is dry (offline, rate-limited, a server of strangers).
--
-- UseFriends puts names the player RECOGNISES on the grid, which is the strongest version of this and
-- also the one to think about: a friend's name and face on an AI kart can read as "they're here".
-- Set it false to use only random accounts.
BotConfig.UseFriends = true
-- The world leaderboard outranks both: those accounts certainly exist, certainly play THIS game,
-- and their names read as regulars rather than strangers. Scanned first; friends fill behind it.
BotConfig.UseLeaderboard = true
BotConfig.UseRandomAccounts = true
-- Seat that account's REAL avatar as the driver, built the way the Wingman ability builds its friend
-- gunner. Off = the authored Assets.Rigs template, repainted with the account's skin tone. Each build
-- is a web fetch plus a rig assembly, done in the background pool — but a full avatar also replicates
-- more parts per kart than the authored rig does, so this is the knob to turn off if a packed grid
-- ever costs too much.
BotConfig.UseRealAvatars = true
-- The identity pool is sized per SERVER KIND (BotIdentity picks the row at load; PrivateServerId is
-- fixed for a server's life).
--   • hub — the public lobby, and Studio. Several arena matches run at once and the server lives for
--     hours, so it wants deep cover: sized for the 30-matches-with-bots target, because at 12 the pool
--     drained after the FOURTH grid and every later bot rolled a generated name with no avatar (blank
--     photo on the action feed / leaderboards).
--   • private — anything with a PrivateServerId: a reserved match server (one grid, then everyone
--     teleports out) and a player's own private server (a handful of people). One grid at a time, so
--     the hub's depth is web calls and rig memory spent on cover that is never handed out.
-- Drained-anyway stragglers are healed by BotDriver's late-bound avatar adoption, so a short pool
-- costs a face, never a racer.
--
-- size         — identities held. warmAvatars — how many of them hold a BUILT rig; the rest keep only
-- their HumanoidDescription (ONE instance against a rig's ~300) and are built by the next refill pass
-- as the warm set drains. randomTries — sampled ids per refill pass; most miss (a free id, a deleted
-- account), so this bounds the web calls a pass can make, not how many it needs to succeed.
-- staffFloor  — when a pass ends under this, the STAFF accounts (Config/RoleConfig.Staff) are fetched
-- to fill the gap: six known-good ids that always resolve, so a rate-limited server still races real
-- names and real headshots instead of generated handles. 0 turns it off.
BotConfig.IdentityPools = {
	hub = { size = 48, warmAvatars = 10, randomTries = 24, staffFloor = 4 },
	private = { size = 12, warmAvatars = 4, randomTries = 8, staffFloor = 4 },
}
BotConfig.IdentityFetchGap = 0.15 -- seconds between id lookups, so a refill can't trip the throttle

-- OWNER CAMEOS. Rarely, a bot is one of the three owners: their real account (name, display name and
-- their own avatar as the driver) on the kart + admin skin that belongs to them. This is the one place
-- a bot is allowed a skin — it is not the shop showing off, it is the joke of racing the dev whose
-- banana kart the loading tips talk about, and at 1% a player meets one every hundred-odd bots.
-- The userIds are the Owner rows of Config/RoleConfig; the skins are their KartSkinConfig entries.
-- A cameo never doubles up on a grid, and it silently falls back to a plain kart if the skin template
-- is missing. Set the chance to 0 to turn the whole thing off.
BotConfig.OwnerChance = 0.01
BotConfig.Owners = {
	{ userId = 4859807019, kartId = "Kart6", skin = "Kart6_ArminSupercar" }, -- Armin
	{ userId = 240209010, kartId = "Kart4", skin = "Kart4_BananaDenis" }, -- denis
	{ userId = 5662903226, kartId = "Kart6", skin = "Kart6_ShadowDrifter" }, -- sunder
}

-- Usernames are built as <Word><Word><digits> with a few real-looking shapes mixed in, rather than
-- read from a fixed list: a 4-bot grid off a 30-name list repeats within a session, and a name a
-- player saw yesterday on a different kart reads as scenery, not a person.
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

-- Roblox display names drop the digits and often the second word, so a bot's plate and its @handle
-- differ the way a real account's does.
BotConfig.NameSuffixes = { "", "", "", "_", "XD", "YT", "RBLX", "Gaming", "Plays" }

-- The kart every bot drives: the same one a new player starts on, so the grid reads as players
-- rather than as a showcase of things you have to buy. Empty = roll one of the 8 numbered karts.
BotConfig.KartId = "Kart5"

-- Chance a bot wears a kart skin rather than the plain kart, and the chance its display name is
-- something other than its username.
BotConfig.SkinChance = 0
BotConfig.DisplayNameChance = 0.55

-- Chance a bot wears a SKIN on each ability it carries. The whole skin chain hangs off one kart
-- attribute (`Skin_<abilityId>`), so raising this gives the bot that skin's held prop, its projectile
-- art, its screen splat and its action-feed verb at once — a bot throwing SlimeThrow_Tomato splatters
-- the player's screen with tomato and reads as "splattered" in the feed, with nothing else to wire.
-- Off for the same reason kart skins are: cosmetics are what a player owns, not what the field wears.
BotConfig.AbilitySkinChance = 0

-- THE DRIVER'S LOOK. Only three rigs exist (Assets.Rigs.RocketGunners), so without this a grid is
-- the same person three times. Skin tone is rolled per bot on top of whichever rig it got, which
-- multiplies the variety for free.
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

-- Outfits rolled over the rig's authored Shirt / Pants. EMPTY BY DESIGN: these are asset ids from
-- your own catalogue, and a wrong id renders as a blank texture, not a warning. Add rows to widen
-- the field; with none, every bot wears whatever its rig shipped with.
--   { shirt = "rbxassetid://123", pants = "rbxassetid://456" }
BotConfig.Outfits = {} :: { { shirt: string?, pants: string? } }

-- WHAT A BOT IS PAID FOR NEVER DRIFTING. A player's cruising speed is not BaseTopSpeed + sustain: it
-- is that plus the drift bonus they are carrying through every corner, and a bot that never drifts
-- (deliberate -- see BotPilot) can never earn it. Left unpaid, "1:1" was a field permanently a dozen
-- studs/s down on anyone using the mechanic the game is built around.
--
-- So it is handed back as a flat top-speed term, sized off the KART'S OWN drift numbers at this tier
-- (DriftTopSpeedBonus + DriftTopSpeedBonusPerTier * tier), which means retuning drift retunes the
-- field with it. It rides in the same additive slot the chase uses and stacks under the anti-cheat
-- ceiling (KartRegistry.plausibleTopSpeed, ~317 on the default kart) with room to spare.
-- 0 = bots race the no-drift speed they used to.
BotConfig.DriftMatchTier = 3

-- ABILITY CADENCE. Floor between casts (the ability's own BaseCooldown wins when longer), the
-- opening grace after GO, and the jitter that stops a grid of bots firing on the same beat.
-- Scaled per bot by its tier's `castScale`, so the field is not on one cadence: an elite is back on
-- the button in three quarters of the time a rookie takes.
BotConfig.CastFloor = 1.8
BotConfig.CastGrace = 3.5
BotConfig.CastJitter = NumberRange.new(0, 2.5)

-- STAGGER, which is what stops the grid casting in unison. CastJitter alone could not: it is added to
-- an ability's cooldown AFTER a cast, so it only ever separated the SECOND cast onward. The first one
-- was gated on `GO + CastGrace` — the same instant for every bot on the layer — so the opening volley
-- landed together no matter what the jitter said, and a field that opens together tends to stay in
-- step for the rest of the race.
--
-- CastStagger is rolled ONCE PER BOT and rides every wait that bot takes, so it is a personality
-- rather than noise: this bot is simply an early user, that one hangs back.
BotConfig.CastStagger = NumberRange.new(0, 7)
-- ...and within one bot's own rack, slot N waits this much longer than slot N-1. Three abilities that
-- all come up together are three casts in six seconds and then a quiet minute.
BotConfig.RackStagger = 2.5
-- A targeted ability is only worth a cast with someone to aim it at. Studs -- and only a CEILING on
-- how far a bot looks: each ability is then held to its own `Range` (BotDriver's rack), because a bot
-- names its victim and force-casts, which skips the CanActivate range check a player's cast goes through.
BotConfig.TargetRange = 260

-- THE BOT RACK. A bot carries THREE abilities, one per role, the way a player does — it used to carry
-- exactly one, so a whole grid of them showed the player the same two or three abilities all race and
-- the rest of the roster may as well not have existed.
--
-- Rolled ONE PER ROLE rather than three from a bag, so every bot can both keep up and do something to
-- you. Three from a bag routinely dealt a bot three defensive abilities (a race where nothing happens)
-- or three offensive ones (no chase at all).
--
-- These are candidate lists, not a guarantee: each is intersected with the live player roster, so an
-- id that is disabled, admin-only or misspelled is DROPPED rather than trusted. A role left with
-- nothing simply doesn't fill that slot.
BotConfig.Kits = {
	-- Speed. What a bot spends to close a gap or hold a lead — the reason a chase reads as a chase.
	boost = { "NitroBoost" },
	-- Saves and mobility: an answer to something, or a way over it.
	assist = { "Shield", "Jump", "BalloonBoost" },
	-- The ones the player is meant to REMEMBER: cast at them, and visibly. This is the slot that
	-- teaches that the game has a roster, so it wants spectacle over efficiency.
	-- BlackHole is deliberately absent — see KitDeny.
	fun = { "DiscoFever", "UFO", "Magnetizer", "SlimeThrow" },
} :: { [string]: { string } }

-- Never rolled for a bot, whatever a kit says. BlackHole takes control of the kart it catches and
-- holds it: on the receiving end that is not a moment, it is a pause, and a field of bots that can
-- each do it turns a race into a series of them.
BotConfig.KitDeny = { "BlackHole" }

-- Roles filled, in order. Slot 1 is the one a spectator's row shows first.
BotConfig.KitRoles = { "boost", "assist", "fun" }

-- HOW GOOD A BOT'S KIT IS. Read off the ability's own rarity, which AbilityShopConfig already derives
-- from its price -- pricing a new ability therefore tiers it here too, and there is no second ladder
-- to drift. Same 0..1 scale as a Tier's `level`, so a rookie draws from the bottom of the roster and
-- an ace can reach all of it.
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
	-- How far above its own level a bot may still reach. Beyond this the weight falls off fast rather
	-- than to zero: the occasional surprise is what stops a tier reading as a fixed loadout.
	Reach = 0.30,
	Floor = 0.08,
}

-- PACING PROFILES, keyed by MatchModes id (`default` when a mode has no row). A profile is how hard
-- the field tries to stay level with the player — see BotGovernor. Everything is expressed as a GAP
-- IN LAPS (0.05 laps is roughly a long straight), because that is the unit standings come in.
export type Profile = {
	-- Tiers this mode may roll. Empty = all of them.
	tiers: { string },
	-- Abilities this mode's bots may carry. Empty = the whole player roster. The tutorial pins this to
	-- the three a new profile actually STARTS with, so the ability a bot uses on you is one you own
	-- and were just taught to press.
	abilities: { string },
	-- Gap error inside which a bot just races its own pace. Under this the governor does nothing at
	-- all, which is what keeps close racing feeling like racing.
	deadzone: number,
	-- Gap error at which the governor is at full strength when the bot is AHEAD (easing off).
	full: number,
	-- ...and when it is BEHIND (pressing). Separate because the two directions are not the same
	-- promise: easing off has to be gradual or it reads as braking, while a bot that has been dropped
	-- should be visibly chasing almost immediately or the race is over for the player watching it.
	fullBehind: number,
	-- How far a bot's driving may be scaled. Below 1 it eases off AND gets sloppier (see applyForm);
	-- above 1 it presses. minForm is the floor a runaway bot drops to, so it decides how badly a
	-- player can be losing and still have someone in sight.
	minForm: number,
	maxForm: number,
	-- Form units per second. The whole point is that the change is never FELT, only its result.
	slew: number,
	-- Where each bot wants to sit relative to the reference human, in laps. A TEAMMATE sitting a
	-- little ahead is a racing line to follow; an opponent sitting a little behind is pressure the
	-- player can still answer. Both are what "1:1" actually means to play against.
	allyGap: number,
	enemyGap: number,
	-- Per-bot scatter on the target, so the field doesn't ease off in one visible block.
	jitter: number,
	-- THE CHASE. Form above 1 only raises what a bot ASKS for, and a bot already flat out has nothing
	-- left to ask for — so a player half a lap up was chased by karts pinned at the same top speed as
	-- everyone else, which is no chase at all. These are the rubber-band assist (Round/Catchup's
	-- units: studs/s of top speed, and a fraction added to acceleration) granted at maxForm and
	-- scaled down to nothing at form 1. Governed bots take this INSTEAD of Catchup's own band, never
	-- as well — two bands pulling at one kart surge.
	chaseBonus: number,
	chaseAccel: number,
	-- QUALITY vs COST: fixed steps between corner solves. 1 = re-solve every tick (sharpest line).
	--
	-- There is deliberately no per-mode pose RATE. A bot enqueues its pose every stepped frame and
	-- PoseBatcher's flush decides what goes on the wire, because two rate limiters in series beat
	-- against each other and deliver a ragged stream — which is worse to watch than a slower even one.
	-- The one knob that really changes the wire rate is the batcher's own (`Kart_PoseHz`), and it moves
	-- every kart at once, as it should.
	bendEvery: number,
	-- Cap on an ability's own cooldown for THIS mode's bots, seconds. Live cooldowns are balanced for
	-- a race between players — Magnetizer's is 35s — which in a 90s tutorial means the one bot carrying
	-- it attacks about twice, and a lesson that only happens twice is not a lesson. nil = no cap.
	castCooldownCap: number?,
	-- FIXED ROSTER, in spawn order. A mode that needs to be TUNED rather than merely played pins what
	-- each bot drives and how well, so two runs are comparable — a random field means every test
	-- changes two things at once. Empty = roll everything (what a normal match wants).
	-- Identity is deliberately NOT pinned: the name and avatar still come from a real account, because
	-- those affect how the grid READS, never how it races.
	-- `abilities` pins the WHOLE rack for that bot (boost/assist/fun order); `ability` is the older
	-- one-ability form and still works, as a rack of one. Neither = roll a kit like any other bot.
	roster: { { kartId: string?, tier: string?, ability: string?, abilities: { string }? } },
	-- SUDDEN DEATH ONLY. Fields listed here replace the profile's own for as long as overtime is live
	-- (BotDriver.concede, raised by Match). nil — the default — means this mode's bots race sudden death
	-- exactly as they raced the rest of it, which is what every mode with human opponents in it wants.
	-- A mode sets this when the LESSON outranks the result; see the tutorial's band below.
	overtime: Concession?,
}

-- TWO STAGES, because "stop gaining" and "give ground" look nothing alike from the driver's seat.
-- `hold` lands the moment overtime starts and is the invisible half: a bot that merely stops pulling
-- away is a bot doing nothing at all to look at. `concede` is the visible half — actually shedding
-- pace — and is BLENDED in across startAt..fullAt (fractions of the overtime window) so it arrives on
-- the run to the line rather than at the banner. Both are overrides of the profile's own fields;
-- `concede` blends from whatever `hold` left, not from the raw profile.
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
	-- The tutorial mode. Bots here are the most tightly governed in the game: they will drop to a
	-- third of their pace to stay findable, and they get genuinely worse as they do it (see
	-- applyForm) rather than just slower, so a beginner is never quietly lapped by a car that is
	-- still cornering perfectly.
	beginners = {
		tiers = { "casual", "solid" },
		-- Unused here: the roster below pins every bot's rack outright, which is what `abilities` would
		-- otherwise be narrowing. Left empty rather than removed so a roster entry without a kit still
		-- rolls from the whole player roster like any other mode.
		abilities = {},
		-- TIGHT, because this mode's job is a race that feels 1:1 rather than a fair one. On a ~3900
		-- stud lap these are roughly: 39 studs of free racing either side, full chase by 98 studs
		-- behind, full ease-off by 197 ahead. Narrower than this and the band starts showing — a bot
		-- matching your speed stride for stride is more obvious than one that drifts a little.
		deadzone = 0.01,
		full = 0.05,
		fullBehind = 0.025,
		-- Low enough that a genuinely slow first-timer still has company on screen, but no lower: at 0.40
		-- this was 55 studs/s off a 138 base, and a field crawling at 40% of its pace does not read as
		-- "beatable", it reads as broken. The player still wins -- that is the OVERTIME band's job and
		-- the gap targets', neither of which needs the floor dragged this far down.
		minForm = 0.62,
		-- Above 1 so a bot that has been DROPPED can actually come back. It was capped at its own
		-- tier, which read as the field quietly giving up and trailing for the rest of the race —
		-- the opposite of the close race this mode exists to produce.
		-- Well above 1: a dropped bot has to out-run the player to close, not merely match them. It
		-- only ever applies while the bot is BEHIND where it should be, and the pilot still has to
		-- earn the speed through boosts -- form raises what it ASKS for, never what the kart can do.
		maxForm = 1.6,
		-- Faster than default: at 0.55/s a bot swings from flat-out to easing in about two seconds,
		-- which is quick enough to track a player who just crashed without being seen to do it.
		slew = 0.55,
		allyGap = 0.015,
		enemyGap = -0.012,
		jitter = 0.015,
		-- The full band, because this is the mode where a dropped bot must visibly come back: a player
		-- half a lap up should still see someone in the mirror. 45 studs/s over a 138 base is the same
		-- assist a human straggler gets, so it is a speed the player has felt themselves.
		chaseBonus = 45,
		chaseAccel = 0.9,
		-- The corner solve is NOT every tick — a corner does not change shape in 16ms, and the steering
		-- that uses the answer still runs every tick either way, so 1 bought a node-chain walk per bot
		-- per tick and no sharper a line than 2 does.
		bendEvery = 2,
		-- The tutorial exists to make "you were hit -> press the shield" happen OFTEN. Bots still
		-- only fire when the player's shield is actually up (TutorialService.applyWithheld), so a
		-- short cap raises the number of teachable moments, not the difficulty.
		castCooldownCap = 8,
		-- SUDDEN DEATH: the tutorial's one job is that a first-timer wins and knows WHY. A beginner who
		-- reaches overtime has already driven a whole race level with the field; losing it to a car
		-- they cannot see teaches them nothing, so from the moment the OVERTIME banner lands the whole
		-- field concedes the lap. It is the same governor doing it, so it still reads as bots easing
		-- rather than bots stopping — the one thing this must never look like.
		-- Everything the band changes is a target, never a rule: the player still has to drive the lap,
		-- and if they crash on it they lose it. Nothing else in the game concedes anything.
		overtime = {
			-- STAGE 1, at the banner. Nothing here slows a bot down — it stops them GAINING, which is a
			-- change with nothing to see. Without it the concession cannot work at all: the partner spends
			-- the first half of the window at form 1.20 driving away from the player (a positive allyGap is
			-- an instruction to get ahead), and no amount of easing off afterwards gets that back. Measured
			-- at 0.45/0.8: the partner finished the window 182 studs UP.
			hold = {
				-- Level, not behind. Behind would have to be driven to, and being driven to is the visible
				-- part; level is just a car keeping station, which is what it was already doing.
				allyGap = 0.0,
				-- No chasing, from here to the flag. Above 1 a dropped bot presses to close, and a 30s lap is
				-- plenty of time to take a conceded win back at the line. enemyGap is deliberately untouched:
				-- opponents already sit behind, and moving them at the banner would be a slowdown to watch.
				maxForm = 1.0,
			},
			-- STAGE 2, blended in over startAt..fullAt. This is the half that is actually visible, which is
			-- why it happens where a car losing time is the most ordinary sight in racing: the last drag to
			-- the flag. A player is watching the field at the start of a sudden-death lap and the line at
			-- the end of it.
			concede = {
				allyGap = -0.05, -- ~195 studs back on a 3900 stud lap: clearly beaten, still in the mirror
				enemyGap = -0.06,
				-- WIDE, and the reason this is watchable at all. `full` is the gap error at which the ease-off
				-- is at FULL strength, so leaving it at the mode's 0.05 while moving the target to -0.05 meant
				-- a bot merely LEVEL with the player was already saturated: every bot at the floor, at the same
				-- instant, in front of a player driving past them. That shipped once and read as the field
				-- freezing. Widened, the ease-off is proportional to how far ahead a bot actually is, so three
				-- bots at three slightly different gaps give up three different amounts at three different
				-- times -- what the per-bot jitter was always meant to buy and could not while all three
				-- saturated at once.
				full = 0.12,
				-- A floor, not a target: only a bot a long way clear ever reaches it. 0.6 is ~83 studs/s off a
				-- 138 base -- a car being driven slowly, which players see constantly. The 0.25 this replaced
				-- was 35 studs/s, and nothing on a race track moves at 35 studs/s except a wreck.
				minForm = 0.6,
				-- Slower than the mode's 0.55, not faster: the pace change has to arrive under the player
				-- rather than at them. A field that sheds its speed inside a second reads as a switch being
				-- thrown, which is precisely what it would be.
				slew = 0.3,
			},
			-- Fractions of the overtime window. Nothing visible happens before startAt.
			startAt = 0.45,
			fullAt = 0.8,
		},
		-- Spawn order is pad order, and TutorialConfig.BotTeamIds assigns the sides: [1] is the
		-- player's partner on T1, [2] and [3] are the opposition on T2. The partner is the slower of
		-- the three on purpose — it is a line to follow, not a rival.
		-- KARTS ARE PINNED TOO, and they must all differ -- from each other AND from the player's
		-- TutorialConfig.KartId. Left unset they fall through to BotConfig.KartId, which is a single
		-- flat kart for the whole game and happens to be the very one the tutorial forces on the
		-- player: the entire grid turned up in the player's own car. They are also deliberately the
		-- CHEAP end of the roster (200-700 Volts). A first race showing off Formula and Super Car
		-- spends the rarest things in the game before the player knows there is anything to earn --
		-- see TutorialConfig.HiddenKarts, which TutorialService enforces at boot.
		--
		-- Racks are PINNED here, not rolled, for the same reason everything else in this mode is: a
		-- tutorial being tuned has to be the same race twice. Each is boost / assist / fun, and the
		-- fun slot is what shows a first-timer the game has a roster — but it is chosen to be a
		-- MOMENT rather than a takeover, because a lesson is running underneath it. Nothing here
		-- steers, blinds or parks the player: Magnetizer is the one they are taught to answer, and
		-- SlimeThrow is a hit you drive out of.
		roster = {
			-- [1] is the player's PARTNER: quick enough to be worth following, and the governor holds
			-- it just ahead of them anyway. [2] and [3] are the opposition and are the fastest tiers —
			-- the governor's ease-off is what keeps them beatable, so their ceiling can be high.
			-- HEADS UP: BEWARE drops an 18-stud solid wall BEHIND the caster, and this bot is the
			-- PARTNER — the governor deliberately holds it just AHEAD of the player (allyGap), so its
			-- wall lands in the player's path. The wall has no ally filter; it blocks teammates too.
			-- That is a real obstacle in a first race, not a cosmetic one. Move it to a roster entry
			-- below if a beginner keeps hitting it.
			{ tier = "solid", kartId = "Kart1", -- Toy Car, 200 Volts
				abilities = { "NitroBoost", "Jump", "BEWARE" } },
			-- [2] carries the magnet. The shield lesson force-casts it anyway (forceActivate ignores
			-- what a bot "has"), but a bot that owns the ability it is told to fire is one less thing
			-- that reads as scripted.
			{ tier = "elite", kartId = "Kart3", -- Golf Kart, 700 Volts
				abilities = { "NitroBoost", "Shield", "Magnetizer" } },
			{ tier = "ace", kartId = "Kart7", -- Truck, 400 Volts
				abilities = { "NitroBoost", "BalloonBoost", "SlimeThrow" } },
		},
	},
	-- Everything else. The band is ASYMMETRIC: the ease-off is barely a leash at all, and the chase is
	-- the half that does the work. Difficulty is still chosen BEFORE the lights (BotConfig.Skill picks
	-- the tiers you race); what the band owes the player is somebody to race, and the old numbers did
	-- not pay it -- the chase did nothing until the player was ~390 studs clear and only reached full
	-- strength at ~780, by which point the field was gone from the screen and the abilities had nobody
	-- to be used on.
	--   deadzone   ~23 studs of a 3900 stud lap where the governor does nothing whatsoever
	--   minForm    0.75 by ~234 studs clear: a runaway bot is reelable rather than gone
	--   maxForm    1.95 and full chase by ~70 studs behind: the chase engages while the bot is still
	--              in the mirror, not once it is a dot
	--   enemyGap   an opponent's station is ~20 studs BEHIND you, not level with you
	default = {
		tiers = {},
		abilities = {},
		-- STILL ASYMMETRIC -- pressing engages sooner and harder than easing, because a dropped bot has
		-- to be visibly chasing -- but BOTH sides now do work. A leash on the ahead side only is a field
		-- that vanishes over the horizon the moment the player fluffs one corner, and no amount of
		-- chasing from behind fixes a race whose leader is off the screen.
		-- All in LAPS, so every number here is that fraction of whatever lap the map is (~3900 studs on
		-- Desert, ~6600 on Underwater). The figures in comments are the Desert ones.
		--
		-- ~23 studs of genuinely free racing either side. Anything narrower and the band starts SHOWING:
		-- a car matching you stride for stride is more obvious than one that drifts a little.
		deadzone = 0.004,
		-- Full ease-off by ~234 studs clear, down from ~1750. That number was the whole problem: a bot
		-- was never more than a few percent off its own pace no matter how far up the road it got, so a
		-- leader simply left. Now a bot that pulls out a straight's worth of daylight is being reeled.
		full = 0.05,
		-- The BEHIND side is tighter still. A dropped bot closing back up is a race, and it costs the
		-- player nothing they had already won -- so it starts closing about a straight back, not half
		-- a lap back.
		fullBehind = 0.014,
		-- A quarter off a runaway leader's pace, and BotPilot.applyForm spends it across corner
		-- speed, line and mistakes rather than top speed alone -- a bot that only lost speed on the
		-- straight and then nailed the apex reads as scripted. It is a leash, not a handover: the
		-- player still has to catch a car that is driving, and BotSkill still picks how fast that car
		-- is. The tutorial runs 0.62 and does not read as broken, so this has room either way.
		minForm = 0.80,
		maxForm = 1.95,
		-- Full swing in ~1.2s. Faster than this and the band is a surge you can watch.
		slew = 0.45,
		allyGap = 0,
		-- Opponents sit ~20 studs BEHIND rather than exactly level. Level means the pack drifts either
		-- side of you at random; just behind means the mirror is never empty, which is the thing that
		-- actually reads as a close race. It is a target, not a rule -- they still come past.
		enemyGap = -0.004,
		-- Halved. This is each bot's own fixed scatter around its station, and at 0.03 it was +/-117
		-- studs: three bots "holding station" spread over a quarter of a straight, which is most of why
		-- the field never felt near. Kept non-zero so they don't ease off as one visible block.
		jitter = 0.012,
		-- Sized against what a PLAYER actually runs, which is the thing this used to miss: a bot never
		-- drifts, so its honest ceiling is BaseTopSpeed while a drifting player sits 12-24 above it and
		-- a boosting one far higher. At 38 a full chase did not even cover the drift bonus, so a bot
		-- "pressing" still lost ground every lap.
		chaseBonus = 90,
		chaseAccel = 1.3,
		bendEvery = 4,
		-- A CAP ON THEIR COOLDOWNS, which normal modes used to leave off entirely. Live cooldowns are
		-- balanced for a player who chooses their moment; a bot on a 35s Magnetizer uses it twice in a
		-- race, and a field you never feel is a field you are not racing. 16s is still slower than the
		-- floor between any two of a bot's own casts, so a rack is spent across a lap rather than
		-- dumped -- and each tier's castScale moves it again (an elite lands on ~11.5s, a rookie ~19).
		castCooldownCap = 16,
		roster = {},
	},
} :: { [string]: Profile }

-- READING THE PLAYER MID-RACE. The tier roll happens before the lights and cannot be revisited, so a
-- player who turns out to be far better than their rating meets a field they walk away from for the
-- whole race. This watches the one thing that says so without asking anything of the player: how fast
-- the best human is PULLING AWAY from the best bot. Sustained daylight = they are good, and the chase
-- side of the band is lifted toward the numbers below.
--
-- ONLY the chase side. A player who is losing must never meet a harder field -- the goal is somebody
-- to race, not a field that cannot be beaten -- so nothing here touches minForm or the ease-off, and
-- all of it decays again the moment the gap stops growing.
BotConfig.Pressure = {
	Enabled = true,
	-- Laps per second of gap the human has to be GAINING before the field reads it as pace. A lap is
	-- ~3900 studs and a kart tops out at 138 studs/s, so 0.003 laps/s is ~12 studs/s of real advantage:
	-- daylight opening, not a good corner exit.
	GainPerSec = 0.003,
	-- Seconds of sustained gain to reach full pressure, and seconds without it to fall back to none.
	-- Falls slower than it rises: a player who is quick is still quick through the one corner they
	-- fluffed, and a field that relaxed there would be re-earning the chase every lap.
	RiseSeconds = 3.5,
	FallSeconds = 14,
	-- What full pressure turns the chase into. Read against the profile's own numbers, which is what a
	-- rated field already races at -- these are the ceiling, not the norm.
	MaxForm = 2.1,
	FullBehind = 0.018,
	-- Held under what the anti-cheat calls a plausible instant (KartRegistry.plausibleTopSpeed ~276
	-- on the default kart): the chase is added to a ceiling that already carries the sustain boost,
	-- and a bot past that number has its own lap progress refused by the teleport test.
	ChaseBonus = 105,
	ChaseAccel = 1.5,
}

-- ADAPTIVE DIFFICULTY. One 0..1 rating per player, kept on the profile and moved by where they
-- finish (Round/Bots/BotSkill owns the maths). It picks WHO IS ON THE GRID -- the tier roll above is
-- drawn around it -- and deliberately nothing else: a bot chosen to fit the player drives its own
-- honest tier all race, which is the difference between a field that suits you and a field that is
-- reacting to you. The in-race band (Profiles below) stays gentle precisely because this exists.
BotConfig.Skill = {
	-- Where a profile with no history starts. Middle, not low-middle: at 0.40 a first grid drew mostly
	-- `casual`, and one race is enough for a player to decide the field is scenery.
	Default = 0.52,
	-- How much one race moves the rating, as a fraction of the gap to that race's result. Roughly three
	-- races to cross half the scale, so a single bad start is not a demotion.
	Learn = 0.30,
	-- Width of the draw around the rating, in the same units as Tier.level. Wide enough that a grid is
	-- never three copies of one tier; narrow enough that an `ace` does not turn up for a beginner.
	Spread = 0.28,
	-- Weight a tier keeps however far it sits from the rating. The reason a good player still meets the
	-- occasional slower kart: a field where everyone is your speed has no shape to it.
	Floor = 0.15,
	Min = 0.05,
	Max = 1.0,
	-- A WIN STREAK says what a single win cannot: this field has been beatable several times running.
	-- It accelerates the climb rather than adding to the result, because a win already scores 1.0 and
	-- there is nothing above it -- what a streak changes is how FAST the grid catches up. Losing is
	-- unaffected and always falls at the base Learn, so a hot run tightens the field quickly and one
	-- bad race never undoes more than it should.
	StreakFrom = 1, -- wins in a row before the rating starts climbing faster
	StreakLearn = 0.26, -- added to Learn per win past StreakFrom
	LearnMax = 0.80, -- ceiling: even a long streak takes a couple of races to reach `elite`
	-- ...and the same streak read a SECOND time, as a direct lift on the field this race is drawn for.
	-- The rating above is a running average and slow on purpose; a player four wins deep does not want
	-- to wait for an average to agree with them. This is capped, and it evaporates the moment the streak
	-- breaks -- nothing about it is ever written down.
	StreakBumpFrom = 2,
	StreakBump = 0.07,
	StreakBumpMax = 0.28,
	-- SPICE. Now and then a grid is drawn hotter than the rating asks, so "how hard is this one" is a
	-- question the player still has at the lights. Only ever upward: a randomly EASY race is a race
	-- nobody remembers.
	SpikeChance = 0.22,
	SpikeBoost = NumberRange.new(0.12, 0.34),
}

function BotConfig.profileFor(modeId: string?): Profile
	local row = if modeId then BotConfig.Profiles[modeId] else nil
	return row or BotConfig.Profiles.default
end

-- LANES. Every bot solves the same racing line from the same nodes, so without this the whole field
-- converges onto one ribbon a couple of studs wide: they run nose-to-tail through each other, and a
-- tier's `lineOffset` cannot fix it because it is rolled independently per bot around the SAME centre
-- -- three bots wandering randomly are on top of each other about as often as not.
--
-- A bot instead owns a lane for the race, laid out as a ladder either side of centre in spawn order,
-- and its wander rides on top of that. That alone is what makes a grid read as a field.
--
-- Avoid* is the second half: a lane is a plan, and two bots at different speeds still meet. A bot
-- that finds someone in the box ahead of it slides its aim point sideways to go around, which is what
-- a driver does and what a shove (BotContact) is not.
BotConfig.Lanes = {
	-- Studs between neighbouring lanes, and how far from centre a lane plus its wander may end up.
	-- Max has to stay inside the narrowest road on the roster or a bot lanes itself into the scenery.
	Step = 5.0,
	Max = 11.0,
	-- What is left of a tier's own lineOffset once it has a lane. The wander is now texture on top of
	-- a real position rather than the only thing separating two karts, so it wants to be small.
	Wander = 0.45,
	-- The box a bot looks in: this far ahead, this far back, this far to either side.
	AvoidLead = 22,
	AvoidBack = 5,
	AvoidWidth = 7.5,
	-- Studs of lateral aim shift one neighbour at zero range is worth, and the ceiling on the total.
	AvoidPush = 6.0,
	AvoidMax = 12.0,
	-- Studs/s the avoidance term is allowed to move. Snapping it reads as a twitch, which is the one
	-- thing an evasive move must not look like.
	AvoidSlew = 22,
}

-- WHAT A BOT IS PUSHED BY. This is only ever about the BOT's side of a contact — the player's own
-- client resolves its bumps against bot karts either way (RemoteContactProvider), so a player always
-- feels the hit whatever this says.
--   "off"     bots are pushed by nobody. They still shove YOU; you just drive through them. Also the
--             cheapest, since the whole per-tick contact capture is skipped.
--   "players" bots are pushed by humans, but never by each other — no AI pile-ups on lap one.
--   "bots"    bots are pushed by EACH OTHER, never by a player. Two bots are simulated by the same
--             server on the same tick, so the instant-mismatch below does not apply to that half.
--   "all"     everything pushes everything.
-- Was "bots" -- a player could never push a bot -- because the old contact model landed as a one-shot
-- IMPULSE, and the two sides resolving it against different instants (yours on a predicted kart,
-- theirs on your last pose) kept that error for good. Soft contact closes a FRACTION of the closing
-- speed per tick instead (Tuning.KartPushRate), so a tick read late is corrected by the next one and
-- the split no longer compounds. Hence "all": a shove now works against a bot and a training dummy.
BotConfig.BotContact = "all" :: "off" | "players" | "bots" | "all"

local function skillWeight(tier: Tier, skill: number?): number
	if not skill then
		return 1
	end
	local d = (tier.level - skill) / math.max(BotConfig.Skill.Spread, 1e-3)
	return math.max(math.exp(-d * d), BotConfig.Skill.Floor)
end

-- `pool` restricts which tiers a mode may roll (an empty or nil pool means all of them). `skill` is
-- the 0..1 rating of the humans this grid is being built for (BotSkill): the table's own weights are
-- multiplied by how close each tier sits to it, so a field is drawn AROUND the player rather than off
-- a fixed curve. nil = the old flat roll, which is what a bot-only sim and the pinned rosters want.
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
