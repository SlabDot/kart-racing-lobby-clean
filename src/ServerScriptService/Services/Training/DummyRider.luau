--!strict
--@title: DummyRider
--[[@description:
	Stamps a bot kart with everything a client needs to seat the rider itself (BotRider tag +
	Rider* attributes). No rig instance exists on the server: a replicated rider was most of a
	foreign match's traffic on a shared arena, and to an unpinned client PersistentPerPlayer can
	only guarantee delivery, never deny it. Controllers/Match/BotRiderController draws the body.
	Published bodies live in ServerStorage; each player is sent, into their own PlayerGui, only the
	bodies of karts on the layer they perceive plus their own (the garage mannequin).

	Pure helper: no Init/Start, required by BotDriver + TrainingDummyService. ]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")

local KartPlacement = require(ReplicatedStorage.Scripts.Kart.Util.KartPlacement)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local DummyRider = {}

-- On the KART. The rig-side tags (TrainingDummyRider et al) are the client's to apply to its clone.
DummyRider.TAG = "BotRider"

export type Look = { skinTone: Color3?, shirt: string?, pants: string? }

local AVATAR_FOLDER = "BotRigs"

-- The folder IS the cache: a body is published once per ACCOUNT and reused for every kart that
-- identity drives. Keyed by userId, never by the rig Model: BotIdentity builds a single-use rig per take.
local published = 0

local function avatarFolder(): Folder
	local f = ServerStorage:FindFirstChild(AVATAR_FOLDER)
	if not f then
		f = Instance.new("Folder")
		f.Name = AVATAR_FOLDER
		f.Parent = ServerStorage
	end
	return f :: Folder
end

-- ReplicatedStorage sent every body to every client for the whole session, and can never stream out.
type Sent = { copy: Instance, source: Instance }
type Delivery = { box: Folder, sent: { [string]: Sent } }

local deliveries: { [Player]: Delivery } = {}
local dirty = false

local function boxFor(viewer: Player): Delivery?
	local d = deliveries[viewer]
	if d and d.box.Parent then
		return d
	end
	local gui = viewer:FindFirstChildOfClass("PlayerGui")
	if not gui then
		return nil
	end
	local box = Instance.new("Folder")
	box.Name = KartPlacement.RIDER_RIGS
	box.Parent = gui
	local fresh: Delivery = { box = box, sent = {} }
	deliveries[viewer] = fresh
	return fresh
end

local function syncViewer(viewer: Player, want: { [string]: true }, store: Folder)
	local d = boxFor(viewer)
	if not d then
		return
	end
	for name, s in d.sent do
		if not (want[name] and store:FindFirstChild(name) == s.source and s.copy.Parent == d.box) then
			s.copy:Destroy()
			d.sent[name] = nil
		end
	end
	for name in want do
		local source = if d.sent[name] then nil else store:FindFirstChild(name)
		if source then
			local copy = source:Clone()
			copy.Parent = d.box
			d.sent[name] = { copy = copy, source = source }
		end
	end
end

local function resync()
	dirty = false
	local store = avatarFolder()
	local byLayer: { [string]: { [string]: true } } = {}
	for _, kart in CollectionService:GetTagged(DummyRider.TAG) do
		local name = kart:GetAttribute(KartPlacement.RIDER_ATTR)
		if typeof(name) == "string" and name ~= "" then
			local layer = MatchLayer.kartLayer(kart)
			local set = byLayer[layer] or {}
			byLayer[layer] = set
			set[name] = true
		end
	end
	for _, viewer in Players:GetPlayers() do
		local want = table.clone(byLayer[MatchLayer.perceivedLayer(viewer)] or {})
		if viewer.UserId > 0 then
			want[`Avatar{viewer.UserId}`] = true
		end
		syncViewer(viewer, want, store)
	end
end

-- Collapsed to one pass per frame: a grid spawning stamps a dozen karts in the same step.
local function markDirty()
	if not dirty then
		dirty = true
		task.defer(resync)
	end
end

local kartConns: { [Instance]: { RBXScriptConnection } } = {}

local function watchKart(kart: Instance)
	if kartConns[kart] then
		return
	end
	kartConns[kart] = {
		kart:GetAttributeChangedSignal(KartPlacement.RIDER_ATTR):Connect(markDirty),
		kart:GetAttributeChangedSignal(MatchLayer.KART_ATTR):Connect(markDirty),
	}
	markDirty()
end

local function unwatchKart(kart: Instance)
	local conns = kartConns[kart]
	if conns then
		for _, c in conns do
			c:Disconnect()
		end
	end
	kartConns[kart] = nil
	markDirty()
end

local function watchViewer(player: Player)
	PlayerConns.track(player, player:GetAttributeChangedSignal(MatchLayer.KART_ATTR):Connect(markDirty))
	PlayerConns.track(player, player:GetAttributeChangedSignal(MatchLayer.VIEW_ATTR):Connect(markDirty))
	-- PlayerGui can land after PlayerAdded, and a respawn may clear the box; resync rebuilds it.
	PlayerConns.track(player, player.ChildAdded:Connect(markDirty))
	PlayerConns.track(player, player.CharacterAdded:Connect(markDirty))
	markDirty()
end

CollectionService:GetInstanceAddedSignal(DummyRider.TAG):Connect(watchKart)
CollectionService:GetInstanceRemovedSignal(DummyRider.TAG):Connect(unwatchKart)
for _, kart in CollectionService:GetTagged(DummyRider.TAG) do
	watchKart(kart)
end
Players.PlayerAdded:Connect(watchViewer)
Players.PlayerRemoving:Connect(function(player)
	deliveries[player] = nil
end)
for _, player in Players:GetPlayers() do
	watchViewer(player)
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
	markDirty()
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
		markDirty()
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
