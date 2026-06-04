--!strict
--@title: MapNames.config
--[[
	Editable name + tuning config for the Map Validator plugin (the plugin never
	hard-codes a name). GOTCHA: the structural names below MUST match what the game
	reads at runtime (MapService, LapService LapDetection.Touched,
	RoundService.spawnKartsAtMap) - change them here AND in those services together
	or maps silently stop working.
]]

return {
	-- Required structure (matches MapService). GameLogic carries the gameplay
	-- contract; everything else in the Model is decor / drivable geometry.
	GameLogicFolder = "GameLogic",
	LapDetectionName = "LapDetection", -- BasePart finish-line trigger (.Touched)
	SpawnLocationsFolder = "SpawnLocations",
	SpawnPrefix = "Spawn", -- pads are Spawn1, Spawn2, ... matched ^Spawn(%d+)$

	-- Player cap: plugin builds this many pads, flags more (match RoundConfig.MaxPlayers).
	MaxSpawns = 12,
	MinSpawns = 1,

	-- Placement sanity (Check)
	GroundProbeStuds = 14, -- how far below a pad we look for solid ground
	MinSpawnSpacingStuds = 7, -- pads closer than this (centre-to-centre) overlap-warn
	FacingToleranceDeg = 12, -- pads whose facing differs more than this warn (start line should be aligned)
	LapNearSpawnStuds = 400, -- warn if the finish line is absurdly far from the grid (likely misplaced)

	-- LapDetection sanity
	WarnIfLapCollidable = true, -- the finish trigger should be CanCollide=false so karts drive through it
	MinLapDetectionArea = 60, -- warn if the trigger face is tiny (karts can slip past a thin sliver)

	-- Build Starter Map dimensions
	Build = {
		MapName = "NewRaceMap",
		GroundSize = Vector3.new(440, 4, 320),
		GroundColor = Color3.fromRGB(68, 71, 78),
		GroundMaterial = Enum.Material.Asphalt,

		-- Finish line: thin along the driving axis (X), tall + wide across it.
		LapSize = Vector3.new(4, 12, 72),
		LapColor = Color3.fromRGB(120, 230, 170),

		SpawnSize = Vector3.new(9, 1, 13),
		SpawnColor = Color3.fromRGB(95, 140, 230),
		SpawnColumns = 3, -- 12 pads -> 3 wide x 4 deep
		SpawnColGapStuds = 16, -- lateral gap between columns
		SpawnRowGapStuds = 20, -- gap between rows (front-to-back)
		StartLineGapStuds = 28, -- distance from front row to the finish line
	},
}
