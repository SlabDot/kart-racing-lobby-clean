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
	-- Fraction of BaseTopSpeed this bot asks for on a straight.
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
}

local BotConfig = {}

BotConfig.Tiers = {
	{
		id = "rookie", weight = 2,
		pace = 0.74, corner = 0.72, steerGain = 1.8, reaction = 0.30,
		lineOffset = 9, mistakeRate = 0.10,
		launchDelay = NumberRange.new(0.25, 0.7),
	},
	{
		id = "casual", weight = 3,
		pace = 0.86, corner = 0.84, steerGain = 2.2, reaction = 0.22,
		lineOffset = 6, mistakeRate = 0.05,
		launchDelay = NumberRange.new(0.12, 0.4),
	},
	{
		id = "solid", weight = 3,
		pace = 0.95, corner = 0.93, steerGain = 2.6, reaction = 0.15,
		lineOffset = 4, mistakeRate = 0.025,
		launchDelay = NumberRange.new(0.06, 0.22),
	},
	{
		id = "ace", weight = 2,
		pace = 1.0, corner = 1.0, steerGain = 3.0, reaction = 0.10,
		lineOffset = 2.5, mistakeRate = 0.01,
		launchDelay = NumberRange.new(0.03, 0.12),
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
BotConfig.UseRandomAccounts = true
-- Seat that account's REAL avatar as the driver, built the way the Wingman ability builds its friend
-- gunner. Off = the authored Assets.Rigs template, repainted with the account's skin tone. Each build
-- is a web fetch plus a rig assembly, done in the background pool — but a full avatar also replicates
-- more parts per kart than the authored rig does, so this is the knob to turn off if a packed grid
-- ever costs too much.
BotConfig.UseRealAvatars = true
BotConfig.IdentityPoolSize = 12
-- Sampled ids per refill pass. Most miss (a free id, a deleted account); this bounds the web calls a
-- refill can make, not how many it needs to succeed.
BotConfig.IdentityRandomTries = 24
BotConfig.IdentityFetchGap = 0.15 -- seconds between id lookups, so a refill can't trip the throttle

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

-- Chance a bot wears a kart skin rather than the plain kart, and the chance its display name is
-- something other than its username.
BotConfig.SkinChance = 0.45
BotConfig.DisplayNameChance = 0.55

-- Chance a bot wears a SKIN on each ability it carries. The whole skin chain hangs off one kart
-- attribute (`Skin_<abilityId>`), so stamping it gives the bot that skin's held prop, its projectile
-- art, its screen splat and its action-feed verb at once — a bot throwing SlimeThrow_Tomato splatters
-- the player's screen with tomato and reads as "splattered" in the feed, with nothing else to wire.
--
-- Bots rolled kart skins from the start but never ability ones, so every skinned ability in the game
-- was invisible unless a player owned it. Admin-only skins are excluded at roll time.
BotConfig.AbilitySkinChance = 0.5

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

-- ABILITY CADENCE. Floor between casts (the ability's own BaseCooldown wins when longer), the
-- opening grace after GO, and the jitter that stops a grid of bots firing on the same beat.
BotConfig.CastFloor = 3.0
BotConfig.CastGrace = 8
BotConfig.CastJitter = NumberRange.new(0, 4)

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
BotConfig.RackStagger = 3.5
-- A targeted ability is only worth a cast with someone to aim it at. Studs.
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
	fun = { "DiscoFever", "UFO", "Magnetizer", "SlimeThrow", "FrostBlast", "SmokeScreen", "Shockwave" },
} :: { [string]: { string } }

-- Never rolled for a bot, whatever a kit says. BlackHole takes control of the kart it catches and
-- holds it: on the receiving end that is not a moment, it is a pause, and a field of bots that can
-- each do it turns a race into a series of them.
BotConfig.KitDeny = { "BlackHole" }

-- Roles filled, in order. Slot 1 is the one a spectator's row shows first.
BotConfig.KitRoles = { "boost", "assist", "fun" }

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
	-- FIXED ROSTER, in spawn order. A mode that needs to be TUNED rather than merely played pins what
	-- each bot drives and how well, so two runs are comparable — a random field means every test
	-- changes two things at once. Empty = roll everything (what a normal match wants).
	-- Identity is deliberately NOT pinned: the name and avatar still come from a real account, because
	-- those affect how the grid READS, never how it races.
	-- `abilities` pins the WHOLE rack for that bot (boost/assist/fun order); `ability` is the older
	-- one-ability form and still works, as a rack of one. Neither = roll a kit like any other bot.
	roster: { { kartId: string?, tier: string?, ability: string?, abilities: { string }? } },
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
		-- Low enough that a genuinely slow first-timer still has company on screen.
		minForm = 0.40,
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
		-- Spawn order is pad order, and TutorialConfig.BotTeamIds assigns the sides: [1] is the
		-- player's partner on T1, [2] and [3] are the opposition on T2. The partner is the slower of
		-- the three on purpose — it is a line to follow, not a rival.
		-- Racks are PINNED here, not rolled, for the same reason everything else in this mode is: a
		-- tutorial being tuned has to be the same race twice. Each is boost / assist / fun, and the
		-- fun slot is what shows a first-timer the game has a roster — but it is chosen to be a
		-- MOMENT rather than a takeover, because a lesson is running underneath it. Nothing here
		-- steers, blinds or parks the player: Magnetizer is the one they are taught to answer,
		-- SlimeThrow and Shockwave are hits you drive out of.
		roster = {
			-- [1] is the player's PARTNER: quick enough to be worth following, and the governor holds
			-- it just ahead of them anyway. [2] and [3] are the opposition and are the fastest tiers —
			-- the governor's ease-off is what keeps them beatable, so their ceiling can be high.
			-- HEADS UP: BEWARE drops an 18-stud solid wall BEHIND the caster, and this bot is the
			-- PARTNER — the governor deliberately holds it just AHEAD of the player (allyGap), so its
			-- wall lands in the player's path. The wall has no ally filter; it blocks teammates too.
			-- That is a real obstacle in a first race, not a cosmetic one. Move it to a roster entry
			-- below (or back to Shockwave) if a beginner keeps hitting it.
			{ kartId = "Kart4", tier = "solid",
				abilities = { "NitroBoost", "Jump", "BEWARE" } },
			-- [2] carries the magnet. The shield lesson force-casts it anyway (forceActivate ignores
			-- what a bot "has"), but a bot that owns the ability it is told to fire is one less thing
			-- that reads as scripted.
			{ kartId = "Kart2", tier = "ace",
				abilities = { "NitroBoost", "Shield", "Magnetizer" } },
			{ kartId = "Kart7", tier = "solid",
				abilities = { "NitroBoost", "BalloonBoost", "SlimeThrow" } },
		},
	},
	-- Everything else: a much looser leash. The band exists so a race stays a race, not so the result
	-- is decided for anyone.
	default = {
		tiers = {},
		abilities = {},
		deadzone = 0.05,
		full = 0.22,
		fullBehind = 0.12,
		minForm = 0.7,
		maxForm = 1.2,
		slew = 0.25,
		allyGap = 0,
		enemyGap = 0,
		jitter = 0.03,
		chaseBonus = 30,
		chaseAccel = 0.6,
		bendEvery = 4,
		roster = {},
	},
} :: { [string]: Profile }

function BotConfig.profileFor(modeId: string?): Profile
	local row = if modeId then BotConfig.Profiles[modeId] else nil
	return row or BotConfig.Profiles.default
end

-- WHAT A BOT IS PUSHED BY. This is only ever about the BOT's side of a contact — the player's own
-- client resolves its bumps against bot karts either way (RemoteContactProvider), so a player always
-- feels the hit whatever this says.
--   "off"     bots are pushed by nobody. They still shove YOU; you just drive through them. Also the
--             cheapest, since the whole per-tick contact capture is skipped.
--   "players" bots are pushed by humans, but never by each other — no AI pile-ups on lap one.
--   "all"     everything pushes everything.
-- Currently "off": two-sided bot contact resolves each half against a different instant (yours on a
-- predicted kart, theirs on your last pose) and the result read worse than no contact at all.
BotConfig.BotContact = "off" :: "off" | "players" | "all"

function BotConfig.rollTier(pool: { string }?): Tier
	-- `pool` restricts which tiers a mode may roll (an empty or nil pool means all of them). A mode
	-- that wants a narrow field says so once in its profile rather than reweighting the table.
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
		total += t.weight
	end
	local roll = math.random() * total
	for _, t in allowed do
		roll -= t.weight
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
