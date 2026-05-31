--!strict
--@title: KartCamera
--@author: wharkk
--@date: 04/29/26
--[[@description:
	Custom MK8DX-style chase camera. Driver-side, no replication.

	Bound via BindToRenderStep at Camera priority. Reads the live
	KartState reference and the kart model's rendered pivot every
	render frame. Writes Camera.CFrame and Camera.FieldOfView. Sets
	CameraType = Scriptable on start; restores Custom on stop and
	resets CameraSubject to the local player's Humanoid.

	Anchor source is kartModel:GetPivot(), not state.position/yaw.
	The visible kart pose is the interpolated pose written by
	KartController's RenderStep handler at Camera.Value - 2 (which
	lerps between prev/curr fixedStep poses based on time-since-
	last-fixedStep), then re-pivoted with tilt by ChassisTilt at
	Camera.Value - 1. Reading the pivot keeps the camera locked to
	whatever the player actually sees, including any rollback
	reconciliation offsets baked into the pose.

	All smoothing uses dt-based exponential lerp:
		alpha = 1 - exp(-dt / tau)
		scalar += (target - scalar) * alpha
	Per-channel time constants tuned for: yaw lag ~150ms, airborne Y
	hold ~600ms, boost FOV fast attack ~60ms, slow ~300ms decay.

	Speed channel and boost channel are independent. speedNorm clamps
	at 1.0; boost adds an additive distance bump and a separate FOV
	spike that stacks on top of the speed-driven FOV.

	Airborne altitude hold: smAnchorY lerps toward kart Y with the
	long tau while not state.onGround, short tau while grounded. The
	kart leaps in the frame on ramps and falls back down without
	dragging the camera vertically.

	Drift framing: while state.drift is true, lateral target is
	slipRatio * DRIFT_LATERAL studs along the camera's right vector,
	where slipRatio = (yaw - velDirAngle) / DriftMaxSlipAngle clamped
	to [-1, 1]. Camera shifts proportionally to slip depth toward the
	side the kart is sliding on. Same time constant as yaw.

	Teleport reset: a single-frame pivot delta larger than
	TELEPORT_THRESHOLD hard-resets every smoothed scalar to its
	current target. Covers fall-out respawns and any controller-side
	hard-snap reconciliation without easing across the gap.

	On character respawn, Roblox flips CameraType back to Custom and
	resets the subject; the local CharacterAdded handler re-asserts
	Scriptable and forces the next step to snap so the camera doesn't
	ease through the spawn-frame transient.

	dt is clamped at math.max(0, dt) at the top of the step. The
	exp lerp formula is mathematically safe at dt = 0 (alpha = 0,
	scalars unchanged) since tau is a frozen non-zero constant; the
	clamp is defense-in-depth against any future engine quirk.

	stats is passed in by KartController at start(). Only two fields
	are read: BaseTopSpeed (for speedNorm normalization) and
	DriftMaxSlipAngle (for slipRatio normalization).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local KartConfigs = require(Kart:WaitForChild("KartConfigs"))
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("MathUtil"))
local CameraFreeLook = require(script.Parent:WaitForChild("CameraFreeLook"))
local InputGather = require(script.Parent:WaitForChild("InputGather"))

local KartCamera = {}

local DEBUG_CAMERA_LOG = false

