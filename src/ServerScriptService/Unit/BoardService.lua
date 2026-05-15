--[[
	Board + bench mutation: moving units between slots, swapping, and the
	auto-combine rule (3 same champ + same star -> 1 of next star).
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Config = require(ReplicatedStorage:WaitForChild("Config"))
local Hex    = require(ReplicatedStorage:WaitForChild("Hex"))
local Champions = require(ReplicatedStorage:WaitForChild("Champions"))

local PlayerState = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))
local UnitService = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("UnitService"))

local BoardService = {}

local RoundManager
local function getRoundManager()
	if not RoundManager then
		RoundManager = require(ServerScriptService:WaitForChild("Round"):WaitForChild("RoundManager"))
	end
	return RoundManager
end

local context = {}
-- context.unitsByUid : uid -> unit
-- context.podiumForPlayer(player) -> podium

function BoardService.Init(opts)
	context.unitsByUid = opts.unitsByUid
	context.podiumForPlayer = opts.podiumForPlayer
end

local function getSlot(state, location)
	if location.kind == "bench" then
		return state.bench[location.index]
	elseif location.kind == "board" then
		return state.board[Hex.Key(location.col, location.row)]
	end
end

local function setSlot(state, location, slotValue)
	if location.kind == "bench" then
		state.bench[location.index] = slotValue
	elseif location.kind == "board" then
		state.board[Hex.Key(location.col, location.row)] = slotValue
	end
end

local function validateLocation(loc)
	if type(loc) ~= "table" then return false end
	if loc.kind == "bench" then
		return type(loc.index) == "number"
			and loc.index >= 1 and loc.index <= Config.Economy.BenchSize
	elseif loc.kind == "board" then
		-- Player can only place on their half of the grid (the enemy zone is
		-- reserved for CombatService spawns).
		return type(loc.col) == "number" and type(loc.row) == "number"
			and Hex.InBounds(loc.col, loc.row)
			and Hex.IsPlayerRow(loc.row)
	elseif loc.kind == "sell" then
		return true
	end
	return false
end

local function placeVisual(player, unit)
	local podium = context.podiumForPlayer(player)
	if not podium then return end
	UnitService.PlaceVisual(podium, unit.model, unit.location)
end

function BoardService.MoveUnit(player, uid, target)
	local state = PlayerState.Get(player)
	if not state or state.eliminated then return end
	local unit = context.unitsByUid[uid]
	if not unit or unit.owner ~= player then return end

	-- Stop any in-flight win celebration loop before we move the unit, so
	-- the CombatSim coroutine that's looping UnitAnim.Run isn't fighting
	-- the move's PivotTo on the same frame.
	if unit.model then unit.model:SetAttribute("Celebrating", nil) end

	-- Reject helper: re-place the source unit at its true server-side
	-- location. This single PivotTo replicates to the client and overwrites
	-- whatever predicted position the drag controller put it at.
	local function reject()
		if unit then placeVisual(player, unit) end
	end

	if not validateLocation(target) then return reject() end

	if target.kind == "sell" then
		-- Sell is always legal (combat too) — delegate to ShopService so the
		-- sell value + pool return live in one place.
		require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopService")).SellUnit(player, uid)
		return
	end

	local from = unit.location
	local destSlot = getSlot(state, target)

	-- Outside planning, the only legal move is a board↔board swap (re-arrange
	-- the army mid-fight). Anything else — placing from bench, putting on an
	-- empty tile, or bench↔bench shuffles — is rejected.
	if not getRoundManager().IsPlanning() then
		if target.kind ~= "board" or from.kind ~= "board" or not destSlot then
			return reject()
		end
	end

	-- No-op when dropping on the same slot — re-place anyway so any client
	-- prediction (e.g. hover offset) snaps back to canonical.
	if from.kind == target.kind then
		if from.kind == "bench" and from.index == target.index then return reject() end
		if from.kind == "board" and from.col == target.col and from.row == target.row then return reject() end
	end

	-- Team size = level. Moving a unit *onto* an empty hex from the bench
	-- grows the board by 1. Swaps and board-to-board moves don't, so they're
	-- exempt.
	if target.kind == "board" and from.kind ~= "board" and not destSlot then
		local count = 0
		for _, slot in pairs(state.board) do
			if slot then count = count + 1 end
		end
		if count >= (state.level or 1) then
			return reject()
		end
	end

	if destSlot then
		-- Swap: move dest to from.
		local destUid = destSlot.uid
		local destUnit = context.unitsByUid[destUid]
		if not destUnit then return reject() end
		destUnit.location = from
		setSlot(state, from, destSlot)
		placeVisual(player, destUnit)
	else
		setSlot(state, from, nil)
	end

	unit.location = target
	setSlot(state, target, { uid = uid, championId = unit.championId, star = unit.star })
	placeVisual(player, unit)

	BoardService.CheckCombines(player)
	PlayerState.PushSnapshot(player)
