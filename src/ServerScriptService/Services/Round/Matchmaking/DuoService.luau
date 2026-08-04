--@title: DuoService
--[[@description:
	Forms a duo-gunner match (/duo, AdminCommands): pulls the lobby into pairs and launches them
	through MatchLaunch as DuoConfig.ModeId, which is what turns each team into a driver + a gunner
	once the match reaches Selection (see DuoMode).

	Always runs the match IN THIS SERVER: only the arena path knows the mode, so a teleport to the
	reserved match place would land the party in a plain race with no gunners.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local DuoConfig = require(ReplicatedStorage.Config.DuoConfig)
local Zones = require(ReplicatedStorage.Scripts.Zones)
local Import = require(script:FindFirstAncestor("Services").Import)

local DuoService = {}

local function inMatch(player: Player): boolean
	local id = player:GetAttribute("MatchId")
	return typeof(id) == "string" and id ~= ""
end

function DuoService.shape(teamCount: number): string
	return table.concat(table.create(teamCount, tostring(DuoConfig.TeamSize)), "v")
end

-- Whoever is standing in the lobby and could be pulled in. Lobby-side only, same rule /football
-- gathers by: yanking someone out of a race or the garage is not what one typed word should do.
-- The caller comes first so the admin running it is always in the match they just started.
function DuoService.gatherable(caller: Player?): { Player }
	local out: { Player } = {}
	local function eligible(p: Player): boolean
		if inMatch(p) then
			return false
		end
		local zone = p:GetAttribute(Zones.ATTR)
		return typeof(zone) == "string" and Zones.isLobbySide(zone)
	end
	if caller and eligible(caller) then
		table.insert(out, caller)
	end
	for _, p in Players:GetPlayers() do
		if p ~= caller and eligible(p) then
			table.insert(out, p)
		end
	end
	return out
end

-- (ok, message) — the message is caller-facing, so a refusal says which of the two things is wrong
-- (not enough people, or the launch itself failing).
function DuoService.start(caller: Player?, teamCount: number?): (boolean, string)
	local asked = math.clamp(math.floor(tonumber(teamCount) or DuoConfig.DefaultTeams), 2, DuoConfig.MaxTeams)

	local pool = DuoService.gatherable(caller)
	-- Form as many whole pairs as the lobby has people for, up to what was asked. A short lobby gets
	-- the match it can have plus CPU opposition, rather than a refusal.
	local teams = math.min(asked, math.floor(#pool / DuoConfig.TeamSize))
	if teams < 1 then
		return false, string.format("need %d players in the lobby, found %d", DuoConfig.TeamSize, #pool)
	end
	local want = teams * DuoConfig.TeamSize
	local bots = if teams < 2 then DuoConfig.FillBots else 0

	-- The caller keeps their place at the front; everyone else is drawn, so the same two players
	-- aren't paired every time the command is run on a full lobby.
	local first = if caller and pool[1] == caller then 2 else 1
	for i = #pool, first + 1, -1 do
		local j = math.random(first, i)
		pool[i], pool[j] = pool[j], pool[i]
	end

	local roster: { Player } = {}
	local sides: { { number } } = {}
	for i = 1, want do
		local p = pool[i]
		table.insert(roster, p)
		local side = math.ceil(i / DuoConfig.TeamSize)
		sides[side] = sides[side] or {}
		table.insert(sides[side], p.UserId)
	end

	local launched, reason = false, nil :: string?
	Import("MatchLaunch").start({
		players = roster,
		teams = sides,
		modeId = DuoConfig.ModeId,
		teamSize = DuoConfig.TeamSize,
		bots = if bots > 0 then bots else nil,
		runHere = true,
	}, function(ok: boolean, why: string?)
		launched, reason = ok, why
	end)

	if not launched then
		return false, `couldn't start the match ({reason or "unknown"})`
	end
	return true, string.format("%s duo match started — %d players%s, driver/gunner pick after the vote",
		DuoService.shape(teams), #roster, if bots > 0 then ` + {bots} CPU` else "")
end

function DuoService.status(caller: Player?): string
	local pool = DuoService.gatherable(caller)
	local names: { string } = {}
	for _, p in pool do
		table.insert(names, p.DisplayName)
	end
	return string.format("%d in the lobby: %s", #pool,
		if #names > 0 then table.concat(names, ", ") else "nobody")
end

return DuoService
