--@title: TrainingService
--[[@description:
	Lobby training area. Walking into the TpTraining trigger spawns the player into
	the training area on their equipped kart with driving + abilities enabled (the
	racing gate reads the InTraining player attribute this service stamps). They
	leave via the client Leave button / M key, which despawns the kart and returns
	them to the lobby spawn.

	The same rules can be handed out ANYWHERE via `cruise` (the staff /cruise command): a kart
	under you, driving on and abilities live while you stand in the lobby. Same state, same exit.

	Remotes:
		TrainingState (S->C) inTraining: boolean   -- toggles the client leave HUD
		TrainingLeave (C->S)                        -- request to exit training
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Scripts
local Services = ServerScriptService.Services

local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local MatchLayer = require(Shared.MatchLayer)
local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)
local Zones = require(Shared.Zones)
local KartService = require(Services.KartService.Main)
local Import = require(script:FindFirstAncestor("Services").Import)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local DataService = Import("DataService")
local LobbySpawnService = Import("LobbySpawnService")
local TrainingDisplay = Import("TrainingDisplay")
local ZoneService = Import("ZoneService")

local TP_PART_NAME = "TpTraining"
local GOBACK_PART_NAME = "KartToGoBack"
local SPAWN_PART_NAME = "TrainingSpawn"

-- An exit in flight (the cover yields before InTraining clears) and when each player arrived. The gate
-- is a PASSABLE 46x65x89 volume whose face is 30 studs from slot 0, so an arrival still settling can be
-- pushed into it with no input from the player at all.
local leaving: { [Player]: true } = {}
local enteredAt: { [Player]: number } = {}
local ENTRY_GRACE = 2

-- PLACEMENT TRACE (Kart_TrainingLog): says which floor a rebuild chose and why. The rescue path warns
-- on its own now, so this is only for chasing a placement that is wrong without being a rescue.
local function tlog(fmt: string, ...: any)
	if workspace:GetAttribute("Kart_TrainingLog") == true then
		print("[Training] " .. string.format(fmt, ...))
	end
end
-- The training area is ~1800 studs from the pad and a thousand-odd parts on plain distance streaming,
-- so at the moment the pad is touched the client holds NONE of it. Seat them there before it arrives
-- and the kart's client-side integrator ground-snaps against geometry that does not exist yet -- it
-- drops, or the physics pause holds them in the dark, and either reads as "training didn't spawn me".
-- Every other long teleport in this game already prefetches: the match grid (Match.PREFETCH_TIMEOUT),
-- the lobby landing (LobbySpawnService), the garage (GarageStreaming). This one waited on a fade lead,
-- which measures nothing about the player's connection -- and so it only ever failed for someone else.
-- Bounded, because a client that never finishes still has to be let in.
local PREFETCH_TIMEOUT = 6
-- A character that is a frame away from being ready is not a refusal. Covers a respawn, and the
-- in-place reset a match teardown runs, landing inside the (now seconds-long) entry window.
local CHARACTER_WAIT = 3
local ENTER_DEBOUNCE = 1.5
-- What a FAILED attempt costs instead of the full debounce. `.Touched` fires on contact, not
-- continuously, so a player standing still on the pad after one failure may never generate another
-- event -- holding the pad shut for 1.5s on top of that turns a transient miss into "the pad is dead
-- until I step off and back on". Long enough that a deterministic failure still can't spin.
local ENTER_RETRY_GAP = 0.35
local LOBBY_SPAWN_NAMES = { "LobbySpawnLocation", "SpawnLocation" }

local TrainingService = {}

-- Both cost a full kart teardown/rebuild, so they are priced for a human pressing a button, not for
-- the garage: an equip the player watches happen is one event.
local leaveRate = RateLimit.New(2)
local switchRate = RateLimit.New(2)

local lastEnterAttempt: { [Player]: number } = {}
-- Entries in flight. The prefetch below runs BEFORE the player is flagged InTraining -- deliberately,
-- so the cover is not raised over a player who has not moved -- which leaves a window where
-- isTraining() is still false and a second pad touch would start a whole second entry.
local entering: { [Player]: true } = {}
local trainingSpawn: BasePart? = nil
local lobbySpawn: BasePart? = nil
local goBackPart: BasePart? = nil

-- The InTraining attribute is the authority. `roster` is a cache of it, rebuilt only on a Training
-- zone transition (see Start) -- the previous parallel table was written by hand and returnToLobby,
-- which clears the attribute without going through leaveTraining, left it stale: the go-back poll
-- then kept despawning karts of players who had long since moved on to a match.
local roster: { [Player]: true } = {}

-- Free-roamers (/cruise): training players who are NOT in the training area. Tracked because every
-- rebuild path below re-places a kart on the training spawn, which for these is a teleport across the
-- map -- they get rebuilt where they are standing instead.
local cruising: { [Player]: true } = {}

local function setCruising(player: Player, on: boolean)
	cruising[player] = if on then true else nil
	player:SetAttribute(Zones.CRUISE_ATTR, if on then true else nil)
end

local function isTraining(player: Player): boolean
	return player:GetAttribute(Zones.TRAINING_ATTR) == true
end
TrainingService.isTraining = isTraining

-- Push the current training roster to the TpTraining board (shared PlayerCard prefab).
local function refreshDisplay()
	table.clear(roster)
	local ids: { number } = {}
	for _, p in Players:GetPlayers() do
		if isTraining(p) then
			roster[p] = true
			table.insert(ids, p.UserId)
		end
	end
	TrainingDisplay.apply(ids)
end

-- The marker is rotated in the place file, so Size.Y is one of its LOCAL axes, not its world height —
-- taking it as the drop distance put the floor ~8 studs under the ground.
local function worldHalfHeight(part: BasePart): number
	local cf, s = part.CFrame, part.Size
	return (math.abs(cf.RightVector.Y) * s.X + math.abs(cf.UpVector.Y) * s.Y + math.abs(cf.LookVector.Y) * s.Z) / 2
end

-- Everyone used to spawn on the exact same CFrame, so entrants past the first landed inside the pile
-- and the contact solver shoved someone into the KartToGoBack gate ~30 studs away — which reads as
-- "training is full at 5". Slots fan out to +X and behind (the gate is at -X, the drift track is open).
local SLOT_SPACING_X = 14
local SLOT_SPACING_Z = 16
local SLOTS_PER_ROW = 6
local SLOT_CLEAR = 11 -- studs from an existing kart before a slot counts as taken
local SLOT_COUNT = 36

local function slotOffset(index: number): Vector3
	local col = index % SLOTS_PER_ROW
	local row = index // SLOTS_PER_ROW
	return Vector3.new(col * SLOT_SPACING_X, 0, -row * SLOT_SPACING_Z)
end

local function slotTaken(point: Vector3): boolean
	for p in roster do
		local kart = KartService:GetKartModel(p)
		local pos = if kart then KartService:LivePositionByModel(kart) else nil
		if pos and (Vector3.new(pos.X, 0, pos.Z) - Vector3.new(point.X, 0, point.Z)).Magnitude < SLOT_CLEAR then
			return true
		end
	end
	return false
end

-- Floor CFrame of the first free slot; SpawnFor lifts the kart onto it.
local function spawnFloorCFrame(): CFrame?
	-- Re-resolved rather than trusted: Start caches it once, and a marker that was missing then (or has
	-- since been replaced by a sync) would otherwise refuse entry, or aim at a destroyed part -- whose
	-- .Position still reads perfectly well, which is how you spawn someone at a place that is gone.
	if not (trainingSpawn and trainingSpawn.Parent) then
		trainingSpawn = workspace:FindFirstChild(SPAWN_PART_NAME, true) :: BasePart?
	end
	if not trainingSpawn then
		return nil
	end
	local base = CFrame.new(trainingSpawn.Position - Vector3.new(0, worldHalfHeight(trainingSpawn), 0))
		* CFrame.Angles(0, math.pi, 0)
	for i = 0, SLOT_COUNT - 1 do
		local at = base + slotOffset(i) -- world-space: base carries a 180° spin that would mirror a local offset
		if not slotTaken(at.Position) then
			return at
		end
	end
	return base
end

-- FREE ROAM (/cruise) ---------------------------------------------------------
-- The training RULES -- a kart under you, driving on, abilities castable -- applied where the player
-- is STANDING instead of at the training spawn, so the whole lobby is the practice area. It is the
-- training state and not a new one on purpose: `InTraining` is what AbilityService's cast gate reads,
-- so leaving is the ordinary leaveTraining path and the client's Leave HUD comes along for free.

-- A kart's driving forward is the model's local -X, not its LookVector (every template measures the
-- same), so a spawn CFrame aimed along the player's facing would drop them sideways -- the quarter
-- turn is what lines the two up.
local function floorUnder(character: Model): CFrame?
	local root = character:FindFirstChild("HumanoidRootPart")
	if not (root and root:IsA("BasePart")) then
		return nil
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { character }
	local hit = workspace:Raycast((root :: BasePart).Position, Vector3.new(0, -60, 0), params)
	local ground = if hit then hit.Position else (root :: BasePart).Position - Vector3.new(0, 3, 0)
	local flat = (root :: BasePart).CFrame.LookVector * Vector3.new(1, 0, 1)
	local facing = if flat.Magnitude > 0.01 then flat.Unit else Vector3.new(0, 0, -1)
	return CFrame.lookAt(ground, ground + facing) * CFrame.Angles(0, -math.pi / 2, 0)
end

-- Level floor CFrame under the kart the player is on NOW. Position AND heading come from the sim
-- state, never from the model: the server never moves the Body, so its CFrame is still the pose it was
-- spawned in -- reading the rotation there would face a rebuilt kart back the way the player first
-- drove in. Yaw only, so a rebuild that lands while the kart is airborne or on its side doesn't hand
-- it back in that pose. `state.yaw` is seeded by Tick.initialState from the Y euler of the CFrame it
-- was spawned on, so this is the exact inverse and the heading survives the round trip.
local function kartFloor(player: Player): CFrame?
	local kart = KartService:GetKartModel(player)
	local state = if kart then KartService:LiveStateByModel(kart) else nil
	if not (kart and state and state.position) then
		return nil
	end
	local ground = state.position - Vector3.new(0, kart:GetExtentsSize().Y / 2, 0)
	return CFrame.new(ground) * CFrame.Angles(0, state.yaw or 0, 0)
end

-- Where a free-roamer's kart should be rebuilt: under the kart it is on now (the live sim position --
-- the server never moves the Body itself), falling back to the character.
function TrainingService.cruiseFloor(player: Player): CFrame?
	local kart = KartService:GetKartModel(player)
	local pos = if kart then KartService:LivePositionByModel(kart) else nil
	if kart and pos then
		local half = kart:GetExtentsSize().Y / 2
		return (kart:GetPivot() - kart:GetPivot().Position) + (pos - Vector3.new(0, half, 0))
	end
	local character = player.Character
	return if character then floorUnder(character) else nil
