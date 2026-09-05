--!strict
--@title: KartCamera
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Driver-only chase camera (no replication), bound at Camera priority. Reads live
	KartState plus the rendered pivot, writes Camera.CFrame / FieldOfView.

	GOTCHA -- anchor is kartModel:GetPivot(), NOT state.position: the pivot is the pose
	the player actually sees (interpolated, tilt-applied, reconciliation baked in).

	All smoothed channels live in one `Sm` record so a teleport-sized pivot jump snaps
	them together. Framing reacts to speed, accel, drift, airtime, float, Giant,
	spectacle fling, wall-ride, and look-behind.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local KartConfigs = require(Kart:WaitForChild("Config"):WaitForChild("KartConfigs"))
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

-- Feel constants. Low seat, tight yaw lock, drift swings the camera to the
-- outside, steering peeks into the corner, speed + boost open the lens.
local TUNE = table.freeze({
	-- Trail distance: idle -> top (the rig drops back at speed so the kart sits deeper in
	-- an already-widened lens), plus additive bonuses for boost / ability-float / spectacle / giant.
	IDLE_DIST = 12.5,
	TOP_DIST = 14,
	BOOST_DIST_BONUS = 3,
	FOLLOW_AIR_DIST_BONUS = 8,
	FOLLOW_AIR_HEIGHT_BONUS = 4,

	-- Giant Mode: lift + back off + a touch wider so the oversized kart fits.
	GIANT_DIST_BONUS = 11,
	GIANT_HEIGHT_BONUS = 13,
	GIANT_FOV_BONUS = 6,

	-- Ground rush is the strongest speed cue and scales with 1/height, so the rig drops
	-- hard at speed while SPEED_LOOK_DOWN angles the view down the road, keeping
	-- near-field ground motion in frame.
	IDLE_HEIGHT = 6.75,
	TOP_HEIGHT = 5.0,
	SPEED_LOOK_DOWN = 4.5,
	-- Floor over the measured roof line: the speed drop is unscaled, so an unusually tall or
	-- squat model could otherwise sink the lens into its own bodywork.
	MIN_HEIGHT_OVER_KART = 1.2,

	LOOK_AHEAD = 12,
	-- Shared floor for how far below the kart the aim point sits; a skin adds to it via
	-- stats.CameraLookDown when it wants the lens tipped down onto the driver.
	LOOK_DOWN_OFFSET = 0.5,

	-- Every distance above is authored against a reference kart, and the roster spans ~2x in
	-- length (Kart2 10.3 studs, Kart7_RoadHog 19.9). A skin is not its base kart's size either
	-- — Kart1_HoverKart is 52% wider than Kart1 — so framing keys off the spawned model's
	-- measured Extents, not the kartId. Reference is the roster median, so a median kart
	-- reproduces the numbers above exactly and existing tuning is preserved.
	REF_HALF_LENGTH = 7.3,
	REF_HALF_HEIGHT = 3.6,
	REF_SILHOUETTE = 5.66, -- sqrt(refHalfWidth^2 + refHalfHeight^2), refHalfWidth = 4.39
	-- Deliberately < 1: at 1 every kart is framed identically on screen, which is "correct"
	-- but flattens the size fantasy — a 20-stud truck stops feeling like one. At 0 the rig is
	-- fixed and big karts swallow the frame. This is the taste dial.
	SIZE_COMPENSATION = 0.7,
	SIZE_MUL_MIN = 0.75,
	SIZE_MUL_MAX = 1.35,

	-- FOV: the main "feels fast" lever. Opens with speed up to the surge ceiling,
	-- with a separate additive boost spike on top.
	-- Contrast is what sells it, not absolute width: a narrower resting lens makes the same
	-- top-end read faster. MAX_FOV caps the whole stack (speed + boost + punch + warp + the
	-- player's own offset), which can otherwise compose past Roblox's silent 120 ceiling and
	-- lose the top of the range unpredictably.
	IDLE_FOV = 66,
	TOP_FOV = 104,
	MAX_FOV = 118,
	BOOST_FOV_PEAK = 18,
	-- What fraction of the boost lens/punch a CAP-ONLY boost gets (a drift release: it raises the
	-- ceiling but never pushes). One knob for the whole reaction so the sustained opening and the
	-- fire-edge punch below can never disagree about how big a release is.
	CAP_ONLY_FOV_SCALE = 0.35,
	SPEED_FEEL_CEILING = 1.2, -- relative term normalizes to this * BaseTopSpeed

	-- A purely relative norm frames a 92-top-speed kart exactly like a 138 one, so raw
	-- velocity never reads on screen. Blend in an absolute term against a fixed roster
	-- reference: slow karts stay honestly slower, fast ones keep pushing past their own
	-- ceiling. The exponent lifts the mid-range that cruising actually lives in.
	ABS_SPEED_REF = 150,
	ABS_SPEED_WEIGHT = 0.45,
	SPEED_NORM_EXP = 1.25,

	-- Elastic throttle-pull: while gaining speed the lens opens and the camera eases
	-- back, settling at cruise. Driven by (speed - laggedSpeed), so no per-frame spikes.
	ACCEL_FOV_BONUS = 14,
	ACCEL_DIST_BONUS = 4.0,
	ACCEL_REF = 9, -- speed-vs-lag gap (studs/s) that maps to a full punch
	ACCEL_LAG_TAU = 0.3,
	ACCEL_PUNCH_TAU = 0.18,

	DRIFT_LATERAL = 3.0,
	-- Speed band the drift swing/bank mirrors across as travel flips forward-to-back.
	SLIP_DIR_BAND = 8,
	STEER_LATERAL = 0.6,
	STEER_LOOK_AHEAD_BIAS = 3.0,

	-- Bank into turns: faint on steer, stronger on drift; both speed-scaled.
	STEER_ROLL = math.rad(3),
	DRIFT_ROLL = math.rad(8),
	ROLL_TAU = 0.24,

	-- Wall-ride: ease the camera up-vector toward the wall normal so the wall reads
	-- as the floor and the kart looks upright.
	WALL_UP_TAU = 0.22,

	-- Ramp pitch: vertical velocity tilts the view up on launch, down on fall.
	PITCH_FROM_VVEL = 0.012,
	MAX_PITCH = math.rad(22),
	MIN_PITCH = math.rad(-18),
	PITCH_TAU = 0.24,
	-- Held by something overhead (a UFO tractor beam): tilt up so the ship lifting you is on screen.
	-- Beamed, the lens sits ~20 back / ~11 up (the FOLLOW_AIR bonuses are live) and the saucer holds
	-- ~24 studs over the kart — 52° above the view axis, where half of a 66° FOV is 33°: permanently
	-- out of frame, which is why a beamed victim only ever HEARD the ship. Measured both ways: this
	-- lands the stock saucer's rim at +20° and the (higher, wider) Mothership skin's at +32°, with the
	-- kart itself still 5° inside the bottom edge — past ~1.1 you lose your own kart. It is NOT
	-- tan(angle): Sm.pitch raises the look target at lookAhead (12) while the lens is ~32 back, so the
	-- tilt bought is atan(pitch * 12 / 32).
	-- Added AFTER the vvel clamp; MAX_PITCH is the ramp budget and would cap this at 22°.
	BEAMED_PITCH = 0.95,

	-- Touchdown dip so landings register; decays on HEIGHT_TAU.
	LAND_DIP = 1.2,
	LAND_TRIGGER_VVEL = -25,

	-- Per-channel smoothing time constants (seconds).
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
	-- The two Y taus are 6x apart, so switching between them on the raw onGround bit makes the
	-- vertical follow snap between tight and loose. Rolling terrain (the underwater wave road)
	-- flickers that bit several times a second and the camera judders with it. Ease between them
	-- instead: a couple of ticks of air barely moves the blend, a real launch is fully loose in
	-- ~0.5s.
	AIR_BLEND_TAU = 0.35,
	VVEL_TAU = 0.10,

	-- Rear-view: holding Ctrl or genuinely reversing sweeps the rig to the front
	-- and looks back. The blend orbits 180deg over LOOK_BEHIND_TAU. The reverse
	-- gate needs real backward speed so a momentary brake-through-zero doesn't flip.
	LOOK_BEHIND_TAU = 0.16,
	REVERSE_LOOK_THRESHOLD = -4,
	-- Release far nearer zero than it engages: a reverse that dips back through one shared
	-- threshold (braking, a pivot, a kerb) whips the rig 180deg and straight back again.
	REVERSE_LOOK_RELEASE = -1.5,
	-- ...and it has to be EARNED, not taken the frame the speed crosses over. Braking through
	-- zero, a kerb, and the exit of a reverse pivot all dip past the gate for a few frames, and
	-- each one orbited the whole rig 180deg and back.
	REVERSE_LOOK_DWELL = 0.35,

	-- A reverse drift is a pivot, not a reversing manoeuvre. Its yaw is drift-amplified, so the
	-- normal lock spins the whole world; slackening it lets the kart sweep onto its new heading
	-- in frame instead. Blended in, since switching taus on the raw bit snaps.
	REV_SPIN_YAW_TAU = 0.34,
	REV_SPIN_BLEND_TAU = 0.18,

	TELEPORT_THRESHOLD = 30,
	-- ...plus whatever the kart could honestly have covered since the last frame. A stud count alone
	-- is a lie on a low-end device: at 10fps a boosting kart clears 30 studs in one frame, so every
	-- frame read as a teleport and hard-reset the occlusion + ground-lift channels. That reset firing
	-- at frame rate IS the vibration.
	TELEPORT_SPEED_SLACK = 1.5,

	-- Spectacle: while flung/spun (TNT, BlackHole) the camera stops chasing the
	-- spin, pulls way back and up, orbits lazily, and adds a comedic dutch wobble.
	SPECTACLE_DIST_BONUS = 16,
	SPECTACLE_HEIGHT_BONUS = 10,
	SPECTACLE_FOV_BONUS = 8,
	SPECTACLE_ORBIT_RATE = math.rad(35),
	SPECTACLE_ROLL = math.rad(13),
	SPECTACLE_ROLL_FREQ = 1.6,
})

-- What the chase cam feeds CameraShake. Impacts come in from OwnKartView (it has the impact speed
-- and the push direction); everything here is a state edge the camera already tracks.
local SHAKE = table.freeze({
	-- Touchdown. LAND_MIN sits above TUNE.LAND_TRIGGER_VVEL so a kerb hop is landDip alone
	-- and only a real drop adds shake on top.
	LAND_MIN_VVEL = 40,
	LAND_MAX_VVEL = 165,
	LAND_MAX = 0.38,
	LAND_FOV = -5, -- the lens crunches IN on touchdown, opposite of the boost punch
	LAND_DOLLY = -1.6,

	-- Takeoff, from any source -- an ability hop, a ramp, a kerb -- since they all read as
	-- "the ground let go while moving up".
	HOP_MIN_VVEL = 26,
	HOP_MAX_VVEL = 120,
	HOP_MAX = 0.16,
	HOP_FOV = 5,

	-- On top of the sustained BOOST_FOV_PEAK: that one holds the lens open for the whole boost,
	-- this is the snap at the moment it fires. Scaled by the boost's own magnitude rather than the
	-- mini-turbo tier -- the tier is zeroed in the same sim tick the release awards the boost, so it
	-- always reads 0 by the time this edge fires. Magnitude survives, and it covers panels too.
	BOOST_FOV = 7,
	BOOST_FOV_AT_FULL = 9, -- added on top at a tier-3-sized boost
	BOOST_DOLLY = 2,
	SPECTACLE = 0.65, -- flung/spun by TNT, BlackHole, a rocket: the biggest hit in the game
})

local BIND_NAME = "KartCameraStep"

-- Settings > Camera speed: one multiplier over every swing the rig makes toward where it should be
-- looking, so it DIVIDES those taus (the yaw chase, the look-behind flip, the free-look recentre) and
-- touches nothing else. Absent (or a bad value) = 1, the tuned feel.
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

-- Settings > Camera height: studs added to wherever the rig would otherwise sit. Applied with the
-- per-skin bonus, i.e. after the size reframe and the speed swing, so the player's choice is the same
-- lift on every kart and at every speed.
--
-- The floor is relaxed while the player is asking to go DOWN: MIN_HEIGHT_OVER_KART is the automatic
-- stack's safety margin, and at speed heightTarget already sits within 0.2 studs of it -- enforced
-- unchanged, the entire lower half of this setting had nowhere to travel and read as broken. A
-- deliberate "low" still may not enter the bodywork, so it clears the measured roof by LOW_CLEARANCE.
local CAMERA_HEIGHT_PREF = "Setting_CameraHeight"
local HEIGHT_OFFSET_MIN = -4
local HEIGHT_OFFSET_MAX = 10
-- "Normal" is a LIFTED rig, not the raw tuning: this is the resting height now. Must match the
-- CameraHeight row's `default` in SettingsController -- a mismatch shows the panel reading Normal
-- while the camera sits somewhere else. Negatives are unreachable from the panel but still arrive
-- from a pref saved when Low was one.
local DEFAULT_HEIGHT_OFFSET = 2.5
local LOW_CLEARANCE = 0.35
-- Raising the lens without backing it off just tips the view down onto your own roof. Trail with it,
-- less than 1:1 so the kart still grows in frame as you climb rather than holding a fixed size.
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

-- Settings > Camera view. First person is a COCKPIT lens: it sits over the nose rather than in the
-- driver's face, so the rider's own head never fills the frame and the kart still reads as yours.
-- Everything upstream (yaw, roll, shake, look-behind) is shared with the chase rig -- only where the
-- lens sits and what it aims at change.
local CAMERA_VIEW_PREF = "Setting_CameraView"
-- Where the lens belongs is a modelling decision, so it is authored per template as a
-- `FirstPersonEye` Attachment on the kart Body (docs/first-person.md). The constants below drive
-- the seat-derived fallback for a model that has none: the eye rides the DRIVER SEAT rather than
-- the bounding box, whose seats sit anywhere from 2 studs below the pivot (Kart1) to 5.6 above it
-- (Tank) -- a box-derived height framed nothing but road on half the roster.
local FIRST_EYE_ATTACHMENT = "FirstPersonEye"
local FIRST_EYE_FORWARD = 0.8 -- ahead of the seat, so the rider's own head is behind the lens
local FIRST_EYE_UP = 3.2 -- over the seat cushion: roughly where a seated rider's eyes sit
-- Aimed DOWN the road, not at the horizon: level, the nose sits under the bottom edge and the view
-- reads as a floating camera. This drops the aim point at lookAhead, which puts the nose around a
-- third of the way up the frame -- measured across every kart template, hence the NEGATIVE speed
-- term: the lens opens from 66 to 104 degrees with speed, and without it the hood climbs the frame.
local FIRST_LOOK_DOWN = 3.8
local FIRST_SPEED_LOOK_DOWN = -1.2
local FIRST_FOV_BONUS = 8 -- the cockpit sees less of the kart than the chase rig; widen to compensate
-- Near-rigid yaw. The chase rig's lag is what makes it feel like a camera FOLLOWING the kart; from
-- inside it, that same lag swings the bodywork across the frame as if the kart were sliding.
local FIRST_YAW_TAU = 0.05
local firstPersonPref = false
local firstPersonShown = false -- last state handed to FirstPersonBody; edge-only, not per frame

local function readCameraView()
	firstPersonPref = Players.LocalPlayer:GetAttribute(CAMERA_VIEW_PREF) == "first"
end

readCameraView()
Players.LocalPlayer:GetAttributeChangedSignal(CAMERA_VIEW_PREF):Connect(readCameraView)

-- The keybind (`cameraView`) and the Settings > Camera dropdown write the SAME attribute, so a key
-- press persists and the panel repaints itself the next time it opens.
function KartCamera.toggleView(): boolean
	local nextOn = not firstPersonPref
	Players.LocalPlayer:SetAttribute(CAMERA_VIEW_PREF, if nextOn then "first" else "third")
	return nextOn
end

-- Bound target + connections.
local kartModel: Model? = nil
local stateRef: Types.KartState? = nil
local statsRef: KartConfigs.Stats? = nil
-- The free-look orbit focus is a fixed attachment on the kart, so resolve it once at start() instead of
-- three recursive FindFirstChild scans of the model every render step. nil -> fall back to PrimaryPart.
local focusAttachment: Attachment? = nil
-- First-person eye in kart-local terms, resolved off the seat at start(): studs ahead of the pivot
-- and studs above it. Applied yaw-only like the chase rig, so kart pitch and roll never throw it.
local firstEyeForward = 0
local firstEyeUp = 0
local firstEyeSide = 0 -- + is the kart's RIGHT; the offset cab seat is the whole reason this exists
local respawnConn: RBXScriptConnection? = nil
local freeLook: CameraFreeLook.Handle? = nil
local bound = false
local revertToken = 0 -- guards stop()'s deferred camera-type revert against a switch handover

-- All smoothed channels in one record so snaps reset them together.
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
-- every eased channel most of the way to its target in one frame, so the lens lurches on recovery
-- instead of easing back in.
local MAX_STEP_DT = 1 / 15

-- Occlusion pull-in. The rig never checked geometry at all, which is survivable on a kart whose
-- anchor sits ~3 studs up and is not on a board sitting half a stud up -- climbing a ramp put the
-- lens inside it. Snap IN so the wall never clips, ease OUT so a ramp lip doesn't strobe the dolly.
-- The occlusion probe is a SPHERE, not a ray. A ray grazing a kerb, a mesh seam or a ramp lip is a
-- per-frame coin flip, and the pull-in is instant, so every flip popped the boom in and eased it back
-- out -- barely visible at 60fps, a strobe at 20 where each flip holds for three times as long and
-- the release is sampled three times less. A swept sphere reports a distance that varies smoothly as
-- you slide past the same geometry instead of switching hit/miss.
local OCCLUDE_PROBE_RADIUS = 0.5
local OCCLUDE_SKIN = 1.2 -- keep the near plane off the surface
local OCCLUDE_MIN = 3.0 -- never pull tighter than this, even in a corner
-- Roblox refuses a shapecast longer than this, and throws out of the whole RenderStep callback when
-- asked. The boom is ~18 studs, so the only way to reach it is a lens still sitting at the arena the
-- kart just left (a rematch loads the next race in another slot, tens of thousands of studs away).
-- Nothing can be occluding a view that long, so the probe is skipped rather than clamped.
local OCCLUDE_MAX_PROBE = 1024
local OCCLUDE_RELEASE_TAU = 0.28
-- Above this |normal.Y| a hit is a floor, not a wall, and gets the ground clamp instead of a pull-in.
-- 0.6 (~53°), not the 0.7 (~45.6°) this started at: Desert's ramps are built at exactly 45.0°, whose
-- normal.Y is 0.7071 — a hundredth clear of the old cutoff, so any mesh seam, lip or side face on the
-- way up crossed it and read as a wall. A real wall is near 0 either way.
local OCCLUDE_FLOOR_NORMAL = 0.6
-- ...but world up alone can't tell a ramp from a wall. A ramp past ~46° has |normal.Y| < 0.7, and the
-- anchor->lens ray grazes the deck behind you on every climb, so each one snapped the boom to
-- OCCLUDE_MIN and crawled it back out over RELEASE_TAU -- the camera diving at the kart on a ramp.
-- A hit facing the same way as the surface the kart is ON is that surface: lift over it, don't reel in.
local OCCLUDE_ROAD_DOT = 0.85 -- ~32° of slack, to cover suspension tilt in the kart's own normal
-- Ground clamp probe. Starting above the lens is what lets a camera already inside a ramp find its
-- way back out, but every stud of head start is also a stud of ceiling the probe can mistake for
-- floor, so it is only spent when the occlusion cast says we really are behind terrain (see
-- `buried` in step). In open air the probe starts at the lens and can only ever find real floor.
local GROUND_PROBE_UP = 8
local GROUND_PROBE_DOWN = 14
local GROUND_CLEARANCE = 1.5
local GROUND_NORMAL_MIN = 0.5 -- a downward ray grazing a wall face is not a floor hit
-- The lift is an eased channel, not a raw clamp on camPos.Y. The probe result jumps by studs
-- whenever it crosses a kerb, a ramp lip, another kart or a streaming boundary, and a raw clamp
-- turned every one of those into a vertical teleport -- including a full release to 0 on any frame
-- the ray found nothing at all. Fast up (never leave the lens visibly under the road), slow down.
local GROUND_LIFT_RISE_TAU = 0.08
local GROUND_LIFT_FALL_TAU = 0.22
-- `buried` moves the probe origin 8 studs, i.e. it can find a completely different surface, so it is
-- a bistable switch on a single cast. Held briefly once set: a frame that happens to miss no longer
-- teleports the probe back down and drops the lift target to 0.
local BURIED_HOLD = 0.2
local buriedUntil = 0
local occludeParams = RaycastParams.new()
occludeParams.FilterType = Enum.RaycastFilterType.Exclude
occludeParams.RespectCanCollide = true -- decorative non-collidable art must not yank the camera

-- Occlusion / ground filter. Other players' karts and their characters are traffic, not scenery:
-- letting them register yanked the lens in (and the ground probe up) every time one drove behind or
-- under you. Excluding the Karts folders covers every scene's karts, including ones that spawn
-- later. Rebuilt on an interval rather than per frame -- it only changes on a spawn or a join.
local FILTER_REFRESH = 0.25
local filterAge = math.huge
local ignoreList: { Instance } = {}

-- Road, or something standing on it? `roadNormal` is the kart's own ground normal, so a ramp reads as
-- road at any pitch while a wall never does.
local function isRoadLike(normal: Vector3, roadNormal: Vector3?): boolean
	if math.abs(normal.Y) >= OCCLUDE_FLOOR_NORMAL then
		return true
	end
	return roadNormal ~= nil and normal:Dot(roadNormal) >= OCCLUDE_ROAD_DOT
end

-- Framing scale for the mounted kart, from its measured silhouette. 1 = the reference kart.
-- Resolved once per mount in start() — the extents can't change without a respawn.
local sizeMul = 1

local prevYaw = 0
local prevCamY = 0
-- Kart_CAMERA_LOG bookkeeping. A line per frame at 60Hz buries the event in the Output cap -- the
-- first capture held nothing but the settled tail -- so the trace triggers on the pathology instead:
-- a SIGN REVERSAL in the lens's vertical velocity is what "shaking" physically is. A settled camera
-- and a clean sweep both print nothing; each reversal opens a short burst that carries the context.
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
local autoRearLatched = false
local autoRearDwell = 0
local lastPos = Vector3.zero
local primed = false
local lastAnchor: Vector3? = nil -- last kart pivot we framed; persists across stop/start for switch handover

-- Cinematic intro: when the match view hands us the camera (Selection done), swoop from the grid pose it
-- left us at to the resting chase pose over INTRO_DUR instead of cutting. The kart is parked through this,
-- so the chase target is static and the ease reads as a smooth "settle in behind the kart" before the
-- flag/3-2-1. Tunable — bump for a slower, grander sweep.
local INTRO_DUR = 1.5
local introPending = false
local introFrom: CFrame? = nil
local introFromFov = 70
local introUntil = 0

-- While the pre-race match view (MatchViewController) owns the camera — the kart is spawned on the grid
-- but parked during Selection — the chase cam yields so the two don't fight. The flag clears when the
-- match view hands off (Selection done), which kicks off the intro swoop below.
local matchHold = false
do
	local lp = Players.LocalPlayer
	if lp then
		local function readHold()
			local was = matchHold
			matchHold = lp:GetAttribute("MatchCameraHold") == true
			if was and not matchHold then
				-- Snap the chase channels to their resting target (primed=false) so the swoop target pose
				-- is stable, then ease the OUTPUT CFrame from the grid pose across to it (see step's tail).
				primed = false
				introPending = true
			end
		end
		readHold()
		lp:GetAttributeChangedSignal("MatchCameraHold"):Connect(readHold)
	end
end

-- Two kart attributes the step used to read EVERY frame, both of which change on an event (the
-- server drowning us in a water hazard; BlackHole spaghettifying the kart) and hold for seconds
-- either side of it. Cached off their change signals, rebound per mount by watchKartAttrs.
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
	-- Raw keyboard intent (not the integrator's eased value) so the camera peeks
	-- the instant A/D is pressed.
	return math.clamp(InputGather.snapshot().steer, -1, 1)
end

-- Where free-look orbits around: an authored focus attachment, else the kart
-- center, else the seat, else the pivot.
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
	-- Drawn riders are drivers, not scenery -- the same exclusion their real characters get above, which
	-- is what they replace under PlayerRider. Your OWN rig sits in your seat a stud from the lens, and a
	-- Humanoid re-enables collision on its limbs after BotRiderController makes them inert, so without
	-- this the camera is occluded by its own driver and rides inside the kart.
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

local function step(rawDt: number)
	local dt = math.clamp(rawDt, 0, MAX_STEP_DT)
	-- Every early return below means we aren't driving the lens this frame. Drop the shake state
	-- with them, or a hit taken on the way into the garage fires when the chase cam comes back.
	if matchHold then
		CameraShake.reset()
		CameraPunch.reset()
		return -- the pre-race match view owns the camera; don't fight it
	end
	-- Park while something else holds the camera (garage, spectate). We render at Camera priority, so
	-- without this we'd overwrite their CFrame every frame and their view would never appear. Staying
	-- bound (rather than being torn down) means we simply resume when their claim lifts.
	if not CameraKit.isTop(CAM_OWNER) then
		CameraShake.reset()
		CameraPunch.reset()
		return
	end
	local s = stateRef
	local m = kartModel
	local stats = statsRef
	if not s or not m or not m.Parent or not stats then return end
	local cam = Workspace.CurrentCamera
	if not cam then return end

	-- Water plunge: hold the camera where it is while the kart drops into a water hazard, so the
	-- view doesn't chase the fall. The server clears Drowning on the road respawn; the big pose
	-- jump then snaps the camera cleanly (TELEPORT_THRESHOLD) without an ease through the void.
	if drowning then
		CameraShake.reset()
		CameraPunch.reset()
		return
	end

	-- Ability / impact framing pulses. Stepped once here and folded into the distance and FOV
	-- stacks below, so they compose with the normal framing instead of overriding it.
	local punchFov, punchDolly = CameraPunch.step(dt)

	local pos, yaw = readPose()
	-- rawDt, not the clamped dt: the kart really did travel for the whole hitch.
	local travelled = (math.abs(s.velocity) + math.abs(s.verticalVel or 0))
		* math.max(rawDt, 0) * TUNE.TELEPORT_SPEED_SLACK
	local snap = (not primed) or ((pos - lastPos).Magnitude > TUNE.TELEPORT_THRESHOLD + travelled)
	if snap then buriedUntil = 0 end
	lastPos = pos
	lastAnchor = pos

	-- Speed fraction driving distance / height / FOV: the kart's own surge ceiling blended
	-- with an absolute roster reference, so raw velocity reads on screen too.
	local speed = math.abs(s.velocity)
	local relNorm = math.clamp(speed / (stats.BaseTopSpeed * TUNE.SPEED_FEEL_CEILING), 0, 1)
	local absNorm = math.clamp(speed / TUNE.ABS_SPEED_REF, 0, 1)
	local speedNorm = (relNorm * (1 - TUNE.ABS_SPEED_WEIGHT) + absNorm * TUNE.ABS_SPEED_WEIGHT)
		^ TUNE.SPEED_NORM_EXP

	-- Elastic acceleration punch: gap between speed and its lagged average.
	Sm.speedLag += (speed - Sm.speedLag) * alpha(dt, TUNE.ACCEL_LAG_TAU)
	local punchTarget = math.clamp((speed - Sm.speedLag) / TUNE.ACCEL_REF, 0, 1)

	-- boostActive, not boostTimer: the lens must not stay wide while the driver brakes or reverses
	-- through the tail of a boost. The grant-edge punch below still keys off this same flag's rise,
	-- which is the moment the boost is both granted and being applied.
	local boosting = s.boostActive
	local drifting = s.drift
	local airborne = not s.onGround
	local now = os.clock()
	local followAir = s.cameraFollowAirUntil ~= nil and now < s.cameraFollowAirUntil
	local spectacle = s.cameraSpectacleUntil ~= nil and now < s.cameraSpectacleUntil
	local giant = s.cameraGiantUntil ~= nil and now < s.cameraGiantUntil

	-- Rear-view, from two sources that deserve different answers while the player is orbiting with
	-- right-mouse. A HELD key is an explicit request and wins: dragging the camera used to swallow it
	-- entirely, so Ctrl did nothing at all if you happened to be holding right-click. The AUTOMATIC
	-- reverse-view still stands down mid-drag — that one is the camera guessing, and a guess has no
	-- business overriding a deliberate drag.
	local orbiting = freeLook ~= nil and freeLook.blend() > 0
	-- A reverse DRIFT is exempt: the move exists to swing the nose onto a new heading, and
	-- flipping the rig while the kart also spins reads as two rotations at once.
	local revDrift = drifting and s.velocity < 0
	local rearGate = if autoRearLatched then TUNE.REVERSE_LOOK_RELEASE else TUNE.REVERSE_LOOK_THRESHOLD
	-- The dwell integrates both ways and the latch only turns over at its ends, so a single frame
	-- either side of the gate never costs the view: the flip needs a sustained reverse, and the
	-- flip BACK needs a sustained forward.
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

	-- Wall-ride up vector.
	local riding = s.wallRideActive == true and s.wallRideNormal ~= nil
	local upTarget = if riding then (s.wallRideNormal :: Vector3) else Vector3.yAxis
	upTarget = if upTarget.Magnitude > 1e-3 then upTarget.Unit else Vector3.yAxis

	-- Distance / height / FOV targets with their additive situational bonuses.
	local distTarget = TUNE.IDLE_DIST
		+ (if boosting then TUNE.BOOST_DIST_BONUS else 0)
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
	-- A cap-only boost (a drift release) gets a FRACTION of the lens opening. The whole stack here
	-- was tuned against nitro, which shoves the kart forward; a release no longer does that, so the
	-- full 18 degrees was the camera shouting about an acceleration that is not happening -- which
	-- reads as the camera lurching rather than as speed.
	local boostFovTarget = if boosting
		then TUNE.BOOST_FOV_PEAK * (if s.boostCapOnly then TUNE.CAP_ONLY_FOV_SCALE else 1)
		else 0

	-- Reframe for this kart's real size. Split deliberately: clear the physical extent 1:1
	-- (a long kart's rear bumper genuinely is closer to the lens, and its nose genuinely does
	-- eat the road ahead), then scale only the breathing room beyond it by sizeMul. Scaling
	-- the total instead would push small karts absurdly close and let the extent term
	-- double-count against the silhouette it already correlates with.
	local lookAhead = stats.KartHalfLength + (TUNE.LOOK_AHEAD - TUNE.REF_HALF_LENGTH) * sizeMul
	distTarget = stats.KartHalfLength + (distTarget - TUNE.REF_HALF_LENGTH) * sizeMul
	heightTarget = stats.CameraHalfHeight + (heightTarget - TUNE.REF_HALF_HEIGHT) * sizeMul

	-- The speed swing lands after the size reframe and is deliberately unscaled. sizeMul's job
	-- is framing the kart; letting it stretch the swing too made the speed read itself a
	-- function of model size — a truck drifted 35% further back at top speed than a go-kart.
	-- Same studs of drop and drift-back for every kart, so speed feels like speed.
	distTarget += (TUNE.TOP_DIST - TUNE.IDLE_DIST) * speedNorm
	heightTarget = math.max(
		heightTarget + (TUNE.TOP_HEIGHT - TUNE.IDLE_HEIGHT) * speedNorm,
		stats.CameraHalfHeight + TUNE.MIN_HEIGHT_OVER_KART
	)

	-- Per-skin rig offsets, added LAST so they survive the size reframe and the speed swing intact
	-- rather than being scaled down on a small model. 0 for every kart that doesn't ask.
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

	-- Lateral: swing to the outside of a drift (toward the slide), else a small
	-- speed-scaled peek into the steer direction.
	local slip = MathUtil.shortestArcDelta(s.yaw, s.velDirAngle)
	-- velDirAngle is an axis, not a heading: travelling backwards puts the slide on the other
	-- side of the kart, so the swing and the bank mirror with it. Eased across a speed band
	-- rather than flipped on the sign, or passing through a standstill snaps both channels.
	local travelSign = math.clamp(s.velocity / TUNE.SLIP_DIR_BAND, -1, 1)
	local lateralTarget
	if drifting then
		lateralTarget = -math.clamp(slip / stats.DriftMaxSlipAngle, -1, 1) * TUNE.DRIFT_LATERAL * travelSign
	else
		lateralTarget = steerIn * TUNE.STEER_LATERAL * speedNorm
	end

	-- Bank: drift dominates, steer adds a faint speed-scaled tilt; spectacle wobbles.
	local rollTarget
	if spectacle then
		rollTarget = math.sin(now * TUNE.SPECTACLE_ROLL_FREQ) * TUNE.SPECTACLE_ROLL
	elseif drifting then
		rollTarget = -math.sign(slip) * TUNE.DRIFT_ROLL * travelSign
	else
		rollTarget = -steerIn * TUNE.STEER_ROLL * speedNorm
	end

	-- Pitch from (smoothed) vertical velocity so only real ramps register.
	Sm.vvel += (s.verticalVel - Sm.vvel) * alpha(dt, TUNE.VVEL_TAU)
	local pitchTarget = math.clamp(Sm.vvel * TUNE.PITCH_FROM_VVEL, TUNE.MIN_PITCH, TUNE.MAX_PITCH)
	if s.cameraLookUpUntil ~= nil and now < s.cameraLookUpUntil then
		pitchTarget += TUNE.BEAMED_PITCH
	end

	local landed = prevAirborne and (not airborne) and (s.verticalVel <= TUNE.LAND_TRIGGER_VVEL)
	local tookOff = (not prevAirborne) and airborne
	local boostStarted = boosting and not prevBoosting
	local spectacleStarted = spectacle and not prevSpectacle
	prevAirborne = airborne
	prevBoosting = boosting
	prevSpectacle = spectacle

	if snap then
		Sm.yaw = yaw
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
		-- Hold altitude loosely in the air (unless an ability wants tight follow),
		-- tightly on the ground — eased between the two, see AIR_BLEND_TAU.
		local airTarget = if airborne and not followAir then 1 else 0
		Sm.airBlend += (airTarget - Sm.airBlend) * alpha(dt, TUNE.AIR_BLEND_TAU)
		-- Scaled per skin: the shared taus assume a kart that meets a ramp nose-first, and a board
		-- that rockets up one at speed leaves the lens well behind in Y.
		local yTau = (TUNE.GROUND_Y_TAU + (TUNE.AIR_Y_TAU - TUNE.GROUND_Y_TAU) * Sm.airBlend)
			* stats.CameraYTauScale
		local boostFovTau = if (boosting and Sm.boostFov < boostFovTarget)
			then TUNE.BOOST_FOV_ATTACK_TAU else TUNE.BOOST_FOV_DECAY_TAU

		if spectacle then
			Sm.yaw += TUNE.SPECTACLE_ORBIT_RATE * dt -- lazy showcase orbit, not the spin
		else
			local yawTau = TUNE.YAW_TAU + (TUNE.REV_SPIN_YAW_TAU - TUNE.YAW_TAU) * Sm.revSpin
			Sm.yaw += MathUtil.shortestArcDelta(yaw, Sm.yaw) * alpha(dt, yawTau / cameraSpeed)
		end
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

	-- The Body's visual front is local -X (see MathUtil.forwardFromYaw), not -Z.
	-- Look-behind adds up to PI to the framing yaw, orbiting the whole rig to the
	-- front; everything downstream just works in that rotated frame.
	-- Dropped for the spectacle beats: those exist to show the kart off, and a lens inside it shows
	-- nothing. It hands back the moment the beat ends.
	local firstPerson = firstPersonPref and not spectacle
	if firstPerson ~= firstPersonShown then
		firstPersonShown = firstPerson
		FirstPersonBody.set(firstPerson) -- your own rider: hands on the wheel, nothing else
	end
	-- Unconditional, unlike the body: a kart SWITCH remounts a different model without touching the
	-- first-person edge, and the new roof needs blanking. Early-outs when neither has changed.
	FirstPersonKart.set(kartModel, firstPerson)
	local viewYaw = (if firstPerson then Sm.yawFast else Sm.yaw) + Sm.lookBehind * math.pi
	local fwd = MathUtil.forwardFromYaw(viewYaw)
	local right = Vector3.new(-fwd.Z, 0, fwd.X)
	-- Raw Y in first person: Sm.anchorY is deliberately loose in the air, and a lens bolted to the
	-- kart must rise and fall with it or the bodywork pumps in frame over every crest.
	local anchor = Vector3.new(pos.X, if firstPerson then pos.Y else Sm.anchorY, pos.Z)

	-- Shake feeds. Skipped on a snap frame: the channels were just reset and the edges
	-- (airborne, boosting) are meaningless across a teleport.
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
			-- Speed is sold by the lens opening and the rig backing off, never by shake: a boost the
			-- player asked for shouldn't feel like a crash.
			-- Reference the TOP tier, which is 4 now -- against tier 3 a tier-4 release read as >1 and
			-- clamped, so the two biggest drifts punched identically.
			local ref = math.max(stats.DriftReleaseBoost4Magnitude, stats.DriftReleaseBoost3Magnitude, 1)
			local strength = math.clamp(s.boostMagnitude / ref, 0, 1)
			local scale = if s.boostCapOnly then TUNE.CAP_ONLY_FOV_SCALE else 1
			CameraPunch.fov((SHAKE.BOOST_FOV + SHAKE.BOOST_FOV_AT_FULL * strength) * scale)
			CameraPunch.dolly(SHAKE.BOOST_DOLLY * scale)
		end
		if spectacleStarted then
			CameraShake.impulse(SHAKE.SPECTACLE)
		end
	end

	local camPos, lookAt
	if firstPerson then
		-- firstEyeSide is the authored seat offset, NOT Sm.lateral: the drift swing exists to show the
		-- kart's slide from outside, and from the seat it just slides the bodywork out from under the lens.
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
		camPos = anchor
			- fwd * (Sm.dist + Sm.accelPunch * TUNE.ACCEL_DIST_BONUS + punchDolly)
			+ Vector3.yAxis * (Sm.height - Sm.landDip)
			+ right * Sm.lateral
		lookAt = anchor
			+ fwd * lookAhead
			+ right * (Sm.steer * TUNE.STEER_LOOK_AHEAD_BIAS * speedNorm)
			- Vector3.yAxis * (TUNE.LOOK_DOWN_OFFSET + stats.CameraLookDown + speedNorm * TUNE.SPEED_LOOK_DOWN)
			+ Vector3.yAxis * (Sm.pitch * lookAhead)
	end

	local focus = orbitFocus(anchor)
	local blend = 0
	-- Both views drag, neither the same way. The chase lens ORBITS the kart and keeps looking at it;
	-- the first-person lens is bolted to the driver's head, so it TURNS on the spot -- moving it would
	-- pull the eye out of the seat, and lerping its target onto the focus below would spin the view
	-- straight back onto the kart it is already inside.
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
	-- Keep the lens outside the world, in two separate moves, because a wall and a floor want
	-- opposite corrections and treating both as "pull in" is what dragged the camera DOWN: on a low
	-- board the anchor->camera ray grazes the road behind you constantly, and every graze reeled the
	-- rig in and therefore down.
	--   WALL  (facing across the road) -> pull in along the view axis.
	--   ROAD  (facing the way the kart's own surface does, ramps included) -> leave the distance
	--         alone and lift the camera clear.
	refreshOccludeFilter(dt)

	-- Held through the air too: after a ramp launch the deck we just left is exactly what the ray
	-- behind us keeps hitting, and it is no more a wall in flight than it was on the way up.
	local groundNormal = s.lastGroundNormal
	local roadNormal = if typeof(groundNormal) == "Vector3" and groundNormal.Magnitude > 1e-3
		then groundNormal.Unit
		else nil

	local toCam = camPos - anchor
	local camDist = toCam.Magnitude
	local occHit: RaycastResult? = nil
	-- Both the boom and the ground clamp below exist to keep a TRAILING lens out of the world. In
	-- first person the lens is already inside the kart's own footprint, so they would fight it: the
	-- boom would reel it onto the axle and the clamp would push it up through the roof.
	if camDist > 1e-3 and not firstPerson then
		if camDist <= OCCLUDE_MAX_PROBE then
			occHit = Workspace:Spherecast(anchor, OCCLUDE_PROBE_RADIUS, toCam, occludeParams)
		end
		local hit = occHit
		-- Distance (how far the sphere's centre swept), not (Position - anchor): a spherecast's
		-- Position is the contact point, a radius off the sweep axis. Radius comes back out of the
		-- skin so the near-plane clearance is exactly what it was on the ray.
		local allowed = if hit and not isRoadLike(hit.Normal, roadNormal)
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
	if occHit ~= nil and isRoadLike(occHit.Normal, roadNormal) then
		buriedUntil = now + BURIED_HOLD
	end
	local buried = now < buriedUntil
	local probeUp = if buried then GROUND_PROBE_UP else 0
	local groundHit = if firstPerson then nil else Workspace:Raycast(
		camPos + Vector3.yAxis * probeUp,
		Vector3.yAxis * -(probeUp + GROUND_PROBE_DOWN),
		occludeParams)
	local liftTarget = 0
	-- The road normal earns a hit here too, so a ramp too steep for GROUND_NORMAL_MIN still lifts the
	-- lens out of itself instead of leaving it buried in the deck. Dot only, not isRoadLike: that one
	-- takes |Y|, which down here would also accept a surface facing away from us.
	local onRoad = roadNormal ~= nil and groundHit ~= nil
		and groundHit.Normal:Dot(roadNormal :: Vector3) >= OCCLUDE_ROAD_DOT
	if groundHit and (groundHit.Normal.Y >= GROUND_NORMAL_MIN or onRoad) then
		liftTarget = math.max(groundHit.Position.Y + GROUND_CLEARANCE - camPos.Y, 0)
	end
	if snap then
		Sm.groundLift = liftTarget
	else
		local liftTau = if liftTarget > Sm.groundLift then GROUND_LIFT_RISE_TAU else GROUND_LIFT_FALL_TAU
		Sm.groundLift += (liftTarget - Sm.groundLift) * alpha(dt, liftTau)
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
		introUntil = now + INTRO_DUR
		introPending = false
	end
	local outCF, outFov = targetCF, targetFov
	if introFrom and now < introUntil then
		local a = 1 - (introUntil - now) / INTRO_DUR
		a = a * a * (3 - 2 * a) -- smoothstep ease-in-out
		outCF = (introFrom :: CFrame):Lerp(targetCF, a)
		outFov = introFromFov + (targetFov - introFromFov) * a
	else
		introFrom = nil
	end
	-- Shake rides on top of the finished pose (intro included) so it never feeds back into the
	-- smoothed channels -- they frame the kart, this layer only kicks the lens.
	cam.CFrame = CameraShake.apply(outCF, dt)
	cam.FieldOfView = outFov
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
		if not CameraKit.isOwned() then
			CameraKit.release()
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