end

-- Aggregate all of a player's units by (championId, star). Returns first
-- group with 3+ matches, or nil.
local function findCombineGroup(state)
	local groups = {}
	local function addLoc(slot, location)
		if not slot then return end
		local key = slot.championId .. ":" .. slot.star
		groups[key] = groups[key] or { star = slot.star, championId = slot.championId, locs = {} }
		table.insert(groups[key].locs, location)
	end
	for i = 1, Config.Economy.BenchSize do
		addLoc(state.bench[i], { kind = "bench", index = i })
	end
	for hexKey, slot in pairs(state.board) do
		local c, r = Hex.FromKey(hexKey)
		addLoc(slot, { kind = "board", col = c, row = r })
	end
	for _, g in pairs(groups) do
		if #g.locs >= 3 and g.star < 3 then
			return g
		end
	end
	return nil
end

function BoardService.CheckCombines(player)
	local state = PlayerState.Get(player)
	if not state then return end

	-- Iterate until no more combines are possible — necessary because a
	-- 1->2 star combine can create the 3rd 2-star that triggers 2->3.
	for _ = 1, 32 do
		local g = findCombineGroup(state)
		if not g then return end

		-- Keep the first board location if any (preserves on-board placement
		-- when possible), else first bench location.
		local keepLoc, keepIdx
		for i, loc in ipairs(g.locs) do
			if loc.kind == "board" then keepLoc, keepIdx = loc, i; break end
		end
		if not keepLoc then keepLoc, keepIdx = g.locs[1], 1 end

		-- Snapshot the source slots' item lists BEFORE we wipe them. The keep
		-- slot's items also go into the pool — its slot gets rewritten when
		-- we spawn the upgraded unit.
		local ItemService = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("ItemService"))
		local sourceSlots = {}
		for i = 1, #g.locs do
			local loc = g.locs[i]
			local slot = getSlot(state, loc)
			if slot then table.insert(sourceSlots, slot) end
		end

		-- Destroy the other two units.
		local destroyed = 0
		for i = 1, #g.locs do
			if i ~= keepIdx and destroyed < 2 then
				local loc = g.locs[i]
				local slot = getSlot(state, loc)
				if slot then
					local unit = context.unitsByUid[slot.uid]
					if unit then
						UnitService.Destroy(unit)
						context.unitsByUid[slot.uid] = nil
					end
					setSlot(state, loc, nil)
					destroyed = destroyed + 1
				end
			end
		end

		-- Upgrade the kept unit: destroy old visual, spawn new at higher star,
		-- preserving location + uid.
		local keepSlot = getSlot(state, keepLoc)
		local oldUid = keepSlot.uid
		local oldUnit = context.unitsByUid[oldUid]
		local newStar = g.star + 1
		if oldUnit then
			UnitService.Destroy(oldUnit)
			context.unitsByUid[oldUid] = nil
		end

		local podium = context.podiumForPlayer(player)
		local champ = Champions.Get(g.championId)
		local newUnit = UnitService.Spawn(podium, g.championId, keepLoc, newStar)
		if newUnit then
			newUnit.owner = player
			-- Stamp ownership on the model so the client's DragController can
			-- identify the upgraded unit as ownable. ShopService.BuyShop does
			-- this for fresh purchases; the combine path must do it too.
			newUnit.model:SetAttribute("OwnerUserId", player.UserId)
			context.unitsByUid[newUnit.uid] = newUnit
			local newSlotEntry = { uid = newUnit.uid, championId = g.championId, star = newStar }
			setSlot(state, keepLoc, newSlotEntry)

			-- Pool items from the three sources; equip up to MaxPerUnit on the
			-- upgraded unit; overflow goes to the item bench.
			ItemService.CarryItemsThroughCombine(player, sourceSlots, newSlotEntry)
			-- Sync the new model's Items attribute so client visuals stay current.
			local UnitServiceMod = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("UnitService"))
			if UnitServiceMod.UpdateItemsAttribute then
				UnitServiceMod.UpdateItemsAttribute(newUnit.model, newSlotEntry.items)
			end
		end
	end
end

return BoardService