end

-- (ok, why) -- the caller is a chat command that has to answer on screen either way. `where` overrides
-- the spot: a caller that tore a previous cruise down first has to hand over the floor it captured
-- BEFORE that teardown, since leaving returns the character to the lobby spawn.
function TrainingService.cruise(player: Player, where: CFrame?): (boolean, string)
	local matchId = player:GetAttribute("MatchId")
	if MatchLayer.isMatch(matchId) then
		return false, "you're in a match — /cruise is a lobby thing"
	end
	local character = player.Character
	local floor = where or (character and floorUnder(character))
	if not floor then
		return false, "no character to put a kart under"
	end
	-- Before InTraining: that flip is what moves the client into the Training zone, and a client that
	-- sees the zone without the cruise flag relights the lobby for a frame.
	setCruising(player, true)
	player:SetAttribute(Zones.TRAINING_ATTR, true)
	Import("AbilityService").normalizeLoadout(player)
	if not KartService:SpawnFor(player, nil, floor) then
		player:SetAttribute(Zones.TRAINING_ATTR, nil)
		setCruising(player, false)
		return false, "kart spawn failed"
	end
	KartService.SetDriveEnabled(player, true)
	Network:FireClient("TrainingState", player, true)
	refreshDisplay()
	return true, "cruising the lobby — abilities are live"
