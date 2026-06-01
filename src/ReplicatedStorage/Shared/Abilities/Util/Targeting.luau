--!strict
-- @title Abilities.Util.Targeting
--[[
	Shared targeting / detection primitives for kart abilities.

	Layers, smallest to largest:
	  * lineOfSight(a, b)             — raycast, karts ignored
	  * classify(activator, target)   — direction quadrant + distance + LoS + ally flag
	  * findAll(activator, opts)      — every opponent that matches; sorted nearest first
	  * find(activator, opts)         — convenience for "closest match"
	  * findInCone(activator, opts)   — backwards-compat half-space (180°) "in front" pick

	Plus a server↔client target-lock channel:
	  * stampLockedTarget / getLockedTarget / clearLockedTarget

	Direction quadrants (relative to the activator's forward axis,
	flattened to the XZ plane):
	  * front  — ±45° around forward
	  * right  — 45° to 135°
	  * behind — beyond ±135°
	  * left   — −45° to −135°
	Abilities pick which directions they care about (or use the angle
	directly with `coneHalfAngleDeg` for tighter custom cones).

	Conventions (mirrored from Magnetizer + KartCamera):
	  * Kart visual front = Body's local -X axis.
	  * Per-ability mount attachments use their own +X (RightVector) as
	    the "outward" / forward direction so artists can rotate the
	    attachment in Studio to set ability facing without code.
	  * All directional math is XZ-plane only — ramp pitch never culls
	    a target the player can clearly see ahead of them.
]]

local Karts = require(script.Parent:WaitForChild("Karts"))

local Targeting = {}

export type Direction = "front" | "behind" | "left" | "right"

-- Classification of one kart relative to the activator.
export type Classification = {
	-- Quadrant the target sits in (front/behind/left/right).
	direction: Direction,
	-- Signed angle in degrees: 0 = dead ahead, +right, ±180 = behind,
	-- -left. Use this for tighter custom cones than the four quadrants.
	angleDeg: number,
	-- Flat (XZ) distance between bodies, studs.
	distance: number,
	-- True if no non-kart instance blocks the straight line.
	hasLineOfSight: boolean,
	-- Karts.areAllies — same TeamId, neither FFA.
	ally: boolean,
}

export type FindOpts = {
	-- Used to look up the activator's per-ability mount attachment
	-- (Karts.getMount). Falls back to body's -X if no mount.
	abilityId: string?,
	-- Override the auto-resolved forward vector (will be flattened).
	forwardOverride: Vector3?,
	-- Range band [min, max] in studs. min defaults to 0.
	minStuds: number?,
	maxStuds: number,
	-- Which direction quadrants count. Nil = all four.
	directions: { Direction }?,
	-- Tighter angular gate: only include targets within this half-angle
	-- of the forward axis. Use with directions={"front"} for a narrow
	-- cone, or alone for a single arc that ignores quadrant boundaries.
	-- Half-angle: 90 = 180° full half-space, 45 = 90° cone, 30 = 60° cone.
	coneHalfAngleDeg: number?,
	-- If true, only include targets with no walls between us. Default off.
	requireLineOfSight: boolean?,
	-- "ally" / "enemy" / "any" (default).
	allyFilter: ("ally" | "enemy" | "any")?,
	-- Optional cap on result count after sort. Nil = unlimited.
	limit: number?,
	-- Custom predicate, applied after all other filters and before
	-- distance sort. Return true to keep the target.
	filter: ((kart: Model, body: BasePart, classification: Classification) -> boolean)?,
}

export type Target = {
	kart: Model,
	body: BasePart,
	classification: Classification,
}

-- =======================================================================
-- INTERNALS
-- =======================================================================

local function flattenUnit(v: Vector3): Vector3?
	local flat = Vector3.new(v.X, 0, v.Z)
	if flat.Magnitude < 1e-3 then return nil end
	return flat.Unit
end

