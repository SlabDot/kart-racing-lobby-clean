--!strict
--@title: PlayerReset
--[[@description:
	The one authoritative "clear everything an ability did to this player" entry point. Call it on
	any transition that should leave a player clean — returning to the lobby, entering training,
	spawning onto a grid, respawning mid-race.

	Split across the network boundary on purpose. Server-owned state (Effect_* attributes, immunity,
	statuses) is cleared here; the visual mutations — Giant/Mini scale, cloak transparency, emitter
	enables — are applied per-client by the abilities, so the server can't undo them and instead
	broadcasts ResetCharacterFX for every client to restore its own view of that player. See
	Abilities/Util/BodyRestore for why that restore needs no state from the applier.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Scripts = ReplicatedStorage:WaitForChild("Scripts")
local Util = Scripts:WaitForChild("Abilities"):WaitForChild("Util")
local Effects = require(Util:WaitForChild("Effects"))
local Status = require(Util:WaitForChild("StatusTracker"))
local Karts = require(Util:WaitForChild("Karts"))
local Network = require(Scripts:WaitForChild("Network"))
local Zones = require(Scripts:WaitForChild("Zones"))
-- Lazy: AbilityService is a loaded service and this module is required from inside kart spawn, well
-- before the service graph is up.
local Import = require(script:FindFirstAncestor("Services").Import)

local PlayerReset = {}

local RESET_REMOTE = "ResetCharacterFX"

-- Create the remote at module load rather than on first broadcast. Network creates a remote lazily on
-- the server and WaitForChild's on the client, so a first reset that both created and fired it would
-- be sent before any client had connected a handler — and dropped.
Network.getRemoteEvent(RESET_REMOTE)

-- Attributes that carry gameplay privileges but sit outside the Effects kind registry, so
-- Effects.clear doesn't reach them.
local UNREGISTERED_ATTRS = { "ShieldActive", "Drowning" }

-- A respawn is a destroy immediately followed by a spawn, and both reset. Collapse the pair so every
-- client isn't made to walk a character + kart's descendants twice for one logical event.
local BROADCAST_DEBOUNCE = 0.1
local lastBroadcast: { [number]: number } = {}

local function broadcast(userId: number?)
	if typeof(userId) ~= "number" then
		return
	end
	local now = os.clock()
	if now - (lastBroadcast[userId] or -math.huge) < BROADCAST_DEBOUNCE then
		return
	end
	lastBroadcast[userId] = now
	Network:FireAllClients(RESET_REMOTE, userId)
end

-- Clear the server-owned ability state on a kart. Safe on a clean kart. Does NOT touch the visuals —
-- those are client-applied; use apply/applyToKart to reach them.
function PlayerReset.clearKart(kart: Model)
	Effects.clear(kart)
	Effects.clearImmunity(kart)
	Status.cleanse(kart, "any")
	for _, attr in UNREGISTERED_ATTRS do
		kart:SetAttribute(attr, nil)
	end
end

-- Reset a kart with no Player behind it (a bot). Clients key their visual restore off OwnerUserId, so
-- a bot kart is reachable the same way a player's is — its scale/cloak were applied per-client too.
function PlayerReset.applyToKart(kart: Model)
	PlayerReset.clearKart(kart)
	local ownerId = kart:GetAttribute("OwnerUserId")
	broadcast(if typeof(ownerId) == "number" then ownerId else nil)
end

-- Full reset for `player`: their kart's server state plus a broadcast telling every client to undo
-- the visual mutations on that player's kart and character. `kart` is optional — pass it when the
-- caller is about to despawn it, since findByOwner won't resolve it afterwards.
function PlayerReset.apply(player: Player, kart: Model?)
	local target = kart or Karts.findByOwner(player.UserId)
	if target then
		PlayerReset.clearKart(target)
	end
	broadcast(player.UserId)
end

function PlayerReset.applyAll()
	for _, player in Players:GetPlayers() do
		PlayerReset.apply(player)
	end
end

-- Every zone change is a context switch, and nothing the previous context did to a player may
-- survive it: a tractor beam still holding them, a stun, a slow, a shield, a match's podium lock.
-- Wired to ZoneService.Changed so this is automatic rather than something each transition has to
-- remember — the training entrance forgetting it is what made a whole practice session castless.
--
-- The kart-side half is the same clearKart every other reset runs. The two player-scoped clears live
-- here and NOT in apply(), because apply() also runs on every kart spawn: clearing cooldowns there
-- would make respawning a free cooldown reset.
function PlayerReset.onZoneChanged(player: Player, zone: string, previous: string)
	PlayerReset.apply(player)
	-- Match raises this for the podium. It belongs to that match and must not outlive it.
	player:SetAttribute("AbilitiesLocked", nil)
	-- Where they were last stood on a road, and when they were last repositioned. Both describe ONE
	-- context: carried into the next they aim a rescue at a place the player is not, and charge a fresh
	-- death the tail of a cooldown earned somewhere else.
	--
	-- Required HERE, not at the top: KartService's Spawn requires this module, so a top-level require
	-- back is a cycle. By path rather than Import() because Import indexes by module FILE name and
	-- KartService's is `Main`. pcall'd because this hook is the one scrub every zone change depends on
	-- -- a throw in it used to take the ability/status clear above down with it.
	local ok, err = pcall(function()
		require(game:GetService("ServerScriptService").Services.KartService.Main):ForgetRecovery(player)
	end)
	if not ok then
		warn(`[PlayerReset] could not clear recovery state for {player.Name}: {err}`)
	end
	-- Cooldowns, only where they can't be farmed. Abilities are castable in exactly two zones, and
	-- neither hands out a free reset: training is the practice area, and a match re-primes all three
	-- slots at GO anyway (primeRaceStart). Without this, a race you left mid-cooldown keeps every slot
	-- locked for its full duration — up to 30s of a training session that silently refuses casts.
	if zone == Zones.Zone.Training or previous == Zones.Zone.Match then
		Import("AbilityService").clearCooldowns(player)
	end
end

Players.PlayerRemoving:Connect(function(player)
	lastBroadcast[player.UserId] = nil
end)

return PlayerReset