end

function TrainingService.isCruising(player: Player): boolean
	return cruising[player] == true
end

-- Rebuild a training player's kart WHERE IT IS. Anything that respawns a LIVE kart has to come
-- through here: the garage is reachable from training, and a plain KartService.RespawnKart claims a
-- lobby pad, which drops the player outside the area they opened the garage from.
-- Under the live kart, not at the training spawn: every caller is a garage action (an equip, a skin,
-- the reconcile on the way out), and rebuilding at the entrance threw the player back across the area
-- mid-showroom -- which, seen from the garage camera, reads as a teleport with no cause. The entrance
-- slots stay as the fallback for a player with no live kart to stand on.
-- kartId nil = keep whatever they have equipped. False if they aren't in training (caller's cue to
-- fall back to a normal respawn) or there is nowhere to put the kart.
local leaveTraining: (player: Player) -> ()

local function respawnInPlace(player: Player, kartId: string?): boolean
	if not isTraining(player) then
		return false
	end
	local fromKart = kartFloor(player)
	local floor = fromKart
		or (if cruising[player] then TrainingService.cruiseFloor(player) else spawnFloorCFrame())
	tlog("respawnInPlace %s: source=%s floor=%s", player.Name,
		if fromKart then "the kart's own position" elseif cruising[player] then "cruiseFloor" else "a training slot",
		floor and string.format("(%.0f, %.0f, %.0f)", floor.Position.X, floor.Position.Y, floor.Position.Z) or "nil")
	if not floor then
		warn(`[TrainingService] no floor for {player.Name} (missing {SPAWN_PART_NAME}?); cannot rebuild in place`)
		return false
	end
	if not KartService:SpawnFor(player, kartId, floor) then
		-- The old kart is already gone by the time SpawnFor can fail, so this is a player standing in the
		-- training area on foot: the go-back gate polls for a KART, so nothing out here can see them and
		-- the area has no exit left that they can drive to. Send them home rather than leave them in a
		-- state the rest of the service does not model -- and say so, because a rebuild that failed once
		-- will fail again on the next equip.
		warn(`[TrainingService] in-place respawn failed for {player.Name} (kart={kartId or "equipped"}); returning them to the lobby`)
		leaveTraining(player)
		return false
	end
	KartService.SetDriveEnabled(player, true)
	return true
