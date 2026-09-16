--@title: MatchStreaming
--[[@description:
	Single owner of per-player kart replication under StreamingEnabled. Karts are PersistentPerPlayer,
	so a match's karts only reach a player who is explicitly pinned to them. Each player perceives ONE
	layer — their own match (MatchId) while racing, the match they spectate (ViewMatchId) in the lobby,
	else the lobby ("") — and we pin every kart on that layer to them + point ReplicationFocus there so
	the surrounding track streams in too. Reconciles whenever a player's layer changes and re-pins live
	as karts spawn, so racers see their whole grid and spectators never miss a late-spawned kart.

	Lobby karts ("") are left on normal distance streaming (lobby players are co-located, so pinning
	everyone to everyone would just waste bandwidth). SpectateService only sets ViewMatchId; this
	enforces the actual streaming.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local MatchLayer = require(Shared.MatchLayer)
local MatchScene = require(Shared.MatchScene)
-- The sim's own position table, not KartService: this file is on KartService's require path.
local KartRegistry = require(game:GetService("ServerScriptService").Services.KartService.Registry)
local KartPlacement = require(Shared.Kart.Util.KartPlacement)
local GunnerConfig = require(ReplicatedStorage.Config.GunnerConfig)

local MatchStreaming = {}

local pinnedLayer: { [Player]: string } = {}
local pinnedKarts: { [Player]: { [Model]: true } } = {}
-- Models that belong to a layer but are not karts -- today the per-match flag marshal copy a SHARED
-- arena hands out. They ride the same pin path, so a spectator sees them for the same reason a racer
-- does, instead of the caller pinning its own member list and missing everyone else.
local layerExtras: { [string]: { [Model]: true } } = {}

-- DIAGNOSTICS. Own switch (workspace attribute `Kart_StreamLog`), deliberately NOT behind
-- DebugFlags/LogVerbose: that arms every Kart_* flag at once and buries this under the pose spam.
-- `MatchStreaming.dump()` prints the whole picture on demand and is the fast way to answer
-- "why can't I see that player" -- it lists every kart, its layer, and who it is pinned to.
local LOG_ATTR = "Kart_StreamLog"

local function logging(): boolean
	return workspace:GetAttribute(LOG_ATTR) == true
end

local function slog(fmt: string, ...: any)
	if logging() then
		print("[MatchStreaming] " .. string.format(fmt, ...))
	end
end

-- A STREAMING FAULT IS SILENT BY CONSTRUCTION: the player sees an empty world and the server sees
-- nothing at all -- which is why the only signal for months was a bug report. These always speak (not
-- behind Kart_StreamLog), latched one line per player per fault so a stuck state names itself once
-- rather than four times a second, and say so again when it clears.
--
-- Only a fault that OUTLASTS the grace window speaks. A focus gap around a spawn heals on the very
-- next audit tick and refocus fixes it either way, so a line per transient was 78k log entries a day
-- whose recovery line always followed -- which buried the stuck ones this exists to surface.
local faulted: { [Player]: string } = {}
local kartlessSince: { [Player]: number } = {}
local strayFocusSince: { [Player]: number } = {}
local STRAY_FOCUS_GRACE = 3

local function streamFault(player: Player, why: string)
	if faulted[player] == why then
		return
	end
	faulted[player] = why
	warn(string.format("[MatchStreaming] %s is streaming nothing: %s. MatchStreaming.dump() for the full picture.",
		player.Name, why))
end

local function streamOk(player: Player)
	if faulted[player] then
		warn(string.format("[MatchStreaming] %s: streaming focus recovered (was: %s)", player.Name, faulted[player]))
		faulted[player] = nil
	end
end

-- Racing wins over spectating (you can't spectate while in your own match), so a stale ViewMatchId
-- never overrides the match you're actually in.
local function perceivedLayer(player: Player): string
	local mid = player:GetAttribute(MatchLayer.KART_ATTR)
	if typeof(mid) == "string" and mid ~= "" then
		return mid
	end
	local view = player:GetAttribute(MatchLayer.VIEW_ATTR)
	if typeof(view) == "string" and view ~= "" then
		return view
	end
	return ""
end

local function pinKart(player: Player, kart: Model)
	local set = pinnedKarts[player]
	if not set then
		set = {}
		pinnedKarts[player] = set
	end
	if not set[kart] then
		pcall(function()
			kart:AddPersistentPlayer(player)
		end)
		set[kart] = true
	end
end

-- Assigned once focusParts exists, below: the parts built for one player belong to the layer they are
-- leaving.
local releaseFocusParts: ((Player) -> ())? = nil

local function unpinAll(player: Player)
	local set = pinnedKarts[player]
	if set then
		for kart in set do
			if kart.Parent then
				pcall(function()
					kart:RemovePersistentPlayer(player)
				end)
			end
		end
		pinnedKarts[player] = nil
	end
	pinnedLayer[player] = nil
	faulted[player] = nil
	kartlessSince[player] = nil
	strayFocusSince[player] = nil
	-- ONLY WHEN THERE IS A BODY TO FALL BACK TO. `nil` does not mean "no focus", it means "use the
	-- character's root" -- and a player whose rider is drawn (PlayerRider) has no character at all, so
	-- clearing it leaves the client with no streaming anchor and the world simply never arrives. Hold
	-- the last focus until a character exists to take over; CharacterAdded below hands it back.
	if player.Character then
		player.ReplicationFocus = nil
	end
	-- After the focus is handed back, so a part this player is still streaming around survives the call.
	if releaseFocusParts then
		releaseFocusParts(player)
	end
end

-- Where a bot-only race actually is. The server kart models are parked away from the arena, so the
-- focus rides an invisible part that follows the field off BotDriver's sim state (~1 Hz), one part
-- per layer -- the only match-owned instance that stands on a shared arena at all.
local Import = require(script:FindFirstAncestor("Services").Import)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

-- Keyed, not one-per-layer: a bot-only layer gets a single part riding the field, while a racer whose
-- rider is DRAWN gets one of their own riding their kart's sim position (their kart is parked, so
-- there is no Body to focus). `at` is how each key re-answers "where is this now".
type Focus = { part: BasePart, layer: string, at: () -> Vector3?, slow: boolean, owner: number?,
	last: Vector3?, lastAt: number? }

local focusParts: { [string]: Focus } = {}
local focusMoverRunning = false

-- The mover's tick. A player focus follows a kart at racing speed and must not lag its own streaming
-- radius; a layer focus is a whole field's centre and moves slowly, so it keeps its original ~1s.
local FOCUS_TICK = 0.25
local SLOW_EVERY = 4

-- The focus sat ON the kart, so the track was requested at the moment we arrived on it. Lead it by the
-- distance actually being travelled, capped to StreamingMinRadius so the kart stays in the 64-stud sphere.
local LEAD_SECONDS = 1
local LEAD_MAX = 64
local JUMP_SPEED = 400

local function leadPosition(entry: Focus, pos: Vector3, now: number): Vector3
	local last, lastAt = entry.last, entry.lastAt
	entry.last, entry.lastAt = pos, now
	if not (last and lastAt) then
		return pos
	end
	local step = pos - (last :: Vector3)
	local dt = now - (lastAt :: number)
	local dist = step.Magnitude
	-- A rescue or grid teleport is not travel, and leading off one aims at nothing.
	if dt <= 0 or dist < 0.1 or dist / dt > JUMP_SPEED then
		return pos
	end
	return pos + step.Unit * math.min(dist / dt * LEAD_SECONDS, LEAD_MAX)
end

local function fieldPosition(layer: string, watched: number?): Vector3?
	-- Lazy: BotDriver requires MatchStreaming (registerLayerModel), so requiring it at the top of
	-- this file would be a cycle.
	local ok, BotDriver = pcall(Import, "BotDriver")
	if not ok or not BotDriver or not BotDriver.fieldPosition then
		return nil
	end
	return BotDriver.fieldPosition(layer, watched)
end

local function focusPart(key: string, layer: string, position: Vector3, at: () -> Vector3?, slow: boolean,
	owner: number?): BasePart
	local entry = focusParts[key]
	if not (entry and entry.part.Parent) then
		local part = Instance.new("Part")
		part.Name = "_Focus_" .. key
		part.Anchored = true
		part.CanCollide = false
		part.CanQuery = false
		part.CanTouch = false
		part.Transparency = 1
		part.Size = Vector3.one
		part.Parent = workspace
		entry = { part = part, layer = layer, at = at, slow = slow, owner = owner }
		focusParts[key] = entry
	end
	entry.at = at
	-- Re-seeded to a fresh anchor: the old sample is not a step, so take the lead from the next tick.
	entry.last, entry.lastAt = nil, nil
	entry.part.CFrame = CFrame.new(position)
	return entry.part
end

local function layerFocusPart(layer: string, position: Vector3): BasePart
	return focusPart(layer, layer, position, function()
		return fieldPosition(layer, nil)
	end, true)
end

-- A driver's focus. Their sim position is the only live answer: the server never moves a kart's Body.
local function playerFocusPart(player: Player, layer: string, position: Vector3): BasePart
	local userId = player.UserId
	return focusPart(`{layer}#{userId}`, layer, position, function()
		return KartRegistry.positionByUserId(userId)
	end, false, userId)
end

local function rideFocusPart(player: Player, layer: string, driverId: number, position: Vector3): BasePart
	return focusPart(`{layer}@ride{player.UserId}`, layer, position, function()
		return KartRegistry.positionByUserId(driverId)
	end, false, player.UserId)
end

-- WHERE THE MATCH IS, for someone who owns no kart on it. Every human kart on a layer can be parked at
-- once (drawn riders), so there is no Body to focus and BotDriver.fieldPosition only knows bots -- on a
-- bot-free grid the spectator got no focus at all, their pinned karts arrived (PersistentPerPlayer
-- ignores distance) and the map they are standing over never streamed in. The sim's own position is
-- the answer, with the kart's SnapPosition stamp behind it for one not in the registry yet.
local function watchedPosition(player: Player, layer: string): Vector3?
	local watched = player:GetAttribute(MatchLayer.VIEW_KART_ATTR)
	local watchedId = if typeof(watched) == "number" and watched ~= 0 then watched else nil
	if watchedId then
		local at = KartRegistry.positionByUserId(watchedId)
		if at then
			return at
		end
	end
	local pinned = pinnedKarts[player]
	for kart in pinned or {} do
		if kart.Parent and MatchLayer.kartLayer(kart) == layer then
			local at = KartRegistry.positionByModel(kart) or KartPlacement.position(kart)
			if at then
				return at
			end
		end
	end
	return fieldPosition(layer, watchedId)
end

-- Re-read each tick rather than re-aimed by refocus: cycling targets has to follow, and the racer being
-- watched can leave mid-race.
local function spectatorFocusPart(player: Player, layer: string, position: Vector3): BasePart
	return focusPart(`{layer}@{player.UserId}`, layer, position, function()
		return watchedPosition(player, layer)
	end, false, player.UserId)
end

-- Someone is still streaming AROUND this part. Destroying it would drop them to no focus at all --
-- which is not the same as the character fallback, because a drawn rider has no character.
local function focusedBySomeone(part: BasePart): boolean
	for _, p in Players:GetPlayers() do
		if p.ReplicationFocus == part then
			return true
		end
	end
	return false
end

releaseFocusParts = function(player: Player)
	for key, entry in focusParts do
		-- One still holding their focus is left alone; the mover reaps it once they have an anchor again.
		if entry.owner == player.UserId and not focusedBySomeone(entry.part) then
			entry.part:Destroy()
			focusParts[key] = nil
		end
	end
end

local function anyPinnedTo(layer: string): boolean
	for _, l in pinnedLayer do
		if l == layer then
			return true
		end
	end
	return false
end

-- Assigned once refocus exists, below. The audit rides this loop rather than adding one of its own.
local auditStrayFocus: ((tick: number) -> boolean)? = nil

local function ensureFocusMover()
	if focusMoverRunning then
		return
	end
	focusMoverRunning = true
	task.spawn(function()
		local tick = 0
		while true do
			task.wait(FOCUS_TICK)
			tick += 1
			local live = false
			for key, entry in focusParts do
				if anyPinnedTo(entry.layer) then
					live = true
					if not (entry.slow and tick % SLOW_EVERY ~= 0) then
						local pos = entry.at()
						if pos and entry.part.Parent then
							entry.part.CFrame = CFrame.new(leadPosition(entry, pos, os.clock()))
						end
					end
				elseif not focusedBySomeone(entry.part) then
					entry.part:Destroy()
					focusParts[key] = nil
				end
			end
			local pinnedLive = if auditStrayFocus then auditStrayFocus(tick) else false
			if not live and not pinnedLive and next(focusParts) == nil then
				focusMoverRunning = false
				break
			end
		end
	end)
end

-- Where the track should stream in for this player: their own kart, else the racer they're actually
-- watching, else any pinned kart as a seed. The watched racer matters because a spectator cycling
-- targets never changes layer -- focusing the layer's first kart leaves the camera looking at
-- unstreamed ground once the two drift apart.
local function refocus(player: Player)
	local layer = pinnedLayer[player]
	if not layer then
		return
	end
	-- A gunner's body is welded to their driver's kart Body, which the server never moves (and parks).
	local driverId = player:GetAttribute(GunnerConfig.RiderAttr)
	if typeof(driverId) == "number" then
		local driverKart = MatchScene.findByOwner(driverId)
		local seed = if driverKart and MatchLayer.kartLayer(driverKart) == layer
			then KartRegistry.positionByUserId(driverId) or KartPlacement.position(driverKart)
			else nil
		if seed then
			player.ReplicationFocus = rideFocusPart(player, layer, driverId, seed)
			ensureFocusMover()
			return
		end
	end
	-- Layer "" is the lobby, where distance streaming around the character is the whole answer -- UNLESS
	-- there is no character. PlayerRider.stow takes the body away for any seated kart, not just a match
	-- one (/cruise), and a nil focus then does not mean "follow the body", it means no streaming anchor
	-- at all: the world simply never arrives.
	if layer == "" and player.Character then
		return
	end
	-- NEVER OFF A BODY THAT IS STANDING SOMEWHERE ELSE. ReplicationFocus is a single slot, so pointing
	-- it at the arena moves the streaming centre 100k studs off a racer who is still in the lobby --
	-- their floor streams out and they fall through it. A spectator asked to look at the match and gets
	-- the focus regardless; a racer with a body has Match's ADDITIVE grid focus instead.
	if player.Character and player:GetAttribute(MatchLayer.VIEW_ATTR) ~= layer then
		slog("%s keeps character streaming: still has a body and is not spectating %q", player.Name, layer)
		return
	end
	-- Sim positions only, never a kart Body: the server never moves one, so it streams the spawn point.
	local focus: BasePart? = nil
	local ownKart = MatchScene.findByOwner(player.UserId)
	if ownKart and MatchLayer.kartLayer(ownKart) == layer then
		-- PoseOrigin as the seed: this runs off the kart's own ChildAdded, which can beat
		-- KartRegistry.register by a frame, and a focus we decline to create here is never asked for
		-- again. The mover takes over from the sim the moment it has an answer.
		local seed = KartRegistry.positionByUserId(player.UserId) or KartPlacement.position(ownKart)
		if seed then
			focus = playerFocusPart(player, layer, seed)
			ensureFocusMover()
		end
	end
	if not focus and player:GetAttribute(MatchLayer.VIEW_ATTR) == layer then
		local seed = watchedPosition(player, layer)
		if seed then
			focus = spectatorFocusPart(player, layer, seed)
			ensureFocusMover()
		end
	end
	if not focus then
		local watched = player:GetAttribute(MatchLayer.VIEW_KART_ATTR)
		local pos = fieldPosition(layer, if typeof(watched) == "number" and watched ~= 0 then watched else nil)
		if pos then
			focus = layerFocusPart(layer, pos)
			ensureFocusMover()
		end
	end
	if not focus then
		slog("%s: nothing to focus on layer %q yet", player.Name, layer)
		return
	end
	player.ReplicationFocus = focus
end

-- A racer with no body has ReplicationFocus as their ONLY streaming anchor, and the two ways it goes
-- wrong are both silent and both unrecoverable: nil streams NOTHING (confirmed engine behaviour -- the
-- property is server-set and there is no character to fall back to), and a focus left on their own
-- kart's Body streams the parking lot PlayerRider.park sent it to. Either reads to the player as the
-- track vanishing under a kart that then falls forever, while the server logs nothing at all. So audit
-- it and put them back. Returns whether anyone is pinned, which keeps the mover alive for a match whose
-- racers are all welded (no focus parts of their own).
local STRAY_FOCUS_STUDS = 2000
local AUDIT_EVERY = 4
local KARTLESS_GRACE = 5

auditStrayFocus = function(tick: number): boolean
	local anyPinned = false
	for _, p in Players:GetPlayers() do
		local layer = pinnedLayer[p]
		if not (layer and MatchLayer.hasOwnWorld(layer)) then
			continue
		end
		anyPinned = true
		if p.Character or tick % AUDIT_EVERY ~= 0 then
			continue
		end
		-- The beat between stowMembers and spawnGrid is normal and refocus has nothing better to offer,
		-- so give it a grace window -- but a stowed racer with no kart PAST it is stranded with no body,
		-- no kart and no anchor, and that has to speak.
		local ownKart = MatchScene.findByOwner(p.UserId)
		if not (ownKart and MatchLayer.kartLayer(ownKart) == layer) then
			local since = kartlessSince[p]
			if not since then
				kartlessSince[p] = os.clock()
			elseif os.clock() - since > KARTLESS_GRACE then
				streamFault(p, string.format("stowed on layer %q with no kart of their own", layer))
			end
			continue
		end
		kartlessSince[p] = nil
		local focus = p.ReplicationFocus
		local body = if focus and focus:IsA("BasePart") then focus :: BasePart else nil
		local at = KartRegistry.positionByUserId(p.UserId)
		local stray = body == nil
			or KartPlacement.isParked(body.Parent)
			or (at ~= nil and (body.Position - at).Magnitude > STRAY_FOCUS_STUDS)
		if stray then
			-- Fix it first: refocus every tick, whether or not the gap has lasted long enough to speak.
			refocus(p)
			local since = strayFocusSince[p]
			if not since then
				strayFocusSince[p] = os.clock()
			elseif os.clock() - since > STRAY_FOCUS_GRACE then
				local reason = if body == nil then "they have no focus at all"
					elseif KartPlacement.isParked(body.Parent) then "it is their own parked kart Body"
					else "it is too far from their kart"
				streamFault(p, string.format("focus %s: %s", focus and focus:GetFullName() or "nil", reason))
			end
		else
			strayFocusSince[p] = nil
			streamOk(p)
		end
	end
	return anyPinned
end

-- Pin every kart on the player's perceived match layer + focus replication there. Pinning is a no-op
-- while the layer is unchanged, but the focus is re-evaluated every call (the spectate target moves
-- within a layer); lobby ("") is skipped (distance streaming covers co-located lobby karts).
local function reconcile(player: Player)
	local layer = perceivedLayer(player)
	if pinnedLayer[player] == layer then
		refocus(player)
		return
	end
	local leaving = pinnedLayer[player]
	unpinAll(player)
	pinnedLayer[player] = layer
	-- hasOwnWorld, not isMatch: TRAINING is a place of its own 1900 studs from the lobby, and a drawn
	-- rider there is as dependent on a live focus as a racer is. Excluding it is why every streaming
	-- fault in training was silent -- the audit below never looked at one.
	if MatchLayer.hasOwnWorld(layer) then
		ensureFocusMover() -- so the stray-focus audit runs even for a grid with no focus parts on it
	end
	-- Re-pin the player's own kart(s) first -- unpinAll just dropped them, and they must survive
	-- every layer change (a trainee's kart lives on layer "").
	for _, kart in MatchScene.eachKart() do
		if kart:GetAttribute("OwnerUserId") == player.UserId then
			pinKart(player, kart)
		end
	end
	if layer == "" then
		-- COMING HOME. unpinAll just dropped the focus that has been 100k studs away all match, so the
		-- lobby has to be rebuilt from distance streaming while the player is already standing in it --
		-- which is the hole they watch themselves fall through. Ask for it up front instead. Racers get
		-- this again from returnToLobby; a SPECTATOR is on no roster, so this is the only ask they get.
		if MatchLayer.isMatch(leaving) then
			Import("LobbySpawnService").prefetchHome(player)
		end
		-- NOTHING IS PINNED HERE, and karts are PersistentPerPlayer (Lifecycle/Spawn) -- a mode that is
		-- NOT distance-streamed: such a model reaches only players passed to AddPersistentPlayer. So a
		-- kart left on the free-roam layer replicates to nobody at all, which is exactly what "I can't
		-- see other players in training" looks like. Logged rather than silently fixed, because the
		-- intended answer might instead be that free-roam karts should not be PersistentPerPlayer.
		slog("%s -> layer '' (free-roam): pinning SKIPPED; free-roam karts replicate to nobody", player.Name)
		return
	end
	local folder = MatchScene.kartsFolder(layer)
	if not folder then
		slog("%s -> layer %q but MatchScene.kartsFolder(%q) is nil; nothing to pin", player.Name, layer, layer)
		return
	end
	local n = 0
	for _, k in folder:GetChildren() do
		if k:IsA("Model") then
			pinKart(player, k)
			n += 1
		end
	end
	local extras = layerExtras[layer]
	if extras then
		for m in extras do
			pinKart(player, m)
		end
	end
	slog("%s -> layer %q: pinned %d kart(s)", player.Name, layer, n)
	refocus(player)
end

-- Register/forget a non-kart model owned by `layer`. Registering pins it to everyone already there,
-- the same way a kart spawning mid-race does.
function MatchStreaming.registerLayerModel(layer: string, model: Model)
	if not MatchLayer.isMatch(layer) then
		return
	end
	local set = layerExtras[layer]
	if not set then
		set = {}
		layerExtras[layer] = set
	end
	if not set[model] then
		set[model] = true
		-- Self-cleaning: callers destroy these on paths of their own (a collected volt bolt, a swept
		-- finale, a match teardown) and none of them should have to remember the registry.
		model.Destroying:Once(function()
			MatchStreaming.unregisterLayerModel(layer, model)
		end)
	end
	for _, p in Players:GetPlayers() do
		if pinnedLayer[p] == layer then
			pinKart(p, model)
		end
	end
end

function MatchStreaming.unregisterLayerModel(layer: string, model: Model)
	local set = layerExtras[layer]
	if not set then
		return
	end
	set[model] = nil
	if next(set) == nil then
		layerExtras[layer] = nil
	end
end

-- A kart streamed in / spawned: pin it to everyone already on its layer (covers bots spawned mid-race
-- and respawns that a one-shot reconcile would have missed).
-- YOUR OWN KART ALWAYS REACHES YOU. It is PersistentPerPlayer like every kart, and on the
-- free-roam/training layer nothing else pins it -- delivery hung entirely on region streaming
-- timing, which is exactly the intermittent "in training but my kart never arrived" failure.
local function pinToOwner(kart: Model)
	local owner = kart:GetAttribute("OwnerUserId")
	if typeof(owner) ~= "number" or owner <= 0 then
		return
	end
	local player = Players:GetPlayerByUserId(owner)
	if player then
		pinKart(player, kart)
	end
end

-- The rider stamp lands AFTER the kart is parented (Lifecycle/Spawn seats and parks it on the next
-- lines), and the park pivots the Body 150k studs out. Anyone who focused that Body in the refocus
-- below is then streaming the parking lot, so re-ask the moment the stamp says the Body has stopped
-- being honest.
local riderConns: { [Model]: RBXScriptConnection } = {}

local function refocusLayer(layer: string)
	for _, p in Players:GetPlayers() do
		if pinnedLayer[p] == layer then
			refocus(p)
		end
	end
end

local function onKartAdded(kart: Model)
	if not kart:IsA("Model") then
		return
	end
	pinToOwner(kart)
	if not riderConns[kart] then
		riderConns[kart] = kart:GetAttributeChangedSignal(KartPlacement.RIDER_ATTR):Connect(function()
			refocusLayer(MatchLayer.kartLayer(kart))
		end)
	end
	local layer = MatchLayer.kartLayer(kart)
	if layer == "" then
		slog("kart %s spawned on layer '' -- PersistentPerPlayer; pinned to its owner only",
			kart:GetFullName())
		return
	end
	local pinned = 0
	for _, p in Players:GetPlayers() do
		if pinnedLayer[p] == layer then
			pinned += 1
			pinKart(p, kart)
			-- Covers a reconcile that ran before any kart on this layer existed (a racer whose own kart
			-- spawns after their MatchId is set) and a spectate target that only just streamed in.
			refocus(p)
		end
	end
	slog("kart %s spawned on layer %q: pinned to %d player(s)", kart.Name, layer, pinned)
end

-- One player's streaming state, the line dump() prints. Exported so a fault found elsewhere can say
-- WHY in its own warning instead of needing someone at a console while it happens.
function MatchStreaming.describe(p: Player): string
	local set = pinnedKarts[p]
	local n = 0
	if set then
		for _ in set do
			n += 1
		end
	end
	local line = string.format(
		"%s  MatchId=%q ViewMatchId=%q perceived=%q pinnedLayer=%q pinnedKarts=%d focus=%s",
		p.Name,
		tostring(p:GetAttribute(MatchLayer.KART_ATTR)),
		tostring(p:GetAttribute(MatchLayer.VIEW_ATTR)),
		perceivedLayer(p),
		tostring(pinnedLayer[p]),
		n,
		p.ReplicationFocus and p.ReplicationFocus:GetFullName() or "nil"
	)
	if perceivedLayer(p) ~= (pinnedLayer[p] or "") then
		line ..= string.format("\n    ^ MISMATCH: perceived %q but pinned for %q -- reconcile has not caught up",
			perceivedLayer(p), tostring(pinnedLayer[p]))
	end
	return line
end

-- One-shot picture of who can see what. Call from the server console (or an admin command) the moment
-- a kart is missing: it is the difference between "the model never replicated" and "it replicated and
-- the client is not drawing it", which are different bugs in different files.
function MatchStreaming.dump(): string
	local lines: { string } = { "=== MatchStreaming ===" }
	for _, p in Players:GetPlayers() do
		table.insert(lines, "  " .. MatchStreaming.describe(p))
	end
	for _, kart in MatchScene.eachKart() do
		local viewers: { string } = {}
		for p, set in pinnedKarts do
			if set[kart] then
				table.insert(viewers, p.Name)
			end
		end
		table.insert(lines, string.format(
			"  KART %s  layer=%q mode=%s owner=%s -> visible to: %s",
			kart.Name,
			MatchLayer.kartLayer(kart),
			kart.ModelStreamingMode.Name,
			tostring(kart:GetAttribute("OwnerUserId")),
			#viewers > 0 and table.concat(viewers, ", ") or "NOBODY"
		))
	end
	local out = table.concat(lines, "\n")
	print(out)
	return out
end

local function onKartRemoved(kart: Model)
	local conn = riderConns[kart]
	if conn then
		conn:Disconnect()
		riderConns[kart] = nil
	end
	for _, set in pinnedKarts do
		set[kart] = nil
	end
end

local function bindPlayer(player: Player)
	reconcile(player)
	PlayerConns.track(player, player:GetAttributeChangedSignal(MatchLayer.KART_ATTR):Connect(function()
		reconcile(player)
	end))
	PlayerConns.track(player, player:GetAttributeChangedSignal(MatchLayer.VIEW_ATTR):Connect(function()
		reconcile(player)
	end))
	PlayerConns.track(player, player:GetAttributeChangedSignal(MatchLayer.VIEW_KART_ATTR):Connect(function()
		refocus(player)
	end))
	PlayerConns.track(player, player:GetAttributeChangedSignal(GunnerConfig.RiderAttr):Connect(function()
		if player.Character and player:GetAttribute(GunnerConfig.RiderAttr) == nil then
			player.ReplicationFocus = nil
		end
		refocus(player)
	end))
	-- THE BODY LEAVING CHANGES THE ANSWER AS MUCH AS THE BODY ARRIVING, and only arriving was watched.
	-- PlayerRider.stow does `player.Character = nil`, which fires no CharacterRemoving -- so a stowed
	-- racer was left exactly as refocus had last decided FOR someone with a body: focus nil, meaning
	-- "follow the character", of which there is now none. They streamed nothing until something else
	-- happened to call refocus. The property signal covers both edges; CharacterAdded covered one.
	PlayerConns.track(player, player:GetPropertyChangedSignal("Character"):Connect(function()
		-- A body is ALWAYS a valid anchor, so hand streaming straight back to it -- that is what `nil`
		-- means -- including a restore that lands while still on the layer, where a stale focus part would
		-- otherwise hold streaming at the arena while the body stands in the lobby. refocus then re-takes
		-- the slot only for a spectator, who asked to look somewhere other than their own feet.
		if player.Character then
			player.ReplicationFocus = nil
		end
		refocus(player)
	end))
end

function MatchStreaming:Init() end

function MatchStreaming:Start()
	MatchScene.observeKarts(onKartAdded, onKartRemoved)
	for _, p in Players:GetPlayers() do
		bindPlayer(p)
	end
	Players.PlayerAdded:Connect(bindPlayer)
	Players.PlayerRemoving:Connect(unpinAll)
end

return MatchStreaming
