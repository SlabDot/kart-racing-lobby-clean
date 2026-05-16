local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Remotes      = require(ReplicatedStorage:WaitForChild("Remotes"))
local Assets       = require(ReplicatedStorage:WaitForChild("Assets"))
local Arena        = require(ServerScriptService:WaitForChild("World"):WaitForChild("Arena"))
local SlotManager  = require(ServerScriptService:WaitForChild("Player"):WaitForChild("SlotManager"))
local PlayerState  = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))
local ShopPool     = require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopPool"))
local ShopService  = require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopService"))
local BoardService = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("BoardService"))
local CombatService = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("CombatService"))
local CombatSim    = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("CombatSim"))
local ItemService  = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("ItemService"))
local RoundManager = require(ServerScriptService:WaitForChild("Round"):WaitForChild("RoundManager"))
local PickupService = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PickupService"))
local MatchLifecycle = require(ServerScriptService:WaitForChild("Round"):WaitForChild("MatchLifecycle"))
local CarouselService = require(ServerScriptService:WaitForChild("Round"):WaitForChild("CarouselService"))
local SpaceGodService = require(ServerScriptService:WaitForChild("Round"):WaitForChild("SpaceGodService"))
local BotManager     = require(ServerScriptService:WaitForChild("Player"):WaitForChild("BotManager"))

Players.CharacterAutoLoads = false

-- Validate asset registry. Warns at boot for any required assets that
-- are missing, instead of failing later at first use.
Assets.Validate()

local podiums = Arena.Build()
SlotManager.Init(podiums)
ShopPool.Init()

ShopService.Init(podiums, function(player)
	local slot = SlotManager.GetSlot(player)
	return slot and slot.podium and slot.podium.index or nil
end)

BoardService.Init({
	unitsByUid = ShopService.UnitsByUid(),
	podiumForPlayer = function(player) return ShopService.PodiumFor(player) end,
})
CombatService.Init({
	podiumForPlayer = function(player) return ShopService.PodiumFor(player) end,
})
CombatSim.Init({
	podiumForPlayer = function(player) return ShopService.PodiumFor(player) end,
	unitsByUid = ShopService.UnitsByUid(),
})
ItemService.Init({
	podiumForPlayer = function(player) return ShopService.PodiumFor(player) end,
	unitsByUid = ShopService.UnitsByUid(),
})
ShopService.BindRemotes()
ItemService.BindRemotes()
-- spawnChampionLoot: random champion of the requested cost (uses ShopPool
-- stock and ShopService's bench-spawn logic). Returns true if the unit
-- landed on the player's bench, false if no bench space or pool empty.
local Champions = require(ReplicatedStorage:WaitForChild("Champions"))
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
	podiums          = podiums,
	podiumForPlayer  = function(player) return ShopService.PodiumFor(player) end,
	getPlayerState   = function(player) return PlayerState.Get(player) end,
	pushSnapshot     = function(player) PlayerState.PushSnapshot(player) end,
	spawnChampion    = spawnChampionLoot,
})

CarouselService.Init({
	pushSnapshot         = function(player) PlayerState.PushSnapshot(player) end,
	-- TFT-style carousel: each pedestal is a pre-rolled (champion, component)
	-- pair, so the service needs to grant *specific* ids rather than rolling
	-- itself.
	-- Propagate the grant result so callers can detect "bench full" and
	-- fall back to a compensating reward.
	grantChampionById    = function(player, championId) return ShopService.GrantChampion(player, championId) end,
	grantComponent       = function(player, componentId) ItemService.GrantComponent(player, componentId) end,
})

BotManager.Init({
	seatAvatar   = function(bot, podium) Arena.SeatPlayerCharacter(podium, bot) end,
	unseatAvatar = function(bot)         Arena.UnseatPlayerCharacter(bot) end,
	setAvatar    = function(podium, opts) Arena.SetAvatar(podium, opts) end,
})

SpaceGodService.Init({
	pushSnapshot         = function(player) PlayerState.PushSnapshot(player) end,
	grantChampionOfCost  = function(player, cost) spawnChampionLoot(player, cost) end,
	grantComponents      = function(player, count) ItemService.GrantComponents(player, count) end,
	grantCompletedItem   = function(player) ItemService.GrantCompletedItem(player) end,
})

-- Round loop no longer runs immediately. MatchLifecycle waits for the
-- expected players (from a lobby teleport's TeleportData) or, if none is
-- declared, falls into solo-dev mode and starts as soon as the first
-- player arrives. The expected userId list is read off the first
-- arriving player's JoinData below.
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
		countdownSeconds = 5,
		onStart          = RoundManager.Start,
	})
end

local SlotAssigned = Remotes.Get("SlotAssigned")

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
	-- Stamp the player's display name above their podium avatar. HP is
	-- no longer rendered in-world (leaderboard rail owns that), so the
	-- old hp / maxHp kwargs are dropped.
	Arena.SetAvatar(slot.podium, { displayName = player.DisplayName })
	local initialState = PlayerState.Get(player)
	if initialState then
		Arena.SetRoundLabel(slot.podium, initialState.stage, initialState.round)
	end
	-- Spawn the player's character on their podium Stand. Camera stays
	-- locked to the board client-side; the character is a TFT-style on-
	-- podium presence (see docs/player-character.md).
	Arena.SeatPlayerCharacter(slot.podium, player)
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
