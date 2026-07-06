--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: WallProbe
--[[@description:
	Depenetration probe. The collide-and-slide sweep (Wallcast.moveAndSlide) keeps
	the body out of geometry in normal motion, but shapecasts can't see parts they
	START inside — rotation can embed a corner, abilities can teleport into walls.
	This casts 8 short rays (4 faces + 4 corners) at chassis height and reports
	real penetrations so the caller can push back out. Only steep, untagged
	surfaces count; run it only while in wall contact.
]]

local CollectionService = game:GetService("CollectionService")

local KartConfigs = require(script.Parent.Parent.Parent.Config.KartConfigs)
local WallClassify = require(script.Parent.WallClassify)
local MathUtil = require(script.Parent.Parent.Parent.Util.MathUtil)
local SimViz = require(script.Parent.SimViz)

export type Contact = {
	position: Vector3,
	normal: Vector3,
	distance: number,
	instance: BasePart,
	direction: Vector3,
	-- How far the wall surface lies INSIDE the kart envelope along this ray
	-- (studs). 0 = just touching at the edge; > 0 = penetrating by that much.
	penetration: number,
}

local WallProbe = {}

-- Margin past the kart envelope. Small: this probe exists to escape real
-- penetration, not to detect nearby walls (the sweep does that).
local CONTACT_MARGIN = 0.05

local forwardFromYaw = MathUtil.forwardFromYaw

function WallProbe.probe(
	kartPosition: Vector3,
	yaw: number,
	stats: KartConfigs.Stats,
	rcParams: RaycastParams
): { Contact }
	-- Match the (trimmed) sweep footprint so depenetration doesn't shove the kart back
	-- out to the full bounding box after the narrower sweep let it approach.
	local halfL = stats.KartHalfLength * stats.WallVolumeLengthScale
	local halfW = stats.KartHalfWidth * stats.WallVolumeWidthScale
	-- Rays cast in the wall band (body bottom + STEP_CLIMB, kart-anchored) so
	-- sub-climb geometry — curbs, ramp end-caps, the next platform's side face
	-- at a crest — can never register as something to push out of.
	local bodyBottomY = kartPosition.Y - (stats.ChassisHalfHeight or stats.KartHalfHeight)
	local bandY = math.min(
		bodyBottomY + WallClassify.STEP_CLIMB_HEIGHT + 0.25,
		kartPosition.Y + stats.KartHalfHeight - 0.25
	)
	local origin = Vector3.new(kartPosition.X, bandY, kartPosition.Z)
	local fwd = forwardFromYaw(yaw)
	local right = Vector3.new(fwd.Z, 0, -fwd.X)
	local diag = math.sqrt(halfL * halfL + halfW * halfW)
	local specs: { { dir: Vector3, reach: number } } = {
		{ dir = fwd, reach = halfL },
		{ dir = -fwd, reach = halfL },
		{ dir = right, reach = halfW },
		{ dir = -right, reach = halfW },
		{ dir = (fwd + right).Unit, reach = diag },
		{ dir = (fwd - right).Unit, reach = diag },
		{ dir = (right - fwd).Unit, reach = diag },
		{ dir = (-fwd - right).Unit, reach = diag },
	}

	local contacts: { Contact } = {}
	for _, spec in specs do
		local result = workspace:Raycast(origin, spec.dir * (spec.reach + CONTACT_MARGIN), rcParams)
		if result
			and result.Normal.Y < WallClassify.MAX_DRIVE_NORMAL_Y
			and result.Normal.Y > WallClassify.MIN_WALL_NORMAL_Y
			and not CollectionService:HasTag(result.Instance, WallClassify.ROAD_SURFACE_TAG)
			and not CollectionService:HasTag(result.Instance, WallClassify.RAMP_TAG)
			and not CollectionService:HasTag(result.Instance, WallClassify.KART_PROBE_TAG)
		then
			table.insert(contacts, {
				position = result.Position,
				normal = result.Normal,
				distance = result.Distance,
				instance = result.Instance,
				direction = spec.dir,
				penetration = math.max(0, spec.reach - result.Distance),
			})
			if SimViz.enabled() then
				SimViz.arrow(result.Position, result.Normal * 2, SimViz.DEPEN,
					string.format("pen=%.2f %s", math.max(0, spec.reach - result.Distance), result.Instance.Name))
			end
		end
	end
	return contacts
end

-- Sum and normalize contact normals to a single horizontal outward direction.
-- Returns nil if no contacts or the sum degenerates (wedged between opposed
-- walls). Second return = contact count.
function WallProbe.aggregateNormal(contacts: { Contact }): (Vector3?, number)
	local sumX, sumZ = 0, 0
	for _, c in contacts do
		sumX += c.normal.X
		sumZ += c.normal.Z
	end
	local mag = math.sqrt(sumX * sumX + sumZ * sumZ)
	if mag < 1e-3 then return nil, #contacts end
	return Vector3.new(sumX / mag, 0, sumZ / mag), #contacts
end

-- Deepest penetration across a contact set (studs). 0 when only grazing.
function WallProbe.maxPenetration(contacts: { Contact }): number
	local m = 0
	for _, c in contacts do
		if c.penetration > m then m = c.penetration end
	end
	return m
end

return WallProbe
