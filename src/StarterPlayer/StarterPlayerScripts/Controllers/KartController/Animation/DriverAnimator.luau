--!strict
--@title: DriverAnimator
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	Animates the PLAYER sitting in the kart (R15 character), not the kart mesh. Local
	player's own kart only -- tracks on the network-owned character replicate to others.

	Packs are Animation instances under ReplicatedStorage.DriverAnimations.<PackName>.
	Required (9):
		Idle, Moving                         -- base layer, speed-blended
		MovingLeft, LeftLoop, LeftStop       -- steer-left triplet (intro -> loop -> outro)
		MovingRight, RightLoop, RightStop    -- steer-right triplet
		ToBrake                              -- brake intro
	Optional, silently skipped when absent:
		Braking, BrakingStop                 -- rest of the brake triplet; without a loop the
		                                        intro freezes on its last frame instead
		DriftingLeftStart/Loop/Stop          -- drift triplets (Skate)
		DriftingRightStart/Loop/Stop
		Jumping                              -- held while airborne
		ToMove                               -- one-shot pull-away from a standstill

	Pack selection: kart "DriverAnims" attr, else pack named after kartId, else DEFAULT_PACK.
	Layered by AnimationPriority: Idle (base) < Movement (steer/pull-away) < Action (brake)
	< Action2 (drift) < Action3 (jump); Idle also beats Humanoid.Sit (Core) to replace the
	welded sit pose.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))
local DriverSeat = require(Kart:WaitForChild("Util"):WaitForChild("DriverSeat"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local Log = require(Shared:WaitForChild("Log"))
local DriverActionRegistry = require(Shared:WaitForChild("DriverActionRegistry"))
local DriverActionTrack = require(Shared:WaitForChild("DriverActionTrack"))
local DriverActionConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("DriverActionConfig"))
local TurretAnimator = require(script.Parent.TurretAnimator)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)

local DriverAnimator = {}

-- Fallback for a kartId with no pack of its own (Default). "Kart4" here is the same set of
-- clips this used to name as "Kart3" -- the packs were renumbered so a pack's name is the kart that
-- uses it, so every KartN model now resolves by id and the DriverAnims attr is exception-only.
local DEFAULT_PACK = "Kart4"

-- Workspace attribute that gates the whole system (false = off). See `enabled`.
local ENABLE_ATTR = "Kart_DriverAnims"

-- The driver's seat pose (the pack's SeatFix / SeatRot) is NOT applied here. It is baked into the
-- seat weld by DriverMount on the SERVER, because a client-side weld write moves the rider on that
-- screen alone -- see DriverSeat.packOffset.

-- Steering deadzone (smoothed steer magnitude) before a turn pose engages.
local STEER_DEADZONE = 0.22
-- Speed (studs/s) at which the base layer is fully in the "Moving" pose; below
-- ~0 it's fully Idle. Linear blend between.
local MOVING_FULL_SPEED = 26
-- Minimum forward/backward speed for the brake pose to engage (no brake pose at a standstill).
local BRAKE_MIN_SPEED = 4
-- Speed past which the kart counts as pulling away, for the one-shot ToMove clip.
local PULL_AWAY_SPEED = 2

local FADE = 0.18 -- default crossfade for layer swaps

-- Ability arm-overlay tracks (SlimeThrow, …) sit ABOVE the base ladder (Idle/Movement/Action)
-- so the throw wins on the arm joints it keys while the lower body keeps steering.
local OVERLAY_PRIORITY = Enum.AnimationPriority.Action4
local OVERLAY_FADE = 0.12

-- Optional layers above the brake (Action). The frame loop already picks one state, so these only
-- decide who wins during a crossfade.
local DRIFT_PRIORITY = Enum.AnimationPriority.Action2
local JUMP_PRIORITY = Enum.AnimationPriority.Action3

export type Handle = { detach: () -> () }

