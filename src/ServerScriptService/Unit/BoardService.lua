--[[
	Board + bench mutation: moving units between slots, swapping, and the
	auto-combine rule (3 same champ + same star -> 1 of next star).
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Config    = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))
local Hex       = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Hex"))
local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local Remotes   = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))

local PlayerState = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))
local UnitService = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("UnitService"))

local MoveRejected = Remotes.Get("MoveRejected")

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

local function fmtLoc(loc)
	if type(loc) ~= "table" then return tostring(loc) end
	if loc.kind == "bench" then return string.format("bench[%s]", tostring(loc.index)) end
	if loc.kind == "board" then return string.format("board[%s,%s]", tostring(loc.col), tostring(loc.row)) end
	return tostring(loc.kind)
end

-- Count how many slots on `state.board` are occupied.
local function boardCount(state)
	local n = 0
	for _, slot in pairs(state.board) do
		if slot then n = n + 1 end
	end
	return n
end

-- Pure validator: returns (ok, reason). `unit` is the resolved server-side
-- unit; `from`/`target` are locations; `destSlot` is the slot at target (or
-- nil for empty). The reason codes are stable wire strings — the client maps
-- them to human messages. Order matches the original branching.
local function validateMove(state, unit, from, target, destSlot)
	if not validateLocation(target) then return false, "bad_target" end
	if target.kind == "sell" then return true end   -- sell is its own path

	-- Phase lock: outside planning, only bench-to-bench moves are legal.
	-- Board units are actively fighting and cannot be repositioned mid-combat.
	if not getRoundManager().IsPlanning() then
		if from.kind ~= "bench" or target.kind ~= "bench" then
			return false, "phase_locked"
		end
	end

	-- Same-slot drops: no-op. (Reported so the client toast can stay silent.)
	if from.kind == target.kind then
		if from.kind == "bench" and from.index == target.index then return false, "same_slot" end
		if from.kind == "board" and from.col == target.col and from.row == target.row then
			return false, "same_slot"
		end
	end

	-- Team size cap: bench→empty-board move grows the army; swaps don't.
	if target.kind == "board" and from.kind ~= "board" and not destSlot then
		if boardCount(state) >= (state.level or 1) then
			return false, "team_cap"
		end
	end

	-- Swap target must still have its unit alive (race against combine/sell).
	if destSlot and not context.unitsByUid[destSlot.uid] then
		return false, "no_dest"
	end

	return true
end

