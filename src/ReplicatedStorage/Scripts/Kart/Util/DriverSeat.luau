--!strict
--@title: DriverSeat
--[[@description:
	Where a kart seats its driver. The authored marker is a `SeatAnchor` Attachment on the Body; the
	Seat part is the fallback, and stays the physical weld target either way. Shared so the server
	mount and the garage podium resolve the same pose.
]]

local DriverSeat = {}

DriverSeat.AnchorName = "SeatAnchor"

-- The rider's real locomotion, stashed on the Humanoid by the mount so unmount can restore it. Named
-- here rather than inside the (server-only) mount because the CLIENT has to be able to ask whether the
-- mount is holding a humanoid before it freezes one of its own.
DriverSeat.SAVED_WALKSPEED_ATTR = "KartMount_WalkSpeed"
DriverSeat.SAVED_JUMPPOWER_ATTR = "KartMount_JumpPower"

-- True while the kart mount owns this humanoid's WalkSpeed/JumpPower. Anything else that freezes the
-- character must stand down for it: the live values are the mount's zeroes, so capturing them as "the
-- original" and writing them back after the rider dismounts leaves the player walking at 0 with no way
-- to get their speed back. That is the garage opened from training (M) and then left (L).
function DriverSeat.mountHolds(humanoid: Humanoid): boolean
	return typeof(humanoid:GetAttribute(DriverSeat.SAVED_WALKSPEED_ATTR)) == "number"
end

function DriverSeat.part(kart: Model): BasePart?
	return kart:FindFirstChildWhichIsA("Seat", true)
end

-- Ignored when it sits nowhere near the kart: Kart1 shipped a SeatAnchor ~800 studs away, and
-- seating a driver in the sky is worse than quietly falling back to the Seat part. Measured against
-- the Body (or the Seat), NEVER GetBoundingBox/GetPivot: a thin bot kart's probe is parked far off
-- the arena, so any whole-model measure spans the map and calls every sane anchor "off the kart".
local ANCHOR_REACH = 50
function DriverSeat.anchor(kart: Model): Attachment?
	local found = kart:FindFirstChild(DriverSeat.AnchorName, true)
	if not (found and found:IsA("Attachment")) then
		return nil
	end
	local att = found :: Attachment
	local ref: BasePart? = nil
	local body = kart:FindFirstChild("Body")
	if body and body:IsA("BasePart") then
		ref = body
	else
		ref = DriverSeat.part(kart)
	end
	if not ref then
		return att
	end
	if (att.WorldPosition - ref.Position).Magnitude > ANCHOR_REACH then
		warn(`[DriverSeat] {kart.Name} SeatAnchor is off the kart; using the Seat part`)
		return nil
	end
	return att
end

-- The instance that DEFINES the sit pose, so a caller tracking a moving kart can re-read it each
-- frame rather than caching a stale CFrame.
function DriverSeat.marker(kart: Model): Instance?
	return DriverSeat.anchor(kart) or DriverSeat.part(kart)
end

function DriverSeat.poseOf(marker: Instance?): CFrame?
	if not marker then
		return nil
	end
	if marker:IsA("Attachment") then
		return marker.WorldCFrame
	end
	if marker:IsA("BasePart") then
		return marker.CFrame
	end
	return nil
end

function DriverSeat.cframe(kart: Model): CFrame?
	return DriverSeat.poseOf(DriverSeat.marker(kart))
end

-- The driver-pose offset this kart's animation pack asks for: SeatFix studs then SeatRot degrees,
-- in seat-local space. Shared because it must be baked into the seat weld SERVER-side -- a client
-- writing weld.C0 moves the rider on that screen only, so a locally-applied offset leaves every
-- other player watching a driver stood in the ground.
-- Pack resolution mirrors DriverAnimator: the kart's DriverAnims attribute, else its KartId.
local DEFAULT_PACK = "Kart4"

local function packFor(kart: Model?): Instance?
	if not kart then
		return nil
	end
	local root = game:GetService("ReplicatedStorage"):FindFirstChild("DriverAnimations")
	if not root then
		return nil
	end
	local attr = kart:GetAttribute("DriverAnims")
	local kartId = kart:GetAttribute("KartId")
	local wanted = if typeof(attr) == "string" and #attr > 0
		then attr
		elseif typeof(kartId) == "string" then kartId
		else DEFAULT_PACK
	return root:FindFirstChild(wanted) or root:FindFirstChild(DEFAULT_PACK)
