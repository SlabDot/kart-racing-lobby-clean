	--!strict
	-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
	--@title: RemoteKartView
	--[[
	Spectator view of someone else's kart: the COSMETIC half. Where the kart is drawn belongs to
	RemoteKartNet (packets in, pose out); this owns everything local -- chassis tilt, the 4-wheel
	ground fit, FX and their LOD tiers, the nameplate-adjacent state.* mirror, and the driver pin.

	Body is anchored, so we write its pose ourselves rather than letting the server's throttled
	replication do it. The driver's character is welded to the server-owned Body and therefore renders
	at the CURRENT server pose, which floats off our delayed kart -- hence the driver-pin bind, which
	re-applies the seat weld locally each frame. Cosmetics read state.*.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local KartController = script:FindFirstAncestor("KartController")

local Zones = require(Shared:WaitForChild("Zones"))
local MatchLayer = require(Shared:WaitForChild("MatchLayer"))
local MatchScene = require(Shared:WaitForChild("MatchScene"))
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Tick = require(Kart:WaitForChild("Sim"):WaitForChild("Tick"))
local KartConfigs = require(Kart:WaitForChild("Config"):WaitForChild("KartConfigs"))
local KartSkinConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("KartSkinConfig"))
local Types = require(Kart:WaitForChild("Types"))
local DriverSeat = require(Kart:WaitForChild("Util"):WaitForChild("DriverSeat"))
local SurfaceFollow = require(Kart:WaitForChild("Sim"):WaitForChild("Surface"):WaitForChild("SurfaceFollow"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local KartAnim = require(Kart:WaitForChild("KartAnim"))

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local WheelAnimator = Import("WheelAnimator")
local TurretAnimator = Import("TurretAnimator")
local ChassisTilt = Import("ChassisTilt")
local KartFX = Import("KartFX")
local NitroFlames = Import("NitroFlames")
local WheelTrails = Import("WheelTrails")
local CollisionFX = Import("CollisionFX")
local KartFace = Import("KartFace")
local KartFumes = Import("KartFumes")
local TankSlam = Import("TankSlam")
local EngineAudio = Import("EngineAudio")
local PerfMode = Import("PerfMode")
local Loop = Import("Loop")
local RemoteKartNet = require(script.Parent.RemoteKartNet)
local RemoteContactProvider = require(KartController.Views.Contact.RemoteContactProvider)
local ContactNudge = require(KartController.Views.Contact.ContactNudge)
local getLocalFocusPosition = require(script.Parent.RemoteKartView_FocusPosition)
local KartPoseCache = require(KartController.Views.KartPoseCache)

-- Ground-tilt raycast re-sample interval for a kart we're merely watching go past; ~30Hz
-- (ChassisTilt smooths the normal) halves raycasts per visible kart. The kart a spectator is
-- actually FOLLOWING is sampled every frame instead -- it fills the screen, so its tilt gets the
-- same rate the driver's own sim runs at.
local GROUND_SAMPLE_INTERVAL = 1 / 30
-- Ease on the fitted plane, which only refreshes at GROUND_SAMPLE_INTERVAL and IS the attitude (pitch
-- and roll both). Bridges the 33 ms sample gap so the body doesn't step at the sample rate. Short,
-- because ChassisTilt smooths downstream as well and stacking the two only adds lag. Cosmetic ONLY --
-- the raw fit is what feeds the sampler's upNormal and the height walk.
local FITTED_NORMAL_TAU = 0.05
-- Step ceiling handed to the ground probe. The sampler's own probe starts START_Y (15) above the body
-- and only casts DOWN, so any hit is already within 15 studs -- this just has to clear that, and then
-- nothing gets rejected for sitting too high. Not math.huge: the value is arithmetic, and a real
-- number keeps it that way.
local VIEW_STEP_CEILING = 64
-- Grid hold. How far an incoming pose has to travel before a PARKED kart is redrawn. Two things move
-- a kart that is going nowhere: its driver's sim still micro-settles under it, and the broadcast
-- quantizes position onto a 0.5-stud grid (MathUtil.POSE_POS_SCALE) -- so a true Y sitting on a grid
-- boundary flips between two values packet to packet, which the interpolator draws as a bob. Hence
-- ABOVE one quantum, or the dither walks straight through. A settle drop or a shove clears it on its
-- first frame, so nothing that actually moves is ever held.
local PARK_DEADBAND = 0.4

-- Tiered LOD: near (FX + 4-ray ground tilt), mid (same), far (no particles, no ground
-- sampling -- kart eases to flat, wheels + tilt smoothing stay on). FX currently run
-- through TILT_DIST; FX_DIST is kept for eventual near/mid FX tapering.
--
-- TILT_DIST is generous because "far" is not merely cheaper, it is WRONG-looking: the kart is forced
-- flat and grounded, so a kart on a ramp or a banked corner sits at the wrong attitude and pops when
-- it crosses back. A race grid is under a dozen karts, and 4 raycasts each at 30Hz is not the cost
-- worth saving at the distance a teammate is still being watched.
local FX_DIST = 200
-- 400, measured, not guessed: a race traced with Kart_LodLog had the field sitting at 250-900 studs for
-- its whole length, so at 900 NOTHING was ever `far` and every kart ran ground-tilt raycasts at 30Hz +
-- KartFX all race. Past ~400 studs a kart is a few pixels tall and the far tier's forced-flat attitude
-- cannot be seen -- except under a teammate's through-the-map plate, which is exactly why teammates are
-- exempted above rather than by raising this.
local TILT_DIST = 400
local LOD_CHECK_INTERVAL = 0.25
-- Perf mode (phones by default) runs the same tiers on much shorter leashes. FX at 120 is about "the
-- karts you are actually fighting"; the tilt/ground-sampling leash is what buys the 4 raycasts per
-- kart per frame back, and 300 still covers everything close enough to read as popping.
local PERF_FX_DIST = 120
local PERF_TILT_DIST = 300

-- Generous: a stream-in burst on a phone can hold an attribute back for seconds, and giving up early
-- costs a permanently frozen kart.
local POSE_SLOT_TIMEOUT = 15

-- Only still used to make the two RenderStep bind names unique per attached kart.
local nextHandleId = 0

local RemoteKartView = {}

-- What a cast must rewind by, so the server resolves hits against the world the caster actually saw.
-- Owned by the net layer now, re-exported because the ability path and ClockDebug import it here.
function RemoteKartView.renderDelay(): number
	return RemoteKartNet.renderDelay()
end

function RemoteKartView.bufferDelay(): number
	return RemoteKartNet.lag()
end

function RemoteKartView.clockStats(): { [number]: RemoteKartNet.Stat }
	return RemoteKartNet.stats()
end

-- Recent snap / catchup / outage / silence / resync events plus their running counts.
function RemoteKartView.netEvents(): ({ RemoteKartNet.Event }, { [string]: number })
	return RemoteKartNet.events()
end

-- LOD_LOG (Kart_LodLog). "The bots look laggy" has three different causes that look identical on
-- screen -- wrong LOD tier (far forces flat attitude and drops the ground raycasts), late packets, or
-- interpolation catching up -- and the only way to tell them apart is to read all three side by side.
-- Written by each view's LOD pass, printed once a second against the net layer's own per-owner stats.
type LodRow = { tier: string, dist: number, focused: boolean, name: string, pos: Vector3 }
local lodByOwner: { [number]: LodRow } = {}

function RemoteKartView.lodRows(): { [number]: LodRow }
	return lodByOwner
end

local LOD_LOG_ATTR = "Kart_LodLog"

-- Parked unless the flag is on (docs/client-cpu-hybrid-job.md: no client loop runs for nothing).
Loop.every(1, function()
	local stats = RemoteKartNet.stats()
	local now = os.clock()
	local rows: { string } = {}
	for owner, row in lodByOwner do
		local s = stats[owner]
		local last = RemoteKartNet.lastPoseAt(owner)
		table.insert(rows, string.format(
			"  owner=%-10d %-4s %-16s drawn=%.0f,%.0f,%.0f dist=%8.1f  since_pose=%6.0fms  lag=%.3f stale=%.3f extrap=%.3f depth=%d%s",
			owner, row.tier, row.name, row.pos.X, row.pos.Y, row.pos.Z, row.dist,
			if last then (now - last) * 1000 else -1,
			if s then s.lag else 0, if s then s.stale else 0,
			if s then s.extrap else 0, if s then s.depth else 0,
			if row.focused then "  <- followed" else ""))
	end
	if #rows == 0 then
		return
	end
	table.sort(rows)
	-- The focus the tiers are measured FROM, because "every kart says far" and "one kart says far" are
	-- different bugs: the first means the focus itself is wrong.
	local focus = getLocalFocusPosition()
	-- The SENDER's cadence, before any of the per-kart numbers below mean anything: one batch carries
	-- the whole layer, so a low rate here is every kart stuttering at once and no LOD tier can fix it.
	local hz, worstGap = RemoteKartNet.batchRate()
	print(string.format("[KartLOD] focus=%s  batch=%.1fHz worstGap=%.0fms  renderDelay=%.3f bufferDelay=%.3f\n%s",
		if focus then string.format("%.0f, %.0f, %.0f", focus.X, focus.Y, focus.Z) else "nil",
		hz, worstGap * 1000,
		RemoteKartNet.renderDelay(), RemoteKartNet.lag(), table.concat(rows, "\n")))
end, { active = function()
	return workspace:GetAttribute(LOD_LOG_ATTR) == true
end })

function RemoteKartView.attach(kartModel: Model, kartId: string): Handle
	nextHandleId = nextHandleId + 1
	-- Captured: nextHandleId is a module upvalue, so reading it later would give whatever the most
	-- recently attached kart got, not ours.
	local handleId = nextHandleId
	local syncBindName = "KartRemoteSync_" .. handleId
	local driverPinBindName = "KartDriverPin_" .. handleId

	local rootPart = kartModel:WaitForChild("Body", 30) :: BasePart?
	if not rootPart then
		warn("[RemoteKartView] Body did not replicate within timeout, attach failed")
		return { onSnapshot = function() end, detach = function() end, failed = true }
	end
	if not kartModel.PrimaryPart then
		kartModel.PrimaryPart = rootPart
	end

	-- The driver's seat (its KartSeatWeld pins the driver's HRP -- see DriverMount).
	local seatPart = kartModel:FindFirstChildOfClass("Seat")
	-- Name of the DriverMount seat weld (parented to the seat, Part1 = driver HRP).
	local SEAT_WELD_NAME = "KartSeatWeld"

	-- KartPoseBroadcast (Blink): this owner's pose updates, routed here by the module dispatcher
	-- (keyed on Owner). We overwrite Body.CFrame locally (anchored, so no replication), bypassing
	-- Roblox's ~20-30Hz anchored throttle that made remote karts look laggy. broadcastFolder (Events)
	-- is still used below for the vanilla KartAnimRelay.
	local ownerUserId = kartModel:GetAttribute("OwnerUserId")
	-- Pose-broadcast routing key (see kart.blink KartPose.Slot): the server sends this compact id
	-- instead of the UserId; we register our handler under it. Written before the Model is parented,
	-- but attribute replication does NOT reliably beat the Model on a stream-in burst -- see the
	-- bounded wait at the attach site.
	local poseSlotAttr = kartModel:GetAttribute("PoseSlot")
	local poseSlot: number? = if typeof(poseSlotAttr) == "number" then poseSlotAttr else nil
	-- Anchor the broadcast quantizes position against (kart's spawn). Set server-side pre-parent, so
	-- it's replicated by the time Body is. Fallback to the current pose (≈ spawn at attach) only if a
	-- stale kart lacks it — a wrong origin just offsets this one remote kart, never gameplay.
	local poseOriginAttr = kartModel:GetAttribute("PoseOrigin")
	local poseOrigin: Vector3 = if typeof(poseOriginAttr) == "Vector3" then poseOriginAttr else rootPart.CFrame.Position
	local broadcastFolder = ReplicatedStorage:WaitForChild("Events", 30)

	-- Ride height/hitbox must come from the DISPLAYED model: a cosmetic skin swaps the model
	-- (e.g. Kart5 wearing the Kart8 body), whose wheel geometry differs from the base kartId's,
	-- so resolving off KartTemplates[kartId] sinks the kart. The replicated model's Name is the
	-- skin's template name; fall back to kartId when it isn't a skin.
	local templateModel = KartSkinConfig.findTemplate(ReplicatedStorage.KartTemplates, kartModel.Name)
		or KartSkinConfig.findTemplate(ReplicatedStorage.KartTemplates, kartId)
	local stats = KartConfigs.resolveForModel(kartId, templateModel or kartModel)
	local state = Tick.initialState(rootPart.CFrame, 0)
	local viewTrove = ModuleUtils.Trove.new()
	local cosmeticTrove: any? = nil
	local cosmeticsEnabled = false

	local synthInput: Types.Input = {
		tick = 0, steer = 0, throttle = false, brake = false, drift = false, slow = false,
	}
	local getInput = function() return synthInput end

	local function setCosmeticsEnabled(enabled: boolean)
		if cosmeticsEnabled == enabled then return end
		cosmeticsEnabled = enabled
		if not enabled then
			if cosmeticTrove then
				cosmeticTrove:Clean()
				cosmeticTrove = nil
			end
			return
		end
		local trove = viewTrove:Extend()
		cosmeticTrove = trove
		-- LOD only toggles the expensive particle FX (KartFX). ChassisTilt is attached
		-- permanently below: detaching it zeroes Body.PivotOffset and visibly flattens
		-- the kart when the viewer crosses the LOD threshold on a ramp.
		local fxHandle = KartFX.attach(kartModel, state, getInput, stats.DriftMaxSlipAngle)
		trove:Add(function() fxHandle.detach() end)
		-- Pipe flames driven by replicated boost state (BoostActive -> boostTimer) + drift.
		local nitroHandle = NitroFlames.attach(kartModel, state, false)
		trove:Add(function() nitroHandle.detach() end)
		local wheelTrailsHandle = WheelTrails.attach(kartModel, state, kartId)
		trove:Add(function() wheelTrailsHandle.detach() end)
		local fumesHandle = KartFumes.attach(kartModel, state)
		trove:Add(function() fumesHandle.detach() end)
		local slamHandle = TankSlam.attach(kartModel, state)
		trove:Add(function() slamHandle.detach() end)
		-- Rivals were silent: EngineAudio only ever attached to the own kart. The state written
		-- above carries everything its RPM model reads (velocity / onGround / drift / boostTimer),
		-- so it runs unchanged here in its remote mix. On the LOD trove deliberately — a whole grid
		-- of karts each holding engine loops is worth bounding, and this already tears down past
		-- TILT_DIST, well outside the ~150-stud audible field.
		local engineAudioHandle = EngineAudio.attach(kartModel, state, stats, true)
		trove:Add(function() engineAudioHandle.detach() end)
	end

	-- near / mid / far, set by updateCosmeticLOD, read by the render bind to gate
	-- the 4-wheel SurfaceFollow.
	local lodTier: string = "far"
	-- This is the kart a spectator is following, not one of the others in shot: it gets the driver's
	-- own sampling rate rather than the background throttle. Refreshed on the LOD tick, since it only
	-- changes when the watcher cycles targets.
	local focused = false

	-- GiantMode/MiniMode ride height. The sim reads state.hitboxScale, which a remote never has --
	-- the size arrives as the model's own scale, against the original the ability stashed. Without it
	-- a giant's resting height is computed for a normal kart and its wheels read as out of reach.
	local function currentSizeScale(): number
		local orig = kartModel:GetAttribute("Kart_OrigScale")
		if typeof(orig) ~= "number" or orig <= 0 then
			return 1
		end
		return kartModel:GetScale() / orig
	end

	-- Same side as the local player, by kart TeamId (the source TeammateMarker plates read). Only ever
	-- called on the 4Hz LOD tick, so the two attribute reads stay off the render path.
	local function isTeammate(): boolean
		local team = kartModel:GetAttribute("TeamId")
		if typeof(team) ~= "string" or team == "" or team == "FFA" then
			return false
		end
		local lp = Players.LocalPlayer
		local mine = lp and MatchScene.findByOwner(lp.UserId)
		return mine ~= nil and mine:GetAttribute("TeamId") == team
	end

	-- The player's rival-effects setting, as a distance test. A SPECTATED kart is exempt: it is the
	-- only thing on screen. Distance is nil when there is no focus position to measure from.
	local function rivalFxAllowed(d: number?): boolean
		if focused then
			return true
		end
		local mode = PerfMode.rivalFx()
		if mode == "off" then
			return false
		end
		if mode == "near" then
			return d ~= nil and d <= PERF_FX_DIST
		end
		return true
	end

	local function noteLod(tier: string, dist: number)
		if typeof(ownerUserId) == "number" then
			lodByOwner[ownerUserId] = { tier = tier, dist = dist, focused = focused, name = kartModel.Name,
				pos = kartModel:GetPivot().Position }
		end
	end

	local function updateCosmeticLOD()
		local lp = Players.LocalPlayer
		focused = lp ~= nil and typeof(ownerUserId) == "number"
			and MatchLayer.spectatedOwner(lp) == ownerUserId
		local focus = getLocalFocusPosition()
		if not focus or not kartModel.Parent then
			lodTier = "far"
			setCosmeticsEnabled(false)
			noteLod("far", -1)
			return
		end
		local tiltDist = if PerfMode.on() then PERF_TILT_DIST else TILT_DIST
		-- A followed kart is never background, whatever the camera's distance says: the spectator is
		-- looking straight at it, so it keeps every tier the local player's own kart would have.
		-- Nor is a TEAMMATE: their plate reads through the map at any range (TeammateMarker), so a
		-- teammate is being watched from further away than anyone else on the grid, and the far tier's
		-- forced-flat attitude is exactly what makes them read as glitching under that plate.
		if focused or isTeammate() then
			lodTier = "near"
			noteLod("near", (state.position - focus).Magnitude)
			-- The teammate exemption is about ATTITUDE (the forced-flat far tier under a plate that
			-- reads through the map), not about effects — so perf mode still gets to drop their
			-- smoke while keeping them sitting on the road properly.
			setCosmeticsEnabled(rivalFxAllowed((state.position - focus).Magnitude))
			return
		end
		local d = (state.position - focus).Magnitude
		-- KartFX runs on both near AND mid (visible up to the tilt leash) so remote karts
		-- keep their driving presence until they're true background.
		if d <= FX_DIST then
			lodTier = "near"
		elseif d <= tiltDist then
			lodTier = "mid"
		else
			lodTier = "far"
		end
		noteLod(lodTier, d)
		setCosmeticsEnabled(lodTier ~= "far" and rivalFxAllowed(d))
	end

	-- Wheels always animate (cheap, useful at any distance).
	local wheelHandle = WheelAnimator.attach(kartModel, state, getInput, stats)
	viewTrove:Add(function() wheelHandle.detach() end)

	-- Collision FX permanent (not LOD-gated) so sparks/sound carry at any distance;
	-- triggered by the collided flag in KartPoseBroadcast.
	local collisionFxHandle = CollisionFX.attach(kartModel)
	viewTrove:Add(function() collisionFxHandle.detach() end)

	-- Face is model art, not an FX emitter, so it isn't LOD-gated either -- a kart going
	-- red across the track is exactly the read it exists for.
	local faceHandle = KartFace.attach(kartModel, state)
	viewTrove:Add(function() faceHandle.detach() end)

	-- Chassis tilt permanent too: LOD-detaching it sets PivotOffset to identity and
	-- flattens the kart at the threshold. Cheap (one bind), so always-on is free.
	-- Since it always runs and always overwrites Body.CFrame, ChassisTilt is the SINGLE
	-- writer: the render bind below only updates renderBasePose (the untilted target) and
	-- ChassisTilt writes base*tilt once, instead of both writing the welded assembly.
	local renderBasePose = rootPart.CFrame
	local tiltHandle = ChassisTilt.attach(kartModel, state, function() return renderBasePose end)
	viewTrove:Add(function() tiltHandle.detach() end)

	-- Replaced by RemoteKartNet.attach below; a kart with no pose slot keeps this no-op and sits still.
	local netHandle: RemoteKartNet.Handle = { step = function() return nil :: any end, detach = function() end }
	local renderVel: Vector3? = nil
	local renderYawRate = 0

	local initialCFrame = rootPart.CFrame
	local _, initialYawValue = initialCFrame:ToOrientation()
	local renderPos = initialCFrame.Position
	local renderYaw = initialYawValue
	-- Most-recent velocity (for wheel spin in WheelAnimator).
	local latestVel = 0
	-- Split of that same segment: no velocity rides the wire, and ChassisTilt's airborne arc pitch
	-- needs vertical and horizontal apart (latestVel is the full 3D magnitude).
	local latestVertVel = 0
	local latestAirVel = Vector3.zero
	-- Mini-turbo charge tier (0..3): rides the pose stream now, not an attribute. Latest-wins.
	local latestTier = 0
	-- ...and so do the three cosmetic bools that drive the flames, the drift jet and the jump flip.
	local latestDrift = false
	local latestOnGround = true
	local latestBoost = false
	-- Throttle timer for the 4-wheel ground tilt raycast (GROUND_SAMPLE_INTERVAL).
	local lastGroundSampleAt = 0
	-- Where the last fit was taken. A kart standing still (a lobby full of them, a grid before the
	-- flag) re-fits the same plane through the same four points forever, so a stationary one holds
	-- its fit and only re-probes at STILL_SAMPLE_INTERVAL -- enough that ground moving out from
	-- under it (a platform, streamed-in geometry) is still picked up promptly.
	local lastSamplePos = Vector3.zero
	local STILL_SAMPLE_EPS = 0.05
	local STILL_SAMPLE_INTERVAL = 0.5
	-- What the raycast last fitted, kept apart from state.lastGroundNormal (the attitude ChassisTilt
	-- is actually given). The fit only refreshes on a sample; the attitude is rebuilt EVERY frame from
	-- it plus the trajectory, so the pitch moves at framerate off a continuous signal instead of
	-- stepping at the sample rate off a discontinuous one.
	local fittedNormal = Vector3.yAxis
	-- What the last raycast actually returned. fittedNormal chases it per frame so the ROLL is
	-- continuous too -- the fit only refreshes at GROUND_SAMPLE_INTERVAL, and a 30 Hz staircase in the
	-- roll would survive whatever we do to the pitch.
	local fittedTarget = Vector3.yAxis

	if typeof(ownerUserId) == "number" then
		local owner = ownerUserId :: number
		local function attachPoseNet(slot: number)
			-- Collision is the one thing the net layer hands BACK rather than putting on the pose: it is an
			-- EVENT, so it must fire on the packet that carried it rather than be sampled once a frame.
			netHandle = RemoteKartNet.attach(slot, owner, poseOrigin, rootPart.CFrame,
				function(speed, yaw)
					collisionFxHandle.trigger(speed)
					faceHandle.hit()
					-- No direction on the wire, so recoil back along its own heading -- right for the wall and
					-- rear-end hits that dominate, and a plausible rock for the rest.
					ChassisTilt.jolt(kartModel, -MathUtil.forwardFromYaw(yaw), math.clamp(speed / 90, 0.2, 1))
				end)
			viewTrove:Add(function() netHandle.detach() end)
		end

		if poseSlot ~= nil then
			attachPoseNet(poseSlot)
		else
			-- Missing PoseSlot used to mean no handler was EVER registered: the kart bound, drew, and then
			-- sat still for its whole life with nothing logged, which reads from the outside like the
			-- server never sent poses. Wait it out instead, and say so if it truly never arrives.
			local dead = false
			viewTrove:Add(function() dead = true end)
			task.spawn(function()
				local deadline = os.clock() + POSE_SLOT_TIMEOUT
				while not dead and os.clock() < deadline do
					local v = kartModel:GetAttribute("PoseSlot")
					if typeof(v) == "number" then
						attachPoseNet(v :: number)
						return
					end
					task.wait(0.1)
				end
				if not dead then
					warn(string.format(
						"[RemoteKartView] kart of %d never replicated PoseSlot after %.1fs - it will never move",
						owner, POSE_SLOT_TIMEOUT))
				end
			end)
		end
	end

	-- Ability anim relay: the driver's one-shot KartAnim is rebroadcast here and
	-- stamped onto our state so the already-attached ChassisTilt plays the identical
	-- flip/spin. applyToState recomputes the os.clock deadline against our clock.
	if broadcastFolder and typeof(ownerUserId) == "number" then
		local animRelay = broadcastFolder:WaitForChild("KartAnimRelay", 5)
		if animRelay and animRelay:IsA("RemoteEvent") then
			viewTrove:Connect(animRelay.OnClientEvent, function(relayOwnerId, anim)
				if relayOwnerId ~= ownerUserId then return end
				if type(anim) ~= "table" then return end
				KartAnim.applyToState(state, anim)
			end)
		end
	end

	local lastYaw: number = initialYawValue
	local lastYawAt = os.clock()

	-- Wall-ride mirrors an attribute the driver's client sets on a state CHANGE, so reading it per
	-- frame per kart bought nothing but the lookup. Cached off the change signals instead.
	local wallRideActive = false
	local wallRideNormal: Vector3? = nil
	local function readWallRide()
		wallRideActive = kartModel:GetAttribute("WallRide") == true
		local n = kartModel:GetAttribute("WallRideNormal")
		wallRideNormal = if typeof(n) == "Vector3" then n else nil
	end
	readWallRide()
	viewTrove:Connect(kartModel:GetAttributeChangedSignal("WallRide"), readWallRide)
	viewTrove:Connect(kartModel:GetAttributeChangedSignal("WallRideNormal"), readWallRide)

	-- Start-line lock (KartService:SetLockedForRound). Cached off the change signal for the same reason
	-- wall-ride is: this would otherwise be an attribute read per frame per kart.
	local parked = kartModel:GetAttribute("Parked") == true
	local parkHold: Vector3? = nil
	local function readParked()
		parked = kartModel:GetAttribute("Parked") == true
		if not parked then
			parkHold = nil
		end
	end
	viewTrove:Connect(kartModel:GetAttributeChangedSignal("Parked"), readParked)

	-- Speed is a LOCAL attribute (client sets don't replicate) that outside consumers read --
	-- magnetizer, checkpoint arrow, Karts.getSpeed. Already rounded, so deduping the write costs a
	-- comparison and removes most of them: at cruise the rounded value simply doesn't move.
	local lastSpeedPublished: number? = nil

	local function pullCosmeticState(now: number, posForCosmetics: Vector3, yawForCosmetics: number)
		state.position = posForCosmetics
		state.yaw = yawForCosmetics

		-- Velocity (wheel spin) is derived from Δposition in the render bind. velDirAngle isn't sent,
		-- so approximate it as facing -- spectator drift-slip visuals are cosmetic and minor.
		state.velocity = latestVel
		state.velDirAngle = yawForCosmetics
		state.verticalVel = latestVertVel
		state.airHorizontalVel = latestAirVel
		-- Publish speed as a LOCAL attribute (non-replicating) so consumers that read kart Speed on this
		-- client -- magnetizer, checkpoint arrow, Karts.getSpeed -- keep working now that the server no
		-- longer replicates Speed. Derived from Δposition; rounded, and only written when the rounded
		-- value actually moves (an attribute write is an engine round-trip plus a signal fan-out).
		local speedRounded = math.round(latestVel)
		if speedRounded ~= lastSpeedPublished then
			lastSpeedPublished = speedRounded
			kartModel:SetAttribute("Speed", speedRounded)
		end

		-- Contact pose, republished LOCALLY every frame. RemoteContactProvider reads it to size
		-- kart-vs-kart contact, but the only ATTRIBUTE writer is the server at respawn/unstuck -- so for
		-- a kart that is simply DRIVING the snap was stale, the reader found nothing fresh, and
		-- `rVelocity` fell back to Vector3.zero.
		--
		-- That meant every contact resolved against a target treated as STATIONARY, which inverts the
		-- rub-vs-bump gate in the commonest case in a race: running 250 behind someone doing 240 is a
		-- 10 studs/s closing speed -- a rub, full speed kept -- but measured against a stationary kart
		-- it reads 250 and lands as a bump. Publishing the interpolated pose and the driver's real
		-- velocity makes the closing speed true, which is what Tuning.KartImpactClosing is tuned against.
		--
		-- Through KartPoseCache rather than five SetAttribute calls: this is client-local data going to
		-- one client consumer, so it never needed to be on the instance at all. The server's Snap*
		-- writes still land as attributes and still win when they are fresher (see the reader).
		KartPoseCache.publish(kartModel, posForCosmetics, yawForCosmetics,
			renderVel or Vector3.zero, renderYawRate, KartPoseCache.serverNow())

		-- Effect-sync from the driver so spectators see the same FX. Off the POSE STREAM, not the
		-- replicated attributes: those sit behind Kart_ReplicateAttrs, and a missing OnGround attribute
		-- reads as `~= false` = grounded, which is what silently disabled every remote jump flip
		-- (ChassisTilt gates the trick on `not state.onGround`) along with the flames.
		state.drift = latestDrift
		state.onGround = latestOnGround
		state.boostTimer = if latestBoost then 1 else 0
		-- BoostActive now means "the boost is being applied", so it maps to both: the driver already
		-- dropped it on brake/reverse, and a remote kart has no input to re-derive that from.
		state.boostActive = latestBoost
		state.driftTier = latestTier
		-- Wall-ride: mirror the driver's roll-onto-wall (ChassisTilt reads these).
		state.wallRideActive = wallRideActive
		state.wallRideNormal = wallRideNormal

		-- Steer (wheel turn) isn't sent -- estimate it from yaw rate (a turning kart has turned wheels).
		local dt = math.max(now - lastYawAt, 1 / 240)
		local yawDelta = MathUtil.shortestArcDelta(yawForCosmetics, lastYaw)
		synthInput.steer = math.clamp((yawDelta / dt) / 2.0, -1, 1)
		lastYaw = yawForCosmetics
		lastYawAt = now
	end

	-- Per-spectator ground tilt: sample at OUR rendered position, not the driver's.
	-- Extrapolation can offset renderPos, and the ground there can differ, so local
	-- sampling guarantees the tilt matches what this viewer sees.
	local groundRcParams = RaycastParams.new()
	groundRcParams.FilterType = Enum.RaycastFilterType.Exclude
	-- GOTCHA: exclude EVERY kart and every drawn rider, not just this one, or the ground probe hits a
	-- neighbour's anchored Body (or this kart's own driver) and returns garbage normals -- the packed
	-- start grid pitching up and down against itself. Shared with the sim's own filter: this used to
	-- walk Workspace.Karts, which a race never puts a kart in (they live in per-match scenes), so the
	-- list was just this kart for the whole race.
	local function rebuildGroundFilter()
		groundRcParams.FilterDescendantsInstances = RemoteContactProvider.probeExclusions(kartModel)
	end
	rebuildGroundFilter()
	RemoteContactProvider.onExclusionsChanged(viewTrove, rebuildGroundFilter)
	viewTrove:BindToRenderStep(syncBindName, Enum.RenderPriority.Camera.Value - 2, function(dt)
		if not kartModel.Parent then return end

		local now = os.clock()
		-- The whole netcode half of this bind is one call now: RemoteKartNet turns the packet stream
		-- into a drawn pose. Everything below is cosmetic and local -- tilt, ground, FX, the driver pin.
		local p = netHandle.step(dt, getLocalFocusPosition())
		if p then
			renderPos, renderYaw = p.pos, p.yaw
			latestVel, latestVertVel, latestAirVel = p.speed, p.vertVel, p.airVel
			latestTier, latestDrift, latestOnGround, latestBoost = p.tier, p.drift, p.onGround, p.boost
			renderVel, renderYawRate = p.vel, p.yawRate
		end

		if parked then
			local hold = parkHold
			if hold and (renderPos - hold).Magnitude < PARK_DEADBAND then
				renderPos = hold
			else
				parkHold = renderPos
			end
		end

		-- Ground sampling, LOD-tiered: skipped at far to save 4 raycasts/frame/kart.
		-- ChassisTilt eases to flat at normal=yAxis, so it doesn't snap at the threshold.
		if lodTier == "far" then
			fittedTarget = Vector3.yAxis
			fittedNormal = Vector3.yAxis
			state.lastGroundNormal = Vector3.yAxis
			state.onGround = true
		elseif (focused or now - lastGroundSampleAt >= GROUND_SAMPLE_INTERVAL)
			and (now - lastGroundSampleAt >= STILL_SAMPLE_INTERVAL
				or (renderPos - lastSamplePos).Magnitude > STILL_SAMPLE_EPS)
		then
			-- The sampler's wheel-hold budget is denominated in SIM TICKS, and we are not the sim: a
			-- focused kart samples every render frame, everything else on a wall-clock throttle. Left
			-- implicit, WheelHoldMaxTicks meant 6 frames — 200 ms at the 30 Hz throttle, ~25 ms at
			-- 240 fps — so the hold that bridges a wheel leaving a ramp lip changed length with the
			-- viewer's framerate, and the plane fit flipped under it. Spend the budget in seconds.
			local sampleDt = if lastGroundSampleAt > 0 then now - lastGroundSampleAt else stats.FixedDt
			lastGroundSampleAt = now
			lastSamplePos = renderPos
			-- Sample where the kart is DRAWN, which is what the header comment always claimed and the
			-- code didn't do. Sampling sampleSnap.pos was only "exact for the moment shown" back when
			-- rendering was pure interpolation; with prediction on, the drawn pose is a horizon ahead
			-- of any snapshot. Worse, sampleSnap alternates between branches -- s1 (a segment behind)
			-- while interpolating, newest while coasting -- so on a ramp lip the plane was re-fitted
			-- ~8 studs apart frame to frame and the tilt chased the flip. renderPos is continuous.
			local samplePos = renderPos
			local sampleYaw = renderYaw
			-- The SAME sampler the driver's own sim runs (SurfaceFollow.sample -- the legacy path --
			-- accepts a hit anywhere down the 515-stud probe, so one wheel off the edge of a corner
			-- fitted a plane through ground hundreds of studs below and rolled the kart to the 60 deg
			-- ChassisTilt clamp). sampleSuspension drops a wheel that can't reach and leans on the
			-- bounded 2-wheel synth instead, which is what makes the driver's own kart clip a corner
			-- flat. No look-ahead here on purpose: we are drawing a pose that already happened.
			-- NO STEP CEILING. The sampler normally rejects ground more than Kart_StepClimbHeight above
			-- the body, because the SIM has to decide whether a kart may drive up a thing. A view does
			-- not: it is not granting the kart permission to climb anything, it is asking where the
			-- surface under it already is. Enforcing the rule here made the probe refuse to see a ramp
			-- and fall through to the floor beneath -- measured on a 32 deg slope, every wheel live and
			-- the fit not partial, fitY came back as exactly the floor height 5.7 studs under the ground
			-- the kart was actually on. Self-sustaining too: drawn low, the ceiling drops further.
			-- rideUp stays false. It only edits footprintGroundY to mount things ABOVE the ceiling, which
			-- is 5 extra casts to work around a rule we are no longer applying.
			local sample = SurfaceFollow.sampleSuspension(
				samplePos, sampleYaw, latestVel, sampleYaw, stats, groundRcParams,
				-- upNormal must be the RAW last fit, never the eased one. It is not cosmetic: the sampler
				-- measures each corner's reach against the TILTED body, so feeding it a normal that lags
				-- flatter than the real surface makes the downhill corners read as out-of-reach ledges.
				-- That drops them, the 2-live path substitutes a fixed lean, the body stays flat, and the
				-- next sample measures against that flat body again -- a latch that rides the whole slope
				-- level (SurfaceFollow's own note at the reach cutoff). It only latches while MOVING:
				-- parked, the ease converges and the loop is stable, which is exactly the stationary-is-
				-- fine / moving-is-flat split.
				state.wheelY, state.wheelHoldTicks, currentSizeScale(), fittedTarget, false,
				sampleDt / stats.FixedDt, VIEW_STEP_CEILING)
			-- nil normal means one of two different things, and flattening both is what popped a kart
			-- level for a frame mid-ledge: partialHit = "no plane measurable, keep what we had",
			-- everything missed = genuinely airborne, ease to flat.
			if sample.groundNormal then
				fittedTarget = sample.groundNormal
			elseif not sample.partialHit and not latestOnGround then
				-- Flatten ONLY when the driver agrees they are airborne. Our probe failing to find
				-- ground under a kart whose own sim says it is grounded is OUR miss -- the ray origin
				-- rides the wire Y so prediction can start it off the surface, the step-ceiling rejects
				-- ground more than Kart_StepClimbHeight above the body, geometry may not be streamed in
				-- yet. Slamming the target to yAxis on one of those snapped the kart level for a sample
				-- and back, which reads as the tilt resetting, and only at speed because a parked kart's
				-- probe never misses. Holding the last fit costs nothing: a genuinely airborne kart has
				-- the flag and still flattens.
				fittedTarget = Vector3.yAxis
			end
			-- NOT written to state.onGround. That is the driver's own answer (Flags bit4, set on every
			-- packet just above) and this one flickers: over a crest or a ramp lip our 4-wheel probe
			-- drops in and out between samples. It was overwriting the wire value every frame, so the
			-- flag ChassisTilt picks its tilt tau from -- grounded vs the takeoff/landing transition --
			-- flapped on exactly the geometry the flicker happens on.
		end

		-- Rebuild the attitude every frame: pitch off the trajectory (continuous by construction), roll
		-- off the eased plane fit (only geometry knows about banking). Grounded only -- airborne is
		-- already eased to flat by ChassisTilt, and a ballistic arc is not a surface. `far` karts keep
		-- the flat they were just given, so this can't un-flatten the background.
		if lodTier ~= "far" then
			local eased = fittedNormal:Lerp(fittedTarget, MathUtil.expAlpha(dt, FITTED_NORMAL_TAU))
			fittedNormal = if eased.Magnitude > 1e-3 then eased.Unit else fittedTarget
			-- The fitted plane IS the attitude, pitch and roll both. Pitch cannot come from the replicated
				-- velocity even now that it carries a vertical rate: that rate is the CHASSIS rising, which
				-- over a bump or under suspension travel says nothing about the surface angle. Geometry is the
				-- only honest source for an angle -- and it is cosmetic, so a local answer that differs slightly
				-- between viewers costs nothing.
				state.lastGroundNormal = fittedNormal
		end

		-- The drawn pose IS the replicated one. There is deliberately no local ground-follow here: that
		-- would be a SECOND source of truth for where the kart is, and every disagreement between it and
		-- the wire then needs reconciling -- which is how this once grew a plane-walk, a decaying offset,
		-- a deadzone, a drift clamp and a ground/air switch, none of which fixed the actual defect. The
		-- defect was upstream: a grounded kart shipped a FLAT world velocity, so both the interpolation
		-- tangent and the prediction drew a level path while it climbed. Fixed at the sender
		-- (MathUtil.worldVelocity), so the wire Y is right on a slope and interpolating it is the whole
		-- job. Only the TILT is still derived locally, because pitch/roll are not replicated at all.

		-- Publish the untilted target pose for ChassisTilt (the single writer, Camera-1
		-- after this) -- no Body.CFrame write here, so the welded assembly moves once/frame.
		renderBasePose = CFrame.new(renderPos + ContactNudge.take(kartModel, dt)) * CFrame.fromOrientation(0, renderYaw, 0)

		-- Hitbox viz (H key) is own-kart-only; remote/bot karts never show it.

		pullCosmeticState(os.clock(), renderPos, renderYaw)
	end)

	-- (Removed) The anti-jitter watcher used to re-assert our pose over the server's ~20Hz
	-- replicated Body write (Inbound.luau PivotTos the kart). Now that ChassisTilt is the single
	-- writer and rewrites the full pose every frame, a server write is overwritten within a frame,
	-- so the extra per-kart CFrame write isn't worth it. Re-add (git) if server-pose flashing
	-- reappears -- or better, stop the server PivotTo from replicating (see Inbound.luau).

	-- Driver-character pin (spectator-only). The driver is welded to the server-owned Body
	-- so it renders at the current server pose and floats off our delayed kart. Re-apply
	-- the seat weld locally each frame to snap its HRP to OUR rendered seat. Runs at Camera
	-- (after ChassisTilt's Camera-1 re-pivot) so it uses the tilted seat CFrame; no-op when
	-- unmounted. OwnKartView renders in real time and never needs this.
	-- Bound only while a driver is actually welded on. A riderless kart — parked in the lobby, a bot
	-- with no rig, any kart between spawn and mount — has nothing to pin, and this used to run on
	-- every one of them every frame to discover that. The weld is a CHILD of the seat, so the seat's
	-- own signals are the entire mount/dismount trigger; no polling.
	if seatPart then
		local seatWeld: Weld? = nil
		local pinBound = false
		-- C1 is written once at mount (DriverMount) and never again, so its inverse is a matrix
		-- op that was being redone per kart per frame. Re-read off the signal in case that changes.
		local c1Inverse = CFrame.identity
		local c1Conn: RBXScriptConnection? = nil
		-- Beyond this the correction is a rig a few hundred studs away being nudged by at most the
		-- render delay's worth of travel; 15Hz is indistinguishable and the write is the expensive part.
		local PIN_LOD_DIST = 300
		local PIN_LOD_INTERVAL = 1 / 15
		local lastPinLodCheck = 0
		local pinInterval = 0
		local lastPinAt = 0
		-- This kart's own two-pose blend. Timed off the pin's own clock rather than a frame delta: the
		-- pin throttles to 15Hz past PIN_LOD_DIST, so a per-frame step would slide a distant driver in
		-- at a fraction of the rate.
		local pushT = 1
		local lastPushAt = 0

		local function pinDriver()
			local weld = seatWeld
			if not weld or not kartModel.Parent or weld.Part0 ~= seatPart then return end
			local hrp = weld.Part1
			if not hrp or not hrp.Parent then return end

			local now = os.clock()
			if now - lastPinLodCheck >= LOD_CHECK_INTERVAL then
				lastPinLodCheck = now
				local focus = getLocalFocusPosition()
				pinInterval = if focus and (state.position - focus).Magnitude > PIN_LOD_DIST
					then PIN_LOD_INTERVAL
					else 0
			end
			if pinInterval > 0 and now - lastPinAt < pinInterval then return end
			lastPinAt = now

			-- Same constraint the weld enforces: hrp = seat * C0 * C1:Inverse(), with the rider
			-- turned onto the turret's bearing on a kart that has one (riderC0 is a no-op
			-- otherwise). The weld's own C0 stays the server's, so this reads the same base every
			-- frame however far the turret has swung.
			-- Two-pose karts (the Shopping Cart) slide their driver between pushing and riding. Same
			-- ease and same thresholds the driver's own client runs, so both machines land him in the
			-- same place. Identity on every other kart.
			local pushDt = if lastPushAt > 0 then math.min(now - lastPushAt, 0.25) else 0
			lastPushAt = now
			pushT = DriverSeat.easePush(pushT, state.velocity, pushDt)
			local c0 = TurretAnimator.riderC0(kartModel, seatPart, weld.C0)
				* DriverSeat.pushDelta(kartModel, pushT)
			local target = seatPart.CFrame * c0 * c1Inverse
			-- Assigning hrp.CFrame moves a whole ~15-part character assembly through the engine, and
			-- it is the single most expensive thing this view does per frame. It is also usually a
			-- NO-OP: the driver is welded to the seat, the seat rides the Body we just moved, so the
			-- rig is already there. The write exists only to undo the server's ~20Hz replication of
			-- the character's own pose, so pay for it on the frames that actually disagree.
			local cur = hrp.CFrame
			if (target.Position - cur.Position).Magnitude < 1e-3
				and target.RightVector:Dot(cur.RightVector) > 0.999999
				and target.UpVector:Dot(cur.UpVector) > 0.999999
			then
				return
			end
			hrp.CFrame = target
		end

		local function setPinBound(on: boolean)
			if on == pinBound then return end
			pinBound = on
			if on then
				RunService:BindToRenderStep(driverPinBindName, Enum.RenderPriority.Camera.Value, pinDriver)
			else
				RunService:UnbindFromRenderStep(driverPinBindName)
			end
		end

		-- Part0 is matched in the pin rather than here: the weld replicates as one instance, but a
		-- reference property landing a beat after the child event would leave us unbound for good.
		local function refreshSeatWeld()
			local found = seatPart:FindFirstChild(SEAT_WELD_NAME)
			local weld = if found and found:IsA("Weld") then found :: Weld else nil
			seatWeld = weld
			if c1Conn then
				c1Conn:Disconnect()
				c1Conn = nil
			end
			if weld then
				c1Inverse = weld.C1:Inverse()
				c1Conn = weld:GetPropertyChangedSignal("C1"):Connect(function()
					c1Inverse = weld.C1:Inverse()
				end)
			else
				c1Inverse = CFrame.identity
			end
			setPinBound(weld ~= nil)
		end

		viewTrove:Add(seatPart.ChildAdded:Connect(refreshSeatWeld))
		viewTrove:Add(seatPart.ChildRemoved:Connect(refreshSeatWeld))
		viewTrove:Add(function()
			setPinBound(false)
			if c1Conn then
				c1Conn:Disconnect()
				c1Conn = nil
			end
		end)
		refreshSeatWeld()
	end

	local lodRunning = true
	viewTrove:Add(function()
		lodRunning = false
		setCosmeticsEnabled(false)
	end)
	updateCosmeticLOD()
	task.spawn(function()
		while lodRunning and kartModel.Parent do
			updateCosmeticLOD()
			task.wait(LOD_CHECK_INTERVAL)
		end
	end)

	local detached = false
	local function detach()
		if detached then return end
		detached = true
		if typeof(ownerUserId) == "number" then
			lodByOwner[ownerUserId] = nil
		end
		netHandle.detach()
		-- The cache's weak keys cover a DESTROYED kart; a detach that leaves the model alive (skin
		-- swap, LOD teardown) has to drop the pose itself or contact keeps resolving against it.
		KartPoseCache.clear(kartModel)
		viewTrove:Clean()
	end

	return { onSnapshot = function(_snap) end, detach = detach }
end

return RemoteKartView
