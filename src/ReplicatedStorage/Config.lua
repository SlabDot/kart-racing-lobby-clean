local Config = {}

Config.MaxPlayers = 8

Config.Board = {
	-- 8 rows total: rows [PlayerRowStart .. Rows-1] are placeable by the
	-- player; rows [0 .. PlayerRowStart-1] are the enemy zone that gets
	-- filled at combat phase (creeps for PvE, ghost army for PvP).
	Rows = 8,
	Cols = 7,
	PlayerRowStart = 4,
	HexSize = 5,
	HexGap = 0.4,
	SurfaceY = 2.2,
}

Config.Bench = {
	Slots = 9,
	SlotSize = 6,
	SlotGap = 1,
	-- Bench center Z relative to board center. Must clear the front hex row.
	--   For Rows = 8, HexSize = 5:
	--     extentZ/2 = (8-1)*0.75*HexHeight/2 = 26.25
	--     front row front edge ≈ 26.25 + HexSize = 31.25
	--   So ZOffset - SlotSize/2 > 31.25  →  ZOffset ≥ 34.25.
	-- We use 38 for a comfortable 4-stud gap between the front hex and bench.
	ZOffset = 38,
	SellZoneGap = 3,       -- gap between bench front edge and sell zone
	SellZoneDepth = 4,
}

Config.Economy = {
	StartingGold = 50,
	StartingLevel = 3,
	StartingHealth = 100,
	RefreshCost = 2,
	BuyXPCost = 4,
	BuyXPAmount = 4,
	ShopSize = 5,
	BenchSize = 9,
	IncomePerRound = 5,
	InterestPerTen = 1,
	InterestMax = 5,
	XPPerRound = 2,
	StreakBonus = { [2] = 1, [3] = 1, [4] = 2, [5] = 3 },  -- |streak| -> gold
}

Config.Round = {
	PlanningSeconds = 30,
	CombatSeconds = 30,
	PostCombatSeconds = 4,
	StartingStage = { 1, 1 },         -- stage.round (TFT-style)
	-- Rounds per stage now comes from RoundFormat.RoundsInStage(stage), since
	-- stage 1 is shorter (4 PvE rounds) than the standard 7-round stages.
	-- Damage taken when you lose a round: base + per-surviving-enemy-unit.
	DamageBase = 2,
	DamagePerUnit = 2,
}

Config.Arena = {
	GridCols = 4,
	GridRows = 2,
	PodiumSpacing = Vector3.new(220, 0, 220),
	PodiumOrigin = Vector3.new(0, 50, 0),
}

-- Camera sits in front of the board (in +Z from board origin) at a downward
-- angle, looking back across the hex grid. Tweak these to taste — the math in
-- CameraController is intentionally trivial so values here map 1:1.
-- Scene Z extent: bench at +16, board front rank near +11, board back rank
-- near -11. Camera sits behind the bench (Z > 16) at moderate height so the
-- bench appears at the bottom of the screen and the board recedes upward.
-- Sized for the 8-row board + bench + sell zone (≈ 76 studs of total Z depth,
-- ≈ 70 studs wide). We pull the camera back along +Z and lift Y so the whole
-- arena fits, and look slightly into the enemy zone so the board recedes
-- upward on screen rather than feeling cropped at the top.
--   Scene Z extent:  back of enemy row 0 ≈ -31    front of sell zone ≈ +45
--   Looking at Z = -5 keeps the visual midline near the middle of the screen.
Config.Camera = {
	Height = 78,
	Distance = 78,
	LookHeight = 0,
	LookForward = -5,
	FieldOfView = 62,
}

return Config
