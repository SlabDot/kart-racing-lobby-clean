--[[
	BotManager — virtual "AI players" that fill the lobby to a target count.

	Used so a solo player still gets the 8-seat TFT feel. Each bot:
	  • Owns a podium slot (via SlotManager — bots are first-class slot users)
	  • Has a PlayerState entry (health/level/board/etc.) keyed by the bot's
	    pseudo-player table; PlayerState's `states[player]` indexes by table
	    identity, so any "table with UserId/Name/DisplayName" works.
	  • Gets a Little Legend prefab seated on its podium (visual presence).
	  • Has real UnitService models spawned on its podium each round so the
	    board is visible when players spectate a bot's arena.

	AI decisions are delegated entirely to BotBrain. BotManager's job is
	lifecycle: create bots, drive BotBrain each planning phase, own the
	UnitService models that represent the bot's board.

	Bots intentionally don't run CombatSim. The round loop resolves
	bot-vs-bot pairings via power comparison (see RoundManager.simulateBots).

	Bot UserIds are negative (-1, -2, …) to stay clear of real Roblox userIds
	and let leaderboard / matchmaking treat them as ordinary opponents.
--]]

local ReplicatedStorage   = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Champions    = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local Config       = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))
local ShopConfig   = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("ShopConfig"))
local Hex          = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Hex"))
local PlayerState  = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))
local SlotManager  = require(ServerScriptService:WaitForChild("Player"):WaitForChild("SlotManager"))
local BotBrain     = require(ServerScriptService:WaitForChild("Player"):WaitForChild("Bot"):WaitForChild("BotBrain"))
local UnitService  = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("UnitService"))
local UnitRegistry = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("UnitRegistry"))
local ShopPool     = require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopPool"))

local BotManager = {}

-- Difficulty tiers assigned in round-robin order as bots are created.
-- Spread of easy/medium/hard gives the lobby a natural power curve.
local TIERS = { "easy", "easy", "medium", "medium", "medium", "hard", "hard", "hard" }

local NAMES = {
	"Aether", "Brio", "Cinder", "Drift", "Echo", "Fable", "Glimmer",
	"Halcyon", "Inkling", "Jolt", "Karma", "Lumen", "Mote", "Nyx",
	"Onyx", "Pyre", "Quill", "Rune", "Sable", "Tide", "Umbra",
	"Verve", "Whisp", "Yarn", "Zephyr",
}

local bots         = {}    -- list of bot tables, in creation order
local botsByUserId = {}    -- [userId(<0)] = bot

local context = {}         -- { seatAvatar(bot, podium), unseatAvatar(bot), setAvatar(podium, opts) }

function BotManager.Init(opts)
	context = opts or {}
end

