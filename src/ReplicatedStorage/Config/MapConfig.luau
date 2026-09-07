--@title: map_config
--@author: wharkk
--@date: 04/23/26
--[[@description: Per-map tuning; entry key must match a Folder under the map library (ServerStorage.Maps), missing fields fall back to Defaults. ]]
-- MinLapTime: min seconds since a player's last LapDetection touch for a new lap to count (anti lap-farming); set under a realistic lap time.

local MapConfig = {}

local Defaults = {
	DisplayName = nil,
	ImageId = "",
	-- Client Lighting preset (Assets.Lightning.<name>) applied while this map is the active
	-- match map; nil falls back to the generic "OnKart" look. See LightingController.
	LightingPreset = nil,
	MinLapTime = 20,
	-- Laps to finish the race. Reaching it locks the racer's result; the race ends
	-- early once everyone finishes (or FinishGraceTime after the first finisher).
	LapGoal = 3,
	-- Falling this far below the map's lowest geometry triggers the on-road rescue
	-- (instead of the slow plunge to FallenPartsDestroyHeight). A map can override
	-- the computed plane outright with a GameLogic.KillPlane marker part.
	FallRescueBelowMap = 30,
}

-- Each key must match a Folder under the map library (ServerStorage.Maps -- see MapService.library),
-- else voting could pick a map that can't load.
local Maps = {
	Desert = {
		DisplayName = "Desert",
		ImageId = "rbxassetid://80869904062340",
		MinLapTime = 10,
	},
	Studs = {
		DisplayName = "Studs",
		ImageId = "rbxassetid://109026811435712",
		LightingPreset = "Studs",
		MinLapTime = 10,
	},
	Underwater = {
		DisplayName = "Underwater",
		ImageId = "rbxassetid://99591044433061",
		MinLapTime = 10,
	},
	Forest = {
		DisplayName = "Forest",
		ImageId = "rbxassetid://125160481019541",
		LightingPreset = "Forest",
		MinLapTime = 10,
	},
	-- Point-to-point: its RoadNodes carry Loop = false, so LapTracker banks the run on the finish
	-- plane and Match ends the race on the first racer there. 14.8k studs of hallway (752 nodes, ~20
	-- studs apart), which is about two minutes flat out -- hence Untimed below.
	LongHallway = {
		DisplayName = "Long Hallway",
		ImageId = "rbxassetid://76925607949806",
		LightingPreset = "LongHallway",
		-- Untimed = this map's own clock outranks the mode's, because no mode timer covers 14,760 studs.
		-- The race ends at the finish line; 5 minutes is the backstop for a field that never arrives.
		RaceDuration = 300,
		MinLapTime = 10,
		Untimed = true,
	},
}

-- Map that takes the first vote slot whenever it is on the ballot.
local BALLOT_FIRST = "Desert"

-- The ballot's "Random" option, drawn on the vote grid's own authored Shuffle tile. Not a map: it is
-- voted and tallied like one, then resolves to a random real candidate when the ballot closes. Prefixed
-- so it can never collide with a Maps key (which must match a folder under the map library).
MapConfig.ShuffleId = "__shuffle"
MapConfig.ShuffleDisplay = "Random"

function MapConfig.OrderBallot(ballot: { string }): { string }
	for i, name in ballot do
		if name == BALLOT_FIRST then
			table.remove(ballot, i)
			table.insert(ballot, 1, name)
			break
		end
	end
	return ballot
end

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
