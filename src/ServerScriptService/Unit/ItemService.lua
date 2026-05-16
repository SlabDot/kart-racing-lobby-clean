--[[
	ItemService — server-side item engine.

	Public API:
	  ItemService.Init(opts)
	  ItemService.EquipItem(player, itemBenchIdx, unitUid)
	  ItemService.GrantComponents(player, count)
	  ItemService.ReturnItemsToBench(player, items)
	  ItemService.CarryItemsThroughCombine(player, sourceUnits, keepLoc)
	  ItemService.BindRemotes()

	Engine logic only — no hard-coded item ids. Everything goes through
	Items.Get / Items.Recipe / Items.AllComponents so adding items is
	purely a data edit in ReplicatedStorage/Items.lua.
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Items   = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Items"))
local Remotes = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))

local PlayerState = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))

local ItemService = {}

local context = {}
function ItemService.Init(opts)
	context.unitsByUid = opts.unitsByUid
	context.podiumForPlayer = opts.podiumForPlayer
end

local function slotForUnit(state, uid)
	for hexKey, slot in pairs(state.board) do
		if slot and slot.uid == uid then
			return slot, { kind = "board", key = hexKey }
		end
	end
	for i, slot in pairs(state.bench) do
		if slot and slot.uid == uid then
			return slot, { kind = "bench", index = i }
		end
	end
	return nil, nil
end

local function pushItemsVisual(player, slot)
	if not slot or not slot.uid then return end
	local unit = context.unitsByUid[slot.uid]
	if not unit or not unit.model then return end
	-- UnitService exposes a helper that writes the model attribute used by
	-- the client item visualizer. Lazy-required so we don't form a cycle.
	local UnitService = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("UnitService"))
	if UnitService.UpdateItemsAttribute then
		UnitService.UpdateItemsAttribute(unit.model, slot.items)
	end
end

-- Append item to itemBench, dropping silently if the bench is full.
local function pushToItemBench(state, itemId)
	if not itemId then return false end
	for i = 1, Items.BenchSize do
		if state.itemBench[i] == nil then
			state.itemBench[i] = itemId
			return true
		end
	end
	return false
end

-- Pack the itemBench so there are no holes: items shift toward index 1.
-- Called after any path that nils out a slot.
local function compactItemBench(state)
	local packed = {}
	for i = 1, Items.BenchSize do
		if state.itemBench[i] ~= nil then
			table.insert(packed, state.itemBench[i])
		end
	end
	for i = 1, Items.BenchSize do
		state.itemBench[i] = packed[i]
	end
end

local function countUnitItems(slot)
	if not slot.items then return 0 end
	local n = 0
	for _ = 1, #slot.items do n = n + 1 end
	return n
end

local function firstEmptyItemSlot(items)
	for i = 1, Items.MaxPerUnit do
		if items[i] == nil then return i end
	end
	return nil
end

-- Try to combine an incoming component with an existing component on the
-- unit. Returns true if a combine happened (slot mutated in place).
local function tryCombineOnUnit(slot, newItemId)
	if not Items.IsComponent(newItemId) then return false end
	slot.items = slot.items or {}
	for i, existing in pairs(slot.items) do
		if existing and Items.IsComponent(existing) then
			local recipe = Items.Recipe(existing, newItemId)
			if recipe then
				slot.items[i] = recipe
				return true
			end
		end
	end
	return false
end

-- ─── Public actions ────────────────────────────────────────────────────────