end
TrainingService.respawnInPlace = respawnInPlace

-- HOLD THE AREA, don't only ask for it once. The training ground is ~1900 studs from the lobby, so
-- none of it is resident when someone walks onto the pad, and it is ~2300 studs corner to corner --
-- more than twice StreamingTargetRadius, so it can never all be here at once either. A
-- RequestStreamAroundAsync is a ONE-SHOT that expires (see GarageStreaming, which hit this first), and
-- the prefetch below is followed by a cover fade, a character wait and a kart spawn -- seconds in which
-- the area streams straight back out. An added focus keeps the entrance resident for the whole
-- session; the kart's own ReplicationFocus (MatchStreaming) follows the player from there.
local areaFocus: { [Player]: BasePart } = {}

local function holdArea(player: Player)
	if areaFocus[player] then
		return
	end
	local anchor = trainingSpawn
	if not (anchor and anchor.Parent) then
		warn(`[TrainingService] no {SPAWN_PART_NAME} to hold the area around for {player.Name}; the`
			.. " training ground will stream on distance alone and can arrive after they are driving in it")
		return
	end
	local ok, err = pcall(function()
		player:AddReplicationFocus(anchor)
	end)
	if ok then
		areaFocus[player] = anchor
	else
		warn(`[TrainingService] AddReplicationFocus refused for {player.Name}: {err}`)
	end
end

local function releaseArea(player: Player)
	local anchor = areaFocus[player]
	if not anchor then
		return
	end
	areaFocus[player] = nil
	pcall(function()
		player:RemoveReplicationFocus(anchor)
	end)
end

-- Ask this player's client for the training area and wait, bounded, for it to land. False = they are
-- gone or no longer entering; a TIMEOUT still returns true, because a client that never finishes has
-- to be let in rather than held at the door forever.
local function awaitTrainingArea(player: Player, floor: CFrame): boolean
	local started = os.clock()
	local streamed = false
	task.spawn(function()
		local ok, err = pcall(function()
			player:RequestStreamAroundAsync(floor.Position, PREFETCH_TIMEOUT)
		end)
		if not ok then
			warn(`[TrainingService] stream prefetch errored for {player.Name}: {err}`)
		end
		streamed = true
	end)
	while not streamed do
		if os.clock() - started >= PREFETCH_TIMEOUT then
			warn(`[TrainingService] {player.Name} did not finish streaming the training area in {PREFETCH_TIMEOUT}s; entering anyway`)
			break
		end
		task.wait(0.05)
		-- Pulled into a match, or gone, while their client was loading.
		if not player.Parent or MatchLayer.isMatch(player:GetAttribute("MatchId")) then
			return false
		end
	end
	return player.Parent ~= nil
end

-- Put back the three attributes the entry stamps, so a refusal past that point leaves no trace: they
-- are what ZoneService, the cover and MatchStreaming all read, and a player left flagged InTraining
-- with no kart cannot even re-enter (isTraining refuses them).
local function abortEntry(player: Player, why: string): (boolean, string)
	releaseArea(player)
	player:SetAttribute(Zones.TRAINING_ATTR, nil)
	player:SetAttribute(MatchLayer.KART_ATTR, "")
	player:SetAttribute(MatchLayer.VIEW_ATTR, "")
	-- The entry may already be holding the transition screen, and an abort is not a move -- nothing
	-- downstream will release it, so without this a refused entry leaves the player staring at the wheel
	-- until the hand-driven hold times itself out.
	Import("ZoneService").settleCover(player)
	return false, why
end

-- The character with a root under it, or nil if it never turns up. A wait, not an instant read: see
-- CHARACTER_WAIT.
local function awaitCharacter(player: Player): Model?
	local deadline = os.clock() + CHARACTER_WAIT
	while true do
		local character = player.Character
		if character and character.Parent and character:FindFirstChild("HumanoidRootPart") then
			return character
		end
		if os.clock() >= deadline or not player.Parent then
			return nil
		end
		task.wait(0.05)
	end
end

