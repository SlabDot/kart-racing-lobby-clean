--!strict
--@title: BoulderRunConfig
--[[@description:
	Boulder Run: one enormous rock rolling the lap behind the field, shedding smaller ones as it goes.

	IT PUNISHES BOTH ENDS, which is the whole design. The roller paces off whoever is LAST -- fall
	behind and it is on you, and the only answer is to drive -- while the rocks it sheds roll FORWARD
	faster than the pack, sweeping up through the field until they reach the leader. Nobody is safe by
	position: the back is chased and the front is overtaken.

	Shared because the server owns where the rocks are and who they flatten, and the clients draw them
	off the same numbers.

	ON for hard maps and nowhere else, alongside the OZN raid. /boulder off stands it down for a server,
	/boulder anymap lifts the hard gate for testing.
]]

local BoulderRunConfig = {}

BoulderRunConfig.Remote = "BoulderRun"
BoulderRunConfig.Attr = "BoulderRun"
BoulderRunConfig.AnyMapAttr = "BoulderAnyMap"
-- ON, like the raid: a hard race gets the sky hunting it AND a rock rolling up behind it. They are
-- staggered by their own opening delays rather than by a rule, so the race has a beginning.
BoulderRunConfig.Enabled = true
BoulderRunConfig.HardOnly = true

BoulderRunConfig.Title = "BOULDER RUN"
BoulderRunConfig.Blurb = "Big rock behind you. Do not be last."
BoulderRunConfig.BannerSeconds = 4
BoulderRunConfig.CaughtLine = "FLATTENED"

-- IT COMES IN WAVES. A rock that is simply always there stops being an event and becomes the weather:
-- you stop looking behind you because looking does not change anything. Gone for a while, then a
-- rumble building again, is the same rock scaring people three times a race instead of once.
BoulderRunConfig.WaveOn = NumberRange.new(28, 42)
BoulderRunConfig.WaveOff = NumberRange.new(24, 40)

-- A MINUTE IN, and deliberately later than the raid: two events arriving together is one event nobody
-- can read. Nothing exists before this -- the session itself opens here (see start).
BoulderRunConfig.OpenDelay = 0 -- RaceEventConfig.Plan owns when this takes its turn

-- It starts a lap behind the grid and takes this long to arrive, so the race has a beginning before it
-- has a monster in it.
BoulderRunConfig.FirstDelay = 12
BoulderRunConfig.TickHz = 15
BoulderRunConfig.SendHz = 8

-- THE ROLLER. It holds `TrailStuds` behind the last racer and rubber-bands to keep it there: drop off
-- and it closes, drive and it stays where it is. Min is what it does when it is already on somebody
-- (it never stops), Max is the catch-up, and Max is deliberately under a racing kart -- a rock nobody
-- can outrun is not a chase, it is a countdown.
BoulderRunConfig.TrailStuds = 210
BoulderRunConfig.Speed = 118
BoulderRunConfig.MinSpeed = 92
BoulderRunConfig.MaxSpeed = 178
-- IT GROWS AS IT ROLLS, snowball rules: it enters the wave a nuisance and leaves it a disaster, and
-- the size you can see IS the size that flattens you -- the server sends its radius with its position
-- so the drawn rock and the hit can never disagree.
BoulderRunConfig.Radius = 26 -- as it arrives
BoulderRunConfig.RadiusMax = 52 -- ...and by the end of a wave
BoulderRunConfig.GrowSeconds = 26
BoulderRunConfig.Height = 6 -- studs of its own body it sits above the road, so it rides ON the line

-- Being run over. Harder than a bomb (this is the thing the whole event is about) but on a grace, so a
-- racer it catches is not ground into the road for the rest of the lap.
BoulderRunConfig.FlingOut = 62
BoulderRunConfig.FlingUp = 40
BoulderRunConfig.TumbleRate = math.rad(720)
BoulderRunConfig.TumbleSeconds = 1.2
BoulderRunConfig.StunSeconds = 0.5
BoulderRunConfig.HitGrace = 3.5

-- THE DEBRIS, and the reason the leader cannot relax. Shed from the roller and rolling FORWARD faster
-- than the field, so each one sweeps up through the pack from last to first and dies somewhere near
-- the front. Small enough to dodge on a line change, often enough that the road is never clean.
-- Same two ends as the raid: the director walks an intensity and the shedding is read between them,
-- so a run arrives sparse, peaks, and thins out as it leaves rather than stopping like a switch.
BoulderRunConfig.ShedInterval = NumberRange.new(6.5, 10.0)
BoulderRunConfig.ShedIntervalPeak = NumberRange.new(3.2, 5.0)
BoulderRunConfig.MaxDebris = 3
BoulderRunConfig.DebrisSpeed = NumberRange.new(150, 195)
BoulderRunConfig.DebrisRadius = 13
BoulderRunConfig.DebrisLife = 11
BoulderRunConfig.DebrisSpread = 26 -- studs off the racing line it wanders as it rolls
BoulderRunConfig.DebrisWeave = 7 -- seconds for one weave across the road
-- A rock that hits somebody SHATTERS. It has done its job, and one that keeps rolling through the
-- pack takes three drivers out with a hazard the second and third of them never saw coming; it also
-- reads as the rock being solid rather than as the game deciding to hit you twice.
BoulderRunConfig.DebrisBreaksOnHit = true
BoulderRunConfig.DebrisFlingOut = 34
BoulderRunConfig.DebrisFlingUp = 26
BoulderRunConfig.DebrisStun = 0.3
BoulderRunConfig.DebrisTumbleSeconds = 0.6

-- The look. Sandstone, because the rock that ships with the map is sandstone, and a rolling boulder
-- that does not match the ones parked on the verge reads as an ability rather than as the map.
BoulderRunConfig.Color = Color3.fromRGB(150, 120, 88)
BoulderRunConfig.DrawRange = 2200
-- IT BOUNCES, and the camera is kicked once per LANDING rather than every frame. A shake applied
-- continuously is not a rumble, it is a vibrating screen: nothing about it says "something heavy is
-- behind you", it just makes people feel sick. One thud per hop does, and it doubles as the joke.
BoulderRunConfig.BounceHeight = 7
BoulderRunConfig.BounceSeconds = 0.55 -- one hop, at its arriving size; a bigger rock hops slower
BoulderRunConfig.ThudShake = 0.5
BoulderRunConfig.ShakeRange = 240 -- past this a thud is somebody else's problem
BoulderRunConfig.RumbleId = "rbxassetid://135323237338265" -- the skid loop, pitched down into gravel
BoulderRunConfig.RumbleSpeed = 0.32
BoulderRunConfig.RumbleVolume = 0.55
BoulderRunConfig.RumbleRange = 420

return table.freeze(BoulderRunConfig)
