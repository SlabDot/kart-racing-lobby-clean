--@title: MatchService
--@author: wharkk
--[[@description:
	Resolves the active match mode (team size) and assigns players to teams for
	RoundService. Mode is resolved in priority order:

	  1. Dev override  - set via SetModeOverride(teamSize), the `/mode <n>` admin
	                     chat command, the Workspace `RoundMode` attribute, or the
	                     gated SetMatchMode remote (Studio / creator only). For
	                     testing or a same-place picker.
	  2. TeleportData  - production. The lobby/matchmaking place teleports the
	                     group in with TeleportData = {
	                         teamSize = <number>,
	                         teams = { { userId, userId }, { userId, ... }, ... },
	                     }. teamSize sets the mode; `teams` pre-forms the pairings.
	  3. RoundConfig.TeamSize - standalone fallback.

	Team assignment (AssignTeams) honors pre-formed groups first (TeleportData
	`teams`, else players sharing a saved DataService TeamId), then auto-balances
	the remaining players into teams of the active size. teamSize <= 1 is FFA: one
	player per team.

	API:
		MatchService:GetTeamSize(): number
		MatchService:SetModeOverride(teamSize: number?)   -- nil clears
		MatchService:AssignTeams(players): (teamOf, teams)
			teamOf : { [Player]: number }   -- 1-based team id
			teams  : { [number]: { Player } }
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.Shared
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local RoundConfig = require(Config.RoundConfig)
local DataService = require(ServerScriptService.Services.DataService)

local MODE_ATTRIBUTE = "RoundMode"

local MatchService = {}

local overrideTeamSize: number? = nil
local teleportTeamSize: number? = nil
local teleportTeams: { { number } }? = nil

local function shuffle<T>(list: { T })
	for i = #list, 2, -1 do
		local j = math.random(1, i)
		list[i], list[j] = list[j], list[i]
	end
end

local function isAdmin(player: Player): boolean
	if RunService:IsStudio() then return true end
	-- Group/standalone creator. Extend with an explicit admin id list if needed.
	return player.UserId == game.CreatorId
end

-- Pull teamSize + teams out of a player's join TeleportData, if present. Called
-- per arrival; the whole group is teleported with the same data so last-writer
-- consistency is fine.
local function ingestTeleportData(player: Player)
	local ok, joinData = pcall(function()
		return player:GetJoinData()
	end)
	if not ok or typeof(joinData) ~= "table" then return end
	local td = joinData.TeleportData
	if typeof(td) ~= "table" then return end

	if typeof(td.teamSize) == "number" then
		teleportTeamSize = math.max(0, math.floor(td.teamSize))
	end
	if typeof(td.teams) == "table" then
		local parsed: { { number } } = {}
		for _, group in td.teams do
			if typeof(group) == "table" then
				local g: { number } = {}
				for _, uid in group do
					if typeof(uid) == "number" then
						table.insert(g, uid)
					end
				end
				if #g > 0 then
					table.insert(parsed, g)
				end
			end
		end
		teleportTeams = if #parsed > 0 then parsed else nil
	end
end

function MatchService:GetTeamSize(): number
	if overrideTeamSize ~= nil then return overrideTeamSize end
	if teleportTeamSize ~= nil then return teleportTeamSize end
	return RoundConfig.TeamSize or 0
end

function MatchService:SetModeOverride(teamSize: number?)
	if teamSize == nil then
		overrideTeamSize = nil
	else
		overrideTeamSize = math.max(0, math.floor(teamSize))
	end
	print(string.format("[MatchService] mode override = %s (active teamSize=%d)",
		tostring(overrideTeamSize), MatchService:GetTeamSize()))
end

-- (teamOf, teams). See module header for the assignment rules.
function MatchService:AssignTeams(players: { Player }): ({ [Player]: number }, { [number]: { Player } })
	local size = MatchService:GetTeamSize()
	local teamOf: { [Player]: number } = {}
	local teams: { [number]: { Player } } = {}

	if size <= 1 then
		for i, p in players do
			teamOf[p] = i
			teams[i] = { p }
		end
		return teamOf, teams
	end

	local present: { [number]: Player } = {}
	for _, p in players do
		present[p.UserId] = p
	end

	-- 1) Pre-formed groups: TeleportData pairings, else saved TeamId groupings.
	local preformed: { { Player } } = {}
	local assigned: { [Player]: boolean } = {}

	if teleportTeams then
		for _, group in teleportTeams do
			local g: { Player } = {}
			for _, uid in group do
				local p = present[uid]
				if p and not assigned[p] then
					table.insert(g, p)
					assigned[p] = true
				end
			end
			if #g > 0 then table.insert(preformed, g) end
		end
	else
		local byTeamId: { [string]: { Player } } = {}
		for _, p in players do
			local tid = DataService:Get(p, "TeamId")
			if typeof(tid) == "string" and #tid > 0 and tid ~= "FFA" then
				byTeamId[tid] = byTeamId[tid] or {}
				table.insert(byTeamId[tid], p)
				assigned[p] = true
			end
		end
		for _, g in byTeamId do table.insert(preformed, g) end
	end

	-- 2) Leftovers, shuffled for balance.
	local leftovers: { Player } = {}
	for _, p in players do
		if not assigned[p] then table.insert(leftovers, p) end
	end
	shuffle(leftovers)

	-- 3) Build team slots from pre-formed groups (splitting any group larger than
	-- `size`), then fill each to `size` with leftovers, opening new teams as needed.
	local teamList: { { Player } } = {}
	local function newTeam(): { Player }
		local t: { Player } = {}
		table.insert(teamList, t)
		return t
	end

	for _, g in preformed do
		local t = newTeam()
		for _, p in g do
			if #t >= size then t = newTeam() end
			table.insert(t, p)
		end
	end

	local li = 1
	for _, t in teamList do
		while #t < size and li <= #leftovers do
			table.insert(t, leftovers[li])
			li += 1
		end
	end
	while li <= #leftovers do
		local t = newTeam()
		while #t < size and li <= #leftovers do
			table.insert(t, leftovers[li])
			li += 1
		end
	end

	for teamId, t in teamList do
		teams[teamId] = t
		for _, p in t do
			teamOf[p] = teamId
		end
	end
	return teamOf, teams
