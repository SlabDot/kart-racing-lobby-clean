--!strict
--@title: BotFill
--[[@description:
	How small a bot-filled match shrinks. The AI never outnumbers the humans
	(MatchmakingConfig.MaxBotsPerHuman), so the format bends to the players who turned up: one player
	who queued 5v5 races a 1v1, two who queued 1v1v1 keep all three sides with one bot between them.
	Shared by the Play-menu queue (MatchmakingService) and the pad stations (LobbyQueueService).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)

local BotFill = {}

-- A race needs someone to race. Below this there is no shape worth launching.
local MIN_TEAMS = 2

export type Shape = { teamCount: number, teamSize: number, bots: number }

-- Can these human groups sit in `teamCount` teams of `teamSize` without being broken up? `pinned`
-- groups already OWN a side (a pad station: which pad you stand on is which team you are on), so they
-- only have to fit their own. The loose case is first-fit in the order given, which is exactly what
-- MatchmakingService.assignTeams does — a shape this accepts is one the real assignment can seat.
local function seats(sizes: { number }, teamCount: number, teamSize: number, pinned: boolean?): boolean
	if pinned then
		if #sizes > teamCount then
			return false
		end
		for _, n in sizes do
			if n > teamSize then
				return false
			end
		end
		return true
	end
	local room = table.create(teamCount, teamSize)
	for _, n in sizes do
		local placed = false
		for i = 1, teamCount do
			if room[i] >= n then
				room[i] -= n
				placed = true
				break
			end
		end
		if not placed then
			return false
		end
	end
	return true
end

-- The biggest field the mode can still form under the bot cap, as { teamCount, teamSize, bots }.
-- `sizes` is one entry per human group (a party, or a pad's occupants). nil = nothing legal, which
-- only happens with the cap at 0; the caller should keep waiting for humans rather than launch.
--
-- Biggest field first, then the mode's own number of SIDES: given the choice between a 2v2 and a
-- 1v1v1 for the same four seats the fuller grid wins, but a three-sided mode stays three-sided
-- wherever the seat count allows it.
function BotFill.shape(sizes: { number }, teamCount: number, teamSize: number, pinned: boolean?): Shape?
	local humans = 0
	for _, n in sizes do
		humans += n
	end
	if humans <= 0 then
		return nil
	end
	local perHuman = MatchmakingConfig.MaxBotsPerHuman
	local maxBots = if perHuman and perHuman >= 0 then math.floor(humans * perHuman) else math.huge
	local best: Shape? = nil
	for c = math.min(MIN_TEAMS, teamCount), teamCount do
		for s = 1, teamSize do
			local total = c * s
			if total < humans or total - humans > maxBots then
				continue
			end
			if not seats(sizes, c, s, pinned) then
				continue
			end
			if best == nil or total > best.teamCount * best.teamSize
				or (total == best.teamCount * best.teamSize and c > best.teamCount) then
				best = { teamCount = c, teamSize = s, bots = total - humans }
			end
		end
	end
	return best
end

-- The fill itself: one "T<index>" per empty seat, the tag Match reads sides off (docs/bots.md).
-- `have` reports how many humans already sit on side `i`.
function BotFill.teamIds(shape: Shape, have: (index: number) -> number): { string }
	local ids: { string } = {}
	for i = 1, shape.teamCount do
		for _ = have(i) + 1, shape.teamSize do
			table.insert(ids, "T" .. i)
		end
	end
	return ids
end

-- "2v2", "1v1v1": the shape as the Play menu would name it. Logs only.
function BotFill.label(shape: Shape): string
	return table.concat(table.create(shape.teamCount, tostring(shape.teamSize)), "v")
end

return BotFill
