--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: KartDriverMount
--[[
	Encapsulates the "put a player character into the kart seat" mechanic.

	Design (under the client-authoritative, anchored-Body sync model):
	  * Seat is anchored. The server PivotTo's the whole kart model on
	    every pose update, so the anchored seat's CFrame replicates to all
	    clients each tick.
	  * We create a manual Weld with Part0 = anchored seat and
	    Part1 = (unanchored) HRP. The constraint solver pins HRP at a
	    fixed offset from the moving seat on the server *and* on every
	    client — no per-frame HRP.CFrame writes needed in OwnKartView /
	    RemoteKartView.
	  * Humanoid.Sit = true puts the humanoid in the Seated state so the
	    sit animation plays. We deliberately do *not* set PlatformStand
	    (it would suppress the sit pose). The weld holds the character
	    on the seat regardless of humanoid state, and WalkSpeed = 0 /
	    JumpPower = 0 keep input dead even if the engine clears Sit.
]]

local KartDriverMount = {}

local SEAT_OFFSET = Vector3.new(0, 1.5, 0)
local SEAT_WELD_NAME = "KartSeatWeld"

local function findHRP(character: Model): BasePart?
	local hrp = character:FindFirstChild("HumanoidRootPart")
	if hrp and hrp:IsA("BasePart") then return hrp end
	return nil
end

local function findHumanoid(character: Model): Humanoid?
	return character:FindFirstChildOfClass("Humanoid")
end

local function findSeatWeld(seatPart: BasePart?, hrp: BasePart?): Weld?
	if seatPart then
		local w = seatPart:FindFirstChild(SEAT_WELD_NAME)
		if w and w:IsA("Weld") then return w end
	end
	if hrp then
		local w = hrp:FindFirstChild(SEAT_WELD_NAME)
		if w and w:IsA("Weld") then return w end
	end
	return nil
end

function KartDriverMount.unmount(character: Model)
	local hrp = findHRP(character)
	local oldWeld = findSeatWeld(nil, hrp)
	if oldWeld then oldWeld:Destroy() end
	if hrp then
		hrp.Anchored = false
		-- Legacy weld name from the old anchored-HRP design — keep clean.
		local legacy = hrp:FindFirstChild("KartWeld")
		if legacy then legacy:Destroy() end
	end
	local hum = findHumanoid(character)
	if hum then
		hum.PlatformStand = false
		hum.Sit = false
		hum.WalkSpeed = 16
		hum.JumpPower = 50
	end
end

-- Returns true on success. seatPart must be a part inside the kart whose
-- CFrame is the desired sit pose (we add SEAT_OFFSET so the character
-- sits on top of, not inside, the seat).
function KartDriverMount.mount(seatPart: BasePart, character: Model): boolean
	local hum = findHumanoid(character)
	local hrp = findHRP(character)
	if not hum or not hrp then return false end

	KartDriverMount.unmount(character)

	hum.PlatformStand = false
	hum.JumpPower = 0
	hum.WalkSpeed = 0
	hum.Sit = true

	hrp.Anchored = false
	-- Snap HRP to the seat once so the weld is created at the right
	-- offset without a one-frame yank.
	hrp.CFrame = seatPart.CFrame + SEAT_OFFSET

	-- Rigid Weld: anchored seat (Part0) holds the (unanchored) HRP
	-- (Part1) at a fixed offset. Server-side seat CFrame changes
	-- propagate through the weld on every machine — driver, peers, and
	-- the server itself — so the rider follows the kart everywhere
	-- without per-frame HRP.CFrame syncing on the client.
	local weld = Instance.new("Weld")
	weld.Name = SEAT_WELD_NAME
	weld.Part0 = seatPart
	weld.Part1 = hrp
	weld.C0 = CFrame.new(SEAT_OFFSET)
	weld.C1 = CFrame.new()
	weld.Parent = seatPart

	return true
end

-- Quick predicate the server uses to check that the player is "still seated".
-- A dead humanoid or missing weld fails the check.
function KartDriverMount.isMounted(character: Model): boolean
	local hum = findHumanoid(character)
	if not hum or hum.Health <= 0 then return false end
	local hrp = findHRP(character)
	if not hrp then return false end
	local weld = findSeatWeld(nil, hrp)
	-- Weld is the real "is in the kart" signal; Sit may be transiently
	-- cleared by the engine without it meaning the player got out.
	return weld ~= nil
end

return KartDriverMount
