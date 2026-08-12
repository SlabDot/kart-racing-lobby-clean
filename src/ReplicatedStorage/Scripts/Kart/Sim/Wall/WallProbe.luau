--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: WallProbe
--[[@description:
	Depenetration probe. The collide-and-slide sweep (Wallcast.moveAndSlide) keeps
	the body out of geometry in normal motion, but shapecasts can't see parts they
	START inside — rotation can embed a corner, abilities can teleport into walls.
	`probe` casts 8 short rays (4 faces + 4 corners) at chassis height; `probeShape`
	tests the probe volume itself, catching corners embedded between two ray
	directions. `probeAll` runs both. Only steep, untagged surfaces count; run it
	only while in wall contact.
]]

local CollectionService = game:GetService("CollectionService")

local KartConfigs = require(script.Parent.Parent.Parent.Config.KartConfigs)
local WallClassify = require(script.Parent.WallClassify)
local MathUtil = require(script.Parent.Parent.Parent.Util.MathUtil)
local LiveAttr = require(script.Parent.Parent.Parent.Util.LiveAttr)
local SimViz = require(script.Parent.SimViz)
local Wallcast = require(script.Parent.Wallcast)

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
		bodyBottomY + WallClassify.stepClimbHeight() + 0.25,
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
			and WallClassify.isWall(result.Normal, result.Instance)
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

-- Horizontal half-extent of an oriented box along `axis` (standard OBB projection radius,
-- so a part at any orientation projects correctly).
local function extentAlong(cf: CFrame, size: Vector3, axis: Vector3): number
	local half = size / 2
	return math.abs(cf.RightVector:Dot(axis)) * half.X
		+ math.abs(cf.UpVector:Dot(axis)) * half.Y
		+ math.abs(cf.LookVector:Dot(axis)) * half.Z
end

local function flatUnit(v: Vector3): Vector3?
	local f = Vector3.new(v.X, 0, v.Z)
	return if f.Magnitude > 1e-4 then f.Unit else nil
end

