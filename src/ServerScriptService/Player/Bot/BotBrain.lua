--[[
    BotBrain — AI decision module for bots.

    Bots now simulate a real player's planning phase: they roll the shop
    (via BotManager / ShopService), evaluate what they see, buy pieces
    that fit their composition, optionally reroll, and level up according
    to a strategy archetype tied to their difficulty tier.

    Strategy archetypes (assigned at profile creation):
        economy     (easy)   — save gold for interest, level slowly, buy carefully
        standard    (medium) — balanced leveling + buying
        fast_level  (hard)   — rush to high level every round, buy whatever is good
        reroll      (hard)   — stay at low level, aggressively reroll for 3-stars

    API:
        CreateProfile(tier)              → profile
        Think(state, profile, stage)     → { levelUp, buys, sells, reroll }
        AutoUpgrade(inventory)           (mutates in place)
        ApplyXP(state)                   (level-up after XP is added to state)
        BuildBoardList(profile, state)   → boardList
        LayoutBoard(champList, cols, r)  → board
        PickAugment(augmentIds)          → id
        ReceiveIncome(state, won)        (mutates state.gold / xp)
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Champions  = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local ShopConfig = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("ShopConfig"))
local Config     = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))
local Augments   = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Augments"))
local Items      = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Items"))

local BotBrain = {}

-- ─── Internal helpers ────────────────────────────────────────────────────────

local math_random = math.random
local math_floor  = math.floor
local math_min    = math.min
local math_max    = math.max

local RARITY_WEIGHT = { prismatic = 10, gold = 6, silver = 2 }
local STAT_KINDS    = { stat_ad = true, stat_as = true, stat_hp = true,
                        stat_armor = true, stat_mr = true }

