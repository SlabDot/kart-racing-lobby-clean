--[[
	Shop + economy actions: roll shop, buy, sell, refresh, buy XP.

	Each action mutates PlayerState and pushes a snapshot. Unit visuals are
	created/destroyed via UnitService.
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Config = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))
local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local ShopConfig = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("ShopConfig"))
local Remotes = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))
local Logger  = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Logger"))
local shopLog = Logger.scope("Shop")

local PlayerState  = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))
local ShopPool     = require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopPool"))
local UnitService  = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("UnitService"))
local UnitRegistry = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("UnitRegistry"))

local ShopService = {}

local podiumsByPlayer = {}    -- player -> podium
-- Unit ownership now lives in UnitRegistry. The local alias preserves the
-- existing call sites that read/write it directly within this module.
local unitsByUid = UnitRegistry.All()
local BoardService            -- lazy-required to break a cycle
local RoundManager            -- lazy-required to avoid load-order coupling

local function getBoardService()
	if not BoardService then
		BoardService = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("BoardService"))
	end
	return BoardService
end

local function getRoundManager()
	if not RoundManager then
		RoundManager = require(ServerScriptService:WaitForChild("Round"):WaitForChild("RoundManager"))
	end
	return RoundManager
end

-- Most shop actions are only legal during the planning phase. Returning false
-- silently is fine — the client doesn't need an error, it just stays as-is.
local function isPlanning()
	return getRoundManager().IsPlanning()
end

local function isEliminated(state)
	return state and state.eliminated == true
end

function ShopService.UnitsByUid()
	return unitsByUid
end

function ShopService.PodiumFor(player)
	return podiumsByPlayer[player]
end

function ShopService.Init(podiums, slotByPlayer)
	-- Caller passes a function that resolves player -> slot index.
	podiumsByPlayer = setmetatable({}, {
		__index = function(_, player)
			local idx = slotByPlayer(player)
			return idx and podiums[idx] or nil
		end,
	})
end

local function firstEmptyBench(state)
	for i = 1, Config.Economy.BenchSize do
		if state.bench[i] == nil then return i end
	end
	return nil
end

-- Grant a champion to the player's bench at zero cost. Used by PickupService
-- when a loot orb drops a unit. Returns true on success, false if no bench
-- space or the champion's pool stock is empty.
function ShopService.GrantChampion(player, championId)
	local state = PlayerState.Get(player)
	if not state or isEliminated(state) then return false end
	local champ = Champions.Get(championId)
	if not champ then return false end
	local benchIdx = firstEmptyBench(state)
	if not benchIdx then return false end
	if not ShopPool.Take(championId) then return false end

	local podium = podiumsByPlayer[player]
	if not podium then ShopPool.Return(championId); return false end

	local unit = UnitService.Spawn(podium, championId, { kind = "bench", index = benchIdx })
	if not unit then ShopPool.Return(championId); return false end

	unit.owner = player
	unit.location = { kind = "bench", index = benchIdx }
	unit.model:SetAttribute("OwnerUserId", player.UserId)
	unitsByUid[unit.uid] = unit
	state.bench[benchIdx] = { uid = unit.uid, championId = championId, star = unit.star }

	getBoardService().CheckCombines(player)
	-- Caller (PickupService) handles PushSnapshot so it batches with the
	-- popup + state mutation.
	return true
end

function ShopService.Roll(player)
	local state = PlayerState.Get(player)
	if not state then return end
	for i = 1, Config.Economy.ShopSize do
		state.shop[i] = ShopPool.Draw(state.level) or false
	end
end

function ShopService.OnPlayerJoined(player)
	ShopService.Roll(player)
	PlayerState.PushSnapshot(player)
end

