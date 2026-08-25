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
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local ZoneService = {}

local changed = Instance.new("BindableEvent")
ZoneService.Changed = changed.Event

-- The garage opening or closing WITHOUT the zone moving, which is the training case: Training
-- outranks Garage, so `compute` keeps answering Training and Changed never fires. It is still a
-- context switch, and the one nothing else was watching -- a Giant cast a moment before pressing M
-- stayed on the player (and their kart) for the whole showroom session and followed them back out.
local garageToggled = Instance.new("BindableEvent")
ZoneService.GarageToggled = garageToggled.Event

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
local garageOpen: { [Player]: true } = {}

local function flush(player: Player)
	if not player.Parent then
		pending[player] = nil
		garageOpen[player] = nil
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

	-- Read after the revokes above, so a flag this zone just took away doesn't read as "still open".
	local inGarage = player:GetAttribute(Zones.GARAGE_ATTR) == true
	local garageMoved = inGarage ~= (garageOpen[player] == true)
	if inGarage then
		garageOpen[player] = true
	else
		garageOpen[player] = nil
	end

	local previous = player:GetAttribute(Zones.ATTR)
	-- Compared on the CONTEXT, not the zone. Two different matches are both Zone.Match, so on `zone ==
	-- previous` a rematch or the next queue pop fired nothing and every Changed consumer -- the ability
	-- clear, the recovery-point clear, the queue ticket -- carried the finished match's state into the
	-- new one. See Zones.CTX_ATTR.
	local ctx = `{zone}#{MatchLayer.perceivedLayer(player)}`
	if ctx == player:GetAttribute(Zones.CTX_ATTR) then
		-- Only when the context held still: a garage that opened or closed alongside a real transition is
		-- already covered by the Changed handler below, and firing both would reset twice.
		if garageMoved then
			garageToggled:Fire(player)
		end
		return
	end
	player:SetAttribute(Zones.ATTR, zone)
	player:SetAttribute(Zones.CTX_ATTR, ctx)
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

-- COVER FIRST, MOVE SECOND. The screen is otherwise raised off the Zone attribute, which the client
-- only learns about after the server has decided to move -- so the move landed inside its fade. Raises
-- it and waits until the client says it is solid. A timeout proceeds anyway: a client that never
-- answers must not be able to hold itself out of training.
local COVER_ACK_TIMEOUT = 1
local COVER_ACK_STEP = 0.03
local coverReady: { [Player]: boolean } = {}

-- Same switch as the client half (TransitionCoverController), so one flag gives both ends of the
-- timeline and they can be read against each other.
local COVER_LOG_ATTR = "Kart_CoverLog"

local function clog(fmt: string, ...: any)
	if workspace:GetAttribute(COVER_LOG_ATTR) == true then
		print("[Cover/server] " .. string.format(fmt, ...))
	end
end

-- Takes a LIST because the callers move whole rosters: asking one player at a time would spend the
-- timeout once per person, and a match teardown would sit through eight of them back to back.
function ZoneService.coverAndWait(list: { Player })
	local waiting: { [Player]: true } = {}
	local names = {}
	for _, p in list do
		if p.Parent then
			coverReady[p] = false
			waiting[p] = true
			table.insert(names, p.Name)
			Network:FireClient("ZoneCover", p, "show")
		end
	end
	if #names == 0 then
		return
	end
	local t0 = os.clock()
	clog("cover requested for %d: %s -- holding the move until they are solid", #names, table.concat(names, ", "))
	local deadline = os.clock() + COVER_ACK_TIMEOUT
	while os.clock() < deadline do
		local pending = false
		for p in waiting do
			if p.Parent and not coverReady[p] then
				pending = true
				break
			end
		end
		if not pending then
			break
		end
		task.wait(COVER_ACK_STEP)
	end
	for p in waiting do
		-- A timeout is the interesting line: it means the move went ahead over a screen that was not
		-- ready, which is the "it showed too late" report with a cause attached.
		clog("  %s: %s after %.2fs", p.Name,
			if coverReady[p] then "solid" else "NO ACK -- moving anyway, they will see it", os.clock() - t0)
		coverReady[p] = nil
	end
end

-- Hand the screen back once the move has HAPPENED. Firing it when the move merely started gates the
-- wipe on ground the player has not left yet, clearing the screen before the teleport.
function ZoneService.settleCover(player: Player)
	if player.Parent then
		clog("release -> %s (move finished)", player.Name)
		Network:FireClient("ZoneCover", player, "settle")
	end
end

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
		PlayerConns.track(player, player:GetAttributeChangedSignal(attr):Connect(function()
			refresh(player)
		end))
	end
	local zone = compute(player)
	player:SetAttribute(Zones.ATTR, zone)
	player:SetAttribute(Zones.CTX_ATTR, `{zone}#{MatchLayer.perceivedLayer(player)}`)
end

function ZoneService:Init()
	Network.getRemoteEvent("GarageState")
	Network.getRemoteEvent("ZoneCoverReady")
end

function ZoneService:Start()
	-- Every transition scrubs the player of whatever the last context did to them. Here rather than at
	-- each call site because the call sites are the thing that forgets: abilities stayed dead for a
	-- whole training session off one missing clear. PlayerReset owns WHAT gets cleared; this owns WHEN.
	local PlayerReset = require(script.Parent:WaitForChild("PlayerReset"))
	changed.Event:Connect(function(player: Player, zone: string, previous: string)
		PlayerReset.onZoneChanged(player, zone, previous)
	end)
	-- The effect clear only, not onZoneChanged: nobody enters or leaves a zone here, and clearing
	-- cooldowns on a garage toggle would make opening the showroom a free cooldown reset.
	garageToggled.Event:Connect(function(player: Player)
		PlayerReset.apply(player)
	end)

	-- Only ever flips a flag a coverAndWait is currently waiting on: an unsolicited fire from a modified
	-- client must not be able to plant one that satisfies the NEXT transition before its fade has run.
	Network.OnServerEvent("ZoneCoverReady"):Connect(function(player)
		if coverReady[player] == false then
			coverReady[player] = true
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		pending[player] = nil
		garageOpen[player] = nil
		coverReady[player] = nil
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
