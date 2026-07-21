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

Players.PlayerRemoving:Connect(function(player)
	lastBroadcast[player.UserId] = nil
end)

return PlayerReset
