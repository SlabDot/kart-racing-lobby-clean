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

-- Does this layer own its own WORLD -- its own floor, racing line, hazards, rescue plane? A match does
-- (its arena); so does TRAINING, which is a separate area ~1900 studs away with its own ground. Only
-- the lobby ("") shares the server-wide / shared-map data.
--
-- THIS IS A DIFFERENT QUESTION FROM isMatch(), and confusing the two is the most productive bug source
-- in this codebase. The shape that keeps shipping is:
--
--     if isMatch(layer) then <this layer's data> else <the GLOBAL data> end
--
-- which reads correctly and quietly hands TRAINING the shared map's data, because training is not a
-- match. It has now done so three separate times: the fall plane (a training kart sitting at Y 73 read
-- as fallen against the loaded map's floor at Y 168, and was "rescued" four times a second), the kill
-- volumes, and the road nodes (rescued onto a node belonging to a map still sitting in ServerStorage).
--
-- So: ask isMatch() for a RULES question ("are they racing?"), ask this for a DATA question ("whose
-- world am I looking this up in?"), and prefer scopedFor() over writing the branch by hand.
function MatchLayer.hasOwnWorld(layer: string?): boolean
	return typeof(layer) == "string" and layer ~= ""
end

-- The layer-scoped value for `layer`, falling back to `shared` ONLY where sharing is correct: the
-- lobby. A layer that owns its world but has registered nothing gets `empty` -- never `shared` --
-- because "training has no road nodes" has to answer "none", not "the race map's".
function MatchLayer.scopedFor<T>(layer: string?, byLayer: { [string]: T }, shared: T, empty: T): T
	if not MatchLayer.hasOwnWorld(layer) then
		return shared
	end
	local own = byLayer[layer :: string]
	if own ~= nil then
		return own
	end
	return empty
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

-- The layer a player PERCEIVES the world through: racing wins over spectating, because a racer carries
-- VIEW_ATTR too and must not be treated as watching themselves.
function MatchLayer.perceivedLayer(player: Player): string
	local own = attr(player, MatchLayer.KART_ATTR)
	return if own ~= "" then own else attr(player, MatchLayer.VIEW_ATTR)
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

-- THE perception predicate: can a viewer on `viewLayer` see a kart on `kartLayer`? Exact equality,
-- because every layer that owns a world owns its own copy of everyone in it.
--
-- This used to be `kartLayer == "" or viewLayer == "" or equal`, which read as "free roam is visible to
-- everyone" and so declared the lobby and TRAINING mutually visible — the isMatch/hasOwnWorld confusion
-- again, one layer up. Pair with perceivedLayer(); do not hand-roll either.
function MatchLayer.perceives(kartLayer: string, viewLayer: string): boolean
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
