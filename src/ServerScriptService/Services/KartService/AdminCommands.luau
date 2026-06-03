--!strict
--@title: AdminCommands
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Server-side chat-command interface for kart system testing. Listens on
	each player's Chatted signal and dispatches slash commands when the
	caller passes the access gate.

	Output is server-console print/warn only — no UI, no remotes. The goal
	is fast Studio iteration: grant a paid kart, equip it, respawn it, all
	without the monetization or selection UI being wired yet.

	Access control (any one passes):
	  * RunService:IsStudio() — Studio test sessions are always permitted.
	  * ADMIN_USER_IDS — hardcoded allowlist below. Initially empty; fill
	    in your own UserId to use these commands in a published build.
	  * game.CreatorId == player.UserId — the game owner.

	Commands:
	  /equipkart <kartId>   Switch the active kart via KartService.SetEquippedKart.
	  /respawnkart          Respawn the active kart in place.
	  /grantkart <kartId>   Append kartId to OwnedKarts (pre-monetization test path).
	  /listkarts            Print catalog kartIds + which the player owns.
	  /karts                Alias for /listkarts.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local KartConfigs = require(ReplicatedStorage.Shared.Kart.KartConfigs)
local AbilityConfigs = require(ReplicatedStorage.Shared.Abilities)
-- Shared admin gate (same allowlist the abuse panel uses). Keeps the two
-- privileged surfaces from drifting apart.
local AdminAuth = require(ServerScriptService.Services.AdminAuth)

local AdminCommands = {}

export type Deps = {
	KartService: {
		SetEquippedKart: (player: Player, kartId: string) -> (boolean, string?),
		RespawnKart: (player: Player) -> boolean,
	},
	DataService: {
		Get: (self: any, player: Player, path: any) -> any,
		Set: (self: any, player: Player, path: any, value: any) -> (),
		GetProfile: (self: any, player: Player) -> any,
	},
}

-- Single shared gate (AdminAuth owns the allowlist). The previous inline copy
-- referenced an undeclared ADMIN_USER_IDS global and crashed attach() at boot.
local isAdmin = AdminAuth.isAdmin

local function tag(player: Player): string
	return string.format("[AdminCommands][%s]", player.Name)
end

local function tokenize(message: string): { string }
	local tokens: { string } = {}
	for token in string.gmatch(message, "%S+") do
		table.insert(tokens, token)
	end
	return tokens
end

local function cmdEquipKart(deps: Deps, player: Player, args: { string })
	local kartId = args[1]
	if not kartId then
		warn(string.format("%s /equipkart requires <kartId>", tag(player)))
		return
	end
	local ok, reason = deps.KartService.SetEquippedKart(player, kartId)
	if ok then
		print(string.format("%s equipped kart %q", tag(player), kartId))
	else
		warn(string.format("%s failed to equip kart %q: %s", tag(player), kartId, tostring(reason)))
	end
end

local function cmdRespawnKart(deps: Deps, player: Player, _args: { string })
	local ok = deps.KartService.RespawnKart(player)
	if ok then
		print(string.format("%s respawned kart", tag(player)))
	else
		warn(string.format("%s failed to respawn kart (no character or no profile?)", tag(player)))
	end
end

local function cmdGrantKart(deps: Deps, player: Player, args: { string })
	local kartId = args[1]
	if not kartId then
		warn(string.format("%s /grantkart requires <kartId>", tag(player)))
		return
	end
	if not KartConfigs.exists(kartId) then
		warn(string.format("%s /grantkart unknown kartId %q", tag(player), kartId))
		return
	end
	if not deps.DataService:GetProfile(player) then
		warn(string.format("%s /grantkart no profile loaded", tag(player)))
		return
	end
	local owned = deps.DataService:Get(player, "OwnedKarts")
	local newList: { string } = {}
	if type(owned) == "table" then
		for _, id in owned do
			table.insert(newList, id)
		end
	end
	if table.find(newList, kartId) then
		print(string.format("%s already owns %q", tag(player), kartId))
		return
	end
	table.insert(newList, kartId)
	deps.DataService:Set(player, "OwnedKarts", newList)
	print(string.format("%s granted kart %q (OwnedKarts now: %s)",
		tag(player), kartId, table.concat(newList, ", ")))
end

