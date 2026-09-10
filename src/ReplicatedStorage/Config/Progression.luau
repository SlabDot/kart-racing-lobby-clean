--!strict
--@title: Progression
--[[@description:
	Level/XP curve + helpers, shared by the server (RoundService awards XP after
	each race) and any client UI drawing a level bar. Profile stores `Level`
	(1-based) and `XP` (progress INTO the current level, not lifetime total).
]]

local Progression = {}

-- XP required to go from `level` to `level + 1`. Linear ramp: Lv1->2 = 250, +30 per level after.
--
-- THE BASE IS THE EARLY GAME AND THE SLOPE IS THE LATE ONE, and it was the base that was wrong: at
-- 100 a race (~100 XP) was a whole level, so a first hour paid out NINE rungs of the reward ladder.
-- At 250 that is five, and the slope moved only 25 -> 30, so 1->100 grows 30% rather than doubling.
-- Levels are the ladder's meter (LevelRewardConfig): cheapening one cheapens every reward on it.
function Progression.xpToNext(level: number): number
	return 250 + math.max(0, level - 1) * 30
end

-- Apply an XP gain to a (level, xp) pair, carrying overflow across as many
-- level-ups as it covers. Returns (newLevel, newXp, levelsGained).
function Progression.grant(level: number, xp: number, amount: number): (number, number, number)
	level = math.max(1, math.floor(level))
	xp = math.max(0, math.floor(xp))
	local gained = 0
	xp += math.max(0, math.floor(amount))
	local need = Progression.xpToNext(level)
	while xp >= need do
		xp -= need
		level += 1
		gained += 1
		need = Progression.xpToNext(level)
	end
	return level, xp, gained
end

return Progression