-- Wire protocol: `MoveUnit(from, to, expectedUid?)`. Identity is the SLOT
-- — a combine can swap the uid out from under an in-flight drag and the
-- move still resolves to whatever currently sits at the source slot.
-- `expectedUid` is a soft check (logged on mismatch, not enforced).
function BoardService.MoveUnit(player, from, target, expectedUid)
	local function fail(reason, extra)
		print(("[BOARD] MoveUnit reject %s from=%s reason=%s"):format(
			player.Name, fmtLoc(from), tostring(reason)))
		-- "same_slot" is a silent no-op (player clicked-released without moving);
		-- the client shouldn't toast it. Everything else gets a feedback ping.
		if reason ~= "same_slot" then
			MoveRejected:FireClient(player, {
				reason = reason,
				from   = from,
				target = target,
				extra  = extra,
			})
		end
	end

	-- Best-effort visual recovery for early-fail paths: if we can locate
	-- the unit by `expectedUid`, snap its model back to wherever the
	-- server thinks it should be. Without this, a client whose drop the
	-- server rejected pre-resolution would see the unit stranded at the
	-- predicted target.
	local function recoverByExpectedUid()
		if not expectedUid then return end
		local recovered = context.unitsByUid[expectedUid]
		if recovered and recovered.owner == player then
			placeVisual(player, recovered)
		end
	end

	local state = PlayerState.Get(player)
	if not state or state.eliminated then
		recoverByExpectedUid()
		return fail("no_state")
	end

	if type(from) ~= "table" then
		recoverByExpectedUid()
		return fail("bad_from")
	end

	-- Resolve the unit by the client-claimed source slot. We then re-pin to
	-- the server's authoritative `unit.location` for all subsequent slot
	-- writes — if the client's claim drifted (combine mid-drag, malicious
	-- client), the server's truth wins.
	local claimSlot = getSlot(state, from)
	if not claimSlot then
		recoverByExpectedUid()
		return fail("no_unit")
	end

	local uid  = claimSlot.uid
	local unit = context.unitsByUid[uid]
	if not unit or unit.owner ~= player then
		recoverByExpectedUid()
		return fail("no_unit")
	end

	-- Re-pin to server truth. The slot at the *unit's* actual location is
	-- what we read items from and write back to.
	local fromSlot = getSlot(state, unit.location) or claimSlot

	if expectedUid and expectedUid ~= uid then
		print(("[BOARD] MoveUnit %s slot=%s — uid drift (client=%d server=%d), using server identity"):format(
			player.Name, fmtLoc(from), expectedUid, uid))
	end

	-- Stop any in-flight win celebration loop before we move the unit, so
	-- the CombatSim coroutine that's looping UnitAnim.Run isn't fighting
	-- the move's PivotTo on the same frame.
	if unit.model then unit.model:SetAttribute("Celebrating", nil) end

	-- Restore visual on rejection: server's PivotTo overwrites the client's
	-- carry-prediction, snapping the model back to its true slot.
	local function restoreVisual()
		if unit then placeVisual(player, unit) end
	end

	-- Sell path: leave the canonical accept-log, then delegate.
	if target and type(target) == "table" and target.kind == "sell" then
		-- Board units cannot be sold mid-combat; only bench units can.
		if not getRoundManager().IsPlanning() and unit.location.kind == "board" then
			fail("phase_locked")
			restoreVisual()
			return
		end
		print(("[BOARD] MoveUnit %s uid=%d %s -> sell (champ=%s ★%d)"):format(
			player.Name, uid, fmtLoc(unit.location), tostring(unit.championId), unit.star or 1))
		require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopService")).SellUnit(player, uid)
		return
	end

	local destSlot = type(target) == "table" and getSlot(state, target) or nil
	local ok, reason = validateMove(state, unit, unit.location, target, destSlot)
	if not ok then
		fail(reason, reason == "team_cap" and { level = state.level, count = boardCount(state) } or nil)
		restoreVisual()
		return
	end

	print(("[BOARD] MoveUnit %s uid=%d %s -> %s  (champ=%s ★%d)%s"):format(
		player.Name, uid, fmtLoc(unit.location), fmtLoc(target),
		tostring(unit.championId), unit.star or 1,
		destSlot and "  [swap]" or ""))

	local fromLoc = unit.location
	if destSlot then
		-- Swap: dest unit takes our source slot.
		local destUnit = context.unitsByUid[destSlot.uid]
		destUnit.location = fromLoc
		setSlot(state, fromLoc, destSlot)
		placeVisual(player, destUnit)
	else
		setSlot(state, fromLoc, nil)
	end

	unit.location = target
	setSlot(state, target, { uid = uid, championId = unit.championId, star = unit.star, items = fromSlot.items })
	placeVisual(player, unit)

	BoardService.CheckCombines(player)
	PlayerState.PushSnapshot(player)
end

-- Aggregate all of a player's units by (championId, star). Returns first
-- group with 3+ matches, or nil.
-- During combat, board units are actively fighting and are excluded — combines
-- that involve them are deferred until planning starts.
local function findCombineGroup(state)
	local groups = {}
	local planning = getRoundManager().IsPlanning()
	local function addLoc(slot, location)
		if not slot then return end
		local key = slot.championId .. ":" .. slot.star
		groups[key] = groups[key] or { star = slot.star, championId = slot.championId, locs = {} }
		table.insert(groups[key].locs, location)
	end
	for i = 1, Config.Economy.BenchSize do
		addLoc(state.bench[i], { kind = "bench", index = i })
	end
	if planning then
		for hexKey, slot in pairs(state.board) do
			local c, r = Hex.FromKey(hexKey)
			addLoc(slot, { kind = "board", col = c, row = r })
		end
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
	for iter = 1, 32 do
		local g = findCombineGroup(state)
		if not g then
			if iter > 1 then
				print(("[COMBINE] %s — done after %d combine(s)"):format(player.Name, iter - 1))
			end
			return
		end
		local locStr = {}
		for _, loc in ipairs(g.locs) do table.insert(locStr, fmtLoc(loc)) end
		print(("[COMBINE] %s %s ★%d->%d  sources={%s}"):format(
			player.Name, g.championId, g.star, g.star + 1, table.concat(locStr, ", ")))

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
			print(("[COMBINE] %s spawned newUid=%d at %s (★%d)  oldUid=%d destroyed"):format(
				player.Name, newUnit.uid, fmtLoc(keepLoc), newStar, oldUid or -1))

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

