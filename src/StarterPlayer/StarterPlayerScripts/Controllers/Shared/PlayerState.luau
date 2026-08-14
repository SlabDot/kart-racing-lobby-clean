--@title: PlayerState
--[[@description:
	Single source of truth for the LOCAL player's zone, read straight off the server-authoritative
	`Zone` attribute that ZoneService owns (vocabulary in Scripts/Zones). Lifecycle-free; require on
	demand. Any client feature gates on it instead of re-reading InTraining/MatchId itself:

	  PlayerState.get()            -- current zone (PlayerState.Zone.*)
	  PlayerState.isLobby()        -- LOBBY-SIDE: Lobby, Queue or Garage
	  PlayerState.Changed          -- signal, fires (newZone, oldZone) on a transition
	  PlayerState.observe(fn)      -- fn(zone) now + on every change; returns a disconnect fn

	isLobby() is deliberately the loose test: Queue and Garage are places the player stands in the
	lobby world, and every caller that predates them means "not karting" by it.

	Prefer Transitions.register over a raw Changed connection for anything that ACQUIRES a resource
	in a zone -- it pairs enter with exit for you and reports what leaked.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Zones = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Zones"))

local PlayerState = {}

PlayerState.Zone = Zones.Zone

local player = Players.LocalPlayer

local changed = Instance.new("BindableEvent")
PlayerState.Changed = changed.Event

local function read(): string
	local zone = player:GetAttribute(Zones.ATTR)
	return if Zones.isValid(zone) then zone else Zones.Zone.Lobby
end

local current: string = read()

local function refresh()
	local zone = read()
	if zone ~= current then
		local previous = current
		current = zone
		changed:Fire(zone, previous)
	end
end

function PlayerState.get(): string
	return current
end

function PlayerState.isLobby(): boolean
	return Zones.isLobbySide(current)
end

-- Driving a kart of their own (Training or Match). The gate for any HUD that belongs to driving:
-- kart-presence alone outlives the zone, since a kart model can linger client-side after the match.
function PlayerState.isKarting(): boolean
	return Zones.isKarting(current)
end

function PlayerState.isTraining(): boolean
	return current == Zones.Zone.Training
end

function PlayerState.isMatch(): boolean
	return current == Zones.Zone.Match
end

function PlayerState.isGarage(): boolean
	return current == Zones.Zone.Garage
end

-- The showroom is UP, which is not the same question as the Garage zone. The garage is also opened
-- from training (M), and Training outranks Garage in ZoneService.compute — so for that whole session
-- the zone reads Training and `isGarage()` answers no. Anything that must follow the showroom rather
-- than the zone asks this: the driving HUD sat on screen over the podium because it asked the zone.
function PlayerState.isShowroom(): boolean
	return player:GetAttribute(Zones.GARAGE_ATTR) == true
end

-- Fires when the showroom opens or closes, including the training case where `Changed` never does.
PlayerState.ShowroomChanged = player:GetAttributeChangedSignal(Zones.GARAGE_ATTR)

-- Fire `fn` with the current zone immediately, then on every change. Returns a disconnect fn.
function PlayerState.observe(fn: (zone: string) -> ()): () -> ()
	local conn = PlayerState.Changed:Connect(fn)
	fn(current)
	return function()
		conn:Disconnect()
	end
end

player:GetAttributeChangedSignal(Zones.ATTR):Connect(refresh)
current = read()

return PlayerState