-- Resolve activator's horizontal "forward". Override > mount > body -X.
local function resolveForward(activator: Model, body: BasePart, abilityId: string?, override: Vector3?): Vector3?
	if override then
		local f = flattenUnit(override)
		if f then return f end
	end
	if abilityId then
		local mount = Karts.getMount(activator, abilityId)
		if mount then
			local f = flattenUnit(mount.WorldCFrame.RightVector)
			if f then return f end
		end
	end
	return flattenUnit(-body.CFrame.RightVector)
end

-- atan2(rightDot, frontDot) → [-180°, 180°]. 0 = ahead, +right, -left,
-- ±180 = behind.
local function angleFromForward(relUnit: Vector3, fwd: Vector3): number
	-- right = up × forward → (fwd.Z, 0, -fwd.X). When fwd=(0,0,1), right=(1,0,0). ✓
	local right = Vector3.new(fwd.Z, 0, -fwd.X)
	local frontDot = relUnit:Dot(fwd)
	local rightDot = relUnit:Dot(right)
	return math.deg(math.atan2(rightDot, frontDot))
end

local function quadrantFromAngle(angleDeg: number): Direction
	local a = math.abs(angleDeg)
	if a <= 45 then return "front" end
	if a >= 135 then return "behind" end
	return if angleDeg > 0 then "right" else "left"
end

-- =======================================================================
-- PUBLIC API
-- =======================================================================

-- Pure-horizontal line-of-sight: raycast excluding workspace.Karts so
-- neither participant's own parts block the ray. Permissive when the
-- karts folder is missing (mid-load).
--
-- Both endpoints are LIFTED a few studs above the body so the ray
-- doesn't catch the road / ramp surface on banked turns or slight
-- elevation differences — that's what made allies more than ~3 studs
-- ahead get falsely rejected: the body-to-body ray would graze the
-- track and report a "wall in the way" hit.
local LOS_LIFT_STUDS = 3
function Targeting.lineOfSight(fromPos: Vector3, toPos: Vector3): boolean
	local kartsFolder = workspace:FindFirstChild("Karts")
	local rcp = RaycastParams.new()
	rcp.FilterType = Enum.RaycastFilterType.Exclude
	rcp.IgnoreWater = true
	rcp.FilterDescendantsInstances = if kartsFolder then { kartsFolder } else {}
	local lifted = Vector3.new(0, LOS_LIFT_STUDS, 0)
	local from = fromPos + lifted
	local to = toPos + lifted
	local delta = to - from
	if delta.Magnitude < 1e-3 then return true end
	local result = workspace:Raycast(from, delta, rcp)
	return result == nil
end

-- Classify a single target relative to the activator. Nil only when
-- either body is missing or the activator's forward is degenerate
-- (pointing straight up/down, no horizontal component).
function Targeting.classify(
	activator: Model,
	target: Model,
	abilityId: string?,
	forwardOverride: Vector3?
): Classification?
	local actBody = Karts.getBody(activator)
	local tgtBody = Karts.getBody(target)
	if not (actBody and tgtBody) then return nil end
	local fwd = resolveForward(activator, actBody, abilityId, forwardOverride)
	if not fwd then return nil end

	local rel = tgtBody.Position - actBody.Position
	local relFlat = Vector3.new(rel.X, 0, rel.Z)
	local distance = relFlat.Magnitude
	-- Co-located: arbitrary direction, treat as front so callers don't
	-- get nil-back. LoS trivially true at zero distance.
	if distance < 1e-3 then
		return {
			direction = "front",
			angleDeg = 0,
			distance = 0,
			hasLineOfSight = true,
			ally = Karts.areAllies(activator, target),
		}
	end
	local relUnit = relFlat / distance
	local angleDeg = angleFromForward(relUnit, fwd)
	return {
		direction = quadrantFromAngle(angleDeg),
		angleDeg = angleDeg,
		distance = distance,
		hasLineOfSight = Targeting.lineOfSight(actBody.Position, tgtBody.Position),
		ally = Karts.areAllies(activator, target),
	}
end

