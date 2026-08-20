--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartDriverMount
--[[
	Puts a player character into the kart seat via a manual Weld (Part0 =
	anchored seat, Part1 = unanchored HRP) so the constraint solver pins the
	rider on server and every client with no per-frame HRP.CFrame writes.

	GOTCHA: set Humanoid.Sit = true (plays the sit anim) but NOT PlatformStand
	— PlatformStand suppresses the sit pose. The weld + WalkSpeed/JumpPower = 0
	hold the character even if the engine clears Sit.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterPlayer = game:GetService("StarterPlayer")

local DriverSeat = require(ReplicatedStorage.Scripts.Kart.Util.DriverSeat)

local KartDriverMount = {}

local SEAT_OFFSET = Vector3.new(0, 1.5, 0)
local SEAT_WELD_NAME = "KartSeatWeld"

-- The rider's real (walking) locomotion, stashed on the Humanoid while mounted so unmount restores the
-- authored lobby values (StarterPlayer.CharacterWalkSpeed = 35 here) instead of a hardcoded 16.
local SAVED_WALKSPEED_ATTR = DriverSeat.SAVED_WALKSPEED_ATTR
local SAVED_JUMPPOWER_ATTR = DriverSeat.SAVED_JUMPPOWER_ATTR

-- A MOUNTED RIDER IS NOT WHERE YOU SEE IT. The server stopped writing Body.CFrame per tick
-- (Net/Inbound: the Body is anchored, so writing it auto-replicated to everyone for nothing), and the
-- rider is welded to that Body -- so server-side the whole assembly stands on its start pad for the
-- entire race, while every client draws it moving by writing Body.CFrame locally. A parked body that
-- still collides and still answers raycasts is the "ghost player" you walk into on the grid.
--
-- The fix is a GROUP swap, not a flag: CanCollide cannot be held false on a limb the Humanoid owns.
-- KartCollisionGroups owns both halves (see setRiderMounted) so there is one place that decides what
-- group a body is in, and one attribute saying which.
local CollisionGroups = require(script.Parent.Parent.Physics.Groups)

local function findHRP(character: Model): BasePart?
	local hrp = character:FindFirstChild("HumanoidRootPart")
	if hrp and hrp:IsA("BasePart") then return hrp end
	return nil
end

local function findHumanoid(character: Model): Humanoid?
	return character:FindFirstChildOfClass("Humanoid")
end

-- The seat weld is parented to the SEAT (see mount) but its Part1 is the HRP.
-- GetJoints() finds joints by what they CONNECT, not where they're parented, so
-- this locates the weld whether the kart is alive or only hidden (deleteCar).
local function findSeatWeld(seatPart: BasePart?, hrp: BasePart?): Weld?
	if hrp then
		for _, j in hrp:GetJoints() do
			if j:IsA("Weld") and j.Name == SEAT_WELD_NAME then return j end
		end
	end
	if seatPart then
		local w = seatPart:FindFirstChild(SEAT_WELD_NAME)
		if w and w:IsA("Weld") then return w end
	end
	return nil
end

function KartDriverMount.unmount(character: Model)
	local hrp = findHRP(character)
	-- A character can only ever hold one seat weld, but loop so a stale duplicate
	-- (e.g. two mounts that raced) never leaves the rider pinned to a dead seat.
	while true do
		local oldWeld = findSeatWeld(nil, hrp)
		if not oldWeld then break end
		oldWeld:Destroy()
	end
	if hrp then
		hrp.Anchored = false
		local legacy = hrp:FindFirstChild("KartWeld")
		if legacy then legacy:Destroy() end
	end
	CollisionGroups.setRiderMounted(character, false)
	local hum = findHumanoid(character)
	if hum then
		hum.PlatformStand = false
		hum.Sit = false
		-- Restore only what a mount actually stashed. A defensive unmount (a despawn for a player who
		-- never had a kart) must leave the humanoid untouched: this place ships CharacterWalkSpeed 35
		-- and jumps by height, so writing 16/50 here made the lobby avatar crawl and hop.
		local savedWalk = hum:GetAttribute(SAVED_WALKSPEED_ATTR)
		local savedJump = hum:GetAttribute(SAVED_JUMPPOWER_ATTR)
		if typeof(savedWalk) == "number" then
			hum.WalkSpeed = savedWalk
			hum:SetAttribute(SAVED_WALKSPEED_ATTR, nil)
		end
		if typeof(savedJump) == "number" then
			hum.JumpPower = savedJump
			hum:SetAttribute(SAVED_JUMPPOWER_ATTR, nil)
		end
	end
end

-- The kart's SeatAnchor is the sit pose (seatPart's own CFrame is the fallback); SEAT_OFFSET lifts
-- the rider on top of it. The weld still hangs off seatPart — a Weld needs a BasePart — so the
-- anchor is folded into C0 rather than replacing Part0.
function KartDriverMount.mount(seatPart: BasePart, character: Model): boolean
	local hum = findHumanoid(character)
	local hrp = findHRP(character)
	if not hum or not hrp then return false end

	-- Capture the real locomotion BEFORE the internal unmount zeroes/restores it. If already mounted, the
	-- true values are in the saved attributes (current WalkSpeed/JumpPower are the zeroed ones); else read
	-- them straight off the humanoid.
	local savedWalk = hum:GetAttribute(SAVED_WALKSPEED_ATTR)
	local savedJump = hum:GetAttribute(SAVED_JUMPPOWER_ATTR)
	local origWalk = if typeof(savedWalk) == "number" then savedWalk else hum.WalkSpeed
	local origJump = if typeof(savedJump) == "number" then savedJump else hum.JumpPower
	-- Never stash a zero as the rider's real locomotion. Something else may have frozen this humanoid
	-- before we got here (the garage's character pin is the one that did), and taking its zero as the
	-- original means the unmount hands the player back a character that cannot walk -- with nothing left
	-- on the humanoid to recover the true value from. A rider is zeroed while mounted either way, so
	-- there is no legitimate 0 to preserve here.
	if origWalk <= 0 then
		origWalk = StarterPlayer.CharacterWalkSpeed
	end
	if origJump <= 0 then
		origJump = StarterPlayer.CharacterJumpPower
	end

	KartDriverMount.unmount(character)

	hum:SetAttribute(SAVED_WALKSPEED_ATTR, origWalk)
	hum:SetAttribute(SAVED_JUMPPOWER_ATTR, origJump)

	hum.PlatformStand = false
	hum.JumpPower = 0
	hum.WalkSpeed = 0
	hum.Sit = true

	local kart = seatPart:FindFirstAncestorOfClass("Model")
	local pose = (kart and DriverSeat.cframe(kart)) or seatPart.CFrame
	-- Seat-LOCAL, matching the weld below. The snap used to add SEAT_OFFSET in world space while the
	-- weld applied it seat-local, so on a pitched seat the two disagreed for a frame.
	-- The pack's SeatFix/SeatRot is folded in HERE, on the server, so it replicates. Applying it
	-- client-side (which DriverAnimator used to) only moves the rider on the driver's own screen.
	local sit = pose * CFrame.new(SEAT_OFFSET) * DriverSeat.packOffset(kart)

	hrp.Anchored = false
	-- Snap HRP to the seat once so the weld forms at the right offset without a
	-- one-frame yank.
	hrp.CFrame = sit

	local weld = Instance.new("Weld")
	weld.Name = SEAT_WELD_NAME
	weld.Part0 = seatPart
	weld.Part1 = hrp
	weld.C0 = seatPart.CFrame:Inverse() * sit
	weld.C1 = CFrame.new()
	weld.Parent = seatPart

	-- After the internal unmount above (which restores), never before it.
	CollisionGroups.setRiderMounted(character, true)

	return true
end

-- "Still seated?" predicate. A dead humanoid or missing weld fails.
function KartDriverMount.isMounted(character: Model): boolean
	local hum = findHumanoid(character)
	if not hum or hum.Health <= 0 then return false end
	local hrp = findHRP(character)
	if not hrp then return false end
	local weld = findSeatWeld(nil, hrp)
	-- Weld is the real "in the kart" signal; the engine may transiently clear
	-- Sit without the player having left.
	return weld ~= nil
end

return KartDriverMount
