--!strict
-- @title Abilities.Util.Targeting
-- Targeting/detection primitives. Quadrants (XZ): front ±45°, right 45-135°, behind >±135°, left −45..−135°.
-- Kart visual front = Body local -X; mounts use +X (RightVector) outward; math is XZ-only so ramp pitch never culls.

local Karts = require(script.Parent:WaitForChild("Karts"))
local MatchScene = require(game:GetService("ReplicatedStorage"):WaitForChild("Scripts"):WaitForChild("MatchScene"))

local Targeting = {}

export type Direction = "front" | "behind" | "left" | "right"

export type Classification = {
	direction: Direction,
	-- Signed degrees: 0 = ahead, +right, ±180 = behind, -left.
	angleDeg: number,
	-- Flat (XZ) distance between bodies, studs.
	distance: number,
	hasLineOfSight: boolean,
	ally: boolean,
}

export type FindOpts = {
	abilityId: string?,
	-- Override the auto-resolved forward vector (will be flattened).
	forwardOverride: Vector3?,
	-- Range band [min, max] in studs. min defaults to 0.
	minStuds: number?,
	maxStuds: number,
	-- Which quadrants count. Nil = all four.
	directions: { Direction }?,
	-- Half-angle gate of forward: 90 = 180° half-space, 45 = 90° cone, 30 = 60° cone.
	coneHalfAngleDeg: number?,
	requireLineOfSight: boolean?,
	-- "enemy" (default — friendly fire is off) / "ally" / "any".
	allyFilter: ("ally" | "enemy" | "any")?,
	-- Cap result count after sort. Nil = unlimited.
	limit: number?,
	-- Predicate after all filters, before distance sort. Return true to keep.
	filter: ((kart: Model, body: BasePart, classification: Classification) -> boolean)?,
}

export type Target = {
	kart: Model,
	body: BasePart,
	classification: Classification,
}

local function flattenUnit(v: Vector3): Vector3?
	local flat = Vector3.new(v.X, 0, v.Z)
	if flat.Magnitude < 1e-3 then return nil end
	return flat.Unit
end

-- Resolve horizontal forward: override > mount > body -X.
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
	-- Facing from the authoritative transform (server: sim yaw; client: live Body), not the raw part
	-- -- the server no longer moves the physical Body. `body` is kept for the caller's nil guard.
	local cf = Karts.getCFrame(activator) or body.CFrame
	return flattenUnit(-cf.RightVector)
end

-- atan2(rightDot, frontDot) → [-180°, 180°]. 0 = ahead, +right, -left, ±180 = behind.
local function angleFromForward(relUnit: Vector3, fwd: Vector3): number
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

-- Horizontal line-of-sight, excluding workspace.Karts. Endpoints lifted so the ray doesn't
-- graze the road/ramp on banked turns and falsely report a wall.
local LOS_LIFT_STUDS = 3
function Targeting.lineOfSight(fromPos: Vector3, toPos: Vector3): boolean
	-- Exclude the whole scene world (all karts + their VFX) so only static walls block LoS.
	local sceneRoot = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	local rcp = RaycastParams.new()
	rcp.FilterType = Enum.RaycastFilterType.Exclude
	rcp.IgnoreWater = true
	rcp.FilterDescendantsInstances = if sceneRoot then { sceneRoot } else {}
	local lifted = Vector3.new(0, LOS_LIFT_STUDS, 0)
	local from = fromPos + lifted
	local to = toPos + lifted
	local delta = to - from
	if delta.Magnitude < 1e-3 then return true end
	local result = workspace:Raycast(from, delta, rcp)
	return result == nil
end

