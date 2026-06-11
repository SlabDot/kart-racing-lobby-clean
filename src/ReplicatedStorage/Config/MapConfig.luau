--@title: map_config
--@author: wharkk
--@date: 04/23/26
--[[@description: Per-map tuning; entry key must match a Model under Assets.Maps, missing fields fall back to Defaults. ]]
-- MinLapTime: min seconds since a player's last LapDetection touch for a new lap to count (anti lap-farming); set under a realistic lap time.

local MapConfig = {}

local Defaults = {
	DisplayName = nil,
	ImageId = "",
	MinLapTime = 20,
	-- Laps to finish the race. Reaching it locks the racer's result; the race ends
	-- early once everyone finishes (or FinishGraceTime after the first finisher).
	LapGoal = 3,
	-- Falling this far below the map's lowest geometry triggers the on-road rescue
	-- (instead of the slow plunge to FallenPartsDestroyHeight). A map can override
	-- the computed plane outright with a GameLogic.KillPlane marker part.
	FallRescueBelowMap = 30,
}

local Maps = {
	Default = {
		DisplayName = "Default",
		ImageId = "rbxassetid://78571360920360",
		MinLapTime = 10,
	},
	Blue = {
		DisplayName = "Blue",
		ImageId = "rbxassetid://98218661077170",
		MinLapTime = 10,
	},
	Yellow = {
		DisplayName = "Yellow",
		ImageId = "rbxassetid://80573916511793",
		MinLapTime = 10,
	},
	Ocean = {
		DisplayName = "Ocean",
		ImageId = "rbxassetid://92444806781153",
		MinLapTime = 25,
	},
	Desert = {
		DisplayName = "Desert",
		ImageId = "",
		MinLapTime = 10,
	},
}

function MapConfig.Get(mapName: string)
	local entry = Maps[mapName]
	if not entry then
		return nil
	end

	local merged = table.clone(Defaults)
	for k, v in entry do
		merged[k] = v
	end
	merged.MapName = mapName
	merged.DisplayName = merged.DisplayName or mapName
	return merged
end

function MapConfig.GetAll(): { string }
	local names = {}
	for name in Maps do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

return table.freeze(MapConfig)
