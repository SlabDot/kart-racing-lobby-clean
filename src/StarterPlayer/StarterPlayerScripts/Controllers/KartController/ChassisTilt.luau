--!strict
--@title: ChassisTilt
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Per-kart chassis pitch/roll matching the surface normal under
	the kart. Cosmetic only, no replication; the integrator and the
	snapshot pipeline are untouched.

	Bound on RenderStepped at Camera.Value - 1 so the tilt is realised
	after the kart's pose interpolation binding (Camera.Value - 2)
	writes the yaw-only pivot and before KartCamera samples the
	pivot at Camera.Value.

	Tilt is composed via Body.PivotOffset rather than by overwriting
	the model pivot. The pose interpolation binding writes yaw-only
	each render frame. ChassisTilt sets PivotOffset = tilt:Inverse()
	each render frame and re-calls PivotTo on the model so the new
	offset is realised on the same frame. Net effect:
	  Body.CFrame      = yaw_only * tilt
	  Model:GetPivot() = yaw_only (tilt cancelled by PivotOffset:Inverse)
	so the camera's yaw extraction via ToOrientation stays clean and
	wheels follow Body via Motor6D automatically.

	Local axis convention. The kart's visual forward is local -X
	(matches Integrator.forwardFromYaw and KartCamera). Therefore
	rotation around local X is roll (front-back axis) and rotation
	around local Z is pitch (left-right axis). The composed CFrame
	below is CFrame.Angles(tiltX, 0, tiltZ) where tiltX is roll and
	tiltZ is pitch, NOT the standard CFrame.Angles(pitch, _, roll)
	pairing. Until the kart Body is re-authored to standard -Z
	forward, this convention propagates to every new module.

	Smoothing. Both axes exponential-lerp toward the target with
	TILT_TAU = 0.1, same pattern as WheelAnimator and KartCamera.
	Targets are clamped to MAX_TILT_RAD on each axis to defend
	against near-vertical surfaces.

	Airborne. While not state.onGround, target is 0 on both axes.
	The same TILT_TAU drives ~95% to neutral by 0.3s.

	A degenerate lastGroundNormal (zero vector before the first
	ground sample) is treated as +Y; both targets resolve to 0.

	Instance pattern: attach() returns a Handle whose detach() unbinds
	and resets PivotOffset. Each kart instance gets its own
	BindToRenderStep with a uniquely-numbered name. Idempotent detach.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("MathUtil"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))

local ChassisTilt = {}

local DEBUG_TILT_LOG = false

local TILT_TAU = 0.1
local MAX_TILT_RAD = math.rad(35)

-- Chassis bank INTO a powerslide. ~0.55x at tier 0 rising to ~1.0x at tier 3,
-- added on top of the ground tilt and clamped to MAX_TILT_RAD. Cosmetic only --
-- sells the handbrake drift as a committed carve. Multiplied by driftDir; flip
-- this sign if the kart leans out of the slide instead of into it.
local DRIFT_LEAN_RAD = math.rad(14)

-- Acceleration weight-shift. The chassis pitches by up to MAX_ACCEL_PITCH_RAD --
-- nose UP while gaining speed (squat), nose DOWN while braking (dive). Driven by
-- the gap between current speed and a LAGGED average of it (speedDelta), NOT a raw
-- per-tick derivative: dividing a 60Hz-stepped velocity by dt amplifies the steps
-- into a vibration at launch/stop. speedDelta is + when gaining, - when braking,
-- ~0 when cruising, and inherently smooth. Flip ACCEL_PITCH_GAIN's sign if it
-- dives on throttle instead of squatting.
local ACCEL_PITCH_GAIN = 0.011       -- rad per (stud/s) of speed-vs-lag gap
local ACCEL_PITCH_LAG_TAU = 0.35     -- how slowly the lagged speed trails current
local MAX_ACCEL_PITCH_RAD = math.rad(7)
local ACCEL_PITCH_TAU = 0.12         -- output smoothing on the pitch itself

