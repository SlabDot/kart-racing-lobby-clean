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

local ActionFeed = {}

local IS_SERVER = RunService:IsServer()

ActionFeed.EVENT = "ActionFeedEvent" -- server -> viewers on the layer
ActionFeed.REPORT = "ActionFeedHit" -- victim client -> server

-- One ability can stamp several effects on the same victim in the same cast (slow + tumble + fling),
-- and both surfaces can report the same landing; collapse them into one line.
local DEDUPE_WINDOW = 0.8
local REPORT_RATE = 4 -- reports/sec accepted per player
local CAST_GRACE = 0.5 -- how long a cast line waits to see whether the cast connected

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
		return player.DisplayName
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

-- victimId nil = a cast line ("Armin used TORNADO") rather than a landing.
local function emit(casterId: number, victimId: number?, abilityId: string)
	local event = remote(ActionFeed.EVENT)
	if not event then
		return
	end
	local layer = layerFor(casterId)
	-- The skin the caster actually cast with, so the line names what everyone saw ("TORNADO", not
	-- "BLACK HOLE"). Read here rather than trusted from the report.
	local skinId = Karts.getSkin(Karts.findByOwner(casterId), abilityId)
	local casterName = nameFor(casterId)
	local victimName = if victimId then nameFor(victimId) else nil
	for _, viewer in Players:GetPlayers() do
		if MatchLayer.shares(layer, MatchLayer.viewLayer(viewer)) then
			event:FireClient(viewer, casterId, casterName, victimId, victimName, abilityId, skinId)
		end
	end
end

local function broadcast(casterId: number, victimId: number, abilityId: string)
	if not fresh(`{casterId}>{victimId}>{abilityId}`) then
		return
	end
	lastHit[`{casterId}!{abilityId}`] = os.clock()
	emit(casterId, victimId, abilityId)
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
	if not fresh(`{casterId}>cast>{abilityId}`) then
		return
	end
	local castAt = os.clock()
	task.delay(CAST_GRACE, function()
		if (lastHit[`{casterId}!{abilityId}`] or 0) >= castAt then
			return
		end
		emit(casterId, nil, abilityId)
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