-- Auto-fill empty player-board hexes from the bench right before combat
-- starts. TFT-style "fill the field" convenience so the player doesn't
-- waste a round with units sitting idle on the bench after a level-up.
--
-- Selection: best bench units first (star desc → cost desc → bench index
-- as a stable tiebreaker). Placement: melee/ranged-aware — units with
-- range > 1 land on the back row first, range == 1 (melee) on the front
-- row first, so the auto-arranged formation isn't a disaster.
--
-- Returns the number of units placed. No-op (returns 0) for eliminated
-- players or when the board is already at the level cap. Safe to call
-- repeatedly; only fills as many slots as `level - boardCount`.
function BoardService.AutoFillBoard(player)
	local state = PlayerState.Get(player)
	if not state or state.eliminated then return 0 end

	local level = state.level or 1
	local capacity = level - boardCount(state)
	if capacity <= 0 then return 0 end

	-- Pick best units off the bench first. Ties broken by bench index so
	-- the result is deterministic for a given board state.
	local candidates = {}
	for i = 1, Config.Economy.BenchSize do
		local slot = state.bench[i]
		if slot then
			local def = Champions.Get(slot.championId)
			table.insert(candidates, {
				benchIndex = i,
				slot       = slot,
				star       = slot.star or 1,
				cost       = def and def.cost  or 1,
				range      = def and def.range or 1,
			})
		end
	end
	if #candidates == 0 then return 0 end
	table.sort(candidates, function(a, b)
		if a.star ~= b.star then return a.star > b.star end
		if a.cost ~= b.cost then return a.cost > b.cost end
		return a.benchIndex < b.benchIndex
	end)

	-- Scan empty player hexes in front-first or back-first order. Called
	-- per candidate so each placement sees the up-to-date board (earlier
	-- auto-placements are excluded from later candidates' options).
	local function firstEmptyHex(frontFirst)
		local rowFrom, rowTo, rowStep
		if frontFirst then
			-- PlayerRowStart row is the rank closest to the enemy line.
			rowFrom, rowTo, rowStep = Config.Board.PlayerRowStart, Config.Board.Rows - 1, 1
		else
			rowFrom, rowTo, rowStep = Config.Board.Rows - 1, Config.Board.PlayerRowStart, -1
		end
		for row = rowFrom, rowTo, rowStep do
			for col = 0, Config.Board.Cols - 1 do
				if not state.board[Hex.Key(col, row)] then
					return col, row
				end
			end
		end
		return nil
	end

	local placed = 0
	for _, cand in ipairs(candidates) do
		if placed >= capacity then break end
		local frontFirst = (cand.range or 1) <= 1
		local col, row = firstEmptyHex(frontFirst)
		if not col then break end

		local unit = context.unitsByUid[cand.slot.uid]
		if unit and unit.owner == player then
			local from = { kind = "bench", index = cand.benchIndex }
			local to   = { kind = "board", col = col, row = row }
			setSlot(state, from, nil)
			setSlot(state, to, cand.slot)
			unit.location = to
			placeVisual(player, unit)
			placed = placed + 1
		end
	end

	if placed > 0 then
		print(("[AUTOFILL] %s placed %d unit(s) from bench → board"):format(player.Name, placed))
		-- The new board layout might unlock combines (3 of same champ).
		BoardService.CheckCombines(player)
		PlayerState.PushSnapshot(player)
	end
	return placed
end

return BoardService