-- Freeze a track on its last frame: speed 0 keeps it playing (and posing) without advancing. Used
-- when a triplet has an intro but no looped hold, which would otherwise snap back to the base pose
-- the moment the intro ends.
local function holdFinalFrame(t: AnimationTrack)
	t:Play(0)
	t.TimePosition = math.max(t.Length - 0.01, 0)
	t:AdjustSpeed(0)
end

-- One intro->loop->outro clip group. enter() plays intro then chains the looped
-- hold; exit() drops the hold and plays the outro once. A generation counter
-- guards the async intro->loop chain so a fast re-trigger can't resurrect a stale loop.
-- Only the intro is required; a pack may ship any prefix of the three.
type Triplet = {
	enter: () -> (),
	exit: () -> (),
	active: () -> boolean,
	dispose: () -> (),
}

local function makeTriplet(intro: AnimationTrack, loop: AnimationTrack?, stop: AnimationTrack?, priority: Enum.AnimationPriority): Triplet
	intro.Priority = priority
	intro.Looped = false
	if loop then
		loop.Priority = priority
		loop.Looped = true
	end
	if stop then
		stop.Priority = priority
		stop.Looped = false
	end

	local gen = 0
	local isActive = false
	local introConn: RBXScriptConnection? = nil

	local function clearConn()
		if introConn then introConn:Disconnect(); introConn = nil end
	end

	local function enter()
		if isActive then return end
		isActive = true
		gen += 1
		local myGen = gen
		clearConn()
		if stop then stop:Stop(FADE) end
		intro.Looped = false
		intro:AdjustSpeed(1) -- undo a previous holdFinalFrame
		intro:Play(FADE)
		-- Chain into the looped hold once the intro finishes (if still wanted).
		introConn = intro.Stopped:Connect(function()
			clearConn()
			if not (isActive and gen == myGen) then return end
			if loop then
				loop:Play(FADE)
			else
				holdFinalFrame(intro)
			end
		end)
	end

	local function exit()
		if not isActive then return end
		isActive = false
		gen += 1
		clearConn()
		intro:Stop(FADE)
		if loop then loop:Stop(FADE) end
		if stop then stop:Play(FADE) end
	end

	-- Teardown counterpart to exit(): drops the pending intro->loop chain without playing the outro,
	-- for when the tracks are about to be destroyed rather than handed back to the base layer.
	local function dispose()
		isActive = false
		gen += 1
		clearConn()
	end

	return { enter = enter, exit = exit, active = function() return isActive end, dispose = dispose }
end

-- A clip that is pending moderation, or owned by an account other than the place's creator, still
-- LoadAnimation()s and Play()s without erroring -- it just never gets a Length, so the driver sits in
-- the default pose and nothing is logged. Studio hides this (the uploader can always load their own
-- assets), so a published server is the only place it shows. Reported once per asset id per session,
-- so respawns and kart switches can't spam.
-- Shares _AnimProbe's switch: both report the same asset problem, and the answer is an upload, not a
-- code change -- so once it is known there is nothing to do with the line except read past it.
local clipReported: { [string]: boolean } = {}
local function verifyClip(t: AnimationTrack, id: string, label: string)
	if id == "" or clipReported[id] or workspace:GetAttribute("Kart_AnimProbe") ~= true then
		return
	end
	task.spawn(function()
		local deadline = os.clock() + 5 -- generous: a cold asset fetch on a slow client is not a failure
		while os.clock() < deadline do
			if t.Length > 0 then
				if not clipReported[id] then
					clipReported[id] = true
					Log.print(`[DriverAnims] OK {label} {id} ({string.format("%.2f", t.Length)}s)`)
				end
				return
			end
			task.wait(0.25)
		end
		if not clipReported[id] then
			clipReported[id] = true
			warn(`[DriverAnims] UNPLAYABLE {label} {id} — loaded but still has no length after 5s; the asset is pending moderation or is not owned by this place's creator`)
		end
	end)
end

