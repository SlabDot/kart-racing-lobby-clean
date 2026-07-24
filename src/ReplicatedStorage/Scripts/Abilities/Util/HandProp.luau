--!strict
--@title: Abilities.Util.HandProp
--@description: Held-prop windup: parks a prop in a character's throwing hand, then releases.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Karts = require(script.Parent:WaitForChild("Karts"))
local DriverActionConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("DriverActionConfig"))
local DriverActionRegistry = require(script.Parent.Parent.Parent:WaitForChild("DriverActionRegistry"))

export type Hand = "Left" | "Right"

local HandProp = {}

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
	local get = gripGetter(character, side or "Left", nil)
	return if get then get() else nil
end

-- Anchored per-frame follow instead of a weld: works on replicated racer characters and the
-- anchored garage rig alike, with no physics ownership involved. Returns a release fn (idempotent);
-- auto-releases after `duration`. `whichHand` defaults to LEFT — the in-race throw overlay uses the
-- free (left) arm while the right stays on the wheel; the garage rig's clip reads on the other arm,
-- so previews pass "Right".
function HandProp.hold(character: Model, prop: PVInstance, duration: number, offset: CFrame?, whichHand: Hand?): () -> ()
	local grip, hand = gripGetter(character, whichHand or "Left", offset)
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
	task.delay(duration, release)
	return release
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
		HandProp.hold(rider, prop, launchAt)
	else
		prop:Destroy()
	end
	return launchAt
end

return HandProp