-- Classify a target vs the activator. Nil if a body is missing or forward is degenerate.
function Targeting.classify(
	activator: Model,
	target: Model,
	abilityId: string?,
	forwardOverride: Vector3?
): Classification?
	local actBody = Karts.getBody(activator)
	local tgtBody = Karts.getBody(target)
	if not (actBody and tgtBody) then return nil end
	local actPos = Karts.getPos(activator)
	local tgtPos = Karts.getPos(target)
	if not (actPos and tgtPos) then return nil end
	local fwd = resolveForward(activator, actBody, abilityId, forwardOverride)
	if not fwd then return nil end

	local rel = tgtPos - actPos
	local relFlat = Vector3.new(rel.X, 0, rel.Z)
	local distance = relFlat.Magnitude
	-- Co-located: treat as front so callers don't get nil.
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
		hasLineOfSight = Targeting.lineOfSight(actPos, tgtPos),
		ally = Karts.areAllies(activator, target),
	}
end

-- Opponents matching `opts`, nearest first.
function Targeting.findAll(activator: Model, opts: FindOpts): { Target }
	local actBody = Karts.getBody(activator)
	if not actBody then return {} end
	local actPos = Karts.getPos(activator)
	if not actPos then return {} end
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
	local allyFilter = opts.allyFilter or "enemy"
	local requireLoS = opts.requireLineOfSight == true

	local results: { Target } = {}
	for _, opp in Karts.opponents(ownerId :: number, nil, allyFilter ~= "enemy", allyFilter ~= "enemy") do
		local rel = opp.pos - actPos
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
			hasLoS = Targeting.lineOfSight(actPos, opp.pos)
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
		for i = #results, limit + 1, -1 do
			results[i] = nil
		end
	end
	return results
end

-- Closest match, nil if none.
function Targeting.find(activator: Model, opts: FindOpts): Target?
	return Targeting.findAll(activator, opts)[1]
end

-- Backwards-compat half-space (180°) "in front" pick. Prefer find/findAll.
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

