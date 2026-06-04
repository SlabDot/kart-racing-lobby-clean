--!strict
--@title: Wallcast
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Forward wall sweep + overlap test for the kart's body volume.

	sweep: Blockcast of a yaw-aligned box that matches the welded
	_overlapProbe's footprint, so the swept volume rotates with the
	kart -- broadside contact registers across the long side, head-on
	contact across the narrow front. The probe's Size and its body-
	local offset are read from CURRENT_PROBE / CURRENT_PROBE_LOCAL
	(cached in setCurrentKart), so sweep inherits whatever probe shape
	KartService.spawnKart built for this kart -- no separate stats
	indirection. The probe's Y band starts at the Body part's bottom,
	which keeps the sweep box's underside above floor seams; micro-
	bumps in the ground slip under instead of registering as vertical
	walls. Forward axis (local -X) matches Integrator's convention.

	overlap: each kart owns its own _overlapProbe parented under the
	kart model, permanently welded to the body via a WeldConstraint
	created at spawn (KartService.spawnKart). The probe is sized and
	positioned via the kart Model's bounding box and Body Y size at
	spawn, so the weld captures the rootPart->probe offset once and
	the probe rides any future PivotTo at that offset for free. No
	per-step weld retargeting, no per-step Size reassignment.

	Whether ramps are detected by the probe is controlled by the
	"Probes" vs "Ramps" collision-group pair in PhysicsService.

	setCurrentKart(body, probe) caches body/model/probe references
	plus the probe's body-local offset, so sweep can position its
	Blockcast at the probe's center wherever the kart is being
	tested. No physics state touched.
]]

local Types = require(script.Parent.Parent.Types)
local KartConfigs = require(script.Parent.Parent.KartConfigs)
local MathUtil = require(script.Parent.Parent.MathUtil)
local DebugFlags = require(script.Parent.Parent.DebugFlags)
local WallClassify = require(script.Parent.WallClassify)

-- Debug flags read live from DebugFlags ("Kart_WALLHIT_LOG",
-- "Kart_OVERLAP_LOG" workspace attributes). Both default off when the
-- attribute is absent, matching the previous hardcoded false semantics.

local Wallcast = {}

local CURRENT_BODY: BasePart? = nil
local CURRENT_MODEL: Model? = nil
local CURRENT_PROBE: BasePart? = nil
local CURRENT_PROBE_LOCAL: Vector3 = Vector3.zero

local function buildBodyCFrame(position: Vector3, yaw: number): CFrame
	return CFrame.new(position) * CFrame.fromOrientation(0, yaw, 0)
end

local function buildProbeCFrame(position: Vector3, yaw: number): CFrame
	local offset = MathUtil.yawRotate(CURRENT_PROBE_LOCAL, yaw)
	return CFrame.new(position + offset) * CFrame.fromOrientation(0, yaw, 0)
end

function Wallcast.setCurrentKart(body: BasePart, probe: BasePart)
	if not body.Parent or not probe.Parent then
		return
	end
	local model = body.Parent
	if not model:IsA("Model") then
		return
	end
	CURRENT_BODY = body
	CURRENT_MODEL = model
	CURRENT_PROBE = probe
	-- Body-local probe-center offset. Constant (the weld is permanent),
	-- but recapture each setCurrentKart in case the spawn order
	-- changed.
	CURRENT_PROBE_LOCAL = body.CFrame:ToObjectSpace(probe.CFrame).Position
end