-- Rev / burnout shimmy (CTR-style). While state.revActive, the chassis fishtails:
-- the YAW wiggle pivots around the FRONT axle so the nose stays planted and the
-- REAR swings side-to-side, plus a little engine-torque nose-up bounce. Goes
-- through PivotOffset so the kart shakes but the camera stays locked on clean yaw.
-- Eased in/out by REV_BLEND_TAU so it doesn't snap.
-- Burnout sway: while revving, the REAR sweeps slowly+WIDE left-right (nose planted
-- via the front pivot) and the body LEANS into each swing -- a car held on the brake
-- straining to launch. Strong and deliberate, not a fast jiggle. The slow frequency
-- keeps it a sway, the wide amplitude + roll lean give it weight. Pitch bounce OFF.
local REV_YAW_AMP = math.rad(7)      -- how far the rear sweeps each way (front-pivot amplifies)
local REV_ROLL_AMP = math.rad(5)     -- body bank/lean synced with the sweep (weight)
local REV_PITCH_AMP = math.rad(0)    -- engine-torque bounce (off: bobbed the nose)
local REV_FREQ = 1.2                 -- Hz: slow deliberate sway, ~0.8s per cycle
local REV_BLEND_TAU = 0.1
-- Where the wiggle pivots, as a fraction of the body half-length forward of
-- center: 1.0 = front edge (nose planted, full rear swing), 0 = center (both ends
-- swing). Forward is local -X (project convention).
local REV_PIVOT_FRACTION = 1.0

-- BalloonBoost: rear-mounted balloons lift the back of the kart, so the
-- chassis pitches nose-down for the float. Positive tiltZ = nose-down
-- (an uphill ramp produces negative tiltZ = nose-up, so this is the
-- opposite sign). Overrides the airborne neutral target while the
-- balloon window is live AND the kart is off the ground (so a kart that
-- lands mid-float immediately settles back onto the surface tilt instead
-- of sitting nose-down on the floor).
local BALLOON_TILT_RAD = math.rad(22)

-- Liveliness layered on the base nose-down tilt while floating, so the
-- kart reads as buoyant instead of a rigid fixed angle:
--   ROCK   : a gentle idle pitch+roll wobble on two desynced frequencies.
--   BANK   : roll INTO turns, scaled by yaw rate.
--   VPITCH : eases nose-UP while rising and nose-DOWN while sinking, so
--            the launch arc and descent feel weighted.
-- Signs are easy to flip if a direction reads wrong in playtest.
local TWO_PI = math.pi * 2
local BALLOON_ROCK_PITCH_RAD = math.rad(4)
local BALLOON_ROCK_ROLL_RAD = math.rad(6)
local BALLOON_ROCK_FREQ_A = 0.55 -- Hz
local BALLOON_ROCK_FREQ_B = 0.8
local BALLOON_BANK_PER_YAWRATE = 0.45 -- roll (rad) per rad/s of yaw change
local BALLOON_BANK_MAX_RAD = math.rad(18)
local BALLOON_VPITCH_PER_SPEED = math.rad(0.4) -- pitch (rad) per stud/s of vertical velocity
local BALLOON_VPITCH_MAX_RAD = math.rad(14)

-- Jump trick flip (Jump ability). While state.jumpTrickUntil is live AND the
-- kart is airborne, the chassis whips a full Mario-style trick and lands
-- upright. The AXIS is chosen by Jump to match the leap direction
-- (state.jumpFlipPitchDir = somersault, state.jumpFlipRollDir = barrel roll) --
-- exactly one is non-zero so it's always a clean single-axis spin, never a
-- tumble. Time-driven (not smoothed) for a clean full rotation; FLIP_DURATION
-- must stay < the hop's airtime so it finishes before touchdown.
local FLIP_DURATION = 0.85 -- seconds for the whole flip (< hop airtime ~1.45s)
local FLIP_COUNT = 1 -- one clean rotation
local FLIP_DIR = 1 -- fallback somersault direction if Jump didn't set an axis

-- Wall-ride roll. While state.wallRideActive (Integrator), the chassis rotates
-- so its UP becomes the wall's outward normal — the kart lays onto the wall and
-- the wall reads as its floor. This is a FULL rotation (≈90° on a vertical
-- wall), so it bypasses the small-angle pitch/roll decomposition the ground
-- tilt uses and applies the world rotation directly via PivotOffset (same
-- mechanism as the jump flip). Eased in/out by wallBlend so entering/leaving a
-- ride rolls smoothly instead of snapping. Purely cosmetic; the integrator
-- already clings + glides (own kart) and the position replicates to spectators.
local WALL_ROLL_TAU = 0.12

local nextHandleId = 0

export type Handle = {
	detach: () -> (),
}

local alphaFn = MathUtil.expAlpha