-- SPHERE/AoE anchored to a POINT, not a kart's forward (Shockwave/BlackHole/magnet fields).
export type SphereOpts = {
	origin: Vector3,
	radius: number,
	-- Skip this kart (usually the activator's OwnerUserId).
	excludeOwnerId: number?,
	requireLineOfSight: boolean?,
	-- LoS measured from here when required. Defaults to `origin`.
	losFromPos: Vector3?,
	-- Classify ally/enemy against this kart. Defaults to excludeOwnerId's kart.
	allyKart: Model?,
	-- "enemy" (default — friendly fire is off) / "ally" / "any".
	allyFilter: ("ally" | "enemy" | "any")?,
	filter: ((kart: Model, body: BasePart) -> boolean)?,
}

export type SphereHit = {
	kart: Model,
	body: BasePart,
	-- Flat XZ distance from origin, studs.
	distance: number,
	-- Only set when a caster kart could be resolved (allyKart or excludeOwnerId).
	ally: boolean?,
}

-- Karts within `radius` of `origin` (flat XZ), nearest first.
function Targeting.findInSphere(opts: SphereOpts): { SphereHit }
	local radius = opts.radius
	if not radius or radius <= 0 then return {} end

	local origin = opts.origin
	local excludeId = opts.excludeOwnerId
	local allyFilter = opts.allyFilter or "enemy"
	local requireLoS = opts.requireLineOfSight == true
	local losFrom = opts.losFromPos or origin
	-- Match-layer anchor: only hit karts on the caster's layer (allyKart or the excluded owner).
	-- Doubles as the team anchor, so an AoE that only passed excludeOwnerId still spares allies.
	local anchorKart = opts.allyKart or (if excludeId then Karts.findByOwner(excludeId) else nil)

	local out: { SphereHit } = {}
	for _, m in MatchScene.eachKart() do
		local oid = m:GetAttribute("OwnerUserId")
		if typeof(oid) ~= "number" then continue end
		if excludeId and (oid :: number) == excludeId then continue end
		if not Karts.sameLayer(m, anchorKart) then continue end
		local body = Karts.getBody(m)
		if not body then continue end
		local pos = Karts.getPos(m)
		if not pos then continue end
		if Karts.isCloaked(m) then continue end
		if allyFilter == "enemy" and Karts.isImmune(m) then continue end

		local rel = pos - origin
		local distance = Vector3.new(rel.X, 0, rel.Z).Magnitude
		if distance > radius then continue end

		local ally: boolean? = nil
		if anchorKart then
			ally = Karts.areAllies(anchorKart, m)
			if allyFilter == "ally" and not ally then continue end
			if allyFilter == "enemy" and ally then continue end
		end

		if requireLoS and not Targeting.lineOfSight(losFrom, pos) then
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

-- AoE centered on the activator's body, excluding themselves. `extra` overrides defaults.
function Targeting.findSphereAroundActivator(
	activator: Model,
	radius: number,
	extra: SphereOpts?
): { SphereHit }
	local pos = Karts.getPos(activator)
	if not pos then return {} end
	local ownerId = activator:GetAttribute("OwnerUserId")
	local opts: SphereOpts = {
		origin = pos,
		radius = radius,
		excludeOwnerId = if typeof(ownerId) == "number" then ownerId :: number else nil,
		losFromPos = pos,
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

-- Anchor-point cone: like findInSphere but candidates must sit within `forward`'s half-angle.
export type ConeFromOpts = {
	origin: Vector3,
	-- Cone direction, flattened to XZ.
	forward: Vector3,
	halfAngleDeg: number,
	minStuds: number?,
	maxStuds: number,
	excludeOwnerId: number?,
	requireLineOfSight: boolean?,
	-- LoS measured from here when required. Defaults to `origin`.
	losFromPos: Vector3?,
	allyKart: Model?,
	-- "enemy" (default — friendly fire is off) / "ally" / "any".
	allyFilter: ("ally" | "enemy" | "any")?,
	filter: ((kart: Model, body: BasePart) -> boolean)?,
}

function Targeting.findInConeFrom(opts: ConeFromOpts): { SphereHit }
	local maxStuds = opts.maxStuds
	if not maxStuds or maxStuds <= 0 then return {} end
	local fwd = flattenUnit(opts.forward)
	if not fwd then return {} end

	local origin = opts.origin
	local minStuds = opts.minStuds or 0
	local halfAngle = opts.halfAngleDeg
	local excludeId = opts.excludeOwnerId
	local allyFilter = opts.allyFilter or "enemy"
	local requireLoS = opts.requireLineOfSight == true
	local losFrom = opts.losFromPos or origin
	-- Match-layer anchor: only hit karts on the caster's layer (allyKart or the excluded owner).
	-- Doubles as the team anchor, so a cone that only passed excludeOwnerId still spares allies.
	local anchorKart = opts.allyKart or (if excludeId then Karts.findByOwner(excludeId) else nil)

	local out: { SphereHit } = {}
	for _, m in MatchScene.eachKart() do
		local oid = m:GetAttribute("OwnerUserId")
		if typeof(oid) ~= "number" then continue end
		if excludeId and (oid :: number) == excludeId then continue end
		if not Karts.sameLayer(m, anchorKart) then continue end
		local body = Karts.getBody(m)
		if not body then continue end
		local pos = Karts.getPos(m)
		if not pos then continue end
		if Karts.isCloaked(m) then continue end
		if allyFilter == "enemy" and Karts.isImmune(m) then continue end

		local rel = pos - origin
		local relFlat = Vector3.new(rel.X, 0, rel.Z)
		local distance = relFlat.Magnitude
		if distance < minStuds or distance > maxStuds then continue end

		if distance >= 1e-3 then
			local angleDeg = angleFromForward(relFlat / distance, fwd)
			if math.abs(angleDeg) > halfAngle then continue end
		end
		-- Co-located: always inside the cone.

		local ally: boolean? = nil
		if anchorKart then
			ally = Karts.areAllies(anchorKart, m)
			if allyFilter == "ally" and not ally then continue end
			if allyFilter == "enemy" and ally then continue end
		end

		if requireLoS and not Targeting.lineOfSight(losFrom, pos) then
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

-- TARGET LOCK: server CanActivate stamps the chosen target on the activator's Model;
-- client OnActivated reads it back instead of re-picking (avoids replication-lag
-- disagreement). Keyed by abilityId.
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
