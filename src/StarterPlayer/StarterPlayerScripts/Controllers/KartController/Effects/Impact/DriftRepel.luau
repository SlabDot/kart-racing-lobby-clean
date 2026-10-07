--!strict
--@title: DriftRepel
--[[@description:
	Powerslide shove: while the local driver is drifting, loose knock-props (boxes, barrels, cones,
	tyres) sitting inside a box around the kart are pushed out of it, so a slide through a prop line
	clears the line instead of collecting it.

	This module is the field only — where it reaches and how hard it pushes. BounceBallController
	does the pushing, because it already holds the layer-scoped prop list, the network-owned set and
	the per-kind reaction (hop, spin, impact sound).
]]

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Scripts")
local Types = require(Shared:WaitForChild("Kart"):WaitForChild("Types"))

local DriftRepel = {}

-- Square footprint, so it reads the same whichever way the kart is sliding and the local forward
-- axis (which differs per kart template) never enters into it.
local HALF = 7
local HALF_Y = 6
-- Outward speed at the kart, falling to EDGE at the boundary: a prop the slide came within a whisker
-- of gets thrown, one at arm's length is nudged clear.
local CORE_SPEED = 72
local EDGE_SPEED = 30

export type Handle = { detach: () -> () }

local states: { [Model]: Types.KartState } = (setmetatable({}, { __mode = "k" }) :: any)

function DriftRepel.attach(kartModel: Model, state: Types.KartState): Handle
	states[kartModel] = state
	return {
		detach = function()
			states[kartModel] = nil
		end,
	}
end

function DriftRepel.active(kartModel: Model): boolean
	local state = states[kartModel]
	return state ~= nil and state.drift == true
end

-- Outward direction + speed for a prop inside the field, or nil if it is outside. Measured from the
-- kart pivot in world axes; the prop's own half-extent counts, so a wide crate still catches the
-- edge of the box that a point test would miss.
function DriftRepel.field(kartPos: Vector3, propPos: Vector3, propRadius: number): (Vector3?, number)
	local dx = propPos.X - kartPos.X
	local dz = propPos.Z - kartPos.Z
	local reach = HALF + propRadius
	if math.abs(dx) > reach or math.abs(dz) > reach then
		return nil, 0
	end
	if math.abs(propPos.Y - kartPos.Y) > HALF_Y + propRadius then
		return nil, 0
	end

	local flat = math.sqrt(dx * dx + dz * dz)
	if flat < 0.01 then
		return nil, 0
	end
	local t = math.clamp(flat / reach, 0, 1)
	return Vector3.new(dx / flat, 0, dz / flat), CORE_SPEED + (EDGE_SPEED - CORE_SPEED) * t
end

return DriftRepel
