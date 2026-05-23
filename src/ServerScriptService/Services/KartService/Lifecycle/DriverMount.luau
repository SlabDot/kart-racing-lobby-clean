--!strict
--@title: KartDriverMount
--[[
	Encapsulates the "put a player character into the kart seat" mechanic.

	Design notes (why this is the way it is):
	  * We do NOT set Humanoid.Sit = true. Sit creates Roblox's automatic
	    SeatWeld which pulls HRP through the constraint solver every frame,
	    which on a spectator's client races our snapshot-driven PivotTo and
	    produces visible jitter.
	  * We DO set Humanoid.PlatformStand = true to suppress the humanoid
	    state machine (walking, jumping, ragdoll).
	  * We anchor HRP. Anchored parts:
	      - skip physics simulation entirely,
	      - have no network ownership, so no client-side dead-reckoning,
	      - only replicate CFrame when the server actually changes it.
	    Since the server never touches HRP.CFrame after mount, no further
	    replication packets go out for it. Each client drives HRP.CFrame
	    locally from the snapshot-interpolated seat pose.
]]

local KartDriverMount = {}

local SEAT_OFFSET = Vector3.new(0, 1.5, 0)

local function findHRP(character: Model): BasePart?
	local hrp = character:FindFirstChild("HumanoidRootPart")
	if hrp and hrp:IsA("BasePart") then return hrp end
	return nil
end

local function findHumanoid(character: Model): Humanoid?
	return character:FindFirstChildOfClass("Humanoid")
end

function KartDriverMount.unmount(character: Model)
	local hrp = findHRP(character)
	if hrp then
		hrp.Anchored = false
		local oldWeld = hrp:FindFirstChild("KartWeld")
		if oldWeld then oldWeld:Destroy() end
	end
	local hum = findHumanoid(character)
	if hum then
		hum.PlatformStand = false
		hum.Sit = false
	end
end

-- Returns true on success. seatPart must be a part inside the kart whose
-- CFrame is the desired sit pose (we add a small Y offset).
function KartDriverMount.mount(seatPart: BasePart, character: Model): boolean
	local hum = findHumanoid(character)
	local hrp = findHRP(character)
	if not hum or not hrp then return false end

	KartDriverMount.unmount(character)

	hum.PlatformStand = true
	hum.JumpPower = 0

	hrp.Anchored = true
	hrp.CFrame = seatPart.CFrame + SEAT_OFFSET

	return true
end

-- Quick predicate the server uses to check that the player is "still seated".
-- A dead humanoid or unmounted HRP fails the check.
function KartDriverMount.isMounted(character: Model): boolean
	local hum = findHumanoid(character)
	if not hum or hum.Health <= 0 then return false end
	local hrp = findHRP(character)
	if not hrp then return false end
	return hrp.Anchored and hum.PlatformStand
end

return KartDriverMount