-- Second-stage probe, for when verifyClip says the asset is fine but nothing visibly moves: whether the
-- playhead ADVANCES, whether the Animator is posing joints at all, and the rig facts that stop it.
-- `posedJoints` counts 1 for the root pin below, so >1 means the clip IS driving the body. Once per
-- session.
local motionChecked = false
local function motionCheck(model: Model?, t: AnimationTrack, label: string)
	if motionChecked or not model then
		return
	end
	motionChecked = true
	task.spawn(function()
		task.wait(1)
		local hum = model:FindFirstChildOfClass("Humanoid")
		local animator = hum and hum:FindFirstChildOfClass("Animator")
		local before = t.TimePosition
		task.wait(0.5)
		local posed = 0
		for _, d in model:GetDescendants() do
			if d:IsA("Motor6D") and d.Transform ~= CFrame.identity then
				posed += 1
			end
		end
		Log.printf(
			"[DriverAnims] motion %s | playing=%s advancing=%s (%.2f->%.2f len=%.2f) weight=%.2f speed=%.2f | tracks=%d posedJoints=%d | rig=%s",
			label, tostring(t.IsPlaying), tostring(t.TimePosition > before), before, t.TimePosition, t.Length,
			t.WeightCurrent, t.Speed,
			animator and #animator:GetPlayingAnimationTracks() or -1, posed, model:GetFullName())
	end)
end

local function resolvePackFolder(kartModel: Model, kartId: string): Folder?
	local root = ReplicatedStorage:FindFirstChild("DriverAnimations")
	if not root then return nil end
	local attr = kartModel:GetAttribute("DriverAnims")
	local wanted = if typeof(attr) == "string" and #attr > 0 then attr else kartId
	local folder = root:FindFirstChild(wanted) or root:FindFirstChild(DEFAULT_PACK)
	return folder :: Folder?
end

-- kartModel: the local player's kart. state/getInput: live sim state (same tables
-- OwnKartView feeds WheelAnimator). kartId: skin id, used for pack selection.
function DriverAnimator.attach(
	kartModel: Model,
	state: Types.KartState,
	getInput: () -> Types.Input?,
	kartId: string
): Handle
	local noop: Handle = { detach = function() end }

	local pack = resolvePackFolder(kartModel, kartId)
	if not pack then
		warn("[DriverAnimator] no DriverAnimations pack found (looked for "
			.. kartId .. " / " .. DEFAULT_PACK .. "); driver anims off")
		return noop
	end

	local gripStyle = DriverActionConfig.gripStyleFor(kartId)

	local function clip(name: string): Animation?
		local a = pack:FindFirstChild(name)
		return (a and a:IsA("Animation")) and a or nil
	end

	local trove = ModuleUtils.Trove.new()
	local alive = true
	-- Runtime kill switch: set workspace attribute "Kart_DriverAnims" = false to turn
	-- the driver animations off (tracks stop and the seat snaps back to the default
	-- pose); set true / clear to turn back on. Honored live, no rejoin needed.
	local enabled = workspace:GetAttribute(ENABLE_ATTR) ~= false

	-- Tracks are rebuilt whenever the driver's Animator (re)appears (respawn).
	local idle: AnimationTrack?, moving: AnimationTrack? = nil, nil
	local steerL: Triplet?, steerR: Triplet?, brake: Triplet? = nil, nil, nil
	local driftL: Triplet?, driftR: Triplet?, jump: Triplet? = nil, nil, nil
	local toMove: AnimationTrack? = nil
	local wasRolling = false
	-- Ability arm overlays keyed by action name (e.g. "SlimeThrow"), reloaded per Animator.
	local overlays: { [string]: AnimationTrack } = {}
	-- Arm-only hold clips, same keys. Only present for a grip style that has one authored.
	local holdOverlays: { [string]: AnimationTrack } = {}
	local loaded = false
	-- One load's tracks + the Animation objects built for the overlays. The driver's Animator outlives
	-- the kart (LobbySpawnService keeps the lobby character alive and never reloads it), so a merely
	-- stopped track stays a live child of it -- they stacked up one full set per kart attach for the
	-- session. Deliberately NOT a Trove: it cleans with Destroy alone, and a track destroyed while
	-- playing leaves its pose applied to the joints AND drops out of GetPlayingAnimationTracks, so
	-- nothing downstream can undo it. Stop first, then destroy.
	local ownedTracks: { AnimationTrack } = {}
	local ownedAnims: { Animation } = {}
	-- The Root joint (HumanoidRootPart -> LowerTorso). These animations carry root motion, which
	-- would slide the welded driver around the seat; we pin this joint to its rest pose every frame
	-- so only the limbs/torso animate. Typed loose because it is a Motor6D on legacy rigs and an
	-- AnimationConstraint on constraint-driven avatars -- see findRootJoint.
	local rootMotor: any = nil

	local function loadInto(animator: Animator)
		local function track(name: string, optional: boolean?): AnimationTrack?
			local anim = clip(name)
			if not anim then
				if not optional then
					warn("[DriverAnimator] pack '" .. pack.Name .. "' missing clip '" .. name .. "'")
				end
				return nil
			end
			local t = animator:LoadAnimation(anim)
			verifyClip(t, anim.AnimationId, `{pack.Name}.{name}`)
			table.insert(ownedTracks, t)
			return t
		end

		idle = track("Idle")
		moving = track("Moving")
		if idle then idle.Priority = Enum.AnimationPriority.Idle; idle.Looped = true end
		if moving then moving.Priority = Enum.AnimationPriority.Idle; moving.Looped = true end

		local ml, ll, ls = track("MovingLeft"), track("LeftLoop"), track("LeftStop")
		local mr, rl, rs = track("MovingRight"), track("RightLoop"), track("RightStop")
		local tb, bk, bs = track("ToBrake"), track("Braking", true), track("BrakingStop", true)
		if ml and ll and ls then steerL = makeTriplet(ml, ll, ls, Enum.AnimationPriority.Movement) end
		if mr and rl and rs then steerR = makeTriplet(mr, rl, rs, Enum.AnimationPriority.Movement) end
		if tb then brake = makeTriplet(tb, bk, bs, Enum.AnimationPriority.Action) end

		local dls, dll, dlp = track("DriftingLeftStart", true), track("DriftingLeftLoop", true), track("DriftingLeftStop", true)
		local drs, drl, drp = track("DriftingRightStart", true), track("DriftingRightLoop", true), track("DriftingRightStop", true)
		if dls then driftL = makeTriplet(dls, dll, dlp, DRIFT_PRIORITY) end
		if drs then driftR = makeTriplet(drs, drl, drp, DRIFT_PRIORITY) end

		-- Jump is a triplet of one: enter() holds the clip's last frame for the rest of the air time.
		local jc = track("Jumping", true)
		if jc then jump = makeTriplet(jc, nil, nil, JUMP_PRIORITY) end
		toMove = track("ToMove", true)
		if toMove then toMove.Priority = Enum.AnimationPriority.Movement; toMove.Looped = false end
		wasRolling = false

		-- Base layer always playing; blended by speed each frame.
		if idle then
			idle:Play(0)
			idle:AdjustWeight(1, 0)
			motionCheck(animator:FindFirstAncestorOfClass("Model"), idle, `{pack.Name}.Idle`)
		end
		if moving then moving:Play(0); moving:AdjustWeight(0.001, 0) end

		-- Ability arm overlays for this kart's grip style. Loaded from raw ids (not the
		-- pack) at OVERLAY_PRIORITY so they ride over the steering pose; not played until
		-- triggered via playAction.
		overlays = {}
		holdOverlays = {}
		local function loadOverlay(id: string, label: string): AnimationTrack
			local anim = Instance.new("Animation")
			anim.AnimationId = id
			local t = animator:LoadAnimation(anim)
			verifyClip(t, id, label)
			t.Priority = OVERLAY_PRIORITY
			t.Looped = false
			table.insert(ownedTracks, t)
			table.insert(ownedAnims, anim)
			return t
		end
		for action in DriverActionConfig.Actions do
			local id = DriverActionConfig.animIdFor(kartId, action)
			if id then
				overlays[action] = loadOverlay(id, `{kartId}.{action}`)
				local holdId = DriverActionConfig.holdClipIdFor(kartId, action)
				if holdId then
					holdOverlays[action] = loadOverlay(holdId, `{kartId}.{action}.Hold`)
				end
			end
		end
		loaded = true
	end

	local function unload()
		loaded = false
		if steerL then steerL.dispose() end
		if steerR then steerR.dispose() end
		if brake then brake.dispose() end
		if driftL then driftL.dispose() end
		if driftR then driftR.dispose() end
		if jump then jump.dispose() end
		for _, t in ownedTracks do
			t:Stop(0) -- must precede Destroy, or the pose sticks on the joints with no way to clear it
			t:Destroy()
		end
		for _, a in ownedAnims do
			a:Destroy()
		end
		table.clear(ownedTracks)
		table.clear(ownedAnims)
		overlays = {}
		holdOverlays = {}
		idle, moving, steerL, steerR, brake = nil, nil, nil, nil, nil
		driftL, driftR, jump, toMove = nil, nil, nil, nil

		-- Hand the Root joint back at rest. The per-frame block below pins it to the seat offset, and
		-- the character survives the kart, so leaving it pinned bends the lobby avatar.
		if rootMotor and rootMotor.Parent then
			rootMotor.Transform = CFrame.identity
		end
		rootMotor = nil
	end

	-- The Root joint, named "Root" and parented under LowerTorso. TWO rig flavours reach here and
	-- both expose `.Transform`, so the lock itself is identical once we have the joint:
	--   legacy       Motor6D             Part0 = HRP
	--   modern       AnimationConstraint Attachment0/1 parented to HRP
	-- Current Roblox avatars are the constraint kind — 0 Motor6Ds, 15 AnimationConstraints — so a
	-- Motor6D-only lookup returns nil and the root pin below SILENTLY NEVER RUNS. That is how the
	-- packs' baked root offsets have been reaching the screen (Kart5's idle sits the torso 1.28
	-- studs low; the shared throw clip doesn't, so the body jumped on every cast).
	local function findRootJoint(char: Model): any
		local hrp = char:FindFirstChild("HumanoidRootPart")
		if not hrp then
			return nil
		end
		for _, d in char:GetDescendants() do
			if d:IsA("Motor6D") and d.Name == "Root" and (d.Part0 == hrp or d.Part1 == hrp) then
				return d
			elseif d:IsA("AnimationConstraint") then
				local a0, a1 = d.Attachment0, d.Attachment1
				if (a0 and a0.Parent == hrp) or (a1 and a1.Parent == hrp) then
					return d
				end
			end
		end
		return nil
	end

	-- Resolve the local player's Animator (driver of this own-kart) and keep it
	-- bound across respawns.
	local function bindCharacter(char: Model?)
		unload()
		if not char then return end
		local hum = char:FindFirstChildOfClass("Humanoid")
		if not hum then return end
		local animator = hum:FindFirstChildOfClass("Animator")
		if not animator then
			-- Animator is created with the Humanoid; wait briefly.
			animator = hum:WaitForChild("Animator", 5) :: Animator?
		end
		if animator and alive then
			rootMotor = findRootJoint(char)
			loadInto(animator)
		end
	end

	local player = Players.LocalPlayer
	-- The driver's body is either the real character (welded in by DriverMount) or a rig this client
	-- drew itself (Kart_LocalRiders). Both are just a Model with an Animator to bindCharacter, so the
	-- only thing that changes is WHICH one and when it appears.
	local BotRider = Import("BotRiderController")
	local function driverModel(): Model?
		return BotRider.rigFor(kartModel) or player.Character
	end
	local function rebind()
		if enabled then bindCharacter(driverModel()) end
	end
	trove:Add(player.CharacterAdded:Connect(rebind))
	trove:Add(player.CharacterRemoving:Connect(function()
		-- A drawn rider outlives the character; only drop the tracks if it was the body we were on.
		if BotRider.rigFor(kartModel) then return end
		unload()
	end))
	trove:Add(BotRider.rigChanged:Connect(function(kart: Model)
		if kart == kartModel then rebind() end
	end))
	rebind()

	-- Live on/off: flip workspace.Kart_DriverAnims and tracks start/stop immediately.
	trove:Add(workspace:GetAttributeChangedSignal(ENABLE_ATTR):Connect(function()
		enabled = workspace:GetAttribute(ENABLE_ATTR) ~= false
		if enabled then
			bindCharacter(player.Character)
		else
			unload()
		end
	end))

	-- Ability arm overlay trigger (caster-only; called via DriverActionRegistry). Replays
	-- from the top so a re-cast restarts the throw. Silent no-op if this action has no clip
	-- for the kart's grip style, or the driver anims are off / not loaded. DriverActionTrack
	-- owns the freeze-until-release semantics.
	local actionCtrl: DriverActionTrack.Control? = nil
	local function onAction(action: string, phase: DriverActionRegistry.Phase)
		if not alive or not enabled or not loaded then return end
		local t = overlays[action]
		if not t then return end
		if phase == "release" then
			if actionCtrl then
				actionCtrl.release()
			end
			return
		end
		if actionCtrl then
			actionCtrl.stop(0)
		end
		-- gripStyle: each style's clip opens its hand at a different frame, so the release seek is
		-- per-style. Passing the wrong one launches the prop off the swing.
		actionCtrl = DriverActionTrack.start(t, action, OVERLAY_FADE, gripStyle, holdOverlays[action])
	end
	DriverActionRegistry.bind(onAction)

	-- Per-frame state machine.
	trove:Connect(RunService.Heartbeat, function()
		if not alive or not enabled or not loaded or not kartModel.Parent then return end
		local input = getInput()
		local speed = state.velocity
		local absSpeed = math.abs(speed)

		-- Base layer: blend Idle <-> Moving by speed.
		if idle and moving then
			local w = math.clamp(absSpeed / MOVING_FULL_SPEED, 0, 1)
			moving:AdjustWeight(math.max(w, 0.001), 0.1)
			idle:AdjustWeight(math.max(1 - w, 0.001), 0.1)
			-- Drive the loop speed a touch with travel speed so the pose feels alive.
			moving:AdjustSpeed(0.85 + 0.3 * w)
		end

		-- Brake layer (highest): held brake/space while still rolling FORWARD. S both brakes and
		-- reverses, so once velocity goes negative the driver is driving, not braking -- gating on
		-- absSpeed there pinned the brake pose on for the whole reverse and ate the steer layer.
		local braking = input ~= nil
			and (input.brake or input.slow)
			and speed > BRAKE_MIN_SPEED
		if brake then
			if braking then brake.enter() else brake.exit() end
		end

		-- Drift layer: a pack without drift clips just falls through to the steer layer, which is
		-- what every kart but the skateboard does.
		local drifting = (not braking) and state.drift and state.driftDir ~= 0 and absSpeed > BRAKE_MIN_SPEED
		if driftL and driftR then
			if drifting and state.driftDir < 0 then
				driftR.exit(); driftL.enter()
			elseif drifting and state.driftDir > 0 then
				driftL.exit(); driftR.enter()
			else
				driftL.exit(); driftR.exit()
			end
		else
			drifting = false
		end

		-- Air layer: held from takeoff to touchdown, so a ramp and an ability launch both read.
		if jump then
			if state.onGround then jump.exit() else jump.enter() end
		end

		-- Pull-away one-shot, fired on crossing out of a standstill under power.
		local rolling = absSpeed > PULL_AWAY_SPEED
		if toMove and rolling and not wasRolling and not braking then
			toMove:Play(FADE)
		end
		wasRolling = rolling

		-- Steer layer: suppressed while braking or drifting so those poses read cleanly.
		local steer = state.steerSmoothed
		local wantL = (not braking) and (not drifting) and steer < -STEER_DEADZONE
		local wantR = (not braking) and (not drifting) and steer > STEER_DEADZONE
		if steerL and steerR then
			if wantL then
				steerR.exit(); steerL.enter()
			elseif wantR then
				steerL.exit(); steerR.enter()
			else
				steerL.exit(); steerR.exit()
			end
		end
	end)

	-- Root-motion lock + seat fix. The Animator writes joint Transforms during the
	-- animation phase (after Stepped/Heartbeat); a late RenderStepped wins, so here
	-- we overwrite the Root joint (HRP->LowerTorso). Setting it to a fixed offset
	-- both KILLS the baked root motion (no drift) AND seats the body where we want
	-- via SEAT_FIX — i.e. it counters whatever the clip does to the torso/root and
	-- holds it at one spot. The offset is read live from "Kart_DriverSeatFix" so it
	-- can be dialed in-Studio without a re-sync.
	-- Seat-weld scale correction. This kart seats the driver with a CUSTOM "KartSeatWeld"
	-- (Seat -> HRP) under the kart's Seat, not a Roblox SeatPart. ScaleTo on the kart can't
	-- rescale that weld (its HRP end lives in the character model), so a shrunk/grown driver
	-- (Mini/Giant) keeps the full-size offset above the seat and floats up (or sinks). The
	-- seating code always authors the same C0, so we capture it once per weld INSTANCE
	-- (drift-free across shrink/restore cycles) and scale the offset by the live driver
	-- scale -- turning the kart+driver into one uniform scale.
	local KART_SEAT_WELD = "KartSeatWeld"
	local kartSeat = kartModel:FindFirstChildOfClass("Seat")
	local trackedSeatWeld: Weld? = nil
	local seatWeldBaseC0: CFrame? = nil
	-- Our own copy of the two-pose blend; RemoteKartView keeps its own for every other kart, since the
	-- two run on different machines and neither can see the other's.
	local pushT = 1
	trove:Add(RunService.RenderStepped:Connect(function(dt)
		if not alive or not enabled or not loaded then return end
		local char = player.Character
		local charScale = if char then char:GetScale() else 1

		-- The pack's SeatFix/SeatRot is NOT applied here: DriverMount bakes it into the weld C0 on
		-- the server so every client sees the same rider. A client-side write moves the driver on
		-- one screen only, which left everyone else watching a skater stood in the ground. What is
		-- left here is the one thing that is genuinely per-frame and per-client: the driver scale
		-- correction.
		if not kartSeat then kartSeat = kartModel:FindFirstChildOfClass("Seat") end
		local seat = kartSeat
		local weld = seat and seat:FindFirstChild(KART_SEAT_WELD)
		if seat and weld and weld:IsA("Weld") then
			if weld ~= trackedSeatWeld then
				trackedSeatWeld = weld
				seatWeldBaseC0 = weld.C0 -- authored offset + seat fix, captured once at full scale
			end
			local base = seatWeldBaseC0 :: CFrame
			local seated = CFrame.new(base.Position * charScale) * base.Rotation
			-- A kart with two rider poses (the Shopping Cart pushes when stopped, rides when moving)
			-- slides between them here. Scaled like the base offset above, so a Mini/Giant driver
			-- still lands in the cart. Identity on every other kart.
			pushT = DriverSeat.easePush(pushT, state.velocity, dt)
			local push = DriverSeat.pushDelta(kartModel, pushT)
			push = CFrame.new(push.Position * charScale) * push.Rotation
			-- Turret karts turn the rider with the gun; riderC0 is a no-op on every other kart. This
			-- must stay the ONLY writer of this weld's C0 on our own kart, or the base capture above
			-- picks up an already-rotated offset and the driver winds up.
			weld.C0 = TurretAnimator.riderC0(kartModel, seat, seated) * push
		end

		-- A legacy Motor6D rig still gets its root pinned, but to identity now that the offset lives
		-- on the weld: the job left here is killing the clips' baked root motion, which would
		-- otherwise slide the driver around the seat.
		local m = rootMotor
		if m and m.Parent and m:IsA("Motor6D") then
			m.Transform = CFrame.identity
		end
	end))

	return {
		detach = function()
			if not alive then return end
			alive = false
			DriverActionRegistry.unbind(onAction)
			if actionCtrl then
				actionCtrl.stop(0)
			end
			unload()
			trove:Clean()
		end,
	}
end

return DriverAnimator
