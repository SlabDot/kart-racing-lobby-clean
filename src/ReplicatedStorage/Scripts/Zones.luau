--!strict
--@title: Zones
--[[@description:
	Zone vocabulary shared by ZoneService (server, the only writer) and PlayerState (client). A
	player is in exactly one zone; precedence lives in ZoneService.compute. See
	docs/zones-and-transitions.md.
]]

local Zones = {}

Zones.ATTR = "Zone"

-- "<zone>#<layer>". The zone is the vocabulary everything reads; this is what ZoneService compares to
-- decide a transition HAPPENED, because two different matches are both Zone.Match and a rematch has to
-- count as leaving the first one. Read the zone, never this.
Zones.CTX_ATTR = "ZoneContext"

Zones.Zone = table.freeze({
	Lobby = "Lobby",
	Queue = "Queue", -- standing on a matchmaking pad, still physically in the lobby
	Garage = "Garage",
	Training = "Training",
	Match = "Match",
	Spectate = "Spectate",
})

-- Attributes the server sets to express a zone the player asked for rather than one the round
-- system put them in. Kept separate from Zone itself so ZoneService stays the only writer of Zone.
Zones.GARAGE_ATTR = "InGarage"
Zones.QUEUE_ATTR = "InQueue"
Zones.TRAINING_ATTR = "InTraining"
-- Free roam (/cruise): the training rules applied while standing in the lobby. Replicated so the
-- client can tell it apart from the training area, which is a different world with its own look.
Zones.CRUISE_ATTR = "Cruising"

-- Zones in which the player is driving a kart of their own. Used to gate kart-owning teardown.
function Zones.isKarting(zone: string): boolean
	return zone == Zones.Zone.Training or zone == Zones.Zone.Match
end

-- Zones that leave the player standing in the lobby world, whatever the UI is showing.
function Zones.isLobbySide(zone: string): boolean
	return zone == Zones.Zone.Lobby or zone == Zones.Zone.Queue or zone == Zones.Zone.Garage
end

-- The garage outlives its own zone: it is also reachable from training (M), where the player keeps
-- their kart and Training outranks Garage, so the InGarage flag has to survive the recompute.
function Zones.allowsGarage(zone: string): boolean
	return Zones.isLobbySide(zone) or zone == Zones.Zone.Training
end

function Zones.isValid(zone: any): boolean
	return typeof(zone) == "string" and Zones.Zone[zone] ~= nil
end

return Zones
