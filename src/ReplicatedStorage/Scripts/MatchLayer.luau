--!strict
--@title: MatchLayer
--[[@description:
	Instancing primitive ("layers"). Several matches share ONE physical map at the same
	coordinates; a player only perceives and interacts with their own layer. Conventions:
	  - a kart Model carries a `MatchId` string attribute = its match ("" / absent = lobby or
	    training free-roam, visible to everyone).
	  - a Player carries a `ViewMatchId` string attribute = the match they're racing OR
	    spectating ("" in the lobby).
	A kart is hidden from / non-interactive to a viewer ONLY when both carry non-empty MatchIds
	that differ — so free-roam karts are always visible and same-match karts see each other.

	Shared by client layer scoping (visibility in LayerVisibilityController, collision in
	RemoteContactProvider) and server scoping (abilities / VFX / pickups). Pure helpers.
]]

local MatchLayer = {}

MatchLayer.KART_ATTR = "MatchId"
MatchLayer.VIEW_ATTR = "ViewMatchId"

-- Layer-scoped models that are NOT karts and NOT player characters, so nothing else in the client's
-- visibility pass reaches them: today the flag marshal a shared arena hands each match. Tag one and
-- LayerVisibilityController hides it off its own `MatchId` the way it hides a kart.
MatchLayer.LAYER_RIG_TAG = "MatchLayerRig"

-- THE TRAINING LAYER. Training used to share the lobby's "" so that training players could reach each
-- other, which also meant the lobby could perceive them: the areas are 57 studs apart, well inside the
-- 150-stud audible field, so the lobby heard the training ground.
--
-- It is a reserved layer id rather than another empty string because "" was doing two jobs -- "free
-- roam" AND "not in a match" -- and 40-odd sites tested the second by writing `matchId ~= ""`. Ask
-- isMatch() instead of comparing to "": a training player is on a layer, and is NOT in a match.
MatchLayer.TRAINING = "training"

-- Is this layer a real match? False for the lobby ("") and for training. This is the test every
-- "are they busy racing?" gate wants -- queueing, duelling, kart teardown, ability scoping.
function MatchLayer.isMatch(layer: string?): boolean
	return typeof(layer) == "string" and layer ~= "" and layer ~= MatchLayer.TRAINING
end

-- Free roam = anywhere that is not a match. Both the lobby and training are free roam; they are just
-- not the same PLACE, which is what the layer id keeps apart.
function MatchLayer.isFreeRoam(layer: string?): boolean
	return not MatchLayer.isMatch(layer)
end
-- UserId of the racer a spectator's camera is on (0 = none). Cycling targets stays inside one
-- layer, so VIEW_ATTR alone can't tell MatchStreaming where to point ReplicationFocus.
MatchLayer.VIEW_KART_ATTR = "ViewKartOwner"

local function attr(inst: Instance, name: string): string
	local v = inst:GetAttribute(name)
	return if typeof(v) == "string" then v else ""
end

function MatchLayer.kartLayer(kart: Instance): string
	return attr(kart, MatchLayer.KART_ATTR)
end

function MatchLayer.viewLayer(player: Player): string
	return attr(player, MatchLayer.VIEW_ATTR)
end

-- The racer a LOBBY spectator's camera is on, or nil if we're not spectating. Same test ZoneService
-- derives Zone.Spectate from (a view layer with no match of our own), so a racer — who also carries
-- VIEW_ATTR — never reads as watching themselves. Bots own negative ids; 0/absent means "nobody yet".
function MatchLayer.spectatedOwner(player: Player): number?
	if attr(player, MatchLayer.KART_ATTR) ~= "" or attr(player, MatchLayer.VIEW_ATTR) == "" then
		return nil
	end
	local uid = player:GetAttribute(MatchLayer.VIEW_KART_ATTR)
	return if typeof(uid) == "number" and uid ~= 0 then uid :: number else nil
end

-- WHICH MATCHES AN ARENA SERVES. An exclusive arena carries KART_ATTR and is done; a SHARED one
-- (every match that voted for this map races on one clone) has no single owner, so each match on it
-- adds a tag of its own instead. Anything walking UP from a prop still reads KART_ATTR and correctly
-- sees a shared arena as free roam -- this answers the other direction, "is this arena mine".
MatchLayer.ARENA_TAG_PREFIX = "Layer_"

function MatchLayer.arenaTag(layer: string): string
	return MatchLayer.ARENA_TAG_PREFIX .. layer
end

function MatchLayer.arenaServes(arena: Instance, layer: string): boolean
	if not MatchLayer.isMatch(layer) then
		return false
	end
	return attr(arena, MatchLayer.KART_ATTR) == layer or arena:GetAttribute(MatchLayer.arenaTag(layer)) == true
end

-- EVERY match an arena serves, which on a shared one is more than one. Anything laid out per arena
-- (pickups, props a match owns) has to be laid once per entry here, or the co-located matches split
-- one map's worth between them.
function MatchLayer.arenaLayers(arena: Instance): { string }
	local own = attr(arena, MatchLayer.KART_ATTR)
	if MatchLayer.isMatch(own) then
		return { own }
	end
	local out: { string } = {}
	local prefix = MatchLayer.ARENA_TAG_PREFIX
	for name, value in arena:GetAttributes() do
		if value == true and string.sub(name, 1, #prefix) == prefix then
			table.insert(out, string.sub(name, #prefix + 1))
		end
	end
	table.sort(out)
	return out
end

-- The arena the given layer races in, or nil outside a match / before the arena is parented.
function MatchLayer.arenaFor(layer: string): Instance?
	local arenas = workspace:FindFirstChild("Arenas")
	if not arenas or not MatchLayer.isMatch(layer) then
		return nil
	end
	for _, arena in arenas:GetChildren() do
		if MatchLayer.arenaServes(arena, layer) then
			return arena
		end
	end
	return nil
end

-- Can a kart on `kartLayer` be perceived/touched by a viewer on `viewLayer`?
-- Separated ONLY when both are non-empty and differ.
function MatchLayer.shares(kartLayer: string, viewLayer: string): boolean
	if kartLayer == "" or viewLayer == "" then
		return true
	end
	return kartLayer == viewLayer
end

-- Who an event that HAPPENED on `eventLayer` is broadcast to. Exact, unlike shares(): a free-roam
-- layer ("" = lobby or training) is visible to everyone, but it is not part of any match, so a
-- training cast must not reach a live race's feed/VFX — nor a race's reach the lobby.
function MatchLayer.hears(eventLayer: string, viewLayer: string): boolean
	return eventLayer == viewLayer
end

-- Stricter than shares(): two karts physically COLLIDE only on the EXACT same layer. Perception is
-- lenient (lobby "" is visible to all); contact is not — a free-roam lobby kart must never bump a kart
-- racing in an overlaid match (or in a different match) even though it can see it. Same lobby = bump,
-- same match = bump, anything else = pass through.
function MatchLayer.collides(layerA: string, layerB: string): boolean
	return layerA == layerB
end

return MatchLayer
