--!strict
--@title: RankGuard
--[[@description:
	Who admin commands may not touch. A ranked race has to be the same game for everyone standing on
	the ladder, so a player inside one is immune to the whole admin toybox — force loadouts, sabotage,
	rocket rain, freeze/launch/scramble, the round controls, the lot. Written into the design doc as
	"in ranked e admin abuse ul disabled".

	Immunity is the PLAYER'S, not the command's: the same /freeze that is a joke in the lobby is a lost
	race in ranked, and the admin is not always aware which of the two they are pointed at. Every
	refusal says who it spared and why, so a command that quietly did less than asked cannot read as a
	command that failed.

	Pure helper: no Init/Start.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local RankConfig = require(ReplicatedStorage.Config.RankConfig)
local Import = require(script:FindFirstAncestor("Services").Import)

local RankGuard = {}

-- The live match this player is in, or nil. Their kart's match OR the one they are spectating: a
-- spectator is inside the same layer and the toys reach them there too.
local function matchOf(player: Player): any?
	local ok, match = pcall(function()
		return Import("MatchManager"):MatchOf(player)
	end)
	return if ok then match else nil
end

-- Is this player inside a live RANKED match? False for the lobby, training, a casual race and a
-- ranked player who has already been released to the win screen.
function RankGuard.protects(player: Player): boolean
	local match = matchOf(player)
	return match ~= nil and RankConfig.isRanked(match.modeId)
end

-- Split a roster into who an admin action may act on and the names it must leave alone.
function RankGuard.split(players: { Player }): ({ Player }, { string })
	local allowed: { Player } = {}
	local spared: { string } = {}
	for _, p in players do
		if RankGuard.protects(p) then
			table.insert(spared, p.Name)
		else
			table.insert(allowed, p)
		end
	end
	return allowed, spared
end

-- The same over user ids, for the panel's dispatch (it works in ids, not Players).
function RankGuard.splitIds(userIds: { number }): ({ number }, { string })
	local Players = game:GetService("Players")
	local allowed: { number } = {}
	local spared: { string } = {}
	for _, uid in userIds do
		local p = Players:GetPlayerByUserId(uid)
		if p and RankGuard.protects(p) then
			table.insert(spared, p.Name)
		else
			table.insert(allowed, uid)
		end
	end
	return allowed, spared
end

-- One line for a reply, or nil when nobody was spared. The caller decides whether that is a refusal
-- or a footnote on a partly-applied command.
function RankGuard.line(spared: { string }): string?
	if #spared == 0 then
		return nil
	end
	if #spared == 1 then
		return string.format("%s is in a ranked match — skipped (ranked is immune to admin commands)", spared[1])
	end
	return string.format("%d player(s) in ranked matches were skipped: %s", #spared, table.concat(spared, ", "))
end

-- Is this match object a ranked one? For the round controls, which hold a match rather than a player.
function RankGuard.matchRanked(match: any): boolean
	return type(match) == "table" and RankConfig.isRanked(match.modeId)
end

-- CHAT COMMANDS THAT REACH A RACE. Everything that moves a kart, changes a loadout, drops something on
-- the track or ends a round -- the toys, in other words. Reads and grants are deliberately absent: an
-- admin can still look up a ranked player's profile, tag them or hand them Volts, none of which
-- changes a race in progress. Keyed by every alias, since the dispatcher works in the typed word.
RankGuard.Commands = {
	-- loadout, forced on the player mid-ladder
	force = true, forcekart = true, forceability = true, forceloadout = true, unforce = true,
	equipkart = true, equipability = true, respawnkart = true,
	-- the kart toys
	size = true, scale = true, big = true, small = true, speed = true, fast = true,
	cruise = true, drive = true, lobbykart = true, uncruise = true,
	-- things that land ON a race
	mothership = true, disco = true, discoparty = true, voltdrop = true, voltdrops = true,
	dropvolts = true, voltevent = true, voltrush = true, cover = true, transition = true,
	banner = true, navarrow = true, navarrows = true, overtime = true,
	-- the round itself
	skip = true, skipphase = true, endrace = true, endround = true, fastwin = true, rushwin = true,
	endmatch = true, abortmatch = true, matchclear = true, ffa = true, freeforall = true,
	gather = true, matchmaking = true, simmatch = true, duo = true, gunner = true, ungunner = true,
	-- and the ones that simply remove the player from it
	reset = true, reloadcharacter = true, void = true, voidtest = true, wipe = true, resetdata = true,
} :: { [string]: boolean }

-- Why this command must not run, or nil. Checks the CALLER and every player their arguments name: an
-- admin standing in a ranked race is as protected as the one they are pointing at, and an everyone-word
-- is handled by the fan-out skipping each protected player rather than by refusing here.
function RankGuard.blocksCommand(caller: Player, cmd: string, args: { string }): string?
	if not RankGuard.Commands[string.lower(cmd)] then
		return nil
	end
	local resolve = Import("AdminReply").resolveTarget
	local seen: { [Player]: true } = { [caller] = true }
	local candidates: { Player } = { caller }
	for _, token in args do
		local p = resolve(caller, token)
		if p and not seen[p] then
			seen[p] = true
			table.insert(candidates, p)
		end
	end
	local _, spared = RankGuard.split(candidates)
	return RankGuard.line(spared)
end

return RankGuard
