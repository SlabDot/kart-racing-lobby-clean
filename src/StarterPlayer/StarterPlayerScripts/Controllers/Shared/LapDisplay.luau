--@title: LapDisplay
--[[@description:
	Single source of truth for turning the server's lap number into UI text. LapTracker counts laps
	COMPLETED (0 on the grid, 1 after the first full loop) and every surface — big counter, mini
	leaderboard, Tab scoreboard — renders through here, so they can't drift a lap apart again.
]]

local LapDisplay = {}

-- The number every surface shows, from a LapUpdated payload / kart Lap attribute.
function LapDisplay.count(lap: any): number
	return math.max(0, math.floor(tonumber(lap) or 0))
end

-- The big HUD counter. lapGoal is nil in a time-limited race (no goal, no "FINISHED").
function LapDisplay.counter(lap: any, lapGoal: number?): string
	local n = LapDisplay.count(lap)
	if not lapGoal then
		return `Lap {n}`
	end
	if n > lapGoal then
		return "FINISHED"
	end
	return `Lap {n}/{lapGoal}`
end

-- Compact per-racer chip in a standings row.
function LapDisplay.chip(lap: any): string
	return `L{LapDisplay.count(lap)}`
end

return LapDisplay
