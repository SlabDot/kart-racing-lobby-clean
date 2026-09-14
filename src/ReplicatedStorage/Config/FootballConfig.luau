--!strict
--@title: FootballConfig
--[[@description:
	The football stadium (Workspace.FootBallMap). Flip Enabled to false to switch /football off.
	Everything else here is either tuning or the naming contract with the place file — the pitch is
	world content, so it is found by name, not synced. The markers live under FootBallMap/Gameplay.

	A team DEFENDS its own goal and scores in the other one. Spawn pads live in Spawns/<anything>;
	each folder is matched to the team whose net it sits nearest, so renaming them can't break it.
]]

local FootballConfig = {}

FootballConfig.Enabled = false

FootballConfig.RootName = "FootBallMap"
-- NOT "BallsToBounce": that prefix is what BounceBallService claims, and this ball is server-owned
-- instead (see FootballBall). Renaming it is what keeps the two systems off each other.
FootballConfig.BallName = "FootballBall"
FootballConfig.SpawnsFolderName = "Spawns"
-- A FOLDER of flat screen parts gets the board repeated on each; a lone part gets it once. The
-- stadium's jumbotron is a cylinder, and a SurfaceGui cannot curve around one.
FootballConfig.ScoreboardName = "Jumbotron"

FootballConfig.Teams = table.freeze({
	table.freeze({ name = "TEAM 1", goal = "Gol1", color = Color3.fromRGB(70, 145, 255) }),
	table.freeze({ name = "TEAM 2", goal = "Gol2", color = Color3.fromRGB(255, 85, 85) }),
})

FootballConfig.ScoreToWin = 5
FootballConfig.KickoffFreeze = 2.5 -- ball held on the centre spot after a goal
FootballConfig.WinIntermission = 8 -- celebration before the score wipes and a new match kicks off

-- Slot 1 is the mode's rule, not a preference: everyone gets Jump so aerials are always available,
-- and the other two slots are the only thing a player picks (AbilitySwitchPanel skips this one, and
-- AbilityService refuses equips into it while a player is on the pitch).
FootballConfig.LockedSlot = 1
FootballConfig.LockedAbility = "Jump"

FootballConfig.SlotClear = 11 -- studs from a parked kart before a pad counts as free
FootballConfig.RowSpacing = 16 -- extra rows fan out BEHIND the pads, toward the team's own goal

-- How the ball answers a kart. Applied SERVER-side against the kart's real box (FootballBall), so
-- these are exact contacts, not proximity. Tune the FEEL here:
--   transfer       fraction of the kart's closing speed the ball leaves with
--   base           floor on the kick, so a slow nudge still moves it
--   up/maxUp       EXTRA loft on top of the natural arc (the ball is taller than a kart, so a
--                  head-on contact normal already points slightly upward and lofts it by itself)
--   spike          contact from ABOVE drives it DOWN by this fraction instead of lofting it
--   contactMargin  studs before touching at which the kick already applies (hides latency)
FootballConfig.Kick = table.freeze({
	contactMargin = 1.5,
	transfer = 1.3,
	base = 26,
	maxSpeed = 230,
	up = 0.06,
	maxUp = 58,
	hitBoost = 24,
	maxSpin = 30,
	spike = 0.45,
})

FootballConfig.Ball = table.freeze({
	-- Heavier and deader than the training beach ball (BounceBallService's own numbers), so it settles
	-- and can be dribbled instead of pinging off every wall: density, friction, elasticity,
	-- frictionWeight, elasticityWeight.
	Physics = PhysicalProperties.new(0.7, 0.5, 0.3, 1, 2),
	-- Speed at which the ball goes molten (neon + hot trail). Roughly a hard kick from a boosting kart.
	FireSpeed = 145,
	CoolSpeed = 95, -- hysteresis, so it doesn't flicker at the threshold
	FireColor = Color3.fromRGB(255, 140, 40),
	-- Speed JUMP in one step that counts as a kick, which is when we credit whoever owns the ball.
	TouchDelta = 14,
	TrailLifetime = 0.45,
})

-- Ball speed as it crosses the line, above which a goal is a screamer.
FootballConfig.ScreamerSpeed = 155

-- Announcer lines. Picked at random, so add as many as you like.
FootballConfig.Lines = table.freeze({
	normal = table.freeze({ "GOAL!", "BACK OF THE NET!", "IT'S IN!", "GET IN!" }),
	screamer = table.freeze({ "SCREAMER!", "TOP BINS!", "ABSOLUTE ROCKET!", "UNSTOPPABLE!" }),
	tapin = table.freeze({ "SCRAPPY ONE!", "TAP-IN!", "IT TRICKLED IN!" }),
	ownGoal = table.freeze({ "OWN GOAL!", "WRONG NET, PAL!", "OOOF. OWN GOAL." }),
	hatTrick = table.freeze({ "HAT-TRICK!", "THREE FOR ONE PLAYER!" }),
})

return table.freeze(FootballConfig)
