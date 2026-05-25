--@title: map_config
--@author: wharkk
--@date: 04/23/26
--[[@description:
	Per map tuning. Each entry key must match a Model name under
	ReplicatedStorage.Assets.Maps. Fields not listed fall back to
	Defaults.

	Fields:
		DisplayName: string shown on the vote UI; defaults to the key
		ImageId: full rbxassetid:// url used as the vote card image
		MinLapTime: seconds that must elapse since a player's last
			LapDetection touch for a new lap to count. This is the
			time-lock that stops players from farming laps by going
			back and forth through the finish line. Tune it per map
			to a little less than a realistic lap time

	USAGE:
		MapConfig.MyMap = {
			DisplayName = "My Map",
			ImageId = "rbxassetid://0",
			MinLapTime = 25,
		}
]]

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