-- Every opponent matching `opts`, sorted nearest first. Empty array
-- on degenerate input (no body, no forward, no karts folder).
function Targeting.findAll(activator: Model, opts: FindOpts): { Target }
	local actBody = Karts.getBody(activator)
	if not actBody then return {} end
	local fwd = resolveForward(activator, actBody, opts.abilityId, opts.forwardOverride)
	if not fwd then return {} end
	local ownerId = activator:GetAttribute("OwnerUserId")
	if typeof(ownerId) ~= "number" then return {} end

	local minStuds = opts.minStuds or 0
	local maxStuds = opts.maxStuds
	local dirSet: { [Direction]: boolean }? = nil
	if opts.directions then
		dirSet = {}
		for _, d in opts.directions do (dirSet :: any)[d] = true end
	end
	local coneHalfDeg = opts.coneHalfAngleDeg
	local allyFilter = opts.allyFilter or "any"
	local requireLoS = opts.requireLineOfSight == true

	local results: { Target } = {}
	for _, opp in Karts.opponents(ownerId :: number) do
		local rel = opp.body.Position - actBody.Position
		local relFlat = Vector3.new(rel.X, 0, rel.Z)
		local distance = relFlat.Magnitude
		if distance < minStuds or distance > maxStuds then continue end

		local angleDeg: number
		local direction: Direction
		if distance < 1e-3 then
			angleDeg = 0
			direction = "front"
		else
			angleDeg = angleFromForward(relFlat / distance, fwd)
			direction = quadrantFromAngle(angleDeg)
		end
		if dirSet and not (dirSet :: any)[direction] then continue end
		if coneHalfDeg and math.abs(angleDeg) > coneHalfDeg then continue end

		local ally = Karts.areAllies(activator, opp.kart)
		if allyFilter == "ally" and not ally then continue end
		if allyFilter == "enemy" and ally then continue end

		-- LoS is the most expensive check, do it last.
		local hasLoS = true
		if requireLoS then
			hasLoS = Targeting.lineOfSight(actBody.Position, opp.body.Position)
			if not hasLoS then continue end
		end

		local classification: Classification = {
			direction = direction,
			angleDeg = angleDeg,
			distance = distance,
			hasLineOfSight = hasLoS,
			ally = ally,
		}
		if opts.filter and not opts.filter(opp.kart, opp.body, classification) then
			continue
		end

		table.insert(results, {
			kart = opp.kart,
			body = opp.body,
			classification = classification,
		})
	end
	table.sort(results, function(a, b)
		return a.classification.distance < b.classification.distance
	end)
	local limit = opts.limit
	if limit and limit >= 0 and #results > limit then
		-- Truncate to top-N closest.
		for i = #results, limit + 1, -1 do
			results[i] = nil
		end
	end
	return results
end

-- Convenience: closest match, nil if none.
function Targeting.find(activator: Model, opts: FindOpts): Target?
	return Targeting.findAll(activator, opts)[1]
end

-- Backwards-compat: half-space (180°) "in front" pick that Magnetizer
-- originally used. `findInCone` is preserved so existing call sites
-- keep compiling; new abilities should prefer `find` / `findAll`.
export type ConeOpts = {
	abilityId: string,
	minStuds: number,
	maxStuds: number,
	lineOfSight: boolean?,
	forwardOverride: Vector3?,
}

export type ConeTarget = {
	kart: Model,
	body: BasePart,
	dist: number,
	ally: boolean,
}

function Targeting.findInCone(activator: Model, opts: ConeOpts): ConeTarget?
	local r = Targeting.find(activator, {
		abilityId = opts.abilityId,
		minStuds = opts.minStuds,
		maxStuds = opts.maxStuds,
		coneHalfAngleDeg = 90,  -- ±90° = full forward half-space
		requireLineOfSight = opts.lineOfSight,
		forwardOverride = opts.forwardOverride,
	})
	if not r then return nil end
	return {
		kart = r.kart,
		body = r.body,
		dist = r.classification.distance,
		ally = r.classification.ally,
	}
end

-- =======================================================================
-- SPHERE / AOE DETECTION
-- =======================================================================
-- Anchored to a POINT, not a kart's forward. For Shockwave / BlackHole
-- / magnet field type abilities where everyone in radius matters and
-- there's no "in front of me" axis.

