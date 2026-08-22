--!strict
--@title: SurfaceState
--[[@description:
	Publishes the local kart's SURFACE grip to controllers outside KartController: whether it is on
	something that slows it down. The sim already resolves this every tick (SurfaceFollow's precedence:
	SpeedMultiplier attribute > named material > legacy OffRoad > SurfaceMaterials default) and smooths
	the result into state.surfaceSpeedMult, so reading THAT is what keeps a warning honest — a second
	raycast re-deriving the same answer would drift from the sim the first time the chain changes.

	Attached by OwnKartView (own kart only — a rival's surface is not the driver's problem), read by
	NavArrowController. Pure helper: no Init/Start.
]]

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Scripts")
local Types = require(Shared:WaitForChild("Kart"):WaitForChild("Types"))

local SurfaceState = {}

-- WHAT COUNTS AS OFF-ROAD. Below 1 the surface is taking speed away, but a multiplier a hair under it
-- is a material tweak the driver cannot feel, and warning about it would put the panel up on half the
-- track. The same figure KartHaptics rumbles at, so the words and the rumble can never disagree.
SurfaceState.SLOW_AT = 0.95

export type Handle = { detach: () -> () }

local states: { [Model]: Types.KartState } = (setmetatable({}, { __mode = "k" }) :: any)

function SurfaceState.attach(kartModel: Model, state: Types.KartState): Handle
	states[kartModel] = state
	return {
		detach = function()
			states[kartModel] = nil
		end,
	}
end

-- The live surface multiplier, or nil when this kart has no local sim behind it (a remote kart, or
-- our own before the view attaches). nil is NOT 1: "no reading" and "full grip" are different answers
-- and a caller that conflates them warns for the whole of a race it never had data for.
function SurfaceState.multiplier(kartModel: Model): number?
	local state = states[kartModel]
	if not state then
		return nil
	end
	return state.surfaceSpeedMult or 1
end

-- Airborne is not off-road: a kart over a jump reads whatever surface it last touched, and a warning
-- that fires mid-flight blames the driver for the ramp they just hit correctly.
function SurfaceState.slow(kartModel: Model): boolean
	local state = states[kartModel]
	if not state or state.onGround == false then
		return false
	end
	return (state.surfaceSpeedMult or 1) < SurfaceState.SLOW_AT
end

return SurfaceState