local function cmdListKarts(deps: Deps, player: Player, _args: { string })
	local all = KartConfigs.allKartIds()
	local owned = deps.DataService:Get(player, "OwnedKarts")
	local ownedSet: { [string]: true } = {}
	if type(owned) == "table" then
		for _, id in owned do ownedSet[id] = true end
	end
	local equipped = deps.DataService:Get(player, "EquippedKart")
	print(string.format("%s catalog karts:", tag(player)))
	for _, id in all do
		local mark = if ownedSet[id] then "[owned]" else "[locked]"
		local eq = if id == equipped then " (equipped)" else ""
		print(string.format("  %s %s%s", mark, id, eq))
	end
end

local function cmdEquipAbility(deps: Deps, player: Player, args: { string })
	local abilityId = args[1]
	if not abilityId then
		warn(string.format("%s /equipability requires <abilityId>", tag(player)))
		return
	end
	if not AbilityConfigs.exists(abilityId) then
		warn(string.format("%s /equipability unknown abilityId %q", tag(player), abilityId))
		return
	end
	local owned = deps.DataService:Get(player, "OwnedAbilities")
	if type(owned) ~= "table" or not table.find(owned, abilityId) then
		warn(string.format("%s /equipability player does not own %q", tag(player), abilityId))
		return
	end
	deps.DataService:Set(player, "EquippedAbility", abilityId)
	print(string.format("%s equipped ability %q", tag(player), abilityId))
end

local function cmdGrantAbility(deps: Deps, player: Player, args: { string })
	local abilityId = args[1]
	if not abilityId then
		warn(string.format("%s /grantability requires <abilityId>", tag(player)))
		return
	end
	if not AbilityConfigs.exists(abilityId) then
		warn(string.format("%s /grantability unknown abilityId %q", tag(player), abilityId))
		return
	end
	if not deps.DataService:GetProfile(player) then
		warn(string.format("%s /grantability no profile loaded", tag(player)))
		return
	end
	local owned = deps.DataService:Get(player, "OwnedAbilities")
	local newList: { string } = {}
	if type(owned) == "table" then
		for _, id in owned do table.insert(newList, id) end
	end
	if table.find(newList, abilityId) then
		print(string.format("%s already owns ability %q", tag(player), abilityId))
		return
	end
	table.insert(newList, abilityId)
	deps.DataService:Set(player, "OwnedAbilities", newList)
	print(string.format("%s granted ability %q (OwnedAbilities now: %s)",
		tag(player), abilityId, table.concat(newList, ", ")))
end

local function cmdListAbilities(deps: Deps, player: Player, _args: { string })
	local all = AbilityConfigs.allIds()
	local owned = deps.DataService:Get(player, "OwnedAbilities")
	local ownedSet: { [string]: true } = {}
	if type(owned) == "table" then
		for _, id in owned do ownedSet[id] = true end
	end
	local equipped = deps.DataService:Get(player, "EquippedAbility")
	print(string.format("%s catalog abilities:", tag(player)))
	for _, id in all do
		local mark = if ownedSet[id] then "[owned]" else "[locked]"
		local eq = if id == equipped then " (equipped)" else ""
		print(string.format("  %s %s%s", mark, id, eq))
	end
end

local handlers: { [string]: (deps: Deps, player: Player, args: { string }) -> () } = {
	equipkart = cmdEquipKart,
	respawnkart = cmdRespawnKart,
	grantkart = cmdGrantKart,
	listkarts = cmdListKarts,
	karts = cmdListKarts,
	equipability = cmdEquipAbility,
	grantability = cmdGrantAbility,
	listabilities = cmdListAbilities,
	abilities = cmdListAbilities,
}

local function handleMessage(deps: Deps, player: Player, message: string)
	if string.sub(message, 1, 1) ~= "/" then return end
	if not isAdmin(player) then return end

	local tokens = tokenize(message)
	if #tokens == 0 then return end

	local cmd = string.lower(string.sub(tokens[1], 2))
	local handler = handlers[cmd]
	if not handler then
		warn(string.format("%s unknown command /%s", tag(player), cmd))
		return
	end

	local args: { string } = {}
	for i = 2, #tokens do table.insert(args, tokens[i]) end

	local ok, err = pcall(handler, deps, player, args)
	if not ok then
		warn(string.format("%s handler /%s errored: %s", tag(player), cmd, tostring(err)))
	end
end

function AdminCommands.attach(deps: Deps)
	local function bind(player: Player)
		player.Chatted:Connect(function(message)
			handleMessage(deps, player, message)
		end)
	end
	Players.PlayerAdded:Connect(bind)
	for _, p in Players:GetPlayers() do
		bind(p)
	end
	print(string.format("[AdminCommands] attached (studio=%s)",
		tostring(RunService:IsStudio())))
end

return AdminCommands