function ShopService.Refresh(player)
	local state = PlayerState.Get(player)
	if not state or isEliminated(state) then return end
	-- Augment: free rerolls are consumed first before charging gold.
	if state.freeRerolls and state.freeRerolls > 0 then
		state.freeRerolls = state.freeRerolls - 1
	else
		local cost = math.max(0, Config.Economy.RefreshCost
			- (state.refreshCostReduction or 0))
		if state.gold < cost then return end
		state.gold = state.gold - cost
	end
	state.shopLocked = false   -- manual refresh always unlocks
	ShopService.Roll(player)
	PlayerState.PushSnapshot(player)
end

function ShopService.ToggleLock(player)
	local state = PlayerState.Get(player)
	if not state or isEliminated(state) then return end
	state.shopLocked = not state.shopLocked
	PlayerState.PushSnapshot(player)
end

function ShopService.BuyXP(player)
	local state = PlayerState.Get(player)
	if not state or isEliminated(state) then return end
	if state.level >= ShopConfig.MaxLevel then return end
	if state.gold < Config.Economy.BuyXPCost then return end
	state.gold = state.gold - Config.Economy.BuyXPCost
	state.xp = state.xp + Config.Economy.BuyXPAmount
	while state.level < ShopConfig.MaxLevel do
		local need = ShopConfig.XpToNext[state.level]
		if state.xp >= need then
			state.xp = state.xp - need
			state.level = state.level + 1
		else
			break
		end
	end
	if state.level >= ShopConfig.MaxLevel then state.xp = 0 end
	PlayerState.PushSnapshot(player)
end

-- MoveRejected is a generic "action rejected" channel — also used here so
-- a failed buy surfaces a toast on the client (bench full, not enough gold)
-- instead of silently no-op'ing.
local MoveRejected = Remotes.Get("MoveRejected")

function ShopService.BuyShop(player, slotIndex)
	local state = PlayerState.Get(player)
	if not state or isEliminated(state) then return end
	-- Buy + sell are now legal during combat too. Only XP / Refresh stay
	-- planning-gated.
	local championId = state.shop[slotIndex]
	if not championId then return end
	local champ = Champions.Get(championId)
	if not champ then return end
	if state.gold < champ.cost then
		shopLog:info("%s buy reject %s — gold %d/%d", player.Name, championId, state.gold, champ.cost)
		MoveRejected:FireClient(player, {
			reason = "insufficient_gold",
			extra  = { have = state.gold, need = champ.cost, championId = championId },
		})
		return
	end
	local benchIdx = firstEmptyBench(state)
	if not benchIdx then
		shopLog:info("%s buy reject %s — bench full", player.Name, championId)
		MoveRejected:FireClient(player, {
			reason = "bench_full",
			extra  = { championId = championId },
		})
		return
	end

	-- Two players could race for the last copy of a champion that appeared
	-- in both shops; Take returns false if stock has already run out.
	if not ShopPool.Take(championId) then
		state.shop[slotIndex] = false
		PlayerState.PushSnapshot(player)
		return
	end

	local podium = podiumsByPlayer[player]
	if not podium then
		ShopPool.Return(championId)
		return
	end
	local unit = UnitService.Spawn(podium, championId, { kind = "bench", index = benchIdx })
	if not unit then
		ShopPool.Return(championId)
		PlayerState.PushSnapshot(player)
		return
	end

	state.gold = state.gold - champ.cost
	state.shop[slotIndex] = false
	unit.owner = player
	unit.location = { kind = "bench", index = benchIdx }
	unit.model:SetAttribute("OwnerUserId", player.UserId)
	unitsByUid[unit.uid] = unit
	state.bench[benchIdx] = { uid = unit.uid, championId = championId, star = unit.star }
	shopLog:info("%s bought %s (cost=%d, gold left=%d)", player.Name, championId, champ.cost, state.gold)

	print(("[SHOP] %s bought %s uid=%d -> bench[%d]"):format(
		player.Name, championId, unit.uid, benchIdx))

	getBoardService().CheckCombines(player)
	PlayerState.PushSnapshot(player)
end

