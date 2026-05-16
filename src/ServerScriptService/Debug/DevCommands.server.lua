--[[
	DevCommands — cheat / debug chat commands for development.

	All commands are prefixed with "/" and only work for authorized users
	(the game's CreatorId, or anyone in ALLOWED_USERIDS).

	Commands:
	  /skip                   — end the current phase immediately
	  /stage <N>              — jump to stage N, round 1
	  /round <S> <R>          — jump to stage S, round R
	  /gold <N>               — give yourself N gold (default 50)
	  /level <N>              — set your level to N
	  /item                   — give a random completed item
	  /items <N>              — give N random components
	  /health <N>             — set your HP to N (default max)
	  /orb                    — spawn a loot orb on your board (random tier)
	  /augment                — trigger an augment pick round immediately
	  /status                 — print current stage/round/phase to console

	Usage in Roblox chat: /skip  or  /gold 100  etc.
--]]

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

-- Lazy requires (RoundManager may not be loaded yet at bind time)
local function getRoundManager()
	return require(ServerScriptService:WaitForChild("Round"):WaitForChild("RoundManager"))
end
local function getPlayerState()
	return require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))
end
local function getShopService()
	return require(ServerScriptService:WaitForChild("Shop"):WaitForChild("ShopService"))
end
local function getItems()
	return require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Items"))
end
local function getPickupService()
	return require(ServerScriptService:WaitForChild("Player"):WaitForChild("PickupService"))
end
local function getConfig()
	return require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))
end
local function getShopConfig()
	return require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("ShopConfig"))
end

-- ─── Auth ─────────────────────────────────────────────────────────────────

local ALLOWED_USERIDS = {
	-- Add team members' Roblox UserIds here:
	-- 123456789,
}

local function isAuthorized(player)
	if game.CreatorId == player.UserId then return true end
	if game.CreatorType == Enum.CreatorType.Group then
		-- Allow group owner too
	end
	for _, uid in ipairs(ALLOWED_USERIDS) do
		if uid == player.UserId then return true end
	end
	-- In Studio (offline play) allow everyone
	return game:GetService("RunService"):IsStudio()
end

-- ─── Helpers ─────────────────────────────────────────────────────────────

local function notify(player, msg)
	-- Print to server console + local output so the dev sees it
	print(string.format("[DevCmd] %s → %s", player.Name, msg))
end

local function levelUpFromXP(state, ShopConfig)
	while state.level < ShopConfig.MaxLevel do
		local need = ShopConfig.XpToNext[state.level]
		if need and state.xp >= need then
			state.xp   = state.xp - need
			state.level = state.level + 1
		else break end
	end
end

-- ─── Command handlers ─────────────────────────────────────────────────────

local COMMANDS = {}

COMMANDS["skip"] = function(player, _args)
	getRoundManager().SkipPhase()
	notify(player, "Phase skipped")
end

COMMANDS["stage"] = function(player, args)
	local s = tonumber(args[1]) or 1
	getRoundManager().JumpTo(s, 1)
	notify(player, string.format("Jumping to stage %d-1", s))
end

COMMANDS["round"] = function(player, args)
	local s = tonumber(args[1]) or 1
	local r = tonumber(args[2]) or 1
	getRoundManager().JumpTo(s, r)
	notify(player, string.format("Jumping to %d-%d", s, r))
end

COMMANDS["gold"] = function(player, args)
	local amount = tonumber(args[1]) or 50
	local PlayerState = getPlayerState()
	local state = PlayerState.Get(player)
	if not state then return end
	state.gold = state.gold + amount
	PlayerState.PushSnapshot(player)
	notify(player, string.format("+%d gold (now %d)", amount, state.gold))
end

COMMANDS["level"] = function(player, args)
	local lvl = tonumber(args[1]) or 8
	local PlayerState = getPlayerState()
	local ShopConfig  = getShopConfig()
	local state = PlayerState.Get(player)
	if not state then return end
	state.level = math.clamp(lvl, 1, ShopConfig.MaxLevel)
	state.xp    = 0
	PlayerState.PushSnapshot(player)
	notify(player, string.format("Level set to %d", state.level))
end

