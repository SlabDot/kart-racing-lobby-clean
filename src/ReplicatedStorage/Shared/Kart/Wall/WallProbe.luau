--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: WallProbe
--[[@description:
	Ray-based wall detection. Replaces the overlap-classification path
	(GetPartsInPart -> isWallPart -> wallNormalForPart) that was unstable
	against MeshPart AABBs and convex-hull collision artifacts.

	The idea: cast short rays AROUND the kart's footprint and read each one's
	real collision surface + normal — no AABB envelopes, no closest-point
	heuristics, no per-part classification. A ray that hits a wall-tilted
	normal within touching distance of the kart envelope is a wall contact.

	WHY MULTI-ORIGIN + MULTI-HEIGHT (the v2 rework):
	  The first version fired 8 rays from a SINGLE point (kart center). That
	  star has two blind spots that read in-game as "clips through objects":
	    * ANGULAR gaps — a thin post / pole / wall END that sits between two
	      of the 8 directions is never crossed by any ray, so it isn't seen
	      and the depenetration loop (which uses these same rays) can't push
	      the kart back out of what it can't detect.
	    * a single HEIGHT plane — every ray sat at body-center Y, so a short
	      wall whose top is below center was sailed clean over.
	  v2 samples the whole perimeter at MULTIPLE points per face plus the four
	  corners, at TWO height bands (waist + lower body). A wall touching any
	  part of the kart's side is now crossed by a nearby sample ray, and short
	  walls are caught by the low band. Ground hits can't false-flag: the
	  near-flat floor normal is rejected by WallClassify.isWallNormal, so the
	  low band is free to sit close to the road.

	PENETRATION: each ray knows its `reach` (distance from the ray origin to
	the kart edge along that ray). If the surface is hit closer than the reach,
	the wall is INSIDE the envelope by (reach - distance) — that's the contact's
	`penetration`, which the depenetration loops use to push out by the actual
	depth (pop out in one tick) instead of a fixed sub-stud crawl.

	Properties:
	  - Rays hit the real collision shape (mesh, hull, primitive); whatever
	    Roblox would use to resolve a physical contact is what we see.
	  - Multiple origins: a wall the kart center has tunnelled past is still
	    seen by the sample rays whose origins remain outside it.
	  - One normal per contact: no closest-OBB-point ambiguity.

	Returned Contact objects feed the slide / depenetration pipeline directly.
	All ray directions are in kart-LOCAL frame so reach matches the kart's
	yaw-relative envelope. All rays share the RaycastParams the integrator
	already uses (kart + driver excluded).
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
	-- How far the wall surface lies INSIDE the kart envelope along this ray
	-- (studs). 0 = just touching at the edge; > 0 = penetrating by that much.
	penetration: number,
}

local WallProbe = {}

-- Margin past the kart envelope. Lets the probe find walls "just touching"
-- the kart (within this many studs of the body edge). Bigger -> reacts to
-- walls slightly farther away; smaller -> only reacts when truly contacting.
-- 1.0 (legacy) was too generous, especially on diagonal rays: a wall ~1 stud
-- past the body corner registered and the slide logic killed velocity. 0.3
-- keeps a small forward-detection margin without grabbing walls that aren't
-- actually touching the kart.
local CONTACT_MARGIN = 0.3

-- Lateral sample rays cast across each of the kart's four faces. 3 = a ray at
-- each face's center and near each end, so a thin object pressed against any
-- part of a face is crossed by a nearby sample. Raise for finer coverage of
-- razor-thin geometry at more raycast cost; 1 collapses back to the old
-- one-ray-per-face behavior.
local FACE_SAMPLES = 3
-- Samples span this fraction of the half-face out to each side (0.85 ≈ reaches
-- close to the corners, which the diagonal rays also cover).
local FACE_SPAN = 0.85
-- Low probe band sits this fraction of the kart half-height below center, so
-- short walls (top below the waist plane) are still crossed by a ray. The
-- floor itself is rejected by the normal-angle test, so sitting low is safe.
local LOW_BAND_DROP_FRAC = 0.7

local forwardFromYaw = MathUtil.forwardFromYaw

type RaySpec = { offX: number, offZ: number, dir: Vector3, reach: number }

-- Build the per-face + per-corner ray specs in the kart's yaw frame. `off` is a
-- lateral origin offset from the kart center (along the face tangent); `reach`
-- is the distance from that origin to the kart edge along `dir`.
local function buildSpecs(yaw: number, halfL: number, halfW: number): { RaySpec }
	local fwd = forwardFromYaw(yaw)
	local right = Vector3.new(fwd.Z, 0, -fwd.X)
	local diag = math.sqrt(halfL * halfL + halfW * halfW)
	local specs: { RaySpec } = {}

	-- One face: outward normal `nrm`, reach to that face, sampled across the
	-- perpendicular tangent `tan` (half-span `halfT`).
	local function addFace(nrm: Vector3, reach: number, tan: Vector3, halfT: number)
		for i = 1, FACE_SAMPLES do
			local s = if FACE_SAMPLES <= 1 then 0 else (-1 + 2 * (i - 1) / (FACE_SAMPLES - 1)) * FACE_SPAN
			local off = tan * (s * halfT)
			table.insert(specs, { offX = off.X, offZ = off.Z, dir = nrm, reach = reach })
		end
	end

	-- Front / back faces sampled across width; left / right across length.
	addFace(fwd, halfL, right, halfW)
	addFace(-fwd, halfL, right, halfW)
	addFace(right, halfW, fwd, halfL)
	addFace(-right, halfW, fwd, halfL)

	-- Corner diagonals from the center catch posts sitting exactly at a corner.
	local diagFR = (fwd + right).Unit
	local diagFL = (fwd - right).Unit
	local diagBR = (right - fwd).Unit
	local diagBL = (-fwd - right).Unit
	table.insert(specs, { offX = 0, offZ = 0, dir = diagFR, reach = diag })
	table.insert(specs, { offX = 0, offZ = 0, dir = diagFL, reach = diag })
	table.insert(specs, { offX = 0, offZ = 0, dir = diagBR, reach = diag })
	table.insert(specs, { offX = 0, offZ = 0, dir = diagBL, reach = diag })

	return specs
end

function WallProbe.probe(
	kartPosition: Vector3,
	yaw: number,
	stats: KartConfigs.Stats,
	rcParams: RaycastParams,
	groundY: number?,
	groundInstance: Instance?
): { Contact }
	local halfL = stats.KartHalfLength
	local halfW = stats.KartHalfWidth
	local specs = buildSpecs(yaw, halfL, halfW)

	-- Two horizontal bands: body center + lower body. The low band sits a
	-- fraction of the half-height below center so short walls (top below the
	-- waist plane) are still crossed by a ray. Use the CHASSIS half-height (Body
	-- part) not the full-model OBB, so a tall antenna/flag/spoiler can't drop the
	-- band onto curb height and start bonking curbs.
	local halfHeightForBand = stats.ChassisHalfHeight or stats.KartHalfHeight
	local lowDrop = math.max(0, halfHeightForBand * LOW_BAND_DROP_FRAC)
	local centerY = kartPosition.Y
	local bandYs = { centerY }
	if lowDrop > 0.3 then
		local lowBandY = centerY - lowDrop
		-- Keep the low band ON the chassis, never below the road: a kart whose
		-- bounding box is tall (flag / antenna inflating KartHalfHeight) could
		-- otherwise drop it underground and probe the floor slab's underside.
		-- groundY is nil while airborne — then the kart is above any floor and
		-- the unclamped lower-body band is correct.
		if groundY then
			lowBandY = math.max(lowBandY, groundY + 0.5)
		end
		if lowBandY < centerY - 0.3 then
			table.insert(bandYs, lowBandY)
		end
	end

	local contacts: { Contact } = {}
	for _, bandY in bandYs do
		for _, spec in specs do
			local origin = Vector3.new(kartPosition.X + spec.offX, bandY, kartPosition.Z + spec.offZ)
			local len = spec.reach + CONTACT_MARGIN
			local result = workspace:Raycast(origin, spec.dir * len, rcParams)
			if result and WallClassify.isWall(result.Normal, result.Instance, groundY)
				and WallClassify.isLocalWall(result.Instance, result.Position, groundY, rcParams)
			then
				table.insert(contacts, {
					position = result.Position,
					normal = result.Normal,
					distance = result.Distance,
					instance = result.Instance,
					direction = spec.dir,
					penetration = math.max(0, spec.reach - result.Distance),
				})
			end
		end
	end
	return contacts
end

-- Two contact normals belong to the same wall if their horizontal directions
-- are within ~32° of each other. Used to collapse the many ray hits a single
-- flat wall now produces (multi-origin probing) back into a count of DISTINCT
-- walls, which is what the slide/corner logic actually wants.
local SAME_WALL_DOT = 0.85

-- Number of distinct walls in a contact set, by clustering horizontal normals.
-- A flat wall (every ray hit shares one normal) -> 1; an inside corner (two
-- faces) -> 2. The integrator keys "single wall vs corner" decisions off this,
-- NOT off the raw hit count (which the dense probe inflates).
function WallProbe.distinctWallCount(contacts: { Contact }): number
	local reps: { Vector3 } = {}
	for _, c in contacts do
		local nx, nz = c.normal.X, c.normal.Z
		local m = math.sqrt(nx * nx + nz * nz)
		if m < 1e-4 then continue end
		nx, nz = nx / m, nz / m
		local matched = false
		for _, r in reps do
			if r.X * nx + r.Z * nz >= SAME_WALL_DOT then
				matched = true
				break
			end
		end
		if not matched then
			table.insert(reps, Vector3.new(nx, 0, nz))
		end
	end
	return #reps
end

-- Sum and normalize contact normals to a single horizontal outward direction.
-- Returns nil if no contacts or the sum degenerates (e.g. wedged between two
-- opposed walls). The second return is the DISTINCT-WALL count (see
-- distinctWallCount) — clustered, not raw hits — so a single flat wall still
-- reads as one wall under the multi-origin probe and the single-wall slide
-- speed-preservation path keeps firing.
function WallProbe.aggregateNormal(contacts: { Contact }): (Vector3?, number)
	local sumX, sumZ = 0, 0
	for _, c in contacts do
		sumX += c.normal.X
		sumZ += c.normal.Z
	end
	local count = WallProbe.distinctWallCount(contacts)
	local mag = math.sqrt(sumX * sumX + sumZ * sumZ)
	if mag < 1e-3 then return nil, count end
	return Vector3.new(sumX / mag, 0, sumZ / mag), count
end

-- Deepest penetration across a contact set (studs). 0 when only grazing.
-- Drives depth-aware depenetration: push out by the real overlap so the kart
-- pops free in one tick instead of crawling out by a fixed sub-stud step.
function WallProbe.maxPenetration(contacts: { Contact }): number
	local m = 0
	for _, c in contacts do
		if c.penetration > m then m = c.penetration end
	end
	return m
end

return WallProbe