end

function MatchService:Init()
	Network.getRemoteEvent("SetMatchMode")
end

function MatchService:Start()
	for _, p in Players:GetPlayers() do
		ingestTeleportData(p)
	end
	Players.PlayerAdded:Connect(ingestTeleportData)

	-- Dev override: Workspace `RoundMode` number attribute.
	local function readAttr()
		local v = workspace:GetAttribute(MODE_ATTRIBUTE)
		if typeof(v) == "number" then
			MatchService:SetModeOverride(v)
		end
	end
	workspace:GetAttributeChangedSignal(MODE_ATTRIBUTE):Connect(readAttr)
	readAttr()

	-- Dev override: `/mode <n>` and `/mode clear` admin chat command.
	local function bindChat(player: Player)
		player.Chatted:Connect(function(message)
			if not isAdmin(player) then return end
			local arg = message:match("^/mode%s+(%S+)$")
			if not arg then return end
			if arg == "clear" or arg == "off" then
				MatchService:SetModeOverride(nil)
			else
				local n = tonumber(arg)
				if n then MatchService:SetModeOverride(n) end
			end
		end)
	end
	for _, p in Players:GetPlayers() do bindChat(p) end
	Players.PlayerAdded:Connect(bindChat)

	-- Gated remote so a same-place picker (Studio / creator) can set the mode.
	Network.OnServerEvent("SetMatchMode"):Connect(function(player, teamSize)
		if not isAdmin(player) then return end
		if teamSize == nil then
			MatchService:SetModeOverride(nil)
		elseif typeof(teamSize) == "number" then
			MatchService:SetModeOverride(teamSize)
		end
	end)
end

return MatchService
