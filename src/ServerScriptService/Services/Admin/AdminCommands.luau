-- Slash-command admin tools. Restricted to ADMIN_USERIDS (and ADMIN_USERNAMES
-- for convenience during development). Listens on Player.Chatted.
--
-- Commands (admin-only, target defaults to self):
--   /help                          — list commands
--   /reset [name|me|all]           — wipe ALL persisted data for the target(s) and kick. They rejoin fresh.
--   /tutorial [name]               — re-fire StartTutorial for the target client (does NOT clear the persisted "played" flag)
--   /cash <n> | /cash <name> <n>   — set cash to <n>
--   /rebirths <n> | /rebirths <name> <n> — set rebirths to <n>
--   /goto <name>                   — teleport YOU to <name>
--   /bring <name|all>              — teleport <name>(s) to YOU
--   /tp <a> <b>                    — teleport <a> to <b>
--   /fly [name]                    — toggle fly mode on target (client-side BodyVelocity)
--   /unfly [name]                  — force fly off
--   /speed [name] <n>              — set WalkSpeed (default 16)
--   /jump [name] <n>               — set JumpPower (default 50)
--   /heal [name|all]               — restore full health
--   /kick <name> [reason...]       — kick the target (no data wipe)
--
-- The reset wipes:
--   GameSave_v2, PlotBrainrotData_V1, PlotUpgradeData, PlayerTutorialData_v100,
--   DailyRewards_V2, GroupRewardsClaimed_V3
-- It also sets the player attribute `AdminSkipSave` so the PlayerRemoving save
-- chain doesn't write the in-memory state back over the wipe before the kick.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local DataStoreService = game:GetService("DataStoreService")

local DataUtil = require(game.ServerScriptService.Lib.DataUtil)
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local PlayerData = require(game.ServerScriptService.Services.Player.PlayerData)

local AdminCommands = {}

-- Add admin UserIds here. The Tutorial DEV_OVERRIDE id is included so the same
-- dev account that already bypasses the tutorial gets admin rights too.
local ADMIN_USERIDS = {
	[158174020] = true,
	[4143605701] = true,
}

-- Optional fallback: usernames work too, useful when you don't know the UserId
-- yet (e.g. testing on a brand-new account in Studio).
local ADMIN_USERNAMES = {
	-- ["YourRobloxUsername"] = true,
}

local function isAdmin(player)
	if ADMIN_USERIDS[player.UserId] then return true end
	if ADMIN_USERNAMES[player.Name] then return true end
	-- In Studio, every test player is effectively the developer.
	if game:GetService("RunService"):IsStudio() then return true end
	return false
end

local function notify(player, msg)
	print(string.format("[Admin][%s] %s", player.Name, msg))
	-- Mirror to the admin panel log if the player has one open.
	local notifyEvent = Remotes.AdminNotify
	if notifyEvent then
		pcall(function() notifyEvent:FireClient(player, msg) end)
	end
end