function ShopService.SellUnit(player, uid)
	local state = PlayerState.Get(player)
	if not state or isEliminated(state) then return end
	-- Sell allowed during combat. If the unit is currently a combatant, the
	-- CombatSim still holds a reference to its model — the next tick that
	-- touches the destroyed model will short-circuit on `.dead`/`.Parent`
	-- checks, so the worst case is the slot reads as eliminated mid-fight.
	local unit = unitsByUid[uid]
	if not unit or unit.owner ~= player then return end

	local champ = Champions.Get(unit.championId)
	-- TFT sell value: cost for 1-star, cost*3-1 for 2-star, cost*9-1 for 3-star
	-- (1-cost units 3-star sell for cost*9 instead of *9-1; ignore that edge).
	local sellValue = champ.cost
	if unit.star == 2 then sellValue = champ.cost * 3 - 1 end
	if unit.star == 3 then sellValue = champ.cost * 9 - 1 end
	state.gold = state.gold + sellValue

	-- Return (star^... copies) to pool. 1-star = 1, 2-star = 3, 3-star = 9.
	local copies = ({ 1, 3, 9 })[unit.star] or 1
	for _ = 1, copies do ShopPool.Return(unit.championId) end

	-- Return any equipped items to the player's item bench before destroying
	-- the unit. Lazy-required to avoid a load-order cycle.
	local ItemService = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("ItemService"))
	local sourceSlot
	if unit.location.kind == "bench" then
		sourceSlot = state.bench[unit.location.index]
	elseif unit.location.kind == "board" then
		sourceSlot = state.board[(unit.location.col) .. "," .. (unit.location.row)]
	end
	if sourceSlot then
		ItemService.ReturnItemsToBench(player, sourceSlot)
	end

	-- Remove from bench or board.
	if unit.location.kind == "bench" then
		state.bench[unit.location.index] = nil
	elseif unit.location.kind == "board" then
		state.board[(unit.location.col) .. "," .. (unit.location.row)] = nil
	end
	UnitService.Destroy(unit)
	unitsByUid[uid] = nil
	PlayerState.PushSnapshot(player)
end

function ShopService.OnPlayerLeaving(player)
	-- Return purchased units (not unbought shop cards — those were never
	-- decremented from the pool at Roll time).
	local state = PlayerState.Get(player)
	if state then
		for _, slot in pairs(state.bench) do
			if slot then ShopPool.Return(slot.championId, ({1,3,9})[slot.star] or 1) end
		end
		for _, slot in pairs(state.board) do
			if slot then ShopPool.Return(slot.championId, ({1,3,9})[slot.star] or 1) end
		end
	end
	for uid, unit in pairs(unitsByUid) do
		if unit.owner == player then
			UnitService.Destroy(unit)
			unitsByUid[uid] = nil
		end
	end
end

-- Bind RemoteEvents to actions.
function ShopService.BindRemotes()
	Remotes.Get("BuyShop").OnServerEvent:Connect(function(player, slotIndex)
		if typeof(slotIndex) == "number" then
			ShopService.BuyShop(player, slotIndex)
		end
	end)
	Remotes.Get("Refresh").OnServerEvent:Connect(function(player)
		ShopService.Refresh(player)
	end)
	Remotes.Get("BuyXP").OnServerEvent:Connect(function(player)
		ShopService.BuyXP(player)
	end)
	Remotes.Get("SellUnit").OnServerEvent:Connect(function(player, uid)
		if typeof(uid) == "number" then
			ShopService.SellUnit(player, uid)
		end
	end)
	Remotes.Get("MoveUnit").OnServerEvent:Connect(function(player, from, target, expectedUid)
		-- Wire shape: (from-location, to-location, expectedUid?).
		if typeof(from) == "table" and typeof(target) == "table" then
			getBoardService().MoveUnit(player, from, target, expectedUid)
		end
	end)
	Remotes.Get("ToggleShopLock").OnServerEvent:Connect(function(player)
		ShopService.ToggleLock(player)
	end)
end

return ShopService