COMMANDS["item"] = function(player, _args)
	local PlayerState = getPlayerState()
	local Items       = getItems()
	local state = PlayerState.Get(player)
	if not state then return end
	local completed = Items.AllCompleted()
	if #completed == 0 then notify(player, "No completed items defined"); return end
	local id = completed[math.random(1, #completed)]
	for i = 1, Items.BenchSize do
		if state.itemBench[i] == nil then
			state.itemBench[i] = id
			PlayerState.PushSnapshot(player)
			local def = Items.Get(id)
			notify(player, "+ " .. (def and def.name or id))
			return
		end
	end
	notify(player, "Item bench full")
end

COMMANDS["items"] = function(player, args)
	local n = math.clamp(tonumber(args[1]) or 1, 1, 9)
	local PlayerState = getPlayerState()
	local Items       = getItems()
	local state = PlayerState.Get(player)
	if not state then return end
	local comps = Items.AllComponents()
	if #comps == 0 then notify(player, "No components defined"); return end
	local given = 0
	for _ = 1, n do
		local id = comps[math.random(1, #comps)]
		for i = 1, Items.BenchSize do
			if state.itemBench[i] == nil then
				state.itemBench[i] = id
				given = given + 1; break
			end
		end
	end
	PlayerState.PushSnapshot(player)
	notify(player, string.format("+%d component(s)", given))
end

COMMANDS["health"] = function(player, args)
	local PlayerState = getPlayerState()
	local Config      = getConfig()
	local state = PlayerState.Get(player)
	if not state then return end
	local hp = tonumber(args[1]) or Config.Economy.StartingHealth
	state.health = math.clamp(hp, 1, Config.Economy.StartingHealth)
	PlayerState.PushSnapshot(player)
	notify(player, string.format("HP set to %d", state.health))
end

COMMANDS["orb"] = function(player, _args)
	local ShopService    = getShopService()
	local PickupService  = getPickupService()
	local PlayerState    = getPlayerState()
	local state = PlayerState.Get(player)
	if not state then return end
	local podium = ShopService.PodiumFor(player)
	if not podium then notify(player, "No podium found"); return end
	PickupService.SpawnRoundLoot(podium, { stage = state.stage or 1 })
	notify(player, "Orb spawned on your board")
end

COMMANDS["augment"] = function(player, _args)
	local AugmentService = require(ServerScriptService:WaitForChild("Round"):WaitForChild("Services"):WaitForChild("AugmentService"))
	task.spawn(function()
		AugmentService.Run(30)
	end)
	notify(player, "Augment pick started (30s window)")
end

COMMANDS["xp"] = function(player, args)
	local amount = tonumber(args[1]) or 20
	local PlayerState = getPlayerState()
	local ShopConfig  = getShopConfig()
	local state = PlayerState.Get(player)
	if not state then return end
	state.xp = state.xp + amount
	levelUpFromXP(state, ShopConfig)
	PlayerState.PushSnapshot(player)
	notify(player, string.format("+%d XP → level %d", amount, state.level))
end

COMMANDS["status"] = function(player, _args)
	local snap = getRoundManager().GetSnapshot()
	local PlayerState = getPlayerState()
	local state = PlayerState.Get(player)
	local msg = string.format(
		"Stage %d-%d  phase=%s  HP=%d  gold=%d  lvl=%d",
		snap.stage, snap.round, snap.phase,
		state and state.health or 0,
		state and state.gold   or 0,
		state and state.level  or 0
	)
	notify(player, msg)
end

COMMANDS["help"] = function(player, _args)
	local cmds = {
		"/skip", "/stage <N>", "/round <S> <R>",
		"/gold <N>", "/xp <N>", "/level <N>",
		"/item", "/items <N>", "/health <N>",
		"/orb", "/augment", "/status",
	}
	notify(player, "Dev commands: " .. table.concat(cmds, "  "))
end

-- ─── Chat listener ────────────────────────────────────────────────────────

local function onChat(player, message)
	if not isAuthorized(player) then return end
	local msg = message:match("^%s*(.-)%s*$")  -- trim
	if not msg:sub(1,1) == "/" then return end
	if msg:sub(1,1) ~= "/" then return end

	local parts = {}
	for word in msg:gmatch("%S+") do table.insert(parts, word) end
	if #parts == 0 then return end

	local cmd  = parts[1]:sub(2):lower()   -- strip leading /
	local args = { table.unpack(parts, 2) }

	local handler = COMMANDS[cmd]
	if handler then
		local ok, err = pcall(handler, player, args)
		if not ok then
			warn(string.format("[DevCmd] Error in /%s: %s", cmd, tostring(err)))
		end
	else
		notify(player, "Unknown command /" .. cmd .. " — type /help")
	end
end

Players.PlayerAdded:Connect(function(player)
	player.Chatted:Connect(function(message)
		onChat(player, message)
	end)
end)

-- Also hook players who joined before this script loaded
for _, player in ipairs(Players:GetPlayers()) do
	player.Chatted:Connect(function(message)
		onChat(player, message)
	end)
end

print("[DevCommands] Loaded — type /help in chat for commands (authorized users only)")
