--!strict
--@title: KartCollisionGroups
--[[
	One place for all collision-group setup and per-part assignment used by
	the kart system. Keeps KartService focused on netcode and lifecycle.

	Exposes:
	  .Groups               -- group name constants
	  .setup()              -- register groups and configure pairwise matrix
	  .prepareKartVisualPart(part)
	  .prepareKartModelCollision(kartModel, body)
	  .applyCharacterCollisionGroup(character)
	  .bindCharacterCollision(player, character)   -- owns the DescendantAdded conn
	  .unbindCharacterCollision(player)
	  .classifyTrackPart(part, opts)               -- ramps + track auto-tagging
]]

local CollectionService = game:GetService("CollectionService")
local PhysicsService = game:GetService("PhysicsService")

local KartCollisionGroups = {}

KartCollisionGroups.Groups = table.freeze({
	Kart = "Probes",
	KartVisual = "KartGhost",
	PlayerCharacter = "PlayerCharacter",
	Track = "Track",
	PickupTrigger = "PickupTrigger",
	Ramps = "Ramps",
})

local G = KartCollisionGroups.Groups
local characterConnections: { [Player]: RBXScriptConnection } = {}

local function ensureGroup(name: string)
	if not PhysicsService:IsCollisionGroupRegistered(name) then
		PhysicsService:RegisterCollisionGroup(name)
	end
end

local function setPair(a: string, b: string, collidable: boolean)
	PhysicsService:CollisionGroupSetCollidable(a, b, collidable)
end

function KartCollisionGroups.setup()
	ensureGroup(G.KartVisual)
	ensureGroup(G.Kart)
	ensureGroup(G.PlayerCharacter)
	ensureGroup(G.Track)
	ensureGroup(G.PickupTrigger)
	ensureGroup(G.Ramps)

	setPair(G.KartVisual, G.KartVisual, false)
	setPair(G.KartVisual, G.PlayerCharacter, false)
	setPair(G.KartVisual, G.Kart, false)
	setPair(G.KartVisual, G.Track, false)
	setPair(G.KartVisual, "Default", false)

	setPair(G.PlayerCharacter, G.Kart, false)
	setPair(G.PlayerCharacter, G.Track, true)
	setPair(G.PlayerCharacter, "Default", true)

	setPair(G.Kart, G.Kart, true)
	setPair(G.Kart, G.Track, true)
	setPair(G.Kart, "Default", true)
	setPair(G.Kart, G.Ramps, true)

	setPair(G.PickupTrigger, G.KartVisual, false)
	setPair(G.PickupTrigger, G.PlayerCharacter, false)
end

function KartCollisionGroups.prepareKartVisualPart(part: BasePart)
	part.CollisionGroup = G.KartVisual
	part.CanCollide = false
	part.CanTouch = false
	part.CanQuery = false
	part.Massless = true
end

function KartCollisionGroups.prepareKartModelCollision(kartModel: Model, body: BasePart)
	for _, descendant in kartModel:GetDescendants() do
		if descendant:IsA("BasePart") then
			KartCollisionGroups.prepareKartVisualPart(descendant)
		end
	end
	body.Anchored = true
	body.Massless = false
end

function KartCollisionGroups.applyCharacterCollisionGroup(character: Model)
	for _, descendant in character:GetDescendants() do
		if descendant:IsA("BasePart") then
			descendant.CollisionGroup = G.PlayerCharacter
			descendant.CanCollide = false
		end
	end
end

function KartCollisionGroups.bindCharacterCollision(player: Player, character: Model)
	KartCollisionGroups.unbindCharacterCollision(player)
	KartCollisionGroups.applyCharacterCollisionGroup(character)
	characterConnections[player] = character.DescendantAdded:Connect(function(descendant)
		if descendant:IsA("BasePart") then
			descendant.CollisionGroup = G.PlayerCharacter
			descendant.CanCollide = false
		end
	end)
end

function KartCollisionGroups.unbindCharacterCollision(player: Player)
	local conn = characterConnections[player]
	if conn then
		conn:Disconnect()
		characterConnections[player] = nil
	end
end

export type ClassifyOptions = {
	kartsFolder: Folder,
	spawnsFolder: Folder?,
	vfxFolder: Folder?,
}

-- Classify world parts into the right collision group. Skips parts that
-- belong to karts, spawns or VFX (which have their own groups already).
function KartCollisionGroups.classifyTrackPart(part: BasePart, opts: ClassifyOptions)
	if part:IsDescendantOf(opts.kartsFolder) then return end
	if opts.spawnsFolder and part:IsDescendantOf(opts.spawnsFolder) then return end
	if opts.vfxFolder and part:IsDescendantOf(opts.vfxFolder) then return end
	if part.Name == "_overlapProbe" then return end
	if CollectionService:HasTag(part, "Ramp") then
		part.CollisionGroup = G.Ramps
	elseif part.Anchored and part.CanCollide then
		part.CollisionGroup = G.Track
	end
end

return KartCollisionGroups
