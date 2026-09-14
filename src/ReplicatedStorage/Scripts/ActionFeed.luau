--!strict
--@title: ActionFeed
--[[@description:
	Kill-feed events: "<caster> VERB <victim>" over the ability's icon, shown to everyone racing on the
	caster's match layer. Two kinds of line go out: the CAST (every activation, victimless — a shield or
	a boost is news too) and each LANDING it produces. A cast line is withheld from the caster alone, so
	nobody is told about their own shield while everyone else is. report() is surface-aware because
	ability hits land on two: server-stamped effects report straight from the server, while
	victim-authoritative hits (traps, projectiles) can only be seen on the victim's own client, which
	reports them for re-broadcast. The server always sets the victim to the SENDER, so a client can only
	ever claim it was hit.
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
-- Kart wrecks ride the feed under ids no ability owns: a credited kill, and a wreck nobody caused.
ActionFeed.WRECK = "Wreck"
ActionFeed.CRASH = "Crash"

-- Fallback dedupe for a landing whose cast was never stamped (see `namedByCast`). One ability can
-- stamp several effects on the same victim in the same cast (slow + tumble + fling), and both
-- surfaces can report the same landing; collapse them into one line.
local DEDUPE_WINDOW = 0.8
local REPORT_RATE = 4 -- reports/sec accepted per player

-- Past-tense verb for the middle of the line, shown UPPERCASE between the two headshots. ONE word:
-- the slot is a stamp, not a sentence, and a phrase ("made dance") set in caps reads as a caption.
-- Anything unlisted reads "hit".
local VERBS: { [string]: string } = {
	AnvilDrop = "flattened",
	BananaPeel = "peeled",
	BEWARE = "walled",
	BlackHole = "absorbed",
	BoxingGlove = "punched",
	CongaLine = "hooked",
	CutTheBrakes = "sabotaged",
	DiscoFever = "hypnotized",
	DiveStomp = "stomped",
	Earthquake = "shook",
	FartCloud = "gassed",
	FreakyFriday = "swapped",
	FrostBlast = "froze",
	FrostNova = "froze",
	HomingSwarm = "swarmed",
	IceLance = "skewered",
	Magnetizer = "yanked",
	OilSpill = "slicked",
	Rocket = "rocketed",
	Shatterwave = "shattered",
	Shockwave = "blasted",
	SlimeThrow = "slimed",
	SmokeScreen = "blinded",
	SpikeStrip = "spiked",
	StaticShock = "shocked",
	TarTrail = "tarred",
	TNTDrop = "bombed",
	TripMine = "mined",
	UFO = "abducted",
	UFOAbduction = "abducted",
	Wreck = "wrecked",
}

-- A skin only needs an entry when it changes what the hit READS as — Tornado throws racers up
-- instead of dragging them in, so "absorbed" is wrong for it. Unlisted skins keep the ability's verb.
local SKIN_VERBS: { [string]: string } = {
	BlackHole_Singularity = "crushed",
	BlackHole_Tornado = "twisted",
	Rocket_Wingman = "sniped",
	SlimeThrow_Tomato = "splattered",
}

-- What the CASTER did, for the victimless cast line. Same one-word rule as VERBS. Anything unlisted
-- falls back to the ability's own name (resolved by the controller, which holds the catalog).
local CAST_VERBS: { [string]: string } = {
	BalloonBoost = "ballooned",
	BEWARE = "walled",
	BlackHole = "summoned",
	BoxingGlove = "swung",
	CloneCar = "cloned",
	CutTheBrakes = "sabotaged",
	DiscoFever = "partied",
	DiveStomp = "dove",
	Earthquake = "shook",
	FreakyFriday = "swapped",
	FrostBlast = "chilled",
	FrostNova = "frosted",
	GiantMode = "supersized",
	HomingSwarm = "swarmed",
	IceLance = "hurled",
	Invisibility = "vanished",
	Jump = "hopped",
	Magnetizer = "magnetized",
	MiniMode = "shrank",
	NitroBoost = "boosted",
	OilSpill = "spilled",
	Rocket = "armed",
	Shatterwave = "shattered",
	Shield = "shielded",
	Shockwave = "blasted",
	SlimeThrow = "flung",
	SmokeScreen = "smoked",
	SpikeStrip = "spiked",
	TNTDrop = "lobbed",
	TripMine = "mined",
	UFO = "beamed",
	Crash = "crashed",
}

function ActionFeed.isWreck(abilityId: string): boolean
	return abilityId == ActionFeed.WRECK or abilityId == ActionFeed.CRASH
end

function ActionFeed.verb(abilityId: string, skinId: string?): string
	if skinId then
		local skinned = SKIN_VERBS[skinId]
		if skinned then
			return skinned
		end
	end
	return VERBS[abilityId] or "hit"
end

-- nil = unlisted; the caller names the ability instead.
function ActionFeed.castVerb(abilityId: string, skinId: string?): string?
	if skinId and SKIN_VERBS[skinId] then
		return SKIN_VERBS[skinId]
	end
	return CAST_VERBS[abilityId]
end

local lastSeen: { [string]: number } = {}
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

-- One line per victim: an AoE that swept up five racers names all five, one after another, rather
-- than heading the line with one of them and a "+4" tail nobody can read a name out of.
-- victimId 0 = the victimless CAST line, which the caster themself never receives.
local function emit(casterId: number, victimId: number, abilityId: string, toCaster: boolean?)
	local event = remote(ActionFeed.EVENT)
	if not event then
		return
	end
	local layer = layerFor(casterId)
	-- The skin the caster actually cast with, so the line names what everyone saw ("TORNADO", not
	-- "BLACK HOLE"). Read here rather than trusted from the report.
	local skinId = Karts.getSkin(Karts.findByOwner(casterId), abilityId)
	local casterName = nameFor(casterId)
	local victimName = if victimId ~= 0 then nameFor(victimId) else ""
	for _, viewer in Players:GetPlayers() do
		if victimId == 0 and viewer.UserId == casterId and not toCaster then
			continue
		end
		if MatchLayer.hears(layer, MatchLayer.viewLayer(viewer)) then
			event:FireClient(viewer, casterId, casterName, victimId, victimName, abilityId, skinId)
		end
	end
end

-- Server-side "an ability landed on someone" subscribers (the garage stat sheet). The per-victim
-- dedupe above has already run by then, so a listener sees one call per landing.
local hitListeners: { (number, number, string) -> () } = {}

function ActionFeed.onHit(fn: (casterId: number, victimId: number, abilityId: string) -> ())
	assert(IS_SERVER, "ActionFeed.onHit is server-only")
	table.insert(hitListeners, fn)
end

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

-- Server only: a cast went out. Everyone racing alongside sees it — a shield, a boost or an
-- invisibility affects nobody but is exactly the thing you need to know went up — EXCEPT the caster,
-- who watched themself do it. The landings it goes on to produce are their own lines, so an offensive
-- ability reads as the cast and then as each hit.
-- It also opens the cast's victim set, which is what makes a sustained ability name each racer it
-- catches exactly once (see `namedByCast`).
function ActionFeed.reportCast(casterId: number?, abilityId: string?)
	if not IS_SERVER then
		return
	end
	if type(casterId) ~= "number" or type(abilityId) ~= "string" or abilityId == "" then
		return
	end
	namedByCast[`{casterId}!{abilityId}`] = {}
	emit(casterId, 0, abilityId)
end

-- Server only: a kart wrecked. Credited to the kart that last hit it, else a one-headshot CRASHED line
-- naming the victim. Everyone on the layer sees it, victim and attacker included; never an ability hit.
function ActionFeed.reportWreck(victimId: number?, attackerId: number?)
	if not IS_SERVER or type(victimId) ~= "number" then
		return
	end
	if type(attackerId) == "number" and attackerId ~= victimId then
		if fresh(`{attackerId}>{victimId}>{ActionFeed.WRECK}`) then
			emit(attackerId, victimId, ActionFeed.WRECK)
		end
	elseif fresh(`{victimId}>0>{ActionFeed.CRASH}`) then
		emit(victimId, 0, ActionFeed.CRASH, true)
	end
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
		-- A cast's victim set is only ever replaced by that caster's NEXT cast, so a leaver's sets
		-- (one per ability they used) had nothing left to retire them.
		local prefix = `{player.UserId}!`
		for key in namedByCast do
			if string.sub(key, 1, #prefix) == prefix then
				namedByCast[key] = nil
			end
		end
	end)
end

return ActionFeed
