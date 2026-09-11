--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartCollisionGroups
--[[
	All collision-group setup and per-part assignment for the kart system.
	MagnetActive temporarily swaps a kart's group while a magnet/pair effect is
	active so paired karts pass through each other without disturbing other
	kart/track collisions.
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
	MagnetActive = "MagnetActive",
	-- Knock-around props (balls, cones): driven by an impulse, never by the kart contact
	-- system, so they sit outside every kart-side group (see setup + setKartPassthrough).
	BounceBall = "BounceBall",
	-- Water hazard volumes: CanQuery stays true (a separate detector overlaps them), but they
	-- must be invisible to the kart sim so a kart plunges through the surface instead of driving
	-- on it. The sim's wall/ground casts run on the Kart group ("Probes"); making Water
	-- non-collidable with it means those casts skip water (raycasts honour the group).
	Water = "Water",
	-- Knock-props that belong to ONE match. Several matches share a map clone, so each gets its own
	-- copy of the authored prop set standing in the same spot; they must pass through each other or
	-- the copies blow apart on the first physics step. Same kart-passthrough deal as BounceBall,
	-- minus prop-vs-prop contact -- a group per match is impossible (the engine allows 32, matches
	-- go to 50), so two props in ONE match don't bump each other either.
	LayeredProp = "ArenaProp",
	-- Authored in Studio, hand-assigned: surfaces a Volt must never be laid on. The lobby queue
	-- areas are roofed by a full-size invisible collision slab, and a drop's ground ray landed on
	-- top of it -- 160 studs of air above the floor, which is where the bolts appeared.
	-- A marker, not a physics change: everything still collides with these exactly as before, and
	-- classifyTrackPart leaves the group alone rather than folding it into Track.
	NoVoltSpawn = "NonVolt",
	-- ...and the group the Volt ground ray itself casts on, non-collidable with the above so the ray
	-- passes through and finds the real floor underneath. Same trick as Water, one layer up.
	VoltProbe = "VoltProbe",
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

-- Exported as well as called from setup(), so VoltDropService can guarantee the pair exists before it
-- casts without depending on which service booted first. Idempotent.
function KartCollisionGroups.ensureVoltGroups()
	ensureGroup(G.NoVoltSpawn)
	ensureGroup(G.VoltProbe)
	setPair(G.VoltProbe, G.NoVoltSpawn, false)
end

function KartCollisionGroups.setup()
	KartCollisionGroups.ensureVoltGroups()
	ensureGroup(G.KartVisual)
	ensureGroup(G.Kart)
	ensureGroup(G.PlayerCharacter)
	ensureGroup(G.Track)
	ensureGroup(G.PickupTrigger)
	ensureGroup(G.Ramps)
	ensureGroup(G.MagnetActive)
	ensureGroup(G.BounceBall)
	ensureGroup(G.LayeredProp)
	ensureGroup(G.Water)

	setPair(G.KartVisual, G.KartVisual, false)
	setPair(G.KartVisual, G.PlayerCharacter, false)
	setPair(G.KartVisual, G.Kart, false)
	setPair(G.KartVisual, G.Track, false)
	setPair(G.KartVisual, "Default", false)

	setPair(G.PlayerCharacter, G.Kart, false)
	setPair(G.PlayerCharacter, G.Track, true)
	setPair(G.PlayerCharacter, "Default", true)
	-- Players walk THROUGH each other, and ONLY this pair can do it: the Humanoid owns CanCollide and
	-- re-enables it on the limbs it drives, so a crowded lobby spawn pad flings everyone standing on it.
	setPair(G.PlayerCharacter, G.PlayerCharacter, false)

	setPair(G.Kart, G.Kart, true)
	setPair(G.Kart, G.Track, true)
	setPair(G.Kart, "Default", true)
	setPair(G.Kart, G.Ramps, true)

	setPair(G.PickupTrigger, G.KartVisual, false)
	setPair(G.PickupTrigger, G.PlayerCharacter, false)

	setPair(G.MagnetActive, G.MagnetActive, false)
	setPair(G.MagnetActive, G.Kart, true)
	setPair(G.MagnetActive, G.KartVisual, false)
	setPair(G.MagnetActive, G.PlayerCharacter, false)
	setPair(G.MagnetActive, G.Track, true)
	setPair(G.MagnetActive, "Default", true)
	setPair(G.MagnetActive, G.Ramps, true)
	setPair(G.MagnetActive, G.PickupTrigger, false)

	-- Bounce balls are invisible to the kart contact system (its wall/contact queries run on
	-- the Kart group), so a kart drives straight through one instead of bumping off it. They
	-- still collide with the world (Track/Default/Ramps stay collidable) so they bounce.
	setPair(G.BounceBall, G.Kart, false)
	setPair(G.BounceBall, G.KartVisual, false)
	setPair(G.BounceBall, G.PlayerCharacter, false)
	setPair(G.BounceBall, G.MagnetActive, false)
	setPair(G.BounceBall, G.PickupTrigger, false)

	setPair(G.LayeredProp, G.Kart, false)
	setPair(G.LayeredProp, G.KartVisual, false)
	setPair(G.LayeredProp, G.PlayerCharacter, false)
	setPair(G.LayeredProp, G.MagnetActive, false)
	setPair(G.LayeredProp, G.PickupTrigger, false)
	setPair(G.LayeredProp, G.LayeredProp, false)
	setPair(G.LayeredProp, G.BounceBall, false)

	-- The kart sim casts on G.Kart ("Probes"); non-collidable here means the wall sweep, ground
	-- ray and overlap probe all skip water, so a kart falls through it. Leaves (Water, "Default")
	-- collidable so a plain overlap detector still sees the water.
	setPair(G.Water, G.Kart, false)
	setPair(G.Water, G.KartVisual, false)
	setPair(G.Water, G.MagnetActive, false)
	setPair(G.Water, G.PlayerCharacter, false)
	setPair(G.Water, G.PickupTrigger, false)
end

-- Drop a part into the BounceBall group so the kart contact system drives straight through it
-- (used by knock-around props: balls, cones). Idempotent; safe to call before setup() — the
-- group is ensured here too. The prop's KIND tag is managed by the prop service, not here.
function KartCollisionGroups.setKartPassthrough(part: BasePart)
	ensureGroup(G.BounceBall)
	part.CollisionGroup = G.BounceBall
end

-- The per-match variant of the above: everything setKartPassthrough does, plus invisibility to the
-- other matches' copies of the same prop standing in the same place.
function KartCollisionGroups.setLayeredPassthrough(part: BasePart)
	ensureGroup(G.LayeredProp)
	part.CollisionGroup = G.LayeredProp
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

-- A SEATED RIDER IS PART OF THE KART, so it wears the kart's own see-through group. This is the only
-- thing that actually works: CanCollide cannot be held false on a limb the Humanoid owns (it re-enables
-- it, see setup), whereas the GROUP outranks the flag whatever the state machine does. KartVisual is
-- non-collidable with every registered group including Default, so it also drops out of raycasts --
-- which matters because the server stopped moving the kart Body, leaving the whole welded assembly
-- parked on its start pad for the race while clients draw it elsewhere.
local MOUNTED_ATTR = "KartRiderMounted"

local function riderGroup(character: Model): string
	return if character:GetAttribute(MOUNTED_ATTR) then G.KartVisual else G.PlayerCharacter
end

-- THE GROUP ONLY. Never CanCollide: the pairs above already do both jobs the flag was there for
-- (player-through-player, and a mounted rider passing through everything), and the Humanoid owns that
-- flag -- so writing it false left the body with NO world collision until the state machine happened
-- to put it back. That window is a character falling through the floor and walking through walls.
function KartCollisionGroups.applyCharacterCollisionGroup(character: Model)
	local group = riderGroup(character)
	for _, descendant in character:GetDescendants() do
		if descendant:IsA("BasePart") then
			descendant.CollisionGroup = group
		end
	end
end

-- Called by DriverMount on the way into and out of the seat. The attribute is read by the
-- DescendantAdded watcher below, so an accessory that arrives mid-race lands in the same group as the
-- rest of the body instead of the one it happened to be born into.
function KartCollisionGroups.setRiderMounted(character: Model, mounted: boolean)
	character:SetAttribute(MOUNTED_ATTR, if mounted then true else nil)
	KartCollisionGroups.applyCharacterCollisionGroup(character)
end

function KartCollisionGroups.bindCharacterCollision(player: Player, character: Model)
	KartCollisionGroups.unbindCharacterCollision(player)
	KartCollisionGroups.applyCharacterCollisionGroup(character)
	characterConnections[player] = character.DescendantAdded:Connect(function(descendant)
		if descendant:IsA("BasePart") then
			descendant.CollisionGroup = riderGroup(character)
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
	-- The runtime scene root (Workspace.Matches): all karts + their VFX live under it, so skipping
	-- it covers both. nil before any scene exists (nothing to skip yet).
	sceneRoot: Instance?,
}

-- Groups this pass must never overwrite. Everything here was assigned deliberately by the system that
-- owns the part, and the anchored-and-collidable branch at the bottom would happily fold any of them
-- into Track. A PLAYER is the case that bit: a match pins the body (anchored HRP) while the grid is
-- built, the Humanoid re-enables CanCollide on the limbs it owns, and the next classify pass stamped
-- that character Track -- solid to every kart AND to everyone standing beside it, with nothing to ever
-- put it back. That is the "ghost player" you walk into in the lobby and on the start grid.
local NEVER_RECLASSIFY: { [string]: true } = table.freeze({
	[G.PlayerCharacter] = true,
	[G.KartVisual] = true,
	[G.Kart] = true,
	[G.MagnetActive] = true,
	[G.PickupTrigger] = true,
	[G.BounceBall] = true,
	[G.LayeredProp] = true,
	[G.Water] = true,
	[G.NoVoltSpawn] = true,
})

-- A part inside a rig with a Humanoid is a BODY, not scenery, whoever it belongs to -- and a body is
-- never track. Covers the window before bindCharacterCollision has run (limbs replicate into Workspace
-- one at a time) and the NPCs/dummies that never get a group at all.
local function isRigPart(part: BasePart): boolean
	local node: Instance? = part.Parent
	for _ = 1, 4 do -- limbs sit 1 deep, accessory handles 2; stop well before the workspace root
		if not node or node == workspace then
			return false
		end
		if node:IsA("Model") and node:FindFirstChildOfClass("Humanoid") then
			return true
		end
		node = node.Parent
	end
	return false
end

-- Classify static MAP parts into a collision group. Skips dynamic scene parts (karts/VFX) and bodies.
function KartCollisionGroups.classifyTrackPart(part: BasePart, opts: ClassifyOptions)
	-- Before the scene-root skip: water is map content that also lives under a match scene when a
	-- map is instanced, and it must be classified there too (unclassified parts stay in Default,
	-- which collides with the kart group). Queryable but never solid.
	if CollectionService:HasTag(part, "Water") then
		part.CollisionGroup = G.Water
		part.CanCollide = false
		part.CanQuery = true
		return
	end
	-- Road nodes (RoadPath plugin's mini-checkpoints) are logic-only: the respawn + progress systems
	-- read their CFrame off the tag, so they're never solid, queried, or visible in play. Scrub here
	-- so the authored (visible) marker doesn't become a collidable Track part on the road.
	if CollectionService:HasTag(part, "RoadNode") then
		part.CanCollide = false
		part.CanQuery = false
		part.CanTouch = false
		part.Transparency = 1
		return
	end
	-- NoVoltSpawn is the illustrative member: hand-assigned in Studio, and an anchored CanCollide slab,
	-- which is exactly what the branch at the bottom folds into Track. Losing it there is silent -- the
	-- volt ray goes back to landing on the roof and the group looks ignored.
	if NEVER_RECLASSIFY[part.CollisionGroup] then return end
	if isRigPart(part) then return end
	if opts.sceneRoot and part:IsDescendantOf(opts.sceneRoot) then return end
	if part.Name == "_overlapProbe" then return end
	if CollectionService:HasTag(part, "Ramp") then
		part.CollisionGroup = G.Ramps
	elseif part.Anchored and part.CanCollide then
		part.CollisionGroup = G.Track
	end
end

-- Swap the group of every kart part in the colliding group (G.Kart). The
-- overlapProbe is the part that bumps other karts; Body is non-colliding.
-- Saves originals per-part so restoreKartGroup can undo. Idempotent: parts
-- already holding SavedCollisionGroup are skipped.
function KartCollisionGroups.setKartGroup(kart: Model, groupName: string): boolean
	local found = false
	for _, p in kart:GetDescendants() do
		if not p:IsA("BasePart") then continue end
		if p:GetAttribute("SavedCollisionGroup") ~= nil then continue end
		if p.CollisionGroup == G.Kart then
			p:SetAttribute("SavedCollisionGroup", p.CollisionGroup)
			p.CollisionGroup = groupName
			found = true
		end
	end
	return found
end

-- Restore every swapped kart part's group from its saved attribute.
function KartCollisionGroups.restoreKartGroup(kart: Model)
	for _, p in kart:GetDescendants() do
		if not p:IsA("BasePart") then continue end
		local saved = p:GetAttribute("SavedCollisionGroup")
		if typeof(saved) == "string" then
			p.CollisionGroup = saved
			p:SetAttribute("SavedCollisionGroup", nil)
		end
	end
end

return KartCollisionGroups
