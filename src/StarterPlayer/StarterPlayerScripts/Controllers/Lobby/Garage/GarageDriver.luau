--!nonstrict
--@title: GarageDriver
--[[@description:
	Sits the local player's avatar in the focused showroom kart, playing that kart's Idle clip.
	Mirrors DriverAnimator's pack resolution (`DriverAnims` attribute, else kart id, else default),
	so a skin with its own pack gets its own sit pose. ONE rig is built and reused across switches.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local GarageDriver = {}

local DEFAULT_PACK = "Kart4" -- same fallback DriverAnimator uses

-- Where the body sits relative to the Seat part, in seat-local space (+Y up, +Z back). The Idle clip
-- supplies the POSE; this only puts the body in the chair. Tunable LIVE in Studio via the workspace
-- attribute "Garage_DriverSeatFix" (a Vector3) — mirrors DriverAnimator's Kart_DriverSeatFix so both
-- ends of the driver are dialed the same way.
local SEAT_FIX_ATTR = "Garage_DriverSeatFix"
local SEAT_FIX_DEFAULT = Vector3.new(0, 1.6, 0)

local function seatFix(): Vector3
	local v = Workspace:GetAttribute(SEAT_FIX_ATTR)
	return if typeof(v) == "Vector3" then v else SEAT_FIX_DEFAULT
end

local rig: Model? = nil
local seatRef: BasePart? = nil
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

-- Seat point. Deliberately the Seat PART, not the SeatAnchor attachment: several templates have a
-- stray SeatAnchor (Kart1's sits ~800 studs off its own kart), whereas the Seat is placed sanely on
-- every kart.
local function seatPart(kart: Model): BasePart?
	local seat = kart:FindFirstChildWhichIsA("Seat", true)
	if seat then
		return seat
	end
	return kart:FindFirstChild("Body", true) :: BasePart?
end

local function stopTrack()
	if track then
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
	stopTrack()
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
	track = t
end

local function seat(kart: Model, kartId: string)
	local model = rig
	local hrp = model and model:FindFirstChild("HumanoidRootPart") :: BasePart?
	local sp = seatPart(kart)
	if not (model and hrp and sp) then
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
	hrp.CFrame = sp.CFrame * CFrame.new(seatFix() * model:GetScale())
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
	local hrp = model:FindFirstChild("HumanoidRootPart") :: BasePart?
	if hrp then
		-- Scale the offset too: ability previews (GiantMode/MiniMode) scale kart and driver together.
		hrp.CFrame = sp.CFrame * CFrame.new(seatFix() * model:GetScale())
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
