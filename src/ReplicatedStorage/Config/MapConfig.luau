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
	}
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
