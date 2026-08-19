--!strict
--@title: WindmillController
--[[@description:
	Spins the windmill fans on maps that ship them (Desert: Animations/WindMills/WindMill/Fans).
	Client-side and purely visual -- the blades are anchored decoration, so nothing about them needs
	to agree across clients and the server is left out of it entirely.

	A map opts in by structure alone: any `Fans` part under a `WindMills` folder turns. Each mill gets
	its own speed and starting phase so a row of them doesn't read as one rigid machine. PropAnimator
	owns the discovery, the distance cull and the frame loop.
]]

local PropAnimator = require(script.Parent._PropAnimator)

local WindmillController = {}

local FOLDER_NAME = "WindMills"
local FAN_NAME = "Fans"

local SPEED = 0.7 -- radians/sec, roughly a turn every 9 seconds
local SPEED_SPREAD = 0.25 -- fraction of SPEED the per-mill variation covers
local RADIUS, FADE = 900, 200 -- a turning blade is the most visible thing on the skyline

type Fan = { base: CFrame, speed: number, phase: number }

local rng = Random.new()

local function adopt(inst: Instance): (Fan?, CFrame?)
	-- The blades are the same mesh on every mill, so the spin axis is the part's own X (its thin one)
	-- and a single sign turns them all the way the pitch is cut for.
	local base = (inst :: BasePart).CFrame
	return {
		base = base,
		speed = SPEED * (1 + rng:NextNumber(-SPEED_SPREAD, SPEED_SPREAD)),
		phase = rng:NextNumber(0, math.pi * 2),
	}, base
end

-- Off the shared clock rather than an accumulated angle: a mill that was out of range for a lap of
-- the map picks up where it would have been, not where it stopped.
local function pose(fan: Fan, clock: number): CFrame
	return fan.base * CFrame.Angles((clock * fan.speed + fan.phase) % (math.pi * 2), 0, 0)
end

function WindmillController:Init() end

function WindmillController:Start()
	PropAnimator.register({
		folder = FOLDER_NAME,
		class = "BasePart",
		match = function(inst)
			return inst.Name == FAN_NAME
		end,
		radius = RADIUS,
		fade = FADE,
		adopt = adopt,
		pose = pose :: any,
	})
end

return WindmillController
