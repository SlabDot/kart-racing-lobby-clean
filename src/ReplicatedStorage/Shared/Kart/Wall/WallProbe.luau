--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: WallProbe
--[[@description:
	Ray-based wall detection. Replaces the overlap-classification path
	(GetPartsInPart -> isWallPart -> wallNormalForPart) that was unstable
	against MeshPart AABBs and convex-hull collision artifacts.

	The idea: cast a short ray in each of 8 directions around the kart at
	body height. Each ray returns the actual collision surface and its
	normal -- no AABB envelopes, no closest-point heuristics, no per-part
	classification. If a ray hits a wall-tilted normal within touching
	distance of the kart envelope, that's a wall contact.

	Properties:
	  - Rays hit the real collision shape (mesh, hull, primitive); whatever
	    Roblox would use to resolve a physical contact is what we see.
	  - "Kart inside the part's AABB" is impossible to false-flag; rays
	    start at the kart and travel outward, so they never hit "inside
	    themselves."
	  - One normal per contact: no closest-OBB-point ambiguity.

	Returned Contact objects feed the slide pipeline directly. Each contact
	carries position, normal, distance, instance, and the probe direction
	that found it (useful for debug viz).

	The 8 probe directions are in kart-LOCAL frame so ray length matches the
	kart's yaw-relative envelope (halfLength along forward/back, halfWidth
	along sides, diagonal length on the 4 corners). All rays share the
	same RaycastParams the integrator already uses (kart + driver excluded).
]]

local Types = require(script.Parent.Parent.Types)
local KartConfigs = require(script.Parent.Parent.KartConfigs)
local WallClassify = require(script.Parent.WallClassify)
local MathUtil = require(script.Parent.Parent.MathUtil)

export type Contact = {
	position: Vector3,
	normal: Vector3,
	distance: number,
	instance: BasePart,
	direction: Vector3,
}

local WallProbe = {}

-- Margin past the kart envelope. Lets the probe find walls "just touching"
-- the kart (within this many studs of the body edge). Bigger -> reacts to
-- walls slightly farther away; smaller -> only reacts when truly contacting.
-- Distance past the kart body envelope at which a raycast hit still
-- counts as a wall contact. Smaller = walls must be near-touching to
-- register, kart slides past nearby geometry without slowing. Bigger =
-- earlier detection but velocity bleeds against walls the kart isn't
-- actually touching yet.
--
-- 1.0 (legacy) was too generous, especially on diagonal rays: a wall
-- ~1 stud past the body corner registered as a contact and the slide
-- logic killed velocity (~75% loss in one tick on glancing geometry).
-- 0.3 keeps a small forward-detection margin without grabbing walls
-- that aren't actually touching the kart.
local CONTACT_MARGIN = 0.3

local forwardFromYaw = MathUtil.forwardFromYaw

function WallProbe.probe(
	kartPosition: Vector3,
	yaw: number,
	stats: KartConfigs.Stats,
	rcParams: RaycastParams
): { Contact }
	local fwd = forwardFromYaw(yaw)
	-- Right-of-forward (yaw-aligned). +90 deg from fwd in world XZ.
	local right = Vector3.new(fwd.Z, 0, -fwd.X)
	local halfL = stats.KartHalfLength
	local halfW = stats.KartHalfWidth
	local diag = math.sqrt(halfL * halfL + halfW * halfW)
	-- Origin at body Y (kart center). All rays horizontal.
	local origin = kartPosition

	-- 8 rays: cardinal (fwd/back/left/right) + 4 diagonals.
	-- Each (dir, len) pair sized to reach just past the kart envelope.
	local fwdLen = halfL + CONTACT_MARGIN
	local sideLen = halfW + CONTACT_MARGIN
	local diagLen = diag + CONTACT_MARGIN
	local diagFR = (fwd + right).Unit
	local diagFL = (fwd - right).Unit
	local diagBR = (right - fwd).Unit
	local diagBL = (-fwd - right).Unit
	local rays = {
		{ dir = fwd, len = fwdLen },
		{ dir = -fwd, len = fwdLen },
		{ dir = right, len = sideLen },
		{ dir = -right, len = sideLen },
		{ dir = diagFR, len = diagLen },
		{ dir = diagFL, len = diagLen },
		{ dir = diagBR, len = diagLen },
		{ dir = diagBL, len = diagLen },
	}

	local kartY = kartPosition.Y
	local contacts: { Contact } = {}
	for _, ray in rays do
		local result = workspace:Raycast(origin, ray.dir * ray.len, rcParams)
		if result and WallClassify.isWall(result.Normal, result.Instance, kartY) then
			table.insert(contacts, {
				position = result.Position,
				normal = result.Normal,
				distance = result.Distance,
				instance = result.Instance,
				direction = ray.dir,
			})
		end
	end
	return contacts
end

-- Sum and normalize contact normals to a single horizontal outward direction.
-- Returns nil if no contacts or the sum degenerates.
function WallProbe.aggregateNormal(contacts: { Contact }): (Vector3?, number)
	local sumX, sumZ = 0, 0
	for _, c in contacts do
		sumX += c.normal.X
		sumZ += c.normal.Z
	end
	local count = #contacts
	local mag = math.sqrt(sumX * sumX + sumZ * sumZ)
	if mag < 1e-3 then return nil, count end
	return Vector3.new(sumX / mag, 0, sumZ / mag), count
end

return WallProbe