export type SphereOpts = {
	origin: Vector3,
	radius: number,
	-- Skip this kart (usually the activator's OwnerUserId).
	excludeOwnerId: number?,
	requireLineOfSight: boolean?,
	-- LoS is measured from this point if requireLineOfSight = true.
	-- Defaults to `origin`.
	losFromPos: Vector3?,
	-- If set, classify ally/enemy against this kart.
	allyKart: Model?,
	allyFilter: ("ally" | "enemy" | "any")?,
	-- Custom predicate, applied after range/ally/LoS filters and before
	-- distance sort.
	filter: ((kart: Model, body: BasePart) -> boolean)?,
}

export type SphereHit = {
	kart: Model,
	body: BasePart,
	-- Flat XZ distance from origin to body, studs.
	distance: number,
	-- Only set when allyKart was provided.
	ally: boolean?,
}

-- Every kart within `radius` studs of `origin` (flat XZ), sorted
-- nearest first. Empty array on missing karts folder or radius <= 0.
function Targeting.findInSphere(opts: SphereOpts): { SphereHit }
	local radius = opts.radius
	if not radius or radius <= 0 then return {} end
	local kartsFolder = workspace:FindFirstChild("Karts")
	if not kartsFolder then return {} end

	local origin = opts.origin
	local excludeId = opts.excludeOwnerId
	local allyKart = opts.allyKart
	local allyFilter = opts.allyFilter or "any"
	local requireLoS = opts.requireLineOfSight == true
	local losFrom = opts.losFromPos or origin

	local out: { SphereHit } = {}
	for _, m in kartsFolder:GetChildren() do
		if not m:IsA("Model") then continue end
		local oid = m:GetAttribute("OwnerUserId")
		if typeof(oid) ~= "number" then continue end
		if excludeId and (oid :: number) == excludeId then continue end
		local body = Karts.getBody(m)
		if not body then continue end
		if Karts.isCloaked(m) then continue end -- untargetable while cloaked

		local rel = body.Position - origin
		local distance = Vector3.new(rel.X, 0, rel.Z).Magnitude
		if distance > radius then continue end

		local ally: boolean? = nil
		if allyKart then
			ally = Karts.areAllies(allyKart, m)
			if allyFilter == "ally" and not ally then continue end
			if allyFilter == "enemy" and ally then continue end
		end

		if requireLoS and not Targeting.lineOfSight(losFrom, body.Position) then
			continue
		end

		if opts.filter and not opts.filter(m, body) then continue end

		table.insert(out, {
			kart = m,
			body = body,
			distance = distance,
			ally = ally,
		})
	end
	table.sort(out, function(a, b) return a.distance < b.distance end)
	return out
end

-- Common case: AoE centered on the activator's body, excluding the
-- activator themselves. `extra` fields override the defaults.
function Targeting.findSphereAroundActivator(
	activator: Model,
	radius: number,
	extra: SphereOpts?
): { SphereHit }
	local body = Karts.getBody(activator)
	if not body then return {} end
	local ownerId = activator:GetAttribute("OwnerUserId")
	local opts: SphereOpts = {
		origin = body.Position,
		radius = radius,
		excludeOwnerId = if typeof(ownerId) == "number" then ownerId :: number else nil,
		losFromPos = body.Position,
		allyKart = activator,
	}
	if extra then
		if extra.origin then opts.origin = extra.origin end
		if extra.radius then opts.radius = extra.radius end
		if extra.excludeOwnerId ~= nil then opts.excludeOwnerId = extra.excludeOwnerId end
		if extra.requireLineOfSight ~= nil then opts.requireLineOfSight = extra.requireLineOfSight end
		if extra.losFromPos then opts.losFromPos = extra.losFromPos end
		if extra.allyKart ~= nil then opts.allyKart = extra.allyKart end
		if extra.allyFilter then opts.allyFilter = extra.allyFilter end
		if extra.filter then opts.filter = extra.filter end
	end
	return Targeting.findInSphere(opts)
end

-- =======================================================================
-- ANCHOR-POINT CONE
-- =======================================================================
-- Same shape as findInSphere but the candidate must sit within the
-- half-angle of `forward`. For wave-front AoE (Shockwave 90° forward
-- arc from the activator's nose, etc).

export type ConeFromOpts = {
	origin: Vector3,
	-- Direction the cone points. Will be flattened to XZ.
	forward: Vector3,
	halfAngleDeg: number,
	minStuds: number?,
	maxStuds: number,
	excludeOwnerId: number?,
	requireLineOfSight: boolean?,
	-- LoS is measured from this point if requireLineOfSight = true.
	-- Defaults to `origin`.
	losFromPos: Vector3?,
	allyKart: Model?,
	allyFilter: ("ally" | "enemy" | "any")?,
	filter: ((kart: Model, body: BasePart) -> boolean)?,
}

function Targeting.findInConeFrom(opts: ConeFromOpts): { SphereHit }
	local maxStuds = opts.maxStuds
	if not maxStuds or maxStuds <= 0 then return {} end
	local fwd = flattenUnit(opts.forward)
	if not fwd then return {} end
	local kartsFolder = workspace:FindFirstChild("Karts")
	if not kartsFolder then return {} end

	local origin = opts.origin
	local minStuds = opts.minStuds or 0
	local halfAngle = opts.halfAngleDeg
	local excludeId = opts.excludeOwnerId
	local allyKart = opts.allyKart
	local allyFilter = opts.allyFilter or "any"
	local requireLoS = opts.requireLineOfSight == true
	local losFrom = opts.losFromPos or origin

	local out: { SphereHit } = {}
	for _, m in kartsFolder:GetChildren() do
		if not m:IsA("Model") then continue end
		local oid = m:GetAttribute("OwnerUserId")
		if typeof(oid) ~= "number" then continue end
		if excludeId and (oid :: number) == excludeId then continue end
		local body = Karts.getBody(m)
		if not body then continue end
		if Karts.isCloaked(m) then continue end -- untargetable while cloaked

		local rel = body.Position - origin
		local relFlat = Vector3.new(rel.X, 0, rel.Z)
		local distance = relFlat.Magnitude
		if distance < minStuds or distance > maxStuds then continue end

		if distance >= 1e-3 then
			local angleDeg = angleFromForward(relFlat / distance, fwd)
			if math.abs(angleDeg) > halfAngle then continue end
		end
		-- Co-located: always inside the cone.

		local ally: boolean? = nil
		if allyKart then
			ally = Karts.areAllies(allyKart, m)
			if allyFilter == "ally" and not ally then continue end
			if allyFilter == "enemy" and ally then continue end
		end

		if requireLoS and not Targeting.lineOfSight(losFrom, body.Position) then
			continue
		end

		if opts.filter and not opts.filter(m, body) then continue end

		table.insert(out, {
			kart = m,
			body = body,
			distance = distance,
			ally = ally,
		})
	end
	table.sort(out, function(a, b) return a.distance < b.distance end)
	return out
end

-- =======================================================================
-- TARGET LOCK CHANNEL
-- =======================================================================
-- Server-side CanActivate stamps the chosen target on the activator's
-- Model; client-side OnActivated reads it back instead of re-picking
-- (avoids server/client disagreement from replication lag). Keyed by
-- abilityId so two abilities don't clobber each other.

local function attrName(abilityId: string): string
	return "LockedTarget_" .. abilityId
end

function Targeting.stampLockedTarget(activator: Model, abilityId: string, target: Model)
	local id = target:GetAttribute("OwnerUserId")
	if typeof(id) ~= "number" then return end
	activator:SetAttribute(attrName(abilityId), id)
end

function Targeting.getLockedTarget(activator: Model, abilityId: string): Model?
	local id = activator:GetAttribute(attrName(abilityId))
	if typeof(id) ~= "number" then return nil end
	local target = Karts.findByOwner(id :: number)
	-- A lock stamped before the target cloaked must not resolve — re-validate.
	if target and Karts.isCloaked(target) then return nil end
	return target
end

function Targeting.clearLockedTarget(activator: Model, abilityId: string)
	activator:SetAttribute(attrName(abilityId), nil)
end

return Targeting