function ItemService.EquipItem(player, itemBenchIdx, unitUid)
	local state = PlayerState.Get(player)
	if not state or state.eliminated then return end

	-- Item use is legal during combat too. Note: items equipped mid-combat
	-- don't retroactively apply to the active CombatSim — combatant stats
	-- were snapshotted at combat start. The visual updates and the item
	-- counts for next round, which matches TFT.
	if type(itemBenchIdx) ~= "number" or type(unitUid) ~= "number" then return end

	local slot = slotForUnit(state, unitUid)
	if not slot then return end

	-- Special: index 0 = the always-available Remover utility. Returns the
	-- unit's items to the player's inventory; doesn't consume any bench slot.
	if itemBenchIdx == 0 then
		if slot.items and next(slot.items) ~= nil then
			ItemService.ReturnItemsToBench(player, slot)
			pushItemsVisual(player, slot)
			PlayerState.PushSnapshot(player)
		end
		return
	end

	local itemId = state.itemBench[itemBenchIdx]
	if not itemId or not Items.Get(itemId) then return end

	-- Drop into the first empty slot. No auto-combine on equip — each item
	-- occupies its own slot so the second/third item land in slots 2 and 3
	-- where the player can see them. Recipe-based crafting will live in an
	-- inventory-side flow later (drag item-onto-item in the bench).
	slot.items = slot.items or {}
	local emptySlot = firstEmptyItemSlot(slot.items)
	if not emptySlot then return end         -- 3 slots full → silent reject
	slot.items[emptySlot] = itemId

	state.itemBench[itemBenchIdx] = nil
	compactItemBench(state)                  -- shift remaining items up
	pushItemsVisual(player, slot)
	PlayerState.PushSnapshot(player)
end

-- Return all items currently on a slot back to the player's item bench.
-- Used by ShopService.SellUnit.
function ItemService.ReturnItemsToBench(player, slot)
	local state = PlayerState.Get(player)
	if not state or not slot or not slot.items then return end
	for _, id in pairs(slot.items) do
		if id then pushToItemBench(state, id) end
	end
	slot.items = nil
end

-- Pool items from the three source slots being combined, equip up to
-- MaxPerUnit on the keep slot (preferring completed items), spill the rest
-- to the item bench. Called by BoardService.CheckCombines.
function ItemService.CarryItemsThroughCombine(player, sourceSlots, keepSlot)
	local state = PlayerState.Get(player)
	if not state then return end
	local pool = {}
	for _, src in ipairs(sourceSlots) do
		if src and src.items then
			for _, id in pairs(src.items) do
				if id then table.insert(pool, id) end
			end
		end
	end

	-- Priority: completed items first, then components.
	table.sort(pool, function(a, b)
		local ka = Items.Get(a) and Items.Get(a).kind or "component"
		local kb = Items.Get(b) and Items.Get(b).kind or "component"
		if ka == kb then return false end
		return ka == "completed"  -- completed before component
	end)

	keepSlot.items = {}
	local equipped = 0
	for _, id in ipairs(pool) do
		if equipped < Items.MaxPerUnit then
			table.insert(keepSlot.items, id)
			equipped = equipped + 1
		else
			pushToItemBench(state, id)   -- overflow; drops silently if bench full
		end
	end
end

-- Push a random completed item id to the player's item bench. Used by
-- the Space God "completed_item" offer kind.
function ItemService.GrantCompletedItem(player)
	local state = PlayerState.Get(player)
	if not state then return end
	local completed = Items.AllCompleted()
	if #completed == 0 then return end
	local id = completed[math.random(1, #completed)]
	pushToItemBench(state, id)
	PlayerState.PushSnapshot(player)
end

-- Push a SPECIFIC component id to the player's item bench. Used by the
-- carousel where each pedestal has a pre-rolled component the picker takes.
function ItemService.GrantComponent(player, componentId)
	local state = PlayerState.Get(player)
	if not state or not componentId then return end
	pushToItemBench(state, componentId)
	PlayerState.PushSnapshot(player)
end

-- Drop N random components into the player's item bench (PvE reward).
function ItemService.GrantComponents(player, count)
	local state = PlayerState.Get(player)
	if not state then return end
	local components = Items.AllComponents()
	if #components == 0 then return end
	for _ = 1, count do
		local id = components[math.random(1, #components)]
		pushToItemBench(state, id)
	end
	PlayerState.PushSnapshot(player)
end

function ItemService.BindRemotes()
	Remotes.Get("EquipItem").OnServerEvent:Connect(function(player, itemBenchIdx, unitUid)
		ItemService.EquipItem(player, itemBenchIdx, unitUid)
	end)
end

return ItemService