function Wallcast.sweep(
	position: Vector3,
	yaw: number,
	motionVec: Vector3,
	stats: KartConfigs.Stats,
	rcParams: RaycastParams,
	groundY: number?,
	groundInstance: Instance?
): Types.WallHit
	if motionVec.Magnitude < 1e-4 then
		return { hit = false, distance = 0, planeNormal = Vector3.zero, instance = nil }
	end

	-- Yaw-oriented Blockcast against the welded probe's footprint. Rotating
	-- the kart rotates the swept volume, so the kart's long axis blocks walls
	-- when broadside and its narrow front clears tight gaps — same envelope
	-- the visible body presents.
	local probe = CURRENT_PROBE
	local size: Vector3
	local cframe: CFrame
	if probe and probe.Parent then
		size = probe.Size
		cframe = buildProbeCFrame(position, yaw)
	else
		-- Fallback for unit tests / unbound callers.
		size = Vector3.new(stats.KartHalfLength * 2, stats.KartHalfHeight * 2, stats.KartHalfWidth * 2)
		local offset = MathUtil.yawRotate(stats.KartCenter, yaw)
		cframe = CFrame.new(position + offset) * CFrame.fromOrientation(0, yaw, 0)
	end
	local result = workspace:Blockcast(cframe, size, motionVec, rcParams)

	-- Reject hits that aren't walls (drivable normal OR too short). The
	-- height check (part top must rise >=WALL_MIN_HEIGHT_ABOVE_GROUND above
	-- the kart's ground level) means low curbs / speed bumps are driven
	-- over, not bonked. groundY comes from the caller's surface query;
	-- nil (unbound / unit-test callers) skips the height check. ALSO drop
	-- Roblox "fake walls" — collision-hull facets on the drive surface whose
	-- geometry doesn't actually reach step height here (isLocalWall), instance-
	-- agnostic so multi-part / mesh / terrain roads all work.
	if result and (
		not WallClassify.isWall(result.Normal, result.Instance, groundY)
		or not WallClassify.isLocalWall(result.Instance, result.Position, groundY, rcParams)
	) then
		result = nil
	end

	if result then
		if DebugFlags.read("WALLHIT_LOG") then
			local hitInst = result.Instance
			print(string.format("[WALLHIT] instance=%s shape=%s planeNormal=(%.2f, %.2f, %.2f) approachDir=(%.2f, %.2f, %.2f) motionMag=%.2f",
				hitInst and hitInst.Name or "<nil>",
				tostring(hitInst and hitInst:IsA("Part") and hitInst.Shape or "n/a"),
				result.Normal.X, result.Normal.Y, result.Normal.Z,
				motionVec.Unit.X, motionVec.Unit.Y, motionVec.Unit.Z,
				motionVec.Magnitude))
		end
		return { hit = true, distance = result.Distance, planeNormal = result.Normal, instance = result.Instance }
	end
	return { hit = false, distance = 0, planeNormal = Vector3.zero, instance = nil }
end

function Wallcast.overlap(
	position: Vector3,
	yaw: number,
	stats: KartConfigs.Stats,
	overlapParams: OverlapParams,
	ignoreInstance: Instance?
): { BasePart }
	local probe = CURRENT_PROBE
	local model = CURRENT_MODEL
	if not probe or not probe.Parent or not model or not model.Parent then
		return {}
	end
	-- PivotTo moves the rootPart to (position, yaw); the welded probe
	-- already sits at its spawn-time offset and rides along atomically.
	-- Client cosmetics may set Body.PivotOffset for visual chassis tilt;
	-- overlap queries must ignore that or the local collision volume tilts
	-- into ramps/ground while the server still simulates yaw-only.
	local body = CURRENT_BODY
	local oldPivotOffset = if body and body.Parent then body.PivotOffset else CFrame.identity
	if body and body.Parent then
		body.PivotOffset = CFrame.identity
	end
	model:PivotTo(buildBodyCFrame(position, yaw))
	local hits = workspace:GetPartsInPart(probe, overlapParams)
	if body and body.Parent then
		body.PivotOffset = oldPivotOffset
	end
	local result = {}
	for _, part in hits do
		if part == probe then
			continue
		end
		if part == ignoreInstance then
			continue
		end
		table.insert(result, part)
		if DebugFlags.read("OVERLAP_LOG") then
			print(string.format("[OVERLAP] instance=%s shape=%s kartPos=(%.1f, %.1f, %.1f) partPos=(%.1f, %.1f, %.1f) partSize=(%.1f, %.1f, %.1f)",
				part.Name,
				tostring(part:IsA("Part") and part.Shape or "n/a"),
				position.X, position.Y, position.Z,
				part.Position.X, part.Position.Y, part.Position.Z,
				part.Size.X, part.Size.Y, part.Size.Z))
		end
	end
	return result
end

return Wallcast