-- (entered, why). `why` is for the log at the call site: every refusal here used to be a bare return,
-- so a pad that did nothing was indistinguishable from a pad that was never touched.
local function enterTraining(player: Player): (boolean, string)
	if isTraining(player) then
		return false, "already in training"
	end
	-- NOR ONTO A RESERVED MATCH SERVER AT ALL. It ships the whole lobby build, this pad included, and
	-- everyone on it was teleported here for one race and is sent home after it. MatchId is not stamped
	-- until the match begins, so the check below cannot see the window between landing and the grid --
	-- which is exactly where a party stands while MatchHost waits for the rest of the roster.
	if MatchmakingConfig.IsMatchServer() then
		return false, "reserved match server: there is no training here"
	end
	-- Don't pull a player into training out of an active (instanced) match.
	local matchId = player:GetAttribute("MatchId")
	if MatchLayer.isMatch(matchId) then
		return false, `in match {matchId}`
	end
	-- NOR OUT OF ONBOARDING. The pad is a walk-into trigger, so a first-timer following an arrow past
	-- it lands in the training area with the beat they were part-way through still owed -- and
	-- training is a different world with its own HUD, which is the last place to learn what the lobby
	-- is for.
	local Guide = Import("LobbyGuideService")
	if Guide.holding(player) then
		Guide.refuse(player, "training")
		return false, "still walking the onboarding beats"
	end
	-- Nor out of the showroom. The pad is a walk-into trigger and the garage leaves the character
	-- standing in the lobby world, so a shove or a stray physics nudge can roll it across the pad —
	-- and because Training outranks Garage without clearing InGarage (Zones.allowsGarage), the player
	-- lands in training with the showroom still built underneath the training HUD.
	if player:GetAttribute(Zones.GARAGE_ATTR) == true then
		return false, "in the garage"
	end
	if entering[player] then
		return false, "an entry is already in flight"
	end
	entering[player] = true
	local floor = spawnFloorCFrame()
	if not floor then
		return false, `{SPAWN_PART_NAME} missing`
	end
	-- PREFETCH FIRST, while they are still standing in the lobby and nothing on screen has changed.
	-- Not after the zone flip: the cover's own gate is "is there ground under the character yet"
	-- (TransitionCoverController.grounded), and a player who has not been moved yet is standing on
	-- lobby ground -- so raising the cover first would lower it again at MIN_HOLD, seconds before the
	-- teleport it exists to hide. Prefetching here keeps the cover's timeline exactly what it was
	-- while making the ground real by the time it matters.
	-- The hold goes on BEFORE the prefetch, so what the prefetch pulls in is what the focus then keeps.
	holdArea(player)
	if not awaitTrainingArea(player, floor) then
		releaseArea(player)
		return false, "left while the area was loading"
	end
	player:SetAttribute(Zones.TRAINING_ATTR, true)
	-- The training AREA gets its own layer, set BEFORE the kart spawns so the kart inherits it (Spawn
	-- copies the player's MatchId once and never re-reads it). This is what keeps the lobby from
	-- perceiving the training ground 57 studs away: pose broadcast and kart streaming are both bucketed
	-- by layer, so a lobby player no longer receives training karts at all -- which is also why they
	-- stopped being audible from the lobby. /cruise deliberately does NOT do this: a cruising player is
	-- standing in the lobby and belongs on the lobby's layer.
	player:SetAttribute(MatchLayer.KART_ATTR, MatchLayer.TRAINING)
	-- The VIEW layer has to move with the kart layer, exactly as Match.setLayer moves both. Everything
	-- broadcast about a player is matched with MatchLayer.hears(eventLayer, viewLayer), which is strict
	-- equality — so a training player whose kart sat on "training" while their view stayed on the lobby's
	-- "" was not a recipient of their OWN casts. AbilityActivated never arrived, OnActivated never ran,
	-- and every ability visual (balloons, the shield bubble, the UFO saucer) silently drew nothing while
	-- the ability itself worked, because Apply rides the un-gated per-driver result remote instead.
	player:SetAttribute(MatchLayer.VIEW_ATTR, MatchLayer.TRAINING)
	-- Hold the spawn until the cover is SOLID, not for a guessed beat: seating the player on the training
	-- floor first means the cut to the new area happens on a screen that is still see-through. This used
	-- to be a fixed COVER_LEAD started when the SERVER wrote the attribute -- the client had yet to
	-- receive it and still had a fade to run, so the margin was a few hundredths and any hitch spent it,
	-- which is the camera moving before the screen turned up. Released once they are seated, below.
	Import("ZoneService").coverAndWait({ player })
	if not (player.Parent and isTraining(player)) then
		releaseArea(player)
		return false, "left while the screen was fading"
	end
	-- RE-PICK the slot. It was chosen before a wait that is now seconds rather than a third of one, and
	-- slotTaken cannot see a kart that has not been built yet -- so two entrants overlapping in here
	-- both got the same one, and the contact solver settled the argument by firing one of them at the
	-- KartToGoBack gate 30 studs away, which leaves training again on the very next poll.
	floor = spawnFloorCFrame() or floor
	-- Not an instant read: the entry window is long enough now to straddle a respawn.
	if not awaitCharacter(player) then
		return abortEntry(player, "no character to seat")
	end
	-- Training is where a player goes to TRY their abilities, so it is the one place a collapsed rack
	-- is unmissable. Repairing on the way in means a profile broken by anything -- an old football
	-- session, an admin trim -- heals itself here instead of needing to be noticed and reported.
	-- pcall'd with the spawn: this runs on a Touched thread, where a throw is a silent death that
	-- leaves the player flagged InTraining with no kart and no way back in (isTraining refuses).
	local ok, model = pcall(function()
		Import("AbilityService").normalizeLoadout(player)
		-- kartName nil: SpawnFor resolves the player's EquippedKart internally.
		return KartService:SpawnFor(player, nil, floor)
	end)
	if not (ok and model) then
		return abortEntry(player, if ok then "kart spawn refused (see the Lifecycle warn above)" else `kart spawn threw: {model}`)
	end
	KartService.SetDriveEnabled(player, true)
	enteredAt[player] = os.clock()
	-- Authoritative per entry. Only leaveTraining and the zone-exit hook cleared this, neither of which
	-- fires while the player STAYS in training -- so a /cruise that overlapped a pad entry left the flag
	-- set for the session, and every later rebuild (garage equip, skin swap, reconcile) went to
	-- cruiseFloor -- wherever the character happens to stand -- instead of a training slot.
	setCruising(player, false)
	-- Where it ACTUALLY landed, then again a beat later: a kart that reads right here and wrong at the
	-- recheck was moved by something downstream, which is a different bug from one placed wrong.
	-- Seated on the training floor, so the move has actually happened: hand the screen back to its
	-- grounded-gated wipe. Every abortEntry path above returns without this, and returnToLobby's own
	-- landing releases it for them.
	Import("ZoneService").settleCover(player)
	Network:FireClient("TrainingState", player, true)
	refreshDisplay()
	return true, "ok"
end

function leaveTraining(player: Player)
	if not isTraining(player) or leaving[player] then
		return
	end
	-- ONE EXIT AT A TIME. The cover below yields, and InTraining is not cleared until after it -- so for
	-- the whole fade the player is still on the roster with their kart still inside the go-back box, and
	-- checkGoBack's 0.2s poll queues another leave on every tick. isTraining alone cannot see that.
	leaving[player] = true
	-- Cover before the attributes, same as the way in: clearing them is what flips the zone, and the
	-- despawn + pivot below land inside the fade otherwise. returnToLobby's landing releases it.
	Import("ZoneService").coverAndWait({ player })
	releaseArea(player)
	player:SetAttribute(Zones.TRAINING_ATTR, nil)
	player:SetAttribute(MatchLayer.KART_ATTR, "") -- back to the lobby's layer
	player:SetAttribute(MatchLayer.VIEW_ATTR, "") -- ...and the view with it, or the lobby goes silent
	setCruising(player, false)
	KartService:DespawnFor(player)
	-- Reset the character in place (unseat, clear cloak fade / Mini-Giant scale, zero momentum)
	-- and pivot to the lobby spawn. In-place, not a respawn, so the ability HUD/controllers stay.
	LobbySpawnService.returnToLobby(player)
	Network:FireClient("TrainingState", player, false)
	-- A leave inside the entry debounce otherwise silently refuses the next entry (tryEnter).
	lastEnterAttempt[player] = nil
	leaving[player] = nil
	refreshDisplay()
end
TrainingService.leaveTraining = leaveTraining

-- Swap the training kart live: persist the equipped kart and rebuild it in place. Owned-only.
local function switchKart(player: Player, kartId: string)
	if type(kartId) ~= "string" then
		return
	end
	-- Both refusals used to be silent, which is what an equip that "does nothing" looks like from the
	-- garage: the player presses Equip, the profile keeps the old kart, and nothing says why.
	if not isTraining(player) then
		warn(`[TrainingService] {player.Name} asked to switch to {kartId} but is not in training`)
		return
	end
	local owned = DataService:Get(player, "OwnedKarts")
	if type(owned) ~= "table" or not table.find(owned, kartId) then
		warn(`[TrainingService] {player.Name} asked to switch to {kartId} they do not own`)
		return
	end
	-- Re-equipping the kart already under you is the shape spam takes: the rate limit still allows one
	-- rebuild every half second forever, and this makes each of those free. A missing/mismatched live
	-- kart still falls through, so it stays a repair path.
	local live = KartService:GetKartModel(player)
	if live and live:GetAttribute("KartId") == kartId and DataService:Get(player, "EquippedKart") == kartId then
		return
	end
	DataService:Set(player, "EquippedKart", kartId)
	respawnInPlace(player, kartId)
end

local function skinOf(map: any, kartId: string): string
	local id = if type(map) == "table" then map[kartId] else nil
	return if type(id) == "string" and #id > 0 then id else "Default"
end

-- The model skin the SPAWN path would use: an equip row for a skin the player no longer owns is
-- ignored there, so reading it raw here would report a mismatch no rebuild can ever settle.
local function wantedModelSkin(player: Player, kartId: string): string
	local id = skinOf(DataService:Get(player, "EquippedKartModelSkins"), kartId)
	if id == "Default" then
		return "Default"
	end
	local owned = DataService:Get(player, "OwnedKartModelSkins")
	return if type(owned) == "table" and table.find(owned, id) then id else "Default"
end

-- Bring the live training kart back in line with the profile. An equip rebuilds the kart on the spot,
-- but the garage is a whole session on top of that: a rebuild that failed (or an equip that landed
-- while the kart was being replaced) otherwise stayed invisible until the next spawn, so the player
-- closed the garage still sitting on the kart/skin they had just replaced. Cheap: three attribute
-- reads, and it rebuilds only when they actually disagree.
local function reconcileKart(player: Player)
	if not isTraining(player) then
		return
	end
	local kart = KartService:GetKartModel(player)
	if not kart then
		return
	end
	local equipped = DataService:Get(player, "EquippedKart")
	local owned = DataService:Get(player, "OwnedKarts")
	if type(equipped) ~= "string" or type(owned) ~= "table" or not table.find(owned, equipped) then
		return -- the spawn path resolves an unowned equip to the default; nothing to match against
	end
	if kart:GetAttribute("KartId") == equipped
		and kart:GetAttribute("ModelSkin") == wantedModelSkin(player, equipped)
		and kart:GetAttribute("PaintSkin") == skinOf(DataService:Get(player, "EquippedKartSkins"), equipped) then
		return
	end
	respawnInPlace(player)
end
TrainingService.reconcileKart = reconcileKart

-- The one way in, for the pad and the lobby button alike. Owns the debounce so a REFUSAL is cheap to
-- retry (ENTER_RETRY_GAP) while a success still costs the full one, and so the reason is logged once
-- wherever the attempt came from.
local function tryEnter(player: Player, source: string)
	local now = os.clock()
	if (lastEnterAttempt[player] or 0) + ENTER_DEBOUNCE > now then
		return
	end
	lastEnterAttempt[player] = now
	local entered, why = enterTraining(player)
	entering[player] = nil
	if not entered then
		lastEnterAttempt[player] = now - ENTER_DEBOUNCE + ENTER_RETRY_GAP
		-- warn, not Log.printf: this is the answer to "I walked onto the pad and nothing happened", and
		-- it has to be in the output of the session it happened in.
		warn(`[TrainingService] {player.Name} did not enter training via {source}: {why}`)
	end
end

local function onTouched(hit: BasePart)
	local character = hit and hit.Parent
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not humanoid then
		return
	end
	local player = Players:GetPlayerFromCharacter(character)
	if not player or isTraining(player) then
		return
	end
	tryEnter(player, "the pad")
end

-- Karts are server-anchored, so .Touched never fires for them. Instead poll each training player's
-- kart position against the pad's box every tick (throttled) and leave when it's inside.
local function insideBox(part: BasePart, point: Vector3): boolean
	local rel = part.CFrame:PointToObjectSpace(point)
	local half = part.Size / 2
	return math.abs(rel.X) <= half.X and math.abs(rel.Y) <= half.Y and math.abs(rel.Z) <= half.Z
end

-- The exit gate is authored as solid geometry. The kart's wall sweep is a CanQuery Blockcast,
-- so it slides off the gate rather than driving into it and checkGoBack never sees a kart inside.
local function makePassable(part: BasePart)
	part.CanCollide = false
	part.CanQuery = false
	for _, d in part:GetDescendants() do
		if d:IsA("BasePart") then
			d.CanCollide = false
			d.CanQuery = false
		end
	end
end

local function checkGoBack()
	if not goBackPart then
		return
	end
	-- Collect first, then leave off-thread: leaveTraining yields on the cover now and removes the player
	-- from `roster`, and doing either mid-iteration walks a table that is being mutated under us.
	local out: { Player } = {}
	local now = os.clock()
	for player in roster do
		-- ENTRY GRACE. The gate is a passable volume 30 studs from slot 0 (no wall, no visual), so an
		-- arrival that gets shoved by the contact solver while the grid settles is inside it before the
		-- player has touched a control -- which reads as "training threw me straight back out".
		if now - (enteredAt[player] or 0) < ENTRY_GRACE then
			continue
		end
		local kart = KartService:GetKartModel(player)
		local pos = if kart then KartService:LivePositionByModel(kart) else nil
		if pos and insideBox(goBackPart, pos) then
			table.insert(out, player)
		end
	end
	for _, player in out do
		task.spawn(leaveTraining, player)
	end
end

function TrainingService:Init()
	Network.getRemoteEvent("TrainingState")
	Network.getRemoteEvent("TrainingLeave")
	Network.getRemoteEvent("TrainingEnter")
	Network.getRemoteEvent("TrainingSwitchKart")

	for _, name in LOBBY_SPAWN_NAMES do
		local found = workspace:FindFirstChild(name, true)
		if found and found:IsA("BasePart") then
			lobbySpawn = found
			break
		end
	end
end

function TrainingService:Start()
	trainingSpawn = workspace:FindFirstChild(SPAWN_PART_NAME, true) :: BasePart?
	if not trainingSpawn then
		warn(`[TrainingService] {SPAWN_PART_NAME} not found in Workspace`)
	end

	local tpPart = workspace:FindFirstChild(TP_PART_NAME, true)
	if tpPart and tpPart:IsA("BasePart") then
		tpPart.Touched:Connect(onTouched)
	else
		warn(`[TrainingService] {TP_PART_NAME} not found in Workspace`)
	end

	goBackPart = workspace:FindFirstChild(GOBACK_PART_NAME, true) :: BasePart?
	if goBackPart and goBackPart:IsA("BasePart") then
		makePassable(goBackPart)
		local acc = 0
		RunService.Heartbeat:Connect(function(dt)
			acc += dt
			if acc < 0.2 then
				return
			end
			acc = 0
			checkGoBack()
		end)
	else
		goBackPart = nil
		warn(`[TrainingService] {GOBACK_PART_NAME} not found in Workspace`)
	end

	-- Build the TpTraining roster board and seed it (empty until someone enters).
	TrainingDisplay.build()
	refreshDisplay()

	Network.OnServerEvent("TrainingLeave"):Connect(function(player)
		if not leaveRate:CheckRate(player) then
			return
		end
		leaveTraining(player)
	end)

	-- Button-driven entry (the lobby "Go to Training" toggle), debounced like the touch pad.
	Network.OnServerEvent("TrainingEnter"):Connect(function(player)
		tryEnter(player, "the lobby button")
	end)

	Network.OnServerEvent("TrainingSwitchKart"):Connect(function(player, kartId)
		if not switchRate:CheckRate(player) then
			return
		end
		switchKart(player, kartId)
	end)

	-- Off the InGarage flag, not the zone: the garage is opened from training with M and Training
	-- outranks Garage, so the zone never moves and a Changed hook would never fire here.
	local function watchGarage(player: Player)
		PlayerConns.track(player, player:GetAttributeChangedSignal(Zones.GARAGE_ATTR):Connect(function()
			if player:GetAttribute(Zones.GARAGE_ATTR) ~= true then
				reconcileKart(player)
			end
		end))
	end
	Players.PlayerAdded:Connect(watchGarage)
	for _, p in Players:GetPlayers() do
		watchGarage(p)
	end

	-- The board's device glyph rides an attribute the client reports on every input swap, and the roster
	-- itself hasn't changed when that happens — so without this the card keeps whatever device the player
	-- walked in on. Only repaints for someone actually on the board.
	local function watchDevice(player: Player)
		PlayerConns.track(player, player:GetAttributeChangedSignal("DeviceType"):Connect(function()
			if roster[player] then
				refreshDisplay()
			end
		end))
	end
	Players.PlayerAdded:Connect(watchDevice)
	for _, p in Players:GetPlayers() do
		watchDevice(p)
	end

	Players.PlayerRemoving:Connect(function(player)
		lastEnterAttempt[player] = nil
		cruising[player] = nil
		enteredAt[player] = nil
		leaving[player] = nil
		releaseArea(player)
		refreshDisplay()
	end)

	-- Rebuilds the roster cache as well as the board, so it also covers the paths that clear
	-- InTraining without calling leaveTraining (returnToLobby, a match pulling a player out).
	ZoneService.Changed:Connect(function(player, zone, previous)
		if previous == Zones.Zone.Training and zone ~= Zones.Zone.Training then
			setCruising(player, false)
			-- Covers every exit that never calls leaveTraining: returnToLobby, a match pulling them out,
			-- an admin move. A focus left behind holds a region 1900 studs from wherever they end up.
			releaseArea(player)
		end
		if zone == Zones.Zone.Training or previous == Zones.Zone.Training then
			refreshDisplay()
		end
	end)
end

return TrainingService
