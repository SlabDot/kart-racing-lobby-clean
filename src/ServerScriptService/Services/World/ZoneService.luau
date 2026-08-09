--!strict
--@title: ZoneService
--[[@description:
	Sole writer of the player `Zone` attribute (see Scripts/Zones), derived from state the rest of the
	server already sets -- InTraining, MatchId, ViewMatchId -- plus the InGarage / InQueue opt-in
	flags. Services keep setting their own attributes and the zone falls out; see
	docs/zones-and-transitions.md for why it is derived rather than assigned.

	Remotes:
		GarageState (C->S) open: boolean   -- client-owned view reporting in, so the server can revoke it
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local Zones = require(Shared.Zones)
local MatchLayer = require(Shared.MatchLayer)
local RateLimit = require(Shared.RateLimit)

local ZoneService = {}

local changed = Instance.new("BindableEvent")
ZoneService.Changed = changed.Event

local WATCHED = {
	Zones.TRAINING_ATTR,
	Zones.GARAGE_ATTR,
	Zones.QUEUE_ATTR,
	MatchLayer.KART_ATTR,
	MatchLayer.VIEW_ATTR,
}

local function str(player: Player, name: string): string
	local v = player:GetAttribute(name)
	return if typeof(v) == "string" then v else ""
end

local function compute(player: Player): string
	local Zone = Zones.Zone
	-- isMatch, not `~= ""`: training now carries a layer id of its own, and it is not a match. Reading
	-- this as Zone.Match would put every training player into the match zone and take the whole
	-- transition system with it.
	if MatchLayer.isMatch(str(player, MatchLayer.KART_ATTR)) then
		return Zone.Match
	end
	-- Racers carry ViewMatchId too; only a viewer has one WITHOUT a match of their own. isMatch, not
	-- `~= ""`, for the same reason the branch above uses it: training now carries a VIEW layer of its
	-- own ("training", so a training player receives their own broadcasts), and that is not something
	-- anyone is spectating — reading it as one put the whole training area in the Spectate zone.
	if MatchLayer.isMatch(str(player, MatchLayer.VIEW_ATTR)) then
		return Zone.Spectate
	end
	if player:GetAttribute(Zones.TRAINING_ATTR) == true then
		return Zone.Training
	end
	if player:GetAttribute(Zones.GARAGE_ATTR) == true then
		return Zone.Garage
	end
	if player:GetAttribute(Zones.QUEUE_ATTR) == true then
		return Zone.Queue
	end
	return Zone.Lobby
end

local pending: { [Player]: true } = {}

local function flush(player: Player)
	if not player.Parent then
		pending[player] = nil
		return
	end
	local zone = compute(player)

	-- Revoke the opt-in flags the new zone invalidates. Clearing them can't change `zone` (they only
	-- decide the outcome when nothing higher is set, and this branch runs only when something higher
	-- is), but it does re-enter refresh -- so `pending` stays set until after these writes, or every
	-- match start costs a second, pointless flush.
	if not Zones.allowsGarage(zone) then
		player:SetAttribute(Zones.GARAGE_ATTR, nil)
	end
	if not Zones.isLobbySide(zone) then
		player:SetAttribute(Zones.QUEUE_ATTR, nil)
	end
	pending[player] = nil

	local previous = player:GetAttribute(Zones.ATTR)
	if zone == previous then
		return
	end
	player:SetAttribute(Zones.ATTR, zone)
	changed:Fire(player, zone, if typeof(previous) == "string" then previous else Zones.Zone.Lobby)
end

-- Coalesced to end-of-frame: callers set the underlying attributes one at a time (Match.setLayer
-- writes ViewMatchId then MatchId), and a synchronous recompute would read the half-written state and
-- announce a transition through Spectate on the way into every race. See docs/zones-and-transitions.md.
local function refresh(player: Player)
	if pending[player] then
		return
	end
	pending[player] = true
	task.defer(flush, player)
end
ZoneService.refresh = refresh

function ZoneService.get(player: Player): string
	local zone = player:GetAttribute(Zones.ATTR)
	return if Zones.isValid(zone) then zone else Zones.Zone.Lobby
end

function ZoneService.is(player: Player, zone: string): boolean
	return ZoneService.get(player) == zone
end

-- Set an opt-in flag (garage / queue). Ignored when the player is somewhere that outranks it, so a
-- late-arriving "garage opened" can't pull a racing player out of their match zone.
function ZoneService.setFlag(player: Player, attr: string, on: boolean)
	local zone = ZoneService.get(player)
	local allowed = if attr == Zones.GARAGE_ATTR then Zones.allowsGarage(zone) else Zones.isLobbySide(zone)
	if on and not allowed then
		return
	end
	player:SetAttribute(attr, if on then true else nil)
end

local function bind(player: Player)
	for _, attr in WATCHED do
		player:GetAttributeChangedSignal(attr):Connect(function()
			refresh(player)
		end)
	end
	player:SetAttribute(Zones.ATTR, compute(player))
end

function ZoneService:Init()
	Network.getRemoteEvent("GarageState")
end

function ZoneService:Start()
	-- Every transition scrubs the player of whatever the last context did to them. Here rather than at
	-- each call site because the call sites are the thing that forgets: abilities stayed dead for a
	-- whole training session off one missing clear. PlayerReset owns WHAT gets cleared; this owns WHEN.
	local PlayerReset = require(script.Parent:WaitForChild("PlayerReset"))
	changed.Event:Connect(function(player: Player, zone: string, previous: string)
		PlayerReset.onZoneChanged(player, zone, previous)
	end)

	Players.PlayerRemoving:Connect(function(player)
		pending[player] = nil
	end)
	Players.PlayerAdded:Connect(bind)
	for _, p in Players:GetPlayers() do
		bind(p)
	end

	-- A zone change fans out to every client subsystem's enter/exit, so an unthrottled toggle here is
	-- a cheap way for a client to make everyone's session do work. The garage opens on a fade, so a
	-- few per second is far more than real play produces.
	-- Open-direction only: dropping a close would strand the player in the Garage zone.
	local garageLimit = RateLimit.New(4)
	Network.OnServerEvent("GarageState"):Connect(function(player, open)
		local wants = open == true
		if wants and not garageLimit:CheckRate(player) then
			return
		end
		ZoneService.setFlag(player, Zones.GARAGE_ATTR, wants)
	end)
end

return ZoneService