-- visual tunables. Tuned to feel like MK8DX's default chase: low seat,
-- tight yaw lock, exaggerated drift outside-shift, predictive peek into
-- the turn from steering input, punchy speed/boost FOV.
local TUNE = table.freeze({
	IDLE_DIST = 12,
	-- Pull in slightly at speed (was 15, a pull-BACK) so the kart fills more frame
	-- and the world rushes past closer -- reads faster, not smaller-and-further.
	TOP_DIST = 13,
	BOOST_DIST_BONUS = 3,
	-- Ability float (BalloonBoost / Jump) pulls the camera back and up a
	-- bit so the kart doesn't feel zoomed-in while sailing high overhead.
	FOLLOW_AIR_DIST_BONUS = 8,
	FOLLOW_AIR_HEIGHT_BONUS = 4,

	IDLE_HEIGHT = 7.5,
	-- Drop the camera lower at speed (but not as low as a full Burnout dive) and
	-- ANGLE it down (SPEED_LOOK_DOWN) so you sit a bit up and look along the road as
	-- the ground rushes past -- the angle keeps the road in frame while still giving
	-- near-field ground motion. Reached at surge speed via the speed-feel curve.
	TOP_HEIGHT = 6.5,
	-- Extra downward look that eases in with speed: tilts the camera to look DOWN the
	-- road at high speed (the "leaning over watching it scream away" angle).
	SPEED_LOOK_DOWN = 3.0,

	LOOK_AHEAD = 12,
	LOOK_DOWN_OFFSET = 0.5,

	-- FOV is the single strongest "feels fast" lever: a wider lens at speed
	-- stretches the periphery and rushes it past -- but too wide reads as fisheye
	-- and disorients. 88 at top (from 82) is a clear speed swing that stays
	-- comfortable; the boost spike adds a smooth punch when you floor it.
	IDLE_FOV = 70,
	-- TOP_FOV is reached at the SURGE ceiling (see SPEED_FEEL_CEILING), not base top,
	-- so base top sits a bit under this and shift+boost opens the lens the rest of the
	-- way -- a visible "I'm actually going faster now" at the high end.
	TOP_FOV = 92,
	BOOST_FOV_PEAK = 14,
	-- Speed-feel ceiling: camera framing normalizes against this multiple of base top
	-- speed so it keeps ramping up to surge speed instead of capping at base top.
	SPEED_FEEL_CEILING = 1.2,
	-- Elastic throttle-pull (the "feel the acceleration" effect). While the kart
	-- is GAINING speed, FOV opens by up to ACCEL_FOV_BONUS and the camera eases
	-- back ACCEL_DIST_BONUS studs, then settles once you stop accelerating. Smooth
	-- and low-frequency (NOT a shake). Driven by the speed-vs-lag gap (see below),
	-- not a /dt derivative, so it never spikes; PUNCH_TAU smooths the output.
	ACCEL_FOV_BONUS = 11,
	ACCEL_DIST_BONUS = 4.0,
	-- ACCEL_REF is now the speed-vs-lag GAP (studs/s) that maps to a full punch,
	-- not an acceleration -- LAG_TAU sets how big that gap grows while accelerating.
	ACCEL_REF = 9,
	ACCEL_LAG_TAU = 0.3,
	ACCEL_PUNCH_TAU = 0.18,

	DRIFT_LATERAL = 3.0,
	STEER_LATERAL = 0.6,
	STEER_LOOK_AHEAD_BIAS = 3.0,

	-- Banking: subtle steer bank, moderate drift bank. Both scaled by
	-- speed in the step so low-speed wiggles don't tip the horizon.
	STEER_ROLL = math.rad(3),
	DRIFT_ROLL = math.rad(8),
	ROLL_TAU = 0.24,

	-- Wall-ride: the camera's UP eases toward the ridden wall's normal so the
	-- wall reads as the floor (the kart looks upright in frame instead of
	-- sideways). Eased in/out so entering/leaving a ride banks smoothly.
	WALL_UP_TAU = 0.22,

	-- Pitch follow: when on a ramp the kart's vertical velocity tilts
	-- the camera up/down, so jumps feel like you're looking up the
	-- launch and landings feel like the world drops back in.
	PITCH_FROM_VVEL = 0.012,
	MAX_PITCH = math.rad(22),
	MIN_PITCH = math.rad(-18),
	PITCH_TAU = 0.24,

	-- Landing punch: small downward camera dip on touchdown so impact
	-- registers. Decays out with HEIGHT_TAU.
	LAND_DIP = 1.2,
	LAND_TRIGGER_VVEL = -25,

	-- Tighter follow: lower taus = camera tracks the kart more closely.
	-- Was previously trailing by too much; user reported "camera lags too
	-- much behind". These values keep things smooth without feeling like
	-- the camera is on a rubber band.
	-- Higher = camera eases into turns instead of snapping left/right with the
	-- kart's yaw. 0.08 felt instant/twitchy when cornering; 0.17 keeps it
	-- following but smooth. (Raise more for lazier, lower for tighter.)
	YAW_TAU = 0.17,
	LATERAL_TAU = 0.14,
	STEER_TAU = 0.16,
	DIST_TAU = 0.18,
	HEIGHT_TAU = 0.16,
	FOV_TAU = 0.18,
	BOOST_FOV_ATTACK_TAU = 0.06,
	BOOST_FOV_DECAY_TAU = 0.30,
	AIR_Y_TAU = 0.50,
	GROUND_Y_TAU = 0.08,
	-- VVEL smoothing kept (filters bump-induced single-tick spikes) but
	-- short enough that real ramps still pitch the camera promptly.
	VVEL_TAU = 0.10,

	TELEPORT_THRESHOLD = 30,

	-- GOOFY SPECTACLE: while the kart is being violently spun/flung (TNT
	-- Tumble, BlackHole Vortex; flagged via state.cameraSpectacleUntil), the
	-- camera stops chasing the dizzy kart spin and instead pulls way back + up
	-- into a wide "watch yourself get yeeted" shot, drifts a lazy showcase
	-- orbit, and wobbles a comedic dutch tilt. Reads goofy, never nauseating.
	SPECTACLE_DIST_BONUS = 16,
	SPECTACLE_HEIGHT_BONUS = 10,
	SPECTACLE_FOV_BONUS = 8,
	SPECTACLE_ORBIT_RATE = math.rad(35), -- rad/s lazy showcase orbit (NOT the kart's spin)
	SPECTACLE_ROLL = math.rad(13), -- comedic dutch-tilt amplitude
	SPECTACLE_ROLL_FREQ = 1.6, -- wobble speed (rad/s of the sine)
})

local BIND_NAME = "KartCameraStep"

local kartModel: Model? = nil
local stateRef: Types.KartState? = nil
local statsRef: KartConfigs.Stats? = nil
local respawnConn: RBXScriptConnection? = nil
local savedCameraType: Enum.CameraType? = nil
local freeLook: CameraFreeLook.Handle? = nil
local bound = false

local smYaw = 0
local prevSmYaw = 0
local smDist = 0
local smHeight = 0
local smLateral = 0
local smFov = 0
local smBoostFov = 0
local smAnchorY = 0
local smSteer = 0
local smRoll = 0
local smPitch = 0
local smLandDip = 0
local smVerticalVel = 0
local smUp = Vector3.yAxis
local prevAirborne = false
local lastKartPos = Vector3.zero
-- Elastic throttle-pull: smAccelPunch is a smoothed 0..1 "you are gaining speed"
-- signal. It opens the FOV and pulls the camera back WHILE you accelerate,
-- settling once you reach speed -- so flooring it punches the view instead of
-- sliding smoothly to top with no feedback. smSpeedLag is a slow trailing average
-- of speed; the gap (current - lag) is the gain signal -- NOT a /dt derivative,
-- which amplifies the 60Hz speed steps into spikes (same bug fixed in ChassisTilt).
local smAccelPunch = 0
local smSpeedLag = 0
local initialized = false

local function readSteerInput(): number
	-- Live keyboard intent, not the integrator's smoothed value. Camera
	-- needs to peek into the turn the instant the player presses A/D.
	local snap = InputGather.snapshot()
	return math.clamp(snap.steer, -1, 1)
end

local function alpha(dt: number, tau: number): number
	return 1 - math.exp(-dt / tau)
end

local function findCameraFocusAttachment(model: Model): Attachment?
	local focus = model:FindFirstChild("CameraFocus", true)
		or model:FindFirstChild("CameraFocusAttachment", true)
		or model:FindFirstChild("FocusAttachment", true)
	if focus and focus:IsA("Attachment") then
		return focus
	end
	return nil
end

local function findDriverSeat(model: Model): BasePart?
	local seat = model:FindFirstChild("DriverSeat", true)
	if seat and seat:IsA("BasePart") then
		return seat
	end
	return model:FindFirstChildWhichIsA("VehicleSeat", true)
end

local function resolveOrbitFocus(fallbackPosition: Vector3): Vector3
	local model = kartModel
	local stats = statsRef
	if not model or not model.Parent then
		return fallbackPosition
	end

	local focusAttachment = findCameraFocusAttachment(model)
	if focusAttachment then
		return focusAttachment.WorldPosition
	end

	local primary = model.PrimaryPart
	if primary and primary.Parent then
		if stats then
			return primary.CFrame:PointToWorldSpace(stats.KartCenter)
		end
		return primary.Position
	end

	local driverSeat = findDriverSeat(model)
	if driverSeat then
		return driverSeat.Position
	end

	return model:GetPivot().Position
end

local function readKartPose(): (Vector3, number)
	local m = kartModel :: Model
	local pivot = m:GetPivot()
	local _, kartYaw, _ = pivot:ToOrientation()
	return pivot.Position, kartYaw
end

local function step(dt: number)
	dt = math.max(0, dt)
	local s = stateRef
	local m = kartModel
	local stats = statsRef
	if not s or not m or not m.Parent or not stats then return end

	local cam = Workspace.CurrentCamera
	if not cam then return end

	local kartPos, kartYaw = readKartPose()

	local needsSnap = (not initialized) or ((kartPos - lastKartPos).Magnitude > TUNE.TELEPORT_THRESHOLD)
	lastKartPos = kartPos

	-- Speed fraction drives FOV / distance / height. Normalized against the
	-- boost+sustain CEILING (1.2x base top, ~the surge speed you hit on shift+boost)
	-- instead of base top, so the camera keeps reacting from base top all the way to
	-- surge speed instead of saturating at 1.0 by ~138. The ^1.5 bias pushes most of
	-- the change into the HIGH range -- the old linear ramp was nearly maxed by ~60%
	-- speed, so 80 and 160 looked identical. Now the upper end is where it opens up.
	local speedNorm = math.clamp(math.abs(s.velocity) / (stats.BaseTopSpeed * TUNE.SPEED_FEEL_CEILING), 0, 1) ^ 1.5
	-- Acceleration signal for the elastic throttle-pull. Derivative-FREE: the gap
	-- between current speed and a lagged average of it is positive while gaining,
	-- ~0 at cruise. Only GAINING drives the punch (clamped to 0..1). No /dt, so the
	-- 60Hz speed steps don't spike it (the same vibration bug that hit ChassisTilt).
	local curSpeed = math.abs(s.velocity)
	smSpeedLag = smSpeedLag + (curSpeed - smSpeedLag) * alpha(dt, TUNE.ACCEL_LAG_TAU)
	local speedGain = curSpeed - smSpeedLag
	local accelPunchTarget = math.clamp(speedGain / TUNE.ACCEL_REF, 0, 1)
	local boosting = s.boostTimer > 0
	local drifting = s.drift
	local airborne = not s.onGround
	-- Ability-driven float (BalloonBoost / Jump): pull the camera back +
	-- up so the kart reads from a wider shot instead of zoomed-in up high.
	local followAir = s.cameraFollowAirUntil ~= nil and os.clock() < s.cameraFollowAirUntil
	-- Goofy spectacle while being violently spun/flung (TNT Tumble / BlackHole Vortex).
	local spectacle = s.cameraSpectacleUntil ~= nil and os.clock() < s.cameraSpectacleUntil

	-- Wall-ride: bank the camera's up toward the wall normal so the wall
	-- reads as the floor (kart upright in frame instead of sideways).
	local riding = s.wallRideActive == true and s.wallRideNormal ~= nil
	local targetUp = if riding then (s.wallRideNormal :: Vector3) else Vector3.yAxis
	targetUp = if targetUp.Magnitude > 1e-3 then targetUp.Unit else Vector3.yAxis

	local targetDist = TUNE.IDLE_DIST + (TUNE.TOP_DIST - TUNE.IDLE_DIST) * speedNorm
		+ (if boosting then TUNE.BOOST_DIST_BONUS else 0)
		+ (if followAir then TUNE.FOLLOW_AIR_DIST_BONUS else 0)
		+ (if spectacle then TUNE.SPECTACLE_DIST_BONUS else 0)
	local targetHeight = TUNE.IDLE_HEIGHT + (TUNE.TOP_HEIGHT - TUNE.IDLE_HEIGHT) * speedNorm
		+ (if followAir then TUNE.FOLLOW_AIR_HEIGHT_BONUS else 0)
		+ (if spectacle then TUNE.SPECTACLE_HEIGHT_BONUS else 0)
	local targetFov = TUNE.IDLE_FOV + (TUNE.TOP_FOV - TUNE.IDLE_FOV) * speedNorm
		+ (if spectacle then TUNE.SPECTACLE_FOV_BONUS else 0)
	local targetBoostFov = if boosting then TUNE.BOOST_FOV_PEAK else 0
	local steerInput = readSteerInput()
	local targetLateral
	if drifting then
		-- Camera swings to the OUTSIDE of the drift (opposite the slip)
		-- so the player sees where they're sliding toward — MK8DX feel.
		local slip = MathUtil.shortestArcDelta(s.yaw, s.velDirAngle)
		local slipRatio = math.clamp(slip / stats.DriftMaxSlipAngle, -1, 1)
		targetLateral = -slipRatio * TUNE.DRIFT_LATERAL
	else
		-- While just turning, shift slightly into the turn to peek around
		-- the corner. Scales with speed so low-speed wiggles don't slosh
		-- the camera.
		targetLateral = steerInput * TUNE.STEER_LATERAL * speedNorm
	end
	local targetAnchorY = kartPos.Y

	-- Roll into the turn. Drift dominates; pure steer adds a faint bank.
	local rollSign = if drifting
		then -math.sign(MathUtil.shortestArcDelta(s.yaw, s.velDirAngle))
		else -steerInput
	local rollMagnitude = if drifting then TUNE.DRIFT_ROLL else TUNE.STEER_ROLL * speedNorm
	local targetRoll = rollSign * rollMagnitude
	if spectacle then
		-- Comedic dutch-tilt wobble instead of the drive bank.
		targetRoll = math.sin(os.clock() * TUNE.SPECTACLE_ROLL_FREQ) * TUNE.SPECTACLE_ROLL
	end

	-- Pitch from vertical velocity. Going up a ramp (vvel > 0) tilts the
	-- camera up; falling tilts it down. Smooth the vvel signal first so
	-- single-tick spikes from small surface bumps don't pitch the camera —
	-- only sustained vertical motion (real ramps / jumps) registers.
	smVerticalVel = smVerticalVel + (s.verticalVel - smVerticalVel) * alpha(dt, TUNE.VVEL_TAU)
	local targetPitch = math.clamp(smVerticalVel * TUNE.PITCH_FROM_VVEL, TUNE.MIN_PITCH, TUNE.MAX_PITCH)

	-- Landing punch: kart was airborne with downward velocity, now grounded.
	local justLanded = prevAirborne and (not airborne) and (s.verticalVel <= TUNE.LAND_TRIGGER_VVEL)
	prevAirborne = airborne

	if needsSnap then
		smYaw = kartYaw
		smDist = targetDist
		smHeight = targetHeight
		smFov = targetFov
		smBoostFov = targetBoostFov
		smLateral = targetLateral
		smAnchorY = targetAnchorY
		smSteer = steerInput
		smRoll = targetRoll
		smPitch = targetPitch
		smLandDip = 0
		smVerticalVel = s.verticalVel
		smUp = targetUp
		smAccelPunch = 0
		smSpeedLag = curSpeed
		initialized = true
	else
		-- followAir (computed above) flags the camera to follow altitude
		-- tightly. Without this, the airborne Y-hold meant for ramp hops
		-- leaves the camera grounded while the kart sails overhead.
		local yTau = if airborne and not followAir then TUNE.AIR_Y_TAU else TUNE.GROUND_Y_TAU
		local boostFovTau = if (boosting and smBoostFov < targetBoostFov) then TUNE.BOOST_FOV_ATTACK_TAU else TUNE.BOOST_FOV_DECAY_TAU

		if spectacle then
			-- Don't chase the kart's dizzy spin -- drift a slow showcase orbit
			-- so you watch yourself flail from the outside (goofy, not nauseating).
			smYaw = smYaw + TUNE.SPECTACLE_ORBIT_RATE * dt
		else
			smYaw = smYaw + MathUtil.shortestArcDelta(kartYaw, smYaw) * alpha(dt, TUNE.YAW_TAU)
		end
		smDist = smDist + (targetDist - smDist) * alpha(dt, TUNE.DIST_TAU)
		smHeight = smHeight + (targetHeight - smHeight) * alpha(dt, TUNE.HEIGHT_TAU)
		smFov = smFov + (targetFov - smFov) * alpha(dt, TUNE.FOV_TAU)
		smLateral = smLateral + (targetLateral - smLateral) * alpha(dt, TUNE.LATERAL_TAU)
		smAnchorY = smAnchorY + (targetAnchorY - smAnchorY) * alpha(dt, yTau)
		smBoostFov = smBoostFov + (targetBoostFov - smBoostFov) * alpha(dt, boostFovTau)
		smSteer = smSteer + (steerInput - smSteer) * alpha(dt, TUNE.STEER_TAU)
		smRoll = smRoll + (targetRoll - smRoll) * alpha(dt, TUNE.ROLL_TAU)
		smPitch = smPitch + (targetPitch - smPitch) * alpha(dt, TUNE.PITCH_TAU)
		smUp = smUp:Lerp(targetUp, alpha(dt, TUNE.WALL_UP_TAU))
		smAccelPunch = smAccelPunch + (accelPunchTarget - smAccelPunch) * alpha(dt, TUNE.ACCEL_PUNCH_TAU)
		if justLanded then
			smLandDip = TUNE.LAND_DIP
		end
		smLandDip = smLandDip + (0 - smLandDip) * alpha(dt, TUNE.HEIGHT_TAU)
	end

	-- Kart Body's visual front is its local -X (per Integrator.forwardFromYaw),
	-- not the standard Roblox -Z LookVector. Do not "fix" to (-sin, 0, -cos).
	local forwardDir = Vector3.new(-math.cos(smYaw), 0, math.sin(smYaw))
	local rightDir = Vector3.new(-forwardDir.Z, 0, forwardDir.X)
	local anchorPos = Vector3.new(kartPos.X, smAnchorY, kartPos.Z)
	local cameraPos = anchorPos - forwardDir * (smDist + smAccelPunch * TUNE.ACCEL_DIST_BONUS) + Vector3.yAxis * (smHeight - smLandDip) + rightDir * smLateral
	local lookAt = anchorPos
		+ forwardDir * TUNE.LOOK_AHEAD
		+ rightDir * (smSteer * TUNE.STEER_LOOK_AHEAD_BIAS * speedNorm)
		- Vector3.yAxis * (TUNE.LOOK_DOWN_OFFSET + speedNorm * TUNE.SPEED_LOOK_DOWN)
		+ Vector3.yAxis * (smPitch * TUNE.LOOK_AHEAD)
	local orbitFocus = resolveOrbitFocus(anchorPos)
	local fl = freeLook
	local flBlend = 0
	if fl then
		fl.step(dt)
		flBlend = fl.blend()
		if flBlend > 0 then
			cameraPos = fl.applyOffset(cameraPos, orbitFocus, rightDir)
		end
	end
	local finalLookAt = lookAt:Lerp(orbitFocus, flBlend)

	if DEBUG_CAMERA_LOG then
		print(string.format("[CAMERA] kartYaw=%.4f camYaw=%.4f camYawDelta=%.4f kartPos=(%.2f,%.2f,%.2f) camPos=(%.2f,%.2f,%.2f)",
			kartYaw, smYaw, smYaw - prevSmYaw,
			kartPos.X, kartPos.Y, kartPos.Z,
			cameraPos.X, cameraPos.Y, cameraPos.Z))
	end
	prevSmYaw = smYaw

	-- Bake roll around the camera's own forward axis so banking tips the
	-- horizon without disturbing the look direction. The up hint eases toward
	-- the wall normal during a wall-ride so the horizon rolls onto the wall;
	-- guard against it going parallel to the view direction (degenerate lookAt).
	local upHint = if smUp.Magnitude > 1e-3 then smUp.Unit else Vector3.yAxis
	local viewDir = (finalLookAt - cameraPos)
	if viewDir.Magnitude > 1e-3 and math.abs(viewDir.Unit:Dot(upHint)) > 0.99 then
		upHint = Vector3.yAxis
	end
	cam.CFrame = CFrame.lookAt(cameraPos, finalLookAt, upHint) * CFrame.fromAxisAngle(Vector3.zAxis, smRoll)
	cam.FieldOfView = smFov + smBoostFov + smAccelPunch * TUNE.ACCEL_FOV_BONUS
end

local function onCharacterAdded()
	local cam = Workspace.CurrentCamera
	if cam then
		cam.CameraType = Enum.CameraType.Scriptable
	end
	if freeLook then
		freeLook.detach()
		freeLook = CameraFreeLook.attach()
	end
	initialized = false
end

function KartCamera.start(model: Model, state: Types.KartState, stats: KartConfigs.Stats)
	if bound then
		KartCamera.stop()
	end

	kartModel = model
	stateRef = state
	statsRef = stats
	initialized = false
	lastKartPos = Vector3.zero
	prevSmYaw = 0

	local cam = Workspace.CurrentCamera
	if cam then
		savedCameraType = cam.CameraType
		cam.CameraType = Enum.CameraType.Scriptable
	end

	local localPlayer = Players.LocalPlayer
	if localPlayer then
		respawnConn = localPlayer.CharacterAdded:Connect(onCharacterAdded)
	end
	freeLook = CameraFreeLook.attach()

	RunService:BindToRenderStep(BIND_NAME, Enum.RenderPriority.Camera.Value, step)
	bound = true
end

function KartCamera.stop()
	if bound then
		RunService:UnbindFromRenderStep(BIND_NAME)
		bound = false
	end

	if freeLook then
		freeLook.detach()
		freeLook = nil
	end

	if respawnConn then
		respawnConn:Disconnect()
		respawnConn = nil
	end

	local cam = Workspace.CurrentCamera
	if cam then
		cam.CameraType = savedCameraType or Enum.CameraType.Custom
		local localPlayer = Players.LocalPlayer
		local character = localPlayer and localPlayer.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		cam.CameraSubject = humanoid
	end

	savedCameraType = nil
	kartModel = nil
	stateRef = nil
	statsRef = nil
	initialized = false
end

return KartCamera
