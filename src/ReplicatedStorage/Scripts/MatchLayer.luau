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