end

local function offsetOn(pack: Instance?, fixAttr: string, rotAttr: string): CFrame?
	if not pack then
		return nil
	end
	local fix = pack:GetAttribute(fixAttr)
	if typeof(fix) ~= "Vector3" then
		return nil
	end
	local out = CFrame.new(fix)
	local rot = pack:GetAttribute(rotAttr)
	if typeof(rot) == "Vector3" then
		out *= CFrame.fromEulerAnglesYXZ(math.rad(rot.X), math.rad(rot.Y), math.rad(rot.Z))
	end
	return out
end

function DriverSeat.packOffset(kart: Model?): CFrame
	return offsetOn(packFor(kart), "SeatFix", "SeatRot") or CFrame.identity
end

-- A SECOND rider pose, for a kart whose driver isn't in one place all race: the Shopping Cart's
-- stands behind it pushing while stopped and rides in it once moving. `PushFix`/`PushRot` on the pack
-- folder, same space as SeatFix/SeatRot, and absent on every other pack -- so everything below is a
-- no-op fleet-wide.
--
-- SeatFix stays the RIDING pose because that is what the server welds. Anything that never reaches
-- the per-client blend below (a tool, a screenshot, a path not yet written) then shows a driver
-- sitting in his cart, which is wrong for a moment rather than wrong-looking forever.
DriverSeat.PushFixAttr = "PushFix"
DriverSeat.PushRotAttr = "PushRot"

-- How long the driver takes to move between the two poses. Getting in or out is a quick action, so
-- this is a fixed slide toward a binary target rather than a mapping from speed -- mapped to speed it
-- stretched over the whole acceleration and read as the driver being dragged along behind.
local PUSH_SLIDE_TIME = 0.3
-- Speeds that flip the target, with a gap between them on purpose: one threshold makes a kart idling
-- at walking pace flip the driver in and out every frame.
local RIDE_ENTER_SPEED = 4
local RIDE_EXIT_SPEED = 1.5

-- Advance the blend one frame toward wherever this speed says the driver belongs. `current` is the
-- caller's own last value (1 = pushing, 0 = riding); each of the two writers keeps its own, since
-- they run on different machines and neither can see the other's.
function DriverSeat.easePush(current: number, speed: number?, dt: number): number
	local s = math.abs(if typeof(speed) == "number" then speed else 0)
	local target = if current > 0.5
		then (if s > RIDE_ENTER_SPEED then 0 else 1) -- pushing: needs real speed to climb in
		else (if s < RIDE_EXIT_SPEED then 1 else 0) -- riding: has to nearly stop to get out
	local step = dt / PUSH_SLIDE_TIME
	return if target > current then math.min(current + step, target) else math.max(current - step, target)
end

-- How the seat weld's C0 has to bend for a driver `t` of the way into the push pose (0 = riding, the
-- pose the server welded). RIGHT-multiplied by the caller, so it composes after any other per-client
-- transform of the same weld -- TurretAnimator.riderC0 is the other one.
--
-- Per-client on purpose, and it has to be: the server owns one C0 and cannot hold two poses, while
-- both places that already pose a rider (DriverAnimator for your own kart, RemoteKartView's pin for
-- everyone else's) run on every machine. Same reasoning as the Tank's turret.
function DriverSeat.pushDelta(kart: Model?, t: number): CFrame
	if t <= 1e-3 then
		return CFrame.identity
	end
	local pack = packFor(kart)
	local push = offsetOn(pack, DriverSeat.PushFixAttr, DriverSeat.PushRotAttr)
	if not push then
		return CFrame.identity
	end
	local ride = offsetOn(pack, "SeatFix", "SeatRot") or CFrame.identity
	return CFrame.identity:Lerp(ride:Inverse() * push, math.clamp(t, 0, 1))
end

-- True for a kart that declares the second pose at all, so a caller can skip the work entirely.
function DriverSeat.hasPushPose(kart: Model?): boolean
	return offsetOn(packFor(kart), DriverSeat.PushFixAttr, DriverSeat.PushRotAttr) ~= nil
end

return DriverSeat