local ALL_TRAITS = (function()
    local seen, list = {}, {}
    for _, c in ipairs(Champions.List) do
        for _, t in ipairs(c.traits) do
            if not seen[t] then seen[t] = true; list[#list + 1] = t end
        end
    end
    return list
end)()

local function randChoice(t)   return t[math_random(1, #t)] end

local function pickPreferredTraits()
    local copy = {}
    for i, t in ipairs(ALL_TRAITS) do copy[i] = t end
    local n = #copy
    for i = 1, 2 do
        local j = math_random(i, n)
        copy[i], copy[j] = copy[j], copy[i]
    end
    return { copy[1], copy[2] }
end

local function hasPreferredTrait(champDef, preferredTraits)
    for _, pt in ipairs(preferredTraits) do
        for _, ct in ipairs(champDef.traits) do
            if ct == pt then return true end
        end
    end
    return false
end

-- Score a champion for purchase consideration.
local function scoreForBuy(champDef, inventory, preferredTraits)
    local score = champDef.cost
    if hasPreferredTrait(champDef, preferredTraits) then score = score + 4 end
    local slot = inventory[champDef.id]
    if slot then
        if slot[1] >= 2 then score = score + 8  end  -- 2 copies → close to 2-star
        if slot[2] >= 2 then score = score + 15 end  -- 2 2-stars → close to 3-star
    end
    return score
end

-- Score a unit already in inventory for board placement priority.
local function scoreForBoard(id, slot, preferredTraits)
    local def = Champions.ById[id]
    if not def then return 0 end
    local star = slot[3] > 0 and 3 or (slot[2] > 0 and 2 or (slot[1] > 0 and 1 or 0))
    if star == 0 then return 0 end
    local traitBonus = hasPreferredTrait(def, preferredTraits) and 6 or 0
    return star * star * def.cost + traitBonus
end

-- Center-out column ordering.
local function centerOutCols(cols)
    local order = {}
    local mid   = (cols - 1) / 2
    order[1]    = math_floor(mid)
    local left  = math_floor(mid) - 1
    local right = math_floor(mid) + 1
    while left >= 0 or right < cols do
        if right < cols then order[#order + 1] = right; right = right + 1 end
        if left  >= 0   then order[#order + 1] = left;  left  = left  - 1 end
    end
    return order
end

local function xpToNext(level)
    return ShopConfig.XpToNext[level] or math.huge
end

local function tryLevelUp(state)
    while state.level < ShopConfig.MaxLevel do
        local need = xpToNext(state.level)
        if state.xp >= need then
            state.xp   = state.xp   - need
            state.level = state.level + 1
        else
            break
        end
    end
end

-- ─── Strategy configs ─────────────────────────────────────────────────────────
--
--  goldReserve   : target minimum gold to keep (for interest income)
--  levelThreshold: only consider leveling if gold >= this AFTER reserving
--  levelChance   : probability of actually leveling when conditions are met
--  maxLevelOffset: max level = min(stage + offset, MaxLevel)
--  buyThreshold  : minimum scoreForBuy to purchase a card
--  maxCostOffset : only buy cost-N champs where N <= stage + offset
--  maxRerolls    : max shop refreshes per planning phase
--  rerollAt      : reroll if bought fewer than this many cards
--  sellThreshold : sell board candidates with scoreForBoard <= this (neg = never)

local STRATEGY = {
    economy = {
        levelChance     = 0.25,
        goldReserve     = 50,
        levelThreshold  = 50,
        maxLevelOffset  = 0,
        buyThreshold    = 5,
        maxCostOffset   = 0,
        maxRerolls      = 0,
        rerollAt        = 99,   -- never reroll
        sellThreshold   = 1,
    },
    standard = {
        levelChance     = 0.65,
        goldReserve     = 20,
        levelThreshold  = 28,
        maxLevelOffset  = 1,
        buyThreshold    = 2,
        maxCostOffset   = 1,
        maxRerolls      = 1,
        rerollAt        = 1,    -- reroll if 0 or 1 cards bought
        sellThreshold   = 0,
    },
    fast_level = {
        levelChance     = 0.95,
        goldReserve     = 4,
        levelThreshold  = 4,    -- level whenever affordable
        maxLevelOffset  = 3,
        buyThreshold    = 0,    -- buy anything
        maxCostOffset   = 2,
        maxRerolls      = 0,
        rerollAt        = 99,
        sellThreshold   = -1,   -- never sell
    },
    reroll = {
        levelChance     = 0.40,
        goldReserve     = 2,
        levelThreshold  = 999,  -- essentially never level above target
        maxLevelOffset  = -1,   -- stay one level behind stage (low level = more cheap champs)
        buyThreshold    = 4,    -- strict: only buy good comp pieces
        maxCostOffset   = 0,
        maxRerolls      = 3,
        rerollAt        = 0,    -- always reroll at least once
        sellThreshold   = 3,    -- aggressively sell off-comp junk
    },
}

-- ─── Public API ───────────────────────────────────────────────────────────────

--[[
    Create a persistent bot profile.
    tier: "easy" | "medium" | "hard"
]]
function BotBrain.CreateProfile(tier)
    local style
    if tier == "easy" then
        style = "economy"
    elseif tier == "medium" then
        style = "standard"
    else
        -- Hard bots split 50/50 between rush-level and reroll strategies.
        style = math_random() < 0.5 and "fast_level" or "reroll"
    end
    return {
        tier            = tier,
        style           = style,
        preferredTraits = pickPreferredTraits(),
        inventory       = {},   -- [championId] = { count1, count2, count3 }
        augments        = {},
    }
end

--[[
    Evaluate the current shop and return decisions for the planning phase.

    state  — player state table (read: gold, level, xp, shop)
    profile — bot brain profile (read: tier, style, preferredTraits, inventory)
    stage  — current stage number

    Returns:
        levelUp : boolean        — should caller deduct gold and buy XP?
        buys    : { slotIndex }  — shop slot indices to purchase
        sells   : { {id, star} } — units to sell from inventory
        reroll  : boolean        — should caller pay 2g and re-roll the shop?
]]
function BotBrain.Think(state, profile, stage)
    local strat = STRATEGY[profile.style] or STRATEGY.standard
    local inv   = profile.inventory
    local shop  = state.shop or {}

    -- ── 1. Level-up decision ─────────────────────────────────────────────────
    local levelUp    = false
    local maxLevel   = math_min(stage + (strat.maxLevelOffset or 1), ShopConfig.MaxLevel)
    maxLevel         = math_max(maxLevel, 1)
    local goldNeeded = Config.Economy.BuyXPCost + strat.goldReserve
    if state.level < maxLevel
        and state.gold >= goldNeeded
        and state.gold >= strat.levelThreshold
        and math_random() < strat.levelChance then
        levelUp = true
    end

    local goldLeft = state.gold - (levelUp and Config.Economy.BuyXPCost or 0)

    -- ── 2. Buy decisions ─────────────────────────────────────────────────────
    local buys       = {}
    local maxCost    = math_min(stage + (strat.maxCostOffset or 1), 5)

    for slotIdx, champId in ipairs(shop) do
        if champId then
            local def = Champions.ById[champId]
            if def and def.cost <= maxCost then
                local cost  = def.cost
                local avail = goldLeft - strat.goldReserve
                if avail >= cost then
                    local score = scoreForBuy(def, inv, profile.preferredTraits)
                    if score >= strat.buyThreshold then
                        table.insert(buys, slotIdx)
                        goldLeft = goldLeft - cost
                    end
                end
            end
        end
    end

    -- ── 3. Reroll decision ───────────────────────────────────────────────────
    local reroll = false
    if #buys < strat.rerollAt
        and goldLeft >= Config.Economy.RefreshCost
        and goldLeft - Config.Economy.RefreshCost >= strat.goldReserve then
        reroll = true
    end

    -- ── 4. Sell decisions ────────────────────────────────────────────────────
    -- Sell low-scoring units when inventory is over a reasonable buffer.
    local sells      = {}
    local boardCap   = state.level or 2
    local maxInvSize = boardCap + 7   -- keep a healthy bench buffer

    local candidates = {}
    for id, slot in pairs(inv) do
        local star = slot[3] > 0 and 3 or (slot[2] > 0 and 2 or (slot[1] > 0 and 1 or 0))
        if star > 0 then
            table.insert(candidates, {
                id    = id,
                star  = star,
                score = scoreForBoard(id, slot, profile.preferredTraits),
                -- Never sell units close to combining — having 2+ copies of a champ
                -- means we're working toward a 2-star or 3-star; keep them.
                protected = (slot[1] >= 2 or slot[2] >= 1),
            })
        end
    end

    if #candidates > maxInvSize then
        table.sort(candidates, function(a, b) return a.score < b.score end)
        local toSell = #candidates - maxInvSize
        for i = 1, math_min(toSell, #candidates) do
            local c = candidates[i]
            if not c.protected and c.score <= strat.sellThreshold then
                table.insert(sells, { id = c.id, star = c.star })
            end
        end
    end

    return {
        levelUp = levelUp,
        buys    = buys,
        sells   = sells,
        reroll  = reroll,
    }
end

-- Expose auto-upgrade so BotManager can call it after applying buys.
function BotBrain.AutoUpgrade(inventory)
    for _, slot in pairs(inventory) do
        while slot[1] >= 3 do slot[1] = slot[1] - 3; slot[2] = slot[2] + 1 end
        while slot[2] >= 3 do slot[2] = slot[2] - 3; slot[3] = slot[3] + 1 end
    end
end

-- Apply XP to state and level up if thresholds are crossed.
function BotBrain.ApplyXP(state)
    tryLevelUp(state)
    if state.level >= ShopConfig.MaxLevel then state.xp = 0 end
end

--[[
    Build an ordered board candidate list from the bot's current inventory.
    Returns the same shape as the old Think() boardList.
]]
function BotBrain.BuildBoardList(profile, state)
    local inv        = profile.inventory
    local candidates = {}
    for id, slot in pairs(inv) do
        local star = slot[3] > 0 and 3 or (slot[2] > 0 and 2 or (slot[1] > 0 and 1 or 0))
        if star > 0 then
            table.insert(candidates, {
                id    = id,
                star  = star,
                score = scoreForBoard(id, slot, profile.preferredTraits),
            })
        end
    end
    table.sort(candidates, function(a, b) return a.score > b.score end)

    local boardList = {}
    local maxSlots  = math_min(state.level or 2, #candidates)
    for i = 1, maxSlots do
        local c = candidates[i]
        boardList[#boardList + 1] = { championId = c.id, star = c.star, items = {} }
    end
    return boardList
end

--[[
    Build state.bench entries for all inventory units NOT selected for the board.
    champList is the output of BuildBoardList (the units going on the board).
    Returns a dense array of bench slot tables { uid=nil, championId, star, items }.
]]
function BotBrain.BuildBenchEntries(profile, state, champList)
    local benchSize = Config.Board.BenchSize or 9

    -- Count how many of each champion are already on the board.
    local boardCount = {}
    for _, entry in ipairs(champList) do
        boardCount[entry.championId] = (boardCount[entry.championId] or 0) + 1
    end

    local bench    = {}
    local benchIdx = 1

    for id, slot in pairs(profile.inventory) do
        if benchIdx > benchSize then break end
        local onBoard = boardCount[id] or 0

        -- Clone star counts and deduct board usage (consume highest star first).
        local rem = { slot[1], slot[2], slot[3] }
        for _ = 1, onBoard do
            if     rem[3] > 0 then rem[3] = rem[3] - 1
            elseif rem[2] > 0 then rem[2] = rem[2] - 1
            elseif rem[1] > 0 then rem[1] = rem[1] - 1 end
        end

        -- Remaining copies go to bench, highest star first.
        for star = 3, 1, -1 do
            for _ = 1, rem[star] do
                if benchIdx > benchSize then break end
                bench[benchIdx] = { uid = nil, championId = id, star = star, items = {} }
                benchIdx        = benchIdx + 1
            end
        end
    end

    return bench
end

--[[
    After LayoutBoard creates a fresh board, carry item assignments forward from
    the previous board. Champions still on the board keep their gear; gear from
    champions that fell off the board is returned to state.itemBench.
]]
function BotBrain.CarryBoardItems(prevBoard, newBoard, state)
    -- Map: championId → old items array
    local prev = {}
    for _, slot in pairs(prevBoard or {}) do
        if slot and slot.championId and slot.items and next(slot.items) then
            prev[slot.championId] = slot.items
        end
    end
    if not next(prev) then return end

    -- Assign to matching champions on the new board (first match wins)
    for _, slot in pairs(newBoard or {}) do
        if slot and slot.championId and prev[slot.championId] then
            slot.items         = prev[slot.championId]
            prev[slot.championId] = nil
        end
    end

    -- Return items from displaced champions to itemBench
    for _, oldItems in pairs(prev) do
        for i = 1, Items.MaxPerUnit do
            local id = oldItems[i]
            if id then
                for j = 1, Items.BenchSize do
                    if not state.itemBench[j] then
                        state.itemBench[j] = id
                        break
                    end
                end
            end
        end
    end
end

--[[
    Full item equip pass — runs every planning phase after board and bench are
    built.  Implements three design goals:

      1. Pre-combine  — pair up components from itemBench into completed items
                        before placing anything, so slots don't get clogged.
      2. Best units first — completed items land on the highest-star / highest-
                        cost units.  Easy bots have more noise (less optimal),
                        hard bots place near-perfectly.
      3. Post-combine — after all new items are placed, scan each unit for two
                        components that combine and merge them (catches the case
                        where a carried-over component + a new one are compatible).
]]
function BotBrain.AutoEquipItems(state, profile)
    -- Drain the item bench.
    local raw = {}
    for i = 1, Items.BenchSize do
        if state.itemBench[i] then
            raw[#raw + 1]      = state.itemBench[i]
            state.itemBench[i] = nil
        end
    end
    if #raw == 0 then return end

    -- ── Phase 1: pre-combine component pairs ────────────────────────────────
    local components = {}
    local finalItems = {}   -- items that will actually be distributed to units
    for _, id in ipairs(raw) do
        local def = Items.Get(id)
        if def and def.kind == "component" then
            components[#components + 1] = id
        else
            finalItems[#finalItems + 1] = id
        end
    end

    local usedComp = {}
    for i = 1, #components do
        if usedComp[i] then continue end
        for j = i + 1, #components do
            if usedComp[j] then continue end
            local recipe = Items.Recipe(components[i], components[j])
            if recipe then
                finalItems[#finalItems + 1] = recipe
                usedComp[i] = true
                usedComp[j] = true
                break
            end
        end
    end
    for i, comp in ipairs(components) do
        if not usedComp[i] then finalItems[#finalItems + 1] = comp end
    end

    if #finalItems == 0 then return end

    -- ── Phase 2: score and order board slots by unit strength ────────────────
    -- Difficulty noise: easy bots misplace items ~70% of their score variance;
    -- hard bots are near-optimal (5% noise).
    local tier  = profile and profile.tier or "medium"
    local noise = tier == "easy" and 0.70 or (tier == "hard" and 0.05 or 0.25)

    local slots = {}
    for _, slot in pairs(state.board or {}) do
        if slot and slot.championId then
            local def       = Champions.ById[slot.championId]
            local cost      = def and def.cost or 1
            local star      = slot.star or 1
            local baseScore = star * star * cost
            -- Add random noise scaled by difficulty so bots don't all play identically.
            slots[#slots + 1] = {
                slot      = slot,
                score     = baseScore + math_random() * noise * 20,
                baseScore = baseScore,
            }
        end
    end
    -- Strongest (highest score) first.
    table.sort(slots, function(a, b) return a.score > b.score end)

    -- Completed items should land on the strongest units before components fill slots.
    table.sort(finalItems, function(a, b)
        local ka = (Items.Get(a) and Items.Get(a).kind) or "component"
        local kb = (Items.Get(b) and Items.Get(b).kind) or "component"
        return ka == "completed" and kb ~= "completed"
    end)

    -- ── Phase 3: distribute items onto units ─────────────────────────────────
    local function firstEmpty(s)
        if not s.items then return 1 end
        for i = 1, Items.MaxPerUnit do
            if s.items[i] == nil then return i end
        end
        return nil
    end

    for _, itemId in ipairs(finalItems) do
        for _, entry in ipairs(slots) do
            local idx = firstEmpty(entry.slot)
            if idx then
                entry.slot.items         = entry.slot.items or {}
                entry.slot.items[idx]    = itemId
                break
            end
        end
    end

    -- ── Phase 4: post-combine pass ───────────────────────────────────────────
    -- A unit may now have two components (one carried from last round + one just
    -- assigned).  Scan each unit and merge any combinable component pair.
    for _, entry in ipairs(slots) do
        local s = entry.slot
        if not s.items then continue end
        for i = 1, Items.MaxPerUnit do
            local a = s.items[i]
            if not a then continue end
            local defA = Items.Get(a)
            if not defA or defA.kind ~= "component" then continue end
            for j = i + 1, Items.MaxPerUnit do
                local b = s.items[j]
                if not b then continue end
                local defB = Items.Get(b)
                if not defB or defB.kind ~= "component" then continue end
                local recipe = Items.Recipe(a, b)
                if recipe then
                    s.items[i] = recipe
                    s.items[j] = nil
                    break
                end
            end
        end
    end
end

--[[
    Layout a champion list onto board hex-slots.
    Melee (range ≤ 1) → front row; ranged → back row.
    Columns filled center-out.
]]
function BotBrain.LayoutBoard(champList, cols, playerRowStart)
    cols           = cols           or Config.Board.Cols
    playerRowStart = playerRowStart or Config.Board.PlayerRowStart

    local frontRow   = playerRowStart
    local backRow    = playerRowStart + 1
    local frontQueue = {}
    local backQueue  = {}

    for _, entry in ipairs(champList) do
        local def = Champions.ById[entry.championId]
        if def then
            if def.range <= 1 then frontQueue[#frontQueue + 1] = entry
            else                   backQueue[#backQueue  + 1] = entry end
        end
    end

    local colOrder = centerOutCols(cols)
    local board    = {}

    local function fillRow(queue, row)
        local ci = 1
        for _, entry in ipairs(queue) do
            local col = colOrder[ci]; if col == nil then break end
            board[col .. "," .. row] = {
                uid        = nil,
                championId = entry.championId,
                star       = entry.star or 1,
                items      = nil,
            }
            ci = ci + 1
        end
    end

    fillRow(frontQueue, frontRow)
    fillRow(backQueue,  backRow)
    return board
end

--[[
    Pick one augment. Prefers prismatic > gold > silver, then stat augments.
]]
function BotBrain.PickAugment(augmentIds)
    if not augmentIds or #augmentIds == 0 then return nil end
    local best, bestScore = nil, -1
    for _, id in ipairs(augmentIds) do
        local def = Augments.Defs and Augments.Defs[id]
        if def then
            local score = (RARITY_WEIGHT[def.rarity] or 1)
                        + ((def.kind and STAT_KINDS[def.kind]) and 3 or 0)
                        + math_random()
            if score > bestScore then bestScore = score; best = id end
        end
    end
    return best or randChoice(augmentIds)
end

--[[
    Simulate one round of income.
    Mutates state.gold and state.xp.
]]
function BotBrain.ReceiveIncome(state, won)
    local eco    = Config.Economy
    local income = eco.IncomePerRound or 5
    local interest = math_min(math_floor(state.gold / 10), eco.InterestMax or 5)
    income = income + interest
    if won then income = income + 1 end
    state.gold = state.gold + income
    state.xp   = (state.xp or 0) + (eco.XPPerRound or 2)
    tryLevelUp(state)
end

return BotBrain
