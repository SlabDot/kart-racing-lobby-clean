--!strict
--@title: ChassisTilt
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Per-kart chassis pitch/roll matching the surface normal. Cosmetic only, no
	replication. ONE binding at Camera.Value - 1 steps every attached kart and then moves
	them all in a single BulkMoveTo, after the pose interpolation binding (Camera.Value - 2)
	writes yaw-only and before KartCamera samples at Camera.Value.

	Tilt is composed via Body.PivotOffset, not by overwriting the model pivot:
	PivotOffset = tilt:Inverse() then PivotTo each frame, so Body.CFrame = yaw * tilt
	while Model:GetPivot() = yaw (tilt cancelled) -- camera yaw extraction stays clean,
	wheels follow Body via Motor6D.

	GOTCHA -- axis convention: visual forward is local -X, so local X is roll and
	local Z is pitch. The composed CFrame.Angles(tiltX, 0, tiltZ) is (roll, _, pitch),
	NOT the standard (pitch, _, roll). Propagates to every module until Body is
	re-authored to standard -Z forward.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local LiveAttr = require(Kart:WaitForChild("Util"):WaitForChild("LiveAttr"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local getLocalFocusPosition = Import("RemoteKartView_FocusPosition")
local Log = Import("Scripts/Log")

local ChassisTilt = {}

-- LIVE FEEL KNOBS. Every tilt number below is a code constant, so dialling how the kart leans used to
-- mean edit -> sync -> restart for each guess. These read a workspace attribute of the same name and
-- fall back to the constant when it is unset, so feel can be tuned in a running session the way the
-- suspension already is (Kart_Susp*). LiveAttr caches off a change signal, so the render step for
-- every visible kart pays a table lookup rather than an attribute read.
local feel = LiveAttr.num

-- workspace.Kart_TiltLog. Was a hardcoded false, so the attribute existed and did nothing.
local function debugTiltLog(): boolean
	return LiveAttr.bool("Kart_TiltLog", false)
end

-- LOD throttle. Distance from the local viewer -> tilt-recompute interval (seconds; 0 = every
-- frame). This throttles the tilt MATH only: a throttled frame still re-applies the last tilt to
-- the freshly interpolated base pose, so the kart keeps MOVING every frame at any distance.
-- (Skipping the write too is what made distant karts step 4-8 frames at a time.) A stale tilt is
-- invisible past 250 studs; a stale position is not. The own kart (neverThrottle) never throttles.
local CHASSIS_LOD_TIERS: { { dist: number, interval: number } } = {
	{ dist = 250, interval = 0 },            -- <=250 studs: every frame
	{ dist = 450, interval = 1 / 30 },       -- 30Hz
	{ dist = math.huge, interval = 1 / 15 }, -- 15Hz -- distant background karts
}
local CHASSIS_LOD_CHECK_INTERVAL = 0.25

local function intervalForDistance(d: number): number
	for _, tier in CHASSIS_LOD_TIERS do
		if d <= tier.dist then
			return tier.interval
		end
	end
	return 1 / 5
end

-- For a RAW normal: the legacy per-tick plane fit, and every remote kart (whose normal is this
-- viewer's own 4-wheel sample, taken at GROUND_SAMPLE_INTERVAL). This is the only smoothing those
-- get, so it has to outlast the gap between samples or the body traces a staircase.
local TILT_TAU = 0.1
-- For a PRE-SMOOTHED normal (state.tiltPreSmoothed): sim-suspension already produces a smooth,
-- spring-shaped tilt in lastGroundNormal, so this layer follows it almost 1:1 -- extra smoothing
-- here just re-lags the tilt (felt as "the kart doesn't tilt fast enough going up a ramp"). Tune
-- ramp responsiveness via Kart_SuspFrequency, not this.
local TILT_TAU_CLEAN = 0.025
-- Grounded<->airborne is a real tilt discontinuity (surface lean -> level -> new surface lean), so the
-- fast clean tau SNAPS it. Ease the transitions instead: on takeoff let the nose settle to level over the
-- arc; after touchdown ease into the landing surface for a short window. Steady grounded driving still
-- uses the responsive clean tau, so ramp tilt tracks 1:1 (no re-lag going up a ramp).
-- Was 0.18 back when the airborne target was a constant zero and this tau only had to pace one
-- settle-to-level. It now chases a target that converges on the landing surface during the last
-- ~12 studs of the drop, and 0.18 smeared that into arriving flat again -- the whole point of the
-- anticipation. Matched to TILT_LAND_TAU so the approach and the touchdown ease at one rate.
local TILT_AIR_TAU = 0.12
local TILT_LAND_TAU = 0.12
local TILT_LAND_SETTLE = 0.22
local MAX_TILT_RAD = math.rad(60)

-- How much the chassis leans to MATCH the ground slope. MUST be 1.0: the sim rides the body at
-- restFlat PERPENDICULAR to the ramp, which assumes the render is parallel to it. Anything < 1.0
-- under-tilts the body so the downhill wheels dig into the ramp ("wheels don't sit on the surface").
local SURFACE_TILT_SCALE = 1.0

-- Chassis bank INTO a powerslide, scaling 0.55x (tier 0) to 1.0x (tier 3), clamped
-- to MAX_TILT_RAD. Multiplied by driftDir; flip sign if it leans out of the slide.
local DRIFT_LEAN_DEG = 9
local DRIFT_LEAN_RAD = math.rad(DRIFT_LEAN_DEG)

-- VISUAL-ONLY drift yaw (SuperTuxKart's m_visual_rotation): angles the MODEL into the slide through
-- PivotOffset, so the body reads sideways while the sim's own rotation stays tighter. Only pays off
-- with a REDUCED DriftMaxSlipAngle -- stacked on a full one it just adds sideways. Negative flips it.
local DRIFT_YAW_DEG = 18
-- Also the side-switch: the swing eases THROUGH zero at this rate instead of snapping across.
local DRIFT_YAW_TAU = 0.16
-- Where the slide rotates AROUND, as a fraction of half-length forward (1 = front axle, 0 = centre).
-- The front tyres keep grip through a drift, so a real car swings its tail about the nose; rotating
-- about the centre sweeps both ends and reads as a spin.
local DRIFT_YAW_PIVOT = 1.0
-- Upward studs/s kicked into the jolt spring as a drift starts: the visual hop that says "you are
-- drifting now" (Mario Kart's entry hop). ~0.9 stud at JOLT_FREQ; the sim itself never leaves the road.
local DRIFT_ENTRY_HOP = 20
-- Share of the SIM's slip re-pivoted the same way. The sim turns the kart about its centre, so this
-- contributes offset only (never rotation). 0 = off; higher plants the nose harder but walks the body
-- further from its collision box.
local DRIFT_SLIP_PIVOT = 0.5

-- Acceleration weight-shift: nose up on throttle (squat), down on brake (dive).
-- Driven by current-speed minus a LAGGED average (speedDelta), not a raw /dt
-- derivative, which vibrates on 60Hz-stepped velocity. Flip ACCEL_PITCH_GAIN's
-- sign if it dives on throttle instead of squatting.
local ACCEL_PITCH_GAIN = 0.011
local ACCEL_PITCH_LAG_TAU = 0.35
local MAX_ACCEL_PITCH_RAD = math.rad(7)
local ACCEL_PITCH_TAU = 0.12

-- Airborne ballistic pitch: the nose follows the ARC -- lifting off a launch, tipping over as the
-- kart falls -- instead of the body staying level while the whole trajectory happens under it. The
-- angle is the real trajectory pitch, atan(vertical / horizontal), so it self-scales with how steep
-- the drop actually is rather than needing a per-jump tune. Faded in by horizontal speed: a kart
-- stepped off a ledge standing still has no arc to follow and would otherwise pitch to a
-- meaningless 90deg. Scale keeps it slightly under the true angle (a kart is not a dart) and the
-- clamp caps a long fall, where the true angle runs past 50deg.
local AIR_PITCH_SCALE = 0.85
local AIR_PITCH_MAX_RAD = math.rad(26)
local AIR_PITCH_FADE_SPEED = 45

-- Rev/burnout sway: while state.revActive the rear sweeps slow+wide left-right
-- (nose planted via the front pivot) and the body leans into each swing, through
-- PivotOffset so the camera stays locked on clean yaw. Eased by REV_BLEND_TAU.
local REV_YAW_AMP = math.rad(7)
local REV_ROLL_AMP = math.rad(5)
local REV_PITCH_AMP = math.rad(0)
local REV_FREQ = 1.2
local REV_BLEND_TAU = 0.1
-- Pivot point as a fraction of body half-length forward: 1.0 = front edge (nose
-- planted, full rear swing), 0 = center. Forward is local -X.
local REV_PIVOT_FRACTION = 1.0

-- BalloonBoost: rear balloons lift the back, so the chassis pitches nose-down to
-- float (positive tiltZ = nose-down, opposite of an uphill ramp). Overrides the
-- airborne neutral only while the window is live AND off the ground, so a kart that
-- lands mid-float settles onto the surface tilt instead of sitting nose-down.
local BALLOON_TILT_RAD = math.rad(22)

-- Liveliness layered on the float so it reads buoyant: ROCK (idle pitch+roll wobble
-- on two desynced freqs), BANK (roll into turns by yaw rate), VPITCH (nose up rising
-- / down sinking).
local TWO_PI = math.pi * 2
local BALLOON_ROCK_PITCH_RAD = math.rad(4)
local BALLOON_ROCK_ROLL_RAD = math.rad(6)
local BALLOON_ROCK_FREQ_A = 0.55
local BALLOON_ROCK_FREQ_B = 0.8
local BALLOON_BANK_PER_YAWRATE = 0.45
local BALLOON_BANK_MAX_RAD = math.rad(18)
-- yawRate differentiates state.yaw, which only advances on 60Hz sim ticks (in bursts). Read per render
-- frame it beats 0<->2x, so the bank below (roll) vibrated the kart left/right when turning on a balloon.
-- Low-pass to the true mean rate; the bank is cosmetic so this onset lag is imperceptible.
local BALLOON_BANK_TAU = 0.08
local BALLOON_VPITCH_PER_SPEED = math.rad(0.4)
local BALLOON_VPITCH_MAX_RAD = math.rad(14)

-- Jump trick flip: while state.jumpTrickUntil is live and airborne, whip a full
-- trick and land upright. Axis is chosen by Jump (jumpFlipPitchDir = somersault,
-- jumpFlipRollDir = barrel roll; exactly one non-zero). Time-driven for a clean
-- rotation; FLIP_DURATION must stay < hop airtime so it finishes before touchdown.
-- Defaults only: a Jump skin re-styles the trick per-jump via state.jumpFlipTime / jumpFlipTurns, and
-- owns keeping its spin inside its own (retuned) airtime.
local FLIP_DURATION = 0.85
local FLIP_COUNT = 1
local FLIP_DIR = 1 -- fallback somersault direction if Jump didn't set an axis

-- Wall-ride roll: while state.wallRideActive the chassis rotates so its up becomes
-- the wall normal. FULL rotation (~90deg), so it bypasses the small-angle pitch/roll
-- decomposition and applies the world rotation directly via PivotOffset. Eased by
-- wallBlend.
local WALL_ROLL_TAU = 0.12

-- Impact jolt: a hit shoves and rocks the chassis on an underdamped spring, so the kart recoils
-- and settles instead of merely changing direction. Rides the same PivotOffset as every other
-- channel here, so neither the sim nor the chase camera sees it.
local JOLT_FREQ = 3.6
local JOLT_ZETA = 0.3
local JOLT_PUSH = 9 -- studs/s of chassis velocity at a full-strength hit
local JOLT_PUSH_MAX = 0.55
local JOLT_PITCH = 7.5 -- rad/s
local JOLT_ROLL = 6.0
local JOLT_YAW = 3.0
local JOLT_ROT_MAX = math.rad(14)
-- The spring below is integrated explicitly, which is stable only while w*dt < 2 -- at JOLT_FREQ
-- that is dt < 88ms. Substep to this rather than taking one step on the frame's dt: a phone that
-- hitches on the impact VFX (or a LOD-throttled kart handed its whole banked interval) crosses that
-- line on the very frame of the hit. At 60fps this is exactly one step, so the feel is unchanged.
local JOLT_MAX_STEP = 1 / 60
-- Never advance the spring more than this in one frame. Past it the wobble is over anyway, and it
-- bounds the substep loop after a long stall.
local JOLT_MAX_ADVANCE = 0.25
-- Velocity ceilings. Only pos/rot were clamped before, which is what made a diverged spring
-- PERMANENT rather than merely wrong for a frame: position pins at its clamp, the damping term only
-- ever sees that pinned value, and the runaway velocity keeps flipping the sign every frame -- a kart
-- buzzing at full amplitude long after the hit. Set well clear of any legitimate stack of hits.
local JOLT_VEL_MAX = JOLT_PUSH * 3
local JOLT_ROTVEL_MAX = JOLT_PITCH * 3

-- Two-wheel tip from a side shove (ChassisTilt.tip): a slower, heavier spring than the jolt.
local TIP_FREQ = 1.8
local TIP_ZETA = 0.3
local TIP_KICK = 10 -- rad/s of roll at a full-strength shove
local TIP_MAX = math.rad(35)
-- Past this a kart is already over, so a second stamp is ignored instead of pumping the spring higher.
local TIP_BUSY = TIP_MAX * 0.35

type Jolt = {
	pos: Vector3,
	posVel: Vector3,
	-- (roll, yaw, pitch), matching the local-axis convention in the header.
	rot: Vector3,
	rotVel: Vector3,
	tip: number,
	tipVel: number,
	state: Types.KartState,
}

-- Live handles by model, so a view that only holds the kart (OwnKartView, RemoteKartView) can
-- jolt it without threading the tilt handle through. Entries are removed on detach.
local joltByModel: { [Model]: Jolt } = {}
-- A roll (KartRollController): a Body-space offset for this frame, nil once it has settled back upright.
local rollByModel: { [Model]: (number) -> CFrame? } = {}

function ChassisTilt.roll(kartModel: Model, pose: ((number) -> CFrame?)?)
	rollByModel[kartModel] = pose
end

-- worldDir is the direction the hit pushed the kart; amount is 0..1.
function ChassisTilt.jolt(kartModel: Model, worldDir: Vector3, amount: number)
	local j = joltByModel[kartModel]
	if not j or amount ~= amount or amount <= 0 or worldDir.Magnitude < 1e-3 then return end
	amount = math.min(amount, 1)
	local dir = worldDir.Unit
	local fwd = MathUtil.forwardFromYaw(j.state.yaw)
	local right = Vector3.new(-fwd.Z, 0, fwd.X)
	local along = dir:Dot(fwd)
	local across = dir:Dot(right)
	-- Body-local axes: forward is -X, which puts world-right on -Z (see the header's convention).
	j.posVel += Vector3.new(-along, dir.Y, -across) * (JOLT_PUSH * amount)
	-- Nose dives away from a head-on hit (positive pitch = nose-down); a side hit rolls the body
	-- and kicks the tail. Flip a sign here if a hit rocks the kart the wrong way.
	j.rotVel += Vector3.new(across * JOLT_ROLL, across * JOLT_YAW, -along * JOLT_PITCH) * amount
end

-- worldDir is the way the kart was shoved; it tips over the wheels on that side. amount is 0..1.
function ChassisTilt.tip(kartModel: Model, worldDir: Vector3, amount: number)
	local j = joltByModel[kartModel]
	if not j or amount ~= amount or amount <= 0 or worldDir.Magnitude < 1e-3 then return end
	local fwd = MathUtil.forwardFromYaw(j.state.yaw)
	local right = Vector3.new(-fwd.Z, 0, fwd.X)
	local across = worldDir.Unit:Dot(right)
	if math.abs(across) < 1e-3 then return end
	if math.abs(j.tip) > TIP_BUSY then return end
	-- World-right is body -Z, and a roll that swings the top toward -Z is a negative angle.
	local kick = (if across > 0 then -1 else 1) * TIP_KICK * math.min(amount, 1)
	-- Replaces the spring's speed rather than adding to it, so repeated kicks never stack energy.
	if math.abs(kick) > math.abs(j.tipVel) then
		j.tipVel = kick
	end
end

local nextHandleId = 0

export type Handle = {
	detach: () -> (),
}

local alphaFn = MathUtil.expAlpha

-- ONE render-step binding for every kart, and the frame's body moves collected into one flush.
--
-- The binding used to be per kart: an engine dispatch plus a closure call each, every frame, for an
-- answer that is the same shape for all of them. Ordering is unchanged -- the steps run in attach
-- order inside one callback at Camera-1, exactly where they ran as individual bindings, and the
-- flush happens at the end of that same callback, before anything at Camera priority (WheelAnimator,
-- KartCamera) reads Body.CFrame.
--
-- HOW the flush writes is switchable, because it is not settled which is faster HERE. BulkMoveTo is
-- the engine's batched path (and FireCFrameChanged drops the Changed fan-out nothing here listens
-- to), but Roblox's own guidance is that it pays off for LARGE quantities of parts, and one kart per
-- racer is a dozen -- small enough that marshalling two arrays can cost more than it saves. Measured
-- both ways in Studio's Edit mode the answer flipped with the harness, which means Edit mode cannot
-- settle it: only a real race can. Flip workspace.Kart_BulkMove and read the microprofiler.
local steps: { (number) -> () } = {}
local moveParts: { BasePart } = {}
local moveCFrames: { CFrame } = {}
local moveCount = 0
local GLOBAL_BIND = "KartChassisTiltStep"
local bindActive = false

local function queueMove(part: BasePart, cf: CFrame)
	if part.Parent == nil then return end
	moveCount += 1
	moveParts[moveCount] = part
	moveCFrames[moveCount] = cf
end

local function flushMoves()
	local n = moveCount
	moveCount = 0
	-- Trim before writing, on every path: the tables are reused across frames, so a slot past this
	-- frame's count still holds the Body of a kart that has since been destroyed. Nothing overwrites
	-- it until a busier frame comes along, and once the last kart detaches the binding is gone and
	-- none ever does.
	for i = #moveParts, n + 1, -1 do
		moveParts[i] = nil
		moveCFrames[i] = nil
	end
	if n == 0 then return end
	if not LiveAttr.bool("Kart_BulkMove", false) then
		for i = 1, n do
			moveParts[i].CFrame = moveCFrames[i]
		end
		return
	end
	workspace:BulkMoveTo(moveParts, moveCFrames, Enum.BulkMoveMode.FireCFrameChanged)
end

local function renderStep(dt: number)
	-- Two scopes, so the microprofiler separates the tilt MATH from the body WRITES -- they are
	-- tuned by different things (LOD tiers vs Kart_BulkMove / how many parts a kart is welded from).
	debug.profilebegin("ChassisTiltSteps")
	-- Indexed, not ipairs: a kart detaching from inside its own step (an ability tearing down the
	-- model mid-frame) removes an entry while this is walking it. Worst case one kart holds its
	-- pose for a frame, instead of the iteration desyncing.
	for i = 1, #steps do
		local step = steps[i]
		if step then
			-- Isolated the way separate bindings used to be: one kart throwing must not freeze the
			-- rest of the grid for the frame, nor swallow the flush.
			local ok, err = pcall(step, dt)
			if not ok then
				warn("[ChassisTilt] step failed: " .. tostring(err))
			end
		end
	end
	debug.profileend()
	debug.profilebegin("ChassisTiltFlush")
	flushMoves()
	debug.profileend()
end

local function addStep(step: (number) -> ())
	table.insert(steps, step)
	if not bindActive then
		bindActive = true
		RunService:BindToRenderStep(GLOBAL_BIND, Enum.RenderPriority.Camera.Value - 1, renderStep)
	end
end

local function removeStep(step: (number) -> ())
	local i = table.find(steps, step)
	if i then
		table.remove(steps, i)
	end
	if #steps == 0 and bindActive then
		bindActive = false
		RunService:UnbindFromRenderStep(GLOBAL_BIND)
		-- No flush will ever run again to trim these.
		table.clear(moveParts)
		table.clear(moveCFrames)
		moveCount = 0
	end
end

function ChassisTilt.attach(kartModel: Model, state: Types.KartState, getBasePose: (() -> CFrame)?, neverThrottle: boolean?): Handle
	nextHandleId = nextHandleId + 1

	local body = kartModel:FindFirstChild("Body") :: BasePart?
	if not body then
		warn("[ChassisTilt] No Body in kartModel, tilt disabled")
		return { detach = function() end }
	end

	-- Untilted world pose we tilt around. When a view owns the render pose it passes a
	-- provider so ChassisTilt is the SINGLE Body.CFrame writer (the view skips its own
	-- write, halving the per-kart assembly move); else read it back off the model.
	local function baseWorldPose(): CFrame
		return if getBasePose then getBasePose() else kartModel:GetPivot()
	end

	-- Single pose write for every tilt branch. PivotOffset exists only so GetPivot() returns
	-- the untilted base (own-kart camera reads it); PivotOffset = rot:Inverse() stays valid as
	-- long as rot is unchanged, so we only rewrite it when the tilt rotation actually moves --
	-- on flat/steady driving that skips the per-frame PivotOffset write entirely. The CFrame
	-- (the real kart motion + the welded assembly) is written every frame to base*rot.
	local lastRot: CFrame? = nil
	local writtenBase: CFrame? = nil
	local writtenRot: CFrame? = nil
	local lastWrittenAt = -math.huge
	-- A kart standing still (grid, lobby, training dummy) hands back the same base and the same
	-- tilt every frame, and moving a welded assembly to where it already is still costs the move.
	-- Skipped only when BOTH are bit-identical, and re-asserted at RESYNC so anything that moved
	-- the body from outside this module (a server retarget) is pulled back promptly.
	local WRITE_RESYNC = 0.25
	local function writePose(base: CFrame, rot: CFrame)
		local now = os.clock()
		if base == writtenBase and rot == writtenRot and now - lastWrittenAt < WRITE_RESYNC then
			return
		end

		local lr = lastRot
		if lr == nil
			or (rot.Position - lr.Position).Magnitude > 1e-4
			or rot.RightVector:Dot(lr.RightVector) < 0.999999
			or rot.UpVector:Dot(lr.UpVector) < 0.999999
		then
			body.PivotOffset = rot:Inverse()
			lastRot = rot
		end
		writtenBase = base
		writtenRot = rot
		lastWrittenAt = now
		queueMove(body, base * rot)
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

	local jolt: Jolt = {
		pos = Vector3.zero,
		posVel = Vector3.zero,
		rot = Vector3.zero,
		rotVel = Vector3.zero,
		tip = 0,
		tipVel = 0,
		state = state,
	}
	joltByModel[kartModel] = jolt
	trove:Add(function()
		if joltByModel[kartModel] == jolt then
			joltByModel[kartModel] = nil
		end
	end)

	local currentTiltX = 0
	local currentTiltZ = 0
	local driftYaw = 0
	local driftSlip = 0
	local wasDrifting = false
	local prevOnGround = state.onGround
	local landClock = -math.huge
	local prevYaw = state.yaw
	local smoothYawRate = 0
	local smVelLag = state.velocity
	local smAccelPitch = 0
	local revBlend = 0
	-- Accumulated sway phase so the frequency can ramp with revCharge without the
	-- phase jumps a sin(t * varyingFreq) would cause.
	local revPhase = 0
	local bound = true
	local trickActive = false
	local trickStart = 0
	local spinActive = false
	local spinStart = 0
	local spinTotal = 1
	-- wallBlend eases 0->1 while riding; lastWallNormal held through blend-out so we
	-- keep rolling against the right face after wallRideNormal clears.
	local wallBlend = 0
	local lastWallNormal = Vector3.yAxis
	-- LOD throttle state (distance re-checked a few times a sec, not per frame). writeInterval
	-- is the current tier's seconds-between-writes (0 = every frame). The own kart passes
	-- neverThrottle so it stays full-rate regardless of how far the chase camera pulls back.
	local lastLodCheck = 0
	local lastWriteAt = 0
	local writeInterval = 0
	local lastTiltLogAt = 0 -- Kart_TiltLog throttle
	-- dt banked across throttled frames, handed to the next full step so the smoothing eases at
	-- wall-clock rate instead of 1/N speed at range.
	local skippedDt = 0

	local function step(dt: number)
		dt = math.max(0, dt)
		if not bound or not kartModel.Parent or not body then return end

		-- LOD throttle: distant karts recompute their tilt at the tier rate for their range, but
		-- every frame still writes the pose -- RemoteKartView keeps renderBasePose fresh per frame,
		-- so re-applying the held rotation to it is one CFrame multiply and the kart glides instead
		-- of stepping. The own kart (neverThrottle) always runs the full step.
		local now = os.clock()
		-- Ahead of the LOD throttle: a tumble stepping at 15 Hz reads as a stutter, not a roll.
		local rollPose = rollByModel[kartModel]
		if rollPose then
			local offset = rollPose(now)
			if offset then
				writePose(baseWorldPose(), offset * CFrame.Angles(currentTiltX, 0, currentTiltZ))
				return
			end
			rollByModel[kartModel] = nil
		end
		if not neverThrottle and now - lastLodCheck >= CHASSIS_LOD_CHECK_INTERVAL then
			lastLodCheck = now
			local focus = getLocalFocusPosition()
			writeInterval = if focus then intervalForDistance((state.position - focus).Magnitude) else 0
		end
		if writeInterval > 0 and now - lastWriteAt < writeInterval then
			skippedDt += dt
			-- Same rot as last time, so writePose leaves PivotOffset alone and only moves the body.
			writePose(baseWorldPose(), lastRot or CFrame.identity)
			return
		end
		lastWriteAt = now
		dt += skippedDt
		skippedDt = 0

		local driftingNow = state.drift == true and state.onGround
		if driftingNow and not wasDrifting then
			jolt.posVel += Vector3.new(0, DRIFT_ENTRY_HOP, 0)
		end
		wasDrifting = driftingNow

		local jolting = jolt.pos.Magnitude > 1e-4 or jolt.posVel.Magnitude > 1e-3
			or jolt.rot.Magnitude > 1e-4 or jolt.rotVel.Magnitude > 1e-3
		if jolting then
			-- Semi-implicit Euler, velocity first, so a hard hit can't overshoot the step. Substepped
			-- at a FIXED size rather than run once on the frame's dt — see JOLT_MAX_STEP for why a
			-- single long frame otherwise left the kart vibrating for the rest of the race.
			local w = JOLT_FREQ * 2 * math.pi
			local damp = 2 * JOLT_ZETA * w
			local stiff = w * w
			local remaining = math.min(dt, JOLT_MAX_ADVANCE)
			while remaining > 1e-6 do
				local h = math.min(remaining, JOLT_MAX_STEP)
				remaining -= h
				jolt.posVel -= (jolt.pos * stiff + jolt.posVel * damp) * h
				jolt.rotVel -= (jolt.rot * stiff + jolt.rotVel * damp) * h
				if jolt.posVel.Magnitude > JOLT_VEL_MAX then
					jolt.posVel = jolt.posVel.Unit * JOLT_VEL_MAX
				end
				if jolt.rotVel.Magnitude > JOLT_ROTVEL_MAX then
					jolt.rotVel = jolt.rotVel.Unit * JOLT_ROTVEL_MAX
				end
				jolt.pos += jolt.posVel * h
				jolt.rot += jolt.rotVel * h
				if jolt.pos.Magnitude > JOLT_PUSH_MAX then
					jolt.pos = jolt.pos.Unit * JOLT_PUSH_MAX
				end
				if jolt.rot.Magnitude > JOLT_ROT_MAX then
					jolt.rot = jolt.rot.Unit * JOLT_ROT_MAX
				end
			end
		end

		local tipping = math.abs(jolt.tip) > 1e-4 or math.abs(jolt.tipVel) > 1e-3
		if tipping then
			local w = TIP_FREQ * TWO_PI
			local damp = 2 * TIP_ZETA * w
			local stiff = w * w
			local remaining = math.min(dt, JOLT_MAX_ADVANCE)
			while remaining > 1e-6 do
				local h = math.min(remaining, JOLT_MAX_STEP)
				remaining -= h
				jolt.tipVel -= (jolt.tip * stiff + jolt.tipVel * damp) * h
				jolt.tip = math.clamp(jolt.tip + jolt.tipVel * h, -TIP_MAX, TIP_MAX)
			end
		end

		-- Weight-shift signal (applied in the grounded branch). Updated every frame
		-- so it stays continuous through the flip / wall-ride early-returns below.
		smVelLag = smVelLag + (state.velocity - smVelLag) * alphaFn(dt, ACCEL_PITCH_LAG_TAU)
		local speedDelta = state.velocity - smVelLag
		local accelPitchTarget = math.clamp(-speedDelta * ACCEL_PITCH_GAIN, -MAX_ACCEL_PITCH_RAD, MAX_ACCEL_PITCH_RAD)
		smAccelPitch = smAccelPitch + (accelPitchTarget - smAccelPitch) * alphaFn(dt, ACCEL_PITCH_TAU)
		-- Kart_TiltAccelPitch scales the whole squat/dive weight-shift (0 disables it).
		smAccelPitch = smAccelPitch * feel("Kart_TiltAccelPitch", 1)

		local revTarget = if state.revActive then 1 else 0
		revBlend = revBlend + (revTarget - revBlend) * alphaFn(dt, REV_BLEND_TAU)

		-- Eased ahead of the flip/spin/wall-ride returns below, so it keeps unwinding through them
		-- rather than freezing at whatever angle the slide was holding.
		local driftYawTarget = 0
		if state.drift and state.driftDir ~= 0 then
			local tierF = 0.55 + 0.15 * math.clamp(state.driftTier or 0, 0, 3)
			-- NEGATIVE driftDir: the sim turns yaw by -driftDir (GroundedStep), so this must too or it cancels the slide.
			driftYawTarget = -state.driftDir * math.rad(feel("Kart_TiltDriftYawDeg", DRIFT_YAW_DEG)) * tierF
		end
		driftYaw = driftYaw + (driftYawTarget - driftYaw) * alphaFn(dt, feel("Kart_TiltDriftYawTau", DRIFT_YAW_TAU))

		local slipTarget = if state.drift and state.driftDir ~= 0
			then MathUtil.shortestArcDelta(state.yaw, state.velDirAngle)
			else 0
		driftSlip = driftSlip + (slipTarget - driftSlip) * alphaFn(dt, feel("Kart_TiltDriftYawTau", DRIFT_YAW_TAU))

		-- Jump trick flip: full somersault driven by time (not smoothed) while the
		-- window is live and airborne, landing upright. Overrides surface tilt.
		local flipping = state.jumpTrickUntil ~= nil
			and now < (state.jumpTrickUntil :: number)
			and not state.onGround
		if flipping then
			if not trickActive then
				trickActive = true
				trickStart = now
			end
			local progress = math.clamp((now - trickStart) / (state.jumpFlipTime or FLIP_DURATION), 0, 1)
			if progress < 1 then
				local eased = progress * progress * (3 - 2 * progress)
				local pitchDir = state.jumpFlipPitchDir or FLIP_DIR
				local rollDir = state.jumpFlipRollDir or 0
				if (state.jumpFlipPitchDir or 0) == 0 and (state.jumpFlipRollDir or 0) == 0 then
					pitchDir = FLIP_DIR
				end
				local turn = eased * (TWO_PI * (state.jumpFlipTurns or FLIP_COUNT))
				local flip = pitchDir * turn
				local roll = rollDir * turn
				-- Both end on a multiple of 2pi so it lands upright; park the smoothed
				-- tilt at neutral so resuming after the flip doesn't snap.
				currentTiltX = 0
				currentTiltZ = 0
				local currentPivot = baseWorldPose()
				writePose(currentPivot, CFrame.Angles(roll, 0, flip))
				return
			end
		else
			trickActive = false
		end

		-- Drift+Nitro spin: cosmetic full-yaw pirouette (driftSpinTurns turns) during
		-- the boost. Like the jump flip but around Y and works grounded; PivotOffset
		-- spins the body while GetPivot stays clean yaw so the camera doesn't whirl.
		local spinning = state.driftSpinUntil ~= nil
			and now < (state.driftSpinUntil :: number)
		if spinning then
			if not spinActive then
				spinActive = true
				spinStart = now
				spinTotal = math.max(0.05, (state.driftSpinUntil :: number) - spinStart)
			end
			local progress = math.clamp((now - spinStart) / spinTotal, 0, 1)
			if progress < 1 then
				local eased = progress * progress * (3 - 2 * progress)
				local turns = state.driftSpinTurns or 2
				local dir = state.driftSpinDir or 1
				local spinYaw = dir * eased * TWO_PI * turns
				currentTiltX = 0
				currentTiltZ = 0
				local currentPivot = baseWorldPose()
				writePose(currentPivot, CFrame.Angles(0, spinYaw, 0))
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
					-- Minimal rotation world-up -> N, scaled by blend (0 = upright).
					local angle = math.acos(math.clamp(up0:Dot(N), -1, 1)) * wallBlend
					local Rworld = CFrame.fromAxisAngle(axis / axisMag, angle)
					local currentPivot = baseWorldPose()
					local yawRot = currentPivot - currentPivot.Position
					-- To land Body rotation = Rworld * yawRot, set offset to the inverse
					-- of the yaw-local form of Rworld (PivotOffset math, see header).
					local localR = yawRot:Inverse() * Rworld * yawRot
					writePose(currentPivot, localR)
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
		-- Smooth the per-frame differentiated yaw rate (it beats on bursty 60Hz sim ticks) before it
		-- drives the balloon bank, else the roll vibrates left/right while turning. See BALLOON_BANK_TAU.
		smoothYawRate = smoothYawRate + (yawRate - smoothYawRate) * alphaFn(dt, BALLOON_BANK_TAU)

		local targetTiltX: number
		local targetTiltZ: number
		local ballooning = state.balloonTiltUntil ~= nil
			and now < state.balloonTiltUntil
			and not state.onGround
		if ballooning then
			local rockPitch = math.sin(now * BALLOON_ROCK_FREQ_A * TWO_PI) * BALLOON_ROCK_PITCH_RAD
			local rockRoll = math.sin(now * BALLOON_ROCK_FREQ_B * TWO_PI + 1.0) * BALLOON_ROCK_ROLL_RAD
			local bank = math.clamp(smoothYawRate * BALLOON_BANK_PER_YAWRATE, -BALLOON_BANK_MAX_RAD, BALLOON_BANK_MAX_RAD)
			local vVel = state.verticalVel or 0
			local vPitch = math.clamp(-vVel * BALLOON_VPITCH_PER_SPEED, -BALLOON_VPITCH_MAX_RAD, BALLOON_VPITCH_MAX_RAD)
			targetTiltZ = BALLOON_TILT_RAD + rockPitch + vPitch
			targetTiltX = rockRoll + bank
		elseif state.onGround then
			-- Kart_TiltSurfaceScale: how much of the surface angle the body actually takes. 1 = sit
			-- exactly on the slope; below 1 leans less than the ground does, which reads calmer over
			-- broken terrain at the cost of looking a little detached from it.
			local surfaceScale = feel("Kart_TiltSurfaceScale", SURFACE_TILT_SCALE)
			targetTiltZ = math.asin(math.clamp(forwardWorld:Dot(normal), -1, 1)) * surfaceScale
			targetTiltX = -math.asin(math.clamp(rightWorld:Dot(normal), -1, 1)) * surfaceScale
			-- Lean into the powerslide, scaling with charge tier (see DRIFT_LEAN_RAD).
			if state.drift and state.driftDir ~= 0 then
				local tierF = 0.55 + 0.15 * math.clamp(state.driftTier or 0, 0, 3)
				targetTiltX = targetTiltX
					+ state.driftDir * math.rad(feel("Kart_TiltDriftLeanDeg", DRIFT_LEAN_DEG)) * tierF
			end
			targetTiltX = math.clamp(targetTiltX, -MAX_TILT_RAD, MAX_TILT_RAD)
			-- Acceleration weight-shift: squat on throttle, dive on brake.
			targetTiltZ = targetTiltZ + smAccelPitch
			targetTiltZ = math.clamp(targetTiltZ, -MAX_TILT_RAD, MAX_TILT_RAD)
		else
			-- Airborne. The sim eases lastGroundNormal from level toward the surface below as the kart
			-- drops onto it (AirborneStep landing anticipation), so the body squares up to a ramp before
			-- touchdown rather than arriving flat and snapping afterwards. With nothing underneath, that
			-- normal stays yAxis and a free-fall arc reads level exactly as it did before.
			targetTiltZ = math.asin(math.clamp(forwardWorld:Dot(normal), -1, 1)) * SURFACE_TILT_SCALE
			targetTiltX = -math.asin(math.clamp(rightWorld:Dot(normal), -1, 1)) * SURFACE_TILT_SCALE
			targetTiltX = math.clamp(targetTiltX, -MAX_TILT_RAD, MAX_TILT_RAD)
			-- Ride the arc on top of that anticipation: nose up while rising, over as it drops. Sign
			-- matches the balloon float (positive tiltZ = nose-down), so a falling kart reads positive.
			local ahv = state.airHorizontalVel
			local hSpeed = if ahv then Vector3.new(ahv.X, 0, ahv.Z).Magnitude else math.abs(state.velocity)
			local vVel = state.verticalVel or 0
			local arcPitch = math.atan2(-vVel, math.max(hSpeed, 1)) * AIR_PITCH_SCALE
			arcPitch = math.clamp(arcPitch, -AIR_PITCH_MAX_RAD, AIR_PITCH_MAX_RAD)
			targetTiltZ = targetTiltZ + arcPitch * math.clamp(hSpeed / AIR_PITCH_FADE_SPEED, 0, 1)
			targetTiltZ = math.clamp(targetTiltZ, -MAX_TILT_RAD, MAX_TILT_RAD)
		end

		-- Snap-free grounded<->air: slow tau on the transition (settle to level over the arc on takeoff,
		-- ease into the surface just after landing), fast clean tau for steady grounded driving.
		if prevOnGround and not state.onGround then
			-- took off; landClock stays stale so airborne uses TILT_AIR_TAU
		elseif not prevOnGround and state.onGround then
			landClock = now
		end
		prevOnGround = state.onGround
		local tiltTau
		if not state.onGround then
			tiltTau = TILT_AIR_TAU
		elseif now - landClock < TILT_LAND_SETTLE then
			tiltTau = TILT_LAND_TAU
		else
			-- Kart_TiltTau / Kart_TiltTauClean: how quickly the body settles onto the target angle.
			-- Bigger = smoother and laggier, smaller = crisper and twitchier.
			tiltTau = if state.tiltPreSmoothed then feel("Kart_TiltTauClean", TILT_TAU_CLEAN)
				else feel("Kart_TiltTau", TILT_TAU)
		end

		local a = alphaFn(dt, tiltTau)
		currentTiltX = currentTiltX + (targetTiltX - currentTiltX) * a
		currentTiltZ = currentTiltZ + (targetTiltZ - currentTiltZ) * a

		-- Remote karts only (the own kart passes neverThrottle) and throttled: this is for watching
		-- somebody ELSE's kart on a slope, and one line per frame per kart is a wall.
		if not neverThrottle and now - lastTiltLogAt >= 0.15 and debugTiltLog() and Log.isVerbose() then
			lastTiltLogAt = now
			local n = state.lastGroundNormal or Vector3.yAxis
			Log.printf(
				"[TILT] %s pitch=%+6.2f->%+6.2f roll=%+6.2f->%+6.2f tau=%.3f onGround=%-5s normal=(%+.2f,%+.2f,%+.2f) nTiltDeg=%5.2f",
				kartModel.Name,
				math.deg(currentTiltZ), math.deg(targetTiltZ),
				math.deg(currentTiltX), math.deg(targetTiltX),
				tiltTau, tostring(state.onGround), n.X, n.Y, n.Z,
				math.deg(math.acos(math.clamp(n.Y, -1, 1))))
		end

		local rot = CFrame.Angles(currentTiltX, 0, currentTiltZ)
		-- Swing the tail about the nose. The trailing inverse cancels the slip ROTATION (the sim already
		-- turned the body by it) and keeps only the offset that rotation about the front implies, so the
		-- nose ends up tracking the line while the back steps out.
		local slipShare = driftSlip * feel("Kart_TiltDriftSlipPivot", DRIFT_SLIP_PIVOT)
		local swing = driftYaw + slipShare
		if math.abs(swing) > 1e-4 then
			local p = Vector3.new(-(body.Size.X / 2) * feel("Kart_TiltDriftYawPivot", DRIFT_YAW_PIVOT), 0, 0)
			rot = rot * CFrame.new(p) * CFrame.Angles(0, swing, 0) * CFrame.new(-p) * CFrame.Angles(0, -slipShare, 0)
		end
		if revBlend > 1e-3 then
			-- Wind-up: sway arc starts tiny and grows wide as the burnout charges;
			-- speed ramps more gently. Phase is integrated so the ramp doesn't jump.
			local charge = state.revCharge or 0
			local ampScale = 0.15 + 0.85 * charge
			local freqScale = 0.5 + 0.5 * charge
			revPhase = revPhase + REV_FREQ * freqScale * TWO_PI * dt
			local osc = math.sin(revPhase)
			local revYaw = osc * REV_YAW_AMP * revBlend * ampScale
			local revRoll = osc * REV_ROLL_AMP * revBlend * ampScale
			local revBounce = math.abs(osc) * REV_PITCH_AMP * revBlend
			-- Pivot the whole rev rotation about the front point so the nose anchors
			-- and only the rear swings: translate-to-front -> rotate -> translate back.
			local revRot = CFrame.Angles(revRoll, revYaw, 0)
			local aboutFront = CFrame.new(revPivot) * revRot * CFrame.new(-revPivot)
			rot = CFrame.Angles(currentTiltX, 0, currentTiltZ - revBounce) * aboutFront
		end

		if jolting then
			rot = rot * CFrame.new(jolt.pos) * CFrame.Angles(jolt.rot.X, jolt.rot.Y, jolt.rot.Z)
		end
		if tipping then
			-- About the bottom edge on the side it leans toward, so the other side's wheels lift off.
			local edge = Vector3.new(0, -body.Size.Y / 2, if jolt.tip > 0 then body.Size.Z / 2 else -body.Size.Z / 2)
			rot = rot * CFrame.new(edge) * CFrame.Angles(jolt.tip, 0, 0) * CFrame.new(-edge)
		end

		local currentPivot = baseWorldPose()
		writePose(currentPivot, rot)
	end

	addStep(step)
	trove:Add(function() removeStep(step) end)

	local function detach()
		if not bound then return end
		bound = false
		trove:Clean()
	end

	return { detach = detach }
end

return ChassisTilt
