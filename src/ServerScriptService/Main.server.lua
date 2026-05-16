local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Remotes   = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))
local Assets    = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Assets"))
local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))

local Combat = ServerScriptService:WaitForChild("Combat")
local Player = ServerScriptService:WaitForChild("Player")
local Round  = ServerScriptService:WaitForChild("Round")
local Shop   = ServerScriptService:WaitForChild("Shop")
local Unit   = ServerScriptService:WaitForChild("Unit")
local World  = ServerScriptService:WaitForChild("World")

local ProfileFolder = Player:WaitForChild("Profile")
local BotFolder     = Player:WaitForChild("Bot")

local Arena          = require(World:WaitForChild("Arena"))
local GodStage       = require(World:WaitForChild("GodStage"))
local SlotManager    = require(Player:WaitForChild("SlotManager"))
local PlayerState    = require(Player:WaitForChild("PlayerState"))
local PlayerProfile  = require(ProfileFolder:WaitForChild("PlayerProfile"))
local PickupService  = require(Player:WaitForChild("PickupService"))
local BotManager     = require(BotFolder:WaitForChild("BotManager"))
local ShopPool       = require(Shop:WaitForChild("ShopPool"))
local ShopService    = require(Shop:WaitForChild("ShopService"))
local BoardService   = require(Unit:WaitForChild("BoardService"))
local ItemService    = require(Unit:WaitForChild("ItemService"))
local CombatSimFolder = Combat:WaitForChild("Sim")
local CombatService  = require(CombatSimFolder:WaitForChild("CombatService"))
local CombatSim      = require(CombatSimFolder:WaitForChild("CombatSim"))
local RoundServices = Round:WaitForChild("Services")

local RoundManager    = require(Round:WaitForChild("RoundManager"))
local MatchLifecycle  = require(Round:WaitForChild("MatchLifecycle"))
local CarouselService = require(RoundServices:WaitForChild("CarouselService"))
local SpaceGodService = require(RoundServices:WaitForChild("SpaceGodService"))
local PatronService   = require(RoundServices:WaitForChild("PatronService"))
local AugmentService  = require(RoundServices:WaitForChild("AugmentService"))

Players.CharacterAutoLoads = false

-- Validate asset registry. Warns at boot for any required assets that are
-- missing, instead of failing later at first use.
Assets.Validate()

-- Persistent profile system. Connects its own PlayerAdded / PlayerRemoving /
-- BindToClose handlers and starts an auto-save loop. Do this before the
-- match wiring below so a profile is loading concurrently with slot
-- assignment — by the time the player makes a meaningful action it's there.
PlayerProfile.Init()

local podiums = Arena.Build()
SlotManager.Init(podiums)
ShopPool.Init()

-- Shared service-context refs. The downstream Init() calls take named-kwarg
-- tables so callsites stay self-documenting; these locals just keep the
-- bootstrap free of wrapper-closure noise.
local podiumFor    = ShopService.PodiumFor
local pushSnapshot = PlayerState.PushSnapshot

ShopService.Init(podiums, function(player)
	local slot = SlotManager.GetSlot(player)
	return slot and slot.podium and slot.podium.index or nil
end)

local unitsByUid = ShopService.UnitsByUid()

BoardService.Init({
	unitsByUid      = unitsByUid,
	podiumForPlayer = podiumFor,
})
CombatService.Init({ podiumForPlayer = podiumFor })
CombatSim.Init({
	podiumForPlayer = podiumFor,
	unitsByUid      = unitsByUid,
})
ItemService.Init({
	podiumForPlayer = podiumFor,
	unitsByUid      = unitsByUid,
})
ShopService.BindRemotes()
ItemService.BindRemotes()

