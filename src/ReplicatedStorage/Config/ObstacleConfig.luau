--!strict
--@title: ObstacleConfig
--[[@description:
	Race-map hazards authored under a map's Obstacles folder (hard variants only): launch ramps and
	the boulders that stop a kart dead. Shared because the server stamps these numbers onto authored
	parts and the client sim reads them back off the same parts.
]]

local ObstacleConfig = {}

-- Studio discovery tags. RAMP predates this module (it was a dead classification tag on the Desert
-- ramps); it is now what ObstacleService preps.
ObstacleConfig.RAMP_TAG = "Ramp"
ObstacleConfig.BOULDER_TAG = "Boulder"

-- Per-part attributes, all authored-wins so one ramp or rock can be dialled in from Studio.
ObstacleConfig.LAUNCH_ATTR = "RampLaunchScale"
ObstacleConfig.BOOST_POWER_ATTR = "RampBoostPower"
ObstacleConfig.BOOST_DURATION_ATTR = "RampBoostDuration"
-- tan(slope) of the ramp's deck, measured at prep. The launch is derived from THIS rather than from
-- the normal under the wheels, which flattens the moment half the kart is off the ramp.
ObstacleConfig.SLOPE_ATTR = "RampSlopeTan"
ObstacleConfig.HANG_ATTR = "RampHangScale"
ObstacleConfig.KEEP_SPEED_ATTR = "CrashKeepSpeed"
-- Forces a hit down the SCRAPE path: slide along the face, never rebound off it. The surface stays a
-- wall, which is what keeps a kart out of it -- and what lets the eviction probe pull one back out.
ObstacleConfig.NO_BOUNCE_ATTR = "CrashNoBounce"
ObstacleConfig.STUN_ATTR = "CrashStunTicks"

-- The speed a ramp pays, banked ONCE on entry. Deliberately NOT the pads' BoostPower attribute:
-- that channel is ranked-gated (so a ramp paid nothing in training) and re-fires every time a kart
-- re-touches the same surface (so bouncing up a ramp paid it three times).
--
-- WELL under the pad's 24, because a ramp is already paying a jump and this compounds into it: the
-- boost lands before the lip, and the launch is speed x slope, so every stud/s here comes back as
-- height too. At 26 it read as a nitro. Duration outlives the arc so the tail is still there on
-- landing -- that is the point of paying on entry rather than at the lip.
ObstacleConfig.RampBoostPower = 14
ObstacleConfig.RampBoostDuration = 1.8

-- Multiplier on the physical climb rate the kart leaves the lip with, on top of the kart's own
-- RampLaunchVelocityScale. 1 = pure ballistics: the ramp's own slope decides the pop, which is
-- where this sits -- the deck is already 23deg and adding to it read as being flung.
ObstacleConfig.RampLaunchScale = 1.0

-- Gravity multiplier for the whole arc off a ramp (the existing jumpArc float). It works BOTH ways:
-- below 1 buys hang time, above 1 makes the arc heavier and lands it sooner. Above, because a ramp
-- jump at race pace is long before anyone asks it to be -- this pulls it back under the stock hop.
--
-- AIRTIME IS DISTANCE. A kart crosses the lip at ~190 studs/s, so every extra tenth of a second in
-- the air is another 19 studs down the track: at 0.85 this cleared ~250 studs, about twelve road
-- nodes, and read as flying rather than jumping. 1.25 puts the arc at ~15 studs and ~150 -- a jump
-- that lands where you aimed it.
-- Want a bigger jump that is not a longer one? Build the ramp STEEPER; that trades forward speed for
-- climb at the lip instead of buying airtime outright.
ObstacleConfig.RampHangScale = 1.25

-- A boulder is not a barrier: a square-on hit keeps NONE of the entry speed and stuns for about
-- twice a wall's beat, so it reads as hitting a rock. Glancing blows still scrape past on the
-- ordinary wall path, so clipping an edge costs speed rather than the race.
ObstacleConfig.BoulderKeepSpeed = 0
ObstacleConfig.BoulderStunTicks = 30

return table.freeze(ObstacleConfig)
