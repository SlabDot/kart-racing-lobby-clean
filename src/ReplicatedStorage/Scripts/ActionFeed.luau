--!strict
--@title: ActionFeed
--[[@description:
	Kill-feed events: "<caster> <verb> <victim> with <ABILITY>", shown to everyone racing on the
	caster's match layer. report() is surface-aware because ability hits land on two surfaces:
	server-stamped effects report straight from the server, while victim-authoritative hits (traps,
	projectiles) can only be seen on the victim's own client, which reports them for re-broadcast.
	The server always sets the victim to the SENDER, so a client can only ever claim it was hit.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local MatchLayer = require(script.Parent:WaitForChild("MatchLayer"))
local RateLimit = require(script.Parent:WaitForChild("RateLimit"))
local Karts = require(script.Parent:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("Karts"))
local DisplayName = require(script.Parent:WaitForChild("DisplayName"))

local ActionFeed = {}

local IS_SERVER = RunService:IsServer()

ActionFeed.EVENT = "ActionFeedEvent" -- server -> viewers on the layer
ActionFeed.REPORT = "ActionFeedHit" -- victim client -> server

-- Fallback dedupe for a landing whose cast was never stamped (see `namedByCast`). One ability can
-- stamp several effects on the same victim in the same cast (slow + tumble + fling), and both
-- surfaces can report the same landing; collapse them into one line.
local DEDUPE_WINDOW = 0.8
local REPORT_RATE = 4 -- reports/sec accepted per player
local CAST_GRACE = 0.5 -- how long a cast line waits to see whether the cast connected
local GROUP_WINDOW = 0.5 -- victims of one cast landing inside this share a single line

-- Past-tense verb for the middle of the line. Anything unlisted reads "hit".
local VERBS: { [string]: string } = {
	AnvilDrop = "flattened",
	BananaPeel = "peeled",
	BEWARE = "walled",
	BlackHole = "absorbed",
	BoxingGlove = "punched",
	CongaLine = "hooked",
	CutTheBrakes = "sabotaged",
	DiscoFever = "made dance",
	DiveStomp = "stomped",
	Earthquake = "shook",
	FartCloud = "gassed",
	FreakyFriday = "swapped with",
	FrostBlast = "froze",
	FrostNova = "froze",
	HomingSwarm = "swarmed",
	IceLance = "skewered",
	Magnetizer = "reeled in",
	OilSpill = "slicked",
	Rocket = "rocketed",
	Shatterwave = "shattered",
	Shockwave = "blasted",
	SlimeThrow = "slimed",
	SmokeScreen = "blinded",
	SpikeStrip = "spiked",
	StaticShock = "shocked",
	TarTrail = "tarred",
	TNTDrop = "blew up",
	TripMine = "mined",
	UFO = "abducted",
	UFOAbduction = "abducted",
}

-- A skin only needs an entry when it changes what the hit READS as — Tornado throws racers up
-- instead of dragging them in, so "absorbed" is wrong for it. Unlisted skins keep the ability's verb.
local SKIN_VERBS: { [string]: string } = {
	BlackHole_Singularity = "crushed",
	BlackHole_Tornado = "twisted",
	Rocket_Wingman = "shot down",
	SlimeThrow_Tomato = "splattered",
	TNTDrop_TimeBomb = "bombed",
}

function ActionFeed.verb(abilityId: string, skinId: string?): string
	if skinId then
		local skinned = SKIN_VERBS[skinId]
		if skinned then
			return skinned
		end
	end
	return VERBS[abilityId] or "hit"
end

local lastSeen: { [string]: number } = {}
local lastHit: { [string]: number } = {} -- casterId!abilityId -> when that pair last LANDED
local pending: { [string]: { number } } = {} -- casterId!abilityId -> victims collecting for one line
-- Who a CAST has already named. A sustained ability keeps re-stamping its effects for as long as it
-- runs -- BlackHole holds its catch for SuctionDuration, DiscoFever for the whole party -- and every
-- restamp that fell past a fixed time window printed the same line again, so one cast read as half a
-- dozen. A cast opens an empty set and each victim can only come out of it once, however long the
-- ability lasts; the next cast opens a new one, so catching the same racer again does say so.
local namedByCast: { [string]: { [number]: true } } = {} -- casterId!abilityId -> victims already on the feed
local sinceSweep = 0

local function fresh(key: string): boolean
	local now = os.clock()
	local seen = lastSeen[key]
	if seen and now - seen < DEDUPE_WINDOW then
		return false
	end
	lastSeen[key] = now
	sinceSweep += 1
	if sinceSweep >= 64 then
		sinceSweep = 0
		for k, t in lastSeen do
			if now - t >= DEDUPE_WINDOW then
				lastSeen[k] = nil
			end
		end
		for k, t in lastHit do
			if now - t >= 5 then -- only has to outlive CAST_GRACE
				lastHit[k] = nil
			end
		end
	end
	return true
end

local function eventsFolder(): Instance?
	return ReplicatedStorage:FindFirstChild("Events")
end

-- Server: create on demand. Client: never yields — a report with no remote yet is simply dropped,
-- since the feed is cosmetic and the next hit will land after boot.
local function remote(name: string): RemoteEvent?
	local folder = eventsFolder()
	if not folder then
		if not IS_SERVER then
			return nil
		end
		local made = Instance.new("Folder")
		made.Name = "Events"
		made.Parent = ReplicatedStorage
		folder = made
	end
	local existing = (folder :: Instance):FindFirstChild(name)
	if existing and existing:IsA("RemoteEvent") then
		return existing
	end
	if not IS_SERVER then
		return nil
	end
	local made = Instance.new("RemoteEvent")
	made.Name = name
	made.Parent = folder
	return made
end

-- A kart owner is a player, a bot (negative id), or gone. Mirrors MatchSpectateController's naming.
local function nameFor(userId: number): string
	local player = Players:GetPlayerByUserId(userId)
	if player then
		return DisplayName.clip(player.DisplayName)
	end
	local kart = Karts.findByOwner(userId)
	if not (kart and kart:GetAttribute("SimBot")) then
		return "Racer"
	end
	-- BotDriver numbers its bots at spawn so a feed with several of them is readable.
	local label = kart:GetAttribute("BotLabel")
	return if typeof(label) == "string" and label ~= "" then label else "Bot"
end

local function layerFor(userId: number): string
	local kart = Karts.findByOwner(userId)
	if kart then
		return Karts.layer(kart)
	end
	local player = Players:GetPlayerByUserId(userId)
	return if player then MatchLayer.viewLayer(player) else ""
end

-- The row has ONE victim slot, and targeting hands victims over in scene order, so an AoE that swept
-- up a racer plus a pile of bots used to head the line with whichever bot came first. A real player
-- is who the line is about; bots only front the line when they are all there is.
local function pickVictim(victims: { number }): number
	for _, id in victims do
		if Players:GetPlayerByUserId(id) then
			return id
		end
	end
	return victims[1]
end

-- `victims` nil = a cast line ("Armin used TORNADO") rather than a landing. Several victims collapse
-- into one headshot plus a "+N" tail.
local function emit(casterId: number, victims: { number }?, abilityId: string)
	local event = remote(ActionFeed.EVENT)
	if not event then
		return
	end
	local layer = layerFor(casterId)
	-- The skin the caster actually cast with, so the line names what everyone saw ("TORNADO", not
	-- "BLACK HOLE"). Read here rather than trusted from the report.
	local skinId = Karts.getSkin(Karts.findByOwner(casterId), abilityId)
	local casterName = nameFor(casterId)
	local victimId = victims and pickVictim(victims)
	local victimName = nil
	if victimId then
		victimName = nameFor(victimId)
		if #(victims :: { number }) > 1 then
			victimName ..= ` +{#(victims :: { number }) - 1}`
		end
	end
	for _, viewer in Players:GetPlayers() do
		if MatchLayer.hears(layer, MatchLayer.viewLayer(viewer)) then
			event:FireClient(viewer, casterId, casterName, victimId, victimName, abilityId, skinId)
		end
	end
end

-- Server-side "an ability landed on someone" subscribers (the garage stat sheet). They hang off
-- broadcast rather than emit: emit collapses an AoE into ONE feed line, and a stat counter wants each
-- victim. The per-victim dedupe above has already run by then, so a listener sees one call per landing.
local hitListeners: { (number, number, string) -> () } = {}

function ActionFeed.onHit(fn: (casterId: number, victimId: number, abilityId: string) -> ())
	assert(IS_SERVER, "ActionFeed.onHit is server-only")
	table.insert(hitListeners, fn)
end

-- One AoE cast lands on everyone at once and would otherwise print a row per victim, so a landing
-- opens a short collection window and the whole group goes out as one line.
local function broadcast(casterId: number, victimId: number, abilityId: string)
	local key = `{casterId}!{abilityId}`
	local named = namedByCast[key]
	if named then
		if named[victimId] then
			return
		end
		named[victimId] = true
	elseif not fresh(`{casterId}>{victimId}>{abilityId}`) then
		return -- nothing ever stamped a cast for this pair, so the time window is all there is
	end
	for _, fn in hitListeners do
		task.spawn(fn, casterId, victimId, abilityId)
	end
	lastHit[key] = os.clock() -- stamped now, not at flush, so the cast line still stands down
	local group = pending[key]
	if group then
		table.insert(group, victimId)
		return -- its flush is already scheduled
	end
	pending[key] = { victimId }
	task.delay(GROUP_WINDOW, function()
		local victims = pending[key]
		pending[key] = nil
		if victims and #victims > 0 then
			emit(casterId, victims, abilityId)
		end
	end)
end

-- Called from the ability engine wherever an effect lands on a kart. Self-effects are not feed
-- material, so caster == victim is dropped.
function ActionFeed.report(casterId: number?, victimId: number?, abilityId: string?)
	if type(casterId) ~= "number" or type(victimId) ~= "number" or type(abilityId) ~= "string" then
		return
	end
	if casterId == victimId or abilityId == "" then
		return
	end
	if IS_SERVER then
		broadcast(casterId, victimId, abilityId)
		return
	end
	local localPlayer = Players.LocalPlayer
	if not localPlayer or localPlayer.UserId ~= victimId then
		return -- only the victim reports, and only for itself
	end
	if not fresh(`{casterId}>{victimId}>{abilityId}`) then
		return
	end
	local report = remote(ActionFeed.REPORT)
	if report then
		report:FireServer(casterId, abilityId)
	end
end

-- Server only: a cast went out ("Armin used TORNADO"). Held back briefly because an offensive cast
-- is better described by the hit it lands — if one arrives inside the grace window, that line stands
-- alone instead of the feed saying the same cast twice.
function ActionFeed.reportCast(casterId: number?, abilityId: string?)
	if not IS_SERVER then
		return
	end
	if type(casterId) ~= "number" or type(abilityId) ~= "string" or abilityId == "" then
		return
	end
	-- Before the freshness check, which is only about not printing the CAST line twice: a suppressed
	-- duplicate line is still a real cast, and its victims deserve one each.
	namedByCast[`{casterId}!{abilityId}`] = {}
	if not fresh(`{casterId}>cast>{abilityId}`) then
		return
	end
	local castAt = os.clock()
	task.delay(CAST_GRACE, function()
		if (lastHit[`{casterId}!{abilityId}`] or 0) >= castAt then
			return
		end
		emit(casterId, nil :: { number }?, abilityId)
	end)
end

-- Server only: accept victim reports. The sender IS the victim, so the only claim being trusted is
-- "someone hit me", and it still has to be a kart sharing this player's layer.
function ActionFeed.serve()
	assert(IS_SERVER, "ActionFeed.serve is server-only")
	remote(ActionFeed.EVENT)
	local report = remote(ActionFeed.REPORT)
	if not report then
		return
	end
	-- Lazy: the catalog's modules require Kit -> Runtime -> this module, so a top-level require would
	-- close a cycle. By the time a hit is reported everything is long loaded.
	local AbilityConfigs = require(script.Parent:WaitForChild("Abilities")) :: any
	local limiter = RateLimit.New(REPORT_RATE)
	report.OnServerEvent:Connect(function(player, casterId, abilityId)
		if not limiter:CheckRate(player) then
			return
		end
		if type(casterId) ~= "number" or type(abilityId) ~= "string" or not AbilityConfigs.exists(abilityId) then
			return
		end
		local casterKart, victimKart = Karts.findByOwner(casterId), Karts.findByOwner(player.UserId)
		if not casterKart or not victimKart then
			return
		end
		if not MatchLayer.collides(Karts.layer(casterKart), Karts.layer(victimKart)) then
			return
		end
		broadcast(casterId, player.UserId, abilityId)
	end)
	Players.PlayerRemoving:Connect(function(player)
		limiter:CleanSource(player)
	end)
end

return ActionFeed
