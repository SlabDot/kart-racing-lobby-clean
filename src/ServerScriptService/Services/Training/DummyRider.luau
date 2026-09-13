--!strict
--@title: DummyRider
--[[@description:
	Stamps a bot kart with everything a client needs to seat the rider itself (BotRider tag +
	Rider* attributes). No rig instance exists on the server: a replicated rider was most of a
	foreign match's traffic on a shared arena, and to an unpinned client PersistentPerPlayer can
	only guarantee delivery, never deny it. Controllers/Match/BotRiderController draws the body.

	Pure helper: no Init/Start, required by BotDriver + TrainingDummyService. ]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local DummyRider = {}

-- On the KART. The rig-side tags (TrainingDummyRider et al) are the client's to apply to its clone.
DummyRider.TAG = "BotRider"

export type Look = { skinTone: Color3?, shirt: string?, pants: string? }

local AVATAR_FOLDER = "BotRigs"

-- The folder IS the cache: a body is published once per ACCOUNT and reused for every kart that
-- identity drives. Keyed by userId and not by the rig Model, which is what this used to do --
-- BotIdentity builds a single-use rig per take, so a Model key matched nothing: every bot spawn
-- cloned another body into ReplicatedStorage, and the table pinned every rig it had seen against
-- the Destroy that was supposed to free it.
local published = 0

local function avatarFolder(): Folder
	local f = ReplicatedStorage:FindFirstChild(AVATAR_FOLDER)
	if not f then
		f = Instance.new("Folder")
		f.Name = AVATAR_FOLDER
		f.Parent = ReplicatedStorage
	end
	return f :: Folder
end

-- What makeInert used to do to the seated rig, done ONCE on the published template so every clone
-- inherits it. The Humanoid STAYS: classic Shirt/Pants only render with one present (engine rule),
-- so it is neutered rather than swapped for an AnimationController -- no state machine, no engine
-- name, no collisions.
local function neuter(rig: Model)
	for _, d in rig:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = false
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			d.Massless = true
		elseif d:IsA("LuaSourceContainer") then
			d:Destroy() -- Animate would put the default idle up against the kart's
		elseif d:IsA("IKControl") then
			d:Destroy()
		end
	end
	local hum = rig:FindFirstChildOfClass("Humanoid")
	if hum then
		hum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
		hum.AutoRotate = false
		pcall(function()
			hum.EvaluateStateMachine = false
		end)
	end
end

local function avatarName(userId: number): string
	return `Avatar{userId}`
end

local function publish(prebuilt: Model, userId: number?): string
	local folder = avatarFolder()
	local name
	if userId and userId > 0 then
		name = avatarName(userId)
		if folder:FindFirstChild(name) then
			return name
		end
	else
		-- No account behind this rig, so nothing stable to key on. Distinct prefix so a counter can
		-- never collide with a userId above.
		published += 1
		name = `Rig{published}`
	end
	local copy = prebuilt:Clone()
	copy.Name = name
	neuter(copy)
	copy.Parent = folder
	return name
end

-- Publish an account's body without seating anything, so a caller that knows the account long before
-- the kart exists (a human driver, warmed at join) can pay the build cost off the spawn path.
function DummyRider.publishAvatar(prebuilt: Model, userId: number): string
	return publish(prebuilt, userId)
end

function DummyRider.isPublished(userId: number?): boolean
	if not (userId and userId > 0) then
		return false
	end
	return avatarFolder():FindFirstChild(avatarName(userId)) ~= nil
end

function DummyRider.avatarName(userId: number): string
	return avatarName(userId)
end

-- One shared body a human wears while their own avatar is still building (PlayerRider swaps it out).
DummyRider.STAND_IN = "StandIn"

function DummyRider.publishStandIn(prebuilt: Model): string
	local folder = avatarFolder()
	if not folder:FindFirstChild(DummyRider.STAND_IN) then
		local copy = prebuilt:Clone()
		copy.Name = DummyRider.STAND_IN
		neuter(copy)
		copy.Parent = folder
	end
	return DummyRider.STAND_IN
end

function DummyRider.hasStandIn(): boolean
	return avatarFolder():FindFirstChild(DummyRider.STAND_IN) ~= nil
end

function DummyRider.seatAvatar(kart: Model, avatar: string)
	kart:SetAttribute("RiderAvatar", avatar)
	CollectionService:AddTag(kart, DummyRider.TAG)
end

-- Drop an account's published body. Called when BotIdentity hands the account back: `used` frees the
-- userId at the same moment, so no other live bot can be wearing this face.
function DummyRider.unpublish(userId: number?)
	if not (userId and userId > 0) then
		return
	end
	local existing = avatarFolder():FindFirstChild(avatarName(userId))
	if existing then
		existing:Destroy()
	end
end

-- `prebuilt` is a ready rig assembled off-thread by BotIdentity -- a race bot's real avatar.
-- Published, never taken: the template stays clean for whatever else the caller does with it.
function DummyRider.seat(kart: Model, kartId: string, rigName: string?, look: Look?, prebuilt: Model?, avatarUserId: number?)
	if prebuilt then
		kart:SetAttribute("RiderAvatar", publish(prebuilt, avatarUserId))
	elseif DummyRider.isPublished(avatarUserId) then
		-- Already in the folder, which IS the cache: a second kart for the same identity, or a human
		-- driver whose avatar was warmed at join. Costs a name, not a build.
		kart:SetAttribute("RiderAvatar", avatarName(avatarUserId :: number))
	else
		kart:SetAttribute("RiderRig", rigName or "")
	end
	if look then
		if look.skinTone then
			kart:SetAttribute("RiderSkinTone", look.skinTone)
		end
		if look.shirt then
			kart:SetAttribute("RiderShirt", look.shirt)
		end
		if look.pants then
			kart:SetAttribute("RiderPants", look.pants)
		end
	end
	-- The tag last: clients react to it, and every attribute above must already be readable then.
	CollectionService:AddTag(kart, DummyRider.TAG)
end

return DummyRider
