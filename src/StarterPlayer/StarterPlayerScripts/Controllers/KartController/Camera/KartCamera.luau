--!strict
--@title: KartCamera
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Driver-only chase camera, bound at Camera priority. Writes Camera.CFrame / FieldOfView.
	Anchor is kartModel:GetPivot(), NOT state.position -- the pivot is the pose the player
	actually sees. All smoothed channels live in one `Sm` record so a jump snaps them together.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local KartConfigs = require(Kart:WaitForChild("Config"):WaitForChild("KartConfigs"))
local Tuning = require(Kart:WaitForChild("Config"):WaitForChild("Tuning"))
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local DebugFlags = require(Kart:WaitForChild("Util"):WaitForChild("DebugFlags"))
local MatchScene = require(Shared:WaitForChild("MatchScene"))
local CameraFreeLook = require(script.Parent:WaitForChild("CameraFreeLook"))
local FirstPersonBody = require(script.Parent:WaitForChild("FirstPersonBody"))
local FirstPersonKart = require(script.Parent:WaitForChild("FirstPersonKart"))
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local InputGather = Import("InputGather")
local CameraKit = Import("CameraKit")
local CameraFov = Import("CameraFov")
local CameraShake = Import("CameraShake")
local CameraPunch = Import("CameraPunch")
local BotRiderController = Import("BotRiderController")
local Log = Import("Scripts/Log")

local KartCamera = {}

local CAM_OWNER = "KartCamera"
local alpha = MathUtil.expAlpha

