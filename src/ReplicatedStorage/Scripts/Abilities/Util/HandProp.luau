--!strict
--@title: Abilities.Util.HandProp
--@description: Held-prop windup: parks a prop in a character's throwing hand, then releases.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Karts = require(script.Parent:WaitForChild("Karts"))
local AbilitySweep = require(script.Parent:WaitForChild("AbilitySweep"))
local DriverActionConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("DriverActionConfig"))
local DriverActionRegistry = require(script.Parent.Parent.Parent:WaitForChild("DriverActionRegistry"))

export type Hand = "Left" | "Right"

local HandProp = {}

-- Fallback only, for a context with no kart to resolve. The arm belongs to the CLIP, and the clips
-- do not agree: Truck (Kart4 + any skin on it) throws LEFT-handed, ATV and SteeringWheel throw
-- right. Always prefer handFor(kart) — a context that picks its own hand is how the prop and the
-- swing ended up on opposite arms.
HandProp.THROW_HAND = "Right" :: Hand

-- The hand that throws on this kart, so the prop is held in the one the clip actually swings.
-- Takes the MODEL (its name may be a skin id, which gripStyleFor resolves back to the base kart).
function HandProp.handFor(kart: Instance?): Hand
	if not kart then
		return HandProp.THROW_HAND
	end
	return DriverActionConfig.throwHandFor(kart.Name) :: Hand
end

-- Grip resolver, computed once: the Grip attachment (the avatar's held-item point at the END of
-- the arm) when present, else the part's finger end — never the part centre.
local function gripGetter(character: Model, side: Hand, offset: CFrame?): ((() -> CFrame)?, BasePart?)
	local hand = character:FindFirstChild(side .. "Hand") or character:FindFirstChild(side .. " Arm")
	if not (hand and hand:IsA("BasePart")) then
		return nil, nil
	end
	local att = hand:FindFirstChild(side .. "GripAttachment")
	if att and att:IsA("Attachment") then
		return function()
			return if offset then att.WorldCFrame * offset else att.WorldCFrame
		end, hand
	end
	local fixed = (if hand.Name == (side .. " Arm") then CFrame.new(0, -1, 0) else CFrame.new(0, -0.4, 0))
		* (offset or CFrame.identity)
	return function()
		return hand.CFrame * fixed
	end, hand
end

-- One-shot world grip pose (toss origins etc.).
function HandProp.gripCFrame(character: Model, side: Hand?): CFrame?
	local get = gripGetter(character, side or HandProp.THROW_HAND, nil)
	return if get then get() else nil
end

-- Anchored per-frame follow instead of a weld: works on replicated racer characters and the
-- anchored garage rig alike, with no physics ownership involved. Returns a release fn (idempotent);
-- auto-releases after `duration`. `whichHand` defaults to THROW_HAND, which every caller should be
-- using — a context that picks its own hand is how the prop and the swing ended up on opposite arms.
--
-- A nil `duration` holds until the prop is destroyed, for a garage showpiece whose lifetime is owned
-- by AbilityPreviews.clearShowpiece rather than a timer. The follow loop already releases on a
-- destroyed prop, so this only skips arming the timer.
function HandProp.hold(character: Model, prop: PVInstance, duration: number?, offset: CFrame?, whichHand: Hand?): () -> ()
	local grip, hand = gripGetter(character, whichHand or HandProp.THROW_HAND, offset)
	if not (grip and hand) then
		prop:Destroy()
		return function() end
	end

	local function makeInert(p: Instance)
		if p:IsA("BasePart") then
			p.Anchored = true
			p.CanCollide = false
			p.CanQuery = false
			p.CanTouch = false
		end
	end
	makeInert(prop)
	for _, d in prop:GetDescendants() do
		makeInert(d)
	end

	prop:PivotTo(grip())
	AbilitySweep.mark(prop)
	prop.Parent = character

	local conn: RBXScriptConnection
	local released = false
	local function release()
		if released then
			return
		end
		released = true
		conn:Disconnect()
		if prop.Parent then
			prop:Destroy()
		end
	end
	conn = RunService.RenderStepped:Connect(function()
		if not (hand.Parent and prop.Parent) then
			release()
			return
		end
		prop:PivotTo(grip())
	end)
	if duration then
		task.delay(duration, release)
	end
	return release
end

-- The garage counterpart to `windup`, shared by every hold-then-throw ability's ShowPiece: park
-- `prop` in the podium rig's hand with the arm overlay held at its "prop up" pose, so selecting the
-- ability shows what you get without playing the throw. Returns the prop, which is what
-- ShowPiece.build must hand back — AbilityPreviews.clearShowpiece then owns its lifetime, and the
-- watcher stops the overlay when that destroys it. Nil if the rig has no grip to hold it.
--
-- `kit` is the preview kit (driver / driverActionHold / driverActionStop); passed in rather than
-- required because PreviewKit is a client controller and abilities must not reach into those.
function HandProp.showpiece(kit: any, prop: PVInstance, action: string, kart: Model?): PVInstance?
	local rig = kit.driver()
	if not rig then
		prop:Destroy()
		return nil
	end
	HandProp.hold(rig, prop, nil, nil, HandProp.handFor(kart))
	if not prop.Parent then
		return nil -- no grip on this rig; hold() already cleaned the prop up
	end
	local token = kit.driverActionHold(action)
	if token then
		local conn: RBXScriptConnection
		conn = RunService.RenderStepped:Connect(function()
			if prop.Parent then
				return
			end
			conn:Disconnect()
			kit.driverActionStop(token)
		end)
	end
	return prop
end

-- The full in-race windup, shared by every hold-then-throw ability: caster-guarded arm overlay
-- play/release + the prop in every viewer's copy of the caster's hand, together. Returns the
-- launch delay (windup + the clip's post-release swing lag) the caller syncs its projectile/toss
-- to — the prop stays in hand until then.
function HandProp.windup(ownerId: number, action: string, prop: PVInstance, windupSeconds: number): number
	local launchAt = windupSeconds + DriverActionConfig.releaseFor(action)
	local lp = Players.LocalPlayer
	if lp and ownerId == lp.UserId then
		DriverActionRegistry.play(action)
		task.delay(windupSeconds, function()
			DriverActionRegistry.release(action)
		end)
	end
	local rider = Karts.getRiderCharacter(ownerId)
	if rider then
		HandProp.hold(rider, prop, launchAt, nil, HandProp.handFor(Karts.findByOwner(ownerId)))
	else
		prop:Destroy()
	end
	return launchAt
end

return HandProp
