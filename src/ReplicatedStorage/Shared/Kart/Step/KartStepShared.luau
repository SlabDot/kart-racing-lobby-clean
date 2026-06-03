--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: KartStepShared
--[[@description:
	Shared constants, tuning and helper functions for the kart integrator's
	per-tick step. Factored out of Integrator so the grounded and airborne
	branches can each live in their own module (GroundedStep / AirborneStep)
	while Integrator keeps only the top-of-step bookkeeping, branch dispatch and
	post-step finalization. Everything here is exactly what it was inline in
	Integrator -- same values, same logic -- just addressable from three files.

	The branch modules require this and alias the bits they use to bare locals,
	so their (byte-exact) bodies reference the same names they did inline.
]]

local CollectionService = game:GetService("CollectionService")

local MathUtil = require(script.Parent.Parent.MathUtil)
local Wallcast = require(script.Parent.Parent.Wall.Wallcast)
local WallClassify = require(script.Parent.Parent.Wall.WallClassify)
local WallProbe = require(script.Parent.Parent.Wall.WallProbe)
local Steering = require(script.Parent.Parent.Steering)
local DebugFlags = require(script.Parent.Parent.DebugFlags)
local Types = require(script.Parent.Parent.Types)

local M = {}

-- Re-exported requires (so the branch modules pull everything from one place).
M.CollectionService = CollectionService
M.MathUtil = MathUtil
M.Wallcast = Wallcast
M.WallClassify = WallClassify
M.WallProbe = WallProbe
M.Steering = Steering
M.DebugFlags = DebugFlags
M.forwardFromYaw = MathUtil.forwardFromYaw

-- Tuning / tags (unchanged values).
M.CEILING_FLOOR_NORMAL_Y = 0.7
M.SEAM_NORMAL_Y_DELTA = 0.01
M.MOTION_FALLBACK_MIN_MAG = 1e-3
M.KART_PROBE_TAG = WallClassify.KART_PROBE_TAG
M.RAMP_TAG = WallClassify.RAMP_TAG
M.WALL_RIDE_TAG = "WallRide"
M.WALL_RIDE_GRACE_TICKS = 8
M.WALL_FOLLOW_ALPHA = 0.5
M.STEER_RESPONSE_RATE = 9.0
M.SPIN_STEER_MULT = 1.6
M.ACCEL_LAUNCH_MULT = 1.6
M.ACCEL_TOP_MULT = 0.5
M.DEBUG_ATTRIBUTE = "KartGroundDebug"

function M.groundDebugEnabled(): boolean
	return DebugFlags.read("PHASE_LOG") or workspace:GetAttribute(M.DEBUG_ATTRIBUTE) == true
end

function M.wallRideLogEnabled(): boolean
	return workspace:GetAttribute("Kart_WallRideLog") == true
end

function M.logOverlapStuck(
	context: string,
	state: Types.KartState,
	surface: Types.SurfaceInfo,
	parts: { BasePart }
)
	if not DebugFlags.read("OVERLAP_LOG") then return end
	warn(string.format("[Integrator] %s: overlap loop exhausted, kart still in overlap", context))
	local n = surface.groundNormal or Vector3.zero
	local names = {}
	for _, p in parts do
		table.insert(names, p.Name)
	end
	print(string.format(
		"[OVERLAP-STUCK] context=%s drift=%s pos=(%.2f,%.2f,%.2f) yaw=%.3f normal=(%.3f,%.3f,%.3f) parts(%d)=[%s]",
		context, tostring(state.drift),
		state.position.X, state.position.Y, state.position.Z,
		state.yaw,
		n.X, n.Y, n.Z,
		#parts,
		table.concat(names, ",")
	))
end

-- Sum-then-normalize the outward direction across a set of WallProbe.Contact
-- entries. Used by overlap-push loops as the direction to nudge the kart.
function M.pushDirFromContacts(contacts, fallbackDir: Vector3): Vector3
	local sumX, sumZ = 0, 0
	for _, c in contacts do
		sumX += c.normal.X
		sumZ += c.normal.Z
	end
	local mag = math.sqrt(sumX * sumX + sumZ * sumZ)
	if mag < 1e-3 then return fallbackDir end
	return Vector3.new(sumX / mag, 0, sumZ / mag)
end

-- Decide whether to drop a sweep hit. For ramp-tagged hits, slope-top
-- contacts drop only when motion is aligned with the slope's horizontal
-- axis. For everything else, the shared drive-angle threshold decides.
function M.shouldDropSweepHit(instance: BasePart?, planeNormal: Vector3, motionVec: Vector3, kartY: number): boolean
	if instance and CollectionService:HasTag(instance, M.RAMP_TAG) then
		if WallClassify.isWallNormal(planeNormal) then
			return false
		end
		local slopeHoriz = Vector3.new(planeNormal.X, 0, planeNormal.Z)
		if slopeHoriz.Magnitude < 1e-3 then
			return true
		end
		local motionHoriz = Vector3.new(motionVec.X, 0, motionVec.Z)
		if motionHoriz.Magnitude < 1e-3 then
			return true
		end
		local alignment = math.abs(motionHoriz.Unit:Dot(slopeHoriz.Unit))
		return alignment > 0.5
	end
	-- Drop if NOT a wall (normal angle + height).
	return not WallClassify.isWall(planeNormal, instance, kartY)
end

return M
