--!nonstrict
-- Mech/Admin: slash-command framework with permission tiers.
--
-- Admin.tier("dev",  { 12345678, 87654321 })   -- UserIds
-- Admin.tier("mod",  { 11111111 })
-- Admin.command("give", { tier = "dev", args = "<currency> <amount>",
--   run = function(caller, args) ... end })
-- Players type "/give Cash 1000" in chat.

local Players = game:GetService("Players")

local Admin = {}

local tiers = {}
local commands = {}
local tierOrder = {}

local function userTier(userId): string?
	for i = #tierOrder, 1, -1 do
		local name = tierOrder[i]
		if tiers[name][userId] then return name end
	end
	return nil
end

local function tierAtLeast(userId, required): boolean
	if not required then return true end
	local has = userTier(userId)
	if not has then return false end
	local hasIdx, reqIdx
	for i, n in ipairs(tierOrder) do
		if n == has then hasIdx = i end
		if n == required then reqIdx = i end
	end
	return hasIdx ~= nil and reqIdx ~= nil and hasIdx >= reqIdx
end

function Admin.tier(name: string, userIds: { number })
	if not tiers[name] then table.insert(tierOrder, name) end
	tiers[name] = {}
	for _, id in ipairs(userIds) do tiers[name][id] = true end
end

function Admin.command(verb: string, def)
	commands[verb:lower()] = def
end

local function parse(message: string): (string?, { string })
	local first = message:sub(1, 1)
	if first ~= "/" and first ~= "!" then return nil, {} end
	local parts = {}
	for token in message:sub(2):gmatch("%S+") do table.insert(parts, token) end
	if #parts == 0 then return nil, {} end
	local verb = table.remove(parts, 1):lower()
	return verb, parts
end

local function dispatch(player: Player, message: string): boolean
	local verb, args = parse(message)
	if not verb then return false end
	local def = commands[verb]
	if not def then return false end
	if not tierAtLeast(player.UserId, def.tier) then
		warn(string.format("[Admin] %s denied /%s (tier %s required)", player.Name, verb, tostring(def.tier)))
		return true
	end
	local ok, err = pcall(def.run, player, args)
	if not ok then warn("[Admin] /" .. verb .. " threw: " .. tostring(err)) end
	return true
end

function Admin.start()
	local function hook(p) p.Chatted:Connect(function(m) dispatch(p, m) end) end
	Players.PlayerAdded:Connect(hook)
	for _, p in ipairs(Players:GetPlayers()) do hook(p) end
end

return Admin
