--!strict
--@title: RiftConfig
--[[@description:
	The Rift Storm: wells that tear open on the road and drag whatever drives near them off its line.
	The OZN raid's opposite number -- that one is a thing in the sky aiming AT you, this one is a thing
	on the road you have to steer around, and neither is dodged the same way.

	Shared because the server opens the wells and pulls the karts while the clients draw them off the
	same numbers: where it is, when it opened, when it closes.

	OFF by default. Armed per server with /rift, and only on a map carrying its obstacle set.
]]

local RiftConfig = {}

RiftConfig.Remote = "RiftStorm"
RiftConfig.Attr = "RiftStorm"
RiftConfig.AnyMapAttr = "RiftAnyMap"
RiftConfig.Enabled = false
RiftConfig.HardOnly = true

RiftConfig.Title = "RIFT STORM"
RiftConfig.Blurb = "The road is tearing open. Steer wide."
RiftConfig.BannerSeconds = 4

-- Nothing opens for the first seconds: the grid is packed and nobody can move yet.
RiftConfig.FirstDelay = 8
RiftConfig.Interval = NumberRange.new(2.4, 4.2)
RiftConfig.MaxLive = 5

-- A well OPENS before it pulls. The mouth widens over `OpenSeconds` with no grip on anything, which is
-- the window a driver has to read it and change line; past that it is live until it closes. A hazard
-- that starts pulling the frame it appears is not a hazard, it is a dice roll.
RiftConfig.OpenSeconds = 0.9
RiftConfig.LiveSeconds = 5.5
RiftConfig.CloseSeconds = 0.6

-- How far the mouth reaches. Deliberately WIDER than a bomb's blast and far weaker: this is a line you
-- have to give up, not a hit you take.
RiftConfig.Radius = 46
-- Seconds of pull stamped per tick. Short on purpose -- it is re-stamped while you are inside and runs
-- out the moment you are not, so driving out of one ends it rather than serving a sentence.
RiftConfig.PullSeconds = 0.35
RiftConfig.TickHz = 10

-- Where one opens: ahead of a racer along the road, and never on top of anybody -- a well that tears
-- open under a kart is a hit nobody was offered a way out of.
RiftConfig.LeadMin = 90
RiftConfig.LeadMax = 340
RiftConfig.LeadSeconds = 1.6
RiftConfig.Spread = 22
RiftConfig.MaxLateral = 55
RiftConfig.ClearOfKarts = 40

-- Teal, because purple is the OZN's and red is "it lands now". One colour, one meaning, across both
-- events (docs/notifications: the colour is the message).
RiftConfig.Color = Color3.fromRGB(60, 235, 205)
RiftConfig.CoreColor = Color3.fromRGB(150, 255, 240)
RiftConfig.RingLift = 0.6
RiftConfig.ConeHeight = 70 -- the funnel drawn over the mouth, so it reads from a distance
RiftConfig.SpinRad = math.rad(220)
RiftConfig.DrawRange = 1400
RiftConfig.LightRange = 55
RiftConfig.MaxLights = 3

return table.freeze(RiftConfig)
