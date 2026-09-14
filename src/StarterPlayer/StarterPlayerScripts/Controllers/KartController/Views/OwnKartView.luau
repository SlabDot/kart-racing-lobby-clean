--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: OwnKartView
--[[
	Driver-side view for the local player's network-owned kart. Runs the Tick
	integrator at a fixed 60Hz step, writes Body.CFrame each step (replicated to
	peers by the engine), publishes pose attributes for other clients'
	RemoteContactProvider, and re-bootstraps from Body.CFrame on the server's
	UnstuckTick. No server reconcile, replay buffer, or render chase.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Tick = require(Kart:WaitForChild("Sim"):WaitForChild("Tick"))
local Wallcast = require(Kart:WaitForChild("Sim"):WaitForChild("Wall"):WaitForChild("Wallcast"))
local KartConfigs = require(Kart:WaitForChild("Config"):WaitForChild("KartConfigs"))
local KartSkinConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("KartSkinConfig"))
local BoostPadConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("BoostPadConfig"))
local TutorialConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("TutorialConfig"))
local InputMode = require(script:FindFirstAncestor("Controllers").Shared.InputMode)
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local SuspensionPhysics = require(Kart:WaitForChild("Sim"):WaitForChild("SuspensionPhysics"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local KartRemotes = (function()
	local function eventsFolder(): Folder
		return ReplicatedStorage:WaitForChild("Events") :: Folder
	end
	local function wait(name: string): RemoteEvent
		return eventsFolder():WaitForChild(name) :: RemoteEvent
	end
	return {
		CoinDelta = function() return wait("KartCoinDelta") end,
		UnstuckRequest = function() return wait("KartUnstuckRequest") end,
		UnstuckResult = function() return wait("KartUnstuckResult") end,
	}
end)()

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local InputGather = Import("InputGather")
local MobileAssist = Import("MobileAssist")
local DebugHUD = Import("DebugHUD")
local WheelAnimator = Import("WheelAnimator")
local DriverAnimator = Import("DriverAnimator")
local DriverGripIK = Import("DriverGripIK")
local AbilityClient = Import("AbilityClient")
local Karts = Import("Scripts/Abilities/Util/Karts")
local Effects = Import("Scripts/Abilities/Util/Effects")
local KartCamera = Import("KartCamera")
local Loop = Import("Loop")
local CameraShake = Import("CameraShake")
local CameraPunch = Import("CameraPunch")
local ChassisTilt = Import("ChassisTilt")
local KartFX = Import("KartFX")
local SpeedBlur = Import("SpeedBlur")
local NitroFlames = Import("NitroFlames")
local WheelTrails = Import("WheelTrails")
local RevFX = Import("RevFX")
local EngineAudio = Import("EngineAudio")
local BoostAudio = Import("BoostAudio")
local KartHUD = Import("KartHUD")
local CollisionFX = Import("CollisionFX")
local RubFX = Import("RubFX")
local SlipstreamFX = Import("SlipstreamFX")
local KartFace = Import("KartFace")
local KartFumes = Import("KartFumes")
local TankSlam = Import("TankSlam")
local DriftRepel = Import("DriftRepel")
local SurfaceState = Import("SurfaceState")
local KartHaptics = Import("KartHaptics")
local SkateHop = Import("SkateHop")
local BotRiderController = Import("BotRiderController")
local RemoteContactProvider = require(script.Parent:WaitForChild("RemoteContactProvider"))
local KartPoseCache = require(script.Parent:WaitForChild("KartPoseCache"))
local KartDebug = Import("KartDebug")
local OwnKartViewUnstuck = require(script.Parent:WaitForChild("OwnKartView_Unstuck"))
local DebugFlags = require(Kart:WaitForChild("Util"):WaitForChild("DebugFlags"))
local Log = Import("Scripts/Log")

local localPlayer = Players.LocalPlayer

-- Cap sim ticks per Heartbeat so one long hitch doesn't burn CPU catching up;
-- dropped ticks are skipped (the kart just doesn't move during the hitch).
local MAX_SIM_TICKS_PER_HEARTBEAT = 4

-- WORLD HOLD. This sim is Luau raycasts, so a region that has not streamed in yet does not read as
-- "unloaded" to it -- every probe simply misses and the kart falls through a floor that is on its way.
-- The server's fall watchdog then rescues, the region is still missing, and it repeats: the rescue
-- storm. Roblox's own guard is the engine pause (StreamingIntegrityMode PauseOutsideLoadedArea,
-- decided on the replication focus's bounding box), and an engine pause does not stop a Luau loop --
-- so read it here and stop stepping instead of driving on nothing.
local WORLD_HOLD_ATTR = "Kart_WorldHold"
local HOLD_PROBE_UP = 6
local HOLD_PROBE_DOWN = 250
-- How long after leaving the ground a missing floor still counts as streaming rather than a fall:
-- driving off a real edge leaves ground BEHIND you, and this window is what keeps that a fall.
local HOLD_GROUND_MEMORY = 1
-- Past this it is not a streaming gap any more; let the fall and the rescue happen rather than
-- parking the player in the air forever.
local HOLD_MAX_SECONDS = 12
-- Below this a hold is the streaming trickle working as intended and not worth a live line.
local HOLD_WARN_SECONDS = 1

-- Ticks are produced on Heartbeat (frame end) but rendered on RenderStep (frame
-- start), so the interp phase rides the [0,1] ceiling at 60Hz and the kart
-- micro-freezes then jumps. Extrapolate the sub-tick remainder forward along the
-- last tick's delta instead of clamping; capped so a hitch can't fling the kart.
local MAX_RENDER_EXTRAP_TICKS = 1

-- Impact reaction ramp, closing speed (studs/s) -> 0..1, matching CollisionFX's so the shake, the
-- chassis recoil and the spark burst all read as one hit.
-- SOFT sits well above a graze on purpose: brushing a wall while cornering is normal driving, and a
-- lens that twitches every time you kiss the barrier is what makes shake feel cheap. Hitting
-- something is still the loudest shake in the game -- it's the one the player caused and can learn from.
local IMPACT_SOFT = 24
local IMPACT_HARD = 90
local IMPACT_SHAKE_MIN = 0.2
local IMPACT_SHAKE_MAX = 0.85
local IMPACT_FOV = -7
local IMPACT_DOLLY = -2
-- Scraping a wall sets the hit flag every tick, which at 60Hz would pin the shake at maximum and
-- make a long scrape unplayable. Space the reactions out -- but let a genuinely harder hit through
-- early, so being rammed mid-scrape still lands.
local IMPACT_COOLDOWN_S = 0.22
local IMPACT_OVERRIDE_STEP = 0.25

-- POSE UPLOAD: every sim tick, with no rate limiter of our own. PoseBatcher's contract (read its
-- header) is ENQUEUE FREELY -- the server rebroadcasts at its own rate and keeps the newest pose per
-- kart, so a sender that outruns the flush costs the WIRE nothing and hands every flush a fresh pose.
--
-- This used to throttle to 30Hz to "match the server's rebroadcast rate", which is the one rate it must
-- not be, and it is why bots looked smooth and players did not. Two independent 30Hz clocks BEAT: some
-- flush intervals caught two uploads (latest-wins threw one away) and some caught none at all, so a
-- player's snapshot stream carried 66ms holes while a bot -- which enqueues every server frame -- was
-- delivered perfectly evenly. A hole is exactly what puts a remote kart on the extrapolation coast, and
-- the correction when the next pose lands is the stutter. The viewer cannot fix this: it sizes its
-- buffer off BATCH arrival, which was regular the whole time.
--
-- Worse on a phone, which is where it was reported: the old throttle compared os.clock() while the
-- stamps are SIM instants, so at 30 fps two ticks ran inside one frame with near-identical real time
-- and the second was skipped -- sim-time spacing alternating 33/50ms, jitter the sender manufactured
-- for itself with a perfect connection.
--
-- Cost is upstream only (one small packet per tick per driver, and the server's own inbound work
-- doubles -- PoseGuard.POSE_RATE_HZ is sized for it). Downstream is untouched: still one 30Hz batch.

-- High-frequency driver-to-server pose updates, buffer-packed via Blink (Net).
local Net = require(ReplicatedStorage:WaitForChild("Net"))

local function inferBoostMagnitudeFallback(): number
	local maxPower = 0
	for _, inst in workspace:GetDescendants() do
		local power = inst:GetAttribute("BoostPower")
		if typeof(power) == "number" and power > maxPower then
			maxPower = power
		end
	end
	return maxPower
end

local nextHandleId = 0

export type Handle = {
	onSnapshot: (snap: Types.Snapshot) -> (),
	detach: () -> (),
	failed: boolean?,
}

local OwnKartView = {}

function OwnKartView.attach(kartModel: Model, kartId: string): Handle
	nextHandleId = nextHandleId + 1
	local poseBindName = "KartOwnRender_" .. nextHandleId

	local rootPart = kartModel:WaitForChild("Body", 5) :: BasePart?
	if not rootPart then
		warn("[OwnKartView] Body did not replicate within timeout, attach failed")
		return { onSnapshot = function() end, detach = function() end, failed = true }
	end
	local overlapProbe = kartModel:WaitForChild("_overlapProbe", 5) :: BasePart?
	if not overlapProbe then
		warn("[OwnKartView] _overlapProbe did not replicate within timeout, attach failed")
		return { onSnapshot = function() end, detach = function() end, failed = true }
	end
	local seatPart = kartModel:FindFirstChildOfClass("Seat")
	if not kartModel.PrimaryPart then
		kartModel.PrimaryPart = rootPart
	end

	-- Ride height/hitbox must come from the DISPLAYED model: a cosmetic skin swaps the model
	-- (e.g. Kart5 wearing the Kart8 body), whose wheel geometry differs from the base kartId's,
	-- so resolving off KartTemplates[kartId] sinks the kart. The replicated model's Name is the
	-- skin's template name; fall back to kartId when it isn't a skin.
	local templateModel = KartSkinConfig.findTemplate(ReplicatedStorage.KartTemplates, kartModel.Name)
		or KartSkinConfig.findTemplate(ReplicatedStorage.KartTemplates, kartId)
	-- Staff mobile scheme: a COPY of the resolved stats with the tame-drift overrides written into it
	-- (a no-op when the scheme is off). Own kart only -- the resolved table is shared with every remote
	-- kart view of the same kart id on this client, so it must not be tuned in place.
	local stats = MobileAssist.tuneStats(KartConfigs.resolveForModel(kartId, templateModel or kartModel))
	if DebugFlags.read("RIDE_LOG") then
		Log.printf("[OwnKartView] RIDE-HEIGHT kartId=%s modelName=%s template=%s RestingYOffset=%.3f",
			kartId, kartModel.Name, templateModel and templateModel.Name or "nil(live model)", stats.RestingYOffset)
	end
	-- SnapPosition/SnapYaw over the Body, for the same reason rebootstrapFromBody prefers them: under
	-- PlayerRider our kart is PARKED the instant it spawns, so the Body we can see stands 150k studs
	-- from the grid. Seeding the integrator there drops us into the void, still driving. They match the
	-- Body exactly for a kart that was never parked.
	local seedPos = kartModel:GetAttribute("SnapPosition")
	local seedYaw = kartModel:GetAttribute("SnapYaw")
	local seedCF = if typeof(seedPos) == "Vector3"
		then CFrame.new(seedPos) * CFrame.fromOrientation(0, if typeof(seedYaw) == "number" then seedYaw else 0, 0)
		else rootPart.CFrame
	local state = Tick.initialState(seedCF, 0)
	state.debugOwn = true -- gates sim debug logs to just this (own) kart, not bots/remotes

	local snapshotBoostMagnitudeFallback = inferBoostMagnitudeFallback()
	local viewTrove = ModuleUtils.Trove.new()

	-- Kart-vs-kart contact provider feeding the integrator's bump resolver.
	local contactProvider = RemoteContactProvider.new({
		kartModel = kartModel,
		stats = stats,
		trove = viewTrove,
	})
	local world: Types.World = {
		rcParams = contactProvider.makeRaycastParams(),
		overlapParams = contactProvider.makeOverlapParams(),
		isClient = true,
		preTickContacts = contactProvider.preTickContacts,
		getKartContact = contactProvider.getKartContact,
		onContactPush = contactProvider.onContactPush,
		nearbyKarts = contactProvider.preTickNearby,
	}
	contactProvider.onFiltersChanged(function()
		world.rcParams = contactProvider.makeRaycastParams()
		world.overlapParams = contactProvider.makeOverlapParams()
	end)

	local accumulator = 0
	local lastHeartbeatClock = os.clock()
	local holdingSince: number? = nil
	local lastGroundedAt = os.clock()
	-- Seeded at the spawn pose, not at the origin: the origin is the lobby floor, so an unstreamed
	-- grid would have answered "there was ground where you came from" and refused to hold.
	local lastGroundedPos = state.position
	local lastGroundedSurface: Instance? = nil
	local latestInput: Types.Input? = nil
	local clientTick = 0
	-- Monotonic outbound pose sequence; spectators discard out-of-order broadcasts
	-- (KartPoseBroadcast is Unreliable).
	local outSeq = 0
	-- OR-latches the collision flag until it has actually been sent. Every tick uploads now, so this
	-- only ever covers a tick the send was skipped on (no kart, no state) -- but the flag is an EVENT
	-- and spectators trigger CollisionFX off it, so losing one is losing the hit.
	local collidedPending = false

	-- Wall-hit / collision pulse counters: spectators trigger one-frame VFX on the
	-- value CHANGE, so we never have to flip a bool back.
	local wallHitPulse = 0
	local collidedPulse = 0
	-- Forward-declared so publishContactAttributes captures it as an upvalue;
	-- without this it resolves as nil global and indexing .trigger errors.
	local collisionFxHandle: CollisionFX.Handle? = nil
	local rubFxHandle: RubFX.Handle? = nil
	local slipstreamFxHandle: SlipstreamFX.Handle? = nil
	local faceHandle: KartFace.Handle? = nil

	local lastImpactAt = 0
	local lastImpactHard = 0
	-- pushDir is where the hit shoved the kart: the lens is kicked the same way and the chassis
	-- recoils against it.
	local function impactReaction(impactSpeed: number?, pushDir: Vector3)
		local hard = math.clamp(((impactSpeed or 0) - IMPACT_SOFT) / (IMPACT_HARD - IMPACT_SOFT), 0, 1)
		local now = os.clock()
		if now - lastImpactAt < IMPACT_COOLDOWN_S and hard < lastImpactHard + IMPACT_OVERRIDE_STEP then
			return
		end
		lastImpactAt = now
		lastImpactHard = hard
		CameraShake.impulse(IMPACT_SHAKE_MIN + (IMPACT_SHAKE_MAX - IMPACT_SHAKE_MIN) * hard, pushDir)
		-- The lens crunches IN on a hit and the rig drops toward the kart: the opposite move to a
		-- boost, which is what makes one read as losing speed and the other as gaining it.
		CameraPunch.fov(IMPACT_FOV * hard)
		CameraPunch.dolly(IMPACT_DOLLY * hard)
		ChassisTilt.jolt(kartModel, pushDir, 0.35 + 0.65 * hard)
	end

	-- Which way the kart is actually travelling, so a wall it drove into shoves it back the way
	-- it came (reversing into one included).
	local function travelDir(): Vector3
		local sign = if state.velocity < 0 then -1 else 1
		return MathUtil.forwardFromYaw(state.velDirAngle) * sign
	end

	-- d(chassis Y)/dt measured across the last sim tick, for the pose stream's world velocity. Declared
	-- HERE, above the sender, rather than read off prevPos: prevPos is a local declared further down, so
	-- a function defined at this point sees it as a nil global -- it compiles and then throws.
	local groundedVertRate = 0

	-- An attribute write is an engine round-trip plus a changed-signal fan-out, and every attribute
	-- below is re-published at 60Hz while its value sits still for seconds. Compare first.
	--
	-- Seeded from what is ALREADY on the model, not from nil: the value we are about to skip writing
	-- may be sitting there from the server or a previous mount, and a cache that assumed "unwritten
	-- means absent" would leave a stale WallRideNormal in place for the rest of the race.
	local publishedAttrs: { [string]: any } = {}
	local attrSeeded: { [string]: boolean } = {}
	local function setIfChanged(name: string, value: any)
		if not attrSeeded[name] then
			attrSeeded[name] = true
			publishedAttrs[name] = kartModel:GetAttribute(name)
		end
		if publishedAttrs[name] == value then return end
		publishedAttrs[name] = value
		kartModel:SetAttribute(name, value)
	end

	local function publishContactAttributes()
		-- Pose goes to this client's RemoteContactProvider through KartPoseCache, not through five
		-- SetAttribute calls a tick: it is client-local data with one client consumer, and a client
		-- attribute write doesn't replicate anyway. Cross-client pose goes via KartPoseUpdate below.
		local cosA = math.cos(state.velDirAngle)
		local sinA = math.sin(state.velDirAngle)
		local velVec = Vector3.new(-cosA * state.velocity, 0, sinA * state.velocity)
		-- Server clock so a spectator computes a correct time-since-snapshot.
		KartPoseCache.publish(kartModel, state.position, state.yaw, velVec, 0, KartPoseCache.serverNow())
		-- The rest stay attributes: they have consumers outside this pair of modules. Written only on
		-- CHANGE -- every one of these is a flag that holds for whole seconds at a time, so at 60Hz
		-- the writes were ~99% re-writes of the value already there.
		setIfChanged("Speed", math.round(state.velocity))
		setIfChanged("Drifting", state.drift)
		setIfChanged("OnGround", state.onGround)
		setIfChanged("BoostActive", state.boostActive)
		-- Wall-ride state for cosmetics and spectator mirroring; normal is the wall face.
		setIfChanged("WallRide", state.wallRideActive)
		setIfChanged("WallRideNormal", state.wallRideNormal)
		-- Only a wall hit with real closing speed thuds/sparks; a graze or scrape along
		-- a wall sets wallHitFlag (for slide/steer) but stays under the FX threshold, so
		-- barely nudging a wall is silent. Spectators mirror this via the gated pulse.
		if state.wallHitFlag and (state.wallImpactSpeed or 0) >= stats.WallFxMinImpactSpeed then
			wallHitPulse += 1
			kartModel:SetAttribute("WallHitPulse", wallHitPulse)
			-- Wall bonk fires collision FX too (its cooldown prevents stacking).
			if collisionFxHandle then collisionFxHandle.trigger(state.wallImpactSpeed) end
			if faceHandle then faceHandle.hit() end
			impactReaction(state.wallImpactSpeed, -travelDir())
			if workspace:GetAttribute("Kart_CollisionLog") == true then
				Log.printf("[CollisionFX] WALL HIT → trigger() (impact=%.1f)", state.wallImpactSpeed or 0)
			end
		end
		if state.collidedThisTick then
			collidedPulse += 1
			kartModel:SetAttribute("CollidedPulse", collidedPulse)
			-- Kart-vs-kart collision burst.
			if collisionFxHandle then collisionFxHandle.trigger(state.collisionImpactSpeed) end
			if faceHandle then faceHandle.hit() end
			local push = state.collisionPushDir
			impactReaction(state.collisionImpactSpeed, if push then push else -travelDir())
			if workspace:GetAttribute("Kart_CollisionLog") == true then
				Log.print("[CollisionFX] KART HIT → trigger()")
			end
		end
		-- Soft contact: a held scrape rather than a hit, so it is driven every tick (including the
		-- ticks with no contact, which is what releases it) instead of on an edge.
		if rubFxHandle then rubFxHandle.set(state.rubIntensity or 0) end
		if slipstreamFxHandle then
			slipstreamFxHandle.set(state.draftTow or 0, (state.draftCharge or 0) >= 1, state.draftSlingshotAt, state.draftCut == true)
		end
		-- Latch a collision landing on any tick so the throttle below can't drop it.
		if state.collidedThisTick == true then
			collidedPending = true
		end

		-- Stream this tick's pose to the server (see the upload note at the top: no throttle here, the
		-- server's flush is the wire rate). Tilt is per-client cosmetic (ChassisTilt's PivotOffset),
		-- computed locally on each spectator, not sent over the wire.
		local now = os.clock()

		-- Exact 3D sim velocity for the spectator stream. Spectators used to differentiate our
		-- quantized positions to get this, which cost them ~+-7.5 studs/s of noise on wheel spin,
		-- engine RPM and every other consumer -- while the honest number sat right here.
		-- groundedVertRate is measured across the last tick, so this is the chassis's true vertical rate
		-- -- ramp climb, suspension and all. Without it the grounded vector is flat and every spectator
		-- predicts a level path up a slope (see worldVelocity).
		local worldVel = MathUtil.worldVelocity(
			state.onGround, state.velocity, state.velDirAngle, state.verticalVel, state.airHorizontalVel,
			groundedVertRate)

		outSeq = outSeq + 1
		Net.KartPoseUpdate.Fire({
			Position = state.position,
			Yaw = state.yaw,
			VelDirAngle = state.velDirAngle,
			Velocity = state.velocity,
			WorldVel = worldVel,
			Drift = state.drift,
			OnGround = state.onGround,
			BoostActive = state.boostActive,
			Collided = collidedPending,
			Ramming = state.ramUntil ~= nil and workspace:GetServerTimeNow() < (state.ramUntil :: number),
			-- DriftTier is a u8 in the Blink schema — clamp so a transient out-of-range never asserts.
			-- 4, not 3: clamping to the old top tier made every tier-4 drift replicate as a tier 3.
			DriftTier = math.clamp(math.floor((state.driftTier or 0) + 0.5), 0, 4),
			Seq = outSeq,
			-- The instant this pose DESCRIBES, which is not `now`: this runs inside the fixed-step loop,
			-- so `accumulator` seconds of real time are still unsimulated and the state is up to one sim
			-- step (16.7 ms) old. Every spectator builds its interpolation segments, its derived yaw rate
			-- and its measured prediction error off this stamp, so a stamp that says "now" makes the kart
			-- appear to speed up and slow down by whatever the remainder happened to be — up to ~4 studs
			-- at racing pace, beating against the frame rate. Stamped this way, consecutive poses land an
			-- exact multiple of the sim step apart. Inbound maps it onto the server clock and clamps the
			-- age, so a stamp a few ms in the past is squarely inside what that mapping expects.
			SendTime = now - accumulator,
		})
		collidedPending = false
	end

	-- Re-seed predicted state from the live Body on a server teleport (unstuck/
	-- respawn) so the integrator doesn't carry pre-warp velocity through the snap.
	local function rebootstrapFromBody()
		if not rootPart.Parent then return end
		-- SnapPosition/SnapYaw, NOT rootPart.CFrame. The server moves the kart with PivotTo (a part
		-- property) and bumps UnstuckTick (a model attribute): two different instances, so the tick can
		-- arrive first and re-seed us at the pre-warp pose we were already at -- i.e. the teleport
		-- visibly does not happen, the server refuses our still-in-the-void poses for respawnHoldUntil,
		-- then adopts one and the watchdog fires again. The attributes ride the same instance as the
		-- tick that woke this, so they cannot be stale relative to it.
		local cf = rootPart.CFrame
		local _, bodyYaw, _ = cf:ToOrientation()
		local snapPos = kartModel:GetAttribute("SnapPosition")
		local snapYaw = kartModel:GetAttribute("SnapYaw")
		state.position = if typeof(snapPos) == "Vector3" then snapPos else cf.Position
		state.yaw = if typeof(snapYaw) == "number" then snapYaw else bodyYaw
		local yaw = state.yaw
		state.velDirAngle = yaw
		-- A wreck respawn hands the kart back already moving; every other snap stamps zero.
		local snapVel = kartModel:GetAttribute("SnapVelocity")
		state.velocity = if typeof(snapVel) == "Vector3"
			then math.max(0, snapVel.Z * math.sin(yaw) - snapVel.X * math.cos(yaw))
			else 0
		state.verticalVel = 0
		state.airHorizontalVel = nil
		-- A Jump skin's pending re-bounces must not survive the warp and fire on an unrelated landing.
		state.jumpBouncesLeft = nil
		state.jumpBounceImpulse = nil
		state.fallGravityScale = nil
		state.onGround = false
		state.drift = false
		state.driftDir = 0
		state.driftYawDir = 0
		state.driftCharge = 0
		state.driftTier = 0
		state.prevDriftInput = false
		state.driftFlipTicks = 0
		state.driftExitTicks = 0
		state.driftChainLinks = 0
		state.driftChainTimer = 0
		state.wallHitFlag = false
		state.pendingImpulse = Vector3.zero
		state.pendingSeparation = Vector3.zero
		state.collidedThisTick = false
		state.justLeftGround = false
		state.lastGroundNormal = Vector3.yAxis
		state.bounceStunTicksRemaining = 0
		state.wallBounceCooldown = 0
		state.sustainTimer = 0
		state.sustainBonus = 0
		state.draftCharge = 0
		state.draftBonus = 0
		state.draftPeak = 0
		-- Re-seed the sim-suspension spring at the warped pose so it doesn't spring.
		state.chassisY = state.position.Y
		state.chassisYVel = 0
		state.chassisPitch = 0
		state.chassisPitchVel = 0
		state.chassisRoll = 0
		state.chassisRollVel = 0
		state.smoothNormal = Vector3.yAxis
		local y0 = state.position.Y
		state.wheelY = { y0, y0, y0, y0 }
		state.wheelGroundSmooth = { y0, y0, y0, y0 }
		state.wheelHoldTicks = { 0, 0, 0, 0 }
		state.rampSlopeTicks = 0
		-- Reset ramp tracking so a teleport can't fake a launch or rollback.
		state.rampTickCount = 0
		state.jumpArc = false
		state.lastGroundInstance = nil
		state.wallRideActive = false
		state.wallRideNormal = nil
		state.wallRideGrace = 0
	end

	viewTrove:Connect(kartModel:GetAttributeChangedSignal("UnstuckTick"), rebootstrapFromBody)

	-- Server owns the Coins counter; mirror it into local state for HUD/FX.
	viewTrove:Connect(kartModel:GetAttributeChangedSignal("Coins"), function()
		local n = kartModel:GetAttribute("Coins")
		if typeof(n) == "number" then state.coins = n end
	end)
	local coinsAttr = kartModel:GetAttribute("Coins")
	if typeof(coinsAttr) == "number" then state.coins = coinsAttr end

	-- Server sets the rubber-band assist (CatchupBonus = top speed, CatchupAccel = acceleration) from
	-- the gap to the pack; mirror both into the sim.
	local function mirrorNumberAttr(name: string, apply: (number) -> ())
		viewTrove:Connect(kartModel:GetAttributeChangedSignal(name), function()
			local n = kartModel:GetAttribute(name)
			apply(if typeof(n) == "number" then n else 0)
		end)
		local seed = kartModel:GetAttribute(name)
		apply(if typeof(seed) == "number" then seed else 0)
	end
	mirrorNumberAttr("CatchupBonus", function(n)
		state.catchupBonus = n
	end)
	-- Ranked-only boost pads. Server-set, because the arena is shared with casual matches driving the
	-- same pads and a client must not be the one deciding it gets paid for them.
	do
		local function readPads()
			state.boostPads = kartModel:GetAttribute(BoostPadConfig.KART_ATTR) == true
		end
		viewTrove:Connect(kartModel:GetAttributeChangedSignal(BoostPadConfig.KART_ATTR), readPads)
		readPads()
	end
	-- Drift withheld by the tutorial's early rounds. Server-set for the same reason the pads are: the
	-- client must not be the one deciding what it is allowed to do.
	do
		local function readDriftLock()
			state.driftLocked = TutorialConfig.driftWithheld(
				kartModel:GetAttribute(TutorialConfig.DRIFT_LOCK_ATTR) == true, InputMode.isTouch())
		end
		viewTrove:Connect(kartModel:GetAttributeChangedSignal(TutorialConfig.DRIFT_LOCK_ATTR), readDriftLock)
		-- A live device swap counts: picking up a controller mid-tutorial hands drift back.
		viewTrove:Add(InputMode.changed(readDriftLock))
		readDriftLock()
	end
	mirrorNumberAttr("CatchupAccel", function(n)
		state.catchupAccel = n
	end)
	-- Start-line no-bump grace, stamped on the server clock at GO (KartService:SetLockedForRound).
	mirrorNumberAttr("NoBumpUntil", function(n)
		state.noBumpUntil = if n > 0 then n else nil
	end)

	-- Seed boost magnitude so KartFX has a value on the first boost frame.
	if snapshotBoostMagnitudeFallback > 0 then
		state.boostMagnitude = math.max(state.boostMagnitude, 0)
	end

	-- Sim runs at 60Hz on Heartbeat; the RenderStep bind interpolates between the
	-- last two states by the accumulator fraction (fix-your-timestep).
	local prevPos = state.position
	local prevYaw = state.yaw

	-- Stuck diagnostic: after STUCK_TICKS_BEFORE_DIAG ticks of meaningful input with
	-- ~no motion, dump once what the integrator saw. Resets when the kart moves.
	local stuckTicks = 0
	local stuckDiagPrinted = false
	local STUCK_TICKS_BEFORE_DIAG = 30        -- ~0.5 s of attempted motion blocked
	local STUCK_MIN_DELTA = 0.05               -- studs/tick considered "moved"
	local STUCK_INPUT_EPSILON = 0.1

	local function isMeaningfulInput(input: Types.Input?): boolean
		if input == nil then return false end
		return input.throttle or input.brake or math.abs(input.steer) > STUCK_INPUT_EPSILON
	end

	-- DRIVE TRACE (Kart_DriveLog). "I hold W and nothing happens" has four answers that are identical
	-- from the seat, and the whole point of the line is that they are all on it: the input never
	-- arrived, a gate is holding it (start line / picker / round lock), the sim has the input and
	-- refuses to accelerate, or the sim IS moving and the drawn kart is not following it.
	--
	-- That last one is new and is why this exists: the kart, its bodywork and its rider are all drawn
	-- locally now, so "my kart is stuck" and "the thing I am looking at is stuck" are different claims.
	-- simMoved is the integrator; bodyMoved is the part on screen. They should agree every tick.
	local driveLogAt = 0
	local lastBodyPos: Vector3? = nil
	local yMin, yMax = math.huge, -math.huge
	-- Worst gap between the rider rig and the kart it is welded into, over the window. A rider that is
	-- its OWN physics assembly is moved by the solver a step after the sim writes Body.CFrame, so it
	-- trails the kart by one frame -- which is what "the driver lags behind and isn't smooth" is.
	local riderLagMax = 0
	local riderGapRef: number? = nil
	-- Accumulated over the SAME window the body delta covers. Printing one tick of sim travel beside a
	-- second of body travel compared 16ms against 1000ms, which read as a 100x mismatch every line.
	local simMovedWindow = 0

	local function driveTrace(input: Types.Input, moved: number)
		if workspace:GetAttribute("Kart_DriveLog") ~= true then
			lastBodyPos = nil
			simMovedWindow = 0
			yMin, yMax, riderLagMax = math.huge, -math.huge, 0
			return
		end
		local rig = BotRiderController.ownRig()
		local rigRoot = if rig then rig:FindFirstChild("HumanoidRootPart") else nil
		if rigRoot and rigRoot:IsA("BasePart") then
			local seat = kartModel:FindFirstChildOfClass("Seat")
			if seat then
				-- Distance from the seat is not the measure (the rider sits ABOVE it); the CHANGE in that
				-- distance is. A rigid rider holds it constant whatever the kart does.
				local gap = (rigRoot.Position - seat.Position).Magnitude
				riderGapRef = riderGapRef or gap
				riderLagMax = math.max(riderLagMax, math.abs(gap - riderGapRef))
			end
		end
		simMovedWindow += moved
		-- The VERTICAL channel, sampled every tick rather than once a print: a chassis bouncing at any
		-- rate above 1Hz is invisible in a snapshot -- vY reads 0.0 and onGround reads true on every line
		-- while the kart visibly pogos. The spread between the extremes is the bounce.
		local y = state.position.Y
		yMin = math.min(yMin, y)
		yMax = math.max(yMax, y)
		local now = os.clock()
		local bodyPos = rootPart.Position
		local bodyMoved = if lastBodyPos then (bodyPos - lastBodyPos).Magnitude else 0
		if now - driveLogAt < 1 then
			return
		end
		local window = now - driveLogAt
		driveLogAt = now
		lastBodyPos = bodyPos
		moved = simMovedWindow
		simMovedWindow = 0
		print(string.format(
			"[Drive] thr=%-5s brk=%-5s steer=%+.2f | gates drive=%-5s ui=%-5s parked=%-5s | v=%6.1f vY=%6.1f ground=%-5s surf=%s"
				.. " | over %.2fs: simMoved=%.1f bodyMoved=%.1f Yspread=%.2f riderSlip=%.3f anchored=%s"
				.. " | pos=(%.0f, %.0f, %.0f) body=(%.0f, %.0f, %.0f) drawnRider=%s",
			tostring(input.throttle), tostring(input.brake), input.steer,
			tostring(InputGather.driveEnabled), tostring(InputGather.uiLocked),
			tostring(kartModel:GetAttribute("Parked")),
			state.velocity, state.verticalVel, tostring(state.onGround), tostring(state.surfaceName),
			window, moved, bodyMoved,
			if yMax > yMin then yMax - yMin else 0, riderLagMax, tostring(rootPart.Anchored),
			state.position.X, state.position.Y, state.position.Z,
			bodyPos.X, bodyPos.Y, bodyPos.Z,
			tostring(kartModel:GetAttribute("RiderAvatar") ~= nil)))
		yMin, yMax, riderLagMax = math.huge, -math.huge, 0
	end

	local function printStuckDiagnostic(input: Types.Input)
		if not Log.isVerbose() then return end
		local CollectionService = game:GetService("CollectionService")
		Log.print("[StuckDiag] ===== Kart stuck despite input, dumping state =====")
		Log.printf(
			"[StuckDiag] tick=%d pos=(%.2f, %.2f, %.2f) yaw=%.3f",
			input.tick, state.position.X, state.position.Y, state.position.Z, state.yaw)
		Log.printf(
			"[StuckDiag] state: onGround=%s v=%.2f vY=%.2f velDirAngle=%.3f drift=%s wallHit=%s collided=%s",
			tostring(state.onGround), state.velocity, state.verticalVel or 0,
			state.velDirAngle, tostring(state.drift),
			tostring(state.wallHitFlag), tostring(state.collidedThisTick))
		Log.printf(
			"[StuckDiag] state: bounceStun=%d surfaceName=%s lastGroundNormal=(%.2f, %.2f, %.2f)",
			state.bounceStunTicksRemaining or 0,
			state.surfaceName or "nil",
			state.lastGroundNormal.X, state.lastGroundNormal.Y, state.lastGroundNormal.Z)
		Log.printf(
			"[StuckDiag] input: thr=%s brk=%s drift=%s steer=%.2f",
			tostring(input.throttle), tostring(input.brake),
			tostring(input.drift), input.steer)

		-- Live ground raycast.
		local groundOrigin = state.position + Vector3.new(0, 4, 0)
		local groundRes = workspace:Raycast(groundOrigin, Vector3.new(0, -50, 0), world.rcParams)
		if groundRes then
			Log.printf(
				"[StuckDiag] ground ray HIT: %s d=%.2f normal=(%.2f, %.2f, %.2f)",
				groundRes.Instance.Name,
				(groundRes.Position - state.position).Magnitude,
				groundRes.Normal.X, groundRes.Normal.Y, groundRes.Normal.Z)
		else
			Log.print("[StuckDiag] ground ray MISS (no floor within 50 studs)")
		end

		-- Forward probe (same direction as integrator's sweep).
		local fwd = MathUtil.forwardFromYaw(state.yaw)
		local fwdOrigin = state.position + Vector3.new(0, 0.5, 0)
		local fwdRes = workspace:Raycast(fwdOrigin, fwd * 8, world.rcParams)
		if fwdRes then
			local isWall = fwdRes.Normal.Y <= 0.7
			Log.printf(
				"[StuckDiag] FWD ray HIT: %s d=%.2f normal=(%.2f, %.2f, %.2f) classified=%s",
				fwdRes.Instance.Name, fwdRes.Distance,
				fwdRes.Normal.X, fwdRes.Normal.Y, fwdRes.Normal.Z,
				if isWall then "WALL" else "floor")
		else
			Log.print("[StuckDiag] FWD ray clear")
		end

		-- Overlapping parts + isWallPart classification (same logic as server).
		if overlapProbe and overlapProbe.Parent then
			local parts = workspace:GetPartsInPart(overlapProbe, world.overlapParams)
			Log.printf("[StuckDiag] %d part(s) overlapping the probe:", #parts)
			for _, part in parts do
				if part == overlapProbe then continue end
				if CollectionService:HasTag(part, "KartProbe") then continue end
				local toPart = part.Position - state.position
				local classification = "WALL"
				local nY = 0
				if toPart.Magnitude > 0.01 then
					local rcp = RaycastParams.new()
					rcp.FilterType = Enum.RaycastFilterType.Include
					rcp.FilterDescendantsInstances = { part }
					local hit = workspace:Raycast(state.position, toPart * 2, rcp)
					if hit then
						nY = hit.Normal.Y
						if hit.Normal.Y > 0.7 then classification = "floor/slope" end
					else
						classification = "WALL (raycast missed — kart may be inside part)"
					end
				end
				Log.printf(
					"[StuckDiag]   - %s at (%.1f, %.1f, %.1f) sz=(%.1f, %.1f, %.1f) -> %s (nY=%.2f)",
					part.Name,
					part.Position.X, part.Position.Y, part.Position.Z,
					part.Size.X, part.Size.Y, part.Size.Z,
					classification, nY)
			end
		end
		Log.print("[StuckDiag] ===== end =====")
	end

	local lastPedalLog, lastLogSpeed = os.clock(), 0

	local function fixedStep()
		clientTick = clientTick + 1
		local input = InputGather.snapshot()
		input.tick = clientTick
		-- Steer assist / auto-drift rewrite the struct BEFORE anything reads it, so the sim, the pose
		-- stream and every FX consumer all see one ordinary input.
		MobileAssist.applyInput(input, state, stats)
		latestInput = input

		prevPos = state.position
		prevYaw = state.yaw

		Wallcast.setCurrentKart(rootPart, overlapProbe)
		contactProvider.captureContacts(state)
		Tick.run(state, input, world, stats)

		if DebugFlags.read("STICK_LOG") and os.clock() - lastPedalLog >= 0.25 then
			local now = os.clock()
			local t = InputGather.touch
			Log.printf("[Pedal] speed=%.1f (%+.1f/s) cap~%.0f ground=%s | sim gas=%s amount=%s brake=%s slow=%s drift=%s steer=%.2f"
				.. " | touch active=%s stickPedals=%s stickGas=%s gasBtn=%s driftBtn=%s"
				.. " | boost=%.2f capOnly=%s sustain=%.1f catchup=%.1f accelTop=%s",
				state.velocity, (state.velocity - lastLogSpeed) / (now - lastPedalLog),
				stats.BaseTopSpeed * (input.throttleAmount or 1), tostring(state.onGround),
				tostring(input.throttle), tostring(input.throttleAmount), tostring(input.brake), tostring(input.slow),
				tostring(input.drift), input.steer,
				tostring(t.active), tostring(t.stickPedals), tostring(t.throttle), tostring(t.throttleBtn), tostring(t.drift),
				state.boostTimer, tostring(state.boostCapOnly), state.sustainBonus, state.catchupBonus,
				tostring(stats.AccelTopMult))
			lastPedalLog, lastLogSpeed = now, state.velocity
		end

		-- Abilities-driven per-tick mutations (pull, speed floor, no-collide expiry).
		Effects.apply(state, kartModel, stats)
		if state.onGround then
			lastGroundedAt = os.clock()
			lastGroundedPos = state.position
			lastGroundedSurface = state.lastGroundInstance
		end

		-- Measured AFTER Effects, so an ability that moves the chassis is in the number the pose stream
		-- ships. This is the whole tick's vertical motion, which is what a spectator has to predict along.
		groundedVertRate = (state.position.Y - prevPos.Y) / stats.FixedDt

		-- Stuck tracking: input wanted motion, but state.position didn't move.
		local moved = (state.position - prevPos).Magnitude
		if isMeaningfulInput(input) and moved < STUCK_MIN_DELTA then
			stuckTicks = stuckTicks + 1
			if stuckTicks == STUCK_TICKS_BEFORE_DIAG and not stuckDiagPrinted then
				stuckDiagPrinted = true
				printStuckDiagnostic(input)
			end
		else
			if stuckDiagPrinted and moved > STUCK_MIN_DELTA * 4 then
				Log.printf("[StuckDiag] unstuck after %d ticks", stuckTicks)
				stuckDiagPrinted = false
			end
			stuckTicks = 0
		end

		driveTrace(input, moved)
		publishContactAttributes()
		DebugHUD.update(state)
	end

	-- Expose stuckTicks so the viz can show it.
	local function getStuckTicks() return stuckTicks end

	local getInput = function() return latestInput end
	local wheelHandle = WheelAnimator.attach(kartModel, state, getInput, stats)
	-- Player (R15 driver) sit/steer/brake animation, run locally; replicates to peers.
	local driverAnimHandle = DriverAnimator.attach(kartModel, state, getInput, kartId)
	-- Hands onto the bars, after the animator so the IK overrides the canned arm pose.
	local gripIkHandle = DriverGripIK.attach(kartModel)
	-- ChassisTilt is the single Body writer: the pose bind below only updates
	-- renderBasePose (untilted target) and ChassisTilt writes base*tilt once/frame, so the
	-- welded kart assembly moves once instead of twice (was PivotTo here + PivotTo there).
	local renderBasePose = rootPart.CFrame
	-- neverThrottle: the own kart is always full-rate (LOD throttle is for other karts only).
	local tiltHandle = ChassisTilt.attach(kartModel, state, function() return renderBasePose end, true)
	local fxHandle = KartFX.attach(kartModel, state, getInput, stats.DriftMaxSlipAngle)
	local speedBlurHandle = SpeedBlur.attach(kartModel, state)
	-- Pipe flames: boost state burns the skin's colours, a drift burns the charge tier's.
	local nitroHandle = NitroFlames.attach(kartModel, state, true)
	local wheelTrailsHandle = WheelTrails.attach(kartModel, state, kartId)
	local fumesHandle = KartFumes.attach(kartModel, state)
	-- Ground smash when a heavy kart lands from a real fall (opt-in by model name).
	local slamHandle = TankSlam.attach(kartModel, state)
	-- Publishes the powerslide so BounceBallController can shove loose props out of the slide.
	local driftRepelHandle = DriftRepel.attach(kartModel, state)
	-- ...and the surface grip, so NavArrowController can say OFF THE ROAD off the same number the sim
	-- is actually slowing the kart with.
	local surfaceStateHandle = SurfaceState.attach(kartModel, state)
	-- Controller rumble for driving: landings, drift tiers, boosts, wall grind, off-road, revving.
	-- OWN kart only — the pad in your hands answers to the kart you are driving, not to a rival's.
	local hapticsHandle = KartHaptics.attach(kartModel, state)
	-- Space = ollie + one air hop, skateboard only (opt-in by model name).
	local skateHopHandle = SkateHop.attach(kartModel, state)
	-- Stationary engine-rev audio (state.revActive / Space while stopped).
	local revFxHandle = RevFX.attach(kartModel, state)
	-- Moving engine loops (drive / reverse) + drift skid, driven by signed speed.
	local engineAudioHandle = EngineAudio.attach(kartModel, state, stats)
	-- Boost/nitro audio: tiered drift-release kick + sustained boost loop.
	local boostAudioHandle = BoostAudio.attach(kartModel, state, stats)
	-- Speedometer — drives the authored StarterGui.KartHUD.
	local speedHudHandle = KartHUD.attach(state, stats)
	collisionFxHandle = CollisionFX.attach(kartModel)
	rubFxHandle = RubFX.attach(kartModel)
	slipstreamFxHandle = SlipstreamFX.attach(kartModel)
	viewTrove:Add(function()
		if slipstreamFxHandle then
			slipstreamFxHandle.detach()
		end
	end)
	faceHandle = KartFace.attach(kartModel, state)
	local abilityHandle = AbilityClient.attach(state)
	KartCamera.start(kartModel, state, stats)
	viewTrove:Add(function() Wallcast.clearCurrentKart(overlapProbe) end)
	viewTrove:Add(function() wheelHandle.detach() end)
	viewTrove:Add(function() driverAnimHandle.detach() end)
	viewTrove:Add(function() gripIkHandle.detach() end)
	viewTrove:Add(function() tiltHandle.detach() end)
	viewTrove:Add(function() fxHandle.detach() end)
	viewTrove:Add(function() speedBlurHandle.detach() end)
	viewTrove:Add(function() nitroHandle.detach() end)
	viewTrove:Add(function() wheelTrailsHandle.detach() end)
	viewTrove:Add(function() fumesHandle.detach() end)
	viewTrove:Add(function() slamHandle.detach() end)
	viewTrove:Add(function() driftRepelHandle.detach() end)
	viewTrove:Add(function() surfaceStateHandle.detach() end)
	viewTrove:Add(function() hapticsHandle.detach() end)
	viewTrove:Add(function() skateHopHandle.detach() end)
	viewTrove:Add(function() revFxHandle.detach() end)
	viewTrove:Add(function() engineAudioHandle.detach() end)
	viewTrove:Add(function() boostAudioHandle.detach() end)
	viewTrove:Add(function() speedHudHandle.detach() end)
	viewTrove:Add(function() if collisionFxHandle then collisionFxHandle.detach() end end)
	viewTrove:Add(function() if rubFxHandle then rubFxHandle.detach() end end)
	viewTrove:Add(function() if faceHandle then faceHandle.detach() end end)
	viewTrove:Add(function() abilityHandle.detach() end)
	viewTrove:Add(function() KartCamera.stop() end)

	local coinRemote = KartRemotes.CoinDelta()
	local unstuckReq = KartRemotes.UnstuckRequest()
	local unstuckResult = KartRemotes.UnstuckResult()
	InputGather.coinDeltaCallback = function(delta)
		coinRemote:FireServer(delta)
	end
	viewTrove:Add(function() InputGather.coinDeltaCallback = nil end)
	InputGather.unstuckCallback = function()
		unstuckReq:FireServer(true)
	end
	viewTrove:Add(function() InputGather.unstuckCallback = nil end)
	local unstuckConn = unstuckResult.OnClientEvent:Connect(function(success, reason, cooldownRemaining)
		OwnKartViewUnstuck.showUnstuckResult({
			Success = success,
			Reason = reason,
			CooldownRemaining = cooldownRemaining,
		})
	end)
	viewTrove:Add(function() unstuckConn:Disconnect() end)

	local function groundUnder(at: Vector3): boolean
		return workspace:Raycast(at + Vector3.yAxis * HOLD_PROBE_UP,
			Vector3.yAxis * -(HOLD_PROBE_UP + HOLD_PROBE_DOWN), world.rcParams) ~= nil
	end

	local function releaseHold(why: string)
		local held = os.clock() - (holdingSince :: number)
		holdingSince = nil
		local say = if held >= HOLD_WARN_SECONDS then warn else Log.print
		say(string.format("[OwnKartView] world hold %.1fs (%s) at (%.0f, %.0f, %.0f)",
			held, why, state.position.X, state.position.Y, state.position.Z))
	end

	-- Frozen, not slowed: the state is left exactly as it was, so the resume carries no fall speed and
	-- the server keeps the last pose it accepted (no pose leaves here while this is true).
	local function worldHeld(): boolean
		if workspace:GetAttribute(WORLD_HOLD_ATTR) == false then
			return false
		end
		local paused = localPlayer.GameplayPaused
		if holdingSince then
			if os.clock() - holdingSince > HOLD_MAX_SECONDS then
				releaseHold("gave up waiting")
			elseif not paused and groundUnder(state.position) then
				releaseHold("the world arrived")
			else
				return true
			end
			return false
		end
		if paused then
			Log.print(string.format("[OwnKartView] world hold START at (%.0f, %.0f, %.0f) | engine GameplayPaused",
				state.position.X, state.position.Y, state.position.Z))
			holdingSince = os.clock()
			return true
		end
		-- onGround means the sim found a floor this tick, which is the answer without a probe.
		if state.onGround or os.clock() - lastGroundedAt > HOLD_GROUND_MEMORY then
			return false
		end
		if groundUnder(state.position) then
			return false
		end
		-- A streamed-out floor leaves Workspace; a lip we drove off does not (its last grounded point is already past the edge).
		local surfaceResident = lastGroundedSurface ~= nil and lastGroundedSurface:IsDescendantOf(workspace)
		if surfaceResident or groundUnder(lastGroundedPos) then
			return false
		end
		Log.print(string.format("[OwnKartView] world hold START at (%.0f, %.0f, %.0f) | left (%.0f, %.0f, %.0f) %.2fs ago on %s (resident=%s) | paused=%s",
			state.position.X, state.position.Y, state.position.Z,
			lastGroundedPos.X, lastGroundedPos.Y, lastGroundedPos.Z, os.clock() - lastGroundedAt,
			if lastGroundedSurface then lastGroundedSurface.Name else "nil", tostring(surfaceResident), tostring(paused)))
		holdingSince = os.clock()
		return true
	end

	viewTrove:Connect(RunService.Heartbeat, function(dt)
		if worldHeld() then
			accumulator = 0
			lastHeartbeatClock = os.clock()
			return
		end
		accumulator = math.min(accumulator + dt, stats.FixedDt * MAX_SIM_TICKS_PER_HEARTBEAT)
		while accumulator >= stats.FixedDt do
			accumulator = accumulator - stats.FixedDt
			if not kartModel.Parent or not rootPart.Parent then break end
			fixedStep()
		end
		lastHeartbeatClock = os.clock()
	end)

	-- A BOUND lens is this view's own invariant: KartCamera.stop() is only ever called from the trove
	-- below, so unbound while we are still simming means a teardown ran without the re-attach that
	-- should have followed -- and nothing puts it back on its own, so the camera sits where it last
	-- wrote while the kart drives off. KartController.audit already names this; healing it here bounds
	-- it to a second instead of the rest of the race.
	local cameraWatch = Loop.every(1, function()
		if kartModel.Parent and not KartCamera.isBound() then
			warn("[OwnKartView] chase camera came unbound while driving - rebinding")
			KartCamera.start(kartModel, state, stats)
		end
	end)
	viewTrove:Add(function() cameraWatch.stop() end)

	-- Yaw-only PivotTo. ChassisTilt sets Body.PivotOffset = tilt:Inverse() AFTER this
	-- write (Camera-1), so net Body.CFrame = yaw_only * tilt while Model:GetPivot() stays
	-- yaw-only for KartCamera. Don't bake tilt in here — it races ChassisTilt.
	-- Render-side suspension: the integrator hard-snaps position.Y to the raycast each
	-- tick, so stud-scale ground-Y jumps would teleport the body. Absorbed here, and the
	-- asymmetry is the trick (one linear filter can't both track a slope and cushion a step):
	--   * Ground RISES: follow firmly (SUSP_UP_TAU) so wheels don't sink and slopes lag ~0.
	--   * Ground DROPS: don't snap down — fall under SUSP_GRAVITY (reads as shock travel),
	--     clamped to the new ground. renderYVel persists, so downslopes track exactly.
	-- Airborne: the air branch already has real gravity, so follow it and zero the susp.
	local renderY = prevPos.Y
	local renderYVel = 0
	local Y_TAU = 0.015
	local KART_VEL_HZ = 30
	local lastKartVelAt = 0

	-- Welded debug "tilt rod": a thin Part welded to Body so it inherits whatever tilt
	-- PivotTo applies, making chassis lean visible in-world. Created lazily on first P-toggle.
	local tiltRods: { Part } = {}
	local function ensureTiltRods()
		if #tiltRods > 0 then return end
		-- Horizontal bar along the kart's local forward axis; tips out of horizontal as
		-- the kart pitches. 10 studs long so a few degrees is visible at the ends.
		local sideOffset = Vector3.new(0, 1, -4)
		local p = Instance.new("Part")
		p.Name = "_kartTiltRod"
		p.Anchored = false
		p.CanCollide = false
		p.CanQuery = false
		p.CanTouch = false
		p.Massless = true
		p.Material = Enum.Material.Neon
		p.Color = Color3.fromRGB(255, 230, 60)
		p.Size = Vector3.new(10, 0.3, 0.3)
		p.CFrame = rootPart.CFrame * CFrame.new(sideOffset)
		p.Parent = kartModel
		local w = Instance.new("Weld")
		w.Part0 = rootPart
		w.Part1 = p
		w.C0 = CFrame.new(sideOffset)
		w.Parent = p
		table.insert(tiltRods, p)
	end
	local function destroyTiltRods()
		for _, p in tiltRods do p:Destroy() end
		table.clear(tiltRods)
	end
	local lastDebugOn = false
	local lastHitboxOn = false
	-- Through DebugFlags, not the raw attribute: a flag left on in Studio is saved into the place, and
	-- read raw it would ship — rods and a green hitbox box on a live player's kart.
	local debugRodsOn = DebugFlags.read("GroundY")
	local hitboxVizOn = DebugFlags.read("HitboxViz")
	viewTrove:Connect(workspace:GetAttributeChangedSignal("Kart_GroundY"), function()
		debugRodsOn = DebugFlags.read("GroundY")
	end)
	viewTrove:Connect(workspace:GetAttributeChangedSignal("Kart_HitboxViz"), function()
		hitboxVizOn = DebugFlags.read("HitboxViz")
	end)
	viewTrove:Add(destroyTiltRods)
	viewTrove:BindToRenderStep(poseBindName, Enum.RenderPriority.Camera.Value - 2, function(dt)
		if not kartModel.Parent or not rootPart.Parent then return end
		-- Interp phase: sim-accumulator sub-tick leftover + sub-frame time since it was
		-- sampled. Even spacing means no per-tick velocity ripple and zero added latency.
		local now = os.clock()
		local phase = (accumulator + (now - lastHeartbeatClock)) / stats.FixedDt
		local yawDelta = MathUtil.shortestArcDelta(state.yaw, prevYaw)
		local targetPos, renderYaw
		if phase <= 1 then
			targetPos = prevPos:Lerp(state.position, phase)
			renderYaw = prevYaw + yawDelta * phase
		else
			-- Past the newest tick: extrapolate along the last tick's delta rather than
			-- freeze at it. This is the local prediction, so the next tick lands on this
			-- line -- smooth through the gap with no snap and no added latency.
			local extra = math.min(phase - 1, MAX_RENDER_EXTRAP_TICKS)
			targetPos = state.position + (state.position - prevPos) * extra
			renderYaw = state.yaw + yawDelta * extra
		end

		local targetY = targetPos.Y
		if state.simSusp then
			-- Sim-suspension: state.position.Y IS the critically-damped chassisY,
			-- already smooth and authoritative (baked into Body.CFrame, replicates
			-- to spectators). The render layer must NOT re-filter it — just use the
			-- interpolated Y. Retires the asymmetric render-only suspension band-aid.
			renderY = targetY
			renderYVel = 0
		elseif not state.onGround then
			-- Airborne: real physics already smooth. Follow exactly; reset susp.
			local yAlpha = MathUtil.expAlpha(dt, Y_TAU)
			renderY = renderY + (targetY - renderY) * yAlpha
			renderYVel = 0
		else
			renderY, renderYVel = SuspensionPhysics.groundedStep(renderY, renderYVel, targetY, dt)
		end
		local renderPos = Vector3.new(targetPos.X, renderY, targetPos.Z)
		-- Publish the untilted target; ChassisTilt (Camera-1, after this) is the sole writer.
		renderBasePose = CFrame.new(renderPos) * CFrame.fromOrientation(0, renderYaw, 0)

		-- Smooth world velocity from sim state (LOCAL attr, non-replicating) for cosmetic rigs that
		-- otherwise re-differentiate render position -- differentiating the interpolated pose beats
		-- against the 60Hz sim ticks and jitters (visible as balloon-lean wobble when turning airborne).
		-- Written at KART_VEL_HZ rather than per frame: an attribute write is an engine round-trip
		-- plus a changed-signal fan-out, its one consumer (BalloonRig) smooths this over LEAN_TAU,
		-- and the sim only produces a new velocity 60 times a second anyway.
		if now - lastKartVelAt >= 1 / KART_VEL_HZ then
			lastKartVelAt = now
			if not state.onGround then
				local ahv = state.airHorizontalVel or Vector3.zero
				rootPart:SetAttribute("KartVel", Vector3.new(ahv.X, state.verticalVel, ahv.Z))
			else
				local fwd = MathUtil.forwardFromYaw(renderYaw)
				rootPart:SetAttribute("KartVel", Vector3.new(fwd.X * state.velocity, renderYVel, fwd.Z * state.velocity))
			end
		end

		-- Show/hide the welded debug rods on the P toggle (expose ChassisTilt's PivotOffset).
		-- Both flags below ride change signals rather than a per-frame GetAttribute: they are debug
		-- toggles that are off for the entire life of a normal session.
		if debugRodsOn ~= lastDebugOn then
			lastDebugOn = debugRodsOn
			if debugRodsOn then
				ensureTiltRods()
			else
				destroyTiltRods()
			end
		end

		-- Hitbox viz: toggle _hitboxViz transparency on workspace.Kart_HitboxViz (H key).
		-- Local-only debug -- only touch the model on the toggle edge, not every frame.
		local hitboxOn = hitboxVizOn
		if hitboxOn ~= lastHitboxOn then
			lastHitboxOn = hitboxOn
			local hitboxViz = kartModel:FindFirstChild("_hitboxViz") :: BasePart?
			if hitboxViz then
				hitboxViz.Transparency = if hitboxOn then 0.4 else 1
			end
		end
	end)

	-- Minimal wall debug viz (workspace:SetAttribute("Kart_Viz", true)). Three arrows + status:
	--   ORANGE arrow  yaw — where kart body is facing
	--   YELLOW arrow  velocity — where kart is actually moving
	--   RED arrow     wall force — direction of wall push (only on contact)
	-- Plus a forward sweep ray (red if hits a wall, grey if clear) and
	-- overlap contact spheres at wall touch points.
	local vizBindName = "KartOwnViz_" .. nextHandleId

	-- One-time HUD setup (idempotent).
	KartDebug.setup()

	viewTrove:BindToRenderStep(vizBindName, Enum.RenderPriority.Camera.Value + 10, function()
		if not kartModel.Parent then return end
		-- Run if either viz flag is on; each block in KartDebug.update gates itself.
		local vizOn = DebugFlags.read("Viz")
		if not vizOn and not debugRodsOn then return end
		KartDebug.update({
			state = state,
			stats = stats,
			input = latestInput,
			kartModel = kartModel,
			overlapProbe = overlapProbe,
			world = world,
			stuckTicks = getStuckTicks(),
		})
	end)

	-- Publish initial pose so peers' RemoteContactProvider sees a valid
	-- position before the first tick fires.
	publishContactAttributes()

	local detached = false
	local function detach()
		if detached then return end
		detached = true
		viewTrove:Clean()
	end

	return { onSnapshot = function(_snap) end, detach = detach }
end

return OwnKartView