local function resolveTarget(invoker, name)
	if not name or name == "" or name == "me" then return { invoker } end
	if name == "all" then
		local list = {}
		for _, p in ipairs(Players:GetPlayers()) do table.insert(list, p) end
		return list
	end
	local lower = string.lower(name)
	for _, p in ipairs(Players:GetPlayers()) do
		if string.lower(p.Name) == lower or string.sub(string.lower(p.DisplayName or ""), 1, #lower) == lower then
			return { p }
		end
	end
	return {}
end

local STORES = {
	{ name = "GameSave_v2",            keyFn = function(uid) return tostring(uid) end },
	{ name = "PlotBrainrotData_V1",    keyFn = function(uid) return "Player_" .. uid end },
	{ name = "PlotUpgradeData",        keyFn = function(uid) return "PlotUpgrade_" .. uid end },
	{ name = "PlayerTutorialData_v100",keyFn = function(uid) return tostring(uid) end },
	{ name = "DailyRewards_V2",        keyFn = function(uid) return "Player_" .. uid end },
	{ name = "GroupRewardsClaimed_V3", keyFn = function(uid) return tostring(uid) end },
}

local function wipeDataStores(userId)
	for _, spec in ipairs(STORES) do
		local store = DataStoreService:GetDataStore(spec.name)
		local key = spec.keyFn(userId)
		local ok, err = pcall(function() store:RemoveAsync(key) end)
		if not ok then warn(string.format("[Admin] RemoveAsync(%s, %s) failed: %s", spec.name, key, tostring(err))) end
	end
end

local function resetPlayer(invoker, target)
	target:SetAttribute("AdminSkipSave", true)
	notify(invoker, "wiping data for " .. target.Name .. " (uid=" .. target.UserId .. ")")
	-- Run the wipe off the chat thread; kick after it returns so the player
	-- doesn't rejoin into a half-wiped state.
	task.spawn(function()
		wipeDataStores(target.UserId)
		if target.Parent then
			target:Kick("[Admin] Your data has been reset. Rejoin to continue.")
		end
		notify(invoker, "reset complete for uid=" .. target.UserId)
	end)
end

local function startTutorial(invoker, target)
	local rs = game:GetService("ReplicatedStorage")
	local sys = rs:FindFirstChild("TutorialSystem")
	local startEvent = sys and sys:FindFirstChild("StartTutorial")
	if not startEvent then
		notify(invoker, "TutorialSystem.StartTutorial missing — cannot fire")
		return
	end
	startEvent:FireClient(target)
	notify(invoker, "fired StartTutorial for " .. target.Name)
end

local function setCash(invoker, target, amount)
	local stats = target:FindFirstChild("leaderstats")
	local cash = stats and stats:FindFirstChild("Cash")
	if not cash then notify(invoker, target.Name .. " has no Cash stat yet") return end
	cash.Value = amount
	notify(invoker, target.Name .. ".Cash = " .. amount)
end

local function setRebirths(invoker, target, amount)
	local stats = target:FindFirstChild("leaderstats")
	local r = stats and stats:FindFirstChild("Rebirths")
	if not r then notify(invoker, target.Name .. " has no Rebirths stat yet") return end
	r.Value = amount
	notify(invoker, target.Name .. ".Rebirths = " .. amount)
end

-- Returns the target's HumanoidRootPart if alive. Most movement commands need
-- it; bail with a clear notify rather than silently failing.
local function getRoot(invoker, target)
	local char = target.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if not root then
		notify(invoker, target.Name .. " has no character / HumanoidRootPart")
		return nil
	end
	return root
end

local function teleport(invoker, from, to)
	local fromRoot = getRoot(invoker, from)
	local toRoot = getRoot(invoker, to)
	if not (fromRoot and toRoot) then return end
	-- Offset slightly above so we don't spawn embedded in their hitbox.
	fromRoot.CFrame = toRoot.CFrame * CFrame.new(0, 0, -3)
	notify(invoker, string.format("teleported %s → %s", from.Name, to.Name))
end

-- Per-user fly state so toggling without an explicit on/off works.
local flyState: { [number]: boolean } = {}

local function setFly(invoker, target, on)
	flyState[target.UserId] = on or nil
	pcall(function() Remotes.AdminFly:FireClient(target, on) end)
	notify(invoker, string.format("fly %s for %s", on and "ON" or "OFF", target.Name))
end

local function toggleFly(invoker, target)
	setFly(invoker, target, not flyState[target.UserId])
end

local function setSpeed(invoker, target, n)
	local char = target.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not hum then notify(invoker, target.Name .. " has no Humanoid") return end
	hum.WalkSpeed = n
	notify(invoker, string.format("%s.WalkSpeed = %s", target.Name, tostring(n)))
end

local function setJump(invoker, target, n)
	local char = target.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not hum then notify(invoker, target.Name .. " has no Humanoid") return end
	-- Roblox supports two jump modes; set both so it works either way.
	hum.UseJumpPower = true
	hum.JumpPower = n
	hum.JumpHeight = n / 10
	notify(invoker, string.format("%s.JumpPower = %s", target.Name, tostring(n)))
end

local function healPlayer(invoker, target)
	local char = target.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not hum then notify(invoker, target.Name .. " has no Humanoid") return end
	hum.Health = hum.MaxHealth
	notify(invoker, target.Name .. " healed to " .. hum.MaxHealth)
end

local function kickPlayer(invoker, target, reason)
	notify(invoker, "kicking " .. target.Name .. (reason and (" (" .. reason .. ")") or ""))
	target:Kick(reason or "[Admin] kicked")
end

local function formatDuration(secs)
	secs = math.floor(secs)
	local d = math.floor(secs / 86400)
	local h = math.floor((secs % 86400) / 3600)
	local m = math.floor((secs % 3600) / 60)
	local s = secs % 60
	if d > 0 then return string.format("%dd %dh %dm", d, h, m) end
	if h > 0 then return string.format("%dh %dm %ds", h, m, s) end
	if m > 0 then return string.format("%dm %ds", m, s) end
	return string.format("%ds", s)
end

local function reportPlaytime(invoker, target)
	local total, session = PlayerData.GetPlaytime(target.UserId)
	notify(invoker, string.format("%s playtime — total: %s (session: %s)",
		target.Name, formatDuration(total), formatDuration(session)))
end

local HELP = table.concat({
	"Admin commands:",
	"  /reset [name|me|all]                   wipe data + kick (rejoin fresh)",
	"  /tutorial [name]                       fire StartTutorial for client",
	"  /cash <n> | /cash <name> <n>           set Cash",
	"  /rebirths <n> | /rebirths <name> <n>   set Rebirths",
	"  /goto <name>                           teleport YOU to <name>",
	"  /bring <name|all>                      teleport <name>(s) to YOU",
	"  /tp <a> <b>                            teleport <a> to <b>",
	"  /fly [name]                            toggle fly",
	"  /unfly [name]                          force fly off",
	"  /speed [name] <n>                      WalkSpeed (default 16)",
	"  /jump [name] <n>                       JumpPower (default 50)",
	"  /heal [name|all]                       full heal",
	"  /kick <name> [reason...]               kick (no data wipe)",
	"  /playtime [name|all]                   show session playtime",
}, "\n")

local function splitArgs(msg)
	local parts = {}
	for word in string.gmatch(msg, "%S+") do table.insert(parts, word) end
	return parts
end

local function parseTargetAndNumber(invoker, args)
	-- args[1] is the command. args[2]..args[3] may be (name, n) or just (n).
	if #args == 2 then
		return invoker, tonumber(args[2])
	elseif #args >= 3 then
		local targets = resolveTarget(invoker, args[2])
		return targets[1], tonumber(args[3])
	end
	return nil, nil
end

local function handle(player, message)
	if string.sub(message, 1, 1) ~= "/" then return end
	if not isAdmin(player) then return end

	local args = splitArgs(message)
	local cmd = string.lower(args[1] or "")

	if cmd == "/help" then
		notify(player, HELP)
		return
	end

	if cmd == "/reset" then
		local targets = resolveTarget(player, args[2])
		if #targets == 0 then notify(player, "no target matched '" .. tostring(args[2]) .. "'") return end
		for _, t in ipairs(targets) do resetPlayer(player, t) end
		return
	end

	if cmd == "/tutorial" then
		local targets = resolveTarget(player, args[2])
		if #targets == 0 then notify(player, "no target matched '" .. tostring(args[2]) .. "'") return end
		for _, t in ipairs(targets) do startTutorial(player, t) end
		return
	end

	if cmd == "/cash" then
		local target, n = parseTargetAndNumber(player, args)
		if not (target and n) then notify(player, "usage: /cash <n> | /cash <name> <n>") return end
		setCash(player, target, n)
		return
	end

	if cmd == "/rebirths" then
		local target, n = parseTargetAndNumber(player, args)
		if not (target and n) then notify(player, "usage: /rebirths <n> | /rebirths <name> <n>") return end
		setRebirths(player, target, n)
		return
	end

	if cmd == "/goto" then
		local targets = resolveTarget(player, args[2])
		if #targets == 0 then notify(player, "usage: /goto <name>") return end
		teleport(player, player, targets[1])
		return
	end

	if cmd == "/bring" then
		local targets = resolveTarget(player, args[2])
		if #targets == 0 then notify(player, "usage: /bring <name|all>") return end
		for _, t in ipairs(targets) do
			if t ~= player then teleport(player, t, player) end
		end
		return
	end

	if cmd == "/tp" then
		if #args < 3 then notify(player, "usage: /tp <a> <b>") return end
		local a = resolveTarget(player, args[2])[1]
		local b = resolveTarget(player, args[3])[1]
		if not (a and b) then notify(player, "couldn't resolve both targets") return end
		teleport(player, a, b)
		return
	end

	if cmd == "/fly" then
		local targets = resolveTarget(player, args[2])
		if #targets == 0 then notify(player, "no target matched") return end
		for _, t in ipairs(targets) do toggleFly(player, t) end
		return
	end

	if cmd == "/unfly" then
		local targets = resolveTarget(player, args[2])
		if #targets == 0 then notify(player, "no target matched") return end
		for _, t in ipairs(targets) do setFly(player, t, false) end
		return
	end

	if cmd == "/speed" then
		local target, n = parseTargetAndNumber(player, args)
		if not (target and n) then notify(player, "usage: /speed <n> | /speed <name> <n>") return end
		setSpeed(player, target, n)
		return
	end

	if cmd == "/jump" then
		local target, n = parseTargetAndNumber(player, args)
		if not (target and n) then notify(player, "usage: /jump <n> | /jump <name> <n>") return end
		setJump(player, target, n)
		return
	end

	if cmd == "/heal" then
		local targets = resolveTarget(player, args[2])
		if #targets == 0 then notify(player, "no target matched") return end
		for _, t in ipairs(targets) do healPlayer(player, t) end
		return
	end

	if cmd == "/kick" then
		local targets = resolveTarget(player, args[2])
		if #targets == 0 then notify(player, "usage: /kick <name> [reason...]") return end
		local reason = #args >= 3 and table.concat(args, " ", 3) or nil
		for _, t in ipairs(targets) do
			if t ~= player then kickPlayer(player, t, reason) end
		end
		return
	end

	if cmd == "/playtime" then
		local targets = resolveTarget(player, args[2])
		if #targets == 0 then notify(player, "no target matched") return end
		for _, t in ipairs(targets) do reportPlaytime(player, t) end
		return
	end
end

local function onPlayerAdded(player)
	player.Chatted:Connect(function(message) handle(player, message) end)
	if isAdmin(player) then
		print(string.format("[Admin] %s connected with admin rights (uid=%d). Type /help in chat.",
			player.Name, player.UserId))
	end
end

function AdminCommands.Init() end

-- Action dispatch table for the admin panel. Each entry takes (invoker, args)
-- where args is a table of stringified inputs from the UI. Returns are ignored;
-- feedback comes back through notify().
local PANEL_ACTIONS = {
	help = function(invoker) notify(invoker, HELP) end,
	reset = function(invoker, args)
		local targets = resolveTarget(invoker, args[1])
		if #targets == 0 then notify(invoker, "no target matched '" .. tostring(args[1]) .. "'") return end
		for _, t in ipairs(targets) do resetPlayer(invoker, t) end
	end,
	tutorial = function(invoker, args)
		local targets = resolveTarget(invoker, args[1])
		if #targets == 0 then notify(invoker, "no target matched '" .. tostring(args[1]) .. "'") return end
		for _, t in ipairs(targets) do startTutorial(invoker, t) end
	end,
	cash = function(invoker, args)
		local targets = resolveTarget(invoker, args[1])
		local n = tonumber(args[2])
		if #targets == 0 or not n then notify(invoker, "cash: need target + number") return end
		for _, t in ipairs(targets) do setCash(invoker, t, n) end
	end,
	rebirths = function(invoker, args)
		local targets = resolveTarget(invoker, args[1])
		local n = tonumber(args[2])
		if #targets == 0 or not n then notify(invoker, "rebirths: need target + number") return end
		for _, t in ipairs(targets) do setRebirths(invoker, t, n) end
	end,
	goto = function(invoker, args)
		local t = resolveTarget(invoker, args[1])[1]
		if not t then notify(invoker, "goto: no target") return end
		teleport(invoker, invoker, t)
	end,
	bring = function(invoker, args)
		local targets = resolveTarget(invoker, args[1])
		if #targets == 0 then notify(invoker, "bring: no target") return end
		for _, t in ipairs(targets) do if t ~= invoker then teleport(invoker, t, invoker) end end
	end,
	tp = function(invoker, args)
		local a = resolveTarget(invoker, args[1])[1]
		local b = resolveTarget(invoker, args[2])[1]
		if not (a and b) then notify(invoker, "tp: need two targets") return end
		teleport(invoker, a, b)
	end,
	fly = function(invoker, args)
		local targets = resolveTarget(invoker, args[1])
		if #targets == 0 then notify(invoker, "fly: no target") return end
		for _, t in ipairs(targets) do toggleFly(invoker, t) end
	end,
	unfly = function(invoker, args)
		local targets = resolveTarget(invoker, args[1])
		if #targets == 0 then notify(invoker, "unfly: no target") return end
		for _, t in ipairs(targets) do setFly(invoker, t, false) end
	end,
	speed = function(invoker, args)
		local targets = resolveTarget(invoker, args[1])
		local n = tonumber(args[2])
		if #targets == 0 or not n then notify(invoker, "speed: need target + number") return end
		for _, t in ipairs(targets) do setSpeed(invoker, t, n) end
	end,
	jump = function(invoker, args)
		local targets = resolveTarget(invoker, args[1])
		local n = tonumber(args[2])
		if #targets == 0 or not n then notify(invoker, "jump: need target + number") return end
		for _, t in ipairs(targets) do setJump(invoker, t, n) end
	end,
	heal = function(invoker, args)
		local targets = resolveTarget(invoker, args[1])
		if #targets == 0 then notify(invoker, "heal: no target") return end
		for _, t in ipairs(targets) do healPlayer(invoker, t) end
	end,
	kick = function(invoker, args)
		local targets = resolveTarget(invoker, args[1])
		if #targets == 0 then notify(invoker, "kick: no target") return end
		local reason = args[2]
		for _, t in ipairs(targets) do if t ~= invoker then kickPlayer(invoker, t, reason) end end
	end,
	playtime = function(invoker, args)
		local targets = resolveTarget(invoker, args[1])
		if #targets == 0 then notify(invoker, "playtime: no target") return end
		for _, t in ipairs(targets) do reportPlaytime(invoker, t) end
	end,
}

function AdminCommands.Start()
	Players.PlayerAdded:Connect(onPlayerAdded)
	for _, p in ipairs(Players:GetPlayers()) do onPlayerAdded(p) end

	Players.PlayerRemoving:Connect(function(p) flyState[p.UserId] = nil end)

	-- Panel: "am I an admin?" — used by the client UI to decide whether to
	-- even render itself. Cheaper than spamming hidden GUIs everywhere.
	Remotes.AdminIsAdmin.OnServerInvoke = function(player)
		return isAdmin(player)
	end

	-- Panel: action dispatch. Validate admin on every call, never trust the
	-- client to gate this.
	Remotes.AdminAction.OnServerEvent:Connect(function(player, action, ...)
		if not isAdmin(player) then
			warn(string.format("[Admin] non-admin %s tried action '%s'", player.Name, tostring(action)))
			return
		end
		local fn = PANEL_ACTIONS[tostring(action)]
		if not fn then notify(player, "unknown action: " .. tostring(action)) return end
		local args = { ... }
		-- Coerce every arg to a string so resolveTarget/tonumber see the same
		-- shape they get from the chat-command path.
		for i, v in ipairs(args) do args[i] = tostring(v) end
		fn(player, args)
	end)
end

-- Hook for other services: returns true if this player is mid-reset and
-- per-player save paths should bail out.
function AdminCommands.ShouldSkipSave(player)
	return player and player:GetAttribute("AdminSkipSave") == true
end

return AdminCommands
