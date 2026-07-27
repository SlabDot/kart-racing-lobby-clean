--!nonstrict
--@title: GarageDriver
--[[@description:
	Sits the local player's avatar in the focused showroom kart, playing that kart's Idle clip.
	Mirrors DriverAnimator's pack resolution (`DriverAnims` attribute, else kart id, else default)
	AND its seating chain (DriverMount's mount offset + the root-motion lock), so the podium shows the
	pose you actually race in. ONE rig is built and reused across switches.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local DriverSeat = require(ReplicatedStorage.Scripts.Kart.Util.DriverSeat)

local GarageDriver = {}

local DEFAULT_PACK = "Kart4" -- same fallback DriverAnimator uses

-- The podium must reproduce the RACE sit pose exactly, so it runs the same two-step chain rather than
-- a lookalike of its own (it used to seat at a single Garage_DriverSeatFix of (0,1.6,0), which is
-- neither of these numbers — the podium showed a pose nobody ever drove in):
--   1. HRP onto the seat at DriverMount's KartSeatWeld C0.
--   2. Root joint (HRP->LowerTorso) pinned to Kart_DriverSeatFix, which both kills the clip's baked
--      root motion and seats the body. Without this the garage let the root motion play, so the
--      driver drifted around the chair.
-- Both are read live from the same workspace attributes DriverMount/DriverAnimator use, so dialing
-- one dials the podium too.
local MOUNT_OFFSET_ATTR = "Kart_DriverMountOffset"
local MOUNT_OFFSET_DEFAULT = Vector3.new(0, 1.5, 0) -- DriverMount.SEAT_OFFSET
local SEAT_FIX_ATTR = "Kart_DriverSeatFix"
local SEAT_FIX_DEFAULT = Vector3.new(0, 0.6, 0.6) -- DriverAnimator.SEAT_FIX_DEFAULT

local function vec(attr: string, fallback: Vector3): Vector3
	local v = Workspace:GetAttribute(attr)
	return if typeof(v) == "Vector3" then v else fallback
end

local function mountOffset(): Vector3
	return vec(MOUNT_OFFSET_ATTR, MOUNT_OFFSET_DEFAULT)
end

local function seatFix(): Vector3
	return vec(SEAT_FIX_ATTR, SEAT_FIX_DEFAULT)
end

-- The Root motor carries the seat fix; grabbing it once per rig keeps step() cheap.
local function rootMotor(model: Model): Motor6D?
	local hrp = model:FindFirstChild("HumanoidRootPart")
	if not hrp then
		return nil
	end
	for _, d in model:GetDescendants() do
		if d:IsA("Motor6D") and d.Part0 == hrp then
			return d
		end
	end
	return nil
end

local rig: Model? = nil
-- The SeatAnchor / Seat part itself, not a cached CFrame: the podium kart spins, so the pose has to
-- be re-read every frame.
local seatRef: Instance? = nil
local root: Motor6D? = nil
local track: AnimationTrack? = nil
local building = false
local detached = false
-- Where the driver should currently be sitting. show() writes it; the async avatar build reads it on
-- completion, so a build that started for one kart still lands on whatever is focused by the time it
-- finishes instead of being thrown away.
local pendingKart: Model? = nil
local pendingId: string? = nil

local function packFor(kart: Model, kartId: string): Folder?
	local root = ReplicatedStorage:FindFirstChild("DriverAnimations")
	if not root then
		return nil
	end
	local attr = kart:GetAttribute("DriverAnims")
	local wanted = if typeof(attr) == "string" and #attr > 0 then attr else kartId
	return (root:FindFirstChild(wanted) or root:FindFirstChild(DEFAULT_PACK)) :: Folder?
end

-- Sit pose: the kart's SeatAnchor, else its Seat part — the same resolution DriverMount uses, so the
-- podium and the race agree. DriverSeat rejects an anchor that isn't on the kart (Kart1 shipped one
-- ~800 studs away), which is why this can trust it now.
local function seatMarker(kart: Model): Instance?
	return DriverSeat.marker(kart) or kart:FindFirstChild("Body", true)
end

-- Where the idle loop had got to when it was last torn down. Module-level on purpose: detach() stops
-- the track long BEFORE the new kart exists, so a playhead read at play time would always be nil and
-- the driver would snap back to frame 0 on every model-skin swap.
local lastIdleTime = 0

local function stopTrack()
	if track then
		if track.IsPlaying and track.Length > 0 then
			lastIdleTime = track.TimePosition
		end
		track:Stop(0)
		track = nil
	end
end

-- Free-standing mannequin: nothing collides or blocks a raycast, and the state machine is off so the
-- Humanoid can't try to stand, fall or ragdoll while it's parked on a podium.
--
-- ONLY the root is anchored, and step() re-syncs it to the seat each frame. The limbs must stay
-- unanchored or their Motor6Ds can't pose them and the Idle clip does nothing. (A weld to the seat
-- would also carry the rig, but only via the physics solver — a frame behind the turntable's PivotTo,
-- which reads as the driver sliding around in the seat while the kart spins.)
local function makeInert(model: Model)
	local hrp = model:FindFirstChild("HumanoidRootPart")
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = d == hrp
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			d.Massless = true
			d.CastShadow = false
		end
	end
	local hum = model:FindFirstChildOfClass("Humanoid")
	if hum then
		hum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
		pcall(function()
			hum.EvaluateStateMachine = false
		end)
		hum.PlatformStand = true
	end
end

local function playIdle(kart: Model, kartId: string)
	-- stopTrack banks the playhead first (including the one detach() stopped a moment ago), so a
	-- model-skin swap reloads the idle and picks it up where it left off rather than restarting.
	stopTrack()
	local resumeAt = lastIdleTime
	local model = rig
	if not model then
		return
	end
	local pack = packFor(kart, kartId)
	local clip = pack and pack:FindFirstChild("Idle")
	if not (clip and clip:IsA("Animation")) then
		return
	end
	local hum = model:FindFirstChildOfClass("Humanoid")
	local animator = hum and hum:FindFirstChildOfClass("Animator")
	if not animator then
		return
	end
	local ok, t = pcall(function()
		return animator:LoadAnimation(clip)
	end)
	if not ok or not t then
		return
	end
	-- Idle priority beats the Humanoid's Core sit pose, same as DriverAnimator relies on.
	t.Priority = Enum.AnimationPriority.Idle
	t.Looped = true
	t:Play(0.1)
	if resumeAt > 0 then
		-- Only lands once the clip's length is known; TimePosition on a track that hasn't loaded yet is
		-- discarded, which is why this waits for Length rather than writing it straight after Play.
		task.spawn(function()
			if t.Length <= 0 then
				t:GetPropertyChangedSignal("Length"):Wait()
			end
			if track == t and t.Length > 0 then
				t.TimePosition = resumeAt % t.Length
			end
		end)
	end
	track = t
end

local function seat(kart: Model, kartId: string)
	local model = rig
	local hrp = model and model:FindFirstChild("HumanoidRootPart") :: BasePart?
	local sp = seatMarker(kart)
	local pose = DriverSeat.poseOf(sp)
	if not (model and hrp and sp and pose) then
		return
	end
	-- Parent ALONGSIDE the kart, not inside it: a skin swap does pad.kart:Destroy(), which would take
	-- a rig parented under the kart down with it and force a full ~1.1s avatar rebuild on every swap.
	local holder = kart.Parent
	if not holder then
		return
	end
	model.Parent = holder
	detached = false

	-- Face the same way as the seat; the Idle clip carries the rest of the pose.
	seatRef = sp
	hrp.CFrame = pose * CFrame.new(mountOffset() * model:GetScale())
	playIdle(kart, kartId)
end

-- Park the driver without destroying it: the kart it sits in is about to be destroyed (skin swap,
-- roster rebuild) and a rig pinned to a dead Seat would hang frozen in mid-air over the empty podium
-- until something re-seats it. Keeping the rig avoids the ~1.1s avatar rebuild.
function GarageDriver.detach()
	seatRef = nil
	pendingKart, pendingId = nil, nil
	stopTrack()
	if rig then
		detached = true
		rig.Parent = nil -- we still hold the reference, so seat() can drop it straight back in
	end
end

-- Re-pin the driver to its seat. Called from GarageShowroom.step AFTER positionKart, so the rig lands
-- on the kart's final pose for the frame and the spin shows no lag.
function GarageDriver.step()
	local model, sp = rig, seatRef
	if not (model and sp and sp.Parent) then
		return
	end
	local pose = DriverSeat.poseOf(sp)
	local scale = model:GetScale()
	local hrp = model:FindFirstChild("HumanoidRootPart") :: BasePart?
	if hrp and pose then
		-- Scale the offset too: ability previews (GiantMode/MiniMode) scale kart and driver together.
		hrp.CFrame = pose * CFrame.new(mountOffset() * scale)
	end
	-- Same root-motion lock the race runs. Written every frame AFTER the animator's own write, which
	-- is what makes it win — see DriverAnimator's RenderStepped for the ordering rationale.
	if not root or root.Parent ~= model then
		root = rootMotor(model)
	end
	if root then
		root.Transform = CFrame.new(seatFix() * scale)
	end
end

-- Safe to call on every focus/skin change.
function GarageDriver.show(kart: Model?, kartId: string?)
	if not (kart and kartId) then
		return
	end
	pendingKart, pendingId = kart, kartId

	-- A parentless rig is a corpse from a previous garage session (clear() destroyed it) — build fresh.
	-- A detached one is ours, parked between karts, and gets re-seated instead.
	if rig and not rig.Parent and not detached then
		rig = nil
	end
	if rig then
		seat(kart, kartId)
		return
	end
	if building then
		return -- a build is already in flight; it'll seat into pendingKart when it lands
	end
	building = true
	task.spawn(function()
		local player = Players.LocalPlayer
		local ok, model = pcall(function()
			return Players:CreateHumanoidModelFromUserId(player.UserId)
		end)
		building = false
		if not ok or not model then
			return
		end
		-- Seat into whatever is CURRENT, not the kart this build started for — the focus may have moved
		-- or the model been swapped while the avatar loaded. Only a cleared/closed garage drops it.
		local target, targetId = pendingKart, pendingId
		if not (target and targetId and target.Parent) then
			model:Destroy()
			return
		end
		model.Name = "_GarageDriver"
		makeInert(model)
		rig = model
		seat(target, targetId)
	end)
end

function GarageDriver.clear()
	pendingKart, pendingId = nil, nil
	seatRef = nil
	detached = false
	stopTrack()
	if rig then
		rig:Destroy()
		rig = nil
	end
end

return GarageDriver
