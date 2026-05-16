--[[
	BotManager — virtual "AI players" that fill the lobby to a target count.

	Used so a solo player still gets the 8-seat TFT feel. Each bot:
	  • Owns a podium slot (via SlotManager — bots are first-class slot users)
	  • Has a PlayerState entry (health/level/board/etc.) keyed by the bot's
	    pseudo-player table; PlayerState's `states[player]` indexes by table
	    identity, so any "table with UserId/Name/DisplayName" works.
	  • Gets a Little Legend prefab seated on its podium (visual presence).
	  • Has a board snapshot generated from AiOpponent each PvP round, so
	    real players paired against a bot fight a real-looking team.

	Bots intentionally don't run CombatSim. The round loop resolves
	bot-vs-bot pairings via power comparison (see RoundManager.simulateBots).

	Bot UserIds are negative (-1, -2, …) to stay clear of real Roblox userIds
	and let leaderboard / matchmaking treat them as ordinary opponents.
--]]

local ReplicatedStorage   = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Champions    = require(ReplicatedStorage:WaitForChild("Champions"))
local Config       = require(ReplicatedStorage:WaitForChild("Config"))
local PlayerState  = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))
local SlotManager  = require(ServerScriptService:WaitForChild("Player"):WaitForChild("SlotManager"))
local AiOpponent   = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("AiOpponent"))
local Hex          = require(ReplicatedStorage:WaitForChild("Hex"))

local BotManager = {}

local NAMES = {
	"Aether", "Brio", "Cinder", "Drift", "Echo", "Fable", "Glimmer",
	"Halcyon", "Inkling", "Jolt", "Karma", "Lumen", "Mote", "Nyx",
	"Onyx", "Pyre", "Quill", "Rune", "Sable", "Tide", "Umbra",
	"Verve", "Whisp", "Yarn", "Zephyr",
}

local bots          = {}    -- list of bot tables, in creation order
local botsByUserId  = {}    -- [userId(<0)] = bot

local context = {}          -- { seatAvatar(bot, podium), unseatAvatar(bot), setAvatar(podium, opts) }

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
	return {
		UserId      = -index,
		Name        = "Bot_" .. index,
		DisplayName = name,
		IsBot       = true,
	}
end

-- Build a board state for a bot from the AI profile for the given stage.
-- Used both at fill-time and at the start of each PvP round so the bot's
-- visible team scales with the campaign.
local function applyBoardFromAi(bot, stage, round)
	local state = PlayerState.Get(bot)
	if not state then return end
	state.board = {}
	local snapshot = AiOpponent.SnapshotFor(stage, round) or {}
	for _, slot in ipairs(snapshot) do
		state.board[Hex.Key(slot.col, slot.row)] = {
			uid        = nil,             -- bots don't own real Unit instances
			championId = slot.id,
			star       = slot.star,
			items      = nil,
		}
	end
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

		bot.slot   = slot.index
		bot.podium = slot.podium
		bots[#bots + 1] = bot
		botsByUserId[bot.UserId] = bot

		-- Bot's PlayerState mirrors a real player's shape; we never touch the
		-- shop/bench/itemBench paths so those stay empty. Only fields the
		-- round loop reads (health, level, stage, board, eliminated) matter.
		local state = PlayerState.Create(bot, slot.index)
		state.level = 2     -- starts a touch above so they're not free wins R1

		applyBoardFromAi(bot, 1, 1)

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
	-- as the stage progresses (matches the AI profile getting fatter).
	power = power + (state.level or 1) * 1.5
	return power
end

-- Refresh every alive bot's board for the given stage. RoundManager calls
-- this at the start of each PvP round so the bots' mirror-into-the-real
-- player-board team scales with the stage.
function BotManager.RefreshBoards(stage, round)
	for _, bot in ipairs(bots) do
		local state = PlayerState.Get(bot)
		if state and not state.eliminated and (state.health or 0) > 0 then
			state.stage = stage
			state.round = round
			-- Level the bot up gently with stage so power keeps pace.
			state.level = math.max(state.level or 2, math.min(8, 1 + stage))
			applyBoardFromAi(bot, stage, round)
		end
	end
end

-- Called by RoundManager when a bot's HP hits zero. Light wrapper — the
-- real-player markEliminated lives in RoundManager because it needs to
-- write to placementsByPlayer in that closure.
function BotManager.MarkDead(bot)
	local state = PlayerState.Get(bot)
	if not state then return end
	state.eliminated = true
	state.health = 0
	if context.unseatAvatar then context.unseatAvatar(bot) end
end

return BotManager
