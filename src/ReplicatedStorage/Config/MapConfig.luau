--@title: map_config
--@author: wharkk
--@date: 04/23/26
--[[@description: Per-map tuning; entry key must match a Folder under the map library (ServerStorage.Maps), missing fields fall back to Defaults. ]]
-- MinLapTime: min seconds since a player's last LapDetection touch for a new lap to count (anti lap-farming); set under a realistic lap time.

local MapConfig = {}

local Defaults = {
	DisplayName = nil,
	-- Library folder to clone (ServerStorage.Maps). nil = the entry's own key. Two entries naming the
	-- same folder are VARIANTS of one map: same geometry, different Obstacles verdict below.
	Folder = nil,
	-- Keep the map's ObstacleFolder in the clone. Off = it is deleted at load, so a variant is
	-- authored once and the hard half simply does not ship. See MapInstance.applyVariant.
	Obstacles = false,
	ImageId = "",
	-- Client Lighting preset (Assets.Lightning.<name>) applied while this map is the active
	-- match map; nil falls back to the generic "OnKart" look. See LightingController.
	LightingPreset = nil,
	MinLapTime = 20,
	-- Laps to finish the race. Reaching it locks the racer's result; the race ends
	-- early once everyone finishes (or FinishGraceTime after the first finisher).
	LapGoal = 3,
	-- Multiplies whatever clock the MODE asked for. A hard variant is a longer race than its normal
	-- twin -- the hazards are only worth learning if you are out there long enough to learn them -- and
	-- the mode cannot know that, so the map says it. Raise LapGoal with it or the field finishes early
	-- and the longer clock never runs.
	DurationScale = 1,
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
	-- Desert with its Obstacles folder kept: boulders, ramps, boost pads, extra explosive barrels.
	DesertHard = {
		Folder = "Desert",
		DisplayName = "Desert Hard",
		ImageId = "rbxassetid://80869904062340",
		Obstacles = true,
		MinLapTime = 10,
		-- 5 to 10 minutes depending on the mode's own clock (120 to 240), against Desert's 2 to 4. Six
		-- laps rather than three, so the race is decided out on the track instead of by the whistle.
		DurationScale = 2.6,
		LapGoal = 6,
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

-- Maps pinned to the ends of the vote grid whenever they are on the ballot. The hard variant sits
-- last for the same reason the normal one sits first: a ballot reads easiest opening on the map
-- everyone knows and closing on the one that bites.
local BALLOT_FIRST = "Desert"
local BALLOT_LAST = "DesertHard"

-- The ballot's "Random" option, drawn on the vote grid's own authored Shuffle tile. Not a map: it is
-- voted and tallied like one, then resolves to a random real candidate when the ballot closes. Prefixed
-- so it can never collide with a Maps key (which must match a folder under the map library).
MapConfig.ShuffleId = "__shuffle"
MapConfig.ShuffleDisplay = "Random"

function MapConfig.OrderBallot(ballot: { string }): { string }
	for i, name in ballot do
		if name == BALLOT_LAST then
			table.remove(ballot, i)
			table.insert(ballot, name)
			break
		end
	end
	for i, name in ballot do
		if name == BALLOT_FIRST then
			table.remove(ballot, i)
			table.insert(ballot, 1, name)
			break
		end
	end
	return ballot
end

-- Everything a hard variant adds, in one folder under the map root, so the variant rule is one
-- lookup rather than a list that every new hazard has to be added to.
MapConfig.ObstacleFolder = "Obstacles"

--- The library folder an entry clones from -- its own name unless it is a variant of another map.
function MapConfig.FolderName(mapName: string): string
	local entry = Maps[mapName]
	local folder = entry and entry.Folder
	return if typeof(folder) == "string" then folder else mapName
end

--- Ballot label: a variant shows the BASE map's name, because its tile carries the difficulty itself.
function MapConfig.VoteName(mapName: string): string
	local base = Maps[MapConfig.FolderName(mapName)]
	local entry = Maps[mapName]
	return (base and base.DisplayName) or (entry and entry.DisplayName) or mapName
end

--- Whether this entry keeps its ObstacleFolder. Asked by the loader and by anything gated on the
--- hazards being live (boost pads).
function MapConfig.HasObstacles(mapName: string?): boolean
	local entry = if typeof(mapName) == "string" then Maps[mapName] else nil
	return entry ~= nil and entry.Obstacles == true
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