-- Random champion of the requested cost (uses ShopPool stock and
-- ShopService's bench-spawn logic). Returns true if the unit landed on the
-- player's bench, false if no bench space or pool empty.
local function spawnChampionLoot(player, cost)
	local pool = Champions.ByCost and Champions.ByCost[cost]
	if not pool or #pool == 0 then return false end
	-- Try a few random picks in case the first champion's pool stock is
	-- empty. Capped to avoid pathological loops on near-empty pools.
	for _ = 1, 5 do
		local pick = pool[math.random(1, #pool)]
		if ShopService.GrantChampion(player, pick.id) then return true end
	end
	return false
end

PickupService.Init({
	podiums         = podiums,
	podiumForPlayer = podiumFor,
	getPlayerState  = PlayerState.Get,
	pushSnapshot    = pushSnapshot,
	spawnChampion   = spawnChampionLoot,
})

-- TFT-style carousel: each pedestal is a pre-rolled (champion, component)
-- pair, so the service grants *specific* ids rather than rolling itself.
-- GrantChampion returns false on "bench full" so the service can fall back
-- to a compensating reward.
CarouselService.Init({
	pushSnapshot      = pushSnapshot,
	grantChampionById = ShopService.GrantChampion,
	grantComponent    = ItemService.GrantComponent,
})

BotManager.Init({
	seatAvatar   = function(bot, podium) Arena.SeatPlayerCharacter(podium, bot) end,
	unseatAvatar = Arena.UnseatPlayerCharacter,
	setAvatar    = function(podium, opts) Arena.SetAvatar(podium, opts) end,
})

SpaceGodService.Init({
	pushSnapshot        = pushSnapshot,
	grantChampionOfCost = spawnChampionLoot,
	grantComponents     = ItemService.GrantComponents,
	grantCompletedItem  = ItemService.GrantCompletedItem,
})

PatronService.Init({
	pushSnapshot    = pushSnapshot,
	podiumForPlayer = podiumFor,
})

AugmentService.Init({
	pushSnapshot        = pushSnapshot,
	grantComponent      = ItemService.GrantComponent,
	grantCompletedItem  = ItemService.GrantCompletedItem,
	grantChampionOfCost = spawnChampionLoot,
	grantChampionById   = ShopService.GrantChampion,
})

-- Round loop no longer runs immediately. MatchLifecycle waits for the
-- expected players (from a lobby teleport's TeleportData) or, if none is
-- declared, falls into solo-dev mode and starts as soon as the first
-- player arrives. The expected userId list is read off the first arriving
-- player's JoinData below.
local LOBBY_SLOT_COUNT = 8

-- ─── Pre-match lobby broadcaster ────────────────────────────────────────────
local MatchLobbyState = Remotes.Get("MatchLobbyState")
local RequestSimulate = Remotes.Get("RequestSimulate")

local function buildLobbySnapshot()
	local slots = table.create(LOBBY_SLOT_COUNT)
	for i = 1, LOBBY_SLOT_COUNT do
		slots[i] = { status = "empty" }
	end
	-- SlotManager.GetSlot returns the raw `{ podium, player }` record — the
	-- slot's 1-based index lives on `podium.index`, not on the slot itself.
	local function indexFor(occupant)
		local s = SlotManager.GetSlot(occupant)
		return s and s.podium and s.podium.index or nil
	end

	-- Real players: place each into their assigned slot index. Pull TL;DR
	-- profile fields if the profile has loaded yet (profiles load async on
	-- join, so a card may briefly show with just the name).
	for _, p in ipairs(Players:GetPlayers()) do
		local idx = indexFor(p)
		if idx and slots[idx] then
			local entry = {
				status = "ready",
				name   = p.DisplayName or p.Name,
				userId = p.UserId,        -- client fetches AvatarHeadShot from this
				isBot  = false,
			}
			local profile = PlayerProfile.Get(p)
			if profile then
				entry.level         = profile.level
				entry.wins          = profile.totalWins
				entry.totalMatches  = profile.totalGames
				entry.bestPlacement = profile.bestPlacement
			else
				-- Profile still loading from DataStore — show a transient state
				-- on the card so it doesn't look stuck on bare name.
				entry.status = "joining"
			end
			slots[idx] = entry
		end
	end
	-- Bots filled in by the lifecycle (solo / timeout / Simulate).
	for _, bot in ipairs(BotManager.All()) do
		local idx = indexFor(bot)
		if idx and slots[idx] then
			slots[idx] = {
				status = "ready",
				name   = bot.DisplayName or bot.Name,
				isBot  = true,
			}
		end
	end

	local state = MatchLifecycle.GetState()
	local phase = "waiting"
	if state == "LOADING" then phase = "loading"
	elseif state == "COUNTDOWN" then phase = "countdown"
	elseif state == "RUNNING" or state == "ENDED" then phase = "running" end

	return {
		phase       = phase,
		secondsLeft = MatchLifecycle.GetWaitSecondsLeft(),
		slots       = slots,
	}
end

local function broadcastLobby()
	MatchLobbyState:FireAllClients(buildLobbySnapshot())
end

-- Fill-empty-slots hook. Called once on every WAITING→COUNTDOWN transition
-- — solo / dev mode (1 player, 7 empty), wait-timeout (humans never showed),
-- and the explicit "Simulate" button all converge here. No-op when slots
-- are already full.
MatchLifecycle.SetFillEmptyCallback(function()
	local realCount = #Players:GetPlayers()
	BotManager.Fill(LOBBY_SLOT_COUNT, realCount)
end)

RequestSimulate.OnServerEvent:Connect(function(_player)
	MatchLifecycle.RequestSimulate()
	broadcastLobby()  -- immediate refresh so the button hides without waiting for the next tick
end)

-- Tick loop: push a snapshot every ~0.25s while in WAITING/COUNTDOWN, plus
-- a final "running" frame when the match starts so the client can unmount.
task.spawn(function()
	while true do
		local state = MatchLifecycle.GetState()
		if state == "RUNNING" or state == "ENDED" then
			broadcastLobby()
			return
		end
		broadcastLobby()
		task.wait(0.25)
	end
end)

-- Round loop no longer runs immediately. MatchLifecycle waits for the
-- expected players (from a lobby teleport's TeleportData) or, if none is
-- declared, falls into solo-dev mode and starts as soon as the first
-- player arrives. The expected userId list is read off the first arriving
-- player's JoinData below.
local lifecycleBootstrapped = false
local function bootstrapLifecycleFrom(player)
	if lifecycleBootstrapped then return end
	lifecycleBootstrapped = true
	local td = (player and player.GetJoinData and player:GetJoinData()) or nil
	td = td and td.TeleportData or nil
	local expected = td and td.expectedUserIds or nil
	MatchLifecycle.Init({
		expectedUserIds  = expected,
		waitTimeout      = 30,
		loadingSeconds   = 6,
		countdownSeconds = 7,
		onStart          = RoundManager.Start,
	})
end

local SlotAssigned       = Remotes.Get("SlotAssigned")
local SpaceGodTeleportIn = Remotes.Get("SpaceGodTeleportIn")

local function onPlayerAdded(player)
	-- Read the lobby's TeleportData (if any) off the first arrival so the
	-- match knows who else to wait for.
	bootstrapLifecycleFrom(player)

	-- Late-join policy: once the round loop is RUNNING, reject new joins.
	-- Spectator mode would slot in here as a future feature.
	if MatchLifecycle.IsRunning() then
		player:Kick("This match has already started. Please queue for a new game.")
		return
	end

	local slot = SlotManager.Assign(player)
	if not slot then
		player:Kick("Lobby is full.")
		return
	end
	SlotAssigned:FireClient(player, {
		index = slot.index,
		boardCFrame = slot.podium.BoardCFrame,
	})
	PlayerState.Create(player, slot.index)
	RoundManager.PushInitialPhase(player)
	ShopService.OnPlayerJoined(player)
	-- Stamp the player's display name above their podium avatar. HP is no
	-- longer rendered in-world (leaderboard rail owns that), so the old
	-- hp / maxHp kwargs are dropped.
	Arena.SetAvatar(slot.podium, { displayName = player.DisplayName })
	local initialState = PlayerState.Get(player)
	if initialState then
		Arena.SetRoundLabel(slot.podium, initialState.stage, initialState.round)
	end
	-- Spawn the player's character on their podium Stand. Camera stays
	-- locked to the board client-side; the character is a TFT-style on-
	-- podium presence (see docs/player-character.md).
	Arena.SeatPlayerCharacter(slot.podium, player)

	-- Immediately whisk new arrivals onto the central voting platform so
	-- they don't see a "spawn at podium → 5s wait → teleport to arena"
	-- flicker. The patron ceremony will open its UI once MatchLifecycle's
	-- countdown completes; the player is already standing in place.
	if not MatchLifecycle.IsRunning() then
		local spawnPos = GodStage.GetSpawnPosition(slot.index)
		if spawnPos then
			SpaceGodTeleportIn:FireClient(player, { position = spawnPos })
		end
	end

	RoundManager.BroadcastLeaderboard()
end

Players.PlayerAdded:Connect(onPlayerAdded)

-- Run the join handler for anyone already in the server. In solo Studio
-- play (and any time a server restarts with players already connected)
-- PlayerAdded won't fire for them, so they'd get no slot / no shop roll
-- without this catch-up loop.
for _, p in ipairs(Players:GetPlayers()) do
	task.spawn(onPlayerAdded, p)
end

Players.PlayerRemoving:Connect(function(player)
	Arena.UnseatPlayerCharacter(player)
	ShopService.OnPlayerLeaving(player)
	PlayerState.Destroy(player)
	SlotManager.Release(player)
	RoundManager.BroadcastLeaderboard()
end)