local TUNE = table.freeze({
	IDLE_DIST = 12.5,
	TOP_DIST = 14,
	BOOST_DIST_BONUS = 3,
	FOLLOW_AIR_DIST_BONUS = 8,
	FOLLOW_AIR_HEIGHT_BONUS = 4,

	GIANT_DIST_BONUS = 11,
	GIANT_HEIGHT_BONUS = 13,
	GIANT_FOV_BONUS = 6,

	IDLE_HEIGHT = 6.75,
	TOP_HEIGHT = 5.0,
	SPEED_LOOK_DOWN = 4.5,
	-- Floor over the measured roof line; the speed drop is unscaled and could otherwise sink
	-- the lens into an unusually tall model's own bodywork.
	MIN_HEIGHT_OVER_KART = 1.2,

	LOOK_AHEAD = 12,
	LOOK_DOWN_OFFSET = 0.5,

	-- Framing keys off the spawned model's measured Extents, not the kartId (a skin is not its
	-- base kart's size). These are the roster median, so a median kart reproduces the tuning above.
	REF_HALF_LENGTH = 7.3,
	REF_HALF_HEIGHT = 3.6,
	REF_SILHOUETTE = 5.66, -- sqrt(refHalfWidth^2 + refHalfHeight^2), refHalfWidth = 4.39
	-- Deliberately < 1: at 1 every kart frames identically and the size fantasy flattens.
	SIZE_COMPENSATION = 0.7,
	SIZE_MUL_MIN = 0.75,
	SIZE_MUL_MAX = 1.35,

	-- MAX_FOV caps the whole stack (speed + boost + punch + warp + the player's offset), which can
	-- otherwise compose past Roblox's silent 120 ceiling and lose the top of the range.
	IDLE_FOV = 66,
	TOP_FOV = 112,
	MAX_FOV = 118,
	BOOST_FOV_PEAK = 18,
	-- Fraction of the boost lens/punch a CAP-ONLY boost (a drift release) gets; one knob so the
	-- sustained opening and the fire-edge punch can never disagree about how big a release is.
	CAP_ONLY_FOV_SCALE = 0.35,
	SPEED_FEEL_CEILING = 1.2, -- relative term normalizes to this * BaseTopSpeed

	-- Absolute term blended into the relative norm, so raw velocity reads on screen too: a purely
	-- relative norm frames a 92-top-speed kart exactly like a 138 one.
	ABS_SPEED_REF = 150,
	ABS_SPEED_WEIGHT = 0.45,
	SPEED_NORM_EXP = 1.25,

	ACCEL_FOV_BONUS = 14,
	ACCEL_DIST_BONUS = 4.0,
	ACCEL_REF = 9, -- speed-vs-lag gap (studs/s) that maps to a full punch
	ACCEL_LAG_TAU = 0.3,
	ACCEL_PUNCH_TAU = 0.18,

	DRIFT_LATERAL = 3.0,
	DRIFT_DIST_BONUS = -6, -- pulls the lens in during a slide so the body swing reads bigger

	-- Speed band the drift swing/bank mirrors across as travel flips forward-to-back.
	SLIP_DIR_BAND = 8,
	-- Share of the slip angle the chase yaw refuses to follow: 0 glues the lens to the nose (so a
	-- slide swings the whole world instead), 1 pins it to the travel line.
	DRIFT_TRAVEL_LOCK = 0.65,
	STEER_LATERAL = 0.6,
	STEER_LOOK_AHEAD_BIAS = 3.0,

	STEER_ROLL = math.rad(3),
	DRIFT_ROLL = math.rad(8),
	ROLL_TAU = 0.24,

	WALL_UP_TAU = 0.22,

	PITCH_FROM_VVEL = 0.012,
	MAX_PITCH = math.rad(22),
	MIN_PITCH = math.rad(-18),
	PITCH_TAU = 0.24,
	-- Tilt up while beamed by a UFO so the ship is on screen; measured, past ~1.1 you lose your
	-- own kart. Added AFTER the vvel clamp -- MAX_PITCH is the ramp budget and would cap it at 22°.
	BEAMED_PITCH = 0.95,

	LAND_DIP = 1.2,
	LAND_TRIGGER_VVEL = -25,

	YAW_TAU = 0.17,
	LATERAL_TAU = 0.14,
	STEER_TAU = 0.16,
	DIST_TAU = 0.18,
	HEIGHT_TAU = 0.16,
	FOV_TAU = 0.14,
	BOOST_FOV_ATTACK_TAU = 0.06,
	BOOST_FOV_DECAY_TAU = 0.30,
	AIR_Y_TAU = 0.50,
	GROUND_Y_TAU = 0.08,
	-- Blend the two Y taus rather than switching on the raw onGround bit: rolling terrain flickers
	-- that bit several times a second and the 6x tau jump judders the camera with it.
	AIR_BLEND_TAU = 0.35,
	VVEL_TAU = 0.10,

	LOOK_BEHIND_TAU = 0.16,
	REVERSE_LOOK_THRESHOLD = -4,
	-- Release nearer zero than it engages, and only after a dwell: braking, a kerb or a reverse
	-- pivot all dip past a single shared gate and whip the rig 180deg and straight back.
	REVERSE_LOOK_RELEASE = -1.5,
	REVERSE_LOOK_DWELL = 0.35,

	-- A reverse drift is a pivot: its yaw is drift-amplified, so the normal lock spins the whole
	-- world. Blended in, since switching taus on the raw bit snaps.
	REV_SPIN_YAW_TAU = 0.34,
	REV_SPIN_BLEND_TAU = 0.18,

	TELEPORT_THRESHOLD = 30,
	-- A stud count alone is a lie at low fps: a boosting kart clears 30 studs in one 10fps frame,
	-- so every frame read as a teleport and hard-reset the occlusion + ground-lift channels.
	TELEPORT_SPEED_SLACK = 1.5,

	SPECTACLE_DIST_BONUS = 16,
	SPECTACLE_HEIGHT_BONUS = 10,
	SPECTACLE_FOV_BONUS = 8,
	SPECTACLE_ORBIT_RATE = math.rad(35),
	SPECTACLE_ROLL = math.rad(13),
	SPECTACLE_ROLL_FREQ = 1.6,
})

-- What the chase cam feeds CameraShake; impacts come in from OwnKartView instead.
local SHAKE = table.freeze({
	-- LAND_MIN sits above TUNE.LAND_TRIGGER_VVEL so a kerb hop is landDip alone.
	LAND_MIN_VVEL = 40,
	LAND_MAX_VVEL = 165,
	LAND_MAX = 0.38,
	LAND_FOV = -5, -- the lens crunches IN on touchdown, opposite of the boost punch
	LAND_DOLLY = -1.6,

	HOP_MIN_VVEL = 26,
	HOP_MAX_VVEL = 120,
	HOP_MAX = 0.16,
	HOP_FOV = 5,

	DRIFT_START_FOV = -3, -- the lens crunches in as the tyres bite
	DRIFT_START_SHAKE = 0.08,
	TIER_UP_FOV = 2, -- + TIER_UP_FOV_PER per tier above 1
	TIER_UP_FOV_PER = 1,
	TIER_UP_SHAKE = 0.12,

	-- The snap at the moment a boost fires, on top of the sustained BOOST_FOV_PEAK. Scaled by the
	-- boost's magnitude, not the mini-turbo tier -- the tier is already zeroed when this edge fires.
	BOOST_FOV = 7,
	BOOST_FOV_AT_FULL = 9, -- added on top at a tier-3-sized boost
	BOOST_DOLLY = 2,
	SPECTACLE = 0.65,
})

local BIND_NAME = "KartCameraStep"

-- Settings > Camera speed: DIVIDES the aim taus (yaw chase, look-behind flip, free-look recentre)
-- and touches nothing else. Absent or bad = 1.
local CAMERA_SPEED_PREF = "Setting_CameraSpeed"
local SPEED_MIN = 0.5
local SPEED_MAX = 3
local cameraSpeed = 1

local function readCameraSpeed()
	local v = Players.LocalPlayer:GetAttribute(CAMERA_SPEED_PREF)
	cameraSpeed = if typeof(v) == "number" and v > 0 then math.clamp(v, SPEED_MIN, SPEED_MAX) else 1
end

readCameraSpeed()
Players.LocalPlayer:GetAttributeChangedSignal(CAMERA_SPEED_PREF):Connect(readCameraSpeed)

-- Settings > Camera height: studs added after the size reframe and the speed swing, so the choice is
-- the same lift on every kart. Asking to go DOWN relaxes MIN_HEIGHT_OVER_KART to LOW_CLEARANCE --
-- at speed heightTarget already sits within 0.2 studs of that floor, leaving the low half no travel.
local CAMERA_HEIGHT_PREF = "Setting_CameraHeight"
local HEIGHT_OFFSET_MIN = -4
local HEIGHT_OFFSET_MAX = 10
-- Must match the CameraHeight row's `default` in SettingsController, or the panel reads Normal while
-- the camera sits somewhere else. Negatives are unreachable from the panel but arrive from old prefs.
local DEFAULT_HEIGHT_OFFSET = 2.5
local LOW_CLEARANCE = 0.35
-- Trail back as the lens rises or the view just tips down onto your own roof; < 1:1 so the kart
-- still grows in frame as you climb.
local HEIGHT_DIST_RATIO = 0.6
local cameraHeightOffset = DEFAULT_HEIGHT_OFFSET

local function readCameraHeight()
	local v = Players.LocalPlayer:GetAttribute(CAMERA_HEIGHT_PREF)
	cameraHeightOffset = if typeof(v) == "number"
		then math.clamp(v, HEIGHT_OFFSET_MIN, HEIGHT_OFFSET_MAX)
		else DEFAULT_HEIGHT_OFFSET
end

readCameraHeight()
Players.LocalPlayer:GetAttributeChangedSignal(CAMERA_HEIGHT_PREF):Connect(readCameraHeight)

-- Settings > Camera view. First person shares everything upstream (yaw, roll, shake, look-behind)
-- with the chase rig -- only where the lens sits and what it aims at change.
local CAMERA_VIEW_PREF = "Setting_CameraView"
-- Authored per template as a `FirstPersonEye` Attachment on the kart Body (docs/first-person.md).
-- The constants below are the fallback for a model with none, derived off the DRIVER SEAT: seats sit
-- from 2 studs below the pivot to 5.6 above it, so a box-derived height framed only road.
local FIRST_EYE_ATTACHMENT = "FirstPersonEye"
local FIRST_EYE_FORWARD = 0.8 -- ahead of the seat, so the rider's own head is behind the lens
local FIRST_EYE_UP = 3.2
-- Aimed down the road; the speed term is NEGATIVE because the lens opens 66->104 with speed and
-- the hood would otherwise climb the frame.
local FIRST_LOOK_DOWN = 3.8
local FIRST_SPEED_LOOK_DOWN = -1.2
local FIRST_FOV_BONUS = 8 -- the cockpit sees less of the kart than the chase rig; widen to compensate
-- Near-rigid: from inside the kart the chase rig's lag swings the bodywork across the frame.
local FIRST_YAW_TAU = 0.05
local firstPersonPref = false
local firstPersonShown = false -- last state handed to FirstPersonBody; edge-only, not per frame

local function readCameraView()
	firstPersonPref = Players.LocalPlayer:GetAttribute(CAMERA_VIEW_PREF) == "first"
end

readCameraView()
Players.LocalPlayer:GetAttributeChangedSignal(CAMERA_VIEW_PREF):Connect(readCameraView)

-- The keybind (`cameraView`) and the Settings > Camera dropdown write the SAME attribute.
function KartCamera.toggleView(): boolean
	local nextOn = not firstPersonPref
	Players.LocalPlayer:SetAttribute(CAMERA_VIEW_PREF, if nextOn then "first" else "third")
	return nextOn
end

local kartModel: Model? = nil
local stateRef: Types.KartState? = nil
local statsRef: KartConfigs.Stats? = nil
-- Resolved once at start(); a per-step lookup is three recursive FindFirstChild scans of the model.
local focusAttachment: Attachment? = nil
-- First-person eye in kart-local terms. Applied yaw-only like the chase rig, so kart pitch and roll
-- never throw it.
local firstEyeForward = 0
local firstEyeUp = 0
local firstEyeSide = 0 -- + is the kart's RIGHT; the offset cab seat is the whole reason this exists
local respawnConn: RBXScriptConnection? = nil
local freeLook: CameraFreeLook.Handle? = nil
local bound = false
local revertToken = 0 -- guards stop()'s deferred camera-type revert against a switch handover

local Sm = {
	yaw = 0,
	yawFast = 0, -- the near-rigid first-person yaw; kept warm so a mid-race view swap doesn't snap
	dist = 0,
	height = 0,
	lateral = 0,
	fov = 0,
	boostFov = 0,
	anchorY = 0,
	steer = 0,
	roll = 0,
	pitch = 0,
	landDip = 0,
	lookBehind = 0, -- 0 = chase, 1 = swept to front looking back
	revSpin = 0, -- 0..1 reverse-drift pivot blend; slackens the yaw lock
	vvel = 0,
	accelPunch = 0, -- 0..1 "gaining speed" signal for the elastic pull
	airBlend = 0, -- 0 = grounded follow, 1 = loose air follow
	speedLag = 0, -- trailing average of speed; gap vs current = the gain
	up = Vector3.yAxis,
	occlude = math.huge, -- allowed camera distance after the occlusion pull-in
	groundLift = 0, -- studs the ground clamp is currently raising the lens by
}

-- Ceiling on the smoothing step, matching CameraShake / CameraPunch. A 300ms hitch otherwise drives
-- every eased channel most of the way to its target in one frame and the lens lurches on recovery.
local MAX_STEP_DT = 1 / 15

-- A SPHERE, not a ray: a ray grazing a kerb, mesh seam or ramp lip is a per-frame coin flip, and
-- since the pull-in is instant every flip strobes the boom.
local OCCLUDE_PROBE_RADIUS = 0.5
local OCCLUDE_SKIN = 1.2 -- keep the near plane off the surface
local OCCLUDE_MIN = 3.0 -- never pull tighter than this, even in a corner
-- Roblox throws out of the whole RenderStep callback on a longer shapecast. The boom is ~18 studs, so
-- only a lens left at the arena the kart just left gets here; skip the probe rather than clamp it.
local OCCLUDE_MAX_PROBE = 1024
local OCCLUDE_RELEASE_TAU = 0.28
-- Above this |normal.Y| a hit is a floor, not a wall. 0.6 (~53°), not 0.7: Desert's ramps are built
-- at exactly 45.0° (normal.Y 0.7071), so seams and side faces on the way up read as walls.
local OCCLUDE_FLOOR_NORMAL = 0.6
-- World up alone can't tell a steep ramp from a wall; a hit facing the same way as the surface the
-- kart is ON is that surface -- lift over it, don't reel in.
local OCCLUDE_ROAD_DOT = 0.85 -- ~32° of slack, to cover suspension tilt in the kart's own normal
-- Head start only spent when the occlusion cast says we really are behind terrain (`buried` in
-- step): every stud of it is a stud of ceiling the probe could mistake for floor.
local GROUND_PROBE_UP = 8
local GROUND_PROBE_DOWN = 14
-- A sphere for the same reason the occlusion probe is one: a ray straddling a ramp lip hits the deck
-- one frame and the floor 10 studs below it the next, and the lift chases both.
local GROUND_PROBE_RADIUS = 0.6
local GROUND_CLEARANCE = 1.5
local GROUND_NORMAL_MIN = 0.5 -- a downward ray grazing a wall face is not a floor hit
-- Eased, not a raw clamp on camPos.Y: the probe result jumps by studs over a kerb, ramp lip, kart or
-- streaming boundary, and a raw clamp made each one a vertical teleport. Fast up, slow down.
local GROUND_LIFT_RISE_TAU = 0.08
local GROUND_LIFT_FALL_TAU = 0.22
-- `buried` moves the probe origin 8 studs, so it is a bistable switch on a single cast; held briefly
-- once set, or a frame that happens to miss teleports the probe back down.
local BURIED_HOLD = 0.2
local buriedUntil = 0
local LIFT_FREEZE_MAX = 2
local liftFrozenSince: number? = nil
local liftFreezeWarned = false
local occludeParams = RaycastParams.new()
occludeParams.FilterType = Enum.RaycastFilterType.Exclude
occludeParams.RespectCanCollide = true -- decorative non-collidable art must not yank the camera

-- Other players' karts and characters are traffic, not scenery: registering them yanked the lens in
-- whenever one drove behind you. Rebuilt on an interval -- it only changes on a spawn or a join.
local FILTER_REFRESH = 0.25
local filterAge = math.huge
local ignoreList: { Instance } = {}

-- `roadNormal` is the kart's own ground normal, so a ramp reads as road at any pitch, a wall never.
-- `groundInst` is the part the kart is standing on, and it outranks both normals: climbing a ramp
-- off-centre, the line back to the lens leaves through the ramp's SIDE face, whose normal is neither
-- floor-like nor parallel to the deck. Read as a wall, that face reeled the boom in -- and the
-- pull-in is instant -- so the lens snapped down a stud from the surface it was driving on.
local function isRoadLike(normal: Vector3, roadNormal: Vector3?, inst: Instance?, groundInst: Instance?): boolean
	if inst ~= nil and inst == groundInst then
		return true
	end
	if math.abs(normal.Y) >= OCCLUDE_FLOOR_NORMAL then
		return true
	end
	return roadNormal ~= nil and normal:Dot(roadNormal) >= OCCLUDE_ROAD_DOT
end

-- Framing scale from the mounted kart's measured silhouette; 1 = the reference kart.
local sizeMul = 1

local prevYaw = 0
local prevCamY = 0
-- Kart_CAMERA_LOG triggers on a SIGN REVERSAL in the lens's vertical velocity, not per frame: a line
-- every frame at 60Hz buries the event in the Output cap.
local CAM_LOG_MIN_DY = 0.02 -- studs/frame below which a reversal is just arithmetic noise
local CAM_LOG_BURST = 6
local prevDY = 0
local prevBoom = 0
local prevDBoom = 0
local logBurst = 0
local revCount = 0
local prevAirborne = false
local prevBoosting = false
local prevSpectacle = false
local prevDrifting = false
local prevDriftTier = 0
local autoRearLatched = false
local autoRearDwell = 0
local lastPos = Vector3.zero
local primed = false
local lastAnchor: Vector3? = nil -- last kart pivot we framed; persists across stop/start for switch handover

-- Swoop from the grid pose the match view left us at to the resting chase pose instead of cutting.
local INTRO_DUR = 1.5
local introPending = false
local introFrom: CFrame? = nil
local introFromFov = 70
local introUntil = 0
local introDur = INTRO_DUR

-- The chase cam yields while MatchViewController owns the camera during Selection; the flag clearing
-- is what kicks off the intro swoop.
local matchHold = false
do
	local lp = Players.LocalPlayer
	if lp then
		local function readHold()
			local was = matchHold
			matchHold = lp:GetAttribute("MatchCameraHold") == true
			if was and not matchHold then
				-- primed=false snaps the chase channels so the swoop's target pose is stable.
				primed = false
				introPending = true
				introDur = INTRO_DUR
			end
		end
		readHold()
		lp:GetAttributeChangedSignal("MatchCameraHold"):Connect(readHold)
	end
end

-- Cached off their change signals rather than read per frame; rebound per mount.
local drowning = false
local warpFov = 0
local kartAttrConns: { RBXScriptConnection } = {}
local function watchKartAttrs(m: Model?)
	for _, c in kartAttrConns do
		c:Disconnect()
	end
	table.clear(kartAttrConns)
	if not m then
		drowning = false
		warpFov = 0
		return
	end
	local function readDrowning()
		drowning = m:GetAttribute("Drowning") == true
	end
	local function readWarpFov()
		local v = m:GetAttribute("BlackHoleWarpFov")
		warpFov = if typeof(v) == "number" then v else 0
	end
	readDrowning()
	readWarpFov()
	table.insert(kartAttrConns, m:GetAttributeChangedSignal("Drowning"):Connect(readDrowning))
	table.insert(kartAttrConns, m:GetAttributeChangedSignal("BlackHoleWarpFov"):Connect(readWarpFov))
end

local function liveSteer(): number
	-- Raw intent, not the integrator's eased value, so the camera peeks the instant A/D is pressed.
	return math.clamp(InputGather.snapshot().steer, -1, 1)
end

local function orbitFocus(fallback: Vector3): Vector3
	local m = kartModel
	if not m or not m.Parent then return fallback end

	local focus = focusAttachment
	if focus and focus.Parent then
		return focus.WorldPosition
	end

	local primary = m.PrimaryPart
	if primary and primary.Parent then
		local stats = statsRef
		if stats then return primary.CFrame:PointToWorldSpace(stats.KartCenter) end
		return primary.Position
	end

	local seat = m:FindFirstChild("DriverSeat", true)
	if seat and seat:IsA("BasePart") then return seat.Position end
	local vseat = m:FindFirstChildWhichIsA("VehicleSeat", true)
	if vseat then return vseat.Position end

	return m:GetPivot().Position
end

local function refreshOccludeFilter(dt: number)
	filterAge += dt
	if filterAge < FILTER_REFRESH then return end
	filterAge = 0
	table.clear(ignoreList)
	for _, folder in MatchScene.allKartFolders() do
		table.insert(ignoreList, folder)
	end
	if kartModel then table.insert(ignoreList, kartModel) end -- lobby/training karts can sit outside a scene
	for _, p in Players:GetPlayers() do
		local char = p.Character
		if char then table.insert(ignoreList, char) end
	end
	-- Drawn riders replace the real characters excluded above. A Humanoid re-enables collision on its
	-- limbs after BotRiderController makes them inert, so your own rig would occlude the lens.
	local riders = BotRiderController.ridersFolder()
	if riders then
		table.insert(ignoreList, riders)
	end
	occludeParams.FilterDescendantsInstances = ignoreList
end

local function readPose(): (Vector3, number)
	local pivot = (kartModel :: Model):GetPivot()
	local _, yaw = pivot:ToOrientation()
	return pivot.Position, yaw
end

-- Every park below is a latch that has stuck at least once: a camera claim whose owner was torn down
-- before it could unclaim, a MatchCameraHold the server never cleared, a Drowning flag left set by a
-- respawn that raced the attribute. Each one freezes the lens on a kart that is plainly still driving,
-- and none of them self-heals. So measure the park against the kart: parked this long while it drove
-- this far means the reason is dead, whatever it was.
local STALE_HOLD = 5
-- ...except our OWN pre-race latches, which are stale the moment the race is running. A foreign camera
-- claim can legitimately outlive 25 studs of kart travel (the podium cinematic flies a kart), so it
-- keeps the patient number; MatchCameraHold cannot -- it exists only while the kart is parked on the
-- grid, so five seconds of it is five seconds of driving away from a camera left on the start line.
local STALE_HOLD_OURS = 1.5
local STALE_TRAVEL = 25
-- A gap this long between two parked frames is the renderer having stopped (alt-tab, a streaming
-- hitch), not a park we watched happen: both tests below read ACROSS it and would both pass on the
-- first frame back, evicting a live owner. Re-baseline instead of judging.
local STALE_GAP = 1
local parkedSince: number? = nil
local parkedAt: Vector3? = nil
local parkedSeenAt: number? = nil

-- EVERY EARLY RETURN BELOW IS SILENT BY CONSTRUCTION, and a racer has no character for any of the
-- three safety nets to hand the lens back to -- so a stuck view arrived as a bug report with no log at
-- all. Latched: one line per episode, and one when it clears.
local stuckReason: string? = nil

local function stuck(reason: string)
	if stuckReason == reason then
		return
	end
	stuckReason = reason
	Log.print(string.format("[KartCamera] not driving the lens: %s", reason))
end

-- ONE NON-FINITE FRAME POISONS AN ACCUMULATOR FOR THE LIFE OF THE MOUNT: `+=` keeps NaN forever and
-- every comparison against it is false, so the channel never recovers. Only snap's outright assign
-- cleared it, which is why a stuck lens needed a respawn.
local function finite(n: number): boolean
	return n == n and n ~= math.huge and n ~= -math.huge
end

local function finiteVec(v: Vector3): boolean
	return finite(v.X) and finite(v.Y) and finite(v.Z)
end

local liftNanWarned = false
local poseNanWarned = false

-- NaN only, never infinity: `occlude` is legitimately math.huge until the first cast. Run ONLY off a
-- pose that already failed, so the per-frame path pays nothing for it. Names the channel because the
-- first one to show NaN downstream is usually a victim, not the source.
local function scrubChannels(): string?
	local found: string? = nil
	local sm = Sm :: any
	for k, v in pairs(Sm) do
		if typeof(v) == "number" then
			if v ~= v then
				found = found or k
				sm[k] = if k == "occlude" then math.huge else 0
			end
		elseif typeof(v) == "Vector3" then
			local vec = v :: Vector3
			if not (finite(vec.X) and finite(vec.Y) and finite(vec.Z)) then
				found = found or k
				sm[k] = if k == "up" then Vector3.yAxis else Vector3.zero
			end
		end
	end
	return found
end

local function unstuck()
	if stuckReason then
		Log.print(string.format("[KartCamera] driving the lens again (was: %s)", stuckReason))
		stuckReason = nil
	end
end

-- THE LENS IS BEING WRITTEN AND STILL IS NOT FOLLOWING. Every park above only catches a step that gave
-- up; a step that runs to the end with a pinned pose (a boom reeled to nothing, a ground clamp holding
-- an absolute height, an anchor that stopped answering) produces no log at all and looks identical from
-- the seat. Measured at the write, so it cannot disagree with what the player sees.
local FOLLOW_TRAVEL = 25
local FOLLOW_LENS_MIN = 3
local FOLLOW_GAP = 1
local followAnchor: Vector3? = nil
local followLens: Vector3? = nil
local followSeenAt: number? = nil
local followWarned = false
local STILL_SPEED = 15
local STILL_HOLD = 1.5
local STILL_TRAVEL = 5
local anchorStillAt: Vector3? = nil
local anchorStillSince: number? = nil
local anchorStillSeenAt: number? = nil
local staleWarned = false

local function notFollowing(anchor: Vector3, lens: Vector3, camDist: number, buried: boolean, firstPerson: boolean,
	speed: number, airborne: boolean)
	local now = os.clock()
	-- THE OTHER HALF: the lens tracks its anchor perfectly and the anchor is the WRONG KART. A rebind that
	-- missed leaves us framing a model nobody is driving, which no test above can see -- the pose is
	-- correct for the kart we were given. The sim's own speed is the second opinion.
	if speed > STILL_SPEED * Tuning.travelScale() then
		local at = anchorStillAt
		if at == nil or anchorStillSince == nil or now - (anchorStillSeenAt or now) > FOLLOW_GAP then
			anchorStillAt, anchorStillSince, anchorStillSeenAt = anchor, now, now
		else
			anchorStillSeenAt = now
			if (anchor - (at :: Vector3)).Magnitude >= STILL_TRAVEL then
				anchorStillAt, anchorStillSince = anchor, now
				if staleWarned then
					Log.print("[KartCamera] the kart we frame is moving again")
					staleWarned = false
				end
			elseif now - (anchorStillSince :: number) > STILL_HOLD and not staleWarned then
				staleWarned = true
				Log.print(string.format(
					"[KartCamera] the sim says %.0f studs/s but %s has not moved in %.1fs - framing a stale kart model?",
					speed, if kartModel then kartModel:GetFullName() else "<no model>", STILL_HOLD))
			end
		end
	else
		anchorStillAt, anchorStillSince = nil, nil
	end
	if followAnchor == nil or followLens == nil or now - (followSeenAt or now) > FOLLOW_GAP then
		followAnchor, followLens, followSeenAt = anchor, lens, now
		return
	end
	followSeenAt = now
	if (anchor - (followAnchor :: Vector3)).Magnitude < FOLLOW_TRAVEL then
		return
	end
	local lensMoved = (lens - (followLens :: Vector3)).Magnitude
	followAnchor, followLens = anchor, lens
	if lensMoved >= FOLLOW_LENS_MIN then
		if followWarned then
			Log.print("[KartCamera] the lens is following the kart again")
			followWarned = false
		end
		return
	end
	if followWarned then
		return
	end
	followWarned = true
	Log.print(string.format(
		"[KartCamera] kart drove %d studs and the lens moved %.1f - pinned at (%.0f, %.0f, %.0f)"
			.. " | occl=%.1f/%.1f lift=%.2f buried=%s airborne=%s firstPerson=%s",
		FOLLOW_TRAVEL, lensMoved, lens.X, lens.Y, lens.Z,
		Sm.occlude, camDist, Sm.groundLift, tostring(buried), tostring(airborne), tostring(firstPerson)))
end

local function parkedTooLong(reason: string, patience: number?): boolean
	local m = kartModel
	local now = os.clock()
	-- NO KART TO MEASURE AGAINST is itself the fault, not a reason to stop judging: bound with the model
	-- gone (destroyed, or streamed out to Parent=nil) never self-healed and never spoke.
	local pos = if m and m.Parent then m:GetPivot().Position else nil
	if parkedSince == nil or now - (parkedSeenAt or now) > STALE_GAP then
		parkedSince, parkedAt, parkedSeenAt = now, pos, now
		return false
	end
	parkedSeenAt = now
	-- The kart came back mid-park; re-baseline so the travel test gets a real pair of positions.
	if pos and not parkedAt then
		parkedSince, parkedAt = now, pos
		return false
	end
	local held = now - (parkedSince :: number)
	if held < (patience or STALE_HOLD) then
		return false
	end
	if pos and parkedAt then
		local travel = (pos - (parkedAt :: Vector3)).Magnitude
		if travel < STALE_TRAVEL then
			return false
		end
		parkedSince, parkedAt = now, pos
		Log.print(string.format("[KartCamera] parked on %s for %.0fs while the kart drove %.0f studs - releasing it",
			reason, held, travel))
		return true
	end
	parkedSince, parkedAt = now, pos
	Log.print(string.format("[KartCamera] parked on %s for %.0fs with no kart to follow - releasing it", reason, held))
	return true
end

local function step(rawDt: number)
	local dt = math.clamp(rawDt, 0, MAX_STEP_DT)
	-- Every early return below means we aren't driving the lens this frame. Drop the shake state
	-- with them, or a hit taken on the way into the garage fires when the chase cam comes back.
	if matchHold then
		CameraShake.reset()
		CameraPunch.reset()
		if not parkedTooLong("MatchCameraHold", STALE_HOLD_OURS) then
			stuck("MatchCameraHold is set")
			return -- the pre-race match view owns the camera; don't fight it
		end
		matchHold = false
	end
	-- Park while something else holds the camera (garage, spectate): we render at Camera priority and
	-- would otherwise overwrite their CFrame every frame. Staying bound means we resume on release.
	if not CameraKit.isTop(CAM_OWNER) then
		CameraShake.reset()
		CameraPunch.reset()
		local top = CameraKit.topName()
		if not (top and parkedTooLong("a " .. top .. " camera claim")) then
			stuck(string.format("%s holds the camera claim", top or "nobody"))
			return
		end
		CameraKit.evict(top :: string)
		return -- next frame, with the claim gone
	end
	parkedSince = nil
	local s = stateRef
	local m = kartModel
	local stats = statsRef
	if not s or not m or not m.Parent or not stats then
		stuck(string.format("bound with no kart to follow (state=%s model=%s parented=%s stats=%s)",
			tostring(s ~= nil), tostring(m ~= nil), tostring(m ~= nil and m.Parent ~= nil), tostring(stats ~= nil)))
		return
	end
	local cam = Workspace.CurrentCamera
	if not cam then
		stuck("no CurrentCamera")
		return
	end
	-- Hold the lens still through a water plunge; the respawn's pose jump then snaps it cleanly.
	if drowning then
		CameraShake.reset()
		CameraPunch.reset()
		if not parkedTooLong("Drowning") then
			stuck("the Drowning flag is set")
			return
		end
		drowning = false
	end
	unstuck()

	local punchFov, punchDolly = CameraPunch.step(dt)

	local pos, yaw = readPose()
	-- Upstream NaN (a sim pivot, a bad pose) must not reach the eased channels: once inside, every one
	-- of them latches and only a remount clears it.
	if not (finiteVec(pos) and finite(yaw)) then
		stuck(string.format("the kart pivot is not finite (pos=%s yaw=%s)", tostring(pos), tostring(yaw)))
		return
	end
	-- rawDt, not the clamped dt: the kart really did travel for the whole hitch.
	local travelled = (math.abs(s.velocity) + math.abs(s.verticalVel or 0))
		* math.max(rawDt, 0) * TUNE.TELEPORT_SPEED_SLACK
	local snap = (not primed) or ((pos - lastPos).Magnitude > TUNE.TELEPORT_THRESHOLD + travelled)
	if snap then buriedUntil = 0 end
	lastPos = pos
	lastAnchor = pos

	local speed = math.abs(s.velocity)
	local travel = Tuning.travelScale()
	local camMul = Tuning.travelCameraMul()
	local relNorm = math.clamp(speed / (stats.BaseTopSpeed * TUNE.SPEED_FEEL_CEILING), 0, 1)
	local absNorm = math.clamp(speed / (TUNE.ABS_SPEED_REF * Tuning.shownSpeedScale()), 0, 1)
	local speedNorm = (relNorm * (1 - TUNE.ABS_SPEED_WEIGHT) + absNorm * TUNE.ABS_SPEED_WEIGHT)
		^ TUNE.SPEED_NORM_EXP

	Sm.speedLag += (speed - Sm.speedLag) * alpha(dt, TUNE.ACCEL_LAG_TAU)
	local punchTarget = math.clamp((speed - Sm.speedLag) / (TUNE.ACCEL_REF * travel), 0, 1)

	-- boostActive, not boostTimer: the lens must not stay wide while the driver brakes or reverses
	-- through the tail of a boost.
	local boosting = s.boostActive
	local drifting = s.drift
	local airborne = not s.onGround
	local now = os.clock()
	local followAir = s.cameraFollowAirUntil ~= nil and now < s.cameraFollowAirUntil
	local spectacle = s.cameraSpectacleUntil ~= nil and now < s.cameraSpectacleUntil
	local giant = s.cameraGiantUntil ~= nil and now < s.cameraGiantUntil

	-- Only the AUTOMATIC rear-view stands down mid-drag; a held key is an explicit request and wins.
	local orbiting = freeLook ~= nil and freeLook.blend() > 0
	-- A reverse DRIFT is exempt: flipping the rig while the kart also spins reads as two rotations.
	local revDrift = drifting and s.velocity < 0
	local rearGate = travel * (if autoRearLatched then TUNE.REVERSE_LOOK_RELEASE else TUNE.REVERSE_LOOK_THRESHOLD)
	-- The dwell integrates both ways, so one frame either side of the gate never costs the view.
	if s.velocity < rearGate and not orbiting and not revDrift then
		autoRearDwell = math.min(autoRearDwell + dt, TUNE.REVERSE_LOOK_DWELL)
		if autoRearDwell >= TUNE.REVERSE_LOOK_DWELL then autoRearLatched = true end
	else
		autoRearDwell = math.max(0, autoRearDwell - dt)
		if autoRearDwell <= 0 then autoRearLatched = false end
	end
	local autoRear = autoRearLatched
	local lookBehindOn = (InputGather.isLookBehindHeld() or autoRear) and not spectacle
	local lookBehindTarget = if lookBehindOn then 1 else 0

	local riding = s.wallRideActive == true and s.wallRideNormal ~= nil
	local upTarget = if riding then (s.wallRideNormal :: Vector3) else Vector3.yAxis
	upTarget = if upTarget.Magnitude > 1e-3 then upTarget.Unit else Vector3.yAxis

	local distTarget = TUNE.IDLE_DIST
		+ (if boosting then TUNE.BOOST_DIST_BONUS else 0)
		+ (if drifting then TUNE.DRIFT_DIST_BONUS else 0)
		+ (if followAir then TUNE.FOLLOW_AIR_DIST_BONUS else 0)
		+ (if spectacle then TUNE.SPECTACLE_DIST_BONUS else 0)
		+ (if giant then TUNE.GIANT_DIST_BONUS else 0)
	local heightTarget = TUNE.IDLE_HEIGHT
		+ (if followAir then TUNE.FOLLOW_AIR_HEIGHT_BONUS else 0)
		+ (if spectacle then TUNE.SPECTACLE_HEIGHT_BONUS else 0)
		+ (if giant then TUNE.GIANT_HEIGHT_BONUS else 0)
	local fovTarget = TUNE.IDLE_FOV + (TUNE.TOP_FOV - TUNE.IDLE_FOV) * speedNorm
		+ (if spectacle then TUNE.SPECTACLE_FOV_BONUS else 0)
		+ (if giant then TUNE.GIANT_FOV_BONUS else 0)
	-- A cap-only boost (a drift release) gets a FRACTION of the opening: the stack is tuned against
	-- nitro, which shoves the kart forward, and a release does not.
	local boostFovTarget = if boosting
		then TUNE.BOOST_FOV_PEAK * (if s.boostCapOnly then TUNE.CAP_ONLY_FOV_SCALE else 1)
		else 0

	-- Clear the physical extent 1:1, then scale ONLY the breathing room beyond it: scaling the total
	-- pushes small karts absurdly close and double-counts the extent against the silhouette.
	local lookAhead = stats.KartHalfLength + (TUNE.LOOK_AHEAD - TUNE.REF_HALF_LENGTH) * sizeMul
	distTarget = stats.KartHalfLength + (distTarget - TUNE.REF_HALF_LENGTH) * sizeMul
	heightTarget = stats.CameraHalfHeight + (heightTarget - TUNE.REF_HALF_HEIGHT) * sizeMul

	-- The speed swing is deliberately unscaled by sizeMul: scaled, a truck drifted 35% further back
	-- at top speed than a go-kart and speed read as a function of model size.
	distTarget += (TUNE.TOP_DIST - TUNE.IDLE_DIST) * speedNorm
	heightTarget = math.max(
		heightTarget + (TUNE.TOP_HEIGHT - TUNE.IDLE_HEIGHT) * speedNorm,
		stats.CameraHalfHeight + TUNE.MIN_HEIGHT_OVER_KART
	)
	-- Ground rush is speed over lens height, so a lower travel scale pulls the chase lens in to keep it.
	distTarget = stats.KartHalfLength + (distTarget - stats.KartHalfLength) * camMul
	heightTarget = math.max(
		stats.CameraHalfHeight + (heightTarget - stats.CameraHalfHeight) * camMul,
		stats.CameraHalfHeight + TUNE.MIN_HEIGHT_OVER_KART
	)

	-- Per-skin rig offsets, added LAST so they are not scaled down on a small model.
	distTarget += stats.CameraDistBonus
	heightTarget += stats.CameraHeightBonus
	local heightFloor = stats.CameraHalfHeight
		+ (if cameraHeightOffset < 0 then LOW_CLEARANCE else TUNE.MIN_HEIGHT_OVER_KART)
	local tunedHeight = heightTarget
	heightTarget = math.max(heightTarget + cameraHeightOffset, heightFloor)
	-- Off the APPLIED lift, not the raw pref: a "Low" pick that the floor swallowed must not still
	-- pull the rig forward into the kart.
	distTarget += (heightTarget - tunedHeight) * HEIGHT_DIST_RATIO

	local steerIn = liveSteer()

	local slip = MathUtil.shortestArcDelta(s.yaw, s.velDirAngle)
	-- velDirAngle is an axis, not a heading, so the swing and bank mirror when travelling backwards.
	-- Eased across a band rather than flipped on the sign, or a standstill snaps both channels.
	local travelSign = math.clamp(s.velocity / (TUNE.SLIP_DIR_BAND * travel), -1, 1)
	-- FRAME THE TRAVEL LINE, NOT THE NOSE: velDirAngle is yaw - slip, so backing the slip out of the
	-- chase target lets the kart rotate ON SCREEN (the rear steps out) instead of dragging the whole
	-- world round with it. Clamped and forward-only: a wall slide snaps velDirAngle, and a reverse
	-- pivot already has revSpin slackening the lock.
	local yawTarget = yaw - math.clamp(slip, -stats.DriftMaxSlipAngle, stats.DriftMaxSlipAngle)
		* TUNE.DRIFT_TRAVEL_LOCK * math.max(travelSign, 0)
	local lateralTarget
	if drifting then
		lateralTarget = -math.clamp(slip / stats.DriftMaxSlipAngle, -1, 1) * TUNE.DRIFT_LATERAL * travelSign
	else
		lateralTarget = steerIn * TUNE.STEER_LATERAL * speedNorm
	end

	local rollTarget
	if spectacle then
		rollTarget = math.sin(now * TUNE.SPECTACLE_ROLL_FREQ) * TUNE.SPECTACLE_ROLL
	elseif drifting then
		rollTarget = -math.sign(slip) * TUNE.DRIFT_ROLL * travelSign
	else
		rollTarget = -steerIn * TUNE.STEER_ROLL * speedNorm
	end

	-- Smoothed vertical velocity, so only real ramps register.
	Sm.vvel += (s.verticalVel - Sm.vvel) * alpha(dt, TUNE.VVEL_TAU)
	local pitchTarget = math.clamp(Sm.vvel * TUNE.PITCH_FROM_VVEL, TUNE.MIN_PITCH, TUNE.MAX_PITCH)
	if s.cameraLookUpUntil ~= nil and now < s.cameraLookUpUntil then
		pitchTarget += TUNE.BEAMED_PITCH
	end

	local landed = prevAirborne and (not airborne) and (s.verticalVel <= TUNE.LAND_TRIGGER_VVEL)
	local tookOff = (not prevAirborne) and airborne
	local boostStarted = boosting and not prevBoosting
	local spectacleStarted = spectacle and not prevSpectacle
	local driftingNow = s.drift == true and not airborne
	local driftTier = if driftingNow then s.driftTier or 0 else 0
	local driftStarted = driftingNow and not prevDrifting
	local tierUp = driftingNow and driftTier > prevDriftTier and driftTier > 0
	prevAirborne = airborne
	prevBoosting = boosting
	prevSpectacle = spectacle
	prevDrifting = driftingNow
	prevDriftTier = driftTier

	if snap then
		Sm.yaw = yawTarget
		Sm.yawFast = yaw
		Sm.dist = distTarget
		Sm.height = heightTarget
		Sm.fov = fovTarget
		Sm.boostFov = boostFovTarget
		Sm.lateral = lateralTarget
		Sm.anchorY = pos.Y
		Sm.steer = steerIn
		Sm.roll = rollTarget
		Sm.pitch = pitchTarget
		Sm.landDip = 0
		Sm.vvel = s.verticalVel
		Sm.up = upTarget
		Sm.lookBehind = lookBehindTarget
		Sm.revSpin = if revDrift then 1 else 0
		Sm.accelPunch = 0
		Sm.speedLag = speed
		Sm.airBlend = if airborne and not followAir then 1 else 0
		CameraShake.reset() -- a teleport/respawn must not carry the last hit's shake through the cut
		CameraPunch.reset()
		primed = true
	else
		local airTarget = if airborne and not followAir then 1 else 0
		Sm.airBlend += (airTarget - Sm.airBlend) * alpha(dt, TUNE.AIR_BLEND_TAU)
		-- Scaled per skin: the shared taus assume a kart that meets a ramp nose-first.
		local yTau = (TUNE.GROUND_Y_TAU + (TUNE.AIR_Y_TAU - TUNE.GROUND_Y_TAU) * Sm.airBlend)
			* stats.CameraYTauScale
		local boostFovTau = if (boosting and Sm.boostFov < boostFovTarget)
			then TUNE.BOOST_FOV_ATTACK_TAU else TUNE.BOOST_FOV_DECAY_TAU

		if spectacle then
			Sm.yaw += TUNE.SPECTACLE_ORBIT_RATE * dt -- lazy showcase orbit, not the spin
		else
			local yawTau = TUNE.YAW_TAU + (TUNE.REV_SPIN_YAW_TAU - TUNE.YAW_TAU) * Sm.revSpin
			Sm.yaw += MathUtil.shortestArcDelta(yawTarget, Sm.yaw) * alpha(dt, yawTau / cameraSpeed)
		end
		-- The nose, not the travel line: in the cockpit the lens IS the bodywork, so a slide has to
		-- swing the view with it.
		Sm.yawFast += MathUtil.shortestArcDelta(yaw, Sm.yawFast) * alpha(dt, FIRST_YAW_TAU / cameraSpeed)
		Sm.dist += (distTarget - Sm.dist) * alpha(dt, TUNE.DIST_TAU)
		Sm.height += (heightTarget - Sm.height) * alpha(dt, TUNE.HEIGHT_TAU)
		Sm.fov += (fovTarget - Sm.fov) * alpha(dt, TUNE.FOV_TAU)
		Sm.lateral += (lateralTarget - Sm.lateral) * alpha(dt, TUNE.LATERAL_TAU)
		Sm.anchorY += (pos.Y - Sm.anchorY) * alpha(dt, yTau)
		Sm.boostFov += (boostFovTarget - Sm.boostFov) * alpha(dt, boostFovTau)
		Sm.steer += (steerIn - Sm.steer) * alpha(dt, TUNE.STEER_TAU)
		Sm.roll += (rollTarget - Sm.roll) * alpha(dt, TUNE.ROLL_TAU)
		Sm.pitch += (pitchTarget - Sm.pitch) * alpha(dt, TUNE.PITCH_TAU)
		Sm.up = Sm.up:Lerp(upTarget, alpha(dt, TUNE.WALL_UP_TAU))
		Sm.accelPunch += (punchTarget - Sm.accelPunch) * alpha(dt, TUNE.ACCEL_PUNCH_TAU)
		Sm.lookBehind += (lookBehindTarget - Sm.lookBehind) * alpha(dt, TUNE.LOOK_BEHIND_TAU / cameraSpeed)
		Sm.revSpin += ((if revDrift then 1 else 0) - Sm.revSpin) * alpha(dt, TUNE.REV_SPIN_BLEND_TAU)
		if landed then Sm.landDip = TUNE.LAND_DIP * stats.CameraLandDipScale end
		Sm.landDip += (0 - Sm.landDip) * alpha(dt, TUNE.HEIGHT_TAU)
	end

	-- The Body's visual front is local -X (see MathUtil.forwardFromYaw), not -Z. Look-behind adds up
	-- to PI to the framing yaw; everything downstream works in that rotated frame.
	local firstPerson = firstPersonPref and not spectacle
	if firstPerson ~= firstPersonShown then
		firstPersonShown = firstPerson
		FirstPersonBody.set(firstPerson)
	end
	-- Unconditional, unlike the body: a kart SWITCH remounts a different model without touching the
	-- first-person edge, and the new roof needs blanking.
	FirstPersonKart.set(kartModel, firstPerson)
	local viewYaw = (if firstPerson then Sm.yawFast else Sm.yaw) + Sm.lookBehind * math.pi
	local fwd = MathUtil.forwardFromYaw(viewYaw)
	local right = Vector3.new(-fwd.Z, 0, fwd.X)
	-- Raw Y in first person: Sm.anchorY is loose in the air, and a lens bolted to the kart must rise
	-- with it or the bodywork pumps in frame over every crest.
	local anchor = Vector3.new(pos.X, if firstPerson then pos.Y else Sm.anchorY, pos.Z)

	-- Skipped on a snap frame: the edges (airborne, boosting) are meaningless across a teleport.
	if not snap then
		if landed then
			local hit = math.clamp(
				(-s.verticalVel - SHAKE.LAND_MIN_VVEL) / (SHAKE.LAND_MAX_VVEL - SHAKE.LAND_MIN_VVEL), 0, 1)
			CameraShake.impulse(hit * SHAKE.LAND_MAX, -Vector3.yAxis)
			CameraPunch.fov(hit * SHAKE.LAND_FOV)
			CameraPunch.dolly(hit * SHAKE.LAND_DOLLY)
		end
		if tookOff and s.verticalVel > SHAKE.HOP_MIN_VVEL then
			local launch = math.clamp(
				(s.verticalVel - SHAKE.HOP_MIN_VVEL) / (SHAKE.HOP_MAX_VVEL - SHAKE.HOP_MIN_VVEL), 0, 1)
			CameraShake.impulse(launch * SHAKE.HOP_MAX, Vector3.yAxis)
			CameraPunch.fov(launch * SHAKE.HOP_FOV)
		end
		if boostStarted then
			-- Reference the TOP tier: against tier 3 a tier-4 release clamped at 1 and the two biggest
			-- drifts punched identically.
			local ref = math.max(stats.DriftReleaseBoost4Magnitude, stats.DriftReleaseBoost3Magnitude, 1)
			local strength = math.clamp(s.boostMagnitude / ref, 0, 1)
			local scale = if s.boostCapOnly then TUNE.CAP_ONLY_FOV_SCALE else 1
			CameraPunch.fov((SHAKE.BOOST_FOV + SHAKE.BOOST_FOV_AT_FULL * strength) * scale)
			CameraPunch.dolly(SHAKE.BOOST_DOLLY * scale)
		end
		if spectacleStarted then
			CameraShake.impulse(SHAKE.SPECTACLE)
		end
		if driftStarted then
			CameraShake.impulse(SHAKE.DRIFT_START_SHAKE, -Vector3.yAxis)
			CameraPunch.fov(SHAKE.DRIFT_START_FOV)
		end
		if tierUp then
			CameraShake.impulse(SHAKE.TIER_UP_SHAKE)
			CameraPunch.fov(SHAKE.TIER_UP_FOV + SHAKE.TIER_UP_FOV_PER * (driftTier - 1))
		end
	end

	local camPos, lookAt
	if firstPerson then
		-- firstEyeSide is the authored seat offset, NOT Sm.lateral: from the seat the drift swing just
		-- slides the bodywork out from under the lens.
		camPos = anchor
			+ fwd * firstEyeForward
			+ right * firstEyeSide
			+ Vector3.yAxis * (firstEyeUp - Sm.landDip)
		lookAt = camPos
			+ fwd * lookAhead
			+ right * (Sm.steer * TUNE.STEER_LOOK_AHEAD_BIAS * speedNorm)
			- Vector3.yAxis * (FIRST_LOOK_DOWN + stats.CameraLookDown + speedNorm * FIRST_SPEED_LOOK_DOWN)
			+ Vector3.yAxis * (Sm.pitch * lookAhead)
	else
		-- Every rig offset shrinks with the lens, so pulling it in keeps the same viewing angles.
		local chaseLook = stats.KartHalfLength + (lookAhead - stats.KartHalfLength) * camMul
		camPos = anchor
			- fwd * (Sm.dist + Sm.accelPunch * TUNE.ACCEL_DIST_BONUS * camMul + punchDolly)
			+ Vector3.yAxis * (Sm.height - Sm.landDip)
			+ right * (Sm.lateral * camMul)
		lookAt = anchor
			+ fwd * chaseLook
			+ right * (Sm.steer * TUNE.STEER_LOOK_AHEAD_BIAS * speedNorm * camMul)
			- Vector3.yAxis * ((TUNE.LOOK_DOWN_OFFSET + stats.CameraLookDown + speedNorm * TUNE.SPEED_LOOK_DOWN) * camMul)
			+ Vector3.yAxis * (Sm.pitch * chaseLook)
	end

	local focus = orbitFocus(anchor)
	local blend = 0
	-- The chase lens ORBITS the kart; the first-person lens TURNS on the spot, since moving it would
	-- pull the eye out of the seat and lerping onto the focus would spin back onto the kart.
	local fl = freeLook
	if fl then
		fl.step(dt, cameraSpeed)
		blend = fl.blend()
		if blend > 0 then
			if firstPerson then
				lookAt = camPos + fl.rotate(lookAt - camPos, right)
			else
				camPos = fl.applyOffset(camPos, focus, right)
			end
		end
	end
	-- Two separate moves: a WALL pulls in along the view axis, a ROAD (ramps included) leaves the
	-- distance alone and lifts the lens clear. Treating both as "pull in" dragged the camera down.
	refreshOccludeFilter(dt)

	-- Held through the air too: after a ramp launch the deck we just left is what the ray behind us
	-- keeps hitting, and it is no more a wall in flight than on the way up.
	local groundNormal = s.lastGroundNormal
	local roadNormal = if typeof(groundNormal) == "Vector3" and groundNormal.Magnitude > 1e-3
		then groundNormal.Unit
		else nil
	local groundInst = s.lastGroundInstance

	local toCam = camPos - anchor
	local camDist = toCam.Magnitude
	local occHit: RaycastResult? = nil
	-- Both the boom and the ground clamp keep a TRAILING lens out of the world; in first person the
	-- lens is inside the kart's footprint, so they would reel it onto the axle and push it through
	-- the roof.
	if camDist > 1e-3 and not firstPerson then
		if camDist <= OCCLUDE_MAX_PROBE then
			occHit = Workspace:Spherecast(anchor, OCCLUDE_PROBE_RADIUS, toCam, occludeParams)
		end
		local hit = occHit
		-- Distance (how far the sphere's centre swept), not (Position - anchor): a spherecast's
		-- Position is the contact point, a radius off the sweep axis. Radius comes back out of the
		-- skin so the near-plane clearance is exactly what it was on the ray.
		local allowed = if hit and not isRoadLike(hit.Normal, roadNormal, hit.Instance, groundInst)
			then math.max(hit.Distance - (OCCLUDE_SKIN - OCCLUDE_PROBE_RADIUS), OCCLUDE_MIN)
			else camDist
		if snap or allowed < Sm.occlude then
			Sm.occlude = allowed
		else
			Sm.occlude += (allowed - Sm.occlude) * alpha(dt, OCCLUDE_RELEASE_TAU)
		end
		camPos = anchor + toCam / camDist * math.min(camDist, Sm.occlude)
	end

	-- Ground clamp: probe down onto whatever is under the lens and float above it. This is what
	-- keeps the camera out of a ramp, and it can only ever raise the rig, never lower it.
	--
	-- The head start only applies when the kart->lens ray was blocked by something floor-like, i.e.
	-- the lens really is on the far side of terrain. In open air it is 0, so the probe cannot reach
	-- up and mistake a bridge deck or tunnel roof a few studs overhead for our road and slam the rig
	-- onto it. The lift then rides an eased channel, so a probe that misses entirely (void,
	-- unstreamed terrain, a ramp lip flickering in and out) decays instead of dropping in one frame.
	if occHit ~= nil and isRoadLike(occHit.Normal, roadNormal, occHit.Instance, groundInst) then
		buriedUntil = now + BURIED_HOLD
	end
	local buried = now < buriedUntil
	local probeUp = if buried then GROUND_PROBE_UP else 0
	local groundHit = if firstPerson then nil else Workspace:Spherecast(
		camPos + Vector3.yAxis * probeUp,
		GROUND_PROBE_RADIUS,
		Vector3.yAxis * -(probeUp + GROUND_PROBE_DOWN),
		occludeParams)
	local liftTarget = 0
	-- The road normal earns a hit here too, so a ramp too steep for GROUND_NORMAL_MIN still lifts the
	-- lens out of itself instead of leaving it buried in the deck. Dot only, not isRoadLike: that one
	-- takes |Y|, which down here would also accept a surface facing away from us.
	local onRoad = roadNormal ~= nil and groundHit ~= nil
		and groundHit.Normal:Dot(roadNormal :: Vector3) >= OCCLUDE_ROAD_DOT
	if groundHit and (groundHit.Normal.Y >= GROUND_NORMAL_MIN or onRoad) then
		-- Contact point + the radius the sphere is held off by: on a slope the touch point sits a
		-- radius DOWN-hill of the sweep axis, and clamping to it leaves the lens in the deck.
		local surfaceY = groundHit.Position.Y + GROUND_PROBE_RADIUS * groundHit.Normal.Y
		liftTarget = math.max(surfaceY + GROUND_CLEARANCE - camPos.Y, 0)
	end
	if not finite(liftTarget) then
		if not liftNanWarned then
			liftNanWarned = true
			warn(string.format(
				"[KartCamera] ground probe returned a non-finite lift - clamped to 0 | hit=%s pos=%s normal=%s camY=%s",
				if groundHit and groundHit.Instance then groundHit.Instance:GetFullName() else "nil",
				if groundHit then tostring(groundHit.Position) else "nil",
				if groundHit then tostring(groundHit.Normal) else "nil",
				tostring(camPos.Y)))
		end
		liftTarget = 0
	end
	-- Rises any time, but only FALLS with wheels down. The lift is what carried the lens over the
	-- ramp, and the ground drops out from under it at the lip -- releasing it there sinks the lens
	-- through the deck it just cleared, in the same beat the kart is launching off it.
	if snap then
		Sm.groundLift = liftTarget
		liftFrozenSince = nil
	elseif liftTarget > Sm.groundLift then
		Sm.groundLift += (liftTarget - Sm.groundLift) * alpha(dt, GROUND_LIFT_RISE_TAU)
		liftFrozenSince = nil
	elseif not airborne then
		Sm.groundLift += (liftTarget - Sm.groundLift) * alpha(dt, GROUND_LIFT_FALL_TAU)
		liftFrozenSince = nil
	else
		-- THE ONLY UNBOUNDED LATCH IN THIS BLOCK. A kart that never reads grounded again holds the lift
		-- at its peak until a snap, and a remount was the only thing that produced one -- so the lens
		-- stayed parked above the road for the rest of the life. A ramp hop is far under the ceiling.
		liftFrozenSince = liftFrozenSince or now
		if now - (liftFrozenSince :: number) > LIFT_FREEZE_MAX then
			if not liftFreezeWarned then
				liftFreezeWarned = true
				Log.print(string.format(
					"[KartCamera] ground lift frozen at %.1f studs for %.0fs while airborne - releasing it",
					Sm.groundLift, LIFT_FREEZE_MAX))
			end
			Sm.groundLift += (liftTarget - Sm.groundLift) * alpha(dt, GROUND_LIFT_FALL_TAU)
		end
	end
	if liftFrozenSince == nil then
		liftFreezeWarned = false
	end
	if not finite(Sm.groundLift) then
		Sm.groundLift = liftTarget
	end
	camPos += Vector3.yAxis * Sm.groundLift

	local finalLookAt = if firstPerson then lookAt else lookAt:Lerp(focus, blend)

	-- Kart_CAMERA_LOG. Every channel that can move the lens VERTICALLY, plus the two per-frame casts
	-- that feed them, because "the camera shakes up and down" has three candidate owners and the only
	-- way to tell them apart is to watch dY against them: the anchor (the kart itself is moving), the
	-- ground clamp (the probe is flickering), or the occlusion boom (a wall behind you is reeling the
	-- rig in, which changes where the ground probe starts and so moves the lift too).
	local dY = camPos.Y - prevCamY
	-- BOTH axes, because the lens can throb without moving vertically at all: the boom reels in along
	-- a sloped axis and the ground clamp, which targets an ABSOLUTE height, lifts it straight back --
	-- pinning camY while the rig surges in and out. Measured that exact signature (camY range 0.00,
	-- boom range 1.39) before this trigger existed, so a vertical-only test would print nothing.
	local boom = math.min(camDist, Sm.occlude)
	local dBoom = boom - prevBoom
	if DebugFlags.read("CAMERA_LOG") then
		local function flipped(d: number, prev: number): boolean
			return math.abs(d) > CAM_LOG_MIN_DY and math.abs(prev) > CAM_LOG_MIN_DY
				and ((d > 0) ~= (prev > 0))
		end
		local reversed = flipped(dY, prevDY) or flipped(dBoom, prevDBoom)
		if reversed then
			revCount += 1
			logBurst = CAM_LOG_BURST
		end
		if logBurst > 0 then
			logBurst -= 1
			Log.printf(
				"[CAMERA]%s rev=%3d dt=%3.0fms camY=%7.2f dY=%+6.2f boom=%5.1f dB=%+6.2f | anchorY=%7.2f lift=%5.2f"
					.. " | occl=%5.1f/%5.1f hit=%-5s road=%-5s rn=(%+.2f,%+.2f,%+.2f) | dYaw=%+.3f%s",
				if reversed then " REV" else "    ", revCount,
				dt * 1000, camPos.Y, dY, boom, dBoom, Sm.anchorY, Sm.groundLift,
				Sm.occlude, camDist, tostring(occHit ~= nil), tostring(buried),
				(roadNormal or Vector3.zero).X, (roadNormal or Vector3.zero).Y, (roadNormal or Vector3.zero).Z,
				Sm.yaw - prevYaw, if snap then " SNAP" else "")
		end
	end
	prevDY = dY
	prevDBoom = dBoom
	prevBoom = boom
	prevCamY = camPos.Y
	prevYaw = Sm.yaw

	-- Bake roll around the view axis so the horizon tips without changing the look
	-- direction. Up eases onto the wall during a ride; guard the degenerate case
	-- where up is nearly parallel to the view.
	local up = if Sm.up.Magnitude > 1e-3 then Sm.up.Unit else Vector3.yAxis
	local viewDir = finalLookAt - camPos
	if viewDir.Magnitude > 1e-3 and math.abs(viewDir.Unit:Dot(up)) > 0.99 then
		up = Vector3.yAxis
	end
	local targetCF = CFrame.lookAt(camPos, finalLookAt, up) * CFrame.fromAxisAngle(Vector3.zAxis, Sm.roll)
	-- warpFov is the additive FOV warp fed by BlackHole (spaghettification): widens the view as the
	-- kart is pulled into a hole. 0 when no hole is acting on this kart.
	--
	-- The player's own offset is added AFTER the ceiling, not into it: inside the clamp a wide setting
	-- was swallowed at speed (the stack already sits at MAX_FOV there) and only read at a standstill.
	--
	-- An enclosed kart pins the cockpit lens (stats.FirstPersonFov): the whole reactive stack reads as
	-- the cabin breathing in and out of frame when the frame IS the cabin. The player's own offset
	-- still applies -- it is a comfort setting, not part of the speed feel.
	local pinned = if firstPerson then stats.FirstPersonFov else nil
	local targetFov = math.clamp(
		(if pinned then pinned else math.clamp(
			Sm.fov + Sm.boostFov + Sm.accelPunch * TUNE.ACCEL_FOV_BONUS + punchFov + warpFov,
			1, TUNE.MAX_FOV
		) + (if firstPerson then FIRST_FOV_BONUS else 0)) + CameraFov.offset(),
		1, 120 -- Roblox silently caps here
	)

	-- Cinematic intro swoop: on the first frame after the match view hands off, grab the pose it left the
	-- camera at, then ease the whole CFrame + FOV to the (static, parked-kart) chase target over INTRO_DUR.
	if introPending then
		introFrom = cam.CFrame
		introFromFov = cam.FieldOfView
		introUntil = now + introDur
		introPending = false
	end
	local outCF, outFov = targetCF, targetFov
	if introFrom and now < introUntil then
		local a = 1 - (introUntil - now) / introDur
		a = a * a * (3 - 2 * a) -- smoothstep ease-in-out
		outCF = (introFrom :: CFrame):Lerp(targetCF, a)
		outFov = introFromFov + (targetFov - introFromFov) * a
	else
		introFrom = nil
	end
	-- Shake rides on top of the finished pose (intro included) so it never feeds back into the
	-- smoothed channels -- they frame the kart, this layer only kicks the lens.
	-- A NaN CFrame write is silently DISCARDED by the engine, so the lens holds its last pose while
	-- FieldOfView (a separate float) keeps updating -- the exact "it stopped following but it's alive"
	-- report. Re-prime instead: the next step snaps, which assigns every eased channel outright.
	local shaken = CameraShake.apply(outCF, dt)
	if not (finiteVec(shaken.Position) and finite(outFov)) then
		local culprit = scrubChannels()
		if not poseNanWarned then
			poseNanWarned = true
			warn(string.format("[KartCamera] refused a non-finite camera pose (pos=%s fov=%s) - reset %s, re-priming",
				tostring(shaken.Position), tostring(outFov), culprit or "no channel (the anchor itself is bad)"))
		end
		primed = false
		return
	end
	poseNanWarned = false
	cam.CFrame = shaken
	cam.FieldOfView = outFov
	notFollowing(pos, outCF.Position, camDist, buried, firstPerson, speed, airborne)
end

-- On respawn Roblox reverts the camera; re-assert Scriptable, rebuild free-look,
-- and force the next step to snap so we don't ease through the spawn transient.
local function onCharacterAdded()
	local cam = Workspace.CurrentCamera
	if cam then cam.CameraType = Enum.CameraType.Scriptable end
	if freeLook then
		freeLook.detach()
		freeLook = CameraFreeLook.attach()
	end
	primed = false
end

function KartCamera.start(model: Model, state: Types.KartState, stats: KartConfigs.Stats)
	if bound then KartCamera.stop() end

	kartModel = model
	stateRef = state
	statsRef = stats
	watchKartAttrs(model)
	local focus = model:FindFirstChild("CameraFocus", true)
		or model:FindFirstChild("CameraFocusAttachment", true)
		or model:FindFirstChild("FocusAttachment", true)
	focusAttachment = if focus and focus:IsA("Attachment") then focus else nil
	-- Kart forward is body-local -X and its right is -Z (see MathUtil.forwardFromYaw), which is what
	-- flips the signs coming out of both the attachment and the seat.
	local eye = model:FindFirstChild(FIRST_EYE_ATTACHMENT, true)
	if eye and eye:IsA("Attachment") then
		local p = model:GetPivot():ToObjectSpace(eye.WorldCFrame).Position
		firstEyeForward, firstEyeUp, firstEyeSide = -p.X, p.Y, -p.Z
	else
		local seat = model:FindFirstChildWhichIsA("Seat", true) or model:FindFirstChildWhichIsA("VehicleSeat", true)
		firstEyeSide = 0
		if seat then
			local seatLocal = model:GetPivot():ToObjectSpace(seat.CFrame).Position
			firstEyeForward = -seatLocal.X + FIRST_EYE_FORWARD
			firstEyeUp = seatLocal.Y + seat.Size.Y / 2 + FIRST_EYE_UP
		else
			firstEyeForward = stats.KartHalfLength * 0.1
			firstEyeUp = stats.CameraHalfHeight * 0.5
		end
	end
	local silhouette = math.sqrt(stats.KartHalfWidth ^ 2 + stats.CameraHalfHeight ^ 2)
	sizeMul = math.clamp((silhouette / TUNE.REF_SILHOUETTE) ^ TUNE.SIZE_COMPENSATION,
		TUNE.SIZE_MUL_MIN, TUNE.SIZE_MUL_MAX)
	prevYaw = 0
	prevCamY = 0
	prevDY, prevBoom, prevDBoom, logBurst, revCount = 0, 0, 0, 0, 0
	filterAge = math.huge -- the mounted kart changed; rebuild the ignore list on the next step
	revertToken += 1 -- cancel any pending stop() revert; this is a live handover

	-- Smooth handover: a kart SWITCH remounts a kart right where we were just framing. Keep the
	-- eased channels and let the next step ease into the new pose, rather than snapping the whole
	-- rig up to the chase pose. A fresh spawn / real teleport (far pivot) still snaps.
	local newPivot = model:GetPivot().Position
	if lastAnchor ~= nil and (newPivot - (lastAnchor :: Vector3)).Magnitude <= TUNE.TELEPORT_THRESHOLD then
		lastPos = newPivot
		primed = true
	else
		lastPos = Vector3.zero
		primed = false
	end

	local cam = Workspace.CurrentCamera
	if cam then
		cam.CameraType = Enum.CameraType.Scriptable
	end

	local lp = Players.LocalPlayer
	if lp then
		respawnConn = lp.CharacterAdded:Connect(onCharacterAdded)
	end
	freeLook = CameraFreeLook.attach()

	RunService:BindToRenderStep(BIND_NAME, Enum.RenderPriority.Camera.Value, step)
	bound = true
	CameraKit.claim(CAM_OWNER, CameraKit.Scope.Global, CameraKit.Priority.Background)
end

-- For KartController.audit: a view can be attached and driving while the lens is not bound to
-- anything, which looks from the seat exactly like the camera having come off the kart.
function KartCamera.isBound(): boolean
	return bound
end

-- The resting chase pose for the mounted kart at its current speed (step's rig, no drift/steer/punch): a lens
-- that hands back can already be standing here, so the handoff has nothing left to settle. nil in first person.
function KartCamera.chasePose(): CFrame?
	local s, stats, m = stateRef, statsRef, kartModel
	if not s or not stats or not m or not m.Parent or firstPersonPref then
		return nil
	end
	local pos, yaw = readPose()
	local speed = math.abs(s.velocity)
	local camMul = Tuning.travelCameraMul()
	local relNorm = math.clamp(speed / (stats.BaseTopSpeed * TUNE.SPEED_FEEL_CEILING), 0, 1)
	local absNorm = math.clamp(speed / (TUNE.ABS_SPEED_REF * Tuning.shownSpeedScale()), 0, 1)
	local speedNorm = (relNorm * (1 - TUNE.ABS_SPEED_WEIGHT) + absNorm * TUNE.ABS_SPEED_WEIGHT) ^ TUNE.SPEED_NORM_EXP
	local minHeight = stats.CameraHalfHeight + TUNE.MIN_HEIGHT_OVER_KART
	local dist = stats.KartHalfLength + (TUNE.IDLE_DIST - TUNE.REF_HALF_LENGTH) * sizeMul
		+ (TUNE.TOP_DIST - TUNE.IDLE_DIST) * speedNorm
	local height = math.max(stats.CameraHalfHeight + (TUNE.IDLE_HEIGHT - TUNE.REF_HALF_HEIGHT) * sizeMul
		+ (TUNE.TOP_HEIGHT - TUNE.IDLE_HEIGHT) * speedNorm, minHeight)
	dist = stats.KartHalfLength + (dist - stats.KartHalfLength) * camMul + stats.CameraDistBonus
	height = math.max(stats.CameraHalfHeight + (height - stats.CameraHalfHeight) * camMul, minHeight)
		+ stats.CameraHeightBonus
	local tuned = height
	height = math.max(height + cameraHeightOffset,
		stats.CameraHalfHeight + (if cameraHeightOffset < 0 then LOW_CLEARANCE else TUNE.MIN_HEIGHT_OVER_KART))
	dist += (height - tuned) * HEIGHT_DIST_RATIO
	local fwd = MathUtil.forwardFromYaw(yaw)
	local lookAhead = stats.KartHalfLength + (TUNE.LOOK_AHEAD - TUNE.REF_HALF_LENGTH) * sizeMul
	local chaseLook = stats.KartHalfLength + (lookAhead - stats.KartHalfLength) * camMul
	local camPos = pos - fwd * dist + Vector3.yAxis * height
	local lookAt = pos + fwd * chaseLook
		- Vector3.yAxis * ((TUNE.LOOK_DOWN_OFFSET + stats.CameraLookDown + speedNorm * TUNE.SPEED_LOOK_DOWN) * camMul)
	return CFrame.lookAt(camPos, lookAt)
end

-- A lens that held the camera (a roll) hands back through a short swoop instead of a cut to the chase pose.
function KartCamera.handoff(seconds: number)
	primed = false
	introPending = true
	introDur = math.max(seconds, 1e-3)
end

function KartCamera.stop()
	if bound then
		RunService:UnbindFromRenderStep(BIND_NAME)
		bound = false
		CameraKit.unclaim(CAM_OWNER) -- a kart SWITCH re-claims inside the grace window
	end
	if freeLook then
		freeLook.detach()
		freeLook = nil
	end
	if respawnConn then
		respawnConn:Disconnect()
		respawnConn = nil
	end

	-- Defer handing the camera back to Roblox's default. A kart SWITCH calls stop() then start()
	-- within a frame or two; deferring lets the incoming start() cancel this (via revertToken) so the
	-- camera never flashes to the character cam mid-switch — the renderstep is already unbound, so it
	-- just holds its last pose, then eases. Only a real teardown (no start() follows) actually reverts.
	-- The body comes back with the chase rig. Immediately, not on the deferred revert below: a stop()
	-- that hands over to another camera owner (garage, spectate) must not leave you handless there.
	if firstPersonShown then
		firstPersonShown = false
		FirstPersonBody.set(false)
	end
	FirstPersonKart.set(nil, false) -- the kart outlives this camera (showcase, podium): give its roof back

	revertToken += 1
	local myToken = revertToken
	task.delay(0.2, function()
		if myToken ~= revertToken or bound then
			return -- a start() handover superseded this stop
		end
		-- If another system claimed the camera in the meantime (garage, spectate), it owns it now —
		-- don't yank it back. This used to compare CFrames as a proxy for "someone else took it",
		-- which missed any owner that hadn't moved the camera yet and left it stranded.
		-- A DRAWN rider has no character to hand the lens to (PlayerRider.stow), so releasing here does
		-- not restore a view -- it drops the chase cam for a detach the next bind undoes. The real exit
		-- is covered by MatchCameraScope, which releases on the way out of the zone.
		if not CameraKit.isOwned() and Players.LocalPlayer.Character then
			CameraKit.release()
		elseif not CameraKit.isOwned() then
			Log.print("[KartCamera] stopped with nobody owning the camera and no character to hand it to - the lens holds its last pose")
		end
		kartModel = nil
		-- The filter outlives the mount: it pins the kart model and every player's character, and
		-- nothing rebuilds it until the next start().
		table.clear(ignoreList)
		occludeParams.FilterDescendantsInstances = ignoreList
		filterAge = math.huge
		stateRef = nil
		statsRef = nil
		focusAttachment = nil
		primed = false
		watchKartAttrs(nil)
	end)
end

return KartCamera
