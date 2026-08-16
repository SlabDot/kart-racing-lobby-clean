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
local Zones = require(Shared.Zones)
local KartService = require(Services.KartService.Main)
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local LobbySpawnService = Import("LobbySpawnService")
local TrainingDisplay = Import("TrainingDisplay")
local ZoneService = Import("ZoneService")

local TP_PART_NAME = "TpTraining"
local GOBACK_PART_NAME = "KartToGoBack"
local SPAWN_PART_NAME = "TrainingSpawn"
-- How long the client's transition cover is given to fade in before the player is actually moved.
-- Matches TransitionCoverController.FADE_IN; a touch longer so the screen is definitely solid rather
-- than 90% of the way there on a slow frame.
local COVER_LEAD = 0.3
local ENTER_DEBOUNCE = 1.5
local LOBBY_SPAWN_NAMES = { "LobbySpawnLocation", "SpawnLocation" }

local TrainingService = {}

-- Both cost a full kart teardown/rebuild, so they are priced for a human pressing a button, not for
-- the garage: an equip the player watches happen is one event.
local leaveRate = RateLimit.New(2)
local switchRate = RateLimit.New(2)

local lastEnterAttempt: { [Player]: number } = {}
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
-- and the contact solver shoved someone into the KartToGoBack gate ~45 studs away — which reads as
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
	local floor = kartFloor(player)
		or (if cruising[player] then TrainingService.cruiseFloor(player) else spawnFloorCFrame())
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

local function enterTraining(player: Player)
	if isTraining(player) then
		return
	end
	-- Don't pull a player into training out of an active (instanced) match.
	local matchId = player:GetAttribute("MatchId")
	if MatchLayer.isMatch(matchId) then
		return
	end
	-- NOR OUT OF ONBOARDING. The pad is a walk-into trigger, so a first-timer following an arrow past
	-- it lands in the training area with the beat they were part-way through still owed -- and
	-- training is a different world with its own HUD, which is the last place to learn what the lobby
	-- is for.
	local Guide = Import("LobbyGuideService")
	if Guide.holding(player) then
		Guide.refuse(player, "training")
		return
	end
	-- Nor out of the showroom. The pad is a walk-into trigger and the garage leaves the character
	-- standing in the lobby world, so a shove or a stray physics nudge can roll it across the pad —
	-- and because Training outranks Garage without clearing InGarage (Zones.allowsGarage), the player
	-- lands in training with the showroom still built underneath the training HUD.
	if player:GetAttribute(Zones.GARAGE_ATTR) == true then
		return
	end
	local floor = spawnFloorCFrame()
	if not floor then
		warn(`[TrainingService] {SPAWN_PART_NAME} missing; cannot enter training`)
		return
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
	-- The zone flipped on the line above, which is what starts the client's cover fading in. Hold the
	-- spawn until that fade has landed: seating the player on the training floor first means the cut
	-- to the new area happens on a screen that is still see-through.
	task.wait(COVER_LEAD)
	if not (player.Parent and isTraining(player)) then
		return -- left, or was pulled out, while the screen was fading
	end
	-- Training is where a player goes to TRY their abilities, so it is the one place a collapsed rack
	-- is unmissable. Repairing on the way in means a profile broken by anything -- an old football
	-- session, an admin trim -- heals itself here instead of needing to be noticed and reported.
	Import("AbilityService").normalizeLoadout(player)
	-- kartName nil: SpawnFor resolves the player's EquippedKart internally.
	local model = KartService:SpawnFor(player, nil, floor)
	if not model then
		player:SetAttribute(Zones.TRAINING_ATTR, nil)
		player:SetAttribute(MatchLayer.KART_ATTR, "")
		player:SetAttribute(MatchLayer.VIEW_ATTR, "")
		return
	end
	KartService.SetDriveEnabled(player, true)
	Network:FireClient("TrainingState", player, true)
	refreshDisplay()
end

function leaveTraining(player: Player)
	if not isTraining(player) then
		return
	end
	player:SetAttribute(Zones.TRAINING_ATTR, nil)
	player:SetAttribute(MatchLayer.KART_ATTR, "") -- back to the lobby's layer
	player:SetAttribute(MatchLayer.VIEW_ATTR, "") -- ...and the view with it, or the lobby goes silent
	setCruising(player, false)
	KartService:DespawnFor(player)
	-- Reset the character in place (unseat, clear cloak fade / Mini-Giant scale, zero momentum)
	-- and pivot to the lobby spawn. In-place, not a respawn, so the ability HUD/controllers stay.
	LobbySpawnService.returnToLobby(player)
	Network:FireClient("TrainingState", player, false)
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
	local now = os.clock()
	if (lastEnterAttempt[player] or 0) + ENTER_DEBOUNCE > now then
		return
	end
	lastEnterAttempt[player] = now
	enterTraining(player)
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
	for player in roster do
		local kart = KartService:GetKartModel(player)
		local pos = if kart then KartService:LivePositionByModel(kart) else nil
		if pos and insideBox(goBackPart, pos) then
			leaveTraining(player)
		end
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
		local now = os.clock()
		if (lastEnterAttempt[player] or 0) + ENTER_DEBOUNCE > now then
			return
		end
		lastEnterAttempt[player] = now
		enterTraining(player)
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
		player:GetAttributeChangedSignal(Zones.GARAGE_ATTR):Connect(function()
			if player:GetAttribute(Zones.GARAGE_ATTR) ~= true then
				reconcileKart(player)
			end
		end)
	end
	Players.PlayerAdded:Connect(watchGarage)
	for _, p in Players:GetPlayers() do
		watchGarage(p)
	end

	-- The board's device glyph rides an attribute the client reports on every input swap, and the roster
	-- itself hasn't changed when that happens — so without this the card keeps whatever device the player
	-- walked in on. Only repaints for someone actually on the board.
	local function watchDevice(player: Player)
		player:GetAttributeChangedSignal("DeviceType"):Connect(function()
			if roster[player] then
				refreshDisplay()
			end
		end)
	end
	Players.PlayerAdded:Connect(watchDevice)
	for _, p in Players:GetPlayers() do
		watchDevice(p)
	end

	Players.PlayerRemoving:Connect(function(player)
		lastEnterAttempt[player] = nil
		cruising[player] = nil
		refreshDisplay()
	end)

	-- Rebuilds the roster cache as well as the board, so it also covers the paths that clear
	-- InTraining without calling leaveTraining (returnToLobby, a match pulling a player out).
	ZoneService.Changed:Connect(function(player, zone, previous)
		if previous == Zones.Zone.Training and zone ~= Zones.Zone.Training then
			setCruising(player, false)
		end
		if zone == Zones.Zone.Training or previous == Zones.Zone.Training then
			refreshDisplay()
		end
	end)
end

return TrainingService
