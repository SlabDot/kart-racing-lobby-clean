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

-- Published avatar templates, keyed by the assembled rig BotIdentity holds, so one identity
-- replicates once however many karts it drives across the server's lifetime. Never unpublished:
-- the set is bounded by the identity pool, and a late-joining spectator still needs the body.
local publishedName: { [Model]: string } = {}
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

local function publish(prebuilt: Model): string
	local existing = publishedName[prebuilt]
	if existing then
		return existing
	end
	published += 1
	local name = "Avatar" .. published
	local copy = prebuilt:Clone()
	copy.Name = name
	neuter(copy)
	copy.Parent = avatarFolder()
	publishedName[prebuilt] = name
	return name
end

-- `prebuilt` is a ready rig assembled off-thread by BotIdentity -- a race bot's real avatar.
-- Published, never taken: the template stays clean for whatever else the caller does with it.
function DummyRider.seat(kart: Model, kartId: string, rigName: string?, look: Look?, prebuilt: Model?)
	if prebuilt then
		kart:SetAttribute("RiderAvatar", publish(prebuilt))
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