function ChassisTilt.attach(kartModel: Model, state: Types.KartState): Handle
	nextHandleId = nextHandleId + 1
	local bindName = "KartChassisTiltStep_" .. nextHandleId

	local body = kartModel:FindFirstChild("Body") :: BasePart?
	if not body then
		warn("[ChassisTilt] No Body in kartModel, tilt disabled")
		return { detach = function() end }
	end

	body.PivotOffset = CFrame.identity
	-- Front-axle pivot point for the rev fishtail (Body-local; forward is -X).
	local revPivot = Vector3.new(-(body.Size.X / 2) * REV_PIVOT_FRACTION, 0, 0)
	local trove = ModuleUtils.Trove.new()
	trove:Add(function()
		if body and body.Parent then
			body.PivotOffset = CFrame.identity
		end
	end)

	local currentTiltX = 0
	local currentTiltZ = 0
	local prevYaw = state.yaw
	-- Weight-shift state: the chassis squats nose-up under acceleration and dives
	-- nose-down under braking. smVelLag is a slow trailing average of the speed;
	-- the gap (current - lag) drives the pitch without a noisy /dt derivative.
	-- This is what makes driving STRAIGHT feel alive instead of a static prop.
	local smVelLag = state.velocity
	local smAccelPitch = 0
	local revBlend = 0
	-- Accumulated sway phase so the frequency can ramp with revCharge without the
	-- phase jumps a sin(t * varyingFreq) would cause.
	local revPhase = 0
	local bound = true
	local trickActive = false
	local trickStart = 0
	-- Drift+Nitro spin state (cosmetic yaw pirouette).
	local spinActive = false
	local spinStart = 0
	local spinTotal = 1
	-- Wall-ride roll state. wallBlend eases 0→1 while riding; lastWallNormal is
	-- held through the blend-out so we keep rolling against the right face after
	-- wallRideNormal clears on detach.
	local wallBlend = 0
	local lastWallNormal = Vector3.yAxis

	local function step(dt: number)
		dt = math.max(0, dt)
		if not bound or not kartModel.Parent or not body then return end

		-- Weight-shift signal (applied in the grounded branch). Derivative-FREE:
		-- the lagged speed trails current speed, and the gap between them is the
		-- "am I gaining or losing speed" cue -- smooth at launch/stop where a raw
		-- /dt derivative vibrated. Updated every frame so it stays continuous
		-- through the flip / wall-ride early-returns below.
		smVelLag = smVelLag + (state.velocity - smVelLag) * alphaFn(dt, ACCEL_PITCH_LAG_TAU)
		local speedDelta = state.velocity - smVelLag
		local accelPitchTarget = math.clamp(-speedDelta * ACCEL_PITCH_GAIN, -MAX_ACCEL_PITCH_RAD, MAX_ACCEL_PITCH_RAD)
		smAccelPitch = smAccelPitch + (accelPitchTarget - smAccelPitch) * alphaFn(dt, ACCEL_PITCH_TAU)

		-- Rev/burnout shimmy blend. Eased every frame (continuous through the early
		-- returns) and applied to the final PivotOffset further down.
		local revTarget = if state.revActive then 1 else 0
		revBlend = revBlend + (revTarget - revBlend) * alphaFn(dt, REV_BLEND_TAU)

		-- Jump trick flip: while the flip window is live and we're airborne,
		-- drive a full somersault directly (time-based, not smoothed) and land
		-- upright. Overrides the normal surface tilt for its duration.
		local flipping = state.jumpTrickUntil ~= nil
			and os.clock() < (state.jumpTrickUntil :: number)
			and not state.onGround
		if flipping then
			if not trickActive then
				trickActive = true
				trickStart = os.clock()
			end
			local progress = math.clamp((os.clock() - trickStart) / FLIP_DURATION, 0, 1)
			if progress < 1 then
				-- smoothstep so it whips over and settles cleanly at upright.
				local eased = progress * progress * (3 - 2 * progress)
				-- Axis chosen by Jump to match the leap (one is non-zero), so it
				-- somersaults OR barrel-rolls, never both. Fallback: forward flip.
				local pitchDir = state.jumpFlipPitchDir or FLIP_DIR
				local rollDir = state.jumpFlipRollDir or 0
				if (state.jumpFlipPitchDir or 0) == 0 and (state.jumpFlipRollDir or 0) == 0 then
					pitchDir = FLIP_DIR -- nothing set: default somersault
				end
				local turn = eased * (TWO_PI * FLIP_COUNT)
				local flip = pitchDir * turn
				local roll = rollDir * turn
				-- Both end on a full multiple of 2pi, so it lands upright. Keep
				-- the smoothed tilt parked at neutral so resuming after the flip
				-- doesn't snap.
				currentTiltX = 0
				currentTiltZ = 0
				local currentPivot = kartModel:GetPivot()
				body.PivotOffset = CFrame.Angles(roll, 0, flip):Inverse()
				kartModel:PivotTo(currentPivot)
				return
			end
		else
			trickActive = false
		end

		-- Drift+Nitro spin: a cosmetic full-yaw pirouette (driftSpinTurns turns over
		-- its window) while the boost rockets you forward. Like the jump flip but
		-- around Y, and it works grounded. PivotOffset spins the body while GetPivot
		-- stays clean yaw, so the camera doesn't whirl with it.
		local spinning = state.driftSpinUntil ~= nil
			and os.clock() < (state.driftSpinUntil :: number)
		if spinning then
			if not spinActive then
				spinActive = true
				spinStart = os.clock()
				spinTotal = math.max(0.05, (state.driftSpinUntil :: number) - spinStart)
			end
			local progress = math.clamp((os.clock() - spinStart) / spinTotal, 0, 1)
			if progress < 1 then
				-- Ease so it whirls fast then settles cleanly at a whole-turn count.
				local eased = progress * progress * (3 - 2 * progress)
				local turns = state.driftSpinTurns or 2
				local dir = state.driftSpinDir or 1
				local spinYaw = dir * eased * TWO_PI * turns
				currentTiltX = 0
				currentTiltZ = 0
				local currentPivot = kartModel:GetPivot()
				body.PivotOffset = CFrame.Angles(0, spinYaw, 0):Inverse()
				kartModel:PivotTo(currentPivot)
				return
			end
		else
			spinActive = false
		end

		-- Wall-ride roll: lay the chassis onto the wall (up → wall normal).
		-- Runs before the ground/air tilt and takes over while the blend is live.
		local riding = state.wallRideActive == true and state.wallRideNormal ~= nil
		if riding then
			lastWallNormal = state.wallRideNormal :: Vector3
		end
		local wallTarget = if riding then 1 else 0
		wallBlend = wallBlend + (wallTarget - wallBlend) * alphaFn(dt, WALL_ROLL_TAU)
		if wallBlend > 1e-3 then
			local N = lastWallNormal
			if N.Magnitude > 1e-3 then
				N = N.Unit
				local up0 = Vector3.yAxis
				local axis = up0:Cross(N)
				local axisMag = axis.Magnitude
				if axisMag > 1e-4 then
					-- Minimal rotation world-up → N, scaled by the blend so it
					-- rolls on/off smoothly (blend 0 = identity = upright).
					local angle = math.acos(math.clamp(up0:Dot(N), -1, 1)) * wallBlend
					local Rworld = CFrame.fromAxisAngle(axis / axisMag, angle)
					local currentPivot = kartModel:GetPivot()
					local yawRot = currentPivot - currentPivot.Position
					-- PivotOffset math (see header): Body.CFrame = pivot * offset:Inverse(),
					-- so to land Body rotation = Rworld * yawRot we set offset to the
					-- inverse of the yaw-local form of Rworld.
					local localR = yawRot:Inverse() * Rworld * yawRot
					body.PivotOffset = localR:Inverse()
					kartModel:PivotTo(currentPivot)
					-- Park the smoothed ground tilt at neutral so resuming after the
					-- ride doesn't snap from a stale value.
					currentTiltX = 0
					currentTiltZ = 0
					return
				end
			end
		end

		local normal = state.lastGroundNormal
		if normal.Magnitude < 1e-3 then
			normal = Vector3.yAxis
		end

		local forwardWorld = MathUtil.forwardFromYaw(state.yaw)
		local rightWorld = Vector3.new(-forwardWorld.Z, 0, forwardWorld.X)

		-- Yaw rate (rad/s) for the in-air bank, wrapped to the short arc.
		local dYaw = state.yaw - prevYaw
		if dYaw > math.pi then
			dYaw -= TWO_PI
		elseif dYaw < -math.pi then
			dYaw += TWO_PI
		end
		prevYaw = state.yaw
		local yawRate = if dt > 1e-4 then dYaw / dt else 0

		local targetTiltX: number
		local targetTiltZ: number
		local ballooning = state.balloonTiltUntil ~= nil
			and os.clock() < state.balloonTiltUntil
			and not state.onGround
		if ballooning then
			-- Base nose-down + buoyant rock + bank into turns + a float
			-- pitch that noses up while rising and down while sinking.
			local now = os.clock()
			local rockPitch = math.sin(now * BALLOON_ROCK_FREQ_A * TWO_PI) * BALLOON_ROCK_PITCH_RAD
			local rockRoll = math.sin(now * BALLOON_ROCK_FREQ_B * TWO_PI + 1.0) * BALLOON_ROCK_ROLL_RAD
			local bank = math.clamp(yawRate * BALLOON_BANK_PER_YAWRATE, -BALLOON_BANK_MAX_RAD, BALLOON_BANK_MAX_RAD)
			local vVel = state.verticalVel or 0
			local vPitch = math.clamp(-vVel * BALLOON_VPITCH_PER_SPEED, -BALLOON_VPITCH_MAX_RAD, BALLOON_VPITCH_MAX_RAD)
			targetTiltZ = BALLOON_TILT_RAD + rockPitch + vPitch
			targetTiltX = rockRoll + bank
		elseif state.onGround then
			targetTiltZ = math.asin(math.clamp(forwardWorld:Dot(normal), -1, 1))
			targetTiltX = -math.asin(math.clamp(rightWorld:Dot(normal), -1, 1))
			-- Lean INTO the powerslide: bank the chassis toward the drift so the
			-- handbrake slide reads as a hard, committed carve (MK feel) instead of
			-- a flat skid. Scales with charge tier so a long, hot drift leans harder.
			-- Eased by TILT_TAU below. Flip DRIFT_LEAN_RAD's sign if it banks wrong.
			if state.drift and state.driftDir ~= 0 then
				local tierF = 0.55 + 0.15 * math.clamp(state.driftTier or 0, 0, 3)
				targetTiltX = targetTiltX + state.driftDir * DRIFT_LEAN_RAD * tierF
			end
			targetTiltX = math.clamp(targetTiltX, -MAX_TILT_RAD, MAX_TILT_RAD)
			-- Acceleration weight-shift: squat on throttle, dive on brake.
			targetTiltZ = targetTiltZ + smAccelPitch
			targetTiltZ = math.clamp(targetTiltZ, -MAX_TILT_RAD, MAX_TILT_RAD)
		else
			targetTiltX = 0
			targetTiltZ = 0
		end

		local a = alphaFn(dt, TILT_TAU)
		currentTiltX = currentTiltX + (targetTiltX - currentTiltX) * a
		currentTiltZ = currentTiltZ + (targetTiltZ - currentTiltZ) * a

		if DEBUG_TILT_LOG then
			print(string.format("[TILT] tiltX=%.4f tiltZ=%.4f rotMag=%.4f onGround=%s",
				currentTiltX, currentTiltZ,
				math.sqrt(currentTiltX * currentTiltX + currentTiltZ * currentTiltZ),
				tostring(state.onGround)))
		end

		-- Rev fishtail: the yaw wobble pivots around the FRONT axle (revPivot) so the
		-- nose stays put and the rear swings; plus an engine-torque nose-up bounce.
		-- Scaled by the eased blend. Composed so the camera (GetPivot) stays clean.
		local rot = CFrame.Angles(currentTiltX, 0, currentTiltZ)
		if revBlend > 1e-3 then
			-- Wind-up: the sway ARC (width) starts tiny and grows big as the burnout
			-- charges; the speed picks up more gently. So it begins as a small tight
			-- shimmy and blooms into a wide committed sway. Phase is integrated so the
			-- speeding-up doesn't jump.
			local charge = state.revCharge or 0
			local ampScale = 0.15 + 0.85 * charge   -- arc: small -> big
			local freqScale = 0.5 + 0.5 * charge    -- speed: gentle ramp
			revPhase = revPhase + REV_FREQ * freqScale * TWO_PI * dt
			local osc = math.sin(revPhase)
			local revYaw = osc * REV_YAW_AMP * revBlend * ampScale
			local revRoll = osc * REV_ROLL_AMP * revBlend * ampScale   -- body leans into the swing
			local revBounce = math.abs(osc) * REV_PITCH_AMP * revBlend
			-- Pivot the ENTIRE rev rotation (yaw + roll) about the front point, so the
			-- nose is a fixed anchor and only the rear swings/banks -- maximally stable
			-- front. translate-to-front -> rev rotation -> translate back.
			local revRot = CFrame.Angles(revRoll, revYaw, 0)
			local aboutFront = CFrame.new(revPivot) * revRot * CFrame.new(-revPivot)
			rot = CFrame.Angles(currentTiltX, 0, currentTiltZ - revBounce) * aboutFront
		end

		local currentPivot = kartModel:GetPivot()
		body.PivotOffset = rot:Inverse()
		kartModel:PivotTo(currentPivot)
	end

	trove:BindToRenderStep(bindName, Enum.RenderPriority.Camera.Value - 1, step)

	local function detach()
		if not bound then return end
		bound = false
		trove:Clean()
	end

	return { detach = detach }
end

return ChassisTilt