-- Minimum-translation escape between the kart footprint and a part's, in the XZ plane
-- (vertical is the wall band's job). Returns the outward direction + depth, or nil if the
-- two are actually separated. Candidate axes: both footprints' own axes.
local function separationAxis(
	kartCF: CFrame,
	kartSize: Vector3,
	partCF: CFrame,
	partSize: Vector3
): (Vector3?, number)
	local delta = Vector3.new(
		kartCF.Position.X - partCF.Position.X,
		0,
		kartCF.Position.Z - partCF.Position.Z
	)
	local bestAxis: Vector3? = nil
	local bestDepth = math.huge
	for _, raw in { kartCF.RightVector, kartCF.LookVector, partCF.RightVector, partCF.UpVector, partCF.LookVector } do
		local axis = flatUnit(raw)
		if not axis then
			continue
		end
		local overlap = extentAlong(kartCF, kartSize, axis) + extentAlong(partCF, partSize, axis)
			- math.abs(delta:Dot(axis))
		if overlap <= 0 then
			return nil, 0
		end
		if overlap < bestDepth then
			bestDepth = overlap
			bestAxis = if delta:Dot(axis) < 0 then -axis else axis
		end
	end
	return bestAxis, bestDepth
end

-- Surface normal of `part` facing the kart, by probing back along the escape axis. The SAT
-- axis is a minimum-translation direction, NOT a surface normal, so classifying on it would
-- read a ramp as a wall and shove the kart sideways off it.
local surfaceParams = RaycastParams.new()
surfaceParams.FilterType = Enum.RaycastFilterType.Include
local function surfaceNormal(part: BasePart, from: Vector3, axis: Vector3, reach: number): Vector3?
	surfaceParams.FilterDescendantsInstances = { part }
	local hit = workspace:Raycast(from + axis * reach, -axis * (reach * 2), surfaceParams)
	return if hit then hit.Normal else nil
end

-- Shape-based counterpart to `probe`. The 8 rays radiate from the centre at 45 deg, so a
-- corner embedded BETWEEN two of them reads as clear -- which is how a hard drift (the
-- highest yaw rate in the game) rotates a corner into a wall and leaves the next sweep
-- starting inside it. This tests the real probe volume instead, so there is no angular gap.
-- Block parts only: the SAT reads `part.Size`, which IS the geometry for a block but only a
-- bounding box for a mesh/wedge/cylinder. A track mesh's box swallows the road the kart
-- legitimately drives on, so trusting it would evict the kart off its own track. Those parts
-- keep the ray probe alone, which reads true geometry.
function WallProbe.probeShape(
	kartPosition: Vector3,
	yaw: number,
	stats: KartConfigs.Stats,
	overlapParams: OverlapParams
): { Contact }
	-- The SWEPT volume, not the full probe box: its bottom is lifted by STEP_CLIMB_HEIGHT, so
	-- a ramp's low side face (which the sweep ignores on purpose, and SurfaceFollow lifts over)
	-- can't read as a wall to push out of. Testing the full box here shoved the kart off block
	-- ramps it should have been climbing.
	local volCF, volSize = Wallcast.wallVolume(kartPosition, yaw, stats, nil)
	local volHalfY = extentAlong(volCF, volSize, Vector3.yAxis)

	local contacts: { Contact } = {}
	for _, part in workspace:GetPartBoundsInBox(volCF, volSize, overlapParams) do
		if CollectionService:HasTag(part, WallClassify.KART_PROBE_TAG) then
			continue
		end
		if not (part:IsA("Part") and part.Shape == Enum.PartType.Block) then
			continue
		end
		-- The SAT below is XZ-only; reject anything whose vertical span misses the volume.
		local partHalfY = extentAlong(part.CFrame, part.Size, Vector3.yAxis)
		if math.abs(part.Position.Y - volCF.Position.Y) >= volHalfY + partHalfY then
			continue
		end
		local axis, depth = separationAxis(volCF, volSize, part.CFrame, part.Size)
		if not axis then
			continue
		end
		local normal = surfaceNormal(part, volCF.Position, axis, volSize.X + part.Size.Magnitude)
		if not normal or not WallClassify.isWall(normal, part) then
			continue
		end
		table.insert(contacts, {
			position = kartPosition - axis * depth,
			normal = axis,
			distance = 0,
			instance = part,
			direction = -axis,
			penetration = depth,
		})
		if SimViz.enabled() then
			SimViz.arrow(kartPosition, axis * 2, SimViz.DEPEN,
				string.format("shapePen=%.2f %s", depth, part.Name))
		end
	end
	return contacts
end

-- Both probes, deduped by instance (deepest wins). The rays keep their existing reach and
-- feel; the shape query only ever adds what they cannot see.
--
-- OFF by default (Workspace attr Kart_ShapeDepen). The shape query tests the FULL probe box
-- including the bottom band the wall sweep ignores by design, so it can read a block ramp's
-- side face as a wall and shove the kart off geometry it should be climbing. Flip on to A/B.
function WallProbe.probeAll(
	kartPosition: Vector3,
	yaw: number,
	stats: KartConfigs.Stats,
	rcParams: RaycastParams,
	overlapParams: OverlapParams?
): { Contact }
	local contacts = WallProbe.probe(kartPosition, yaw, stats, rcParams)
	if not overlapParams or not LiveAttr.bool("Kart_ShapeDepen", false) then
		return contacts
	end
	local deepest: { [BasePart]: number } = {}
	for i, c in contacts do
		local at = deepest[c.instance]
		if not at or c.penetration > contacts[at].penetration then
			deepest[c.instance] = i
		end
	end
	for _, c in WallProbe.probeShape(kartPosition, yaw, stats, overlapParams) do
		local at = deepest[c.instance]
		if not at then
			table.insert(contacts, c)
			deepest[c.instance] = #contacts
		elseif c.penetration > contacts[at].penetration then
			contacts[at] = c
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