local function pickName(used)
	-- Sample names so two bots don't share. Fall back to "Bot N" if we run out.
	for _ = 1, 32 do
		local n = NAMES[math.random(1, #NAMES)]
		if not used[n] then
			used[n] = true
			return n
		end
	end
	return "Bot " .. tostring(#bots + 1)
end

local function makeBot(index, used)
	local name = pickName(used)
	local tier = TIERS[math.min(index, #TIERS)]
	local bot = {
		UserId      = -index,
		Name        = "Bot_" .. index,
		DisplayName = name,
		IsBot       = true,
		brainProfile = BotBrain.CreateProfile(tier),
	}
	return bot
end

-- Destroy all live UnitService models for a bot and clear the tracking table.
local function destroyBotUnits(bot)
	for _, unit in ipairs(bot._units or {}) do
		UnitRegistry.Remove(unit.uid)
		UnitService.Destroy(unit)
	end
	bot._units = {}
end

-- Spawn real UnitService models on the bot's podium for every board and bench
-- slot in state. Existing models are destroyed first so this is idempotent.
function BotManager.SpawnBotUnits(bot)
	destroyBotUnits(bot)

	local state = PlayerState.Get(bot)
	if not state or not bot.podium then return end

	-- Board units
	for hexKey, slot in pairs(state.board or {}) do
		local c, r = Hex.FromKey(hexKey)
		local ok, unit = pcall(UnitService.Spawn, bot.podium, slot.championId,
			{ kind = "board", col = c, row = r }, slot.star)
		if ok and unit then
			table.insert(bot._units, unit)
			slot.uid = unit.uid
			UnitRegistry.Add(unit.uid, unit)
		end
	end

	-- Bench units (spectators see these too, just like a real player's bench)
	for i, slot in pairs(state.bench or {}) do
		if slot and slot.championId then
			local ok, unit = pcall(UnitService.Spawn, bot.podium, slot.championId,
				{ kind = "bench", index = i }, slot.star)
			if ok and unit then
				table.insert(bot._units, unit)
				slot.uid = unit.uid
				UnitRegistry.Add(unit.uid, unit)
			end
		end
	end
end

-- Lazy-require ShopService to avoid a load-order cycle
-- (ShopService → BotManager isn't a real cycle, but lazy is cleaner).
local function getShopService()
	return require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopService"))
end

-- Apply one set of buy/sell decisions returned by BotBrain.Think().
-- Mutates profile.inventory, state.gold, and state.shop in place.
local function applyDecisions(bot, state, plan)
	local inv     = bot.brainProfile.inventory
	local ShopSvc = getShopService()

	-- Level up
	if plan.levelUp
		and state.gold >= Config.Economy.BuyXPCost
		and state.level < ShopConfig.MaxLevel then
		state.gold = state.gold - Config.Economy.BuyXPCost
		state.xp   = (state.xp or 0) + Config.Economy.BuyXPAmount
		BotBrain.ApplyXP(state)
	end

	-- Sell units from inventory
	for _, sell in ipairs(plan.sells) do
		local slot = inv[sell.id]
		if not slot then continue end
		local star    = sell.star or 1
		local copies  = star == 3 and 9 or (star == 2 and 3 or 1)
		local def     = Champions.ById[sell.id]
		local cost    = def and def.cost or 1
		local value   = star == 2 and (cost * 3 - 1)
		             or  star == 3 and (cost * 9 - 1)
		             or  cost
		state.gold = state.gold + value
		for _ = 1, copies do ShopPool.Return(sell.id) end
		if star == 3 then     slot[3] = math.max(0, slot[3] - 1)
		elseif star == 2 then slot[2] = math.max(0, slot[2] - 1)
		else                  slot[1] = math.max(0, slot[1] - 1) end
		if slot[1] == 0 and slot[2] == 0 and slot[3] == 0 then
			inv[sell.id] = nil
		end
	end

	-- Buy from shop
	for _, slotIdx in ipairs(plan.buys) do
		local champId = state.shop[slotIdx]
		if not champId then continue end
		local def = Champions.ById[champId]
		if not def then continue end
		if state.gold < def.cost then continue end
		-- Take from the shared pool (may fail if another player grabbed the last copy).
		if not ShopPool.Take(champId) then
			state.shop[slotIdx] = false
			continue
		end
		state.gold = state.gold - def.cost
		state.shop[slotIdx] = false
		if not inv[champId] then inv[champId] = {0, 0, 0} end
		inv[champId][1] = inv[champId][1] + 1
	end

	BotBrain.AutoUpgrade(inv)
end

-- Full planning phase simulation: income → roll shop → think → buy →
-- optional reroll loop → board layout → spawn models.
local function applyBoardFromBrain(bot, stage, round)
	local state = PlayerState.Get(bot)
	if not state then return end

	-- Income (skip on the very first planning phase of the match).
	if stage > 1 or round > 1 then
		BotBrain.ReceiveIncome(state, state._lastWon)
	end

	local ShopSvc = getShopService()

	-- Roll the shop from the real shared pool so bots compete with
	-- players for champion copies (affects pool availability correctly).
	ShopSvc.Roll(bot)

	-- Planning loop: think → apply → optional reroll (up to 3 iterations).
	for attempt = 1, 3 do
		local plan = BotBrain.Think(state, bot.brainProfile, stage)
		applyDecisions(bot, state, plan)

		if plan.reroll and state.gold >= Config.Economy.RefreshCost then
			state.gold = state.gold - Config.Economy.RefreshCost
			ShopSvc.Roll(bot)
		else
			break
		end
	end

	-- Snapshot current board BEFORE rebuilding so we can carry item assignments
	-- forward to champions that stay on the board next round.
	local prevBoard = state.board

	-- Build board and bench from updated inventory.
	local champList = BotBrain.BuildBoardList(bot.brainProfile, state)
	state.bench     = BotBrain.BuildBenchEntries(bot.brainProfile, state, champList)
	state.board     = BotBrain.LayoutBoard(champList, Config.Board.Cols, Config.Board.PlayerRowStart)

	-- Restore items to champions that carried over; return gear from dropped units.
	BotBrain.CarryBoardItems(prevBoard, state.board, state)

	-- Distribute newly accumulated items (PvE loot, augments, carousel) onto
	-- board units, prioritising strongest troops and pre-combining components.
	BotBrain.AutoEquipItems(state, bot.brainProfile)

	-- Spawn visual models for board AND bench so spectators see the full picture.
	BotManager.SpawnBotUnits(bot)
end

-- Fill bots until total active participants reaches `targetTotal`. Capped at
-- MaxPlayers. Idempotent — calling repeatedly is a no-op once full.
function BotManager.Fill(targetTotal, currentRealCount)
	targetTotal = math.min(targetTotal or Config.MaxPlayers, Config.MaxPlayers)
	local total = (currentRealCount or 0) + #bots
	local need  = targetTotal - total
	if need <= 0 then return end

	local used = {}
	for _, b in ipairs(bots) do used[b.DisplayName] = true end

	for _ = 1, need do
		local botIndex = #bots + 1
		local bot = makeBot(botIndex, used)

		local slot = SlotManager.Assign(bot)
		if not slot then break end   -- arena slots exhausted

		bot.slot              = slot.index
		bot.podium            = slot.podium
		bot._units            = {}
		bot._needsInitialSpawn = true

		bots[#bots + 1]          = bot
		botsByUserId[bot.UserId] = bot

		-- Bot's PlayerState mirrors a real player's shape; we never touch the
		-- shop/bench/itemBench paths so those stay empty. Only fields the
		-- round loop reads (health, level, stage, board, eliminated) matter.
		local state = PlayerState.Create(bot, slot.index)
		state.level = 2     -- starts a touch above so they're not free wins R1

		-- Prepare the initial board via BotBrain (round 1, stage 1).
		-- Do NOT call SpawnBotUnits here — the podium may not be ready yet.
		-- ThinkAll() handles the initial spawn once the arena is up.
		applyBoardFromBrain(bot, 1, 1)
		-- Restore the flag that applyBoardFromBrain may have cleared via SpawnBotUnits
		-- (SpawnBotUnits is safe to call here; podium existence is guarded inside).
		-- The flag signals ThinkAll to call SpawnBotUnits a second time once the
		-- arena is fully initialised, in case podium wasn't ready during Fill.
		bot._needsInitialSpawn = true

		if context.seatAvatar then context.seatAvatar(bot, slot.podium) end
		if context.setAvatar then
			context.setAvatar(slot.podium, {
				displayName = bot.DisplayName,
				hp          = state.health,
				maxHp       = Config.Economy.StartingHealth,
			})
		end
	end
end

function BotManager.All()
	return bots
end

function BotManager.IsBot(p)
	return type(p) == "table" and p.IsBot == true
end

function BotManager.Get(userId)
	return botsByUserId[userId]
end

-- Sum-of-(cost × star²) team power score, used to resolve bot-vs-bot fights.
function BotManager.Power(bot)
	local state = PlayerState.Get(bot)
	if not state then return 0 end
	local power = 0
	for _, slot in pairs(state.board or {}) do
		local def = Champions.Get(slot.championId)
		local cost = (def and def.cost) or 1
		local star = slot.star or 1
		power = power + cost * star * star
	end
	-- Bots also gain a small level-based curve so weak boards still trend up
	-- as the stage progresses (matches the brain getting a fatter roster).
	power = power + (state.level or 1) * 1.5
	return power
end

-- Drive every alive bot through a full planning cycle for the given stage and
-- round. Replaces the old RefreshBoards — call this from RoundManager at the
-- start of the planning phase instead of RefreshBoards.
function BotManager.ThinkAll(stage, round)
	for _, bot in ipairs(bots) do
		local state = PlayerState.Get(bot)
		if state and not state.eliminated and (state.health or 0) > 0 then
			state.stage = stage
			state.round = round
			applyBoardFromBrain(bot, stage, round)
			-- First-time spawn guard: if the podium wasn't ready during Fill,
			-- ThinkAll will catch it here once the arena is initialised.
			if bot._needsInitialSpawn then
				bot._needsInitialSpawn = false
				BotManager.SpawnBotUnits(bot)
			end
		end
	end
end

-- Backward-compat alias so any existing RoundManager calls to RefreshBoards
-- continue to work without modification.
function BotManager.RefreshBoards(stage, round)
	BotManager.ThinkAll(stage, round)
end

-- Store whether the bot won or lost its last combat so BotBrain can apply
-- streak income correctly at the next ReceiveIncome call.
function BotManager.RecordResult(bot, won)
	local state = PlayerState.Get(bot)
	if state then
		state._lastWon = won
	end
end

-- Delegate augment selection to BotBrain so the caller doesn't need to know
-- the bot's internal profile.
function BotManager.PickAugment(bot, augmentIds)
	return BotBrain.PickAugment(augmentIds)
end

-- Grant a champion of the given cost directly into the bot's brain inventory.
-- Used by augment champion_draft and similar effects so the unit shows up on
-- the bot's board in the next planning phase without going through ShopService.
function BotManager.GrantChampionOfCost(bot, cost)
	if not bot or not bot.brainProfile then return end
	local pool = Champions.ByCost and Champions.ByCost[cost]
	if not pool or #pool == 0 then return end
	local champId = pool[math.random(#pool)].id
	BotManager.GrantChampionById(bot, champId)
end

function BotManager.GrantChampionById(bot, champId)
	if not bot or not bot.brainProfile or not champId then return end
	local inv = bot.brainProfile.inventory
	if not inv[champId] then inv[champId] = {0, 0, 0} end
	inv[champId][1] = inv[champId][1] + 1
	BotBrain.AutoUpgrade(inv)
end

-- Called by RoundManager when a bot's HP hits zero.
function BotManager.MarkDead(bot)
	local state = PlayerState.Get(bot)
	if state then
		state.eliminated = true
		state.health = 0
	end
	-- Clean up the bot's board models so they don't litter the podium.
	destroyBotUnits(bot)
	if context.unseatAvatar then context.unseatAvatar(bot) end
end

return BotManager
