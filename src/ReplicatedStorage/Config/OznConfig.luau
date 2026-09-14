--!strict
--@title: OznConfig
--[[@description:
	The OZN invasion: saucers hunting the field and bombing the road ahead of it. Shared because the
	server schedules every drop and the clients draw it off the same numbers -- an impact point and the
	synced-clock instant it lands, which is the whole wire.

	ON for hard maps and nowhere else: this is part of what the red tile means. /ozn off stands it down
	for a server, /ozn anymap lifts the hard gate for testing.
]]

local OznConfig = {}

OznConfig.Remote = "OznInvasion" -- server -> viewers of a layer; fired bare by a client as a hello
-- Workspace switch, so a client reads the invasion with no handshake (VoltDropConfig.Event's channel).
-- Unset falls through to Enabled below; set wins, which is what /ozn writes.
OznConfig.Attr = "OznInvasion"
-- ON, and paired with HardOnly below that means: every hard race, nothing else. The raid is part of
-- what the red tile is now, not an admin toy -- /ozn off still stands it down for a server.
OznConfig.Enabled = true
-- Hard maps only. The invasion is the difficulty saying something, and a casual normal race is the
-- one place in the game that promises nothing is out to get you. `/ozn anymap` lifts it for a session
-- (this attribute), which is how you watch a raid on whatever map is already loaded.
OznConfig.HardOnly = true
OznConfig.AnyMapAttr = "OznAnyMap"

-- THE TELEGRAPH IS THE GAME. A bomb is announced on the road this long before it lands, as a ring
-- that closes on the impact point -- under about a second there is nothing to dodge and it reads as
-- the sky picking on you, over two the field simply drives around a marker.
OznConfig.FallSeconds = 1.7
-- Fraction of the fall at which the marker COMMITS: the ring snaps from the ship's purple to red and
-- stops shrinking. Everything before it is "something is coming", everything after is "move".
OznConfig.CommitAt = 0.72
-- NOTHING FOR THE FIRST HALF-MINUTE. Not the ships, not a bomb: a hard race has to be a race before it
-- is an event, and a raid already overhead on the grid is scenery by the first corner. This delays the
-- whole session (see start), not just the bombing.
OznConfig.OpenDelay = 0 -- RaceEventConfig.Plan owns when this takes its turn
-- ...and a beat more after it opens before the first bomb, so the ships are seen arriving first.
OznConfig.FirstDropDelay = 6
-- How often a ship that HAS somebody bombs them. A ship with nobody locked never bombs at all.
-- THE RAID HAS A SHAPE, and these are its two ends. The director walks an intensity from 0 to 1 and
-- back (RaceEventDirector), and everything about how hard it is bombing is read between these: at the
-- bottom it is a ship or two lobbing the occasional one, at the top the sky is falling. A flat rate is
-- what it had before, and a flat rate has no peak -- it is a texture you drive through hoping, and
-- nothing about it is ever the loudest moment of the race.
OznConfig.DropInterval = NumberRange.new(4.5, 7.0) -- easing in, and easing out
OznConfig.DropIntervalPeak = NumberRange.new(1.6, 2.6) -- ...and everything it has
OznConfig.MaxLiveLow = 3
OznConfig.MaxLive = 8
OznConfig.SalvoChanceLow = 0.1 -- bombs in the air at once, whatever the interval asks for
-- A kart the raid just caught is left alone for this long. Nothing in a kart game is worse than being
-- bombed while still tumbling from the last one: the second hit is not difficulty, it is a player who
-- has stopped driving. It also stops bombs being spent on somebody who cannot dodge them.
OznConfig.HitGrace = 2.5

-- A SALVO walks a line of bombs down the road instead of dropping one: three rings marching at you is
-- a thing you read and steer around, where three unrelated rings is noise. Gap is studs of road
-- between them and the seconds between their impacts, so the line arrives like a run.
OznConfig.SalvoChance = 0.4 -- at the peak; SalvoChanceLow at the bottom
OznConfig.SalvoCount = 3
OznConfig.SalvoGapStuds = 26
OznConfig.SalvoGapSeconds = 0.22

-- WHERE ONE LANDS. Ahead of a racer by the road they will cover WHILE IT FALLS, with a bias so it
-- lands a shade in FRONT of that: holding your line drives you into it and the dodge is a lift, a
-- swerve or a boost. Aim short and a fast kart is never in danger, which is most of what makes a
-- hazard read as set dressing. Clamped at both ends: a stopped kart still gets one ahead of it, and a
-- kart on a nitro is not bombed half a lap away.
OznConfig.LeadSeconds = 1.7 -- read: FallSeconds. Kept separate so the aim can be pulled short.
OznConfig.LeadBias = 1.12
OznConfig.LeadMin = 40
OznConfig.LeadMax = 360
-- Scatter, measured from the TARGET'S OWN LINE rather than the road centre -- a bomb thrown at the
-- middle of the road misses whoever is hugging the inside, which is everyone who is any good.
OznConfig.Spread = 14
-- Ceiling on how far off the racing line the aim will follow a kart. A rescued, flung or scenery-bound
-- kart reads as a huge lateral offset, and without this the ship bombs where it went off rather than
-- the road it is coming back to.
OznConfig.MaxLateral = 55
-- A beat between a ship locking on and its first bomb: long enough to see it turn and come, short
-- enough that it is a threat rather than an escort.
OznConfig.LockDelay = 0.7

-- ABDUCTION. The thing a flying saucer is FOR, and the raid shipped without it: a ship that has caught
-- you and is close enough overhead drops its beam on the kart instead of a bomb, picks it up, holds it,
-- and lets go. Effects.levitate is the UFO ability's own tractor lift, so the kart behaves exactly as
-- it does when a player casts it.
--
-- It has to be EARNED and it has to be RARE. The ship must actually be over you, it cannot do it again
-- for a while, and neither can you be taken again: this is the raid's showpiece, and a showpiece that
-- happens every ten seconds is a mechanic people learn to hate.
OznConfig.GrabRange = 95 -- studs, flat, from ship to kart
OznConfig.GrabWindUp = 0.8 -- the beam is on you this long first, which is the only warning there is
OznConfig.GrabLift = 40
OznConfig.GrabSeconds = 2.5 -- ...and then it drops you, which is most of the cost
OznConfig.GrabCooldown = 18 -- per ship
OznConfig.GrabVictimCooldown = 30 -- per kart, because being repeatedly picked up is not driving
OznConfig.GrabLine = "ABDUCTED"
OznConfig.GrabBlurb = "It has you."
OznConfig.GrabColor = Color3.fromRGB(150, 255, 190)
OznConfig.GrabBeamWidth = 14

-- The blast. Deliberately SMALLER than the explosive barrel's: a raid is many little bombs, not one
-- big one, and a 34-stud circle on a 60-stud road is a hit you were not offered a way out of. Small
-- enough to thread, often enough that threading is the whole drive.
OznConfig.BlastRadius = 20
OznConfig.FlingOut = 40
OznConfig.FlingUp = 46
OznConfig.TumbleRate = math.rad(540)
OznConfig.TumbleSeconds = 0.85
OznConfig.StunSeconds = 0.35

-- THE FLEET HUNTS. A saucer shadows one kart at a time, hanging ahead of it, and re-picks on a timer;
-- the ship that drops a bomb slides over the impact point while it falls, so what is above you and
-- what lands in front of you are visibly the same thing. Height is low enough to fill the mirror.
OznConfig.Saucers = 4
OznConfig.SaucerHeight = 130
OznConfig.SaucerScale = 1.6
-- THE SHIPS ARE IN THE MAP, not on your bonnet. They patrol the lap at their own pace, and a kart that
-- comes near one gets LOCKED: that ship turns and chases, and it is the only thing that bombs you.
-- Get far enough away for long enough and it loses you -- which is the whole game the raid is asking
-- you to play, and it is why patrol pace is well under a racing kart's.
OznConfig.PatrolSpeed = 76
OznConfig.ChaseSpeed = 132 -- under a boosted kart, near a cruising one: you outrun it by driving well
OznConfig.AggroRadius = 240
OznConfig.EscapeRadius = 340
OznConfig.EscapeSeconds = 2.2 -- ...held outside that for this long, and it gives up
OznConfig.LockCooldown = 7 -- and it will not re-take the same kart for this long
OznConfig.HeightJitter = 30 -- studs either way, so four ships are not one flat ceiling
OznConfig.LateralWander = 40 -- studs off the racing line a patrolling ship drifts
OznConfig.WanderSeconds = 11

-- The fleet is SERVER-OWNED, because where a ship is decides who it bombs; the clients are sent its
-- position a few times a second and smooth between. Cheap: four ships is a handful of numbers.
OznConfig.ShipTickHz = 15
OznConfig.ShipSendHz = 7
OznConfig.ShipLerpTau = 0.12
OznConfig.RetargetSeconds = NumberRange.new(4, 9)
OznConfig.SpinSeconds = 6
-- Stop drawing a saucer past this; a bomb is always drawn, since one landing off-screen is the one
-- about to matter.
OznConfig.SaucerRange = 2600
-- ...and past this a bomb is its ring and its beam only: the crate is a detail nobody can read at
-- that range, and a raid has a dozen of them in the air.
OznConfig.CrateRange = 700

-- The tractor beam: the purple column the ship holds on the spot it is about to hit. This is what
-- makes a drop legible from inside the kart -- the ring is on the road, and at racing speed nobody is
-- looking at the road.
OznConfig.BeamColor = Color3.fromRGB(196, 120, 255)
OznConfig.BeamWidth = 6
OznConfig.BeamWidthGrow = 2.2 -- multiple of the width it swells to at the impact
OznConfig.BeamTransparency = 0.55
OznConfig.MarkColor = Color3.fromRGB(180, 90, 255) -- the ring while the ship is still aiming
OznConfig.CommitColor = Color3.fromRGB(255, 60, 45) -- ...and once it is committed
-- WHAT IT SAYS WHEN IT OPENS, and the one line a driver gets when a ship takes them. Kept to the
-- notification rules: no id, no em dash, and short enough to read at racing speed (docs/notifications).
OznConfig.Title = "OZN INVASION"
OznConfig.Blurb = "They are dropping bombs. Keep moving."
OznConfig.LockedLine = "LOCKED ON"
OznConfig.LockedBlurb = "One has you. Lose it."
OznConfig.ClearLine = "CLEAR"
OznConfig.ClearBlurb = "You lost it."
OznConfig.BannerSeconds = 4
OznConfig.LockSeconds = 2.5

OznConfig.LightRange = 60
OznConfig.MaxLights = 3 -- Roblox draws few of these; the nearest bombs get them

-- THE COLOUR IS THE STATE, and there are only three: BLUE a ship is hovering here, PURPLE it has
-- committed a bomb and is aiming, RED it lands now. Nothing else in the raid is coloured.
OznConfig.SpotColor = Color3.fromRGB(80, 170, 255) -- patrolling: it has not seen anyone
OznConfig.LockColor = Color3.fromRGB(180, 90, 255) -- it has someone
OznConfig.YouColor = Color3.fromRGB(255, 60, 45) -- ...and that someone is you: outrun it

-- THE HOVER SPOT: the pool of light a ship holds on the road under it whenever it is not dropping.
-- Without one a saucer is a thing in the sky you never look at; with one you can see where every ship
-- on the map is standing without taking your eyes off the road, and a spot sliding onto you is the
-- warning that a drop is coming. Wide and faint, so it never reads as a bomb marker (those are tight
-- and bright), and re-probed a few times a second rather than per frame.
OznConfig.SpotWidth = 46
OznConfig.SpotTransparency = 0.82
OznConfig.SpotBeamWidth = 16
OznConfig.SpotBeamTransparency = 0.9
OznConfig.SpotProbeHz = 6
OznConfig.SpotRange = 900 -- past this the spot is not drawn; the ship still is

-- THE BOMB ITSELF. It falls spinning with a fire trail and a lit fuse, glows as it commits, and leaves
-- a scorch on the road that fades. The flash is one bright light for a moment -- a boom that only
-- happens in particles reads flat at speed.
OznConfig.CrateScale = 1.7
OznConfig.CrateSpin = 7 -- rad/s
OznConfig.FlashBrightness = 9
OznConfig.FlashRange = 120
OznConfig.FlashSeconds = 0.22
OznConfig.ScorchSeconds = 7
OznConfig.ScorchColor = Color3.fromRGB(38, 30, 26)

return table.freeze(OznConfig)
